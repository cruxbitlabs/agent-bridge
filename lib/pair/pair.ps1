# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
#Requires -Version 7.4

<#
.SYNOPSIS
  agent-bridge: find other machines on the LAN and pair with them (PowerShell 7; the twin of lib/pair/pair.sh, and
  the two interoperate). bin/agent-bridge.ps1 hands these commands over; they work outside any repository.

.DESCRIPTION
  discover [--seconds N] [--json]      machines running agent-bridge on the LAN, pairing now or advertising
  pair [<peer>] [--network CIDR[,...]] [--no-accept] [--messages-only] [--timeout S] [--bg] [--host <ssh target>]
                                       pair with a machine running `pair` at the same time: both show the same
                                       6-digit code; the owner confirms it on each, and only then is anything written
  pair --status | --confirm | --cancel
                                       --confirm asks the owner (this console, or a dialog on this machine's desktop)
                                       for the code the OTHER machine shows; it takes no code itself
  unpair <peer> [--yes]                remove what pairing wrote here for <peer>
  advertise --install | --uninstall | --status | --run
  fleet init | join | show | status | leave | accept on|off [--network CIDR]
                                       a fleet key: machines holding the same key pair without the code, and with
                                       "accept on" and advertise running, answer a member's `pair --fleet` by itself
  pair --fleet                         pair with every fleet member that accepts joins

  The protocol (commit, then reveal; the code over both sides' fields) is described in lib/pair/pair.sh. On Windows,
  letting the peer in (its key, the firewall rule for its addresses, the sshd hardening) is done by
  setup/enable-ssh-windows.ps1 -Add, which needs an elevated PowerShell: pair asks for it (UAC) when it isn't.
#>
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
# This copy's version: announced with the commitment (not part of the code), to name a version mismatch
$MyAb = try { $v = [string](Get-Content -LiteralPath (Join-Path $Root '.claude-plugin/plugin.json') -Raw | ConvertFrom-Json).version; if ($v -match '^\d{1,4}(\.\d{1,4}){1,3}$') { $v } else { '' } } catch { '' }
# For a code that doesn't match: whether the two machines run different agent-bridge versions (a newer one may compute
# the code differently), from the commitment the peer announced. Empty when they match
function Get-VerHint([string]$Peer, [string]$V) {
    if (-not $V) { if ($MyAb) { " ($Peer runs an agent-bridge older than this one, $MyAb`: run agent-bridge update there, then pair again)" } }
    elseif ($V -match '^\d{1,4}(\.\d{1,4}){1,3}$' -and $V -ne $MyAb) { " ($Peer runs agent-bridge $V, this machine $(if ($MyAb) { $MyAb } else { '?' }): run agent-bridge update on the older one, then pair again)" }
}
$Mdns = Join-Path $Root 'lib/discovery/mdns.ps1'
$Pwsh = (Get-Process -Id $PID).Path
$PT = '_agent-bridge-pair._tcp'; $AT = '_agent-bridge._tcp'; $Proto = 'agent-bridge-pair/2'   # (2: the tier each side grants is in the commitment and the code)
. (Join-Path $PSScriptRoot 'ssh.ps1')
$SshExe = Get-SshTool 'ssh'; $KeygenExe = Get-SshTool 'ssh-keygen'

function Say([string]$m) { [Console]::Error.WriteLine("agent-bridge: $m") }
function Stop-Usage([string]$m) { if (-not (Write-UiErr $m)) { Say $m }; exit 2 }
. (Join-Path $Root 'lib/ui/ui.ps1')   # how pairing looks in a console (Write-Ui*, Get-Ui*)
function Show-CheckLines($C) {   # pair --check: in a console a checklist, else its lines
    if (-not $script:UI) { $C.Lines | ForEach-Object { Out-Line $_ }; return }
    Write-UiHead 'Ready to pair?' 'what this machine needs; nothing is changed'
    foreach ($l in $C.Lines) {
        if ($l.StartsWith('ok    ')) { Write-UiCheck ok $l.Substring(6) } elseif ($l.StartsWith('warn  ')) { Write-UiCheck warn $l.Substring(6) } elseif ($l.StartsWith('needs the owner: ')) { Write-UiCheck need $l.Substring(17) }
    }
    Out-Line ''
    if ($C.Needs) { Out-Line "  $(Get-UiC '1;31' "Not ready yet: $($C.Needs) to fix first (marked $(if ($script:UU) { [char]0x2717 } else { '[!!]' }) above)")" }
    else { Out-Line "  $(Get-UiC '1;32' 'Ready to pair')"; Write-UiWrap 2 'Run this here and on the other machine, at about the same time:'; Out-Line ''; Write-UiCmd 'agent-bridge pair' '' }
    Out-Line ''
}

# On Windows the profile ($HOME follows USERPROFILE), where Windows' ssh looks, whatever HOME a Git Bash sets
$HomeDir = if ($IsWindows -or -not $env:HOME) { $HOME } else { $env:HOME }
# (the same folders as bin/agent-bridge.ps1 and the bash side: XDG_CONFIG_HOME and XDG_CACHE_HOME when they are set)
$UserCfg = if ($env:AGENT_BRIDGE_CONFIG) { $env:AGENT_BRIDGE_CONFIG } else { Join-Path $(if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HomeDir '.config' }) 'agent-bridge/peers.json' }
$CacheDir = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } elseif ($env:XDG_CACHE_HOME) { Join-Path $env:XDG_CACHE_HOME 'agent-bridge' } else { Join-Path $HomeDir '.cache/agent-bridge' }
$SshDir = if ($env:AGENT_BRIDGE_SSH_DIR) { $env:AGENT_BRIDGE_SSH_DIR } else { Join-Path $HomeDir '.ssh' }
$StateDir = Join-Path $CacheDir 'pair'; $StFile = Join-Path $StateDir 'state'

function Read-Cfg {
    if (-not (Test-Path -LiteralPath $UserCfg)) { return [ordered]@{} }
    try { $c = Get-Content -LiteralPath $UserCfg -Raw | ConvertFrom-Json -AsHashtable } catch { Stop-Usage "$UserCfg isn't JSON (check it)" }
    if ($c -isnot [Collections.IDictionary]) { Stop-Usage "$UserCfg isn't a JSON object" }
    $c
}
$Cfg = Read-Cfg
$Self = if ($env:AGENT_BRIDGE_SELF) { $env:AGENT_BRIDGE_SELF } elseif ($Cfg.self) { [string]$Cfg.self } else {
    (([Net.Dns]::GetHostName() -split '\.')[0].ToLowerInvariant() -replace '[^a-z0-9-]', '-').TrimStart('-') }
