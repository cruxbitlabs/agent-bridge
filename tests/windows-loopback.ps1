# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
#Requires -Version 7.4
<#
.SYNOPSIS
  The Windows peer side over a real sshd on the loopback: setup/enable-ssh-windows.ps1, lib/peer/windows.ps1 and the
  job runner, driven by the PowerShell client. For a machine that may be changed, such as a CI runner: it installs and
  configures the OpenSSH server, lets a key of its own in from 127.0.0.1, and adds a Host to this user's ssh config.
  It refuses to run anywhere else unless you pass -ThisMachineMayBeChanged.
#>
param([switch]$ThisMachineMayBeChanged)
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'This runs on Windows only (tests/smoke.sh section 13 does the same on macOS and Linux).' }
if (-not $env:CI -and -not $ThisMachineMayBeChanged) { throw 'This changes the machine''s SSH server: run it on a CI runner, or pass -ThisMachineMayBeChanged.' }
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$d = Join-Path $(if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }) ("ab-lb-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Force $d)
$pass = 0; $fail = 0
function Ok([string]$m) { $script:pass++; "ok    $m" }
function Bad([string]$m, $out) { $script:fail++; "FAIL  $m"; if ($out) { @($out) | Select-Object -Last 12 | ForEach-Object { "      $_" } } }
function AB { $o = & pwsh -NoProfile -File "$root/bin/agent-bridge.ps1" @args 2>&1; $script:rc = $LASTEXITCODE; @($o | ForEach-Object { "$_" }) }

# 1. A key of the test's own, and the machine's SSH server set up by the project's own script
& ssh-keygen -q -t ed25519 -N '""' -f "$d\id" -C lb-win
if (-not (Test-Path "$d\id.pub")) { throw 'ssh-keygen made no key' }
$pub = ((Get-Content "$d\id.pub" -Raw).Trim() -split ' ')[0..1] -join ' '
& pwsh -NoProfile -ExecutionPolicy Bypass -File "$root/setup/enable-ssh-windows.ps1" -SourceIPs 127.0.0.1 -PubKey "$pub agent-bridge alpha to beta" -User $env:USERNAME
if ($LASTEXITCODE) { Bad "setup/enable-ssh-windows.ps1 exits 0 (it exited $LASTEXITCODE)" } else { Ok 'setup/enable-ssh-windows.ps1 sets the server up and lets the key in' }

# 2. This user's ssh config: one Host for the loopback, its host key pinned
$sshDir = Join-Path $HOME '.ssh'; [void](New-Item -ItemType Directory -Force $sshDir)
$scan = @(& ssh-keyscan -t ed25519 127.0.0.1 2>$null | Where-Object { $_ -match ' ssh-ed25519 ' })
if (-not $scan.Count) { Bad 'the server answers on 127.0.0.1:22 (ssh-keyscan got nothing)' }
[IO.File]::AppendAllText((Join-Path $sshDir 'known_hosts'), (($scan -join "`n") + "`n"))
[IO.File]::AppendAllText((Join-Path $sshDir 'config'), "`nHost lb-win`n  HostName 127.0.0.1`n  User $($env:USERNAME)`n  IdentityFile $($d -replace '\\', '/')/id`n  IdentitiesOnly yes`n  StrictHostKeyChecking yes`n")
$who = "$(& ssh -o BatchMode=yes lb-win 'Write-Output over-ssh' 2>&1)"
if ($who -match 'over-ssh') { Ok 'the key logs in from the loopback, into PowerShell 7' } else { Bad 'ssh lb-win runs a PowerShell command' $who }

# 3. A project with a clone for each side, and the client's config
$dd = $d -replace '\\', '/'
git init -q --bare "$dd/o.git"; git clone -q "$dd/o.git" "$dd/here" 2>$null
git -C "$dd/here" -c user.email=s@example.com -c user.name=S commit -q --allow-empty -m 'one windows loopback'; git -C "$dd/here" push -q origin HEAD:main
git clone -q -b main "$dd/o.git" "$dd/peer" 2>$null
[IO.File]::WriteAllText("$d\a.json", (@{ self = 'alpha'; peers = @{ beta = @{ ssh = 'lb-win'; os = 'windows'; repo = "$dd/peer" } } } | ConvertTo-Json -Depth 5))
$env:AGENT_BRIDGE_CONFIG = "$d\a.json"; $env:AGENT_BRIDGE_SESSION = 'lead'; $env:AGENT_BRIDGE_DISCOVERY = 'off'
Push-Location "$d\here"
try {
    $o = AB beta ping; if ("$o" -match 'beta up ') { Ok 'ping: the Windows peer side answers' } else { Bad 'ping' $o }
    $o = AB beta run -c 'Write-Output "hello over ssh"'; if ("$o" -match 'hello over ssh') { Ok 'run over ssh' } else { Bad 'run' $o }
    $o = AB beta sync lbw; if ("$o" -match 'worktree ') { Ok 'sync sends a bundle and makes the job worktree' } else { Bad 'sync' $o }
    $o = AB beta job lbw -c 'Write-Output a' -c 'exit 7'; if ($rc -eq 7) { Ok "a job's exit code comes back (the Windows runner)" } else { Bad "job exit code (got $rc, wanted 7)" $o }
    $o = AB beta ls; if ("$o" -match 'job=lbw') { Ok 'ls shows the job' } else { Bad 'ls' $o }
    $o = AB beta msg any --request 'over a real link to Windows'; $id = @($o | Where-Object { $_ -match '^\d{8}T\d{6}-' })[0]
    if ($id -and (Test-Path "$d\peer\.git\agent-bridge-mail\inbox\$id.json")) { Ok "a message is delivered into the clone's mailbox" } else { Bad 'msg' $o }
    $o = AB beta msg any 'for the machine' --machine; $id = @($o | Where-Object { $_ -match '^\d{8}T\d{6}-' })[0]
    if ($id -and (Test-Path (Join-Path $env:LOCALAPPDATA "agent-bridge\mail\inbox\$id.json"))) { Ok "and one into the machine's own mailbox" } else { Bad 'msg --machine' $o }
    $o = AB beta doctor; "--- doctor (shown, not judged)"; @($o) | Select-Object -Last 25 | ForEach-Object { "      $_" }
    $o = AB beta done lbw --force; if ($rc -eq 0) { Ok 'done removes the job' } else { Bad 'done' $o }
}
finally { Pop-Location }
""; "$pass passed, $fail failed"
if ($fail) { exit 1 }
