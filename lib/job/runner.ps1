# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: runs a job's steps on a Windows peer. Started through WMI (Win32_Process.Create), so it lives outside
# the SSH session: a child of sshd dies with the session, and Windows ssh.exe hangs inside one.
#
# Each step gets its own log (steps/NN-name.log) and exit code (steps/NN-name.exit), copied live into log.txt, and a
# one-line summary (summary.ps1, case-sensitive). The job's exit code is the first failing step's. With fail_fast the
# rest are skipped after a failure. This machine stays awake meanwhile. A background job then posts a done message for
# the machine that started it, into the outbox it takes it from.
$ErrorActionPreference = 'Continue'
$jd = $PSScriptRoot
$job = [IO.File]::ReadAllText("$jd/job.json") | ConvertFrom-Json
$log = "$jd\log.txt"
$tag = "[$($job.peer) job $($job.name)]"
# The folders of the session that started it (WMI gives this process the account's defaults, not that session's)
if ($job.local_appdata) { $env:LOCALAPPDATA = [string]$job.local_appdata }
# This machine's activity journal (the peer's journal functions, saved by job_start): the job's queue, steps and end
if (Test-Path -LiteralPath "$jd/journal.ps1") { try { . "$jd/journal.ps1" } catch { } }
$script:AbjMachine = $job.peer
function Set-JobState([string]$State, [hashtable]$X = @{}) { if (Get-Command Set-AbjJob -ErrorAction SilentlyContinue) { Set-AbjJob $job.origin ([string]$job.project) $job.name $State ($X + @{ session = $job.session }) } }
function Add-JobEvent([string]$Kind, [string]$Nm, [string]$Detail, [hashtable]$X = @{}) { if (Get-Command Add-AbjEvent -ErrorAction SilentlyContinue) { Add-AbjEvent 'job' $Kind $Nm $Detail ($X + @{ origin = $job.origin; session = $job.session; project = [string]$job.project; job = $job.name }) } }
[IO.File]::WriteAllText("$jd/pid", "$PID")
try { [IO.File]::WriteAllText("$jd/pid.start", (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks.ToString([Globalization.CultureInfo]::InvariantCulture)) } catch { }
. "$jd/summary.ps1"
try {
    Add-Type -Namespace AgentBridge -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);'
    [void][AgentBridge.Power]::SetThreadExecutionState([uint32]2147483649)   # ES_CONTINUOUS | ES_SYSTEM_REQUIRED
} catch { }
# The lid (lib/peer/windows.ps1, Sync-AbLid): may close while this job runs on AC power. Checked again as it runs.
$lidHold = $null
function Sync-Lid { if ($lidHold) { try { [void](Sync-AbLid) } catch { } } }
if ((Test-Path -LiteralPath "$jd/lid.ps1") -and $IsWindows) {
    try {
        . "$jd/lid.ps1"
        if (Test-AbLid) {
            $ld = Get-AbLidDir; [void](New-Item -ItemType Directory -Force $ld)
            $lidHold = Join-Path $ld "hold-$PID"
            [IO.File]::WriteAllText($lidHold, "$PID $((Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks.ToString([Globalization.CultureInfo]::InvariantCulture))")
            [void](Sync-AbLid)
            $ls = Get-AbLidScheme
            if ($ls -and (Get-AbLidAc $ls) -eq 0) { $lidMsg = "the lid may close: this machine keeps running the job while it's on AC power (on battery, closing the lid sleeps it)" }
            else { $lidMsg = "closing the lid sleeps this machine, even during a job (its power plan couldn't be changed)" }
        }
    } catch { }
}
function Add-Log([string]$s) { $o = [IO.FileStream]::new($log, 'Append', 'Write', 'ReadWrite'); try { $b = [Text.Encoding]::UTF8.GetBytes("$s`n"); $o.Write($b, 0, $b.Length) } finally { $o.Dispose() } }
if ($lidMsg) { Add-Log "$tag $lidMsg" }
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
function New-MsgId { (Get-Date -Format 'yyyyMMddTHHmmss') + "-$($job.peer)-" + [guid]::NewGuid().ToString('N').Substring(0, 8) }
$jobMail = if ($job.mail) { [string]$job.mail } else { [string]$job.bridge }   # the mailbox (a job started by an older client has it beside the job logs)
$outDir = "$jobMail/outbox/$($job.origin)"
foreach ($d in $outDir, "$jobMail/sent") { if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Force $d) } }
# A task event for the job's task (job --task), into the outbox for the machine that started the job
# Its stamp comes after the newest event the starting machine held for the task (task_floor) and after this job's own
# earlier ones, whatever this machine's clock says: the fold orders by the stamp. It also goes into this machine's own
# log of the task, so both boards show what the job did. One line of JSON.
$script:TsLast = 0L; if ([string]$job.task_floor -cmatch '\A[0-9]{1,10}\z') { $script:TsLast = [long]$job.task_floor }
function Write-TaskEvent([string]$Id, [string]$Subject, [string]$Body, $Data, [int]$Seq) {
    $n = [DateTimeOffset]::Now.ToUnixTimeSeconds(); if ($n -le $script:TsLast) { $n = $script:TsLast + 1 }; $script:TsLast = $n
    [IO.File]::WriteAllText("$jd/task-epoch", "$n`n")
    $msg = [ordered]@{ protocol = 'agent-bridge/2'; id = $Id; from = "$($job.peer)/job-$($job.name)"; from_host = $env:COMPUTERNAME
        to = "$($job.origin)/$($job.session)"; kind = 'task'; task = $job.task; thread = $job.task; reply_to = $job.task; seq = $Seq
        created_at = (Get-Date -Format o); created_epoch = $n; subject = $Subject; body = $Body; data = $Data
        refs = [ordered]@{ job = $job.name; branch = "bridge/$($job.origin)/$($job.name)-wt"; log = $log; peer = $job.peer } }
    $file = "$outDir/$Id.json"
    $line = $msg | ConvertTo-Json -Depth 5 -Compress
    [IO.File]::WriteAllText("$file.tmp-$PID", "$line`n"); [IO.File]::Move("$file.tmp-$PID", $file, $true)
    $tl = "$jobMail/tasks/$($job.task).events"; [void](New-Item -ItemType Directory -Force "$jobMail/tasks")
    if (-not ((Test-Path -LiteralPath $tl) -and ([IO.File]::ReadAllText($tl)).Contains("`"id`":`"$Id`""))) { [IO.File]::AppendAllText($tl, "$line`n") }
}
# The machine that started the job takes its messages from this outbox (its watch holds a long poll here, so they arrive
# in about a second): nothing goes back from this machine by itself, and this machine needs no key into that one.
function Send-Back([string]$Id) { }

# The machine while the job runs: "<epoch> <cpu %> <free RAM GB>" in metrics.tsv every 5 s (per-step peaks come from it)
$metrics = "$jd/metrics.tsv"; [IO.File]::WriteAllText($metrics, '')
function Add-Sample {
    try {
        $c = [int](Get-CimInstance Win32_Processor -ErrorAction Stop | Measure-Object -Property LoadPercentage -Average).Average
        $r = ((Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).FreePhysicalMemory * 1KB / 1GB).ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)
        [IO.File]::AppendAllText($metrics, "$([DateTimeOffset]::Now.ToUnixTimeSeconds()) $c $r`n")
    } catch { }
}
function Get-StepMetrics([string]$Step, [long]$From, [long]$Slept = 0) { # (slept_s: time asleep during the step)
    Add-Sample; $now = [DateTimeOffset]::Now.ToUnixTimeSeconds(); $peak = 0; $min = $null
    foreach ($l in [IO.File]::ReadAllLines($metrics)) { $f = $l -split ' '; if ($f.Count -lt 3 -or [long]$f[0] -lt $From -or [long]$f[0] -gt $now) { continue }; if ([int]$f[1] -gt $peak) { $peak = [int]$f[1] }; if ($null -eq $min -or [double]$f[2] -lt $min) { $min = [double]$f[2] } }
    "metrics ${Step}: duration_s=$($now - $From) peak_cpu=$peak min_ram_free_gb=$(if ($null -eq $min) { '-' } else { $min.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture) })$(if ($Slept -gt 0) { " slept_s=$Slept" })"
}
# The peer's cap on parallel jobs (max_jobs), shared by every project and machine sending jobs here: hold a slot (a lock
# file opened exclusively, released by Windows when this process ends) before the first step, or wait as "queued"
$slot = $null
if ("$($job.max_jobs)" -match '^[1-9]\d*$') {
    $sdir = Join-Path $env:TEMP 'agent-bridge-slots'; [void](New-Item -ItemType Directory -Force $sdir)
    while (-not $slot) {
        for ($i = 1; $i -le [int]$job.max_jobs; $i++) {
            try { $slot = [IO.File]::Open((Join-Path $sdir "$i.lock"), 'OpenOrCreate', 'ReadWrite', 'None'); break } catch { $slot = $null }
        }
        if ($slot) { break }
        if (-not (Test-Path -LiteralPath "$jd/queued")) { [IO.File]::WriteAllText("$jd/queued", ''); Add-Log "$tag queued: $($job.max_jobs) job(s) already run on $($job.peer) (max_jobs)"; Set-JobState 'queued' @{ steps = @($job.steps).Count }; Add-JobEvent 'queued' $job.name "waits for one of $($job.max_jobs) slots" }
        if (Test-Path -LiteralPath "$jd/stopped") { exit 143 }
        Start-Sleep -Seconds 5
    }
    if (Test-Path -LiteralPath "$jd/queued") { Remove-Item -LiteralPath "$jd/queued"; Add-Log "$tag got a slot" }
}
$started = Get-Date
$pwsh = (Get-Process -Id $PID).Path
$first = 0; $results = @()
$nsteps = @($job.steps).Count; $si = 0
$t0 = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
Set-JobState 'running' @{ steps = $nsteps; started = $t0 }; Add-JobEvent 'started' $job.name (@($job.steps) -join ',')
if ($job.task) { $tid = New-MsgId; Write-TaskEvent $tid "$($job.peer) job $($job.name): started" "Job $($job.name) started on $($job.peer) ($nsteps step(s))." ([ordered]@{ event = 'started'; pct = 0 }) 0; Send-Back $tid }
foreach ($s in @($job.steps)) {
    $slog = "$jd\steps\$s.log"
    if ($first -ne 0 -and $job.fail_fast) {
        [IO.File]::WriteAllText("$jd\steps\$s.exit", 'skipped'); $results += "step ${s}: skipped (an earlier step failed)"
        Add-Log "$tag step ${s}: skipped (an earlier step failed)"; continue
    }
    $psi = [Diagnostics.ProcessStartInfo]::new($env:ComSpec); $psi.CreateNoWindow = $true
    $psi.Arguments = "/d /s /c `"`"$pwsh`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$jd\step.ps1`" `"$jd\steps\$s.ps1`" > `"$slog`" 2>&1`""
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardInput = $true
    $sstart = [DateTimeOffset]::Now.ToUnixTimeSeconds(); Add-Sample; $lastSample = Get-Date
    Set-JobState 'running' @{ step = $s; steps = $nsteps; started = $t0 }
    $p = [Diagnostics.Process]::Start($psi); $p.StandardInput.Close()
    $pos = 0L; $slept = 0L; $tick = Get-Date; $lastLid = Get-Date
    while (-not $p.WaitForExit(500)) {
        $pos = Copy-New $slog $pos
        # A gap of more than a minute in this half-second loop is the machine asleep (a closed lid, or put to sleep)
        $gap = ((Get-Date) - $tick).TotalSeconds; $tick = Get-Date
        if ($gap -gt 65) { $slept += [long]$gap; Add-Log "$tag this machine slept for about $([int][Math]::Round($gap / 60)) min (its lid closed, or it was put to sleep); the job went on when it woke" }
        if (((Get-Date) - $lastSample).TotalSeconds -ge 5) { Add-Sample; $lastSample = Get-Date }
        if (((Get-Date) - $lastLid).TotalSeconds -ge 30) { Sync-Lid; $lastLid = Get-Date }
    }
    $p.WaitForExit(); $pos = Copy-New $slog $pos
    if (Test-Path -LiteralPath "$jd/stopped") { exit 143 }
    $code = $p.ExitCode
    [IO.File]::WriteAllText("$jd\steps\$s.exit", "$code")
    $line = "step ${s}: exit $code$(Get-StepSummary $slog)$(if ($slept -ge 60) { " (this machine slept $([int][Math]::Round($slept / 60)) min during it)" })"
    $results += $line; Add-Log "$tag $line"
    Add-JobEvent 'step' $s ($line -replace "^step $([regex]::Escape($s)): ", '') @{ exit = $code; dur_s = ([DateTimeOffset]::Now.ToUnixTimeSeconds() - $sstart) }
    $results += Get-StepMetrics $s $sstart $slept
    if ($code -ne 0 -and $first -eq 0) { $first = $code }
    $si++
    # Progress waits in the outbox (the starting machine's watch or next exchange takes it): no push between steps
    if ($job.task -and $si -lt $nsteps) { Write-TaskEvent (New-MsgId) "$($job.peer) job $($job.name): step $si/$nsteps" $line ([ordered]@{ event = 'progress'; pct = [int][Math]::Floor(100 * $si / $nsteps); step = $s; exit = $code }) $si }
}
foreach ($p in $expect) {
    if (Test-Path -LiteralPath (Get-ExpectPath $p)) { $line = "expected output: $p" }
    else { $line = "expected output missing: $p (the job didn't produce it)"; if ($first -eq 0) { $first = 65 } }
    $results += $line; Add-Log "$tag $line"
}
$min = ((Get-Date) - $started).TotalMinutes.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)
[IO.File]::WriteAllText("$jd/result.txt", ($results -join "`n") + "`n")
Add-Log "$tag exit $first after $min min"
if ($lidHold) { Remove-Item -LiteralPath $lidHold -Force -ErrorAction SilentlyContinue; Sync-Lid }   # (the lid sleeps the machine again, unless another job runs)
[IO.File]::WriteAllText("$jd/exit", "$first")
Set-JobState $(if ($first -eq 0) { 'done' } else { 'failed' }) @{ exit = $first; started = $t0 }
Add-JobEvent 'end' $job.name "exit $first after $min min" @{ exit = $first; dur_s = ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $t0) }
if (-not $job.bg -and -not $job.task) { exit $first }