if ($Self.Length -gt 24) { $Self = $Self.Substring(0, 24) }
if ($Self -cnotmatch '^[a-z0-9][a-z0-9-]{0,23}$') { Stop-Usage "this machine's name '$Self' must be lowercase letters, digits and dashes (set `"self`" in $UserCfg)" }
$MyOs = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'linux' }
$MyUser = if ($env:AGENT_BRIDGE_USER) { $env:AGENT_BRIDGE_USER } elseif ($env:USERNAME) { $env:USERNAME } else { $env:USER }
$MyHost = if ($env:DS_HOST) { $env:DS_HOST } else { (([Net.Dns]::GetHostName() -split '\.')[0]) + '.local' }
$HostKeyFile = if ($env:AGENT_BRIDGE_HOST_KEY) { $env:AGENT_BRIDGE_HOST_KEY } elseif ($IsWindows) { Join-Path $env:ProgramData 'ssh/ssh_host_ed25519_key.pub' } else { '/etc/ssh/ssh_host_ed25519_key.pub' }
# This machine's LAN interfaces (lib/discovery/lan.ps1: not VPN tunnels, container or VM networks). A peer reached over
# a VPN: AGENT_BRIDGE_MY_IPS, or pair --network on the other side.
. (Join-Path $Root 'lib/discovery/lan.ps1')
function Get-MyIPs {
    if ($env:AGENT_BRIDGE_MY_IPS) { return $env:AGENT_BRIDGE_MY_IPS }
    (@(Get-LanAddrs | ForEach-Object { $_.Addr } |
            Sort-Object { if ($_ -match '^(192\.168|10)\.') { 0 } elseif ($_ -match '^172\.(1[7-9]|2\d|3[01])\.') { 2 } else { 1 } })) -join ',' | ForEach-Object {
        $out = ''; foreach ($a in ($_ -split ',')) { if (($out.Length + $a.Length + 1) -gt 200) { break }; $out = if ($out) { "$out,$a" } else { $a } }; $out }   # fits one TXT entry
}
function Test-Tty { -not [Console]::IsInputRedirected -and -not $env:PAIR_BG }

# --- Discovery: mdns.ps1, or a folder standing in for the network (AGENT_BRIDGE_DISCOVERY=dir:<path>, the tests) ---
$Disc = if ($env:AGENT_BRIDGE_DISCOVERY) { $env:AGENT_BRIDGE_DISCOVERY } else { 'pwsh' }
if ($Disc -ne 'pwsh' -and -not $Disc.StartsWith('dir:') -and $Disc -ne 'off') { Stop-Usage "AGENT_BRIDGE_DISCOVERY is pwsh, off or dir:<path> here (has '$Disc')" }
function Test-Txt([string]$t) { $t -cmatch '^[a-z]{1,8}=[A-Za-z0-9+/=.,:_@-]{0,240}$' }
# A background child that redirects a stream. On Windows, Start-Process then creates it with every inheritable handle
# of this process, this process's own stdout and stderr among them: a caller reading those (an agent running
# `pair --bg`, whose output is a pipe) would wait for the child to end, for a pairing worker the whole pairing. They're
# made not inheritable for the moment of the launch (they're the only inheritable handles a pwsh process has: .NET
# opens its own files not inheritable), so the child holds only the streams it was given.
function Start-Detached([hashtable]$Sp) {
    if (-not $IsWindows) { return Start-Process @Sp }
    if (-not ('AgentBridge.StdHandles' -as [type])) {
        Add-Type -Namespace AgentBridge -Name StdHandles -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int n);
[DllImport("kernel32.dll")] public static extern bool GetHandleInformation(IntPtr h, out uint flags);
[DllImport("kernel32.dll")] public static extern bool SetHandleInformation(IntPtr h, uint mask, uint flags);
'@
    }
    $T = [AgentBridge.StdHandles]; $off = @()
    foreach ($n in -11, -12) {   # STD_OUTPUT_HANDLE, STD_ERROR_HANDLE
        $h = $T::GetStdHandle($n); [uint32]$f = 0
        if ($h -ne [IntPtr]::Zero -and $h -ne [IntPtr]::new(-1) -and $T::GetHandleInformation($h, [ref]$f) -and ($f -band 1)) {
            if ($T::SetHandleInformation($h, 1, 0)) { $off += $h }   # HANDLE_FLAG_INHERIT
        }
    }
    try { Start-Process @Sp } finally { foreach ($h in $off) { [void]$T::SetHandleInformation($h, 1, 1) } }
}
# Start-Process joins its arguments with spaces: quote the ones that hold spaces or quotes (paths under "C:\Users\Jane Doe")
function ConvertTo-ArgList([string[]]$A) { @($A | ForEach-Object { if ($_ -eq '' -or $_ -match '[\s"]') { '"' + ($_ -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' } else { $_ } }) }
function Start-Publish([string]$Inst, [string]$Type, [string[]]$Txt, [int]$Seconds = 0) {
    foreach ($t in $Txt) { if (-not (Test-Txt $t)) { throw "not a valid TXT entry: '$t'" } }
    if ($Disc -eq 'off') { throw 'discovery is off (AGENT_BRIDGE_DISCOVERY=off)' }
    if ($Disc.StartsWith('dir:')) {
        $d = Join-Path $Disc.Substring(4) $Type; New-Item -ItemType Directory -Force $d | Out-Null
        $f = Join-Path $d $Inst
        [IO.File]::WriteAllText("$f.tmp", "$Inst`t$MyHost`t22`t$($Txt -join ' ')`n"); Move-Item -Force "$f.tmp" $f
        return @{ File = $f }
    }
    $a = @('-NoProfile', '-NonInteractive', '-File', $Mdns, '-Announce', '-Instance', $Inst, '-Type', $Type, '-Port', '22', '-Txt', ($Txt -join '|'), '-HostName', $MyHost, '-Parent', "$PID")
    if ($Seconds) { $a += @('-Seconds', "$Seconds") }
    if ($Type -eq $AT) { $a += @('-Interval', '20') }
    $sp = @{ FilePath = $Pwsh; ArgumentList = (ConvertTo-ArgList $a); PassThru = $true }
    if ($IsWindows) { $sp.WindowStyle = 'Hidden' } else { $sp.RedirectStandardOutput = '/dev/null' }
    @{ Proc = (Start-Process @sp) }
}
function Stop-Publish($h) {
    if (-not $h) { return }
    if ($h.File) { Remove-Item -LiteralPath $h.File -Force -ErrorAction SilentlyContinue }
    if ($h.Proc) { try { $h.Proc.Kill() } catch { } }
}
function Start-Watch([string]$Type, [string]$Raw) {
    if ($Disc.StartsWith('dir:')) { return @{ Dir = (Join-Path $Disc.Substring(4) $Type) } }
    if ($Disc -eq 'off') { throw 'discovery is off (AGENT_BRIDGE_DISCOVERY=off)' }
    [IO.File]::WriteAllText($Raw, '')
    $sp = @{ FilePath = $Pwsh; ArgumentList = (ConvertTo-ArgList @('-NoProfile', '-NonInteractive', '-File', $Mdns, '-Browse', '-Type', $Type, '-Parent', "$PID")); PassThru = $true; RedirectStandardOutput = $Raw }
    if ($IsWindows) { $sp.WindowStyle = 'Hidden' }
    @{ Proc = (Start-Detached $sp); Raw = $Raw }
}
function Stop-Watch($w) { if ($w -and $w.Proc) { try { $w.Proc.Kill() } catch { } } }
# Records seen so far: the latest of each instance, as @{ Inst; Host; Port; Txt = @{k = v} }; malformed ones dropped
function Get-Seen($w) {
    $lines = if ($w.Dir) { @(if (Test-Path -LiteralPath $w.Dir) { Get-ChildItem -LiteralPath $w.Dir -File | Where-Object { $_.Name -notlike '*.tmp' } | ForEach-Object { try { [IO.File]::ReadAllText($_.FullName) } catch { } } }) }
    else { @(try { $fs = [IO.FileStream]::new($w.Raw, 'Open', 'Read', 'ReadWrite'); $sr = [IO.StreamReader]::new($fs); $sr.ReadToEnd(); $sr.Dispose() } catch { '' }) }
    $last = [ordered]@{}
    foreach ($l in (($lines -join "`n") -split "`n")) {
        $f = $l.TrimEnd("`r") -split "`t"
        if ($f.Count -ne 4 -or $f[0] -cnotmatch '^[a-z0-9][a-z0-9_-]*$') { continue }
        $kv = @{}; $ok = $true
        foreach ($t in ($f[3] -split ' ' | Where-Object { $_ })) { if ($t -cnotmatch '^[a-z]+=[A-Za-z0-9+/=.,:_@-]*$') { $ok = $false; break }; $i = $t.IndexOf('='); $kv[$t.Substring(0, $i)] = $t.Substring($i + 1) }
        if ($ok) { $last[$f[0]] = @{ Inst = $f[0]; Host = $f[1]; Port = $f[2]; Txt = $kv } }
    }
    $last
}

# --- Small helpers ---
function Get-Sha256([string]$s) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))).ToLowerInvariant() }
function Get-RandHex([int]$n) { [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes($n)).ToLowerInvariant() }
function Test-IPv4([string]$a) { $a -match '^\d{1,3}(\.\d{1,3}){3}$' -and -not @($a -split '\.' | Where-Object { [int]$_ -gt 255 }).Count }
function Test-Cidr([string]$a) { $n, $b = $a -split '/', 2; (Test-IPv4 $n) -and ($null -eq $b -or $b -match '^([0-9]|[12][0-9]|3[0-2])$') }
# Where the owner may let peers in from: a private (RFC 1918) or carrier-grade NAT (VPN) range, or a documentation
# range (the examples), /16 or narrower. Never the internet, never "everywhere".
function Test-LanCidr([string]$a) {
    if (-not (Test-Cidr $a)) { return $false }
    $n, $b = $a -split '/', 2; $bits = if ($null -eq $b) { 32 } else { [int]$b }
    if ($bits -lt 16) { return $false }
    $o = [int[]]($n -split '\.'); $x = $o[0]; $y = $o[1]; $z = $o[2]
    # (the three documentation /24s only: the rest of 192.0/16, 198.51/16 and 203.0/16 is the internet)
    $x -eq 10 -or ($x -eq 172 -and $y -ge 16 -and $y -le 31) -or ($x -eq 192 -and $y -eq 168) -or ($x -eq 100 -and $y -ge 64 -and $y -le 127) -or
        ($x -eq 198 -and $y -in 18, 19) -or
        ($bits -ge 24 -and (($x -eq 192 -and $y -eq 0 -and $z -eq 2) -or ($x -eq 198 -and $y -eq 51 -and $z -eq 100) -or ($x -eq 203 -and $y -eq 0 -and $z -eq 113)))
}
function Test-List([scriptblock]$Test, [string]$List) { $xs = @($List -split ',' | Where-Object { $_ }); $xs.Count -gt 0 -and -not @($xs | Where-Object { -not (& $Test $_) }).Count }
function Test-Key([string]$k) { $k -cmatch '^AAAAC3NzaC1lZDI1NTE5[A-Za-z0-9+/]{40,80}=*$' }
function Test-Name([string]$n) { $n -cmatch '^[a-z0-9][a-z0-9-]{0,23}$' }
# This machine's SSH host key (its public half), or $null. On Windows the server's installer lets only elevated
# administrators read even the .pub; setup/enable-ssh-windows.ps1 makes it readable (it is public). Until then the
# running server is asked on the loopback, as anyone on the LAN could ask it, but only when the port's listener is the
# sshd service itself: on Windows any program may listen on port 22.
function Get-HostKey {
    try { $k = ((Get-Content -LiteralPath $HostKeyFile -TotalCount 1 -ErrorAction Stop) -split ' ')[1]; if (Test-Key $k) { return $k } } catch { }
    if (-not $IsWindows -or $env:AGENT_BRIDGE_HOST_KEY) { return $null }
    try {
        $svcPid = (Get-CimInstance Win32_Service -Filter "Name='sshd'" -ErrorAction Stop).ProcessId
        $port = 22; $pl = @(Get-Content -LiteralPath (Join-Path $env:ProgramData 'ssh/sshd_config') -ErrorAction Stop | Where-Object { $_ -match '^\s*Port\s+(\d+)' } | Select-Object -First 1)
        if ($pl -and $pl[0] -match '^\s*Port\s+(\d+)') { $port = [int]$Matches[1] }
        if (-not $svcPid -or -not @(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction Stop | Where-Object OwningProcess -eq $svcPid).Count) { return $null }
        # every build there is, the one the link uses first: an older one may not speak the server's key exchange
        $kss = @(@(Get-SshTool 'ssh-keyscan') + @(Get-Command ssh-keyscan -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object Source) + (Join-Path $env:ProgramFiles 'OpenSSH/ssh-keyscan.exe') |
                Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique)
        foreach ($ks in $kss) { foreach ($l in @(& $ks -T 5 -t ed25519 -p $port 127.0.0.1 2>$null)) { $k = ("$l" -split ' ')[2]; if (Test-Key $k) { return $k } } }
    } catch { }
    $null
}
function Get-Fp([string]$k) { try { ("ssh-ed25519 $k" | & $KeygenExe -lf - 2>$null) -split ' ' | Select-Object -Index 1 } catch { '?' } }
# Off Windows the file is the user's only (known_hosts: readable by all, as ssh keeps it), like the bash side's; on
# Windows the profile's own permissions cover it
function Write-Atomic([string]$Path, [string]$Text) {
    $t = "$Path.tmp-$PID"; [IO.File]::WriteAllText($t, $Text)
    if (-not $IsWindows) { try { [IO.File]::SetUnixFileMode($t, $(if ((Split-Path -Leaf $Path) -eq 'known_hosts') { 'UserRead, UserWrite, GroupRead, OtherRead' } else { 'UserRead, UserWrite' })) } catch { } }
    Move-Item -Force $t $Path
}
function Read-Lines([string]$Path) { if (Test-Path -LiteralPath $Path) { @([IO.File]::ReadAllLines($Path)) } else { @() } }
function Save-Backup([string]$Path) { if ((Test-Path -LiteralPath $Path) -and (Get-Item -LiteralPath $Path).Length -gt 0 -and -not (Test-Path -LiteralPath "$Path.agent-bridge.bak")) { Copy-Item -LiteralPath $Path "$Path.agent-bridge.bak" } }
# tr: what that side lets the other do (full, messages, or none: it lets nobody in), so a pairing whose two sides
# don't agree on it shows two different codes
function Get-SideStr($n, $os, $u, $h, $ip, $hk, $ck, $tr, $nonce) { "name=$n;os=$os;user=$u;host=$h;ip=$ip;hk=$hk;ck=$ck;tr=$tr;n=$nonce" }
function Get-Commit([string]$Side) { Get-Sha256 "$Proto commit $Side" }
function Get-Code([string]$A, [string]$B) {
    if ([string]::CompareOrdinal($B, $A) -lt 0) { $t = $A; $A = $B; $B = $t }
    $h = Get-Sha256 "$Proto code $A $B"
    '{0:D6}' -f ([Convert]::ToInt32($h.Substring(0, 5), 16) % 1000000)
}
function Format-Code([string]$c) { "$($c.Substring(0, 3)) $($c.Substring(3, 3))" }

# --- The fleet key: 32 random bytes, kept as hex in a file only the user can read ---
$FleetFile = if ($env:AGENT_BRIDGE_FLEET_KEY) { $env:AGENT_BRIDGE_FLEET_KEY } else { Join-Path (Split-Path $UserCfg) 'fleet.key' }
$FleetLog = Join-Path $CacheDir 'fleet.log'
function Get-FleetHex { if (-not (Test-Path -LiteralPath $FleetFile)) { return '' }; $k = ([IO.File]::ReadAllText($FleetFile)).ToLowerInvariant() -replace '[^0-9a-f]', ''; if ($k.Length -eq 64) { $k } else { '' } }
function Get-FleetId([string]$k) { (Get-Sha256 "agent-bridge-fleet/1 id $k").Substring(0, 12) }
function Format-Fleet([string]$k) { ($k -split '(.{8})' | Where-Object { $_ }) -join '-' }
function Write-FleetLog([string]$m) { New-Item -ItemType Directory -Force $CacheDir | Out-Null; [IO.File]::AppendAllText($FleetLog, "$([DateTime]::Now.ToString('yyyy-MM-ddTHH:mm:ss')) $m`n") }
function Get-Mac([string]$Key, [string]$Signer, [string]$A, [string]$B) {
    if ([string]::CompareOrdinal($B, $A) -lt 0) { $t = $A; $A = $B; $B = $t }
    [Convert]::ToHexString([Security.Cryptography.HMACSHA256]::HashData([Convert]::FromHexString($Key), [Text.Encoding]::UTF8.GetBytes("$Proto mac $Signer $A $B"))).ToLowerInvariant()
}
function Write-Secret([string]$Path, [string]$Text) {   # created empty and locked down first, then written
    [IO.File]::WriteAllText($Path, ''); Protect-File $Path; [IO.File]::WriteAllText($Path, $Text)
}
function Protect-File([string]$Path) {   # only this user can read it (and SYSTEM, on Windows, as for the user's profile)
    if (-not $IsWindows) { & chmod 600 $Path; return }
    # By SID: a name may not resolve (a domain or Microsoft account), and ssh refuses a key others can read
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $o = & icacls $Path /inheritance:r /grant:r "*${sid}:F" '*S-1-5-18:F' 2>&1
    if ($LASTEXITCODE) { Say "couldn't make $Path readable by this user alone: $o" }
}
function Invoke-Fleet([string[]]$A) {
    $sub = if ($A.Count) { $A[0] } else { 'status' }
    switch ($sub) {
        'init' {
            if ((Test-Path -LiteralPath $FleetFile) -and $A[1] -ne '--force') { Stop-Usage "this machine already has a fleet key ($FleetFile): fleet show prints it; fleet init --force makes a new one (every machine must then join again)" }
            New-Item -ItemType Directory -Force (Split-Path $FleetFile) | Out-Null
            Write-Secret $FleetFile ((Get-RandHex 32) + "`n")
            $k = Get-FleetHex
            Out-Line "New fleet key (id $(Get-FleetId $k)), kept in ${FleetFile}:"; if ($script:UI) { Write-UiBox @(Format-Fleet $k) } else { Out-Line ''; Out-Line "  $(Format-Fleet $k)"; Out-Line '' }
            Out-Line "On each machine that should join: agent-bridge fleet join (it asks for this key; paste it there, never in a"
            Out-Line 'chat, message or command line). Anyone with the key can pair with machines that accept fleet joins.'
            Write-FleetLog "fleet init: id $(Get-FleetId $k)"
        }
        'join' {
            $k = if (Test-Tty) { [Net.NetworkCredential]::new('', (Read-Host 'Fleet key (from agent-bridge fleet show on a machine in the fleet)' -AsSecureString)).Password } else { [Console]::In.ReadLine() }
            $k = ([string]$k).ToLowerInvariant() -replace '[^0-9a-f]', ''
            if ($k.Length -ne 64) { Stop-Usage "that isn't a fleet key (64 hex digits, dashes optional)" }
            New-Item -ItemType Directory -Force (Split-Path $FleetFile) | Out-Null
            Write-Secret $FleetFile "$k`n"
            Out-Line "Joined fleet $(Get-FleetId $k). Pair with the others: agent-bridge pair --fleet (machines that accept joins), or pair as usual."
            Write-FleetLog "fleet join: id $(Get-FleetId $k)"
        }
        'show' {
            $k = Get-FleetHex; if (-not $k) { Stop-Usage 'no fleet key here (agent-bridge fleet init, or fleet join)' }
            Out-Line "Fleet key (id $(Get-FleetId $k)). It is a secret: type or paste it only into 'agent-bridge fleet join'."; if ($script:UI) { Write-UiBox @(Format-Fleet $k) } else { Out-Line "  $(Format-Fleet $k)" }
        }
        'status' {
            $k = Get-FleetHex
            Out-Line $(if ($k) { "fleet: $(Get-FleetId $k) ($FleetFile)" } else { 'fleet: none (agent-bridge fleet init, or fleet join)' })
            Out-Line "accept joins: $(if ($Cfg.fleet -and $Cfg.fleet.accept) { "on (while advertise runs), from $($Cfg.fleet.network)" } else { 'off' })"
            if (Test-Path -LiteralPath $FleetLog) { Out-Line '--- recent (fleet.log)'; Get-Content -LiteralPath $FleetLog -Tail 5 | ForEach-Object { Out-Line $_ } }
        }
        'leave' { Remove-Item -LiteralPath $FleetFile -ErrorAction SilentlyContinue; Out-Line 'Left the fleet (the key is removed here). Pairings made stay; unpair them one by one if needed.'; Write-FleetLog 'fleet leave' }
        'accept' {
            $on = [string]$A[1]; $net = ''
            for ($i = 2; $i -lt $A.Count; $i++) { if ($A[$i] -eq '--network') { $net = [string]$A[++$i]; if (-not (Test-List { param($x) Test-LanCidr $x } $net)) { Stop-Usage "--network takes LAN networks or addresses (private ranges, /16 or narrower), comma-separated: '$net'" } } else { Stop-Usage 'fleet accept on|off [--network CIDR[,...]]' } }
            if ($on -notin 'on', 'off') { Stop-Usage 'fleet accept on|off [--network CIDR[,...]]' }
            New-Item -ItemType Directory -Force (Split-Path $UserCfg) | Out-Null; Save-Backup $UserCfg
            $c = Read-Cfg; if (-not $c.fleet) { $c.fleet = [ordered]@{} }
            $c.fleet.accept = ($on -eq 'on'); if ($net) { $c.fleet.network = $net }
            Write-Atomic $UserCfg ($c | ConvertTo-Json -Depth 20); $script:Cfg = $c
            Out-Line $(if ($on -eq 'on') { "Fleet joins: on, while 'agent-bridge advertise' runs (advertise --install keeps it running)." } else { 'Fleet joins: off.' })
            Write-FleetLog "fleet accept $on$(if ($net) { " network $net" })"
        }
        default { Stop-Usage 'fleet init | join | show | status | leave | accept on|off [--network CIDR]' }
    }
}

# --- What pairing writes, and unpair removes (this machine only) ---
$KhFile = Join-Path $SshDir 'known_hosts'; $ScFile = Join-Path $SshDir 'config'; $AkFile = Join-Path $SshDir 'authorized_keys'
function Get-KeyFile([string]$p) { (Join-Path $SshDir "agent_bridge_${p}_ed25519") -replace '\\', '/' }
function Set-Pin([string]$p, [string]$hk) {
    $l = @(Read-Lines $KhFile | Where-Object { ($_ -split ' ')[0] -cne "bridge-$p" }) + "bridge-$p ssh-ed25519 $hk"
    Write-Atomic $KhFile (($l -join "`n") + "`n")
}
function Remove-Pin([string]$p) { if (Test-Path -LiteralPath $KhFile) { Write-Atomic $KhFile ((@(Read-Lines $KhFile | Where-Object { ($_ -split ' ')[0] -cne "bridge-$p" }) -join "`n") + "`n") } }
function Get-ScStripped([string]$p) {
    $out = [Collections.Generic.List[string]]::new(); $skip = $false
    foreach ($l in (Read-Lines $ScFile)) {
        if ($l.StartsWith("# agent-bridge:$p begin")) { $skip = $true; continue }
        if ($skip -and $l.StartsWith("# agent-bridge:$p end")) { $skip = $false; continue }
        if (-not $skip) { $out.Add($l) }
    }
    , $out.ToArray()
}
function Set-ScBlock([string]$p, [string]$u, [string]$h) {
    Save-Backup $ScFile
    $blk = @("# agent-bridge:$p begin (written by agent-bridge pair; agent-bridge unpair $p removes it)", "Host bridge-$p", "  HostName $h", "  HostKeyAlias bridge-$p",
        "  User $u", "  IdentityFile `"$(Get-KeyFile $p)`"", '  IdentitiesOnly yes', '  StrictHostKeyChecking yes', '  ForwardAgent no', '  ForwardX11 no',
        '  ClearAllForwardings yes', "# agent-bridge:$p end")
    $lines = Get-ScStripped $p; $out = [Collections.Generic.List[string]]::new(); $done = $false
    foreach ($l in $lines) { if (-not $done -and $l -match '^\s*(Host|Match)\s') { $out.AddRange([string[]]$blk); $out.Add(''); $done = $true }; $out.Add($l) }
    if (-not $done) { if ($out.Count) { $out.Add('') }; $out.AddRange([string[]]$blk) }
    Write-Atomic $ScFile (($out -join "`n") + "`n")
}
function Remove-ScBlock([string]$p) { if (Test-Path -LiteralPath $ScFile) { Write-Atomic $ScFile (((Get-ScStripped $p) -join "`n") + "`n") } }
function Get-AkTag([string]$p) { "agent-bridge $p to $Self" }
function Get-AkFiles { @($AkFile) }   # (on Windows administrators' keys are in ProgramData: Revoke-PeerSshd, elevated)
function Set-Config([string]$p, [string]$os, [string]$h, [string]$ips, [string]$back, [string]$af) {   # re-reads the file first
    New-Item -ItemType Directory -Force (Split-Path $UserCfg) | Out-Null
    Save-Backup $UserCfg
    $c = Read-Cfg   # what's there now (another command may have changed it meanwhile)
    if (-not $c.self) { $c.self = $Self }
    if (-not $c.peers) { $c.peers = [ordered]@{} }
    $x = if ($c.peers.Contains($p)) { $c.peers[$p] } else { [ordered]@{} }
    $x.ssh = "bridge-$p"; $x.os = $os; $x.name = $h; $x.addresses = @($ips -split ',' | Where-Object { $_ })
    if ($x.Contains('back_ssh')) { $x.Remove('back_ssh') }   # (0.7 and earlier: a way back for done messages; they come by long poll now)
    if ($af) { $x.allowed_from = @($af -split ',' | Where-Object { $_ }) }
    $c.peers[$p] = $x
    Write-Atomic $UserCfg ($c | ConvertTo-Json -Depth 20)
}
# The peer's key as a signer of its messages (allowed_signers next to peers.json: "<peer> namespaces=... <key>"),
# written at pairing whichever way the link goes, and gone at unpair
function Set-Signer([string]$p, [string]$ck) {
    $f = Join-Path (Split-Path -Parent $UserCfg) 'allowed_signers'
    New-Item -ItemType Directory -Force (Split-Path -Parent $f) | Out-Null
    $keep = @(if (Test-Path -LiteralPath $f) { [IO.File]::ReadAllLines($f) | Where-Object { $_ -and ($_ -split '\s+', 2)[0] -cne $p } })
    if ($ck) { $keep += "$p namespaces=`"agent-bridge`" ssh-ed25519 $ck" }
    Write-Atomic $f ((($keep -join "`n") + $(if ($keep.Count) { "`n" })))
}
function Remove-Config([string]$p) {
    if (-not (Test-Path -LiteralPath $UserCfg)) { return }
    $c = Read-Cfg
    if ($c.peers -and $c.peers.Contains($p)) { $c.peers.Remove($p) }
    if ($c.default_peer -eq $p) { $c.Remove('default_peer') }
    Write-Atomic $UserCfg ($c | ConvertTo-Json -Depth 20)
}
function Test-Admin { $IsWindows -and ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }

# Let the peer in: its key with from=, and (Windows) the firewall rule and sshd hardening, via the setup script
# The forced command of a messages-only key: this machine's own serve, found at a path that stays the same across plugin
# updates (sshd hands it to the user's shell, so the path is quoted). macOS/Linux: the agent-bridge that install-cli
# keeps in ~/.local/bin. Windows (where sshd's shell is PowerShell 7): serve.ps1 in the plugin folder that install-cli
# names in %LOCALAPPDATA%\agent-bridge\current.txt; the setup script takes only a command of exactly that form.
$script:MessagesOnly = $false
$ServeNeeds = if ($IsWindows) { "a messages-only key runs this machine's own agent-bridge, found through %LOCALAPPDATA%\agent-bridge\current.txt: run 'agent-bridge install-cli' first (it writes that file)" }
    else { "a messages-only key runs the agent-bridge command, which must be at a path that stays: run 'agent-bridge install-cli' first (it writes ~/.local/bin/agent-bridge)" }
function Get-ServeCmd([string]$p) {
    if ($IsWindows) {
        $cur = Join-Path (Join-Path $env:LOCALAPPDATA 'agent-bridge') 'current.txt'
        if (-not (Test-Path -LiteralPath $cur) -or $cur -match '[''"`$;|&<>]') { return '' }
        return "& ((Get-Content -LiteralPath '$cur' -TotalCount 1).Trim() + '\lib\peer\serve.ps1') --peer $p; exit `$LASTEXITCODE"
    }
    $w = Join-Path (Join-Path (Join-Path $HOME '.local') 'bin') 'agent-bridge'
    if (-not (Test-Path -LiteralPath $w) -or $w -match '[''"\\$`]') { return '' }
    "'$w' serve --peer $p"
}
# pair <peer> --limit messages|safe|full: what a paired machine's key may do here, changed without pairing again
$script:SafeTier = $false
function Set-PeerLimit([string]$p, [string]$what) {
    if (-not $p) { Stop-Usage 'pair <peer> --limit messages|safe|full' }
    if ($what -ceq 'safe' -and $IsWindows) { Stop-Usage "the safe tier runs jobs in a sandbox, and on Windows that sandbox is a bridge user of its own, which comes after agent-bridge's first real-machine tests: $p stays as it is (--limit messages is there now)" }
    if ($IsWindows) { Set-PeerLimitWindows $p $what; return }
    $tag = " $(Get-AkTag $p)"; $line = @(Read-Lines $AkFile | Where-Object { $_.EndsWith($tag) }) | Select-Object -Last 1
    if (-not $line) { Stop-Usage "$p has no key here ($AkFile has no line tagged '$($tag.Trim())'): pair with it first" }
    if ($line -cnotmatch '\Afrom="([^"]*)".* ssh-ed25519 ([A-Za-z0-9+/=]+) ') { Stop-Usage "the line for $p in $AkFile isn't one agent-bridge wrote: left as it is" }
    $from = $Matches[1]; $key = $Matches[2]
    if ($what -ceq 'safe') {
        if (-not (Get-ServeCmd $p)) { Stop-Usage $ServeNeeds }
        if (-not $IsMacOS -and -not (Get-Command unshare -CommandType Application -ErrorAction SilentlyContinue)) { Stop-Usage "the safe tier runs jobs in a sandbox, and this machine has none (no unshare): $p stays as it is" }
        $script:MessagesOnly = $true; $script:SafeTier = $true; [void](Grant-Peer $p $key $from)
        Out-Line "${p}'s key now runs only this machine's serve, safe tier: messages and tasks, sync, and jobs inside this machine's sandbox. No run, update-checkout or clean."
        Out-Line "On $p, 'agent-bridge $Self ping' notes that (`"link`": `"safe`")."
    }
    elseif ($what -ceq 'messages') {
        if (-not (Get-ServeCmd $p)) { Stop-Usage $ServeNeeds }
        $script:MessagesOnly = $true; [void](Grant-Peer $p $key $from)
        Out-Line "${p}'s key now runs only this machine's serve: it can exchange messages and tasks, see this project's sessions and ping. No jobs, sync or run."
        Out-Line "On $p, 'agent-bridge $Self ping' notes that (`"link`": `"messages`")."
    }
    else {
        $script:MessagesOnly = $false; [void](Grant-Peer $p $key $from)
        Out-Line "${p}'s key is a full one again: jobs, sync and run work from there."
        Out-Line "On $p, remove `"link`": `"messages`" from this machine's entry in its peers.json."
    }
}
# Windows: the key lines are in a file only an elevated shell may write (an administrator's, in ProgramData), so the
# setup script changes them, elevated
function Set-PeerLimitWindows([string]$p, [string]$what) {
    $cmd = ''
    if ($what -ceq 'messages') { $cmd = Get-ServeCmd $p; if (-not $cmd) { Stop-Usage $ServeNeeds } }
    $script = Join-Path $Root 'setup/enable-ssh-windows.ps1'
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, '-Limit', (Get-AkTag $p)) + $(if ($cmd) { @('-Command', $cmd) } else { @() })
    $ok = $false
    if (Test-Admin) { & $Pwsh @a | Out-Host; $ok = $LASTEXITCODE -eq 0 }
    else { try { $proc = Start-Process -FilePath $Pwsh -ArgumentList (ConvertTo-ArgList $a) -Verb RunAs -Wait -PassThru; $ok = $proc.ExitCode -eq 0 } catch { } }
    $hint = "& '$script' -Limit '$(Get-AkTag $p)'"; if ($cmd) { $hint += ' -Command "' + $cmd.Replace('$', '`$') + '"' }
    if (-not $ok) { Stop-Usage "the key lines for $p weren't changed (the elevated setup failed or the UAC prompt was declined). The owner runs, in an elevated PowerShell 7 here: $hint" }
    if ($cmd) {
        Out-Line "${p}'s key now runs only this machine's serve: it can exchange messages and tasks, see this project's sessions and ping. No jobs, sync or run."
        Out-Line "On $p, 'agent-bridge $Self ping' notes that (`"link`": `"messages`")."
    } else {
        Out-Line "${p}'s key is a full one again: jobs, sync and run work from there."
        Out-Line "On $p, remove `"link`": `"messages`" from this machine's entry in its peers.json."
    }
}
function Grant-Peer([string]$p, [string]$ck, [string]$from) {
    $line = "ssh-ed25519 $ck $(Get-AkTag $p)"
    if ($env:AGENT_BRIDGE_PAIR_SSHD -eq 'skip' -or -not $IsWindows) {
        Save-Backup $AkFile
        $opts = if ($IsWindows) { 'no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty' } else { 'restrict' }
        if ($script:MessagesOnly) { $opts += ",command=`"$(Get-ServeCmd $p)$(if ($script:SafeTier) { ' --safe' })`"" }
        # This peer's earlier line, and an agent-bridge line for the same key under another name, go; a line for that
        # key that agent-bridge didn't write (the owner's own) stays exactly as it is
        $keep = @(Read-Lines $AkFile | Where-Object { $_ -and -not ($_.Contains($ck) -and $_ -cmatch ' agent-bridge [a-z0-9-]+ to [a-z0-9-]+$') -and -not $_.EndsWith(" $(Get-AkTag $p)") })
        New-Item -ItemType Directory -Force $SshDir | Out-Null
        Write-Atomic $AkFile ((@($keep) + "from=`"$from`",$opts $line" -join "`n") + "`n")
        if ($env:AGENT_BRIDGE_PAIR_SSHD -eq 'skip') { return "sshd: left as it is (AGENT_BRIDGE_PAIR_SSHD=skip)" }
        return "sshd: this machine isn't Windows; run setup/enable-ssh-$MyOs.sh --add $from $MyUser with sudo if it doesn't let $p in yet"
    }
    $script = Join-Path $Root 'setup/enable-ssh-windows.ps1'
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, '-Add', '-SourceIPs', $from, '-PubKey', $line, '-User', $MyUser)
    if ($script:MessagesOnly) { $sc = Get-ServeCmd $p; if (-not $sc) { Stop-Usage $ServeNeeds }; $a += @('-Command', $sc) }
    if (Test-Admin) { & $Pwsh @a | Out-Host; if ($LASTEXITCODE -eq 0) { return "sshd: lets $p in from $from (key, firewall rule)" } }
    elseif ($env:AGENT_BRIDGE_UNATTENDED -eq '1') { }   # an unattended join (advertise): a UAC prompt nobody answers would block it
    else {
        # The elevated window closes when it ends: its transcript says why it failed
        $log = Join-Path $StateDir 'sshd.log'; Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue
        $why = ''
        try {
            $proc = Start-Process -FilePath $Pwsh -ArgumentList (ConvertTo-ArgList ($a + @('-Log', $log))) -Verb RunAs -Wait -PassThru
            if ($proc.ExitCode -eq 0) { return "sshd: lets $p in from $from (key, firewall rule; approved in the UAC prompt)" }
            $why = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -like 'FAILED: *' } | Select-Object -Last 1) -join ''
            if (-not $why) { $why = "the elevated setup exited with $($proc.ExitCode)" }
        } catch { $why = "the UAC prompt was declined or couldn't open ($($_.Exception.Message))" }
        return "sshd: NOT updated ($($why -replace '^FAILED: ', '')). The owner runs, in an elevated PowerShell 7 here: & '$script' -Add -SourceIPs $from -PubKey '$line' -User $MyUser"
    }
    "sshd: NOT updated. The owner runs, in an elevated PowerShell 7 here: & '$script' -Add -SourceIPs $from -PubKey '$line' -User $MyUser"
}
# Windows: the setup script, elevated, takes the peer's key out of both key files (administrators' is in ProgramData, and
# only an elevated shell may write it, keeping the permissions sshd insists on) and its addresses out of the firewall rule
function Revoke-PeerSshd([string]$p) {
    $script = Join-Path $Root 'setup/enable-ssh-windows.ps1'
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, '-Remove', (Get-AkTag $p))
    if (Test-Admin) { & $Pwsh @a | Out-Host; if ($LASTEXITCODE -eq 0) { return "sshd: $p's key no longer lets it in, and the firewall rule keeps only other peers' addresses" } }
    elseif ($env:AGENT_BRIDGE_UNATTENDED -ne '1') {
        try {
            $proc = Start-Process -FilePath $Pwsh -ArgumentList (ConvertTo-ArgList $a) -Verb RunAs -Wait -PassThru
            if ($proc.ExitCode -eq 0) { return "sshd: $p's key no longer lets it in, and the firewall rule keeps only other peers' addresses (approved in the UAC prompt)" }
        } catch { }
    }
    "sshd: NOT updated: $p's key may still let it in here. The owner runs, in an elevated PowerShell 7: & '$script' -Remove '$(Get-AkTag $p)'"
}
function Revoke-Peer([string]$p) {
    $tag = " $(Get-AkTag $p)"; $left = @()
    foreach ($f in (Get-AkFiles)) {
        if (-not (Test-Path -LiteralPath $f)) { continue }
        # administrators_authorized_keys can be read only from an elevated PowerShell: say so instead of stopping halfway
        try {
            $all = Read-Lines $f; $keep = @($all | Where-Object { -not $_.EndsWith($tag) })
            if ($keep.Count -eq $all.Count) { continue }
            Write-Atomic $f ((@($keep) -join "`n") + "`n")
        } catch { $left += $f }
    }
    $left
}

