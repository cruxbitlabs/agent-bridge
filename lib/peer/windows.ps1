# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge, peer side for Windows (PowerShell 7).
#
# Never run by hand. A client (bin/agent-bridge or bin/agent-bridge.ps1) sends this file over SSH, after a preamble of
# $AB_* variables, and ends it with `Invoke-AbOp <operation>`. Every operation works only inside this machine's copy of
# the project ($AB_REPO): job worktrees in .claude/worktrees/bridge-<origin>-<job> on branch bridge/<origin>/<job>-wt
# (base bridge/<origin>/<job>), each marked with an "agent-bridge-job" file in its own git dir; build folders
# bridge-<origin>-<job>; job logs and messages in .claude/agent-bridge/. The owner's checkout (its branch, index and
# working tree) is never touched, and nothing without the bridge-<origin>- prefix is ever removed. The one exception is
# checkout_update (the client's update-checkout): it moves origin/<branch> forward and fast-forwards <branch> when
# that branch is checked out with no uncommitted changes to tracked files, and otherwise changes nothing.
# The same operations, variables and output formats as lib/peer/posix.sh.
$ProgressPreference = 'SilentlyContinue'
if ($PSStyle) { $PSStyle.OutputRendering = 'PlainText' }
try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch { }
$global:LASTEXITCODE = 0
$Inv = [Globalization.CultureInfo]::InvariantCulture
if ($AB_REPO -match '^~[/\\]') { $AB_REPO = $HOME + $AB_REPO.Substring(1) }
if ($AB_BUILD_ROOT -match '^~[/\\]') { $AB_BUILD_ROOT = $HOME + $AB_BUILD_ROOT.Substring(1) }
# Set-Box: the mailbox (and the clone) an operation is about, from AB_REPO and AB_MACHINE (also once per mailbox by hold)
function Set-Box {
    $script:Repo = ($AB_REPO -replace '\\', '/').TrimEnd('/')
    $script:Bridge = "$Repo/.claude/agent-bridge"   # job logs, bundles in transit, build folders
    # The mailbox is in the clone's own git folder, where no repository can put a file (without a clone: a folder that
    # isn't there, so nothing is read or made)
    $script:Mail = "$Repo/.git/agent-bridge-mail"
    if ($AB_REPO) { $gd = "$(git -C $Repo rev-parse --git-common-dir 2>$null)" -replace '\\', '/'; if ($gd) { if (-not [IO.Path]::IsPathRooted($gd)) { $gd = "$Repo/$gd" }; $script:Mail = ([IO.Path]::GetFullPath($gd).TrimEnd('\', '/') -replace '\\', '/') + '/agent-bridge-mail' } }
    # Mail that isn't about a project (the client's --machine): this machine's own mailbox, in the user's state folder
    if ($AB_MACHINE) { $script:Mail = ((Join-Path $(if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }) 'agent-bridge' }) 'mail') -replace '\\', '/') }
    $script:ProjName = if ($Repo) { Split-Path -Leaf $Repo } else { '' }
}
Set-Box
$Pfx = $AB_ORIGIN
$Name = $AB_NAME
$script:AbjMachine = $AB_PEER   # this machine, in its activity journal (lib/activity/journal.ps1 comes ahead of this file)
$Pwsh = (Get-Process -Id $PID).Path
$env:GIT_TERMINAL_PROMPT = '0'; $env:GCM_INTERACTIVE = 'never'

function Fail([string]$Message, [int]$Code = 2) { [Console]::Error.WriteLine("peer ${AB_PEER}: $Message"); $script:AbExit = $Code; exit $Code }
function Get-Unb64([string]$s) { if (-not $s) { return '' }; [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s)) }
# The mailbox was in .claude/agent-bridge/ before 0.5: what is there is brought over, file by file (the same as the
# client's Move-OldMail; never from a repository: Invoke-AbOp stops before this when git tracks that folder). Only
# folders this emptied are removed.
function Move-OldMail {
    $old = @('inbox', 'outbox', 'tasks', 'sent', 'archive' | Where-Object { Test-Path -LiteralPath (Join-Path $Bridge $_) })
    if (-not $old.Count -or (Test-Tracked)) { return }
    foreach ($d in 'inbox', 'read', 'archive', 'outbox', 'sent', 'status', 'tasks', 'seq', 'rejected', 'refused', 'acked', 'acks-sent') {
        $o = Join-Path $Bridge $d; if (-not (Test-Path -LiteralPath $o)) { continue }
        $root = (Resolve-Path -LiteralPath $o).Path
        foreach ($f in @(Get-ChildItem -LiteralPath $o -File -Recurse -Force -ErrorAction SilentlyContinue)) {
            $dst = Join-Path (Join-Path $Mail $d) ($f.FullName.Substring($root.Length).TrimStart('\', '/'))
            [void](New-Item -ItemType Directory -Force (Split-Path -Parent $dst))
            if (-not (Test-Path -LiteralPath $dst)) { try { [IO.File]::Move($f.FullName, $dst) } catch { } }
        }
        foreach ($sub in @(Get-ChildItem -LiteralPath $o -Directory -Recurse -Force -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending) + @(Get-Item -LiteralPath $o -Force)) {
            if (-not @(Get-ChildItem -LiteralPath $sub.FullName -Force -ErrorAction SilentlyContinue).Count) { try { [IO.Directory]::Delete($sub.FullName, $false) } catch { } }
        }
    }
    foreach ($f in 'folded.log', 'rejected.log', 'refused.log') { $o = Join-Path $Bridge $f; if (Test-Path -LiteralPath $o) { [IO.File]::AppendAllText((Join-Path $Mail $f), [IO.File]::ReadAllText($o)); [IO.File]::Move($o, (Join-Path $Mail ".old-$f"), $true) } }
}
function Initialize-Bridge {
    if ($AB_MACHINE) { foreach ($d in 'inbox', 'read', 'archive', 'outbox', 'sent', 'status') { if (-not (Test-Path -LiteralPath (Join-Path $Mail $d))) { [void](New-Item -ItemType Directory -Force (Join-Path $Mail $d)) } }; return }
    foreach ($d in 'jobs', 'bundles') { if (-not (Test-Path -LiteralPath "$Bridge/$d")) { [void](New-Item -ItemType Directory -Force "$Bridge/$d") } }
    if (Test-Path -LiteralPath "$Repo/.git") {
        foreach ($d in 'inbox', 'read', 'archive', 'outbox', 'sent', 'status') { if (-not (Test-Path -LiteralPath (Join-Path $Mail $d))) { [void](New-Item -ItemType Directory -Force (Join-Path $Mail $d)) } }
        Move-OldMail
    }
    if (-not (Test-Path -LiteralPath "$Bridge/.gitignore")) {
        [IO.File]::WriteAllText("$Bridge/.gitignore", "# agent-bridge: job logs, messages and bundles. Never committed.`n*`n")
    }
}
function Test-Repo { (Test-Path -LiteralPath "$Repo/.git") }
# The mailbox and the job folders beside it are made here by agent-bridge, never brought in by the repository: a clone
# that tracks files under .claude/agent-bridge could carry planted messages, counters or job results
function Test-Tracked { if (-not $AB_REPO) { return $false }; [bool]@(git -C $Repo ls-files -- .claude/agent-bridge 2>$null | Select-Object -First 1).Count }
$TrackedMsg = "the repository at $Repo tracks files under .claude/agent-bridge/ (git ls-files .claude/agent-bridge lists them). A mailbox is made on each machine, never brought in by a repository, so agent-bridge doesn't use this one. Look at those files; to use a mailbox here, the repository must stop tracking that folder"
function Assert-Repo { if (-not (Test-Repo)) { Fail "no git repo at $Repo (the peer's `"repo`" in the agent-bridge config)" } }
function Get-Wt([string]$n) { "$Repo/.claude/worktrees/bridge-$Pfx-$n" }
function Get-Br([string]$n) { "bridge/$Pfx/$n" }   # the base branch: what the client last synced
function Get-JobDir([string]$n) { "$Bridge/jobs/$Pfx-$n" }
function Get-BuildRoot { if ($AB_BUILD_ROOT) { ($AB_BUILD_ROOT -replace '\\', '/').TrimEnd('/') } else { "$Bridge/build" } }
function Get-BuildDir([string]$n) { "$(Get-BuildRoot)/bridge-$Pfx-$n" }
# A job worktree counts only when git agrees it is a worktree of its own: a leftover folder (after `git worktree prune`,
# say) would make `git -C` fall through to the owner's checkout. And it must be this origin's: on its branch.
function Get-FullSlash([string]$p) { ([IO.Path]::GetFullPath($p) -replace '\\', '/').TrimEnd('/') }
function Test-WtReal([string]$n) {
    $wt = Get-Wt $n
    if (-not (Test-Path -LiteralPath $wt -PathType Container)) { return $false }
    $top = "$(git -C $wt rev-parse --show-toplevel 2>$null)"; $global:LASTEXITCODE = 0
    [bool]$top -and ((Get-FullSlash $top) -ieq (Get-FullSlash $wt))
}
function Test-Wt([string]$n) { # $true = this origin's worktree is there, $false = no folder; anything else fails
    $wt = Get-Wt $n
    if (-not (Test-Path -LiteralPath $wt)) { return $false }
    if (-not (Test-WtReal $n)) { Fail "$wt is a leftover folder, not a git worktree. Look at it, remove it by hand, and sync again" }
    $b = "$(git -C $wt symbolic-ref -q --short HEAD 2>$null)"; $global:LASTEXITCODE = 0
    if ($b -ne "$(Get-Br $n)-wt") { Fail "$wt isn't on $(Get-Br $n)-wt: another machine's job (machine names must not be a dash-prefix of each other), or changed by hand" }
    $true
}
function Assert-JobDir([string]$n) {
    $jd = Get-JobDir $n
    if ((Test-Path -LiteralPath $jd) -and (Read-Text "$jd/origin") -ne $Pfx) { Fail "$jd belongs to another machine (machine names must not be a dash-prefix of each other)" }
}
function Read-Text([string]$p) { if (Test-Path -LiteralPath $p) { ([IO.File]::ReadAllText($p)).Trim() } else { '' } }
# The job's runner is alive: its pid, started at the time recorded with it (a pid is reused after a reboot or a crash,
# often by another pwsh), or, for a job from before pid.start, a pwsh whose command line runs this job's runner.ps1
function Get-ProcStart([int]$Id) { try { (Get-Process -Id $Id -ErrorAction Stop).StartTime.ToUniversalTime().Ticks.ToString($Inv) } catch { '' } }
function Test-JobProcess([string]$jd) {
    $p = Read-Text "$jd/pid"
    if ($p -notmatch '^\d+$') { return $false }
    $proc = Get-Process -Id ([int]$p) -ErrorAction SilentlyContinue
    if (-not $proc -or $proc.ProcessName -ne 'pwsh') { return $false }
    $st = Read-Text "$jd/pid.start"
    if ($st) { return (Get-ProcStart ([int]$p)) -eq $st }
    $cl = try { [string](Get-CimInstance Win32_Process -Filter "ProcessId = $p" -ErrorAction Stop).CommandLine } catch { '' }
    $leaf = Split-Path -Leaf $jd
    ($cl -like '*runner.ps1*') -and ($cl -like "*$leaf*")
}
function Get-JobState([string]$n) {
    $jd = Get-JobDir $n
    if (-not (Test-Path -LiteralPath $jd)) { return 'none' }
    if (Test-Path -LiteralPath "$jd/stopped") { return 'stopped' }
    $e = Read-Text "$jd/exit"
    if ($e -ne '') { return "exit=$e" }
    if (Test-JobProcess $jd) { return 'running' }
    if (Test-Path -LiteralPath "$jd/started") { return 'died' }
    'none'
}
function Get-CodeOf([string]$s) { if ($s -match '^exit=(-?\d+)$') { [int]$Matches[1] } elseif ($s -eq 'stopped') { 143 } else { 125 } }
function Get-Bytes([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return 0L }
    $o = [IO.EnumerationOptions]::new(); $o.RecurseSubdirectories = $true; $o.IgnoreInaccessible = $true
    $o.AttributesToSkip = [IO.FileAttributes]::ReparsePoint
    $s = 0L; foreach ($f in [IO.DirectoryInfo]::new($p).EnumerateFiles('*', $o)) { $s += $f.Length }; $s
}
function Gb([double]$b) { ($b / 1GB).ToString('0.0', $Inv) }
function Get-JobNames {
    $names = @()
    foreach ($d in @(Get-ChildItem -LiteralPath "$Repo/.claude/worktrees" -Directory -Filter "bridge-$Pfx-*" -ErrorAction SilentlyContinue)) {
        $n = $d.Name.Substring("bridge-$Pfx-".Length)
        if ("$(git -C $d.FullName symbolic-ref -q --short HEAD 2>$null)" -eq "$(Get-Br $n)-wt") { $names += $n }
    }
    foreach ($d in @(Get-ChildItem -LiteralPath "$Bridge/jobs" -Directory -Filter "$Pfx-*" -ErrorAction SilentlyContinue)) {
        if ((Read-Text "$($d.FullName)/origin") -eq $Pfx) { $names += $d.Name.Substring($Pfx.Length + 1) }
    }
    $global:LASTEXITCODE = 0
    @($names | Sort-Object -Unique)
}
function Get-JobLine([string]$n, [switch]$Full) {
    $wt = Get-Wt $n
    $st = Get-JobState $n; if ($st -eq 'running' -and (Test-Path -LiteralPath "$(Get-JobDir $n)/queued")) { $st = 'queued' }   # waiting for a slot (max_jobs)
    $s = "job=$n state=$st"
    if (Test-WtReal $n) {
        $ahead = git -C $wt rev-list --count "$(Get-Br $n)..HEAD" 2>$null; if (-not $ahead) { $ahead = '?' }
        $s += " branch=$(git -C $wt branch --show-current) head=$(git -C $wt rev-parse --short HEAD) ahead=$ahead dirty=$(@(git -C $wt status --porcelain 2>$null).Count)"
    } else { $s += ' worktree=none' }
    $steps = @(Get-ChildItem -LiteralPath "$(Get-JobDir $n)/steps" -Filter '*.exit' -File -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { "$($_.BaseName):$(Read-Text $_.FullName)" })
    if ($steps) { $s += " steps=$($steps -join ',')" }
    $s += " build_gb=$(Gb (Get-Bytes (Get-BuildDir $n)))"
    if ($Full) {
        $s += " wt_gb=$(Gb (Get-Bytes $wt))"
        $started = Read-Text "$(Get-JobDir $n)/started"; if ($started) { $s += " started=$started" }
        if (Test-WtReal $n) { $s += ' subject="' + ([string](git -C $wt log -1 --format=%s) -replace '["\\]', '') + '"' }
    }
    $global:LASTEXITCODE = 0
    $s
}
function Get-Unread { @(Get-ChildItem -LiteralPath "$Mail/inbox" -Filter '*.json' -File -ErrorAction SilentlyContinue | Where-Object { -not (Test-Path -LiteralPath "$Mail/read/$($_.BaseName)") }).Count }
function Get-OutboxCount { @(Get-ChildItem -LiteralPath "$Mail/outbox" -Recurse -Filter '*.json' -File -ErrorAction SilentlyContinue).Count }
function Get-DriveFree([string]$p) {
    try { $q = (Resolve-Path -LiteralPath $p -ErrorAction Stop).Path } catch { $q = $p }
    (Get-PSDrive -Name ($q.Substring(0, 1)) -ErrorAction SilentlyContinue).Free
}
function Get-SlotsUsed {   # max_jobs slots held right now (a lock file that can't be opened is held)
    $sd = Join-Path $env:TEMP 'agent-bridge-slots'; $n = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $sd -Filter '*.lock' -File -ErrorAction SilentlyContinue)) { try { $h = [IO.File]::Open($f.FullName, 'Open', 'ReadWrite', 'None'); $h.Dispose() } catch { $n++ } }
    $n
}
# What this machine can build with (posix.sh's ab_caps: read it): only when the asker's client asks (AB_CAPS=full; a
# safe link's serve would set safe, a messages-only one nothing). Presence only, in one pass over PATH (Get-Command per
# name would scan PATH x PATHEXT each time), kept for 10 minutes in the state folder.
function Get-AbCaps {
    $tier = [string](Get-Variable AB_CAPS -ValueOnly -ErrorAction SilentlyContinue); if ($tier -cnotin 'full', 'safe') { return $null }
    $sd = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $HOME '.agent-bridge' }
    $cf = Join-Path $sd "caps-$tier.txt"
    if ((Test-Path -LiteralPath $cf) -and ((Get-Date) - (Get-Item -LiteralPath $cf).LastWriteTime).TotalMinutes -lt 10) { $v = ([IO.File]::ReadAllText($cf)).Trim(); if ($v -cmatch '\A[a-z,-]{1,200}\z') { return $v } }
    $want = @('cargo', 'go', 'node', 'dotnet', 'docker', 'python', 'nvidia-smi'); $found = @{}
    foreach ($d in @(([string]$env:PATH) -split ';' | Where-Object { $_ -and $_ -notmatch '\\WindowsApps\\?$'})) {   # (WindowsApps holds python.exe stubs that open the Store)
        foreach ($n in $want) { if (-not $found.ContainsKey($n) -and (Test-Path -LiteralPath (Join-Path $d "$n.exe") -PathType Leaf)) { $found[$n] = $true } }
    }
    $c = @(foreach ($n in 'cargo', 'go', 'node', 'dotnet', 'docker') { if ($found[$n] -and -not ($n -eq 'docker' -and $tier -eq 'safe')) { $n } })
    if ($found['python']) { $c += 'python' }; if ($found['nvidia-smi']) { $c += 'nvidia' }
    $v = if ($c.Count) { $c -join ',' } else { '-' }
    try { [void](New-Item -ItemType Directory -Force $sd); [IO.File]::WriteAllText($cf, $v) } catch { }
    $v
}
function Get-MachineLine {
    $os = Get-CimInstance Win32_OperatingSystem
    $cpu = [int]((Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average)
    $commitLimit = $os.TotalVirtualMemorySize * 1KB; $commitUsed = $commitLimit - $os.FreeVirtualMemory * 1KB
    $procs = @(Get-Process -Name cargo, rustc, link, node -ErrorAction SilentlyContinue)
    $count = { param($n) @($procs | Where-Object ProcessName -eq $n).Count }
    $rustc = & $count 'rustc'
    $running = @(Get-JobNames | Where-Object { (Get-JobState $_) -eq 'running' }).Count
    $load = if ($cpu -ge 70 -or $commitUsed / $commitLimit -ge 0.85) { 'heavy' } elseif ($cpu -ge 20 -or $rustc -gt 0) { 'busy' } else { 'idle' }
    $root = Get-BuildRoot; if (-not (Test-Path -LiteralPath $root)) { $root = $Repo }
    # More of the machine, for status and pick (the same keys as on macOS/Linux): load, power, heat, GPU, uptime, top
    $th = [Environment]::ProcessorCount
    $q = try { [int](Get-CimInstance Win32_PerfFormattedData_PerfOS_System -ErrorAction Stop).ProcessorQueueLength } catch { 0 }
    $l1 = ([double]$cpu / 100 * $th + $q).ToString('0.00', $Inv)
    $batt = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
    $ac = if (-not $batt.Count) { 1 } elseif (@($batt | Where-Object { $_.BatteryStatus -in 2, 6, 7, 8, 9, 11 }).Count) { 1 } else { 0 }
    $bat = if ($batt.Count) { [int]($batt | Measure-Object EstimatedChargeRemaining -Average).Average } else { '-' }
    $thr = try { $pi = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1; if ($pi.CurrentClockSpeed -and $pi.MaxClockSpeed -and $pi.CurrentClockSpeed -lt 0.6 * $pi.MaxClockSpeed -and $cpu -ge 50) { 1 } else { 0 } } catch { '-' }
    $gu = '-'; $gmu = '-'; $gmt = '-'
    if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
        $g = "$(& nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>$null | Select-Object -First 1)" -split ',\s*'
        if ($g.Count -ge 3) { $gu = [int]$g[0]; $gmu = ([double]$g[1] / 1024).ToString('0.0', $Inv); $gmt = ([double]$g[2] / 1024).ToString('0.0', $Inv) }
    }
    $top = (@(Get-Process -ErrorAction SilentlyContinue | Sort-Object CPU -Descending | Select-Object -First 3 | ForEach-Object { "$($_.ProcessName -replace '[^A-Za-z0-9._-]', ''):$([int]$_.CPU)s" }) -join ',')
    $extra = "load1=$l1 load5=- load15=- ac=$ac battery_pct=$bat throttled=$thr gpu_util=$gu gpu_mem_used_gb=$gmu gpu_mem_total_gb=$gmt build_free_gb=$(Gb (Get-DriveFree $root)) uptime_h=$([long]([Environment]::TickCount64 / 3600000)) max_jobs=$(if ($AB_MAX_JOBS) { $AB_MAX_JOBS } else { '-' }) slots_used=$(Get-SlotsUsed) top=$(if ($top) { $top } else { '-' })$(if ($caps = Get-AbCaps) { " caps=$caps" })"
    "host=$AB_PEER os=windows name=$env:COMPUTERNAME cpu_pct=$cpu threads=$([Environment]::ProcessorCount) ram_total_gb=$(Gb ($os.TotalVisibleMemorySize * 1KB)) ram_free_gb=$(Gb ($os.FreePhysicalMemory * 1KB)) commit_used_gb=$(Gb $commitUsed) commit_limit_gb=$(Gb $commitLimit) disk_free_gb=$(Gb (Get-DriveFree $root)) cargo=$(& $count 'cargo') rustc=$rustc link=$(& $count 'link') node=$(& $count 'node') jobs_running=$running load=$load unread=$(Get-Unread) outbox=$(Get-OutboxCount) cores=$th $extra"
}
function Get-WhoLines {
    $now = [DateTimeOffset]::Now.ToUnixTimeSeconds()
    foreach ($f in @(Get-ChildItem -LiteralPath "$Mail/status" -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        # -DateKind is 7.5+: on 7.4 the plain parse (these fields are no dates anyway)
        $t = try { [IO.File]::ReadAllText($f.FullName) } catch { continue }
        $s = try { $t | ConvertFrom-Json -DateKind String } catch [System.Management.Automation.ParameterBindingException] { try { $t | ConvertFrom-Json } catch { $null } } catch { $null }
        if (-not $s) { continue }
        $age = [int][Math]::Floor(($now - [long]$s.updated_epoch) / 60)
        "who=$($s.session) host=$($s.host) age_min=$age$(if ($age -gt 120) { ' stale=1' }) branch=$($s.branch) doing=$(ConvertTo-Json -Compress ([string]$s.doing))"
    }
}
# The client checks for commits it hasn't fetched first (done, clean); AB_FORCE=1 also removes uncommitted changes
function Remove-BridgeJob([string]$n) {
    if ((Get-JobState $n) -eq 'running') { Fail "job '$n' is still running; stop it first (agent-bridge $AB_PEER stop $n)" }
    $wt = Get-Wt $n
    Assert-JobDir $n
    if (Test-Wt $n) {
        if ($AB_FORCE -eq '1') { git -C $Repo worktree remove --force $wt }
        else {
            if (git -C $wt status --porcelain) { Fail "$wt has uncommitted changes; not removing it (--force removes them)" }
            git -C $Repo worktree remove $wt
        }
        if ($LASTEXITCODE) { Fail "git worktree remove $wt failed" }
    }
    foreach ($b in "$(Get-Br $n)-wt", (Get-Br $n)) { git -C $Repo branch -D $b 2>$null | Out-Null }
    foreach ($p in (Get-BuildDir $n), (Get-JobDir $n), "$Bridge/bundles/$Pfx-$n.bundle", "$Bridge/bundles/$Pfx-$n-back.bundle") {
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
    }
    $global:LASTEXITCODE = 0
    "Removed $AB_PEER's worktree, branches, build folder and job log for '$n'."
}
# Print a growing log until $Alive says the writer is gone (then one last read)
function Watch-Log([string]$Log, [scriptblock]$Alive, [long]$From = 0) {
    $pos = $From; $dec = [Text.Encoding]::UTF8.GetDecoder(); $buf = [byte[]]::new(65536); $chars = [char[]]::new(65538)
    while ($true) {
        $writing = & $Alive
        if (Test-Path -LiteralPath $Log) {
            $fs = [IO.FileStream]::new($Log, 'Open', 'Read', 'ReadWrite, Delete')
            try {
                $fs.Position = $pos
                while (($n = $fs.Read($buf, 0, $buf.Length)) -gt 0) { $pos += $n; $c = $dec.GetChars($buf, 0, $n, $chars, 0); [Console]::Out.Write($chars, 0, $c) }
            } finally { $fs.Dispose() }
            [Console]::Out.Flush()
        }
        if (-not $writing) { break }
        Start-Sleep -Milliseconds 500
    }
}
# Starts a process outside this SSH session (WMI): a child of sshd dies with the session, and ssh.exe hangs inside one
# (with no window: WMI gives a new process a console of its own, a window on the owner's desktop for every job)
function Start-Detached([string]$CommandLine, [string]$Dir) {
    $su = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0 }   # (SW_HIDE)
    $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $CommandLine; CurrentDirectory = $Dir; ProcessStartupInformation = $su }
    if ($r.ReturnValue -ne 0) { Fail "couldn't start a process (Win32_Process.Create returned $($r.ReturnValue))" 1 }
    $r.ProcessId
}
# The job's steps: '# step: <title>' lines start one; text before the first is a prelude every step runs first.
# Without step lines the whole script is one step, 'main'.
function Split-Steps([string]$Code) {
    $pre = [Text.StringBuilder]::new(); $steps = [Collections.Generic.List[object]]::new(); $cur = $null
    foreach ($line in (($Code -replace "`r", '') -split "`n")) {
        if ($line -cmatch '^#\s*step:\s*(.*?)\s*$') { $cur = [pscustomobject]@{ Title = $Matches[1]; Body = [Text.StringBuilder]::new() }; $steps.Add($cur) }
        elseif ($cur) { [void]$cur.Body.AppendLine($line) } else { [void]$pre.AppendLine($line) }
    }
    if (-not $steps.Count) { $steps.Add([pscustomobject]@{ Title = 'main'; Body = $pre }); $pre = [Text.StringBuilder]::new() }
    $i = 0
    foreach ($s in $steps) {
        $i++; $slug = ($s.Title.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
        if ($slug.Length -gt 30) { $slug = $slug.Substring(0, 30).Trim('-') }; if (-not $slug) { $slug = 'step' }
        [pscustomobject]@{ Id = ('{0:00}-{1}' -f $i, $slug); Text = $pre.ToString() + $s.Body.ToString() }
    }
}

# An agent on demand (E3, job --agent claude|codex): one step, "agent", that runs this machine's own agent CLI headless
# in the job's worktree, with the prompt on its stdin (never on a command line), in its normal permission mode (never
# a bypass: what needs a person's approval is refused, as no one is there to give it), for at most AB_AGENT_TIMEOUT
# seconds (2 hours). Only over a full link: serve never passes AB_AGENT.
function Get-AgentScript([string]$Jd, [string]$Agent) {
    $t = [string](Get-Variable AB_AGENT_TIMEOUT -ValueOnly -ErrorAction SilentlyContinue); if (-not $t) { $t = '7200' }
    $argl = switch -CaseSensitive ($Agent) { 'claude' { "'-p', '--output-format', 'text'" } 'codex' { "'exec', '-'" } default { Fail '--agent is claude or codex' } }
    if ($t -cnotmatch '\A[0-9]{2,5}\z' -or [int]$t -lt 60 -or [int]$t -gt 86400) { Fail 'AB_AGENT_TIMEOUT is 60 to 86400 seconds' }
    $p = Get-Unb64 ([string](Get-Variable AB_AGENT_PROMPT -ValueOnly -ErrorAction SilentlyContinue))
    if (-not $p) { Fail 'an agent job needs a prompt' }
    if ([Text.Encoding]::UTF8.GetByteCount($p) -gt 65536) { Fail 'the prompt is larger than 64 KB' }
    [IO.File]::WriteAllText("$Jd\prompt.txt", $p)
    $pf = "$Jd\prompt.txt" -replace "'", "''"
    @"
# step: agent
`$cli = Get-Command $Agent -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not `$cli) { [Console]::Error.WriteLine('$Agent is not installed on $AB_PEER'); exit 127 }
`$psi = [Diagnostics.ProcessStartInfo]::new(`$cli.Source); `$psi.CreateNoWindow = `$true; foreach (`$a in @($argl)) { `$psi.ArgumentList.Add(`$a) }
`$psi.UseShellExecute = `$false; `$psi.RedirectStandardInput = `$true; `$psi.WorkingDirectory = (Get-Location).Path
`$pr = [Diagnostics.Process]::Start(`$psi)
`$in = [IO.File]::OpenRead('$pf'); try { `$in.CopyTo(`$pr.StandardInput.BaseStream) } finally { `$in.Close(); `$pr.StandardInput.Close() }
if (-not `$pr.WaitForExit($t * 1000)) { `$pr.Kill(`$true); [Console]::Error.WriteLine('$Agent ran past its $t s'); exit 124 }
exit `$pr.ExitCode
"@
}
# Closing the lid while a job runs (lib/peer/posix.sh says why): while any job runs here, the lid action on AC power is
# "Do nothing", and the owner's own again after the last one. On battery Windows uses its other value, so the lid
# sleeps the machine as usual: a closed laptop in a bag must not run hot on its battery. No elevation: the active power
# plan is the account's to change. A hold file per running job ("<pid> <start ticks>"), and "orig" (the plan and the
# owner's value) while agent-bridge holds it. Each job checks again as it runs; status, doctor, stop and the next job
# undo a hold that no running job keeps (a crash, a stop, a power cut). powercfg's words are localized: only its GUIDs
# and 0x values are read. The runner gets these as lid.ps1 (Op-JobStart).
function Get-AbLidDir { Join-Path $env:LOCALAPPDATA 'agent-bridge\lid' }
function Test-AbLid { [bool](Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue) }   # a laptop
function Get-AbLidScheme { $m = [regex]::Match((powercfg /getactivescheme 2>$null | Out-String), '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'); if ($m.Success) { $m.Value } }
function Get-AbLidAc([string]$Scheme) { # the plan's lid action on AC power: 0 nothing, 1 sleep, 2 hibernate, 3 shut down
    $h = [regex]::Matches((powercfg /qh $Scheme SUB_BUTTONS LIDACTION 2>$null | Out-String), '0x[0-9a-fA-F]{8}')   # (the AC value, then the DC one)
    if ($h.Count -ge 2) { [Convert]::ToInt32($h[$h.Count - 2].Value, 16) }
}
function Set-AbLidAc([string]$Scheme, [int]$Value) {
    powercfg /setacvalueindex $Scheme SUB_BUTTONS LIDACTION $Value 2>$null | Out-Null
    $ok = $LASTEXITCODE -eq 0
    if ((Get-AbLidScheme) -eq $Scheme) { powercfg /setactive $Scheme 2>$null | Out-Null }   # (applies it; a plan the owner left since stays inactive)
    $ok
}
function Sync-AbLid { # holds or releases the lid for the jobs running now; returns 'held', 'released' or nothing
    $d = Get-AbLidDir; if (-not (Test-Path -LiteralPath $d)) { return }
    $want = $false
    foreach ($f in @(Get-ChildItem -LiteralPath $d -Filter 'hold-*' -File -ErrorAction SilentlyContinue)) {
        $p = @(([IO.File]::ReadAllText($f.FullName)).Trim() -split ' ')
        $alive = $false
        try { $alive = (Get-Process -Id ([int]$p[0]) -ErrorAction Stop).StartTime.ToUniversalTime().Ticks.ToString([Globalization.CultureInfo]::InvariantCulture) -eq $p[1] } catch { }
        if ($alive) { $want = $true } else { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    }
    $orig = Join-Path $d 'orig'
    if ($want -and -not (Test-Path -LiteralPath $orig)) {
        $s = Get-AbLidScheme; if (-not $s) { return }
        $v = Get-AbLidAc $s; if ($null -eq $v -or $v -eq 0) { return }   # (the lid does nothing on AC already)
        [IO.File]::WriteAllText($orig, "$s $v")
        if (Set-AbLidAc $s 0) { 'held' } else { Remove-Item -LiteralPath $orig -Force -ErrorAction SilentlyContinue }
    } elseif (-not $want -and (Test-Path -LiteralPath $orig)) {
        $o = @(([IO.File]::ReadAllText($orig)).Trim() -split ' ')
        if ($o.Count -eq 2 -and $o[1] -match '^[0-3]$' -and (Get-AbLidAc $o[0]) -eq 0) { [void](Set-AbLidAc $o[0] ([int]$o[1])) }   # (unless the owner changed it meanwhile)
        Remove-Item -LiteralPath $orig -Force -ErrorAction SilentlyContinue; 'released'
    }
}
function Get-AbLidScript { # these functions, for the runner
    (@('Get-AbLidDir', 'Test-AbLid', 'Get-AbLidScheme', 'Get-AbLidAc', 'Set-AbLidAc', 'Sync-AbLid') | ForEach-Object { "function $_ {$((Get-Command $_).ScriptBlock)}" }) -join "`n"
}

function Op-JobStart {
    Assert-Repo
    $wt = Get-Wt $Name
    if (-not (Test-Wt $Name)) { Fail "no worktree for job '$Name' on ${AB_PEER}: run agent-bridge $AB_PEER sync $Name first" }
    Assert-JobDir $Name
    if ((Get-JobState $Name) -eq 'running') { Fail "job '$Name' is still running on ${AB_PEER}: agent-bridge $AB_PEER wait $Name (or stop $Name)" }
    Initialize-Bridge
    $jd = Get-JobDir $Name
    if (Test-Path -LiteralPath $jd) { Remove-Item -LiteralPath $jd -Recurse -Force }
    [void](New-Item -ItemType Directory -Force "$jd/steps")
    [void](New-Item -ItemType Directory -Force (Get-BuildDir $Name))
    [IO.File]::WriteAllText("$(Get-BuildDir $Name)/.agent-bridge-origin", $Pfx)   # the sweep removes only build folders marked with its origin
    $jdWin = (Resolve-Path -LiteralPath $jd).Path
    $agent = [string](Get-Variable AB_AGENT -ValueOnly -ErrorAction SilentlyContinue)
    $user = if ($agent) { Get-AgentScript $jdWin $agent } else { Get-Unb64 $AB_USER_B64 }   # (job --agent: this machine's own agent CLI, headless)
    $steps = @(Split-Steps $user)
    foreach ($s in $steps) { [IO.File]::WriteAllText("$jd/steps/$($s.Id).ps1", $s.Text) }
    $envMap = [ordered]@{}
    foreach ($kv in ((Get-Unb64 $AB_ENV_B64) -split "`n")) { if ($kv -match '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') { $envMap[$Matches[1]] = $Matches[2] } }
    $job = [ordered]@{ name = $Name; origin = $Pfx; peer = $AB_PEER; wt = $wt; build = (Get-BuildDir $Name); bridge = $Bridge; mail = $Mail
        bg = ($AB_BG -eq '1'); session = $AB_SESSION; reply_to = $AB_REPLY_TO; fail_fast = ($AB_FAIL_FAST -eq '1'); task = $AB_TASK; task_floor = $(if (Get-Variable AB_TASK_FLOOR -ErrorAction SilentlyContinue) { [string]$AB_TASK_FLOOR } else { '0' }); max_jobs = $AB_MAX_JOBS
        steps = @($steps | ForEach-Object Id); env = $envMap
        cargo_target = ($AB_CARGO_TARGET -ne '0'); jobs = $AB_JOBS; started = (Get-Date -Format o); project = $ProjName
        expect = @((Get-Unb64 $AB_EXPECT_B64) -split "`n" | Where-Object { $_ })
        local_appdata = $env:LOCALAPPDATA }   # (the runner starts through WMI, with the account's default environment)
    [IO.File]::WriteAllText("$jd/job.json", ($job | ConvertTo-Json -Depth 4))
    [IO.File]::WriteAllText("$jd/origin", $Pfx)
    [IO.File]::WriteAllText("$jd/user.ps1", $user)
    [IO.File]::WriteAllText("$jd/runner.ps1", (Get-Unb64 $AB_F_RUNNER))
    [IO.File]::WriteAllText("$jd/step.ps1", (Get-Unb64 $AB_F_STEP))
    [IO.File]::WriteAllText("$jd/summary.ps1", (Get-Unb64 $AB_F_SUMMARY))
    [IO.File]::WriteAllText("$jd/journal.ps1", (Get-Unb64 $AB_F_JOURNAL))   # the runner writes the job's progress into this machine's journal
    [IO.File]::WriteAllText("$jd/lid.ps1", (Get-AbLidScript))   # ...and holds the lid with these (a hold an earlier job left is undone first)
    try { [void](Sync-AbLid) } catch { }
    [IO.File]::WriteAllText("$jd/log.txt", '')
    [IO.File]::WriteAllText("$jd/started", (Get-Date -Format o))
    $procId = Start-Detached "`"$Pwsh`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$jdWin\runner.ps1`"" $jdWin
    [IO.File]::WriteAllText("$jd/pid", "$procId")
    $st = Get-ProcStart ([int]$procId); if ($st) { [IO.File]::WriteAllText("$jd/pid.start", $st) }
    if ($AB_BG -eq '1') {
        "[$AB_PEER job $Name] started in the background: pid=$procId steps=$($job.steps -join ',') log=$jd/log.txt"
        "[$AB_PEER job $Name] agent-bridge $AB_PEER logs $Name --follow | wait $Name | stop $Name. A done message comes to your inbox."
        return
    }
    Start-Sleep -Milliseconds 300
    Watch-Log "$jd/log.txt" { (Get-JobState $Name) -eq 'running' }
    exit (Get-CodeOf (Get-JobState $Name))
}

function Op-Check {
    Assert-Repo
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    "${AB_PEER}: $env:COMPUTERNAME | $($cpu.Name.Trim()) | $($cpu.NumberOfCores) cores / $($cpu.NumberOfLogicalProcessors) threads | $(Gb (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory) GB RAM | Windows $([Environment]::OSVersion.Version)"
    $root = Get-BuildRoot; if (-not (Test-Path -LiteralPath $root)) { $root = $Repo }
    "Build folder: $(Get-BuildRoot), free $(Gb (Get-DriveFree $root)) GB"
    Set-Location -LiteralPath $Repo   # in the repo, so pinned toolchains (rust-toolchain.toml, .nvmrc, ...) answer
    foreach ($c in 'git --version', 'cargo --version', 'node --version', 'python --version') {
        $o = try { & ([scriptblock]::Create("$c 2>&1")) | Select-Object -First 1 } catch { 'missing' }; "  $c => $o" }
    "Repo ${Repo}: " + (git -C $Repo status -sb | Select-Object -First 1) + ' ' + (git -C $Repo log --oneline -1)
    "Jobs from $Pfx on ${AB_PEER}: $((Get-JobNames) -join ', ')"
    if (Test-Path -LiteralPath $Mail) { "$AB_PEER inbox: $(Get-Unread) unread" }
    $global:LASTEXITCODE = 0
}

function Op-Doctor {
    function Say([string]$s, [string]$m) { '{0,-5} {1}' -f $s, $m }
    Say ok "login as $env:USERNAME on $env:COMPUTERNAME, pwsh $($PSVersionTable.PSVersion)"
    if ($PSVersionTable.PSVersion -lt [version]'7.4') { Say FAIL "PowerShell $($PSVersionTable.PSVersion) here: jobs need 7.4 or later (before it, a failing native command doesn't stop a step). winget upgrade Microsoft.PowerShell" }
    # No repo for this project here yet (the client says why): nothing below may be made at a path built from an empty
    # one (that would be C:\.claude)
    $noRepo = -not $AB_REPO
    if ($noRepo) { Say warn "no repo for this project on $AB_PEER yet: its repo, bridge folder, build folder and outbox aren't checked" }
    elseif (Test-Repo) {
        Say ok "repo ${Repo}: $(git -C $Repo log --oneline -1)"
        if ($AB_ROOT_COMMIT) { git -C $Repo cat-file -e "$AB_ROOT_COMMIT^{commit}" 2>$null; if ($LASTEXITCODE) { Say FAIL "the repo at $Repo doesn't have this project's first commit: it's another project, or a shallow clone" } }
        git -C $Repo check-ignore -q ".claude/worktrees/bridge-$Pfx-x" 2>$null
        if ($LASTEXITCODE) { Say warn "$Repo doesn't ignore .claude/worktrees/: the owner's 'git status' there lists job worktrees as untracked (add it to .gitignore or .git/info/exclude)" }
        if (Test-Tracked) { Say FAIL $TrackedMsg }
        $ac = "$(git -C $Repo config core.autocrlf)"
        if ($ac -eq 'true') { Say warn "core.autocrlf=true here: files check out with CRLF; a test that compares committed files byte for byte needs '-text' in .gitattributes" }
    } else { Say FAIL "no git repo at $Repo (the peer's `"repo`" in the agent-bridge config)" }
    if (-not $noRepo) {
        try { Initialize-Bridge; $t = "$Bridge/.doctor-$PID"; [IO.File]::WriteAllText($t, 'x'); Remove-Item -LiteralPath $t; Say ok "bridge folder writable: $Bridge" } catch { Say FAIL "can't write ${Bridge}: $_" }
        $root = Get-BuildRoot
        try { [void](New-Item -ItemType Directory -Force $root); $free = Get-DriveFree $root
            if ($free -lt 20GB) { Say warn "only $(Gb $free) GB free for builds ($root)" } else { Say ok "build folder ${root}: $(Gb $free) GB free" }
        } catch { Say FAIL "build folder $root isn't usable: $_" }
    }
    foreach ($t in 'git', 'ssh') { if (Get-Command $t -ErrorAction SilentlyContinue) { Say ok "has $t" } else { Say FAIL "missing $t" } }
    $shell = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -ErrorAction SilentlyContinue).DefaultShell
    if ($shell -like '*pwsh*') { Say ok "sshd's default shell: $shell" } else { Say warn "sshd's default shell isn't pwsh ($shell); setup/enable-ssh-windows.ps1 sets it" }
    $commit = Get-CimInstance Win32_OperatingSystem
    Say ok "commit limit $(Gb ($commit.TotalVirtualMemorySize * 1KB)) GB, $([Environment]::ProcessorCount) threads (if builds fail with os error 1455, the commit limit ran out: cap parallel jobs with `"jobs`" in the peer config)"
    $st = powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE 2>$null | Select-String 'Current AC' | ForEach-Object { [Convert]::ToInt32(($_.Line -split ':')[1].Trim(), 16) }
    $hi = powercfg /query SCHEME_CURRENT SUB_SLEEP HIBERNATEIDLE 2>$null | Select-String 'Current AC' | ForEach-Object { [Convert]::ToInt32(($_.Line -split ':')[1].Trim(), 16) }
    foreach ($x in @(@('sleeps', $st), @('hibernates', $hi))) { if ($x[1]) { Say warn "$AB_PEER $($x[0]) after $([int]($x[1] / 60)) min idle (on AC); jobs keep it awake while they run, but between jobs it may be unreachable" } }
    if (Test-Path -LiteralPath (Join-Path (Get-AbLidDir) 'orig')) { try { [void](Sync-AbLid) } catch { } }   # (a lid hold no running job keeps is undone)
    if (Test-AbLid) { Say ok "the lid may close during a job: $AB_PEER keeps running it on AC power (on battery, closing the lid sleeps it)" }
    if (-not $noRepo) {
        $n = Get-OutboxCount
        if ($n) { Say warn "$n message(s) wait in $AB_PEER's outbox (agent-bridge $AB_PEER exchange)" } else { Say ok 'outbox empty' }
    }
    "OUTBOXES=" + $(if ($noRepo) { '' } else { (@(Get-ChildItem -LiteralPath "$Mail/outbox" -Directory -ErrorAction SilentlyContinue) | ForEach-Object Name) -join ' ' })
    # (nothing goes back from here by itself: the asking machine's watch takes done messages from this outbox)
    Say ok "done messages for $Pfx wait in this outbox until its watch (a long poll), exchange or wait-reply takes them"
    "EPOCH=$([DateTimeOffset]::Now.ToUnixTimeSeconds())"; "AB_VER=$(Get-AbInstalledVersion)"
    $global:LASTEXITCODE = 0
}

function Op-Status {
    Assert-Repo; Get-MachineLine; foreach ($n in Get-JobNames) { Get-JobLine $n }; Get-WhoLines
    if (Test-Path -LiteralPath (Join-Path (Get-AbLidDir) 'orig')) { try { [void](Sync-AbLid) } catch { } }   # (a lid hold no running job keeps is undone)
}

# The job worktree as it is now, so the client can refuse to overwrite commits it hasn't fetched
function Get-WtReport {
    $wt = Get-Wt $Name
    Assert-JobDir $Name
    if (Test-Wt $Name) {
        "WT_HEAD=$(git -C $wt rev-parse HEAD)"
        $a = git -C $wt rev-list --count "$(Get-Br $Name)..HEAD" 2>$null; "WT_AHEAD=$(if ($a) { $a } else { '?' })"
        "WT_DIRTY=$(@(git -C $wt status --porcelain).Count)"
    } else { 'WT_HEAD=none'; 'WT_AHEAD=0'; 'WT_DIRTY=0' }
    $global:LASTEXITCODE = 0
}
function Op-SyncPrep {
    Assert-Repo
    if ((Get-JobState $Name) -eq 'running') { Fail "job '$Name' is running on $AB_PEER; wait for it or stop it before syncing" }
    Initialize-Bridge
    Remove-Item -LiteralPath "$Bridge/bundles/$Pfx-$Name.bundle" -ErrorAction SilentlyContinue
    if ($AB_FETCH -ne '0') {
        # Over an ssh remote git would run ssh.exe inside this SSH session, where it hangs: skip it then
        $url = "$(git -C $Repo remote get-url origin 2>$null)"
        if (-not $LASTEXITCODE -and $url -notmatch '^(ssh://|[^/:]+@[^/:]+:)') {
            $j = Start-Job { param($r) git -C $r fetch -q origin 2>$null } -ArgumentList $Repo
            if (-not (Wait-Job $j -Timeout 120)) { Stop-Job $j }
            Remove-Job $j -Force
        }
    }
    git -C $Repo cat-file -e "$AB_SHA^{commit}" 2>$null; "HAVE_SHA=$(if ($LASTEXITCODE) { 0 } else { 1 })"
    Get-Have 'HEAD', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main', 'refs/remotes/origin/master', 'refs/heads/main', 'refs/heads/master', "refs/heads/$(Get-Br $Name)", "refs/heads/$(Get-Br $Name)-wt"
    Get-WtReport
}
# HAVE <commit> for each of these refs that exists here, once each: what the client cuts its bundles against
function Get-Have([string[]]$Refs) {
    $seen = @{}
    foreach ($r in $Refs) {
        $h = "$(git -C $Repo rev-parse -q --verify "$r^{commit}" 2>$null)".Trim()
        if ($h -and -not $seen.ContainsKey($h)) { $seen[$h] = 1; "HAVE $h" }
    }
    $global:LASTEXITCODE = 0
}

# update-checkout: the owner's checkout as it is, then (with the client's bundle) origin/<branch> forward and a
# fast-forward of <branch> to the commit the client sent, only when it's checked out and clean
function Assert-Branch { if ($AB_BRANCH -notmatch '^[A-Za-z0-9._/-]+$' -or $AB_BRANCH.StartsWith('-') -or $AB_BRANCH.Contains('..')) { Fail "not a branch name: '$AB_BRANCH'" } }
function Op-CheckoutPrep {
    Assert-Repo; Assert-Branch; Initialize-Bridge
    Remove-Item -LiteralPath "$Bridge/bundles/$Pfx-checkout.bundle" -ErrorAction SilentlyContinue
    Get-Have "refs/remotes/origin/$AB_BRANCH", "refs/heads/$AB_BRANCH", 'HEAD'
    $o = "$(git -C $Repo rev-parse -q --verify "refs/remotes/origin/$AB_BRANCH^{commit}" 2>$null)".Trim(); "ORIGIN=$(if ($o) { $o } else { 'none' })"
    "BRANCH=$("$(git -C $Repo symbolic-ref -q --short HEAD 2>$null)".Trim())"
    $h = "$(git -C $Repo rev-parse -q --verify HEAD 2>$null)".Trim(); "HEADSHA=$(if ($h) { $h } else { 'none' })"
    "DIRTY=$(@(git -C $Repo status --porcelain --untracked-files=no 2>$null).Count)"
    $global:LASTEXITCODE = 0
}
function Op-CheckoutUpdate {
    Assert-Repo; Assert-Branch
    $b = "$Bridge/bundles/$Pfx-checkout.bundle"; $o = "refs/remotes/origin/$AB_BRANCH"
    if (Test-Path -LiteralPath $b) {
        git -C $Repo fetch -q $b $AB_TMPREF
        $c = $LASTEXITCODE; Remove-Item -LiteralPath $b
        if ($c) { Fail 'git fetch from the bundle failed' }
    }
    git -C $Repo cat-file -e "$AB_SHA^{commit}" 2>$null
    if ($LASTEXITCODE) { Fail "$AB_PEER doesn't have $AB_SHA" }
    $cur = "$(git -C $Repo rev-parse -q --verify "$o^{commit}" 2>$null)".Trim(); $global:LASTEXITCODE = 0
    $fwd = -not $cur
    if ($cur -and $cur -ne $AB_SHA) { git -C $Repo merge-base --is-ancestor $cur $AB_SHA; $fwd = -not $LASTEXITCODE }
    if ($cur -eq $AB_SHA) { }
    elseif ($fwd) { git -C $Repo update-ref -m "agent-bridge update-checkout from $Pfx" $o $AB_SHA "$cur"; if ($LASTEXITCODE) { Fail "couldn't update origin/$AB_BRANCH" } }
    else { "origin/$AB_BRANCH on $AB_PEER stays at $($cur.Substring(0, 9)): it has commits that the client's origin/$AB_BRANCH doesn't." }
    "origin/$AB_BRANCH on ${AB_PEER}: $(git -C $Repo log --oneline -1 $o)"
    $br = "$(git -C $Repo symbolic-ref -q --short HEAD 2>$null)".Trim()
    $dirty = @(git -C $Repo --no-optional-locks status --porcelain --untracked-files=no).Count
    $global:LASTEXITCODE = 0
    if ($br -ne $AB_BRANCH) { "Left as it is: the checkout is on '$(if ($br) { $br } else { 'a detached HEAD' })', not $AB_BRANCH (merge origin/$AB_BRANCH there when ready)."; return }
    if ($dirty) { "Left as it is: $dirty uncommitted change(s) in the checkout (update once they're committed or set aside)."; return }
    if ("$(git -C $Repo rev-parse HEAD)" -eq $AB_SHA) { "The checkout's $AB_BRANCH is already at $(git -C $Repo log --oneline -1)"; return }
    git -C $Repo merge-base --is-ancestor HEAD $AB_SHA
    if ($LASTEXITCODE) { $global:LASTEXITCODE = 0; "Left as it is: the checkout's $AB_BRANCH has commits that aren't on the client's origin/$AB_BRANCH (merge by hand)."; return }
    git -C $Repo merge -q --ff-only $AB_SHA
    if ($LASTEXITCODE) { Fail 'git merge --ff-only failed (an untracked file in the way?)' }
    "The checkout's $AB_BRANCH is now $(git -C $Repo log --oneline -1)"
}

function Op-Sync {
    Assert-Repo
    $b = "$Bridge/bundles/$Pfx-$Name.bundle"
    $wt = Get-Wt $Name
    # Never move a job worktree that holds work the client hasn't fetched (the client checked; this is the backstop)
    $exists = Test-Wt $Name
    if ($exists) {
        if (git -C $wt status --porcelain) { Remove-Item -LiteralPath $b -ErrorAction SilentlyContinue; Fail "the worktree $wt has uncommitted changes; commit and fetch them, or done --force" }
        $ahead = "$(git -C $wt rev-list --count "$(Get-Br $Name)..HEAD" 2>$null)"; if (-not $ahead) { $ahead = '?' }
        if ($ahead -ne '0' -and $AB_FORCE -ne '1') {
            Remove-Item -LiteralPath $b -ErrorAction SilentlyContinue
            Fail "the worktree $wt has $ahead commit(s) beyond what was synced: agent-bridge $AB_PEER fetch $Name first (or sync --force to drop them)"
        }
    }
    if (Test-Path -LiteralPath $b) {
        git -C $Repo fetch -q --force $b "${AB_TMPREF}:refs/heads/$(Get-Br $Name)"
        $c = $LASTEXITCODE; Remove-Item -LiteralPath $b
        if ($c) { Fail "git fetch from the bundle failed ($AB_PEER lacks a commit it was cut against; sync again)" }
    } else {
        git -C $Repo branch -f (Get-Br $Name) $AB_SHA 2>$null
        if ($LASTEXITCODE) { Fail "$AB_PEER doesn't have $AB_SHA" }
    }
    if ($exists) {
        git -C $wt checkout -q --detach; git -C $wt checkout -q -B "$(Get-Br $Name)-wt" (Get-Br $Name)
    } else {
        [void](New-Item -ItemType Directory -Force "$Repo/.claude/worktrees")
        git -C $Repo worktree add -q -B "$(Get-Br $Name)-wt" $wt (Get-Br $Name)
    }
    if ($LASTEXITCODE) { Fail "couldn't put the worktree $wt on $(Get-Br $Name)" }
    # The marker other cleanup tools check before removing a worktree (in the worktree's own git dir: never committed)
    $gd = "$(git -C $wt rev-parse --absolute-git-dir)"
    [IO.File]::WriteAllText("$gd/agent-bridge-job", "agent-bridge job`norigin=$Pfx`njob=$Name`npeer=$AB_PEER`nsynced=$(Get-Date -Format o)`n")
    "$AB_PEER worktree $wt at " + (git -C $wt log --oneline -1)
}

function Op-Logs {
    $jd = Get-JobDir $Name; $log = "$jd/log.txt"
    if ($AB_STEP) {
        $f = @(Get-ChildItem -LiteralPath "$jd/steps" -Filter '*.log' -File -ErrorAction SilentlyContinue | Sort-Object Name |
            Where-Object { $_.BaseName -ceq $AB_STEP -or $_.BaseName.StartsWith("$AB_STEP-", [StringComparison]::Ordinal) -or $_.BaseName -cmatch ('^[0-9][0-9]-' + [regex]::Escape($AB_STEP)) -or $_.BaseName.StartsWith("0$AB_STEP-", [StringComparison]::Ordinal) } | Select-Object -First 1)
        if (-not $f) { Fail "no step '$AB_STEP' in job '$Name' (steps: $(@(Get-ChildItem -LiteralPath "$jd/steps" -Filter '*.log' -ErrorAction SilentlyContinue).BaseName -join ', '))" }
        $log = $f[0].FullName
    }
    if (-not (Test-Path -LiteralPath $log)) { Fail "no log for job '$Name' on $AB_PEER (state: $(Get-JobState $Name))" }
    Get-Content -LiteralPath $log -Tail ([int]$AB_LINES)
    if ($AB_FOLLOW -eq '1' -and (Get-JobState $Name) -eq 'running') {
        Watch-Log $log { (Get-JobState $Name) -eq 'running' } ([IO.FileInfo]::new($log).Length)
    }
    $s = Get-JobState $Name
    "[logs] job=$Name state=$s" + $(if ($AB_STEP) { " log=$log" })
    if ($AB_FOLLOW -eq '1') { exit (Get-CodeOf $s) }
}

function Op-Wait {
    if ((Get-JobState $Name) -eq 'none') { Fail "no job '$Name' on $AB_PEER" }
    $limit = [int]$AB_LIMIT
    $deadline = if ($limit -gt 0) { (Get-Date).AddSeconds($limit) }
    while ((Get-JobState $Name) -eq 'running') {
        if ($deadline -and (Get-Date) -gt $deadline) { "[wait] job=$Name still running after ${limit}s"; exit 124 }
        Start-Sleep -Seconds 2
    }
    $s = Get-JobState $Name; $jd = Get-JobDir $Name
    Get-Content -LiteralPath "$jd/log.txt" -Tail 20 -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath "$jd/result.txt") { '[wait] result:'; Get-Content -LiteralPath "$jd/result.txt" | ForEach-Object { "  $_" } }
    "[wait] job=$Name state=$s"
    exit (Get-CodeOf $s)
}

function Op-Stop {
    Assert-JobDir $Name
    $jd = Get-JobDir $Name; $s = Get-JobState $Name
    if ($s -ne 'running') { "Job '$Name' isn't running (state: $s)."; return }
    [IO.File]::WriteAllText("$jd/stopped", (Get-Date -Format o))
    $jp = Read-Text "$jd/pid"
    taskkill /PID $jp /T 2>&1 | Out-Null   # politely first (windowed tools close), then the whole tree by force
    Start-Sleep -Seconds 2
    if (Test-JobProcess $jd) { taskkill /PID $jp /T /F 2>&1 | Out-Null }
    try { [void](Sync-AbLid) } catch { }   # (the job's lid hold goes with it)
    [IO.File]::WriteAllText("$jd/exit", '143')
    [IO.File]::AppendAllText("$jd/log.txt", "[$AB_PEER job $Name] stopped by agent-bridge stop at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`n")
    if (Get-Command Set-AbjJob -ErrorAction SilentlyContinue) { Set-AbjJob $Pfx $ProjName $Name 'stopped' @{ exit = 143 } }
    # A stopped job that works for a task: its task fails (exit 143), so the creator's task wait ends
    try {
        $job = [IO.File]::ReadAllText("$jd/job.json") | ConvertFrom-Json
        if ($job.task -match '^[A-Za-z0-9-]+$') {
            $id = (Get-Date -Format 'yyyyMMddTHHmmss') + "-$AB_PEER-" + [guid]::NewGuid().ToString('N').Substring(0, 8)
            $out = "$Mail/outbox/$($job.origin)"; [void](New-Item -ItemType Directory -Force $out); [void](New-Item -ItemType Directory -Force "$Mail/tasks")
            # Stamped after the job's own last event (task-epoch, the runner's), whatever this machine's clock says
            $now = [DateTimeOffset]::Now.ToUnixTimeSeconds(); $te = try { [IO.File]::ReadAllText("$jd/task-epoch").Trim() } catch { '' }
            if ($te -cmatch '\A[0-9]{1,10}\z' -and [long]$te -ge $now) { $now = [long]$te + 1 }
            $m = [ordered]@{ protocol = 'agent-bridge/2'; id = $id; from = "$AB_PEER/job-$Name"; from_host = $env:COMPUTERNAME; to = "$($job.origin)/$($job.session)"; kind = 'task'
                task = $job.task; thread = $job.task; reply_to = $job.task; seq = 99999; created_at = (Get-Date -Format o); created_epoch = $now
                subject = "$AB_PEER job ${Name}: stopped"; body = "Job $Name on $AB_PEER was stopped (agent-bridge stop): exit 143."; data = [ordered]@{ event = 'failed'; exit = 143; pct = 100; job = $Name } }
            $line = $m | ConvertTo-Json -Depth 4 -Compress
            [IO.File]::WriteAllText("$out/.tmp-$id", "$line`n"); [IO.File]::Move("$out/.tmp-$id", "$out/$id.json", $true)
            [IO.File]::AppendAllText("$Mail/tasks/$($job.task).events", "$line`n")   # this machine's own copy: its board shows the job stopped
        }
    } catch { }
    $global:LASTEXITCODE = 0
    "Stopped job '$Name' and its processes."
}

function Op-Ls {
    $names = Get-JobNames
    if (-not $names) { "No jobs from $Pfx on $AB_PEER." }
    foreach ($n in $names) { Get-JobLine $n -Full }
}

function Op-FetchPrep {
    $wt = Get-Wt $Name; $base = Get-Br $Name
    if (-not (Test-Wt $Name)) { Fail "no worktree for job '$Name' on $AB_PEER" }
    git -C $Repo rev-parse -q --verify "refs/heads/$base" 2>$null | Out-Null
    if ($LASTEXITCODE) { Fail "the job's base branch $base is missing on $AB_PEER (removed by another cleanup tool?): its commits can't be told apart. Look with: agent-bridge $AB_PEER run -c 'git -C .claude/worktrees/bridge-$Pfx-$Name log --oneline -20'" }
    Initialize-Bridge
    if (git -C $wt status --porcelain) { "Note: uncommitted changes on $AB_PEER are not fetched (commit them there first)." }
    $n = "$(git -C $wt rev-list --count "$base..HEAD")"
    if ($LASTEXITCODE -or $n -notmatch '^\d+$') { Fail "git rev-list $base..HEAD failed in $wt" }
    "$n new commit(s) on $AB_PEER"
    "HEAD=$(git -C $wt rev-parse HEAD)"
    $b = "$Bridge/bundles/$Pfx-$Name-back.bundle"
    Remove-Item -LiteralPath $b -ErrorAction SilentlyContinue
    if ([int]$n -gt 0) { git -C $wt bundle create -q $b "$base..HEAD"; if ($LASTEXITCODE) { Fail 'git bundle create failed' }; 'BUNDLE=yes' } else { 'BUNDLE=none' }
    $global:LASTEXITCODE = 0
}
function Op-RmBundles {
    Remove-Item -LiteralPath "$Bridge/bundles/$Pfx-$Name.bundle", "$Bridge/bundles/$Pfx-$Name-back.bundle" -ErrorAction SilentlyContinue
    $id = [string](Get-Variable AB_ID -ValueOnly -ErrorAction SilentlyContinue)
    if ($id -cmatch '\A[0-9a-f]{16}\z') { Remove-Item -LiteralPath "$Bridge/bundles/$Pfx-art-$id.bundle", "$Bridge/bundles/$Pfx-art-$id-back.bundle" -ErrorAction SilentlyContinue }
}
# --- Artifacts (D5): a file too large for a message travels as a git commit of its own, in a bundle ---
# refs/agent-bridge/artifacts/<commit>: a commit with no parent whose tree is one file. AB_COMMIT names it, AB_ID is
# its first 16 hex digits (the bundle's name: <machine>-art-<AB_ID>.bundle, in the bundles folder)
function Get-ArtIds {
    $c = [string](Get-Variable AB_COMMIT -ValueOnly -ErrorAction SilentlyContinue); $i = [string](Get-Variable AB_ID -ValueOnly -ErrorAction SilentlyContinue)
    if ($c -cnotmatch '\A([0-9a-f]{40}|[0-9a-f]{64})\z') { Fail 'AB_COMMIT is a commit id' }
    if ($i -cnotmatch '\A[0-9a-f]{16}\z' -or -not $c.StartsWith($i, [StringComparison]::Ordinal)) { Fail 'AB_ID is the first 16 hex digits of AB_COMMIT' }
    @{ Commit = $c; Id = $i; Ref = "refs/agent-bridge/artifacts/$c" }
}
function Op-ArtifactPrep { Assert-Repo; [void](New-Item -ItemType Directory -Force "$Bridge/bundles"); 'OK' }
# Taken only when it is what it says: at most 2 GB, a bundle git verifies, with no prerequisites, holding exactly
# refs/agent-bridge/artifacts/<AB_COMMIT> at AB_COMMIT; fetched into a ref of its own first, and kept only when that
# commit has no parent and its tree is one plain file
function Op-ArtifactTake {
    Assert-Repo; $a = Get-ArtIds
    $b = "$Bridge/bundles/$Pfx-art-$($a.Id).bundle"; $q = "refs/agent-bridge/incoming/$Pfx-$($a.Id)"
    if (-not (Test-Path -LiteralPath $b -PathType Leaf)) { Fail "no artifact bundle from $Pfx for $($a.Id)" }
    $no = { param($why) git -C $Repo update-ref -d $q 2>$null; Remove-Item -LiteralPath $b -ErrorAction SilentlyContinue; Fail "artifact $($a.Id) refused: $why" }
    if ("$(git -C $Repo rev-parse -q --verify "$($a.Ref)^{commit}" 2>$null)" -ceq $a.Commit) { Remove-Item -LiteralPath $b -ErrorAction SilentlyContinue; "ARTIFACT $($a.Commit)"; $global:LASTEXITCODE = 0; return }
    if ((Get-Item -LiteralPath $b).Length -gt 2147483648) { & $no 'larger than 2 GB' }
    # (the header, up to its blank line: a line that begins with "-" is a prerequisite)
    $pre = 0; $fs = [IO.File]::OpenRead($b)
    try { $rd = [IO.StreamReader]::new($fs, [Text.Encoding]::ASCII); [void]$rd.ReadLine(); while ($null -ne ($l = $rd.ReadLine()) -and $l -ne '') { if ($l.StartsWith('-')) { $pre++ } } } finally { $fs.Close() }
    if ($pre) { & $no 'it needs other history' }
    if ("$(git -C $Repo bundle list-heads $b 2>$null)".Trim() -cne "$($a.Commit) $($a.Ref)") { & $no "it doesn't hold exactly $($a.Ref)" }
    git -C $Repo bundle verify -q $b *> $null; if ($LASTEXITCODE) { & $no "git doesn't verify it" }
    git -C $Repo fetch -q --no-tags --no-write-fetch-head $b "$($a.Ref):$q" *> $null; if ($LASTEXITCODE) { & $no "git couldn't fetch it" }
    if ("$(git -C $Repo rev-parse -q --verify "$q^{commit}" 2>$null)" -cne $a.Commit) { & $no "it isn't $($a.Commit)" }
    if (@("$(git -C $Repo rev-list --parents -n 1 $q 2>$null)" -split ' ' | Where-Object { $_ }).Count -ne 1) { & $no 'its commit has a parent' }
    $t = @(git -C $Repo ls-tree $q 2>$null)
    if ($t.Count -ne 1 -or $t[0] -cnotmatch '\A100644 blob [0-9a-f]{40,64}\t[^/]+\z') { & $no "its tree isn't one plain file" }
    git -C $Repo update-ref $a.Ref $a.Commit; if ($LASTEXITCODE) { & $no "git couldn't keep it" }
    git -C $Repo update-ref -d $q 2>$null
    Remove-Item -LiteralPath $b -ErrorAction SilentlyContinue
    "ARTIFACT $($a.Commit)"; $global:LASTEXITCODE = 0
}
function Op-ArtifactCut {
    Assert-Repo; $a = Get-ArtIds
    if ("$(git -C $Repo rev-parse -q --verify "$($a.Ref)^{commit}" 2>$null)" -cne $a.Commit) { 'NOARTIFACT'; $global:LASTEXITCODE = 0; return }
    $b = "$Bridge/bundles/$Pfx-art-$($a.Id)-back.bundle"
    [void](New-Item -ItemType Directory -Force "$Bridge/bundles"); Remove-Item -LiteralPath $b -ErrorAction SilentlyContinue
    git -C $Repo bundle create -q $b $a.Ref *> $null; if ($LASTEXITCODE) { Fail "git bundle create failed for artifact $($a.Id)" }
    'BUNDLE'; $global:LASTEXITCODE = 0
}
function Op-Remove { Assert-Repo; foreach ($n in ($AB_NAMES -split '\s+' | Where-Object { $_ })) { Remove-BridgeJob $n } }
# Where a job's file is, for the client's `get` (it never copies a file that isn't there: Windows scp hangs on one)
function Op-Locate {
    $f = if ($AB_PATH.StartsWith('@build/')) { "$(Get-BuildDir $Name)/$($AB_PATH.Substring(7))" } else { "$(Get-Wt $Name)/$AB_PATH" }
    if (Test-Path -LiteralPath $f -PathType Leaf) { "FOUND=$f"; "SIZE=$((Get-Item -LiteralPath $f).Length)" } else { "MISSING=$f" }
}
function Op-Result { "STATE=$(Get-JobState $Name)"; $r = "$(Get-JobDir $Name)/result.txt"; if (Test-Path -LiteralPath $r) { Get-Content -LiteralPath $r } }

function Get-Mtime([string]$p) { [DateTimeOffset]::new((Get-Item -LiteralPath $p -Force).LastWriteTimeUtc).ToUnixTimeSeconds() }
# JOB <name> <head> <dirty> <state> <idle minutes> <ahead>. Idle counts from the newest of: the worktree's last commit,
# its git admin files (HEAD and index move on sync and checkout), the job folder (started, exit, log) and builds in its
# build folder. ahead = commits beyond the base branch ('?' when the base is missing).
function Op-CleanScan {
    Assert-Repo
    foreach ($n in Get-JobNames) {
        $wt = Get-Wt $n; $jd = Get-JobDir $n; $bd = Get-BuildDir $n
        $last = 0; $paths = @("$jd", "$jd/started", "$jd/exit", "$jd/log.txt", $bd)
        if (Test-WtReal $n) {
            $last = [int64](git -C $wt log -1 --format=%ct)
            $gd = "$(git -C $wt rev-parse --absolute-git-dir 2>$null)"; if ($gd) { $paths += "$gd/HEAD", "$gd/index" }
            $head = "$(git -C $wt rev-parse HEAD)"; $dirty = @(git -C $wt status --porcelain).Count
            $ahead = "$(git -C $wt rev-list --count "$(Get-Br $n)..HEAD" 2>$null)"; if (-not $ahead) { $ahead = '?' }
        } else { $head = 'none'; $dirty = 0; $ahead = 0 }
        if (Test-Path -LiteralPath $bd) {
            $paths += @(Get-ChildItem -LiteralPath $bd -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName)
            $paths += @(Get-ChildItem -LiteralPath $bd -Directory -Recurse -Depth 2 -Filter deps -ErrorAction SilentlyContinue | ForEach-Object FullName)
        }
        foreach ($p in $paths) { if (Test-Path -LiteralPath $p) { $t = Get-Mtime $p; if ($t -gt $last) { $last = $t } } }
        $idle = if ($last) { [int](([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $last) / 60) } else { 99999 }
        "JOB $n $head $dirty $(Get-JobState $n) $idle $ahead"
    }
    $global:LASTEXITCODE = 0
}
# Build folders this origin made (bridge-<origin>-* marked with its .agent-bridge-origin, never anything else in a shared
# folder): ORPHAN when its job is gone, STALE when nothing was built in it for AB_STALE_DAYS days. With AB_APPLY=1 they
# are removed. Lines are tab-separated, so paths with spaces survive.
function Op-Sweep {
    $days = if ($AB_STALE_DAYS) { [int]$AB_STALE_DAYS } else { 7 }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    foreach ($d in @(Get-ChildItem -LiteralPath (Get-BuildRoot) -Directory -Filter "bridge-$Pfx-*" -ErrorAction SilentlyContinue)) {
        if ((Read-Text "$($d.FullName)/.agent-bridge-origin") -ne $Pfx) { continue }   # another origin's, or not ours at all
        $n = $d.Name.Substring("bridge-$Pfx-".Length); $path = $d.FullName -replace '\\', '/'
        $line = $null
        if (-not (Test-Path -LiteralPath (Get-Wt $n)) -and -not (Test-Path -LiteralPath (Get-JobDir $n))) { $line = "ORPHAN`t$path" }
        elseif ((Get-JobState $n) -ne 'running') {
            $newest = Get-Mtime $d.FullName
            foreach ($x in @(Get-ChildItem -LiteralPath $d.FullName -Directory -ErrorAction SilentlyContinue) + @(Get-ChildItem -LiteralPath $d.FullName -Directory -Recurse -Depth 2 -Filter deps -ErrorAction SilentlyContinue)) {
                $t = Get-Mtime $x.FullName; if ($t -gt $newest) { $newest = $t } }
            $age = [int][Math]::Floor(($now - $newest) / 86400)
            if ($age -ge $days) { $line = "STALE`t$path`t$age" }
        }
        if ($line) { $line; if ($AB_APPLY -eq '1') { Remove-Item -LiteralPath $d.FullName -Recurse -Force; "removed`t$path" } }
    }
}

function Op-Run {
    Assert-Repo
    Set-Location -LiteralPath $Repo
    $global:LASTEXITCODE = 0
    & ([scriptblock]::Create((Get-Unb64 $AB_USER_B64)))
}

# A message from the client must be from the client's machine, for this one, and look like a message: the client sends
# the rule (lib/msg/check.ps1, Get-AbMsgReason) ahead of this file. This is a first look for the sender's sake (it is
# told at once what was refused): the code is the sender's, so this machine's own client checks its inbox again before
# it uses anything in it.
function Test-Msg([string]$Path, [string]$Id, [string]$From, [string]$To) {
    if ([IO.FileInfo]::new($Path).Length -gt 1MB) { return 'larger than 1 MB' }
    if (-not (Get-Command Get-AbMsgReason -ErrorAction SilentlyContinue)) { return 'ok' }
    Get-AbMsgReason ([IO.File]::ReadAllText($Path)) $Id $From $To
}
function Save-Rejected([string]$File, [string]$Id, [string]$From, [string]$Why) {
    $rd = "$Mail/rejected"; if (-not (Test-Path -LiteralPath $rd)) { [void](New-Item -ItemType Directory -Force $rd) }
    [IO.File]::Move($File, "$rd/$Id.json", $true)
    [IO.File]::AppendAllText("$Mail/rejected.log", "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())`t$Id`t$From`t$Why`n")
    Register-AbBad $From
}
# The circuit breaker (the same as the clients'): a machine that delivered 5 messages this one rejected within 10
# minutes is paused for 10 (paused\<machine> in this machine's state folder); while it is, what it brings isn't taken
# (no ACK: it stays in its outbox, and comes again by itself once it resumes)
function Get-AbPausedDir { Join-Path $(if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }) 'agent-bridge' }) 'paused' }
function Test-AbPaused([string]$p) {
    $f = Join-Path (Get-AbPausedDir) $p
    if (-not (Test-Path -LiteralPath $f)) { return $false }
    $u = (try { [IO.File]::ReadAllLines($f) } catch { @('') })[0]
    $u -cmatch '\A[0-9]{1,18}\z' -and [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -lt [long]$u
}
function Register-AbBad([string]$p) {
    if (Test-AbPaused $p) { return }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $rl = @(try { [IO.File]::ReadAllLines("$Mail/rejected.log") } catch { @() })
    $n = @($rl | Where-Object { $f = $_ -split "`t", 4; $f.Count -eq 4 -and $f[2] -ceq $p -and $f[0] -cmatch '\A[0-9]{1,18}\z' -and [long]$f[0] -ge $now - 600 }).Count
    if ($n -lt 5) { return }
    try { [void](New-Item -ItemType Directory -Force (Get-AbPausedDir)); [IO.File]::WriteAllText((Join-Path (Get-AbPausedDir) $p), "$($now + 600)`n") } catch { }
    [IO.File]::AppendAllText("$Mail/rejected.log", "$now`t-`t$p`t$n rejected messages from $p in 10 minutes: nothing is taken from it for 10 minutes (it resumes by itself)`n")
}
# LIVELIST, then "LIVE <name> <id>" for each agent session that is live here in this project (the activity journal's:
# not ended, seen in the last day), so a sender learns at once when nobody by the name it wrote to is there
function Get-LiveLines {
    if (-not (Get-Command Get-AbjDir -ErrorAction SilentlyContinue)) { return }
    'LIVELIST'; $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path (Get-AbjDir) 'sessions') -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $s = try { [IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json } catch { $null }
        if ($null -eq $s -or $s.state -ceq 'ended' -or (-not $AB_MACHINE -and [string]$s.project -cne $ProjName)) { continue }   # (the machine's mailbox: every project's sessions)
        $u = 0L; if (-not [long]::TryParse([string]$s.updated, [ref]$u) -or ($now - $u) -ge 86400) { continue }
        $n = if ($s.name) { [string]$s.name } else { [string]$s.branch }; if ($n -cnotmatch '\A[A-Za-z0-9._/-]+\z') { $n = '-' }
        if ([string]$s.session -cnotmatch '\A[A-Za-z0-9._-]+\z') { continue }
        "LIVE $n $($s.session)"
        if ($s.state -ceq 'waiting' -and ($now - $u) -ge 180) { "WAITS $n $($s.session) $u $($now - $u)" }
    }
    # The files this project's sessions edited in the last 30 minutes (posix.sh's ab_live: read it): only when the
    # asker's client asks (AB_EDITS=1, which only a full link can pass), never for the machine mailbox, one pass over
    # the end of the journal, 200 lines at most, relative paths without ".." only
    if ([string](Get-Variable AB_EDITS -ValueOnly -ErrorAction SilentlyContinue) -cne '1' -or $AB_MACHINE) { return }
    $d = Get-AbjDir; $last = @{}
    foreach ($day in @((Get-Date).AddDays(-1).ToString('yyyyMMdd'), (Get-Date).ToString('yyyyMMdd'))) {
        $f = Join-Path $d "events-$day.jsonl"; if (-not (Test-Path -LiteralPath $f)) { continue }
        foreach ($l in @(Get-Content -LiteralPath $f -Tail 3000 -ErrorAction SilentlyContinue)) {
            if ($l -cnotmatch '"kind":"tool"' -or $l -cnotmatch '"name":"(Edit|Write|MultiEdit|NotebookEdit|edit_file|write_file|replace|str_replace_based_edit_tool)"') { continue }
            if ($l -cnotmatch '"ts":(\d{1,12})') { continue }; $ts = [long]$Matches[1]; if ($now - $ts -gt 1800) { continue }
            if ($l -cnotmatch '"project":"([^"]*)"' -or $Matches[1] -cne $ProjName) { continue }
            if ($l -cnotmatch '"detail":"([^"]*)"') { continue }; $p = $Matches[1] -replace '\\\\', '/'
            if ($p -cnotmatch '\A[A-Za-z0-9._/-]{1,200}\z' -or $p.StartsWith('/') -or $p -cmatch '(^|/)\.\.(/|$)') { continue }
            $b = if ($l -cmatch '"branch":"([A-Za-z0-9._/-]{1,200})"') { $Matches[1] } else { '-' }
            $last["$b $p"] = $ts
        }
    }
    $i = 0; foreach ($k in $last.Keys) { if ($i++ -ge 200) { break }; $b, $p = $k -split ' ', 2; "EDITS $b $($last[$k]) $p" }
}
# A long poll (as posix.sh's ab_hold): when the asking machine brought nothing and nothing waits for it here, hold the
# answer up to AB_WAIT seconds (45 at most) until a message for it lands in <outbox> (writers move whole files into
# place). Bounded: it ends at the deadline whatever happens, and sooner when the asker is gone.
function Wait-Outbox([string]$Out) {
    $w = [string](Get-Variable AB_WAIT -ValueOnly -ErrorAction SilentlyContinue)
    if ($w -notmatch '^\d{1,3}$' -or [int]$w -le 0) { return }
    $end = [DateTime]::UtcNow.AddSeconds([Math]::Min([int]$w, 45)); $beat = [DateTime]::UtcNow.AddSeconds(5)
    $parent = try { (Get-Process -Id $PID).Parent } catch { $null }
    while ($true) {
        if (@(Get-ChildItem -LiteralPath $Out, "$Mail/forward/$Pfx" -Filter '*.json' -File -ErrorAction SilentlyContinue).Count) { return }   # (and what is left here to relay to it: D3)
        if ([DateTime]::UtcNow -ge $end) { return }
        # It ends itself as soon as the asker is gone, without relying on sshd: its parent ended, or an empty line
        # (which every client skips) can't be written any more
        if ($parent -and $parent.HasExited) { exit 0 }
        if ([DateTime]::UtcNow -ge $beat) { try { [Console]::Out.WriteLine(''); [Console]::Out.Flush() } catch { exit 0 }; $beat = [DateTime]::UtcNow.AddSeconds(5) }
        Start-Sleep -Milliseconds 1000
    }
}
function Op-Exchange {
    # The agent-bridge installed here first, before anything else (also with no clone): the client keeps it, and knows
    # from it what this machine can take (a notify-idle subscription needs 0.12)
    "AB_VER=$(Get-AbInstalledVersion)"
    Write-AbSignKey   # (this machine's signing key, and the asker's, kept: D2)
    Write-AbLinks     # (the machines this one reached lately: D3)
    # No clone of this project here: there is no mailbox, and none is made at a path that only a config names
    if (-not $AB_MACHINE -and -not (Test-Repo)) { 'NOREPO'; return }
    Initialize-Bridge
    Get-LiveLines
    $brought = 0; $paused = Test-AbPaused $Pfx
    foreach ($line in ((Get-Unb64 $AB_INCOMING) -split "`n")) {
        $parts = $line.Trim() -split "`t", 3
        if ($parts[0] -notmatch '^[A-Za-z0-9-]+$') { continue }
        $brought++
        if ($paused) { continue }   # (not taken, not acknowledged: it comes again once the pause is over)
        $id = $parts[0]; $dst = "$Mail/inbox/$id.json"; $b = if ($parts.Count -ge 2) { $parts[1] } else { '' }   # ("<id> <message> [<signature>]")
        if (Test-Path -LiteralPath "$Mail/rejected/$id.json") { "REJECTED $id it was rejected before (see rejected.log there)" }
        elseif (-not (Test-Path -LiteralPath $dst) -and -not (Test-Path -LiteralPath "$Mail/archive/$id.json")) {
            $t = "$Mail/inbox/.tmp-$id-$PID"
            try { [IO.File]::WriteAllBytes($t, [Convert]::FromBase64String($b)) } catch { [IO.File]::WriteAllText($t, '') }   # (not base64: an empty file, rejected)
            # (its signature, kept next to it: this machine's own client checks it before it uses the message)
            if ($parts.Count -eq 3 -and $parts[2] -match '^[A-Za-z0-9+/=]+$') { try { [void](New-Item -ItemType Directory -Force "$Mail/sigs"); [IO.File]::WriteAllBytes("$Mail/sigs/$id.sig", [Convert]::FromBase64String($parts[2])) } catch { } }
            $why = Test-Msg $t $id $Pfx $AB_PEER
            # The first one wins: a move that never replaces a file that is there
            if ($why -eq 'ok') { try { [IO.File]::Move($t, $dst, $false) } catch { Remove-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue } }
            else { Save-Rejected $t $id $Pfx $why; "REJECTED $id $why" }
        }
        "ACK $id"
    }
    # (the event signatures of what it brought, its author's: kept for relaying it further, D2)
    foreach ($l in ((Get-Unb64 ([string](Get-Variable AB_ESIGS -ValueOnly -ErrorAction SilentlyContinue))) -split "`n")) {
        $p = $l.Trim() -split "`t"
        if ($p.Count -ge 2 -and $p[0] -cmatch '\A[A-Za-z0-9-]+\z' -and ((Test-Path -LiteralPath "$Mail/inbox/$($p[0]).json") -or (Test-Path -LiteralPath "$Mail/archive/$($p[0]).json"))) {
            try { [void](New-Item -ItemType Directory -Force "$Mail/esigs"); [IO.File]::WriteAllBytes("$Mail/esigs/$($p[0]).sig", [Convert]::FromBase64String($p[1])) } catch { }
        }
    }
    Receive-AbRelay; $brought += $script:RelayN   # (messages to keep for another machine, or relayed to this one: D3)
    if (-not $brought) { Wait-Outbox "$Mail/outbox/$Pfx" }
    # Each message with this machine's signature (made with the key it uses for the asking machine), when it has one
    $key = Join-Path (Join-Path $HOME '.ssh') "agent_bridge_${Pfx}_ed25519"
    $kg = if (Test-Path -LiteralPath $key) { (Get-Command ssh-keygen -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source } else { $null }
    foreach ($f in @(Get-ChildItem -LiteralPath "$Mail/outbox/$Pfx" -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $sig = ''
        if ($kg) {   # (a copy signed as a file, not through stdin: under an sshd logon, Windows' ssh-keygen never sees the end of a pipe)
            $c = Join-Path ([IO.Path]::GetTempPath()) "ab-msig-$PID-$($f.Name)"
            try {
                [IO.File]::Copy($f.FullName, $c, $true); Remove-Item -LiteralPath "$c.sig" -Force -ErrorAction SilentlyContinue
                [void](Invoke-AbKeygen @('-Y', 'sign', '-q', '-f', $key, '-n', 'agent-bridge', $c))
                if ((Test-Path -LiteralPath "$c.sig") -and (Get-Item -LiteralPath "$c.sig").Length) { $sig = ' ' + [Convert]::ToBase64String([IO.File]::ReadAllBytes("$c.sig")) }
            } catch { } finally { Remove-Item -LiteralPath $c, "$c.sig" -Force -ErrorAction SilentlyContinue }
        }
        "MSG $($f.BaseName) " + [Convert]::ToBase64String([IO.File]::ReadAllBytes($f.FullName)) + $sig
        # (a task event or log entry: its author's event signature too, made here when this machine wrote it: D2)
        $e = "$Mail/esigs/$($f.BaseName).sig"
        if (-not (Test-Path -LiteralPath $e)) { New-AbEsig $f.FullName $e }
        if (Test-Path -LiteralPath $e) { "ESIG $($f.BaseName) " + [Convert]::ToBase64String([IO.File]::ReadAllBytes($e)) }
    }
    # (what another machine left here for the asker to relay: each with its author's machine signature, D3)
    foreach ($f in @(Get-ChildItem -LiteralPath "$Mail/forward/$Pfx" -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $sg = [IO.Path]::ChangeExtension($f.FullName, '.sig'); if (-not (Test-Path -LiteralPath $sg)) { continue }
        "FWD $($f.BaseName) $([Convert]::ToBase64String([IO.File]::ReadAllBytes($f.FullName))) $([Convert]::ToBase64String([IO.File]::ReadAllBytes($sg)))"
    }
    Invoke-AbSync   # (replicated logs: what each side lacks, D2)
}
# --- One signing key per machine, for events that travel on (D2, D3) ---
# ~\.ssh\agent_bridge_sign_ed25519: every exchange's answer names it (SIGNKEY), and the asker's (AB_SIGNKEY) is kept in
# allowed_signers.events beside this user's config, for the asking machine's name only, the first one it showed (a
# different one later is kept out, and noted). A task event or log entry this machine wrote is signed with it
# (namespace agent-bridge-event), over its exact bytes, so any machine that has this key on record can check it.
$AbSignKey = if ($env:AGENT_BRIDGE_SIGN_KEY) { $env:AGENT_BRIDGE_SIGN_KEY } else { Join-Path (Join-Path $HOME '.ssh') 'agent_bridge_sign_ed25519' }   # (AGENT_BRIDGE_SIGN_KEY: the tests give each machine its own)
function Get-AbEsigners { $c = if ($env:AGENT_BRIDGE_CONFIG) { $env:AGENT_BRIDGE_CONFIG } else { Join-Path (Join-Path (Join-Path $HOME '.config') 'agent-bridge') 'peers.json' }; Join-Path (Split-Path -Parent $c) 'allowed_signers.events' }
function Invoke-AbKeygen([string[]]$KgArgs, [string]$InFile = '') {   # ssh-keygen, its stdin from a file; its output, or $null
    $kg = (Get-Command ssh-keygen -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source; if (-not $kg) { return $null }
    try {
        $psi = [Diagnostics.ProcessStartInfo]::new($kg); $psi.CreateNoWindow = $true; foreach ($a in $KgArgs) { $psi.ArgumentList.Add($a) }
        $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $pr = [Diagnostics.Process]::Start($psi); $rd = $pr.StandardOutput.ReadToEndAsync(); [void]$pr.StandardError.ReadToEndAsync()
        if ($InFile) { $in = [IO.File]::OpenRead($InFile); try { $in.CopyTo($pr.StandardInput.BaseStream) } finally { $in.Close() } }
        $pr.StandardInput.Close()
        if ($pr.WaitForExit(15000) -and $pr.ExitCode -eq 0) { return $rd.GetAwaiter().GetResult() }
    } catch { }
    $null
}
function Protect-KeyFile([string]$Path) {   # this user (and SYSTEM) alone: OpenSSH on Windows won't use a key others can read, and under an ssh logon it then waits for a passphrase
    if (-not $IsWindows -or -not (Test-Path -LiteralPath $Path)) { return }
    try {
        $a = [Security.AccessControl.FileSecurity]::new(); $a.SetAccessRuleProtection($true, $false)
        foreach ($s in [Security.Principal.WindowsIdentity]::GetCurrent().User, [Security.Principal.SecurityIdentifier]::new('S-1-5-18')) { $a.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($s, 'FullControl', 'Allow')) }
        [IO.FileSystemAclExtensions]::SetAccessControl([IO.FileInfo]::new($Path), $a)
    } catch { }
}
function Write-AbSignKey {
    if (-not (Test-Path -LiteralPath "$AbSignKey.pub")) { [void](New-Item -ItemType Directory -Force (Split-Path -Parent $AbSignKey)); [void](Invoke-AbKeygen @('-q', '-t', 'ed25519', '-N', '', '-C', "agent-bridge-sign $AB_PEER", '-f', $AbSignKey)); Protect-KeyFile $AbSignKey }
    if (Test-Path -LiteralPath "$AbSignKey.pub") { $p = ([IO.File]::ReadAllText("$AbSignKey.pub").Trim() -split ' '); "SIGNKEY $AB_PEER $($p[0]) $($p[1])" }
    $sk = [string](Get-Variable AB_SIGNKEY -ValueOnly -ErrorAction SilentlyContinue)
    if ($Pfx -cnotmatch '\A[a-z0-9][a-z0-9-]{0,30}\z' -or $sk -cnotmatch '\Assh-ed25519 (AAAA[A-Za-z0-9+/]{20,100}=*)\z') { return }
    $b = $Matches[1]; $f = Get-AbEsigners
    $cur = @(try { [IO.File]::ReadAllLines($f) } catch { @() }) | Where-Object { ($_ -split ' ')[0] -ceq $Pfx } | Select-Object -First 1
    if (-not $cur) { [void](New-Item -ItemType Directory -Force (Split-Path -Parent $f)); [IO.File]::AppendAllText($f, "$Pfx namespaces=`"agent-bridge-event`" ssh-ed25519 $b`n") }
    elseif (($cur -split ' ')[-1] -cne $b) { $st = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $HOME '.local/state/agent-bridge' }; [void](New-Item -ItemType Directory -Force $st); [IO.File]::WriteAllText((Join-Path $st "signkey-conflict-$Pfx"), "$b`n") }
}
function New-AbEsig([string]$File, [string]$Sig) {   # when it is a task event or log entry this machine wrote
    $t = try { [IO.File]::ReadAllText($File) } catch { return }
    if ($t -notmatch '"kind": *"(task|log)"' -or $t -notmatch "`"from`": *`"$([regex]::Escape($AB_PEER))/" -or -not (Test-Path -LiteralPath $AbSignKey)) { return }
    # (a copy signed as a file, not through stdin: under an sshd logon, Windows' ssh-keygen never sees the end of a pipe)
    $c = Join-Path ([IO.Path]::GetTempPath()) "ab-esig-$PID-$([IO.Path]::GetFileName($File))"
    try {
        [IO.File]::Copy($File, $c, $true); Remove-Item -LiteralPath "$c.sig" -Force -ErrorAction SilentlyContinue
        [void](Invoke-AbKeygen @('-Y', 'sign', '-q', '-f', $AbSignKey, '-n', 'agent-bridge-event', $c))
        if ((Test-Path -LiteralPath "$c.sig") -and (Get-Item -LiteralPath "$c.sig").Length) { [void](New-Item -ItemType Directory -Force (Split-Path -Parent $Sig)); [IO.File]::Copy("$c.sig", $Sig, $true) }
    } catch { } finally { Remove-Item -LiteralPath $c, "$c.sig" -Force -ErrorAction SilentlyContinue }
}
# --- Replicated logs (D2): the twin of posix.sh's ab_sync (the same keys, digests and lines) ---
function Get-AbSha16([string[]]$Ids) { $a = [string[]]@($Ids); [Array]::Sort($a, [StringComparer]::Ordinal); $b = [Text.Encoding]::UTF8.GetBytes((@($a) | ForEach-Object { "$_`n" }) -join '');   # (ordinal, as LC_ALL=C sort)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)).ToLowerInvariant().Substring(0, 16) }
function Get-AbSyncKeys([string]$M) {   # key -> ids, for each log shared with machine <M>
    $k = [ordered]@{}
    foreach ($f in @(Get-ChildItem -LiteralPath "$Mail/tasks" -Filter '*.events' -File -ErrorAction SilentlyContinue)) {
        $t = try { [IO.File]::ReadAllText($f.FullName) } catch { continue }
        if ($t -notmatch "`"(from|to)`": *`"$([regex]::Escape($M))/|`"pool_peers`": *\[[^\]]*`"$([regex]::Escape($M))`"") { continue }
        $k["task:$($f.BaseName)"] = @(foreach ($l in ($t -split "`n")) { if ($l -match '"id": *"([A-Za-z0-9-]+)"') { $Matches[1] } }) | Sort-Object -Unique -CaseSensitive
    }
    foreach ($f in @(Get-ChildItem -LiteralPath "$Mail/log" -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        if ($f.BaseName -notmatch '^([0-9]{6})') { continue }; $key = "log:$($Matches[1])"
        if (-not $k.Contains($key)) { $k[$key] = @() }; $k[$key] = @($k[$key]) + $f.BaseName
    }
    $k
}
function Find-AbMsg([string]$Id) {
    foreach ($d in 'inbox', 'archive', 'sent', 'log') { $p = "$Mail/$d/$Id.json"; if (Test-Path -LiteralPath $p -PathType Leaf) { return $p } }
    foreach ($o in @(Get-ChildItem -LiteralPath "$Mail/outbox" -Directory -ErrorAction SilentlyContinue)) { $p = Join-Path $o.FullName "$Id.json"; if (Test-Path -LiteralPath $p -PathType Leaf) { return $p } }
    $null
}
function Invoke-AbSync {
    $sync = [string](Get-Variable AB_SYNC -ValueOnly -ErrorAction SilentlyContinue); $want = [string](Get-Variable AB_WANT -ValueOnly -ErrorAction SilentlyContinue); $events = [string](Get-Variable AB_EVENTS -ValueOnly -ErrorAction SilentlyContinue)
    if (-not ($sync + $want + $events)) { return }
    if ($sync) {
        $mine = Get-AbSyncKeys $Pfx; $named = @{}
        foreach ($l in ((Get-Unb64 $sync) -split "`n")) {
            $p = $l.Trim() -split ' '; if ($p.Count -lt 3 -or $p[0] -cnotmatch '\A(task:[A-Za-z0-9-]{1,128}|log:[0-9]{6})\z') { continue }
            $named[$p[0]] = $true; $ids = @($mine[$p[0]])
            if ($mine.Contains($p[0]) -and "$($ids.Count) $(Get-AbSha16 $ids)" -ceq "$($p[1]) $($p[2])") { continue }
            "HAVE $($p[0]) $($ids -join ' ')".TrimEnd()
        }
        foreach ($key in $mine.Keys) { if (-not $named.ContainsKey($key)) { "HAVE $key $(@($mine[$key]) -join ' ')".TrimEnd() } }
    }
    # (what the asker lacks: each with its author's event signature, or not at all)
    $n = 0
    foreach ($id in ((Get-Unb64 $want) -split '\s+')) {
        if ($id -cnotmatch '\A[A-Za-z0-9-]{8,128}\z') { continue }; if (++$n -gt 500) { break }
        $f = Find-AbMsg $id; $e = "$Mail/esigs/$id.sig"
        if ($f -and (Test-Path -LiteralPath $e)) { "EVENT $id $([Convert]::ToBase64String([IO.File]::ReadAllBytes($f))) $([Convert]::ToBase64String([IO.File]::ReadAllBytes($e)))" }
    }
    # (what this machine lacks: kept apart until its own client has checked each one's author)
    $n = 0
    foreach ($l in ((Get-Unb64 $events) -split "`n")) {
        $p = $l.Trim() -split "`t"; if ($p.Count -lt 3 -or $p[0] -cnotmatch '\A[A-Za-z0-9-]{8,128}\z') { continue }; if (++$n -gt 500) { break }
        $id = $p[0]
        if (-not (Find-AbMsg $id) -and -not (Test-Path -LiteralPath "$Mail/relay/$id.json")) {
            try {
                [void](New-Item -ItemType Directory -Force "$Mail/relay"); $bytes = [Convert]::FromBase64String($p[1])
                if ($bytes.Length -le 1048576) { [IO.File]::WriteAllBytes("$Mail/relay/$id.sig", [Convert]::FromBase64String($p[2])); [IO.File]::WriteAllBytes("$Mail/relay/.tmp-$id", $bytes); [IO.File]::Move("$Mail/relay/.tmp-$id", "$Mail/relay/$id.json", $true) }
            } catch { }
        }
        "RELAYED $id"
    }
}
# One long poll for every mailbox the asking machine shares with this one (D1): AB_BOXES lists them, one a line,
# "<index> <clone here, or - for the machine's own mailbox> <1 when it asks for the files edited lately>" (tab-separated,
# 64 at most). Each one's exchange is answered at once, every line of it after its index; when none has a message for
# the asker, the answer is held up to AB_WAIT seconds (45 at most) until one does, and that mailbox's exchange follows.
# It brings nothing in (a client hands its messages over with an ordinary exchange), so it is a pull and nothing more.
function Invoke-HoldBox([string]$I, [string]$R, [string]$E) {
    $script:AB_MACHINE = $(if ($R -ceq '-') { '1' } else { '' }); $script:AB_REPO = $(if ($R -ceq '-') { '' } else { $R })
    $script:AB_EDITS = $(if ($E -ceq '1') { '1' } else { '' }); $script:AB_INCOMING = ''; $script:AB_WAIT = '0'
    $script:AB_ESIGS = ''; $script:AB_SYNC = ''; $script:AB_WANT = ''; $script:AB_EVENTS = ''; $script:AB_FORWARD = ''; $script:AB_RELAYED = ''   # (a pull, nothing more)
    Set-Box
    if (-not $AB_MACHINE -and (Test-Tracked)) { "$I FAILED $TrackedMsg"; return }
    foreach ($l in @(Op-Exchange)) { "$I $l" }
}
function Op-Hold {
    $w = [string](Get-Variable AB_WAIT -ValueOnly -ErrorAction SilentlyContinue)
    $boxes = @(foreach ($l in ((Get-Unb64 ([string](Get-Variable AB_BOXES -ValueOnly -ErrorAction SilentlyContinue))) -split "`n")) {
        $p = $l.TrimEnd("`r") -split "`t", 3
        if ($p.Count -ge 2 -and $p[0] -cmatch '\A[0-9]{1,2}\z' -and $p[1]) { [pscustomobject]@{ I = $p[0]; R = $p[1]; E = $(if ($p.Count -ge 3) { $p[2] } else { '0' }); Mail = '' } }
    }) | Select-Object -First 64
    $any = $false
    foreach ($b in $boxes) {
        foreach ($l in @(Invoke-HoldBox $b.I $b.R $b.E)) { if ($l -cmatch '\A[0-9]{1,2} MSG ') { $any = $true }; $l }
        $b.Mail = $Mail
    }
    if ($any -or $w -notmatch '^\d{1,3}$' -or [int]$w -le 0) { $global:LASTEXITCODE = 0; return }
    $end = [DateTime]::UtcNow.AddSeconds([Math]::Min([int]$w, 45)); $beat = [DateTime]::UtcNow.AddSeconds(5)
    $parent = try { (Get-Process -Id $PID).Parent } catch { $null }
    while ([DateTime]::UtcNow -lt $end) {
        foreach ($b in $boxes) {
            if (@(Get-ChildItem -LiteralPath "$($b.Mail)/outbox/$Pfx", "$($b.Mail)/forward/$Pfx" -Filter '*.json' -File -ErrorAction SilentlyContinue).Count) { Invoke-HoldBox $b.I $b.R $b.E; $global:LASTEXITCODE = 0; return }
        }
        # It ends itself as soon as the asker is gone, without relying on sshd: its parent ended, or an empty line
        # (which every client skips) can't be written any more
        if ($parent -and $parent.HasExited) { exit 0 }
        if ([DateTime]::UtcNow -ge $beat) { try { [Console]::Out.WriteLine(''); [Console]::Out.Flush() } catch { exit 0 }; $beat = [DateTime]::UtcNow.AddSeconds(5) }
        Start-Sleep -Milliseconds 1000
    }
    $global:LASTEXITCODE = 0
}
# What the client took goes to sent/; what it wouldn't take (AB_REFUSED) goes to refused/, with a line in refused.log
# for this machine's watch
function Op-Confirm {
    $refused = if (Get-Variable AB_REFUSED -ErrorAction SilentlyContinue) { [string]$AB_REFUSED } else { '' }
    foreach ($id in ($refused -split '\s+')) {
        if ($id -notmatch '^[A-Za-z0-9-]+$' -or -not (Test-Path -LiteralPath "$Mail/outbox/$Pfx/$id.json")) { continue }
        $rd = "$Mail/refused"; if (-not (Test-Path -LiteralPath $rd)) { [void](New-Item -ItemType Directory -Force $rd) }
        [IO.File]::Move("$Mail/outbox/$Pfx/$id.json", "$rd/$id.json", $true)
        [IO.File]::AppendAllText("$Mail/refused.log", "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())`t$id`t$Pfx`tit isn't a message $Pfx reads (its rejected.log says why)`n")
    }
    foreach ($id in ($AB_IDS -split '\s+')) {
        if ($id -match '^[A-Za-z0-9-]+$' -and (Test-Path -LiteralPath "$Mail/outbox/$Pfx/$id.json")) { [IO.File]::Move("$Mail/outbox/$Pfx/$id.json", "$Mail/sent/$id.json", $true) }
        if ($id -match '^[A-Za-z0-9-]+$') { Remove-Item -LiteralPath "$Mail/forward/$Pfx/$id.json", "$Mail/forward/$Pfx/$id.sig" -Force -ErrorAction SilentlyContinue }   # (a relayed one, taken: D3)
    }
}
# --- Relaying through a paired machine (D3): the twin of posix.sh's ab_links and ab_relay_in ---
function Write-AbLinks {
    $d = Join-Path $(if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $HOME '.local/state/agent-bridge' }) 'reach'
    $l = @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTimeUtc -ge [DateTime]::UtcNow.AddMinutes(-10) -and $_.Name -cmatch '\A[a-z0-9][a-z0-9-]{0,30}\z' -and $_.Name -cne $Pfx } | ForEach-Object Name | Sort-Object)
    if ($l.Count) { "LINKS $($l -join ' ')" }
}
function Receive-AbRelay {   # returns how many it took; prints FWDACK for each
    $n = 0
    foreach ($l in ((Get-Unb64 ([string](Get-Variable AB_FORWARD -ValueOnly -ErrorAction SilentlyContinue))) -split "`n")) {
        $p = $l.Trim() -split "`t"; if ($p.Count -lt 4 -or $p[0] -cnotmatch '\A[a-z0-9][a-z0-9-]{0,30}\z' -or $p[1] -cnotmatch '\A[A-Za-z0-9-]{8,128}\z') { continue }
        if (++$n -gt 200) { break }
        $d = "$Mail/forward/$($p[0])"; [void](New-Item -ItemType Directory -Force $d)
        try {
            if (-not (Test-Path -LiteralPath "$d/$($p[1]).json")) { $b = [Convert]::FromBase64String($p[2]); if ($b.Length -le 1048576) { [IO.File]::WriteAllBytes("$d/$($p[1]).sig", [Convert]::FromBase64String($p[3])); [IO.File]::WriteAllBytes("$d/.tmp-$($p[1])", $b); [IO.File]::Move("$d/.tmp-$($p[1])", "$d/$($p[1]).json", $true) } }
            "FWDACK $($p[1])"
        } catch { }
    }
    foreach ($l in ((Get-Unb64 ([string](Get-Variable AB_RELAYED -ValueOnly -ErrorAction SilentlyContinue))) -split "`n")) {
        $p = $l.Trim() -split "`t"; if ($p.Count -lt 3 -or $p[0] -cnotmatch '\A[A-Za-z0-9-]{8,128}\z') { continue }
        if (++$n -gt 200) { break }
        $id = $p[0]; $d = "$Mail/relay-in"; [void](New-Item -ItemType Directory -Force $d)
        try {
            if (-not (Test-Path -LiteralPath "$Mail/inbox/$id.json") -and -not (Test-Path -LiteralPath "$Mail/archive/$id.json") -and -not (Test-Path -LiteralPath "$d/$id.json")) {
                $b = [Convert]::FromBase64String($p[1])
                if ($b.Length -le 1048576) { [IO.File]::WriteAllBytes("$d/$id.sig", [Convert]::FromBase64String($p[2])); [IO.File]::WriteAllText("$d/$id.via", "$Pfx`n"); [IO.File]::WriteAllBytes("$d/.tmp-$id", $b); [IO.File]::Move("$d/.tmp-$id", "$d/$id.json", $true) }
            }
            "FWDACK $id"
        } catch { }
    }
    $script:RelayN = $n
}

# The link answers: who and what this machine is, and how busy, cheaply (no repo needed)
# What this machine's monitor shows, for another machine's `agent-bridge monitor` (no repo needed): the machine, then
# journal.ps1's snapshot: its agent sessions, the machines using it, its jobs, and the events after AB_SINCE
function Op-Activity {
    'MACHINE ' + ((Get-MachineLine) -join ' ')
    if (Get-Command Get-AbjSnapshot -ErrorAction SilentlyContinue) { Get-AbjSnapshot ([long]$(if ("$AB_SINCE" -match '^\d+$') { $AB_SINCE } else { 0 })) } else { "NOW $([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())" }
}
function Op-Ping {
    $load = try { (Get-CimInstance Win32_Processor -ErrorAction Stop | Measure-Object -Property LoadPercentage -Average).Average } catch { $null }
    $cores = [Environment]::ProcessorCount
    # LOAD1 in the posix sense (runnable processes): the CPU busy share times the cores
    $l1 = if ($null -ne $load) { ([double]$load / 100 * $cores).ToString('0.00', $Inv) } else { '?' }
    "PONG=1"; "EPOCH=$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"; "OS=windows"; "HOST=$env:COMPUTERNAME"; "USER=$env:USERNAME"
    "UPTIME_S=$([long]([Environment]::TickCount64 / 1000))"; "LOAD1=$l1"; "CORES=$cores"
    "REPO_OK=$(if ($AB_REPO -and (Test-Path -LiteralPath "$Repo/.git")) { 1 } else { 0 })"
    "AB_VER=$(Get-AbInstalledVersion)"
    if ($caps = Get-AbCaps) { "CAPS=$caps" }
    $global:LASTEXITCODE = 0
}

# The agent-bridge installed on this machine (what its pairing, mail and terminal command run; this script comes from
# the client): the plugin install-cli points at (current.txt), else the newest one in Claude Code's plugin cache
function Get-AbInstalledVersion {
    $verOf = { param($f) try { $j = Get-Content -LiteralPath $f -Raw -ErrorAction Stop | ConvertFrom-Json; if ("$($j.version)" -match '^\d+(\.\d+){1,3}$') { [string]$j.version } } catch { } }
    $cur = Join-Path "$env:LOCALAPPDATA" 'agent-bridge/current.txt'
    if ($env:LOCALAPPDATA -and (Test-Path -LiteralPath $cur)) {
        $root = (Get-Content -LiteralPath $cur -TotalCount 1 -ErrorAction SilentlyContinue)
        if ($root) { $v = & $verOf (Join-Path $root.Trim() '.claude-plugin/plugin.json'); if ($v) { return $v } }
    }
    $best = @(Get-ChildItem -Path (Join-Path $HOME '.claude/plugins/cache/*/agent-bridge/*/.claude-plugin/plugin.json') -ErrorAction SilentlyContinue |
        ForEach-Object { & $verOf $_.FullName } | Where-Object { $_ } | Sort-Object { [version]$_ } | Select-Object -Last 1)
    if ($best) { $best[0] } else { '-' }
}

# Folders this machine's own setup says hold projects, whatever their drive or name, searched before the usual ones:
# the folders of the repos the client already found here ($AB_HINTS, "|"-separated), and of the projects Claude Code
# has opened here (~/.claude.json). Too-wide roots (a drive, the home folder, system folders) are left to the list.
function Get-LearnedBases([string]$h) {
    $paths = @(if ($AB_HINTS) { $AB_HINTS -split '\|' })
    $cj = Join-Path $h '.claude.json'
    if (Test-Path -LiteralPath $cj) {
        try { $paths += @(([IO.File]::ReadAllText($cj) | ConvertFrom-Json -AsHashtable).projects.Keys) } catch { }
    }
    $home_ = ($h -replace '\\', '/').TrimEnd('/').ToLowerInvariant(); $out = @(); $seen = @{}
    foreach ($p in $paths) {
        if (-not $p) { continue }
        $parent = try { Split-Path -Parent ([IO.Path]::GetFullPath($p)) } catch { '' }
        if (-not $parent) { continue }
        $k = ($parent -replace '\\', '/').TrimEnd('/').ToLowerInvariant()
        if ($seen[$k] -or $k -eq $home_ -or $k -match '^[a-z]:$' -or $k -match '/(windows|program files( \(x86\))?|programdata|appdata)(/|$)') { continue }
        $seen[$k] = 1
        if (Test-Path -LiteralPath $parent -PathType Container) { $out += ($parent -replace '\\', '/') }
    }
    $out
}

# Where this project's clone is on this machine: repos holding its first commit, the configured one first, then the
# folders learned from this machine's setup, then the usual source folders (three levels down; worktrees, dependency
# and system folders skipped). $AB_CHECK: just that.
function Op-LocateRepo {
    if ($AB_ROOT_COMMIT -notmatch '^[0-9a-f]{40,64}$') { Fail 'locate_repo needs the project''s first commit' }
    $script:found = [Collections.Generic.List[string]]::new(); $seen = @{}
    $has = { param($d) (Test-Path -LiteralPath (Join-Path $d '.git')) -and $(git -C $d cat-file -e "$AB_ROOT_COMMIT^{commit}" 2>$null; $LASTEXITCODE -eq 0) }
    $add = { param($d) $k = try { [IO.Path]::GetFullPath($d).TrimEnd('\', '/').ToLowerInvariant() } catch { $d }; if (-not $seen[$k]) { $seen[$k] = 1; $script:found.Add(($d -replace '\\', '/')) } }
    if ($AB_CHECK) { if (& $has $AB_CHECK) { & $add $AB_CHECK }; foreach ($f in $script:found) { "REPO $f" }; $global:LASTEXITCODE = 0; return }
    if ($AB_REPO -and (& $has $Repo)) { & $add $Repo }
    $h = $env:USERPROFILE
    # The same folder names at the top of every fixed drive (repos often live on a second or third disk: E:\GitHub)
    $drives = @(try { [IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady } | ForEach-Object { $_.Name.Substring(0, 2) } } catch { @('C:', 'D:') })
    $bases = @(Get-LearnedBases $h) + @("$h/source/repos", "$h/src", "$h/code", "$h/GitHub", "$h/Projects", "$h/dev", "$h/repos", "$h/git", "$h/workspace", $h) +
        @(foreach ($dv in $drives) { foreach ($nm in 'src', 'dev', 'code', 'work', 'repos', 'git', 'GitHub', 'Projects', 'source/repos') { "$dv/$nm" } }) + @('D:/')
    $bk = @{}; $bases = @($bases | Where-Object { $k = ($_ -replace '\\', '/').TrimEnd('/').ToLowerInvariant(); if ($bk[$k]) { $false } else { $bk[$k] = 1; $true } })
    $skip = @('node_modules', 'target', '.cache', 'AppData', 'worktrees', '.git', 'Windows', 'Program Files', 'Program Files (x86)', 'ProgramData', '$Recycle.Bin')
    $n = 0
    foreach ($b in $bases) {
        if (-not (Test-Path -LiteralPath $b -PathType Container)) { continue }
        $queue = [Collections.Generic.Queue[object]]::new(); $queue.Enqueue(@($b, 0))
        while ($queue.Count -and $n -lt 400) {
            $d, $depth = $queue.Dequeue()
            if (Test-Path -LiteralPath (Join-Path $d '.git')) { $n++; if (& $has $d) { & $add $d }; continue }
            if ($depth -ge 3) { continue }
            foreach ($c in @(Get-ChildItem -LiteralPath $d -Directory -Force -ErrorAction SilentlyContinue)) {
                if ($c.Name -in $skip -or ($c.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
                $queue.Enqueue(@($c.FullName, ($depth + 1)))
            }
        }
    }
    $mine = @($script:found | Where-Object { (Split-Path -Leaf $_) -eq $AB_PROJECT }); $rest = @($script:found | Where-Object { (Split-Path -Leaf $_) -ne $AB_PROJECT })
    foreach ($f in $mine + $rest) { "REPO $f" }
    $global:LASTEXITCODE = 0
}

# What another machine does here goes into this machine's activity journal, for the owner's monitor here: who, which
# project, which operation, a short detail and how it ended (one event when it ends; the exit code when the
# operation returns or fails, not when it exits by itself). Looking around (ping, status, logs, the mailbox...) only
# marks that machine as connected.
function Get-OpDetail([string]$Op) {
    switch ($Op) {
        'run' { Get-AbjShort (Get-Unb64 $AB_USER_B64) 120 }
        'job_start' { $j = try { [IO.File]::ReadAllText("$(Get-JobDir $Name)/job.json") | ConvertFrom-Json } catch { $null }; "$(@($j.steps) -join ',')$(if ($AB_BG -eq '1') { ' (background)' })" }
        'sync' { if ($AB_SHA) { $AB_SHA.Substring(0, [Math]::Min(12, $AB_SHA.Length)) } }
        'checkout_update' { "$AB_BRANCH at $(if ($AB_SHA) { $AB_SHA.Substring(0, [Math]::Min(12, $AB_SHA.Length)) })" }
        'remove' { $AB_NAMES }
        'sweep' { if ($AB_APPLY -eq '1') { 'applied' } else { 'dry run' } }
    }
}
function Invoke-AbOp([string]$Op) {
    $map = @{ check = 'Op-Check'; doctor = 'Op-Doctor'; status = 'Op-Status'; sync_prep = 'Op-SyncPrep'; sync = 'Op-Sync'
        checkout_prep = 'Op-CheckoutPrep'; checkout_update = 'Op-CheckoutUpdate'
        job_start = 'Op-JobStart'; logs = 'Op-Logs'; wait = 'Op-Wait'; stop = 'Op-Stop'; ls = 'Op-Ls'; fetch_prep = 'Op-FetchPrep'
        rm_bundles = 'Op-RmBundles'; remove = 'Op-Remove'; locate = 'Op-Locate'; result = 'Op-Result'; clean_scan = 'Op-CleanScan'; sweep = 'Op-Sweep'; run = 'Op-Run'
        exchange = 'Op-Exchange'; confirm = 'Op-Confirm'; ping = 'Op-Ping'; locate_repo = 'Op-LocateRepo'; activity = 'Op-Activity'
        artifact_prep = 'Op-ArtifactPrep'; artifact_take = 'Op-ArtifactTake'; artifact_cut = 'Op-ArtifactCut'; hold = 'Op-Hold' }
    if (-not $map.ContainsKey($Op)) { Fail "unknown operation '$Op' (client and peer versions differ?)" }
    # The machines that start work here (used-by\<machine>): with what this machine starts elsewhere (started-on\), it
    # tells which way trust goes, so that a key kept only as a way back can go by itself (lib/pair/trust.ps1)
    if ($Op -cin 'job_start', 'sync', 'run', 'checkout_update' -and $Pfx -cne $AB_PEER) {
        try {
            $u = Join-Path $(if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }) 'agent-bridge' }) 'used-by'
            [void](New-Item -ItemType Directory -Force $u); [IO.File]::WriteAllText((Join-Path $u $Pfx), "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())`n")
        } catch { }
    }
    if ($Op -notin 'ping', 'locate_repo', 'activity', 'doctor' -and -not $AB_MACHINE -and (Test-Tracked)) { Fail $TrackedMsg }   # (doctor says it as a FAIL line)
    $journal = [bool](Get-Command Add-AbjEvent -ErrorAction SilentlyContinue) -and $Pfx -ne $AB_PEER   # (a machine's own monitor reading itself: nothing)
    $quiet = $Op -in 'ping', 'exchange', 'hold', 'confirm', 'status', 'activity', 'logs', 'wait', 'ls', 'result', 'locate', 'clean_scan', 'rm_bundles', 'sync_prep', 'checkout_prep', 'fetch_prep', 'check', 'doctor', 'locate_repo'
    if ($journal) { Set-AbjPresence $Pfx $AB_SESSION $Op $ProjName }
    $t0 = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); $script:AbExit = $null
    try { & $map[$Op]; $script:AbExit = [int]$LASTEXITCODE }
    finally {
        if ($journal -and -not $quiet) {
            Add-AbjEvent 'peer' 'op' $Op ([string](Get-OpDetail $Op)) @{ origin = $Pfx; session = $AB_SESSION; project = $ProjName; job = $Name; exit = $script:AbExit; dur_s = ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $t0) }
        }
    }
    exit ([int]$LASTEXITCODE)
}
