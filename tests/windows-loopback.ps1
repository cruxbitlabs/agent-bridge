# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
#Requires -Version 7.4
<#
.SYNOPSIS
  Windows end to end: the launchers, and the Windows peer side (lib/peer/windows.ps1, serve.ps1, the job runner) over
  a real sshd on the loopback, driven by the PowerShell client: what tests/smoke.sh section 13 does on macOS and Linux.

.DESCRIPTION
  It changes nothing on the machine. The sshd is one of its own, run as this user (the machine's sshd.exe, not its
  service) on a free 127.0.0.1 port, with its own host key, keys and config; the client uses an ssh config of its own
  (AGENT_BRIDGE_SSH_CONFIG), and both sides keep their files (LOCALAPPDATA, USERPROFILE) in the test's folder, which
  goes at the end (-Keep keeps it). It needs PowerShell 7 as the machine's SSH shell (DefaultShell), as agent-bridge
  does.

  -WithSetup first runs setup/enable-ssh-windows.ps1 against the machine's real SSH server (the test's key from
  127.0.0.1, a firewall rule, PowerShell 7 as the SSH shell), then runs the same tests through it on port 22 as well.
  That changes the machine, so it runs only on a GitHub Actions runner, or with -ThisMachineMayBeChanged.
#>
param([switch]$WithSetup, [switch]$ThisMachineMayBeChanged, [switch]$Keep)
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'This runs on Windows only (tests/smoke.sh section 13 does the same on macOS and Linux).' }
if ($WithSetup -and -not ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_TEMP) -and -not $ThisMachineMayBeChanged) {
    throw '-WithSetup changes the machine''s SSH server: run it on a CI runner, or add -ThisMachineMayBeChanged.'
}
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)   # (what the client prints is UTF-8)
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$r = $root -replace '\\', '/'
. "$root/lib/pair/ssh.ps1"
$d = Join-Path $(if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }) ('ab-lb-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Force $d); $dd = $d -replace '\\', '/'
$pw = (Get-Process -Id $PID).Path
$realAb = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'agent-bridge'; $t0 = Get-Date   # (this user's own: never written to)
$pass = 0; $fail = 0; $sshd = $null
function Ok([string]$m) { $script:pass++; "ok    $m" }
function Bad([string]$m, $out) { $script:fail++; "FAIL  $m"; if ($out) { @($out) | Select-Object -Last 12 | ForEach-Object { "      $_" } } }
function Skip([string]$m) { "skip  $m" }
function Test-Out([string]$m, [string]$Want, $Out) { if ((@($Out) -join "`n").Contains($Want)) { Ok $m } else { Bad "$m (wanted '$Want')" $Out } }
function Test-Rc([string]$m, [int]$Want, $Out) { if ($script:rc -eq $Want) { Ok $m } else { Bad "$m (exit $($script:rc), wanted $Want)" $Out } }
function AB { $o = & $pw -NoProfile -File "$root/bin/agent-bridge.ps1" @args 2>&1; $script:rc = $LASTEXITCODE; @($o | ForEach-Object { "$_" }) }
function Read-Shared([string]$f) {   # a file another process is writing (Windows won't let Get-Content share it)
    try { $s = [IO.File]::Open($f, 'Open', 'Read', 'ReadWrite'); try { [IO.StreamReader]::new($s).ReadToEnd() } finally { $s.Dispose() } } catch { '' }
}
function Protect-Key([string]$f) {   # sshd and ssh refuse a key that others can read
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $o = icacls $f /inheritance:r /grant:r "*${sid}:F" '*S-1-5-18:F' 2>&1; if ($LASTEXITCODE) { throw "icacls $f`: $o" }
}

# Both sides keep their files in here; the client reads its ssh config from here
$env:AGENT_BRIDGE_DISCOVERY = 'off'; $env:AGENT_BRIDGE_SESSION = 'lead'
$env:LOCALAPPDATA = "$d\a-local"; $env:USERPROFILE = "$d\a-home"; $env:AGENT_BRIDGE_SSH_CONFIG = "$d\ssh_config"; $env:AGENT_BRIDGE_SIGN_KEY = "$d\a-home\sign_ed25519"   # (alpha's machine signing key, the same in every section)
foreach ($x in 'a-local', 'a-home', 'b-local', 'b-home') { [void](New-Item -ItemType Directory -Force "$d\$x") }
$keygen = Get-SshTool 'ssh-keygen'; $ssh = Get-SshTool 'ssh'
"ssh: $ssh"

try {
    # 1. The launchers: bin/agent-bridge from Git Bash (what Claude Code's hooks run, with a Windows path), and the .cmd
    $bash = @(Get-Command bash -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object Source | Where-Object { $_ -notmatch '\\(System32|WindowsApps)\\' })[0]
    $ver = (AB version) -join ''
    # (alpha's config: every section below uses it, with Git Bash here or not)
    [IO.File]::WriteAllText("$d\a.json", '{"self":"alpha","peers":{"beta":{"ssh":"lb-full","os":"windows","repo":"' + "$dd/peer" + '"}}}')
    $env:AGENT_BRIDGE_CONFIG = "$d\a.json"
    if ($bash) {
        $o = & $bash -c "`"$root\bin/agent-bridge`" version" 2>&1; Test-Out 'bin/agent-bridge from Git Bash, the plugin given as a Windows path (as hooks.json gets it)' $ver $o
        $o = '{"session_id":"lb-1","cwd":"' + $dd + '","prompt":"caf' + [char]0xe9 + ' ' + [char]0x4e2d + '"}' | & $bash -c "`"$root\bin/agent-bridge`" hook prompt --agent claude" 2>&1
        $sf = "$d\a-local\agent-bridge\activity\sessions\claude-lb-1.json"
        $got = if (Test-Path -LiteralPath $sf) { ([IO.File]::ReadAllText($sf) | ConvertFrom-Json).prompt } else { '(no session file)' }
        if ($got -ceq "caf$([char]0xe9) $([char]0x4e2d)") { Ok 'a hook payload passes through Git Bash to the journal, non-ASCII text intact' } else { Bad "hook payload through Git Bash: got [$got]" $o }
    } else { Skip 'bin/agent-bridge from Git Bash (no Git Bash here)' }
    # pair --check reads only; the host key's .pub may be an administrator's alone here (the server's installer)
    $o = @(& $pw -NoProfile -File "$root/lib/pair/pair.ps1" pair --check 2>&1 | ForEach-Object { "$_" }); $txt = $o -join "`n"
    if ($txt -match 'SSH host key|the SSH server' -and $txt -notmatch 'denied|Exception|at line') { Ok 'pair --check says where the SSH host key stands (and never fails reading it)' } else { Bad 'pair --check' $o }
    $o = & cmd /d /c "`"$root\bin\agent-bridge.cmd`" version" 2>&1; $rc = $LASTEXITCODE; Test-Out 'bin\agent-bridge.cmd runs the PowerShell client' $ver $o
    $o = & cmd /d /c "`"$root\bin\agent-bridge.cmd`" nosuch status" 2>&1; $rc = $LASTEXITCODE; Test-Rc 'and passes its exit code back (2: an unknown peer)' 2 $o

    # 2. Keys, an sshd of the test's own, and the client's ssh config
    $shell = (Get-ItemProperty HKLM:\SOFTWARE\OpenSSH -ErrorAction SilentlyContinue).DefaultShell
    if ($WithSetup) {
        $pub0 = $null   # (made below, with the others)
    } elseif ($shell -notmatch 'pwsh(\.exe)?$') {
        Skip "the peer side over ssh: this machine's SSH shell isn't PowerShell 7 (DefaultShell: $(if ($shell) { $shell } else { 'cmd.exe' })); setup/enable-ssh-windows.ps1 sets it"
        return
    }
    foreach ($k in 'hostkey', 'id', 'id-mo') { & $keygen -q -t ed25519 -N '' -f "$d\$k" -C "lb-$k"; if (-not (Test-Path "$d\$k.pub")) { throw "ssh-keygen made no $k" }; Protect-Key "$d\$k" }
    $pub = ((Get-Content "$d\id.pub" -Raw).Trim() -split ' ')[0..1] -join ' '
    $pubMo = ((Get-Content "$d\id-mo.pub" -Raw).Trim() -split ' ')[0..1] -join ' '
    # (sshd runs a forced command through PowerShell 7 -c, which exits 0 or 1 unless told the code: hence "; exit")
    [IO.File]::WriteAllText("$d\ak", "from=`"127.0.0.1,::1`",restrict $pub lb-full`nfrom=`"127.0.0.1,::1`",restrict,command=`"& '$r/bin/agent-bridge.ps1' serve --peer alpha; exit `$LASTEXITCODE`" $pubMo lb-mo`n")
    $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $l.Start(); $port = $l.LocalEndpoint.Port; $l.Stop()
    $sshdExe = @(@((Get-CimInstance Win32_Service -Filter "Name='sshd'" -ErrorAction SilentlyContinue).PathName -replace '"', '') + "$env:SystemRoot\System32\OpenSSH\sshd.exe" + @(Get-SshTool 'sshd') | Where-Object { $_ -and (Test-Path -LiteralPath $_) })[0]
    [IO.File]::WriteAllText("$d\sshd_config", (@(
        "Port $port", 'ListenAddress 127.0.0.1', "HostKey $dd/hostkey", "PidFile $dd/sshd.pid", "AuthorizedKeysFile $dd/ak",
        'PasswordAuthentication no', 'KbdInteractiveAuthentication no', 'PubkeyAuthentication yes', 'StrictModes no',
        "Subsystem sftp $((Join-Path (Split-Path $sshdExe) 'sftp-server.exe') -replace '\\', '/')",   # (scp speaks SFTP)
        "SetEnv `"LOCALAPPDATA=$dd/b-local`" `"USERPROFILE=$dd/b-home`" `"AGENT_BRIDGE_CONFIG=$dd/b.json`" `"AGENT_BRIDGE_SIGN_KEY=$dd/b-home/sign_ed25519`""
    ) -join "`n") + "`n")
    [IO.File]::WriteAllText("$d\kh", "[127.0.0.1]:$port $(((Get-Content "$d\hostkey.pub" -Raw).Trim() -split ' ')[0..1] -join ' ')`n")
    $hostBlock = { param($n, $p, $id, $kh) "Host $n`n  HostName 127.0.0.1`n  Port $p`n  User $($env:USERNAME)`n  IdentityFile $dd/$id`n  IdentitiesOnly yes`n  UserKnownHostsFile $dd/$kh`n  StrictHostKeyChecking yes`n" }
    [IO.File]::WriteAllText("$d\ssh_config", (& $hostBlock 'lb-full' $port 'id' 'kh') + (& $hostBlock 'lb-mo' $port 'id-mo' 'kh') + (& $hostBlock 'lb-real' 22 'id' 'kh-real'))
    if ($WithSetup) {   # the machine's SSH server set up by the project's own script, the test's key let in from 127.0.0.1
        & $pw -NoProfile -ExecutionPolicy Bypass -File "$root/setup/enable-ssh-windows.ps1" -SourceIPs 127.0.0.1 -PubKey "$pub agent-bridge alpha to beta" -User $env:USERNAME
        if ($LASTEXITCODE) { Bad "setup/enable-ssh-windows.ps1 exits 0 (it exited $LASTEXITCODE)" } else { Ok 'setup/enable-ssh-windows.ps1 sets the server up and lets the key in' }
        $scan = @(& (Get-SshTool 'ssh-keyscan') -t ed25519 127.0.0.1 2>$null | Where-Object { $_ -match ' ssh-ed25519 ' })
        if ($scan.Count) { [IO.File]::WriteAllText("$d\kh-real", ($scan -join "`n") + "`n") } else { Bad 'the server answers on 127.0.0.1:22 (ssh-keyscan got nothing)' }
    }
    "sshd: $sshdExe on 127.0.0.1:$port"
    $sshd = Start-Process -FilePath $sshdExe -ArgumentList @('-D', '-f', "`"$d\sshd_config`"", '-E', "`"$d\sshd.log`"") -PassThru -WindowStyle Hidden
    for ($i = 0; $i -lt 20 -and -not (Read-Shared "$d\sshd.log").Contains('Server listening'); $i++) { Start-Sleep -Milliseconds 250 }
    $who = "$(& $ssh -F "$d\ssh_config" -o BatchMode=yes lb-full 'Write-Output "over-ssh $env:LOCALAPPDATA"' 2>&1)"
    if ($who -match 'over-ssh .*b-local') { Ok "an sshd of the test's own lets the key in, into PowerShell 7, with the test's folders" }
    else { Bad 'ssh lb-full runs a PowerShell command' (@($who) + @((Read-Shared "$d\sshd.log") -split "`n" | Select-Object -Last 6)); return }

    # 3. A project with a clone for each side
    git init -q --bare "$dd/o.git"; git clone -q "$dd/o.git" "$dd/here" 2>$null
    git -C "$dd/here" -c user.email=s@example.com -c user.name=S commit -q --allow-empty -m 'one windows loopback'; git -C "$dd/here" push -q origin HEAD:main 2>$null
    git clone -q -b main "$dd/o.git" "$dd/peer" 2>$null
    [IO.File]::WriteAllText("$d\b.json", '{"self":"beta","serve":{"repos":["' + "$dd/peer" + '"],"search":false}}')
    [IO.File]::WriteAllText("$d\a-real.json", '{"self":"alpha","peers":{"beta":{"ssh":"lb-real","os":"windows","repo":"' + "$dd/peer" + '"}}}')
    [IO.File]::WriteAllText("$d\a-mo.json", '{"self":"alpha","peers":{"beta":{"ssh":"lb-mo","os":"windows"}}}')

    if ($bash) {   # an agent in Git Bash names a local file /tmp/...: the client gets it as typed, and must find it
        $o = & $bash -c "printf 'LF:10\nLH:9\n' > /tmp/ab-lb-$PID.lcov && cd '$dd/here' && AGENT_BRIDGE_CONFIG='$dd/a.json' '$r/bin/agent-bridge' guard lbcov --lcov /tmp/ab-lb-$PID.lcov; c=`$?; rm -f /tmp/ab-lb-$PID.lcov; exit `$c" 2>&1
        $script:rc = $LASTEXITCODE; Test-Rc 'from Git Bash, a /tmp path to a local file (guard --lcov) is found' 0 $o
    }

    # 4. The Windows peer side, over the test's sshd (and the machine's own, set up above, with -WithSetup)
    $passes = @(@{ L = 'loopback'; Cfg = "$d\a.json" }) + @(if ($WithSetup) { @{ L = 'port 22'; Cfg = "$d\a-real.json" } })
    Push-Location "$d\here"
    try {
        foreach ($ps in $passes) {
            $L = $ps.L; $env:AGENT_BRIDGE_CONFIG = $ps.Cfg
            $o = AB beta ping; Test-Out "${L}: ping: the Windows peer side answers" 'beta up ' $o
            $o = AB beta run -c 'Write-Output "hello over ssh"'; Test-Out "${L}: run over ssh" 'hello over ssh' $o
            $uni = "caf$([char]0xe9) $([char]0x4e2d)"
            $o = AB beta run -c "Write-Output '$uni'"; Test-Out "${L}: run: non-ASCII output comes back intact" $uni $o
            $o = AB beta sync lbw; Test-Out "${L}: sync sends a bundle and makes the job worktree" 'worktree ' $o
            $o = AB beta job lbw -c 'Write-Output a' -c 'exit 7'; Test-Rc "${L}: a job's exit code comes back (the Windows runner)" 7 $o
            $o = AB beta logs lbw; Test-Out "${L}: its log too" 'exit 7' $o
            if ($L -eq 'loopback') {   # the runner starts outside the session (WMI), yet records where that session does
                $ev = (Get-ChildItem "$d\b-local\agent-bridge\activity\events-*.jsonl" -ErrorAction SilentlyContinue | ForEach-Object { Read-Shared $_.FullName }) -join ''
                if ($ev.Contains('"src":"job"')) { Ok "${L}: the job's runner records in the peer session's journal" } else { Bad "${L}: no job events in the peer session's journal" }
            }
            $o = AB beta job lbw --expect made.txt -c 'Write-Output x'; Test-Rc "${L}: an expected output that isn't made: exit 65" 65 $o
            $o = AB beta job lbw -c "Set-Content -LiteralPath made.txt -Value made-on-beta" -c 'git -c user.email=s@example.com -c user.name=S commit -q --allow-empty -m from-beta'
            Test-Rc "${L}: a job that makes a file and a commit" 0 $o
            $o = AB beta get lbw made.txt "$d\got.txt"; if ((Test-Path "$d\got.txt") -and (Get-Content "$d\got.txt" -Raw) -match 'made-on-beta') { Ok "${L}: get copies the job's file back" } else { Bad "${L}: get" $o }
            Remove-Item "$d\got.txt" -ErrorAction SilentlyContinue
            $o = AB beta fetch lbw; $null = git rev-parse -q --verify 'from-beta/lbw' 2>$null
            if ($LASTEXITCODE -eq 0) { Ok "${L}: fetch brings the job's commit back as from-beta/lbw" } else { Bad "${L}: fetch" $o }
            $o = AB beta ls; Test-Out "${L}: ls shows the job" 'job=lbw' $o
            # In the background, a job outlives the ssh session that started it
            $o = AB beta job lbw --bg -c 'Start-Sleep 5' -c 'Write-Output bg-done'; Test-Rc "${L}: job --bg returns at once" 0 $o
            $o = AB beta wait lbw --timeout 120; Test-Rc "${L}: wait: the background job ran to its end after its session closed" 0 $o
            $o = AB beta logs lbw; Test-Out "${L}: with its output in the log" 'bg-done' $o
            $o = AB beta job lbw --bg -c 'Start-Sleep 300'
            $o = AB beta wait lbw --timeout 3; Test-Rc "${L}: wait --timeout gives up with 124" 124 $o
            $o = AB beta stop lbw; $o2 = AB beta wait lbw --timeout 60; Test-Rc "${L}: stop: the job ends with 143" 143 (@($o) + @($o2))
            $o = AB beta msg any --request 'over a real link to Windows'; $id = @($o | Where-Object { $_ -match '^\d{8}T\d{6}-' })[0]
            if ($id -and (Test-Path "$d\peer\.git\agent-bridge-mail\inbox\$id.json")) { Ok "${L}: a message is delivered into the clone's mailbox" } else { Bad "${L}: msg" $o }
            $o = AB beta msg any 'for the machine' --machine; $id = @($o | Where-Object { $_ -match '^\d{8}T\d{6}-' })[0]
            $mb = if ($L -eq 'loopback') { "$d\b-local" } else { [Environment]::GetFolderPath('LocalApplicationData') }
            if ($id -and (Test-Path (Join-Path $mb "agent-bridge\mail\inbox\$id.json"))) { Ok "${L}: and one into the machine's own mailbox" } else { Bad "${L}: msg --machine" $o }
            $o = AB beta status; Test-Rc "${L}: status" 0 $o
            $o = AB monitor --once; Test-Out "${L}: monitor --once shows the machines" 'MACHINES' $o
            $o = AB beta doctor; "--- ${L}: doctor (shown, not judged)"; @($o) | Select-Object -Last 25 | ForEach-Object { "      $_" }
            $o = AB beta done lbw --force; Test-Rc "${L}: done removes the job" 0 $o
            $o = AB beta clean; Test-Rc "${L}: clean" 0 $o
        }

        # 5. One long poll per peer for every mailbox (D1): two projects, each with a watch on beta (which runs this
        # version, so it has hold); one call holds for both, and a message landing for either comes at once
        $env:AGENT_BRIDGE_CONFIG = "$d\a.json"
        [void](New-Item -ItemType Directory -Force "$d\b-local\agent-bridge"); [IO.File]::WriteAllText("$d\b-local\agent-bridge\current.txt", $r)
        git init -q --bare "$dd/o2.git"; git clone -q "$dd/o2.git" "$dd/here2" 2>$null
        git -C "$dd/here2" -c user.email=s@example.com -c user.name=S commit -q --allow-empty -m 'two windows loopback'; git -C "$dd/here2" push -q origin HEAD:main 2>$null
        git clone -q -b main "$dd/o2.git" "$dd/peer2" 2>$null
        $a1 = [IO.File]::ReadAllText("$d\a.json") | ConvertFrom-Json -AsHashtable; $a1.peers.beta.repos = @{ here = "$dd/peer"; here2 = "$dd/peer2" }; $a1.peers.beta.Remove('repo')
        [IO.File]::WriteAllText("$d\a-d1.json", ($a1 | ConvertTo-Json -Depth 6))
        $b1 = [IO.File]::ReadAllText("$d\b.json") | ConvertFrom-Json -AsHashtable; $b1.serve.repos = @("$dd/peer", "$dd/peer2"); [IO.File]::WriteAllText("$d\b.json", ($b1 | ConvertTo-Json -Depth 6))
        $env:AGENT_BRIDGE_CONFIG = "$d\a-d1.json"; $env:AGENT_BRIDGE_WAIT = '12'; $env:AGENT_BRIDGE_TRACE = "$d\d1-trace"
        foreach ($h in "$d\here", "$d\here2") { Push-Location $h; [void](AB beta exchange); Pop-Location }   # (each learns beta's version)
        [IO.File]::WriteAllText("$d\d1-trace", '')
        $ws = foreach ($h in "$d\here", "$d\here2") { Start-Process -FilePath $pw -ArgumentList @('-NoProfile', '-File', "$root/bin/agent-bridge.ps1", 'watch', '--new', '--interval', '2', '--timeout', '24') -WorkingDirectory $h -RedirectStandardOutput "$h.d1.out" -RedirectStandardError "$h.d1.err" -WindowStyle Hidden -PassThru }
        Start-Sleep 7
        $ids = @()
        foreach ($k in 1, 2) {
            $pdir = if ($k -eq 1) { "$d\peer" } else { "$d\peer2" }; $ob = "$pdir\.git\agent-bridge-mail\outbox\alpha"; [void](New-Item -ItemType Directory -Force $ob)
            $id = "20990101T00000$k-beta-d1d1d1d$k"; $ids += $id
            [IO.File]::WriteAllText("$ob\.t", "{`"protocol`":`"agent-bridge/3`",`"id`":`"$id`",`"from`":`"beta/x`",`"to`":`"alpha/any`",`"kind`":`"note`",`"subject`":`"for one project`",`"body`":`"d1`",`"created_epoch`":1}")
            Move-Item -LiteralPath "$ob\.t" -Destination "$ob\$id.json"; Start-Sleep 1
        }
        $ws | Wait-Process -Timeout 60 -ErrorAction SilentlyContinue
        $got = 0; foreach ($k in 1, 2) { $h = if ($k -eq 1) { "$d\here" } else { "$d\here2" }; if ((Get-Content "$h.d1.out" -Raw -ErrorAction SilentlyContinue) -match "msg id=$($ids[$k - 1])") { $got++ } }
        if ($got -eq 2) { Ok 'D1: each project''s watch got the message for it' } else { Bad "D1: $got of 2 watches got their message" @((Get-Content "$d\here.d1.out" -ErrorAction SilentlyContinue) + (Get-Content "$d\here.d1.err" -ErrorAction SilentlyContinue)) }
        $tr = @(Get-Content "$d\d1-trace" -ErrorAction SilentlyContinue)
        if ($tr -match ' hold ') { Ok 'D1: the peer was asked with hold' } else { Bad 'D1: no hold call' $tr }
        if (-not ($tr -match ' exchange ')) { Ok 'D1: and with no other exchange' } else { Bad 'D1: exchanges besides the hold' $tr }
        Remove-Item Env:AGENT_BRIDGE_WAIT, Env:AGENT_BRIDGE_TRACE -ErrorAction SilentlyContinue

        # 6. Replicated logs (D2), the PowerShell client: a log entry beta wrote comes back to alpha by a sync round after
        # alpha lost it, checked with beta's own signing key; one whose bytes were changed on beta's side is set aside.
        # Each side signs with its own key (AGENT_BRIDGE_SIGN_KEY), or alpha's key would "check" beta's entries.
        $env:AGENT_BRIDGE_CONFIG = "$d\a.json"; $env:AGENT_BRIDGE_SIGN_KEY = "$d\a-home\sign_ed25519"; $env:AGENT_BRIDGE_SYNC_EVERY = '0'
        [IO.File]::WriteAllText("$d\b-client.json", '{"self":"beta","peers":{"alpha":{"ssh":"lb-nowhere","os":"windows","repo":"' + "$dd/here" + '"}}}')
        function ABB {   # the PowerShell client as beta, in beta's clone: its pushes to alpha fail, so its mail waits there for alpha's pull
            $s = @{ L = $env:LOCALAPPDATA; U = $env:USERPROFILE; K = $env:AGENT_BRIDGE_SIGN_KEY; C = $env:AGENT_BRIDGE_CONFIG }
            $env:LOCALAPPDATA = "$d\b-local"; $env:USERPROFILE = "$d\b-home"; $env:AGENT_BRIDGE_SIGN_KEY = "$d\b-home\sign_ed25519"; $env:AGENT_BRIDGE_CONFIG = "$d\b-client.json"
            Push-Location "$d\peer"; try { AB @args } finally { Pop-Location; $env:LOCALAPPDATA = $s.L; $env:USERPROFILE = $s.U; $env:AGENT_BRIDGE_SIGN_KEY = $s.K; $env:AGENT_BRIDGE_CONFIG = $s.C }
        }
        $am = "$d\here\.git\agent-bridge-mail"; $bm = "$d\peer\.git\agent-bridge-mail"
        $lose = { param($i) foreach ($x in "log\$i.json", "archive\$i.json", "inbox\$i.json", "esigs\$i.sig", "read\$i") { Remove-Item -LiteralPath "$am\$x" -Force -ErrorAction SilentlyContinue } }
        [void](AB beta exchange)   # (each side learns the other's signing key)
        $o = ABB log add --kind decision 'Ship the Windows build first'; $l1 = @($o | Where-Object { $_ -match '^\d{8}T\d{6}-' })[0]
        [void](AB beta exchange); [void](AB log)
        if ($l1 -and (Test-Path "$am\log\$l1.json")) { Ok 'D2: beta''s log entry reaches alpha with the exchange' } else { Bad 'D2: beta''s log entry' $o }
        if ((Test-Path "$am\esigs\$l1.sig") -and (Get-Item "$am\esigs\$l1.sig").Length) { Ok 'D2: with its author''s event signature beside it' } else { Bad 'D2: no event signature kept' }
        & $lose $l1
        $o = AB beta exchange; [void](AB log)
        if (Test-Path "$am\log\$l1.json") { Ok 'D2: alpha lost it, and a sync round brought it back, checked with beta''s key' } else { Bad 'D2: the sync round' @($o + @(Get-Content "$am\relay-rejected.log" -ErrorAction SilentlyContinue)) }
        $o = ABB log add --kind finding 'The installer needs ten minutes'; $l2 = @($o | Where-Object { $_ -match '^\d{8}T\d{6}-' })[0]
        [void](AB beta exchange); [void](AB log); & $lose $l2
        foreach ($x in "$bm\sent\$l2.json", "$bm\log\$l2.json") { if (Test-Path -LiteralPath $x) { [IO.File]::WriteAllText($x, ([IO.File]::ReadAllText($x) -replace 'ten minutes', 'two minutes')) } }
        $o = AB beta exchange; [void](AB log)
        if ((Test-Path "$am\relay-rejected\$l2.json") -and -not (Test-Path "$am\log\$l2.json")) { Ok 'D2: an entry whose bytes changed on the way (its signature intact) is set aside' }
        else { Bad 'D2: the changed entry was taken' @($o + @(Get-Content "$am\relay-rejected.log" -ErrorAction SilentlyContinue)) }
        # The key alpha sends with an exchange is its machine signing key, also when mail is queued (the per-peer key
        # used for the messages themselves must never stand in for it), and what it signs with that key checks out on beta
        $o = AB beta log add --kind note 'Queued with mail: signed with the machine key'; $l3 = @($o | Where-Object { $_ -match '^\d{8}T\d{6}-' })[0]
        [void](AB beta msg any 'one more in the outbox'); [void](AB beta exchange)
        $apub = (([IO.File]::ReadAllText("$d\a-home\sign_ed25519.pub")).Trim() -split '\s+')[1]
        $pin = @(Get-Content "$d\allowed_signers.events" -ErrorAction SilentlyContinue | Where-Object { ($_ -split ' ')[0] -ceq 'alpha' })
        if ($pin.Count -eq 1 -and ($pin[0] -split ' ')[-1] -ceq $apub) { Ok 'D2: beta pinned alpha''s machine signing key, not the key alpha uses for messages to it' } else { Bad 'D2: the key beta pinned for alpha' $pin }
        $cf = @(Get-ChildItem "$d\a-local", "$d\b-local" -Recurse -Filter 'signkey-conflict-*' -File -ErrorAction SilentlyContinue)
        if (-not $cf.Count) { Ok 'D2: no signing-key conflict on either side, with mail queued' } else { Bad 'D2: a signing-key conflict' @($cf | ForEach-Object { "$($_.FullName): $(Get-Content $_.FullName)" }) }
        $bf = @("$bm\inbox\$l3.json", "$bm\log\$l3.json", "$bm\archive\$l3.json") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        $vo = if ($bf -and (Test-Path -LiteralPath "$bm\esigs\$l3.sig")) { [IO.File]::ReadAllBytes($bf) | ssh-keygen -Y verify -f "$d\allowed_signers.events" -I alpha -n agent-bridge-event -s "$bm\esigs\$l3.sig" 2>&1 } else { 'no entry or no signature on beta' }
        if ($LASTEXITCODE -eq 0 -and "$vo" -match 'Good') { Ok 'D2: alpha''s log entry, sent with mail queued, checks out on beta against alpha''s pinned key' } else { Bad 'D2: alpha''s event signature on beta' @($vo) }
        Remove-Item Env:AGENT_BRIDGE_SYNC_EVERY -ErrorAction SilentlyContinue

        if ($WithSetup) {   # unpair's part in sshd (elevated): the key goes from administrators' keys, and lets nobody in
            & $pw -NoProfile -ExecutionPolicy Bypass -File "$root/setup/enable-ssh-windows.ps1" -Remove 'agent-bridge alpha to beta'
            $x = "$(& $ssh -F "$d\ssh_config" -o BatchMode=yes lb-real 'Write-Output still-in' 2>&1)"
            if ($LASTEXITCODE -ne 0 -and $x -notmatch 'still-in') { Ok 'setup -Remove: the unpaired key no longer logs in' } else { Bad 'setup -Remove: the key still logs in' $x }
        }

        # 5. A key whose forced command is this plugin's serve: whatever is asked for, serve runs
        $x = "$('agent-bridge-x' | & $ssh -F "$d\ssh_config" -o BatchMode=yes lb-mo 'Write-Output ran-a-command' 2>&1)"
        if ($x -match 'SERVE_ONLY=1' -and $x -notmatch 'ran-a-command') { Ok 'the messages-only key runs serve, whatever command is asked for' } else { Bad 'the messages-only key answered' $x }
        $env:AGENT_BRIDGE_CONFIG = "$d\a-mo.json"
        $o = AB beta ping; Test-Out 'a messages-only key: ping (through serve)' 'beta up ' $o
        if (([IO.File]::ReadAllText("$d\a-mo.json") | ConvertFrom-Json).peers.beta.link -eq 'messages') { Ok 'and the link is noted as messages-only' } else { Bad 'the link is noted' ([IO.File]::ReadAllText("$d\a-mo.json")) }
        $o = AB beta msg any 'over the messages-only key'; $id = @($o | Where-Object { $_ -match '^\d{8}T\d{6}-' })[0]
        if ($id -and (Test-Path "$d\peer\.git\agent-bridge-mail\inbox\$id.json")) { Ok 'a message is delivered through serve' } else { Bad 'msg through serve' $o }
        $o = AB beta run -c 'Write-Output no'; Test-Out 'run is refused there' 'takes only messages' $o
    } finally { Pop-Location }
} finally {
    if ($sshd -and -not $sshd.HasExited) { Stop-Process -Id $sshd.Id -Force -ErrorAction SilentlyContinue }
    Get-CimInstance Win32_Process -Filter "Name='sshd.exe' or Name='sshd-session.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like "*$d*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if ($Keep) { "kept: $d" } else { Start-Sleep -Milliseconds 500; Remove-Item -Recurse -Force $d -ErrorAction SilentlyContinue }
}
if (-not $WithSetup) {
    $leak = @(Get-ChildItem (Join-Path $realAb 'activity/jobs/alpha-*-lbw.json'), (Join-Path $realAb 'mail/inbox/*.json') -ErrorAction SilentlyContinue | Where-Object LastWriteTime -gt $t0)
    if ($leak.Count) { Bad "this user's own $realAb was written to" $leak.FullName } else { Ok "nothing of the test's in this user's own $realAb" }
}
""; "$pass passed, $fail failed"
if ($fail) { exit 1 }