# --- discover / lookup ---
function Invoke-Discover([string[]]$A) {
    if ($Disc -eq 'off') { Stop-Usage 'discovery is off here (AGENT_BRIDGE_DISCOVERY=off)' }
    $secs = 4; $json = $false
    for ($i = 0; $i -lt $A.Count; $i++) { switch ($A[$i]) { '--seconds' { $secs = [int]$A[++$i] } '--json' { $json = $true } default { Stop-Usage 'discover [--seconds N] [--json]' } } }
    $tmp = [IO.Path]::GetTempPath()
    $wp = Start-Watch $PT (Join-Path $tmp "ab-disc-$PID-p"); $wa = Start-Watch $AT (Join-Path $tmp "ab-disc-$PID-a")
    Start-Sleep -Seconds $secs
    $sa = Get-Seen $wa; $sp = Get-Seen $wp; Stop-Watch $wp; Stop-Watch $wa
    $rows = @(); $seen = @{}
    foreach ($pair in @(@('advertising', $sa), @('pairing', $sp))) {
        foreach ($r in $pair[1].Values) {
            $n = $r.Txt.name
            if ($r.Inst -ne $n -or -not (Test-Name $n) -or $n -eq $Self -or $seen[$n]) { continue }
            $seen[$n] = $true
            $paired = if ($Cfg.peers -and $Cfg.peers.Contains($n)) { 'yes' } else { 'no' }
            $hk = [string]$r.Txt.hk
            if ($paired -eq 'yes' -and (Test-Key $hk)) {
                $pin = @(Read-Lines $KhFile | Where-Object { ($_ -split ' ')[0] -ceq "bridge-$n" } | ForEach-Object { ($_ -split ' ')[2] }) | Select-Object -First 1
                if ($pin -and $pin -cne $hk) { $paired = 'yes, HOST KEY DIFFERS from the pinned one' }
            }
            $rows += [ordered]@{ name = $n; mode = $pair[0]; os = $r.Txt.os; host = $r.Txt.host; addresses = @(([string]$r.Txt.ip) -split ',' | Where-Object { $_ }); paired = $paired; host_key = $(if (Test-Key $hk) { Get-Fp $hk } else { '' }) }
        }
    }
    if ($json) { ConvertTo-Json -InputObject @($rows) -Depth 5; return }
    foreach ($r in $rows) { Out-Line ('{0,-16} {1,-11} os={2,-7} host={3} ip={4} paired={5}{6}' -f $r.name, $r.mode, $r.os, $r.host, ($r.addresses -join ','), $r.paired, $(if ($r.host_key) { " host_key=$($r.host_key)" })) }
    if (-not $rows.Count) { Out-Line "No other agent-bridge machine is pairing or advertising on this LAN (looked for ${secs}s)." }
}
function Invoke-Lookup([string]$p, [string]$Alias) {
    if (-not (Test-Name $p)) { exit 2 }
    if (-not $Alias) { $Alias = "bridge-$p" }
    $pin = @(Read-Lines $KhFile | Where-Object { ($_ -split ' ')[0] -ceq $Alias -and ($_ -split ' ')[1] -eq 'ssh-ed25519' } | ForEach-Object { ($_ -split ' ')[2] }) | Select-Object -First 1
    if (-not $pin -or $Disc -eq 'off') { exit 1 }
    $w = Start-Watch $AT (Join-Path ([IO.Path]::GetTempPath()) "ab-look-$PID")
    Start-Sleep -Seconds $(if ($env:AGENT_BRIDGE_LOOKUP_SECONDS) { [int]$env:AGENT_BRIDGE_LOOKUP_SECONDS } else { 3 })
    $s = Get-Seen $w; Stop-Watch $w
    $r = $s[$p]
    if (-not $r -or $r.Txt.hk -cne $pin) { exit 1 }
    @(([string]$r.Txt.ip) -split ',' | Where-Object { Test-IPv4 $_ }) | ForEach-Object { Out-Line $_ }
}

