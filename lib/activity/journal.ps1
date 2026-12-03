# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge activity journal, PowerShell 7 (the twin of lib/activity/journal.sh: the same files, lines and fields).
# One journal per machine, for every project, in %LOCALAPPDATA%\agent-bridge\activity (elsewhere
# ${XDG_STATE_HOME:-~/.local/state}/agent-bridge/activity): events-YYYYMMDD.jsonl (kept 7 days, 20 MB a day at most),
# sessions/<agent>-<id>.json and presence/<origin>.json. Dot-sourced by the client and the hook, and sent ahead of
# lib/peer/windows.ps1 to peers. Writes never fail the caller.

function Get-AbjDir {
    $base = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }) 'agent-bridge' }
    Join-Path $base 'activity'
}
# What could be a secret is masked before anything is written (the same rules as journal.sh's abj_redact)
function Protect-AbjText([string]$s) {
    $s = $s -replace '(?i)((pass(word|wd)?|secret|token|api[_-]?key|access[_-]?key|auth|credentials?|private[_-]?key)["'']?\s*[:=]\s*["'']?)[^\s"''&,;]+', '$1***'
    $s = $s -replace '(?i)(--?(pass(word|wd)?|token|secret|api[_-]?key|access[_-]?token|auth[_-]?token))\s+[^\s-]\S*', '$1 ***'
    $s = $s -replace '(?i)(bearer|basic)\s+[A-Za-z0-9._~+/=-]+', '$1 ***'
    $s = $s -replace '(sk-|sk_live_|sk_test_|rk_live_|pk_live_)[A-Za-z0-9_-]{8,}', '$1***'
    $s = $s -replace 'gh[pousr]_[A-Za-z0-9]{16,}', 'gh*_***'
    $s = $s -replace 'github_pat_[A-Za-z0-9_]{16,}', 'github_pat_***'
    $s = $s -replace 'xox[abprs]-[A-Za-z0-9-]{8,}', 'xox*-***'
    $s = $s -replace 'AKIA[0-9A-Z]{16}', 'AKIA***'
    $s = $s -replace 'AIza[0-9A-Za-z_-]{30,}', 'AIza***'
    $s = $s -replace '-----BEGIN [A-Z ]*PRIVATE KEY-----.*', '-----BEGIN PRIVATE KEY----- ***'
    $s = $s -replace '(://[^/:@\s]+):[^@/\s]+@', '$1:***@'
    $s -replace '[A-Za-z0-9+_-]{40,}={0,2}', '***'
}
# One line of text, at most N characters (default 160), redacted
function Get-AbjShort([string]$s, [int]$Max = 160) {
    $l = (([string]$s) -split "`r?`n", 2)[0] -replace '[\x00-\x08\x0B-\x1F\x7F]', ''
    $l = Protect-AbjText $l
    if ($l.Length -gt $Max) { $l.Substring(0, $Max) } else { $l }
}
function Add-AbjLine([string]$Path, [string]$Line) {
    for ($i = 0; $i -lt 5; $i++) {   # another writer holds the file a moment: try again
        try { $fs = [IO.File]::Open($Path, 'Append', 'Write', 'ReadWrite'); try { $b = [Text.UTF8Encoding]::new($false).GetBytes("$Line`n"); $fs.Write($b, 0, $b.Length) } finally { $fs.Dispose() }; return }
        catch { Start-Sleep -Milliseconds 20 }
    }
}
# Add-AbjEvent <src> <kind> <name> <detail> @{ agent; session; origin; project; branch; exit; dur_s }
function Add-AbjEvent([string]$Src, [string]$Kind, [string]$Name, [string]$Detail, [hashtable]$X = @{}) {
    try {
        $d = Get-AbjDir; if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Force $d) }
        $f = Join-Path $d "events-$((Get-Date).ToString('yyyyMMdd')).jsonl"
        if (-not (Test-Path -LiteralPath $f)) {   # a new day: the journal keeps a week
            Get-ChildItem -LiteralPath $d -Filter 'events-*.jsonl' -File -ErrorAction SilentlyContinue | Where-Object LastWriteTime -lt (Get-Date).AddDays(-7) | Remove-Item -Force -ErrorAction SilentlyContinue
        } elseif ([IO.FileInfo]::new($f).Length -gt 20MB) { return }
        $e = [ordered]@{ v = 1; ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); machine = $(if ($script:AbjMachine) { $script:AbjMachine } else { '?' }); src = $Src; kind = $Kind; name = $Name; detail = $Detail }
        foreach ($k in 'agent', 'session', 'origin', 'project', 'branch', 'job') { if ($X[$k]) { $e[$k] = [string]$X[$k] } }
        foreach ($k in 'exit', 'dur_s') { if ($null -ne $X[$k] -and "$($X[$k])" -match '^-?\d+$') { $e[$k] = [long]$X[$k] } }
        Add-AbjLine $f ($e | ConvertTo-Json -Compress)
    } catch { }
}
function Write-AbjFile([string]$Path, [string]$Text) {
    $t = "$Path.tmp-$PID"; [IO.File]::WriteAllText($t, "$Text`n")
    for ($i = 0; $i -lt 5; $i++) { try { [IO.File]::Move($t, $Path, $true); return } catch { Start-Sleep -Milliseconds 30 } }   # a reader holds it a moment
    Remove-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue
}
# Set-AbjSession <agent> <session id> <state> @{ project; branch; cwd; tool; detail; prompt; started }
function Set-AbjSession([string]$Agent, [string]$Sid, [string]$State, [hashtable]$X = @{}) {
    try {
        if ($Sid -notmatch '^[A-Za-z0-9._-]{1,80}$' -or $Agent -notmatch '^[a-z0-9-]{1,20}$') { return }
        $d = Join-Path (Get-AbjDir) 'sessions'; if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Force $d) }
        $s = [ordered]@{ agent = $Agent; session = $Sid; machine = $(if ($script:AbjMachine) { $script:AbjMachine } else { '?' }); state = $State; updated = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
        foreach ($k in 'project', 'branch', 'name', 'cwd', 'tool', 'detail', 'prompt', 'mode', 'role') { if ($X[$k]) { $s[$k] = [string]$X[$k] } }
        if ($X.started) { $s.started = [long]$X.started }
        Write-AbjFile (Join-Path $d "$Agent-$Sid.json") ($s | ConvertTo-Json -Compress)
    } catch { }
}
# Set-AbjPresence <origin> <session> <op> <project>: another machine used this one just now
function Set-AbjPresence([string]$Origin, [string]$Session, [string]$Op, [string]$Project) {
    try {
        if ($Origin -cnotmatch '^[a-z0-9][a-z0-9-]{0,23}$') { return }
        $d = Join-Path (Get-AbjDir) 'presence'; if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Force $d) }
        Write-AbjFile (Join-Path $d "$Origin.json") ([ordered]@{ origin = $Origin; session = $Session; op = $Op; project = $Project; at = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() } | ConvertTo-Json -Compress)
    } catch { }
}
# Set-AbjJob <origin> <project> <job> <state> @{ session; step; steps; started; exit }: a job on this machine
function Set-AbjJob([string]$Origin, [string]$Project, [string]$Job, [string]$State, [hashtable]$X = @{}) {
    try {
        if ($Origin -cnotmatch '^[a-z0-9][a-z0-9-]{0,23}$' -or $Job -cnotmatch '^[a-z0-9][a-z0-9-]{0,30}$') { return }
        $d = Join-Path (Get-AbjDir) 'jobs'; if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Force $d) }
        $s = [ordered]@{ origin = $Origin; project = $Project; job = $Job; machine = $(if ($script:AbjMachine) { $script:AbjMachine } else { '?' }); state = $State; updated = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
        foreach ($k in 'session', 'step') { if ($X[$k]) { $s[$k] = [string]$X[$k] } }
        foreach ($k in 'started', 'exit', 'steps') { if ($null -ne $X[$k] -and "$($X[$k])" -match '^-?\d+$') { $s[$k] = [long]$X[$k] } }
        Write-AbjFile (Join-Path $d "$Origin-$($Project -replace '[^A-Za-z0-9._-]', '_')-$Job.json") ($s | ConvertTo-Json -Compress)
    } catch { }
}
# Get-AbjSnapshot <since epoch>: NOW, SESSION, PRESENCE, JOB and EVENT lines, as journal.sh's abj_snapshot
function Get-AbjSnapshot([long]$Since = 0) {
    $d = Get-AbjDir; $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    "NOW $now"
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $d 'sessions') -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $t = try { [IO.File]::ReadAllText($f.FullName).Trim() } catch { continue }
        if ($t -match '"updated":(\d+)') { $age = $now - [long]$Matches[1]; if ($age -lt $(if ($t -match '"state":"ended"') { 600 } else { 86400 })) { "SESSION $t" } }
        if ($f.LastWriteTime -lt (Get-Date).AddDays(-1)) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    }
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $d 'presence') -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $t = try { [IO.File]::ReadAllText($f.FullName).Trim() } catch { continue }
        if ($t -match '"at":(\d+)' -and $now - [long]$Matches[1] -lt 86400) { "PRESENCE $t" }
    }
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $d 'jobs') -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $t = try { [IO.File]::ReadAllText($f.FullName).Trim() } catch { continue }
        if ($t -match '"updated":(\d+)') { $age = $now - [long]$Matches[1]; if ($age -lt $(if ($t -match '"state":"(running|queued)"') { 604800 } else { 3600 })) { "JOB $t" } }
        if ($f.LastWriteTime -lt (Get-Date).AddDays(-7)) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    }
    $ev = foreach ($day in (Get-Date).AddDays(-1), (Get-Date)) {
        $f = Join-Path $d "events-$($day.ToString('yyyyMMdd')).jsonl"
        if (-not (Test-Path -LiteralPath $f)) { continue }
        $lines = try { $fs = [IO.File]::Open($f, 'Open', 'Read', 'ReadWrite'); try { ([IO.StreamReader]::new($fs)).ReadToEnd() -split "`n" } finally { $fs.Dispose() } } catch { @() }
        foreach ($l in $lines) { if ($l -match '"ts":(\d+)' -and [long]$Matches[1] -gt $Since) { "EVENT $($l.Trim())" } }
    }
    @($ev) | Select-Object -Last 400
}