# The done message for a background job (or, with a task, the task's last event)
$tail = (Get-Content -LiteralPath $log -Tail 15 -ErrorAction SilentlyContinue) -join "`n"
$id = New-MsgId
if ($job.task) {
    $ev = if ($first -eq 0) { 'done' } else { 'failed' }
    Write-TaskEvent $id "$($job.peer) job $($job.name): $ev, exit $first after $min min" "Job $($job.name) on $($job.peer) ended with exit $first after $min min.`n$($results -join "`n")`nLog: $log (agent-bridge $($job.peer) logs $($job.name) [--step NN])`n`nLast lines:`n$tail" ([ordered]@{ event = $ev; exit = $first; pct = 100; job = $job.name }) ($nsteps + 1)
    Send-Back $id
    exit $first
}
$msg = [ordered]@{ protocol = 'agent-bridge/1'; id = $id; from = "$($job.peer)/job-$($job.name)"; from_host = $env:COMPUTERNAME
    to = "$($job.origin)/$($job.session)"; kind = 'done'; reply_to = $(if ($job.reply_to) { $job.reply_to } else { $null })
    created_at = (Get-Date -Format o); created_epoch = [DateTimeOffset]::Now.ToUnixTimeSeconds()
    subject = "$($job.peer) job $($job.name): exit $first after $min min"
    body = "Job $($job.name) on $($job.peer) ended with exit $first after $min min.`n$($results -join "`n")`nLog: $log (agent-bridge $($job.peer) logs $($job.name) [--step NN])`n`nLast lines:`n$tail"
    refs = [ordered]@{ job = $job.name; branch = "bridge/$($job.origin)/$($job.name)-wt"; log = $log; exit = $first; peer = $job.peer } }
$file = "$outDir/$id.json"
[IO.File]::WriteAllText("$file.tmp-$PID", ($msg | ConvertTo-Json -Depth 4)); [IO.File]::Move("$file.tmp-$PID", $file, $true)
Send-Back $id
exit $first