# --- pair ---
function Test-WorkerAlive { $f = Join-Path $StateDir 'pid'; if (-not (Test-Path -LiteralPath $f)) { return $false }; $id = [int](Get-Content -LiteralPath $f -Raw); [bool](Get-Process -Id $id -ErrorAction SilentlyContinue) }
# This machine's code, for the owner to type on the OTHER machine (an agent session has no console to print it on): a
# window on this machine's desktop that stays until the pairing ends. Its text goes in on stdin, never on a command
# line, where any process of this user (an agent too) could read it. Linux without zenity: a notification only.
$script:CodeProc = $null
function Start-WithStdin([string]$Exe, [string[]]$ArgList, [string]$Text) {
    $psi = [Diagnostics.ProcessStartInfo]::new($Exe); $psi.CreateNoWindow = $true
    foreach ($a in $ArgList) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($psi)
    $p.StandardInput.Write($Text); $p.StandardInput.Close()
    $p
}
# A window needs a desktop: on Windows not session 0 (services, and SSH sessions run there) and not an SSH session
function Test-Desktop { $IsWindows -and [Environment]::UserInteractive -and (Get-Process -Id $PID).SessionId -ne 0 -and -not $env:SSH_CONNECTION }
function Show-CodeWindow([string]$PeerName, [string]$Code, [int]$Seconds) {
    if ($env:AGENT_BRIDGE_PAIR_NOTIFY -eq 'off') { return }
    $text = "This machine ($Self) shows code $Code for pairing with $PeerName. Type it into agent-bridge's dialog on $PeerName (not on this machine)."
    try {
        if ($IsWindows) {
            if (-not (Test-Desktop)) { return }
            # (on top of the other windows: the hidden pairing worker opens it, which Windows would put behind them)
            $ps = "Add-Type -AssemblyName System.Windows.Forms; [void][Windows.Forms.MessageBox]::Show('$($text -replace "'", "''")', 'agent-bridge pair', 'OK', 'Information', 'Button1', 'DefaultDesktopOnly')`n"
            $script:CodeProc = Start-WithStdin $Pwsh @('-NoProfile', '-NonInteractive', '-Command', '-') $ps
        } elseif (Get-Command osascript -ErrorAction SilentlyContinue) {
            [void](Start-WithStdin 'osascript' @('-') "display notification `"Code ${Code}: type it on $PeerName.`" with title `"agent-bridge pair`"`n")
            $script:CodeProc = Start-WithStdin 'osascript' @('-') "display dialog `"$text`" with title `"agent-bridge pair`" buttons {`"OK`"} default button `"OK`" giving up after $Seconds`n"
        } elseif (($env:DISPLAY -or $env:WAYLAND_DISPLAY) -and (Get-Command zenity -ErrorAction SilentlyContinue)) {
            $script:CodeProc = Start-WithStdin 'zenity' @('--text-info', '--title', 'agent-bridge pair', '--width', '460', '--height', '160', '--timeout', "$Seconds") "$text`n"
        } elseif (Get-Command notify-send -ErrorAction SilentlyContinue) { & notify-send -u critical 'agent-bridge pair' "Code ${Code}: type it on $PeerName." 2>$null }
    } catch { }
}
# The code from the owner, for pair --confirm: typed at this console, or into a dialog on this machine's desktop.
# Never from an argument, a pipe or a file, so an agent can't confirm a pairing in the owner's place.
# The code; '' when not confirmed; $null when there is no console and no desktop to ask on.
# The owner may let the peer in from its whole network (the /24 around its first address) instead of only the
# addresses it announced, for a machine that moves between DHCP leases there. Offered only to the owner (the prompt or
# dialog that asks for the code), only when that's a LAN network and the addresses weren't chosen otherwise (--network,
# a fleet's network). The network, or ''.
# Its whole network is the one this machine shares with it, as wide as this machine's interface there says (a /22 at
# home, a /16 in an office; never wider than /16); when they share none, the /24 around the peer's first address.
# (AGENT_BRIDGE_MY_NETS, "<address>/<bits>,...": this machine's networks, for the tests.)
function Get-NetOf([string]$Ip, [int]$Bits) {
    $o = [uint32[]]($Ip -split '\.'); $i = ($o[0] -shl 24) + ($o[1] -shl 16) + ($o[2] -shl 8) + $o[3]
    $m = [uint32](([uint64]4294967295 -shl (32 - $Bits)) -band 4294967295); $i = [uint32]($i -band $m)
    "$(($i -shr 24) -band 255).$(($i -shr 16) -band 255).$(($i -shr 8) -band 255).$($i -band 255)"
}
function Get-WideNet([string]$PeerIps, [string]$From) {
    $first = ($PeerIps -split ',')[0]
    if (-not $first -or $From -cne $PeerIps -or -not (Test-IPv4 $first)) { return '' }
    $nets = if ($env:AGENT_BRIDGE_MY_NETS) { @($env:AGENT_BRIDGE_MY_NETS -split ',' | Where-Object { $_ -match '^[\d.]+/\d+$' } | ForEach-Object { $a, $b = $_ -split '/'; @{ Addr = $a; Bits = [int]$b } }) } else { @(Get-LanAddrs) }
    $bits = 24
    foreach ($l in $nets) {
        if (-not (Test-IPv4 $l.Addr) -or $l.Bits -lt 1 -or $l.Bits -gt 32) { continue }
        if ((Get-NetOf $first $l.Bits) -eq (Get-NetOf $l.Addr $l.Bits)) { $bits = [Math]::Max(16, $l.Bits); break }
    }
    $n = "$(Get-NetOf $first $bits)/$bits"
    if (Test-LanCidr $n) { $n } else { '' }
}
# The owner's dialog on Windows: a window of its own process, on top, closed after "secs" like macOS' (so a dialog
# nobody answers can't hold the pairing), with the whole-network choice as a box to tick. What it shows comes on stdin,
# never as an argument; it prints "W|<code>" (the whole network) or "N|<code>", or nothing when cancelled.
$WinOwnerDialog = @'
$q = [Console]::In.ReadToEnd() | ConvertFrom-Json
Add-Type -AssemblyName System.Windows.Forms
[Windows.Forms.Application]::EnableVisualStyles()
$f = [Windows.Forms.Form]@{ Text = 'agent-bridge pair'; TopMost = $true; StartPosition = 'CenterScreen'; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false; ClientSize = [Drawing.Size]::new(520, 210) }
$l = [Windows.Forms.Label]@{ Text = $q.msg; Location = [Drawing.Point]::new(12, 12); Size = [Drawing.Size]::new(496, 96) }
$t = [Windows.Forms.TextBox]@{ Location = [Drawing.Point]::new(12, 112); Width = 140; MaxLength = 7 }
$w = [Windows.Forms.CheckBox]@{ Text = $q.ask; Location = [Drawing.Point]::new(12, 142); Size = [Drawing.Size]::new(496, 24); Visible = [bool]$q.ask }
$ok = [Windows.Forms.Button]@{ Text = 'Pair'; Location = [Drawing.Point]::new(352, 176); DialogResult = 'OK' }
$no = [Windows.Forms.Button]@{ Text = 'Cancel'; Location = [Drawing.Point]::new(434, 176); DialogResult = 'Cancel' }
$f.Controls.AddRange(@($l, $t, $w, $ok, $no)); $f.AcceptButton = $ok; $f.CancelButton = $no
$tm = [Windows.Forms.Timer]@{ Interval = [Math]::Max(1, [int]$q.secs) * 1000 }; $tm.add_Tick({ $tm.Stop(); $f.DialogResult = 'Cancel'; $f.Close() }); $tm.Start()
$f.add_Shown({ $f.Activate(); [void]$t.Focus() })
if ($f.ShowDialog() -eq 'OK') { "$(if ($w.Checked) { 'W' } else { 'N' })|$($t.Text)" }
'@
function Read-OwnerCode {
    $t = Get-StateText
    $kv = { param($k) if ($t -match "(?m)^$k=(.*)$") { $Matches[1].Trim() } else { '' } }
    $peerName = & $kv 'peer'; $from = & $kv 'accept_from'
    $script:ShownFrom = if ($from) { $from } else { '-' }   # what the owner is told about who gets in, for the worker to check
    $script:Wide = '0'
    $net = if ($from -and $from -ne '-') { Get-WideNet (& $kv 'peer_addresses') $from } else { '' }
    $msg = "Pairing $Self with $peerName ($(& $kv 'peer_addresses')), host key $(& $kv 'peer_host_key')."
    if ($from -and $from -ne '-') { $msg += " $peerName will be let in here from $from." }
    if ($net) { $msg += " (Or from all of $net, its network, if it moves between addresses there: your choice.)" }
    $msg += " Type the 6-digit code that $peerName shows (the other machine's screen, not this one's):"
    $c = $null; $global:LASTEXITCODE = 0
    if (-not [Console]::IsInputRedirected) {
        if ($script:UI) {
            $bl = @("Pairing $Self $(Get-UiArrow) $peerName", "address   $(& $kv 'peer_addresses')", "host key  $(& $kv 'peer_host_key')") + @(if ($from -and $from -ne '-') { "let in    $from" })
            Write-UiBox $bl; Out-Line "  Type the 6-digit code that $peerName shows (the other machine's screen, not this one's)"; $c = Read-Host '  Code'
        } else { [Console]::Error.WriteLine($msg); $c = Read-Host 'Code' }
        if ($net -and $(if ($script:UI) { Read-UiNet $peerName $from $net } else { Read-Host "Let $peerName in from $from only (Enter), or from all of $net (w)?" }) -ceq 'w') { $script:Wide = '1' }
    } elseif ($IsWindows) {
        if (-not (Test-Desktop)) { return $null }
        try {
            $secs = 240; $ask = if ($net) { "Let $peerName in from all of $net (its network), not only $from" } else { '' }
            $p = Start-WithStdin $Pwsh @('-NoProfile', '-NonInteractive', '-EncodedCommand', [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($WinOwnerDialog))) (@{ msg = $msg; ask = $ask; secs = $secs } | ConvertTo-Json -Compress)
            if (-not $p.WaitForExit(($secs + 15) * 1000)) { try { $p.Kill($true) } catch { }; return '' }
            $out = $p.StandardOutput.ReadToEnd().Trim()
            if (-not $out.Contains('|')) { return '' }
            $wf, $c = $out -split '\|', 2; if ($wf -ceq 'W') { $script:Wide = '1' }
        } catch { return $null }
    } elseif (Get-Command osascript -ErrorAction SilentlyContinue) {
        $out = & osascript -e 'on run argv' -e 'if item 2 of argv is "" then' -e 'set b to {"Cancel", "Pair"}' -e 'else' `
            -e 'set b to {"Cancel", "Pair: all of " & item 2 of argv, "Pair"}' -e 'end if' `
            -e 'set r to display dialog (item 1 of argv) default answer "" with title "agent-bridge pair" buttons b default button "Pair" with icon caution giving up after 240' `
            -e 'return (button returned of r) & "|" & (text returned of r)' -e 'end run' $msg $net 2>$null
        if ($LASTEXITCODE) { return '' }
        $out = [string]$out
        if ($out.Contains('|')) { $btn, $c = $out -split '\|', 2; if ($btn.StartsWith('Pair: all of ')) { $script:Wide = '1' } } else { $c = $out }
    } elseif (($env:DISPLAY -or $env:WAYLAND_DISPLAY) -and (Get-Command zenity -ErrorAction SilentlyContinue)) {
        if ($net) {
            $out = [string](& zenity --forms --title 'agent-bridge pair' --text $msg --add-entry=Code --add-combo="Let $peerName in from" --combo-values="$from only|all of $net" --timeout 240 2>$null); if ($LASTEXITCODE) { return '' }
            $c = ($out -split '\|', 2)[0]; if ($out -match '\|all of ') { $script:Wide = '1' }
        } else { $c = & zenity --entry --title 'agent-bridge pair' --text $msg --timeout 240 2>$null; if ($LASTEXITCODE) { return '' } }
    } elseif (($env:DISPLAY -or $env:WAYLAND_DISPLAY) -and (Get-Command kdialog -ErrorAction SilentlyContinue)) {
        $c = & kdialog --title 'agent-bridge pair' --inputbox $msg 2>$null; if ($LASTEXITCODE) { return '' }
        if ($net) { & kdialog --title 'agent-bridge pair' --yesno "Let $peerName in from all of $net (its network) instead of $from only?" 2>$null; if (-not $LASTEXITCODE) { $script:Wide = '1' } }
    } else { return $null }
    $c = ([string]$c) -replace '[^0-9]', ''
    if ($c -match '^\d{6}$') { $c } else { '' }
}
function Set-State([string]$Phase, [string[]]$Extra = @()) { Write-Atomic $StFile ((@("phase=$Phase") + $Extra) -join "`n") }
function Get-StateText { if (Test-Path -LiteralPath $StFile) { [IO.File]::ReadAllText($StFile) } else { '' } }

# --- Pairing by address: pair --host <ssh target> ---
# Two machines that can't hear each other's mDNS (a VPN, another subnet) can still pair when this one already has an
# SSH login on the other: the announcements each side would send on the LAN are carried over that login instead. This
# side starts the other's pairing (`pair --relay-start` there, which pairs in the background with a folder as its
# network) and then passes the two sides' records back and forth once a second (`pair --relay-sync`). The protocol,
# the code and both owners' confirmations are the same; each machine announces the address the SSH connection shows
# for it (SSH_CONNECTION), which is the one the other can reach.
$RelayDir = Join-Path $StateDir 'relay'
$script:RelayProc = $null
function Get-RelayRecs {   # this machine's own records in the relay folder
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $RelayDir $PT) -File -ErrorAction SilentlyContinue)) {
        if ($f.Name.EndsWith('.tmp') -or -not ($f.Name -ceq $Self -or $f.Name.StartsWith("${Self}_", [StringComparison]::Ordinal))) { continue }
        $l = @(try { [IO.File]::ReadAllLines($f.FullName) } catch { @() }); if ($l.Count) { $l[0] }
    }
}
function Set-RelayRecs([string[]]$Lines) {   # "SELF <name>", then that machine's records: they replace the ones held for it here
    $Lines = @($Lines | ForEach-Object { ([string]$_).TrimEnd("`r") })
    if (-not $Lines.Count -or $Lines[0] -cnotmatch '\ASELF ([a-z0-9][a-z0-9-]{0,23})\z') { return $false }
    $other = $Matches[1]; if ($other -ceq $Self) { return $false }
    $d = Join-Path $RelayDir $PT; [void](New-Item -ItemType Directory -Force $d); $seen = @()
    foreach ($l in @($Lines | Select-Object -Skip 1)) {
        $inst, $rest = $l -split "`t", 2
        if (-not $rest -or ($inst -cne $other -and $inst -cnotmatch ('\A' + [regex]::Escape($other) + '_[a-z0-9]{1,8}\z'))) { continue }
        [IO.File]::WriteAllText((Join-Path $d "$inst.tmp"), "$inst`t$rest`n"); Move-Item -Force (Join-Path $d "$inst.tmp") (Join-Path $d $inst); $seen += $inst
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue)) {   # (withdrawn there)
        if (-not $f.Name.EndsWith('.tmp') -and ($f.Name -ceq $other -or $f.Name.StartsWith("${other}_", [StringComparison]::Ordinal)) -and $f.Name -cnotin $seen) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    }
    $true
}
function Invoke-RelayLoop {   # (a process of its own beside the worker: pair --relay-loop)
    while ($true) {
        $out = @((@("SELF $Self") + @(Get-RelayRecs)) -join "`n" | & $SshExe -o BatchMode=yes -o ConnectTimeout=10 -- $env:PAIR_RELAY_HOST "$(if ($env:PAIR_RELAY_AB) { $env:PAIR_RELAY_AB } else { 'agent-bridge' }) pair --relay-sync" 2>$null)
        if ($LASTEXITCODE -eq 0) { [void](Set-RelayRecs @($out | ForEach-Object { "$_" })) }
        Start-Sleep -Seconds 1
    }
}
function Start-RelayHere {   # (the other machine runs this here, over its SSH login)
    $c, $x, $s, $y = "$($env:SSH_CONNECTION)" -split ' '
    if (-not (Test-IPv4 "$c") -or -not (Test-IPv4 "$s")) { Stop-Usage "pair --relay-start is run over SSH by 'agent-bridge pair --host' on the other machine (and over IPv4)" }
    if (Test-WorkerAlive) { Stop-Usage "a pairing is already running on $Self (agent-bridge pair --status there, or --cancel)" }
    New-Item -ItemType Directory -Force $StateDir | Out-Null
    Remove-Item -LiteralPath $RelayDir -Recurse -Force -ErrorAction SilentlyContinue; [void](New-Item -ItemType Directory -Force (Join-Path $RelayDir $PT))
    Out-Line "RELAY self=$Self client=$c server=$s"
    $env:AGENT_BRIDGE_DISCOVERY = "dir:$RelayDir"; $env:AGENT_BRIDGE_MY_IPS = $s; $env:DS_HOST = $s
    # (it waits only for an early failure: the code needs the records the other machine relays once this returns)
    $env:PAIR_BG_WAIT = '3'
    & $Pwsh -NoProfile -NonInteractive -File $PSCommandPath pair --bg | ForEach-Object { Out-Line "$_" }
}
function Sync-RelayHere {
    if (-not (Test-Path -LiteralPath (Join-Path $RelayDir $PT))) { Stop-Usage "no pairing by address is running on $Self" }
    if (-not (Set-RelayRecs @([Console]::In.ReadToEnd() -split "`n" | Where-Object { $_ }))) { Stop-Usage 'not a relay request' }
    [Console]::Out.Write(((@("SELF $Self") + @(Get-RelayRecs)) -join "`n") + "`n"); [Console]::Out.Flush()
}
$script:Pubs = @(); $script:Watch = $null; $script:NewKey = ''; $script:Applied = $false; $script:OkAt = $null; $script:TellC = ''; $script:TellTo = ''; $script:Telling = $false
function Stop-Pairing {
    # This machine's code window: the pairing is over
    if ($script:CodeProc) { try { if (-not $script:CodeProc.HasExited) { $script:CodeProc.Kill($true) } } catch { }; $script:CodeProc = $null }
    if ($script:NewKey -and -not $script:Applied) { Remove-Item -LiteralPath $script:NewKey, "$($script:NewKey).pub" -ErrorAction SilentlyContinue }
    # Keep "<self>_ok" up a few seconds after it went out, so the other side sees it even when this side ends first
    if ($script:Telling -and $script:UI) { Write-UiWait "Letting $($script:TellTo) know" }
    if ($script:OkAt) { $left = 6 - ([DateTime]::UtcNow - $script:OkAt).TotalSeconds; $script:OkAt = $null; if ($left -gt 0) { Start-Sleep -Milliseconds ([int]($left * 1000)) } }
    if ($script:Telling -and $script:UI) { Clear-UiStep }; $script:Telling = $false
    foreach ($h in $script:Pubs) { Stop-Publish $h }
    $script:Pubs = @()
    Stop-Watch $script:Watch
    if ($script:RelayProc) { try { if (-not $script:RelayProc.HasExited) { $script:RelayProc.Kill($true) } } catch { }; $script:RelayProc = $null }
    Remove-Item -LiteralPath (Join-Path $StateDir 'pid') -ErrorAction SilentlyContinue
}
# "<self>_no": this side stopped after it committed and before it applied (read tell_no and check_no in pair.sh)
function Send-No([string]$W) {
    if (-not $script:TellC -or $script:Applied) { return }
    try { $script:Pubs += Start-Publish "${Self}_no" $PT @('v=1', "name=$Self", "to=$($script:TellTo)", "c=$($script:TellC)", "why=$W") 60 } catch { }
    $script:TellC = ''; $script:Telling = $true; $script:OkAt = [DateTime]::UtcNow
}
function Assert-NoRefusal([string]$Peer, [string]$C) {
    $n = (Get-Seen $script:Watch)["${Peer}_no"]
    if (-not $n -or $n.Txt.to -cne $Self -or $n.Txt.c -cne $C) { return }
    $script:TellC = ''; $w = if ($n.Txt.why -ceq 'no') { 'answered no' } else { 'stopped the pairing' }
    if ($script:Applied) { Stop-Failed "$Peer $w. This machine had said yes already and let it in: agent-bridge unpair $Peer takes that back" }
    Stop-Failed "$Peer $w. Nothing was written"
}
function Stop-Failed([string]$Why) {
    Set-State 'failed' @("reason=$Why")
    Send-No $(if ($Why -clike 'not confirmed*' -or $Why -clike 'the code entered*') { 'no' } else { 'stopped' })
    if ($script:UI -and -not [Console]::IsErrorRedirected) { Write-UiStopped $Why } else { Say "pairing stopped: $Why" }
    Stop-Pairing; exit 1
}
function Assert-NotCancelled { if (Test-Path -LiteralPath (Join-Path $StateDir 'cancel')) { Stop-Failed 'cancelled' } }

