# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: runs a job's steps on a Windows peer. Started through WMI (Win32_Process.Create), so it lives outside
# the SSH session: a child of sshd dies with the session, and Windows ssh.exe hangs inside one.
#
# Each step gets its own log (steps/NN-name.log) and exit code (steps/NN-name.exit), copied live into log.txt, and a
# one-line summary (summary.ps1, case-sensitive). The job's exit code is the first failing step's. With fail_fast the
# rest are skipped after a failure. This machine stays awake meanwhile. A background job then posts a done message to the
# machine that started it: pushed at once when back_ssh works, otherwise it waits in the outbox for the next exchange.
$ErrorActionPreference = 'Continue'
$jd = $PSScriptRoot
$job = [IO.File]::ReadAllText("$jd/job.json") | ConvertFrom-Json
$log = "$jd\log.txt"
$tag = "[$($job.peer) job $($job.name)]"
[IO.File]::WriteAllText("$jd/pid", "$PID")
. "$jd/summary.ps1"
try {
    Add-Type -Namespace AgentBridge -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);'
    [void][AgentBridge.Power]::SetThreadExecutionState([uint32]2147483649)   # ES_CONTINUOUS | ES_SYSTEM_REQUIRED
} catch { }
function Add-Log([string]$s) { $o = [IO.FileStream]::new($log, 'Append', 'Write', 'ReadWrite'); try { $b = [Text.Encoding]::UTF8.GetBytes("$s`n"); $o.Write($b, 0, $b.Length) } finally { $o.Dispose() } }
function Copy-New([string]$From, [long]$Pos) {
    if (-not (Test-Path -LiteralPath $From)) { return $Pos }
    $in = [IO.FileStream]::new($From, 'Open', 'Read', 'ReadWrite, Delete')
    try {
        if ($in.Length -le $Pos) { return $Pos }
        $in.Position = $Pos; $buf = [byte[]]::new($in.Length - $Pos); $n = $in.Read($buf, 0, $buf.Length)
        $o = [IO.FileStream]::new($log, 'Append', 'Write', 'ReadWrite'); try { $o.Write($buf, 0, $n) } finally { $o.Dispose() }
        return $Pos + $n
    } finally { $in.Dispose() }
}
# Expected outputs (job --expect): deleted before the first step, so a run that fails early can never leave an old
# report behind that looks new; each must exist after the last step, or the job exits 65. "@build/x" is in the build
# folder, anything else in the worktree (the client allows only plain relative paths).
function Get-ExpectPath([string]$p) { if ($p.StartsWith('@build/')) { Join-Path $job.build $p.Substring(7) } else { Join-Path $job.wt $p } }
$expect = @($job.expect | Where-Object { $_ })
foreach ($p in $expect) { $f = Get-ExpectPath $p; if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Recurse -Force } }
$started = Get-Date
$pwsh = (Get-Process -Id $PID).Path
$first = 0; $results = @()
foreach ($s in @($job.steps)) {
    $slog = "$jd\steps\$s.log"
    if ($first -ne 0 -and $job.fail_fast) {
        [IO.File]::WriteAllText("$jd\steps\$s.exit", 'skipped'); $results += "step ${s}: skipped (an earlier step failed)"
        Add-Log "$tag step ${s}: skipped (an earlier step failed)"; continue
    }
    $psi = [Diagnostics.ProcessStartInfo]::new($env:ComSpec)
    $psi.Arguments = "/d /s /c `"`"$pwsh`" -NoProfile -NonInteractive -File `"$jd\step.ps1`" `"$jd\steps\$s.ps1`" > `"$slog`" 2>&1`""
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardInput = $true
    $p = [Diagnostics.Process]::Start($psi); $p.StandardInput.Close()
    $pos = 0L
    while (-not $p.WaitForExit(500)) { $pos = Copy-New $slog $pos }
    $p.WaitForExit(); $pos = Copy-New $slog $pos
    if (Test-Path -LiteralPath "$jd/stopped") { exit 143 }
    $code = $p.ExitCode
    [IO.File]::WriteAllText("$jd\steps\$s.exit", "$code")
    $line = "step ${s}: exit $code$(Get-StepSummary $slog)"
    $results += $line; Add-Log "$tag $line"
    if ($code -ne 0 -and $first -eq 0) { $first = $code }
}
foreach ($p in $expect) {
    if (Test-Path -LiteralPath (Get-ExpectPath $p)) { $line = "expected output: $p" }
    else { $line = "expected output missing: $p (the job didn't produce it)"; if ($first -eq 0) { $first = 65 } }
    $results += $line; Add-Log "$tag $line"
}
$min = ((Get-Date) - $started).TotalMinutes.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)
[IO.File]::WriteAllText("$jd/result.txt", ($results -join "`n") + "`n")
Add-Log "$tag exit $first after $min min"
[IO.File]::WriteAllText("$jd/exit", "$first")
if (-not $job.bg) { exit $first }

# The done message for a background job
$tail = (Get-Content -LiteralPath $log -Tail 15 -ErrorAction SilentlyContinue) -join "`n"
$id = (Get-Date -Format 'yyyyMMddTHHmmss') + "-$($job.peer)-" + ('{0:x4}' -f (Get-Random -Maximum 65536))
$msg = [ordered]@{ protocol = 'agent-bridge/1'; id = $id; from = "$($job.peer)/job-$($job.name)"; from_host = $env:COMPUTERNAME
    to = "$($job.origin)/$($job.session)"; kind = 'done'; reply_to = $(if ($job.reply_to) { $job.reply_to } else { $null })
    created_at = (Get-Date -Format o); created_epoch = [DateTimeOffset]::Now.ToUnixTimeSeconds()
    subject = "$($job.peer) job $($job.name): exit $first after $min min"
    body = "Job $($job.name) on $($job.peer) ended with exit $first after $min min.`n$($results -join "`n")`nLog: $log (agent-bridge $($job.peer) logs $($job.name) [--step NN])`n`nLast lines:`n$tail"
    refs = [ordered]@{ job = $job.name; branch = "bridge/$($job.origin)/$($job.name)-wt"; log = $log; exit = $first; peer = $job.peer } }
$out = "$($job.bridge)/outbox/$($job.origin)"
foreach ($d in $out, "$($job.bridge)/sent") { if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Force $d) } }
$file = "$out/$id.json"
[IO.File]::WriteAllText("$file.tmp-$PID", ($msg | ConvertTo-Json -Depth 4)); [IO.File]::Move("$file.tmp-$PID", $file, $true)
$ssh = (Get-Command ssh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if ($ssh -and $job.back_ssh -and $job.back_recv) {
    $si = [Diagnostics.ProcessStartInfo]::new($ssh)
    foreach ($a in '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=4', $job.back_ssh, $job.back_recv) { $si.ArgumentList.Add($a) }
    $si.UseShellExecute = $false; $si.RedirectStandardInput = $true; $si.RedirectStandardOutput = $true; $si.RedirectStandardError = $true; $si.CreateNoWindow = $true
    try {
        $sp = [Diagnostics.Process]::Start($si)
        $sp.StandardInput.Write("$id`t" + [Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) + "`n"); $sp.StandardInput.Close()
        if ($sp.WaitForExit(45000) -and $sp.ExitCode -eq 0) { [IO.File]::Move($file, "$($job.bridge)/sent/$id.json", $true) } else { try { $sp.Kill($true) } catch { } }
    } catch { }
}
exit $first