# pair --check: what this machine still needs before it can pair, one line each: "ok", "warn" (pairing deals with it,
# or it only matters sometimes) or "needs the owner:" with what to do. Read-only: nothing is announced, written or
# asked. Exit 1 when something needs the owner. pair --bg runs it first.
function Get-CheckLines([bool]$Accept) {
    $lines = [Collections.Generic.List[string]]::new()
    $ok = { param($m) $lines.Add("ok    $m") }; $warn = { param($m) $lines.Add("warn  $m") }; $need = { param($m) $lines.Add("needs the owner: $m") }
    & $ok "PowerShell $($PSVersionTable.PSVersion)"
    if ($KeygenExe) { & $ok "OpenSSH: $KeygenExe" } else { & $need 'the OpenSSH client (Settings > System > Optional features > OpenSSH Client)' }
    if ($Disc -eq 'off') { & $need 'discovery is off here (AGENT_BRIDGE_DISCOVERY=off): pairing needs it' } else { & $ok "finding machines on the LAN: $Disc" }
    $ips = Get-MyIPs
    if (Test-List { param($x) Test-IPv4 $x } $ips) { & $ok "this machine: $Self ($MyOs, $MyUser@$MyHost, $ips)" } else { & $need 'a LAN IPv4 address: this machine has none' }
    if ($MyUser -notmatch '^[A-Za-z0-9._-]{1,64}$') { & $need "a user name of letters, digits, . _ - only ('$MyUser' can't be used for pairing)" }
    $fk = Get-FleetHex; if ($fk) { & $ok "fleet $(Get-FleetId $fk): pairing with another member needs no code" }
    # Whether the owner can run agent-bridge in a terminal (for pairing there, and on the other machine): install-cli's state
    $cst = try { (& pwsh -NoProfile -File (Join-Path $Root 'lib/integrate/integrate.ps1') install-cli --status 2>$null) -join "`n" } catch { '' }
    if ($cst -match 'command: none') { & $warn "agent-bridge isn't a command in your terminal yet: agent-bridge install-cli puts it there (each new Claude Code session does it by itself)" }
    elseif ($cst -match 'on PATH: no') { & $warn "agent-bridge isn't on your terminal's PATH: agent-bridge install-cli adds it" }
    elseif ($cst -match 'on PATH: in new terminals') { & $ok 'agent-bridge in your terminal: open a new terminal window to have it' }
    elseif ($cst) { & $ok 'agent-bridge in your terminal' }
    $setup = "in an elevated PowerShell 7: & '$(Join-Path $Root 'setup/enable-ssh-windows.ps1')' (it lets nobody in yet: pairing adds each peer)"
    if ($IsWindows) {
        try {
            # Only the networks this machine pairs on (the addresses it announces) must be Private; a Public one elsewhere
            # (a VPN, a hotspot) is only worth a note
            $mine = @(([string]$ips) -split ',' | Where-Object { $_ })
            $onMine = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $mine -contains $_.IPAddress } | ForEach-Object InterfaceIndex)
            $pub = @(Get-NetConnectionProfile -ErrorAction Stop | Where-Object NetworkCategory -eq 'Public')
            foreach ($n in $pub) {
                if (-not $mine.Count -or $onMine -contains $n.InterfaceIndex) { & $need "the network '$($n.Name)' is Public, where Windows blocks mDNS and SSH: make it Private (Settings > Network & internet > $($n.InterfaceAlias) > Private network)" }
                else { & $warn "the network '$($n.Name)' ($($n.InterfaceAlias)) is Public: Windows blocks mDNS and SSH there, so a machine is paired over another network" }
            }
        } catch { }
        if (-not (Get-NetFirewallRule -Name 'agent-bridge-mdns' -ErrorAction SilentlyContinue)) { & $warn "no firewall rule for agent-bridge's mDNS yet: the setup script adds it ($setup)" }
    }
    if ($Accept) {
        if ($hk0 = Get-HostKey) { & $ok "SSH host key: $(Get-Fp $hk0)" }
        elseif ($IsWindows -and (Test-Path -LiteralPath $HostKeyFile)) { & $need "the SSH host key, which only an elevated administrator may read until the setup script makes it readable ($setup)" }
        elseif ($IsWindows) { & $need "the SSH server, $setup; or pair --no-accept (this machine then only connects out)" }
        else { & $need "SSH host keys: sudo ssh-keygen -A (or pair --no-accept: this machine then only connects out)" }
        if ($IsWindows) {
            $svc = Get-Service sshd -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Running') { & $ok 'the SSH server (sshd) runs' }
            elseif ($svc) { & $warn "sshd is installed but $($svc.Status): the setup script starts it ($setup)" }
        }
    }
    if ((-not (Test-Tty)) -and -not $fk -and $IsWindows -and [Diagnostics.Process]::GetCurrentProcess().SessionId -eq 0) {
        & $warn "no desktop session here (an SSH login?): from an agent session, pairing can't show its code or ask for the other's; run 'agent-bridge pair' in a terminal on this machine"
    }
    $needs = @($lines | Where-Object { $_.StartsWith('needs') }).Count
    $lines.Add($(if ($needs) { "Not ready to pair: $needs thing(s) above need the owner first." } else { "Ready to pair: run 'agent-bridge pair' here and on the other machine at about the same time." }))
    [pscustomobject]@{ Lines = @($lines); Needs = $needs }
}

function Invoke-Pair([string[]]$A) {
    $peer = ''; $network = ''; $accept = $true; $timeout = 300; $bg = $false; $worker = $false; $fleet = $false; $fleetOnly = $false; $check = $false; $limit = ''; $hostT = ''
    for ($i = 0; $i -lt $A.Count; $i++) {
        switch -CaseSensitive ($A[$i]) {
            '--status' {
                $t = Get-StateText
                $logs = @('log', 'log.err' | ForEach-Object { Join-Path $StateDir $_ } | Where-Object { (Test-Path -LiteralPath $_) -and (Get-Item -LiteralPath $_).Length })
                if (-not $t -and -not $logs) { Out-Line 'No pairing has run on this machine.'; return }
                if ($t) { Out-Line $t.TrimEnd() } else { Out-Line 'phase=none (the last pairing stopped before it began)' }
                if (-not (Test-WorkerAlive)) { Out-Line '(not running)' }
                foreach ($l in $logs) { Out-Line "--- $(Split-Path -Leaf $l)"; Get-Content -LiteralPath $l -Tail 15 | ForEach-Object { Out-Line $_ } }
                return
            }
            '--confirm' {
                if ($i + 1 -lt $A.Count -and -not ([string]$A[$i + 1]).StartsWith('-')) { Stop-Usage "pair --confirm takes no code: run it, and the owner types the code the OTHER machine shows into the prompt or dialog it opens here (an agent can't)" }
                if (-not (Test-WorkerAlive)) { Stop-Usage 'no pairing is waiting here (agent-bridge pair --status)' }
                if ((Get-StateText) -notmatch '(?m)^phase=code') { Stop-Usage "this pairing isn't waiting for a code (agent-bridge pair --status)" }
                $c = Read-OwnerCode
                if ($null -eq $c) { Stop-Usage "no console or desktop here to ask the owner: run 'agent-bridge pair --confirm' in a terminal on this machine" }
                if (-not $c) { Stop-Usage 'not confirmed (cancelled, timed out, or not a 6-digit code): the pairing still waits; run pair --confirm again, or pair --cancel' }
                # The code, and what the owner was shown about who gets in: the worker checks both, so a state file
                # changed under the dialog can't make the owner approve something else
                Write-Atomic (Join-Path $StateDir 'confirm') "$c`nshown=$($script:ShownFrom)`nwide=$($script:Wide)`n"
                for ($k = 0; $k -lt 30; $k++) { Start-Sleep 1; if ((Get-StateText) -match '(?m)^phase=(applying|applied|done|failed)') { break } }
                Out-Line (Get-StateText).TrimEnd(); return
            }
            '--cancel' { if (Test-WorkerAlive) { New-Item -ItemType File -Force (Join-Path $StateDir 'cancel') | Out-Null; Out-Line 'Cancelling.' } else { Out-Line 'No pairing is running.' }; return }
            '--network' { $network = [string]$A[++$i]; if (-not (Test-List { param($x) Test-LanCidr $x } $network)) { Stop-Usage "--network takes LAN networks or addresses (private ranges, /16 or narrower), comma-separated: '$network'" } }
            '--no-accept' { $accept = $false }
            '--messages-only' { $script:MessagesOnly = $true }
            '--host' { $hostT = [string]$A[++$i]; if ($hostT -cnotmatch '\A[A-Za-z0-9_][A-Za-z0-9._@-]*\z') { Stop-Usage '--host takes an SSH target you can already log in to: a Host from ~/.ssh/config, or user@host' } }
            '--relay-start' { Start-RelayHere; return }
            '--relay-sync' { Sync-RelayHere; return }
            '--relay-loop' { Invoke-RelayLoop; return }
            '--limit' { $limit = [string]$A[++$i]; if ($limit -cnotin 'messages', 'safe', 'full') { Stop-Usage '--limit takes messages, safe or full' } }
            '--timeout' { $timeout = [int]$A[++$i] }
            '--bg' { $bg = $true }
            '--check' { $check = $true }
            '--worker' { $worker = $true }
            '--fleet' { $fleet = $true }
            '--fleet-only' { $fleetOnly = $true }
            default { if ($A[$i].StartsWith('-') -or $peer) { Stop-Usage 'pair [<peer>] [--network CIDR[,...]] [--no-accept] [--messages-only] [--host <ssh target>] [--timeout S] [--bg] | pair --check | --status | --confirm | --cancel | pair <peer> --limit messages|full' }; $peer = $A[$i] }
        }
    }
    if ($peer -and -not (Test-Name $peer)) { Stop-Usage "a peer name is lowercase letters, digits and dashes (up to 24): '$peer'" }
    if ($peer -eq $Self) { Stop-Usage "that's this machine's own name ($Self)" }
    if ($limit) { Set-PeerLimit $peer $limit; return }
    if ($script:MessagesOnly) {
        if (-not $accept) { Stop-Usage '--messages-only says what the other machine may do here; with --no-accept it does nothing here at all' }
        if ($fleet) { Stop-Usage '--messages-only is for a pairing with one machine, not for a fleet' }
        if (-not (Get-ServeCmd 'x')) { Stop-Usage $ServeNeeds }
    }
    if ($check) { $c = Get-CheckLines $accept; Show-CheckLines $c; if ($c.Needs) { exit 1 }; return }
    New-Item -ItemType Directory -Force $StateDir | Out-Null
    # pair --host: start the other machine's pairing over the login this one has there, and carry the records over it
    if ($hostT -and -not $env:PAIR_RELAY_HOST) {
        if ($fleet) { Stop-Usage '--host pairs with one machine, not with a fleet' }
        if (Test-WorkerAlive) { Stop-Usage 'a pairing is already running here (agent-bridge pair --status, or --cancel)' }
        # agent-bridge on the other machine: on its PATH, or where install-cli puts it (~/.local/bin is on PATH only in a
        # login shell's profile on most Linux and macOS machines, and 'ssh host command' doesn't read that)
        $env:PAIR_RELAY_AB = 'agent-bridge'
        $rout = @(& $SshExe -o ConnectTimeout=15 -- $hostT 'agent-bridge pair --relay-start' 2>&1 | ForEach-Object { "$_".TrimEnd("`r") })
        if ($LASTEXITCODE -eq 127 -or ($rout -match 'agent-bridge: (command )?not found|not recognized')) {
            $env:PAIR_RELAY_AB = '~/.local/bin/agent-bridge'
            $rout = @(& $SshExe -o ConnectTimeout=15 -- $hostT "$($env:PAIR_RELAY_AB) pair --relay-start" 2>&1 | ForEach-Object { "$_".TrimEnd("`r") })
        }
        if ($LASTEXITCODE) { Stop-Usage "couldn't start the pairing on ${hostT}: $(@($rout | Where-Object { $_ }) | Select-Object -Last 1). It takes an SSH login you already have there, and agent-bridge on its PATH (agent-bridge install-cli on that machine)" }
        $rline = [string](@($rout | Where-Object { $_ -cmatch '\ARELAY ' }) | Select-Object -First 1)
        if ($rline -cnotmatch ' self=([a-z0-9][a-z0-9-]{0,23}) client=(\d{1,3}(?:\.\d{1,3}){3}) ') { Stop-Usage "$hostT didn't answer as agent-bridge pair --relay-start does: $(@($rout) | Select-Object -Last 1)" }
        $rself = $Matches[1]; $rclient = $Matches[2]
        if ($peer -and $peer -cne $rself) { Stop-Usage "$hostT calls itself '$rself', not '$peer'" }
        $peer = $rself
        Remove-Item -LiteralPath $RelayDir -Recurse -Force -ErrorAction SilentlyContinue; [void](New-Item -ItemType Directory -Force (Join-Path $RelayDir $PT))
        # This machine announces the address the other one sees it at, and both find each other in the relay folder
        $env:PAIR_RELAY_HOST = $hostT; $env:AGENT_BRIDGE_DISCOVERY = "dir:$RelayDir"; $env:AGENT_BRIDGE_MY_IPS = $rclient; $env:DS_HOST = $rclient
        $script:Disc = "dir:$RelayDir"; $script:MyHost = $rclient
        Out-Line "Started the pairing on $rself ($hostT). Its owner confirms there: agent-bridge pair --confirm (a dialog on its desktop, or its terminal)."
    }
    if ($fleet) { Invoke-PairFleet $timeout; return }
    if ($bg) {
        if (Test-WorkerAlive) { Stop-Usage 'a pairing is already running here (agent-bridge pair --status, or --cancel)' }
        # What would stop it, before the other machine is asked to start: said now, with what the owner does about it
        $c = Get-CheckLines $accept
        $c.Lines | Where-Object { $_ -match '^(warn|needs)' } | ForEach-Object { Out-Line $_ }
        if ($c.Needs) {
            Set-State 'failed' @("reason=$(@($c.Lines | Where-Object { $_.StartsWith('needs the owner: ') })[0] -replace '^needs the owner: ', 'needs the owner first: ')")
            Out-Line $c.Lines[-1]; exit 1
        }
        Remove-Item -LiteralPath (Join-Path $StateDir 'confirm'), (Join-Path $StateDir 'cancel'), $StFile -ErrorAction SilentlyContinue
        $wa = @('-NoProfile', '-NonInteractive', '-File', $PSCommandPath, 'pair', '--worker') + @($A | Where-Object { $_ -ne '--bg' })
        $env:PAIR_BG = '1'
        $sp = @{ FilePath = $Pwsh; ArgumentList = (ConvertTo-ArgList $wa); PassThru = $true; RedirectStandardOutput = (Join-Path $StateDir 'log'); RedirectStandardError = (Join-Path $StateDir 'log.err') }
        if ($IsWindows) { $sp.WindowStyle = 'Hidden' }
        $proc = Start-Detached $sp
        Remove-Item Env:PAIR_BG
        [IO.File]::WriteAllText((Join-Path $StateDir 'pid'), "$($proc.Id)")
        $bgWait = if ($env:PAIR_BG_WAIT -match '^\d+$') { [int]$env:PAIR_BG_WAIT } else { 60 }
        for ($k = 0; $k -lt $bgWait; $k++) {
            Start-Sleep 1; if ((Get-StateText) -match '(?m)^phase=(code|failed|done)') { break }
            if (-not (Test-WorkerAlive)) { Start-Sleep 1; break }   # it stopped: say why, now
        }
        if (-not (Get-StateText) -and -not (Test-WorkerAlive)) {   # it stopped before it could write anything: its log says why
            $why = @('log.err', 'log' | ForEach-Object { Join-Path $StateDir $_ } | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { Get-Content -LiteralPath $_ } | Where-Object { $_.Trim() }) | Select-Object -Last 1
            Set-State 'failed' @("reason=$(([string]$why) -replace '^agent-bridge: ', '')")
        }
        $t = Get-StateText; if ($t) { Out-Line $t.TrimEnd() }
        if ($t -match '(?m)^phase=failed') { exit 1 }
        if ($t -match '(?m)^phase=code') { Out-Line 'Next: agent-bridge pair --confirm. It asks the owner, in a dialog on this machine (or this console), for the code the OTHER machine shows; an agent can''t answer it' }
        elseif ((Test-WorkerAlive) -and $t -notmatch '(?m)^phase=done') { Out-Line 'Still looking (agent-bridge pair --status).' }
        return
    }
    if (-not $worker) {
        if (Test-WorkerAlive) { Stop-Usage 'a pairing is already running here (agent-bridge pair --status, or --cancel)' }
        [IO.File]::WriteAllText((Join-Path $StateDir 'pid'), "$PID")
        Remove-Item -LiteralPath (Join-Path $StateDir 'confirm'), (Join-Path $StateDir 'cancel') -ErrorAction SilentlyContinue
    }
    if ($worker) {   # the background worker records why it stopped, so pair --bg and pair --status can say it
        function script:Stop-Usage([string]$m) { Set-State 'failed' @("reason=$m"); Say $m; Stop-Pairing; exit 2 }
    }
    try { Invoke-PairRun $peer $network $accept $timeout $fleetOnly }
    catch { if ($worker) { Stop-Failed "$($_.Exception.Message)" }; throw }
    finally { if ($script:UI -and $script:UiOpen) { Write-UiStopped 'cancelled' }; Send-No stopped; Stop-Pairing }   # (a line still open here: Ctrl+C while it waited)
}

# pair --fleet: every fleet member that accepts joins (it advertises fl=<our fleet> acc=1) and isn't paired here yet
function Invoke-PairFleet([int]$Timeout) {
    $k = Get-FleetHex; if (-not $k) { Stop-Usage 'no fleet key here: agent-bridge fleet join first' }
    $fl = Get-FleetId $k
    $w = Start-Watch $AT (Join-Path ([IO.Path]::GetTempPath()) "ab-fleet-$PID")
    Start-Sleep -Seconds $(if ($env:AGENT_BRIDGE_LOOKUP_SECONDS) { [int]$env:AGENT_BRIDGE_LOOKUP_SECONDS } else { 4 })
    $seen = Get-Seen $w; Stop-Watch $w
    $did = $false; $failed = 0
    foreach ($r in $seen.Values) {
        $n = $r.Inst
        if (-not (Test-Name $n) -or $n -eq $Self -or $r.Txt.fl -ne $fl -or $r.Txt.acc -ne '1') { continue }
        $c = Read-Cfg; if ($c.peers -and $c.peers.Contains($n)) { Out-Line "${n}: already paired here"; continue }
        Out-Line "== pairing with $n (fleet $fl)"
        & $Pwsh -NoProfile -File $PSCommandPath pair $n --fleet-only --timeout $Timeout
        if ($LASTEXITCODE -eq 0) { $did = $true } else { $failed++ }
    }
    if (-not $did -and -not $failed) { Out-Line "No fleet member that accepts joins is advertising on this LAN (fleet $fl). On those machines: agent-bridge fleet accept on, and agent-bridge advertise --install." }
    if ($failed) { exit 1 }
}

function Invoke-PairRun([string]$peer, [string]$network, [bool]$accept, [int]$timeout, [bool]$fleetOnly = $false) {
    $deadline = [DateTime]::UtcNow.AddSeconds($timeout)
    $fk = Get-FleetHex; $fl = if ($fk) { Get-FleetId $fk } else { '' }
    if ($fleetOnly -and -not $fk) { Stop-Failed 'no fleet key here (agent-bridge fleet join)' }
    $ips = Get-MyIPs
    if (-not (Test-List { param($x) Test-IPv4 $x } $ips)) { Stop-Failed 'this machine has no LAN IPv4 address' }
    if ($MyUser -notmatch '^[A-Za-z0-9._-]{1,64}$') { Stop-Failed "this user name ($MyUser) can't be used for pairing (letters, digits, . _ - only)" }
    $hk = '-'
    if ($accept) {
        $hk = Get-HostKey
        if (-not $hk -and (Test-Path -LiteralPath $HostKeyFile)) { Stop-Failed "this machine's SSH host key ($HostKeyFile) isn't readable here, or isn't an ssh-ed25519 key: run the setup script once, in an elevated PowerShell 7: & '$(Join-Path $Root 'setup/enable-ssh-windows.ps1')' (it makes the public key readable and lets nobody in yet: pairing adds each peer); or pair with --no-accept (this machine then only connects out)" }
        if (-not $hk) { Stop-Failed "no SSH host key here ($HostKeyFile): set up the SSH server first, in an elevated PowerShell 7: & '$(Join-Path $Root 'setup/enable-ssh-windows.ps1')' (it lets nobody in yet: pairing adds each peer); or pair with --no-accept (this machine then only connects out)" }
    }
    if ($Disc -eq 'off') { Stop-Failed 'discovery is off here (AGENT_BRIDGE_DISCOVERY=off): pairing needs it' }
    if ($env:PAIR_RELAY_HOST) {   # (pair --host: the records travel over SSH)
        $rsp = @{ FilePath = $Pwsh; ArgumentList = (ConvertTo-ArgList @('-NoProfile', '-NonInteractive', '-File', $PSCommandPath, 'pair', '--relay-loop')); PassThru = $true }
        if ($IsWindows) { $rsp.WindowStyle = 'Hidden' } else { $rsp.RedirectStandardOutput = '/dev/null' }
        $script:RelayProc = Start-Process @rsp
    }
    $script:Watch = Start-Watch $PT (Join-Path ([IO.Path]::GetTempPath()) "ab-pair-$PID")
    $life = $timeout + 300
    $script:Pubs += Start-Publish $Self $PT (@('v=1', "name=$Self", "os=$MyOs", "host=$MyHost") + @(if ($fl) { "fl=$fl" }) + @(if ($peer) { "want=$peer" })) $life
    Set-State 'looking' @("self=$Self")
    if ($script:UI) {
        Write-UiHead 'Pair two machines' "this one is $Self$(Get-UiDot)$ips"
        Out-Line '  Now run this on the other machine:'; Out-Line ''
        Write-UiCmd 'agent-bridge pair' ''; Out-Line ''
        Write-UiStep 1 now 'Waiting for the other machine'
    } else { Out-Line "Pairing as $Self ($MyOs, $MyUser@$MyHost, $ips). Run 'agent-bridge pair' on the other machine now." }

    $since = $null
    while ($true) {
        Assert-NotCancelled; if ([DateTime]::UtcNow -gt $deadline) { Stop-Failed "no other machine started pairing within ${timeout}s" }
        $cands = @((Get-Seen $script:Watch).Keys | Where-Object { $_ -notmatch '_' -and $_ -ne $Self })
        if ($peer) { if ($cands -contains $peer) { break } }
        elseif ($cands.Count -eq 1) { if (-not $since) { $since = [DateTime]::UtcNow }; if (([DateTime]::UtcNow - $since).TotalSeconds -ge 3) { $peer = $cands[0]; break } }
        elseif ($cands.Count -gt 1) {
            if (Test-Tty) { if ($script:UI) { Clear-UiStep; Write-UiQ 'More than one machine is pairing. Which one?'; foreach ($x in $cands) { Out-Line "      $(Get-UiC 36 $x)" }; Out-Line '' }
                $peer = Read-Host $(if ($script:UI) { '    Its name' } else { "Machines pairing now: $($cands -join ' '). Pair with which one?" }); if ($cands -notcontains $peer) { Stop-Failed "'$peer' isn't one of them" }; break }
            Stop-Failed "more than one machine is pairing ($($cands -join ',')): run agent-bridge pair <name>"
        } else { $since = $null }
        Start-Sleep 1; Update-UiWait $deadline
    }
    if (-not (Test-Name $peer)) { Stop-Failed "the other machine's name isn't usable: '$peer'" }
    if ("$peer-".StartsWith("$Self-") -or "$Self-".StartsWith("$peer-")) { Stop-Failed "'$peer' and '$Self': one is the other's name and a dash; job folders could collide. Rename one (`"self`")" }
    foreach ($n in @(if ($Cfg.peers) { $Cfg.peers.Keys })) { if ($n -ne $peer -and ("$peer-".StartsWith("$n-") -or "$n-".StartsWith("$peer-"))) { Stop-Failed "'$peer' and '$n' (a peer already here): one is the other's name and a dash; job folders could collide" } }
    if ($script:UI) { Write-UiStep 1 done "Found $peer"; Write-UiStep 2 now "Exchanging public keys with $peer" } else { Out-Line "Found $peer." }
    Set-State 'found' @("peer=$peer")

    $kf = Get-KeyFile $peer
    New-Item -ItemType Directory -Force $SshDir | Out-Null
    if (-not (Test-Path -LiteralPath $kf)) {
        $psi = [Diagnostics.ProcessStartInfo]::new($KeygenExe); $psi.CreateNoWindow = $true; foreach ($x in @('-q', '-t', 'ed25519', '-N', '', '-C', "agent-bridge $Self to $peer", '-f', $kf)) { $psi.ArgumentList.Add($x) }
        $psi.UseShellExecute = $false; $kp = [Diagnostics.Process]::Start($psi); $kp.WaitForExit()
        if ($kp.ExitCode -ne 0) { Stop-Failed 'ssh-keygen failed' }
        Protect-File $kf   # (it takes its folder's permissions: an ssh folder outside the profile may let others read it)
        $script:NewKey = $kf
    }
    $ck = ((Get-Content -LiteralPath "$kf.pub" -TotalCount 1) -split ' ')[1]
    if (-not (Test-Key $ck)) { Stop-Failed "$kf.pub isn't an ssh-ed25519 key" }
    $nonce = Get-RandHex 16
    $tier = if ($hk -eq '-') { 'none' } elseif ($script:MessagesOnly) { 'messages' } else { 'full' }
    $mine = Get-SideStr $Self $MyOs $MyUser $MyHost $ips $hk $ck $tier $nonce
    $myC = Get-Commit $mine
    $script:Pubs += Start-Publish "${Self}_c" $PT (@('v=1', "name=$Self", "to=$peer", "os=$MyOs", "user=$MyUser", "host=$MyHost", "ip=$ips", "hk=$hk", "ck=$ck", "tr=$tier", "c=$myC") + @(if ($MyAb) { "ab=$MyAb" }) + @(if ($fl) { "fl=$fl" })) $life
    $script:TellC = $myC; $script:TellTo = $peer

    while ($true) {
        Assert-NotCancelled; if ([DateTime]::UtcNow -gt $deadline) { Stop-Failed "$peer didn't get as far as committing" }
        $pc = (Get-Seen $script:Watch)["${peer}_c"]
        if ($pc -and $pc.Txt.to -eq $Self -and $pc.Txt.name -eq $peer) { break }
        Start-Sleep 1; Update-UiWait $deadline
    }
    $t = $pc.Txt
    if ($t.os -notin 'macos', 'linux', 'windows') { Stop-Failed "$peer's announcement has no usable os" }
    if ($t.user -notmatch '^[A-Za-z0-9._-]{1,64}$') { Stop-Failed "$peer's announcement has no usable user" }
    if ($t.host -notmatch '^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$') { Stop-Failed "$peer's announcement has no usable host name" }
    if (-not (Test-List { param($x) Test-IPv4 $x } ([string]$t.ip))) { Stop-Failed "$peer's announcement has no usable addresses" }
    if ($t.hk -ne '-' -and -not (Test-Key $t.hk)) { Stop-Failed "$peer's announcement has no usable host key" }
    if (-not (Test-Key $t.ck)) { Stop-Failed "$peer's announcement has no usable client key" }
    if ($t.c -cnotmatch '^[0-9a-f]{64}$') { Stop-Failed "$peer's announcement has no usable commitment" }
    if ($t.hk -eq '-' -and $hk -eq '-') { Stop-Failed 'neither side accepts connections (both --no-accept): nothing to pair' }
    $pC = $t.c

    $script:Pubs += Start-Publish "${Self}_r" $PT @('v=1', "name=$Self", "to=$peer", "c=$myC", "n=$nonce") $life
    while ($true) {
        Assert-NotCancelled; if ([DateTime]::UtcNow -gt $deadline) { Stop-Failed "$peer didn't reveal" }
        Assert-NoRefusal $peer $pC
        $seen = Get-Seen $script:Watch
        if ($seen["${peer}_c"].Txt.c -ne $pC) { Stop-Failed "$peer's commitment changed (it restarted pairing): run pair again on both machines" }
        $pr = $seen["${peer}_r"]
        if ($pr -and $pr.Txt.to -eq $Self) { if ($pr.Txt.c -ne $pC) { Stop-Failed "$peer's reveal belongs to another commitment: run pair again on both machines" }; break }
        Start-Sleep 1; Update-UiWait $deadline
    }
    $pN = [string]$pr.Txt.n
    if ($pN -cnotmatch '^[0-9a-f]{32}$') { Stop-Failed "$peer's reveal has no usable nonce" }
    if ([string]$t.tr -cnotin 'full', 'messages', 'none') { Stop-Failed "$peer announces no tier (it runs an agent-bridge before 0.9, whose pairing differs: agent-bridge update there)" }
    $theirs = Get-SideStr $peer $t.os $t.user $t.host $t.ip $t.hk $t.ck ([string]$t.tr) $pN
    if ((Get-Commit $theirs) -ne $pC) { Stop-Failed "$peer's reveal doesn't match its commitment: something on the network is interfering. Nothing was written" }

    # The fleet key, when both hold the same one: each proves it with an HMAC over both sides; then no code is needed
    $fleetOk = $false
    if ($fk -and $t.fl -eq $fl) {
        $script:Pubs += Start-Publish "${Self}_m" $PT @('v=1', "name=$Self", "to=$peer", "mac=$(Get-Mac $fk $Self $mine $theirs)") $life
        $until = [DateTime]::UtcNow.AddSeconds(30); $pm = $null
        while ([DateTime]::UtcNow -lt $until) {
            Assert-NotCancelled
            $pm = (Get-Seen $script:Watch)["${peer}_m"]; if ($pm -and $pm.Txt.to -eq $Self) { break }; $pm = $null
            Start-Sleep 1; Update-UiWait $deadline
        }
        if ($pm) {
            if ($pm.Txt.mac -ne (Get-Mac $fk $peer $mine $theirs)) { Write-FleetLog "pair ${peer}: REFUSED, its fleet proof is wrong"; Stop-Failed "$peer announces this fleet ($fl) but its proof is wrong: it doesn't hold the key, or something is interfering. Nothing was written" }
            $fleetOk = $true
        }
    }
    if ($fleetOnly -and -not $fleetOk) { Stop-Failed "$peer didn't prove it holds this fleet's key: pair with the code instead (agent-bridge pair $peer, on both)" }

    $code = Get-Code $mine $theirs
    if ($env:AGENT_BRIDGE_FLEET_NET -and -not (Test-List { param($x) Test-LanCidr $x } $env:AGENT_BRIDGE_FLEET_NET)) { Stop-Failed "AGENT_BRIDGE_FLEET_NET isn't a list of LAN networks or addresses: '$($env:AGENT_BRIDGE_FLEET_NET)'. Nothing was written" }
    # (the config is a file anyone with the account can edit: its fleet network is checked like the option and the variable)
    if (-not $network -and -not $env:AGENT_BRIDGE_FLEET_NET -and $fleetOk -and $Cfg.fleet -and $Cfg.fleet.network -and -not (Test-List { param($x) Test-LanCidr $x } ([string]$Cfg.fleet.network))) { Stop-Failed "`"fleet`": {`"network`"} in $UserCfg isn't a list of LAN networks or addresses: '$($Cfg.fleet.network)'. Nothing was written" }
    $from = if ($network) { $network } elseif ($env:AGENT_BRIDGE_FLEET_NET) { $env:AGENT_BRIDGE_FLEET_NET } elseif ($fleetOk -and $Cfg.fleet -and $Cfg.fleet.network) { [string]$Cfg.fleet.network } else { [string]$t.ip }
    Set-State 'code' @("peer=$peer", "peer_os=$($t.os)", "peer_user=$($t.user)", "peer_host=$($t.host)", "peer_addresses=$($t.ip)",
        "peer_host_key=$(if ($t.hk -eq '-') { 'none (it only connects out)' } else { Get-Fp $t.hk })", "accept_from=$(if ($hk -eq '-') { '-' } else { $from })")
    if ($script:UI) {
        Write-UiStep 2 done "Exchanged public keys with $peer"
        Write-UiStep 3 now $(if ($fleetOk) { 'Check the fleet key' } else { 'Check the code' })
        $bl = @("Pairing $Self $(Get-UiArrow) $peer", "$(Get-UiOs $t.os)$(Get-UiDot)$($t.user)@$($t.host)$(Get-UiDot)$($t.ip)") + @(if ($t.hk -ne '-') { "host key  $(Get-Fp $t.hk)" }) + @(if ($hk -ne '-') { "let in    $from" })
        if (-not $fleetOk -and (Test-Tty)) { $bl += @('', "CODE   $(Format-Code $code)") }
        Write-UiBox $bl
    } else {
        Out-Line ''; Out-Line "  Pairing $Self with $peer ($($t.os), $($t.user)@$($t.host), $($t.ip))"
        if ($t.hk -ne '-') { Out-Line "  ${peer}'s host key: $(Get-Fp $t.hk)" }
        if ($hk -ne '-') { Out-Line "  $peer will be let in here from: $from" }
    }
    # The code goes only where the owner, not an agent, reads it: this console, or a desktop message
    if (-not $fleetOk) {
        if (Test-Tty) { if (-not $script:UI) { [Console]::Out.WriteLine("`n  CODE:  $(Format-Code $code)`n") } }
        else {
            Show-CodeWindow $peer (Format-Code $code) ([int]($deadline - [DateTime]::UtcNow).TotalSeconds)
            Out-Line "This machine's code isn't printed here (an agent could read it): it's in a window on this machine's desktop,"
            Out-Line "for the owner to type on $peer. agent-bridge pair --confirm asks the owner here for the code $peer shows"
        }
    }
    if ($fleetOk) {
        if ($script:UI) { Write-UiStep 3 done "Both machines hold fleet ${fl}'s key: no code needed." } else { Out-Line "Both machines hold fleet ${fl}'s key: no code needed." }
        Write-FleetLog "pair $peer ($($t.os), $($t.user)@$($t.host), $($t.ip)): fleet key verified, letting it in from $from"
    } elseif (Test-Tty) {
        $ans = if ($script:UI) { Read-UiCode $peer } else { Read-Host "Does $peer show the same code? [y/N]" }
        if ($ans -notin 'y', 'Y', 'yes', 'YES') { Stop-Failed 'not confirmed. Nothing was written' }
        $net = if ($hk -ne '-') { Get-WideNet $t.ip $from } else { '' }
        if ($net -and $(if ($script:UI) { Read-UiNet $peer $from $net } else { Read-Host "Let $peer in from $from only (Enter), or from all of $net, its network, if it moves between addresses there (w)?" }) -ceq 'w') { $from = $net; if (-not $script:UI) { Out-Line "Letting $peer in from $from." } }
        if ($script:UI) { Out-Line ''; Write-UiStep 3 done 'You confirmed the code' }
    } else {
        Out-Line "Waiting for the owner: agent-bridge pair --confirm (the owner types the code $peer shows)"
        $cf = Join-Path $StateDir 'confirm'
        while ($true) {
            Assert-NotCancelled; if ([DateTime]::UtcNow -gt $deadline) { Stop-Failed "not confirmed within ${timeout}s. Nothing was written" }
            Assert-NoRefusal $peer $pC
            if ((Test-Path -LiteralPath $cf) -and (Get-Item -LiteralPath $cf).Length) {
                $lines = @([IO.File]::ReadAllLines($cf)); Remove-Item -LiteralPath $cf
                $got = ([string]$lines[0]) -replace '[^0-9]', ''
                $shown = @($lines | Where-Object { $_.StartsWith('shown=') } | ForEach-Object { $_.Substring(6) }) | Select-Object -First 1
                $wide = @($lines | Where-Object { $_.StartsWith('wide=') } | ForEach-Object { $_.Substring(5) }) | Select-Object -First 1
                if ($got -ne $code) { Stop-Failed "the code entered isn't this machine's: the two sides don't see the same thing. Nothing was written$(Get-VerHint $peer ([string]$t.ab))" }
                $want = if ($hk -eq '-') { '-' } else { $from }
                if ($shown -cne $want) { Stop-Failed "the owner was shown that $peer would be let in from '$shown', but this pairing lets it in from '$want' (the state file changed under the dialog). Nothing was written" }
                if ($wide -eq '1') {   # the owner chose the peer's whole network: computed here again, from what it announced
                    $net = if ($hk -ne '-') { Get-WideNet $t.ip $from } else { '' }
                    if (-not $net) { Stop-Failed "the owner chose ${peer}'s whole network, but this pairing can't offer one. Nothing was written" }
                    $from = $net; Out-Line "The owner chose to let $peer in from $from."
                }
                break
            }
            Start-Sleep 1
        }
    }

    Assert-NoRefusal $peer $pC
    Set-State 'applying' @("peer=$peer")
    Write-UiStep 4 now 'Setting up this machine'
    $script:Applied = $true
    $sshdLine = ''
    if ([string]$t.ck -cmatch '\AAAAAC3NzaC1lZDI1NTE5[A-Za-z0-9+/]{40,80}=*\z') { Set-Signer $peer ([string]$t.ck) }   # (its messages are signed with that key)
    if ($t.hk -ne '-') {
        Set-Pin $peer $t.hk; Set-ScBlock $peer $t.user $t.host
        Set-Config $peer $t.os $t.host $t.ip $(if ($hk -ne '-') { "bridge-$Self" } else { '' }) $ips
        Write-UiLine detail "Pinned ${peer}'s host key as bridge-$peer, added 'Host bridge-$peer' to $ScFile, and $peer to $UserCfg."
    }
    if ($hk -ne '-') {
        if ($script:UI -and $IsWindows -and $env:AGENT_BRIDGE_UNATTENDED -ne '1' -and $env:AGENT_BRIDGE_PAIR_SSHD -ne 'skip') { Write-UiLine detail "Windows may ask for approval next (UAC): to let $peer in through the SSH server and firewall." }
        $sshdLine = Grant-Peer $peer $t.ck $from
        Write-UiLine detail "Let ${peer}'s key in from $from$(if ($script:MessagesOnly) { ", for messages only (it runs this machine's serve: no jobs, sync or run)" })."
        Write-UiLine $(if ($sshdLine -like 'sshd: NOT updated*') { 'warn' } else { 'detail' }) $sshdLine
    }
    $script:Pubs += Start-Publish "${Self}_ok" $PT @('v=1', "name=$Self", "to=$peer", "af=$(if ($hk -eq '-') { '-' } else { $from })") $life
    $script:OkAt = [DateTime]::UtcNow
    Set-State 'applied' @("peer=$peer", "sshd=$sshdLine")
    $sshdKeep = @(if ($sshdLine) { "sshd=$sshdLine" })   # still there in the final state, for pair --status

    if ($script:UI) { Write-UiWait $(if ($fleetOk) { "Waiting for $peer to finish" } else { "Waiting for the yes on $peer" }) }
    else { Out-Line $(if ($fleetOk) { "Waiting for $peer to finish..." } else { "Waiting for ${peer}'s owner to confirm there too..." }) }
    # The other side sends "_ok" only after its own owner confirmed there and answered its sudo or UAC prompt: wait for it
    # as long as the pairing itself may take, and two minutes more for that prompt
    $until = $deadline.AddSeconds(120)
    while ($true) {
        Assert-NotCancelled
        $ok = (Get-Seen $script:Watch)["${peer}_ok"]
        if ($ok -and $ok.Txt.to -eq $Self) { break }
        Assert-NoRefusal $peer $pC
        if ([DateTime]::UtcNow -gt $until) { Set-State 'done' (@("peer=$peer", "link=unknown: $peer didn't confirm in time (agent-bridge $peer ping shows whether it did; else run pair again on both)") + $sshdKeep); if ($script:UI) { Clear-UiStep; Write-UiLine warn "No yes from $peer in time"; Write-UiWrap 4 "This machine is set up, but $peer may not be (someone there answered no, or didn't answer). Run agent-bridge $peer ping to see, or agent-bridge pair again on both machines." '0'; Out-Line '' } else { Out-Line "$peer didn't confirm in time." }; return }
        Start-Sleep 1; Update-UiWait $until
    }
    if ($script:UI) { Write-UiStep 4 done "Set up here, and confirmed on $peer" }
    $af = [string]$ok.Txt.af
    if ($t.hk -ne '-' -and $af -and $af -ne '-' -and (Test-List { param($x) Test-Cidr $x } $af)) { Set-Config $peer $t.os $t.host $t.ip $(if ($hk -ne '-') { "bridge-$Self" } else { '' }) $af }
    if ($t.hk -eq '-') { Set-State 'done' (@("peer=$peer", "link=$peer connects to this machine; this machine doesn't connect to it (it paired with --no-accept)") + $sshdKeep); Write-UiLine ok "Paired: $peer can now reach $Self."; return }
    if ($env:AGENT_BRIDGE_PAIR_PING -eq 'skip') { Set-State 'done' (@("peer=$peer", 'link=not checked') + $sshdKeep); Write-UiLine ok "Paired with $peer."; return }
    $client = Join-Path $Root 'bin/agent-bridge.ps1'; $out = ''; $rc = 1; Write-UiWait "Testing the link to $peer"
    for ($k = 0; $k -lt 12; $k++) {
        $env:AGENT_BRIDGE_DISCOVERY = 'off'
        $out = (& $Pwsh -NoProfile -File $client $peer ping 2>&1 | Out-String).Trim(); $rc = $LASTEXITCODE
        Remove-Item Env:AGENT_BRIDGE_DISCOVERY -ErrorAction SilentlyContinue
        if ($rc -eq 0) { break }; for ($w = 0; $w -lt 5; $w++) { Start-Sleep 1; Update-UiWait }
    }
    if ($script:UI) { Clear-UiStep }
    $last = ($out -split "`n")[-1]
    # The ping goes this way only: when this machine's sshd wasn't updated, the other one can't come back in
    $oneWay = $sshdLine -like 'sshd: NOT updated*'
    if ($rc -eq 0 -and $oneWay) {
        Set-State 'done' (@("peer=$peer", "link=one way: this machine reaches $peer, $peer can't reach this machine until its sshd lets it in", "ping=$last") + $sshdKeep)
        Write-UiLine err "Half paired: this machine reaches $peer ($last), but $peer can't reach this machine yet."
        $i = $sshdLine.IndexOf('The owner runs'); $fix = if ($i -ge 0) { $sshdLine.Substring($i) } else { $sshdLine }
        Write-UiLine detail "To finish: $fix"
        $script:ExitCode = 1
    }
    elseif ($rc -eq 0) { Set-State 'done' (@("peer=$peer", 'link=up', "ping=$last") + $sshdKeep); if ($script:UI) { Write-UiPaired $peer } else { Out-Line "Paired, and the link works: $last"; Out-Line "Next, in a project: agent-bridge $peer doctor (its repo there is found by itself the first time)." } }
    else { Set-State 'done' (@("peer=$peer", "link=down: $last") + $sshdKeep); Write-UiLine warn "Paired, but $peer doesn't answer over SSH yet: $last"; Write-UiLine detail "Check on $peer that its SSH server lets this machine in (its pair output says), then: agent-bridge $peer doctor" }
}

# --- unpair ---
function Invoke-Unpair([string[]]$A) {
    $p = ''; $yes = $false
    foreach ($x in $A) { if ($x -in '--yes', '-y') { $yes = $true } elseif ($x.StartsWith('-')) { Stop-Usage 'unpair <peer> [--yes]' } else { $p = $x } }
    if (-not (Test-Name $p)) { Stop-Usage 'unpair <peer> [--yes]' }
    $l1 = "This removes, on this machine only: the bridge-$p host-key pin, the 'Host bridge-$p' block, $p in $UserCfg, the"
    $l2 = "authorized_keys line tagged '$(Get-AkTag $p)', and the key $(Get-KeyFile $p).$(if ($IsWindows -and $env:AGENT_BRIDGE_PAIR_SSHD -ne 'skip') { " On Windows also (elevated) that line in administrators_authorized_keys, and $p's addresses in the firewall rule that no other peer uses." } else { " The firewall rule's addresses are left as they are." })"
    if ($script:UI) { Write-UiHead "Unpair $p" 'on this machine only'; Write-UiWrap 2 "$p will no longer be able to connect to this machine, and this machine forgets $p." '0'; Out-Line ''; Write-UiWrap 2 "$l1 $l2" } else { Out-Line $l1; Out-Line $l2 }
    if (-not $yes) {
        if (-not (Test-Tty)) { Stop-Usage 'add --yes to remove them (the owner''s decision)' }
        if ($script:UI) { Out-Line ''; Write-UiQ "Remove ${p}?"; Write-UiOpt y 'yes, remove it'; Write-UiOpt n 'no, keep it'; Out-Line '' }
        if ((Read-Host $(if ($script:UI) { '    Type y or n' } else { 'Remove them? [y/N]' })) -notin 'y', 'Y', 'yes') { if ($script:UI) { Out-Line ''; Out-Line "  $(Get-UiG todo) Nothing was removed"; Out-Line '' } else { Out-Line 'Nothing removed.' }; return }
    }
    Remove-Pin $p; Remove-ScBlock $p; Remove-Config $p; Set-Signer $p ''
    $left = Revoke-Peer $p
    Remove-Item -LiteralPath (Get-KeyFile $p), "$(Get-KeyFile $p).pub", (Join-Path $CacheDir "$p.addr") -ErrorAction SilentlyContinue
    foreach ($f in $left) { Out-Line "Couldn't edit $f`: remove the line ending in '$(Get-AkTag $p)' there." }
    if ($IsWindows -and $env:AGENT_BRIDGE_PAIR_SSHD -ne 'skip') { Out-Line (Revoke-PeerSshd $p) }
    if ($script:UI) { Out-Line ''; Write-UiLine ok "$p is unpaired here"; Out-Line ''; Write-UiWrap 2 "To finish, run this on $p too:" '0'; Out-Line ''; Write-UiCmd "agent-bridge unpair $Self" ''; Out-Line ''; return }
    Out-Line "Unpaired $p here. Run 'agent-bridge unpair $Self' on $p too."
}

# --- advertise ---
$AdvDir = Join-Path $CacheDir 'advertise'
$AdvStartup = if ($env:APPDATA) { Join-Path $env:APPDATA 'Microsoft/Windows/Start Menu/Programs/Startup/agent-bridge-advertise.cmd' } else { '' }
function Get-AdvProcs { if ($IsWindows) { @(Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe'" | Where-Object { $_.CommandLine -like '*pair.ps1*advertise*--run*' }) } else { @() } }
# Whether a command line runs agent-bridge itself (the wrapper, a client, pair.sh or pair.ps1, directly or as the script
# a shell or pwsh is given), not a shell running a command line that only mentions it (bash -c "...", pwsh -Command)
function Test-AbSelfCmd([string]$cl) {
    $name = '(^|[\\/])(agent-bridge(\.ps1|\.cmd)?|pair\.(sh|ps1))$'
    $toks = @([regex]::Matches($cl, '"[^"]*"|\S+') | ForEach-Object { $_.Value.Trim('"') })
    if (-not $toks.Count) { return $false }
    if ($toks[0] -match $name) { return $true }
    $leaf = Split-Path -Leaf $toks[0]
    if ($leaf -notmatch '^((ba|z|da|k)?sh|pwsh|powershell)(\.exe)?$') { return $false }
    $sh = $leaf -match '^(ba|z|da|k)?sh(\.exe)?$'
    for ($i = 1; $i -lt $toks.Count; $i++) {
        $t = $toks[$i]
        if (-not $t.StartsWith('-')) { return $t -match $name }
        if ($t -in '-c', '-Command', '-EncodedCommand' -or ($sh -and $t -cmatch '^-[a-zA-Z]*c[a-zA-Z]*$')) { return $false }
        if ($t -in '-ExecutionPolicy', '-WindowStyle') { $i++ }
    }
    $false
}
# The process that started this advertiser: the nearest ancestor that isn't agent-bridge itself (the agent's shell, not
# the wrapper in between, which may outlive it); 0 when there's none to follow
function Get-AdvStarter {
    $p = $PID
    for ($i = 0; $i -lt 12; $i++) {
        if ($IsWindows) {
            $me = Get-CimInstance Win32_Process -Filter "ProcessId = $p" -ErrorAction SilentlyContinue
            $p = if ($me) { [int]$me.ParentProcessId } else { 0 }
            $cl = if ($p) { [string](Get-CimInstance Win32_Process -Filter "ProcessId = $p" -ErrorAction SilentlyContinue).CommandLine } else { '' }
        } else {
            $p = [int]("$(& ps -o ppid= -p $p 2>$null)".Trim() -replace '\D', '0')
            $cl = if ($p -gt 1) { "$(& ps -o command= -p $p 2>$null)" } else { '' }
        }
        if ($p -le 1) { return 0 }
        if (-not (Test-AbSelfCmd $cl)) { return $p }
    }
    0
}
function Invoke-Advertise([string[]]$A) {
    switch ($A[0]) {
        '--run' {
            # Who it lives for. Run at logon (the Startup entry) it stays up; started from an agent session or a test it
            # goes when that does (--keep: it stays), and any copy goes once its script is deleted (a temp folder, a
            # scratchpad): no advertiser outlives what started it, announcing for days
            $follow = 0
            if ($A[1] -ne '--keep') {
                if ($env:AGENT_BRIDGE_ADVERTISE_PARENT) { $follow = [int]$env:AGENT_BRIDGE_ADVERTISE_PARENT }
                elseif ("$env:CLAUDECODE$env:CODEX_SANDBOX$env:GEMINI_CLI") { $follow = Get-AdvStarter }
            }
            $hk = '-'; if ($k = Get-HostKey) { $hk = $k }
            $h = $null; $last = ''; $tick = 0; $tried = @{}
            # Fleet joins: with a fleet key and "fleet": {"accept": true}, answer a member's `pair --fleet` aimed at this machine
            $fk = Get-FleetHex; $fl = ''; $w = $null
            if ($fk -and $Cfg.fleet -and $Cfg.fleet.accept -eq $true -and $hk -ne '-') { $fl = Get-FleetId $fk; $w = Start-Watch $PT (Join-Path ([IO.Path]::GetTempPath()) "ab-adv-$PID"); Write-FleetLog "advertise: accepting fleet joins ($fl)" }
            try {
                while ($true) {   # re-announce when the addresses change, or the announcer stopped
                    if (($follow -and -not (Get-Process -Id $follow -ErrorAction SilentlyContinue)) -or -not (Test-Path -LiteralPath $PSCommandPath)) {
                        Write-FleetLog 'advertise: stopped (what started it is gone, or its script is)'; break
                    }
                    if ($tick % 30 -eq 0) {
                        # "fleet accept off" reaches a running advertiser here (turning it on takes a restart of advertise)
                        $c = Read-Cfg
                        if ($fl -and -not ($c.fleet -and $c.fleet.accept -eq $true)) { $fl = ''; $last = ''; Stop-Watch $w; $w = $null; Write-FleetLog 'advertise: fleet accept is off now: no more joins' }
                        $ips = Get-MyIPs
                        if ($ips -ne $last -or ($h -and $h.Proc -and $h.Proc.HasExited)) {
                            Stop-Publish $h; $h = $null; $last = $ips
                            if ($ips) { $h = Start-Publish $Self $AT (@('v=1', "name=$Self", "os=$MyOs", "host=$MyHost", "ip=$ips", "hk=$hk") + @(if ($fl) { "fl=$fl", 'acc=1' })) }
                        }
                    }
                    if ($w) {
                        foreach ($r in @((Get-Seen $w).Values)) {
                            $n = $r.Inst
                            if ($n -match '_' -or -not (Test-Name $n) -or $n -eq $Self -or $r.Txt.fl -ne $fl -or $r.Txt.want -ne $Self) { continue }
                            $c = Read-Cfg
                            if (-not ($c.fleet -and $c.fleet.accept -eq $true)) { Write-FleetLog "advertise: $n asks to join, but fleet accept is off now: refused"; break }
                            if ($c.peers -and $c.peers.Contains($n)) { continue }
                            if (Test-WorkerAlive) { continue }
                            # One try per machine every 10 minutes: a stale or forged join request can't keep this loop busy
                            if ($tried.ContainsKey($n) -and ([DateTime]::UtcNow - $tried[$n]).TotalMinutes -lt 10) { continue }
                            $tried[$n] = [DateTime]::UtcNow
                            Write-FleetLog "advertise: $n asks to join (fleet $fl)"
                            $env:AGENT_BRIDGE_UNATTENDED = '1'
                            $out = & $Pwsh -NoProfile -File $PSCommandPath pair $n --fleet-only --timeout 120 2>&1 | Out-String
                            $env:AGENT_BRIDGE_UNATTENDED = $null
                            [IO.File]::AppendAllText($FleetLog, $out)
                            Write-FleetLog "advertise: $(if ($LASTEXITCODE -eq 0) { "paired with $n" } else { "pairing with $n failed" })"
                        }
                    }
                    # The browser's record only grows: start it afresh every 10 minutes (it drops what's gone)
                    if ($w -and $tick % 300 -eq 299) { Stop-Watch $w; $w = Start-Watch $PT (Join-Path ([IO.Path]::GetTempPath()) "ab-adv-$PID") }
                    Start-Sleep 2; $tick++
                }
            } finally { Stop-Publish $h; Stop-Watch $w }
        }
        '--install' {
            if (-not $IsWindows) { Stop-Usage 'on macOS and Linux, advertise --install is in bin/agent-bridge (bash)' }
            # A copy of the plugin's scripts, so a plugin update (which moves its folder) doesn't break the running agent
            Remove-Item -LiteralPath $AdvDir -Recurse -Force -ErrorAction SilentlyContinue
            New-Item -ItemType Directory -Force $AdvDir | Out-Null
            foreach ($d in 'bin', 'lib', 'setup') { Copy-Item -Recurse -Force (Join-Path $Root $d) $AdvDir }
            $cmd = "@echo off`r`nstart `"`" /min `"$Pwsh`" -NoProfile -WindowStyle Hidden -File `"$(Join-Path $AdvDir 'lib/pair/pair.ps1')`" advertise --run`r`n"
            [IO.File]::WriteAllText($AdvStartup, $cmd)
            Get-AdvProcs | ForEach-Object { Stop-Process -Id $_.ProcessId -ErrorAction SilentlyContinue }
            # --keep: started from this command (maybe in an agent session), it's the logon one until the next logon
            Start-Process -FilePath $Pwsh -ArgumentList (ConvertTo-ArgList @('-NoProfile', '-WindowStyle', 'Hidden', '-File', (Join-Path $AdvDir 'lib/pair/pair.ps1'), 'advertise', '--run', '--keep')) -WindowStyle Hidden | Out-Null
            Out-Line "Advertising $Self on the LAN from now on (and at every logon: $AdvStartup). Stop: agent-bridge advertise --uninstall"
            Out-Line "What it announces: name=$Self os=$MyOs host=$MyHost, this machine's addresses and SSH host key (public). No project, path or user name."
        }
        '--uninstall' {
            if ($AdvStartup) { Remove-Item -LiteralPath $AdvStartup -ErrorAction SilentlyContinue }
            Get-AdvProcs | ForEach-Object { Stop-Process -Id $_.ProcessId -ErrorAction SilentlyContinue }
            Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like '*mdns.ps1*-Announce*_agent-bridge._tcp*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -ErrorAction SilentlyContinue }
            Remove-Item -LiteralPath $AdvDir -Recurse -Force -ErrorAction SilentlyContinue
            Out-Line 'No longer advertising.'
        }
        { $_ -in '--status', $null, '' } { if (@(Get-AdvProcs).Count) { Out-Line 'advertising: on' } else { Out-Line 'advertising: off (agent-bridge advertise --install)' } }
        default { Stop-Usage 'advertise --install | --uninstall | --status | --run' }
    }
}

$cmd = if ($args.Count) { [string]$args[0] } else { '' }
$rest = @(if ($args.Count -gt 1) { $args[1..($args.Count - 1)] | ForEach-Object { [string]$_ } })
switch ($cmd) {
    'discover' { Invoke-Discover $rest }
    'pair' { Invoke-Pair $rest }
    'unpair' { Invoke-Unpair $rest }
    'advertise' { Invoke-Advertise $rest }
    'fleet' { Invoke-Fleet $rest }
    'lookup' { Invoke-Lookup ([string]$rest[0]) ([string]$rest[1]) }
    '_wide_net' { Out-Line (Get-WideNet $rest[0] $rest[0]) }   # (for the tests: the whole network offered for a peer at these addresses)
    '_crypto' { switch ($rest[0]) { 'commit' { Out-Line (Get-Commit $rest[1]) } 'code' { Out-Line (Get-Code $rest[1] $rest[2]) } 'mac' { Out-Line (Get-Mac $rest[1] $rest[2] $rest[3] $rest[4]) } default { Stop-Usage '_crypto commit <side> | code <a> <b> | mac <key> <signer> <a> <b>' } } }
    default { Stop-Usage 'pair.ps1: discover | pair | unpair | advertise' }
}
exit $(if ($script:ExitCode) { $script:ExitCode } else { 0 })
