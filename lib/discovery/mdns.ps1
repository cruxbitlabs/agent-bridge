# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs

<#
.SYNOPSIS
  agent-bridge: a small mDNS / DNS-SD responder and browser in PowerShell 7 (RFC 6762, 6763), for Windows, which has
  no dns-sd tool, and for any machine with pwsh but no native one.

.DESCRIPTION
  -Announce advertises one service instance (PTR, SRV, TXT and the host's A records): it announces it at once, again
  after 1 and 3 seconds, then every -Interval seconds, answers queries for it when the firewall lets them in, and
  sends a goodbye (TTL 0) when it stops (-Seconds, or Ctrl+C).

  -Browse prints one line per instance of -Type when it first appears or its record changes:
      <instance> TAB <host> TAB <port> TAB <txt strings, space-separated>
  It asks with legacy unicast queries from a port of its own (answers come back as unicast, which a host firewall
  lets through as replies) and, when it can bind port 5353, listens to the multicast traffic as well.

  -Parse <file> decodes one packet (hex in the file) the way -Browse would and prints its lines (for the tests).

  Nothing here opens a listening TCP port. The records carry only what the caller passes.

.EXAMPLE
  pwsh -File mdns.ps1 -Announce -Instance laptop -Type _agent-bridge._tcp -Port 22 -Txt 'v=1|name=laptop|ip=192.0.2.10,192.0.2.11'
  (-Txt: the TXT entries separated by |, which no entry may contain; values can hold commas)
.EXAMPLE
  pwsh -File mdns.ps1 -Browse -Type _agent-bridge._tcp -Seconds 4
#>
param(
    [switch]$Browse,
    [switch]$Announce,
    [string]$Type = '_agent-bridge._tcp',
    [string]$Instance = '',
    [int]$Port = 22,
    [string]$Txt = '',
    [string]$HostName = '',
    [int]$Seconds = 0,
    [int]$Interval = 4,
    [int]$Parent = 0,   # stop when this process is gone (so a killed agent-bridge leaves no announcer or browser behind)
    [string]$Parse = ''
)
$ErrorActionPreference = 'Stop'
$MdnsIP = [Net.IPAddress]::Parse('224.0.0.251')
$MdnsEP = [Net.IPEndPoint]::new($MdnsIP, 5353)
# The LAN's interfaces, by one address each: mDNS joins the group and speaks on each of them, never on the route
# Windows would pick (a VPN or WSL adapter often has the lowest metric), and each one's A record holds its own address
. (Join-Path $PSScriptRoot 'lan.ps1')
$LanAddrs = @(Get-LanAddrs | ForEach-Object { $_.Addr })

function Get-Labels([string]$Name) { @($Name.TrimEnd('.') -split '\.' | Where-Object { $_ -ne '' }) }
function Add-Name([Collections.Generic.List[byte]]$Buf, [string[]]$Labels) {
    foreach ($l in $Labels) {
        $b = [Text.Encoding]::UTF8.GetBytes($l)
        if ($b.Length -gt 63) { throw "DNS label too long: $l" }
        $Buf.Add([byte]$b.Length); $Buf.AddRange($b)
    }
    $Buf.Add(0)
}
function Add-U16([Collections.Generic.List[byte]]$Buf, [int]$v) { $Buf.Add([byte](($v -shr 8) -band 0xff)); $Buf.Add([byte]($v -band 0xff)) }
function Add-U32([Collections.Generic.List[byte]]$Buf, [long]$v) { foreach ($s in 24, 16, 8, 0) { $Buf.Add([byte](($v -shr $s) -band 0xff)) } }
function Add-Record([Collections.Generic.List[byte]]$Buf, [string[]]$Name, [int]$RType, [int]$Class, [int]$Ttl, [byte[]]$RData) {
    Add-Name $Buf $Name; Add-U16 $Buf $RType; Add-U16 $Buf $Class; Add-U32 $Buf $Ttl; Add-U16 $Buf $RData.Length; $Buf.AddRange($RData)
}
function Get-NameBytes([string[]]$Labels) { $b = [Collections.Generic.List[byte]]::new(); Add-Name $b $Labels; $b.ToArray() }

# Read a (possibly compressed) name at $Off; returns @(labels, offset after the name)
function Read-Name([byte[]]$P, [int]$Off) {
    $labels = [Collections.Generic.List[string]]::new(); $end = -1; $jumps = 0
    while ($true) {
        if ($Off -ge $P.Length) { throw 'truncated name' }
        $len = $P[$Off]
        if (($len -band 0xC0) -eq 0xC0) {
            if ($Off + 1 -ge $P.Length) { throw 'truncated pointer' }
            if ($end -lt 0) { $end = $Off + 2 }
            $Off = (($len -band 0x3F) -shl 8) -bor $P[$Off + 1]
            if (++$jumps -gt 32) { throw 'pointer loop' }
            continue
        }
        if ($len -eq 0) { $Off++; break }
        if ($Off + 1 + $len -gt $P.Length) { throw 'truncated label' }
        $labels.Add([Text.Encoding]::UTF8.GetString($P, $Off + 1, $len)); $Off += 1 + $len
    }
    if ($end -lt 0) { $end = $Off }
    return @($labels.ToArray(), $end)   # two outputs: the labels (one string[]) and the offset
}
function Read-U16([byte[]]$P, [int]$Off) { ([int]$P[$Off] -shl 8) -bor $P[$Off + 1] }

# Parse a packet: @{ Id; Response; Questions = @(@{Name; Type}); Records = @(@{Name; Type; Ttl; Data...}) }
function Read-Packet([byte[]]$P) {
    if ($P.Length -lt 12) { throw 'short packet' }
    $r = @{ Id = (Read-U16 $P 0); Response = (($P[2] -band 0x80) -ne 0); Questions = @(); Records = @() }
    $qd = Read-U16 $P 4; $n = (Read-U16 $P 6) + (Read-U16 $P 8) + (Read-U16 $P 10)
    $off = 12
    for ($i = 0; $i -lt $qd; $i++) {
        $nm, $off = Read-Name $P $off
        $r.Questions += @{ Name = ($nm -join '.'); Type = (Read-U16 $P $off); Unicast = (($P[$off + 2] -band 0x80) -ne 0) }
        $off += 4
    }
    for ($i = 0; $i -lt $n; $i++) {
        $nm, $off = Read-Name $P $off
        if ($off + 10 -gt $P.Length) { throw 'truncated record' }
        $t = Read-U16 $P $off; $ttl = ([long](Read-U16 $P ($off + 4)) -shl 16) -bor (Read-U16 $P ($off + 6)); $len = Read-U16 $P ($off + 8)
        $d = $off + 10; $off = $d + $len
        if ($off -gt $P.Length) { throw 'truncated rdata' }
        $rec = @{ Name = ($nm -join '.'); Labels = $nm; Type = $t; Ttl = $ttl }
        switch ($t) {
            12 { $rec.Target = ((Read-Name $P $d)[0]); }
            33 { $rec.Port = Read-U16 $P ($d + 4); $rec.Host = ((Read-Name $P ($d + 6))[0] -join '.') }
            16 { $s = @(); $o = $d; while ($o -lt $d + $len) { $l = $P[$o]; if ($o + 1 + $l -gt $d + $len) { break }; if ($l) { $s += [Text.Encoding]::UTF8.GetString($P, $o + 1, $l) }; $o += 1 + $l }; $rec.Strings = $s }
            1 { if ($len -eq 4) { $rec.Address = "$($P[$d]).$($P[$d + 1]).$($P[$d + 2]).$($P[$d + 3])" } }
        }
        $r.Records += $rec
    }
    $r
}

function New-Socket([int]$BindPort) {
    $s = [Net.Sockets.UdpClient]::new([Net.Sockets.AddressFamily]::InterNetwork)
    if ($BindPort) {
        $s.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::Socket, [Net.Sockets.SocketOptionName]::ReuseAddress, $true)
        try { $s.ExclusiveAddressUse = $false } catch { }
    }
    $s.Client.Bind([Net.IPEndPoint]::new([Net.IPAddress]::Any, $BindPort))
    if ($BindPort) {
        $joined = 0
        foreach ($a in $LanAddrs) { try { $s.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::IP, [Net.Sockets.SocketOptionName]::AddMembership, [Net.Sockets.MulticastOption]::new($MdnsIP, [Net.IPAddress]::Parse($a))); $joined++ } catch { } }
        if (-not $joined) { $s.JoinMulticastGroup($MdnsIP) }
        $s.MulticastLoopback = $true
    }
    # Windows reports an ICMP "port unreachable" for an earlier unicast reply as a reset on the next Receive: turn that off
    if ($IsWindows) { try { [void]$s.Client.IOControl(-1744830452, [byte[]](0, 0, 0, 0), $null) } catch { } }   # SIO_UDP_CONNRESET
    $s.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::IP, [Net.Sockets.SocketOptionName]::MulticastTimeToLive, 255)
    $s
}
# Send to the group on each LAN interface: & $Make <that interface's address> makes the packet (no LAN interface: once,
# the way the system routes it, with every address)
function Send-Each($Sock, [scriptblock]$Make) {
    if (-not $LanAddrs.Count) { $sePkt = & $Make ''; [void]$Sock.Send($sePkt, $sePkt.Length, $MdnsEP); return }
    foreach ($a in $LanAddrs) {
        try {
            $Sock.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::IP, [Net.Sockets.SocketOptionName]::MulticastInterface, [BitConverter]::ToInt32([Net.IPAddress]::Parse($a).GetAddressBytes(), 0))
            $sePkt = & $Make $a; [void]$Sock.Send($sePkt, $sePkt.Length, $MdnsEP)
        } catch { }
    }
}
function Get-MyIPv4 {
    @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object {
            $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' } | ForEach-Object {
            $_.GetIPProperties().UnicastAddresses } | Where-Object {
            $_.Address.AddressFamily -eq 'InterNetwork' -and -not $_.Address.ToString().StartsWith('169.254.') -and -not $_.Address.ToString().StartsWith('127.') } |
        ForEach-Object { $_.Address.ToString() } | Select-Object -Unique)
}
function Test-SameNet([Net.IPAddress]$A) {   # an address on one of this machine's IPv4 networks
    foreach ($u in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | ForEach-Object { $_.GetIPProperties().UnicastAddresses } | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' }) {
        $m = [BitConverter]::ToUInt32($u.IPv4Mask.GetAddressBytes(), 0)
        if (([BitConverter]::ToUInt32($u.Address.GetAddressBytes(), 0) -band $m) -eq ([BitConverter]::ToUInt32($A.GetAddressBytes(), 0) -band $m)) { return $true }
    }
    $false
}
function Get-DefaultHost {
    $h = [Net.Dns]::GetHostName()
    if ($h -match '\.local\.?$') { return $h.TrimEnd('.') }
    ($h -split '\.')[0] + '.local'
}

$typeLabels = Get-Labels "$Type.local"
$typeName = ($typeLabels -join '.').ToLowerInvariant()
$deadline = if ($Seconds -gt 0) { [DateTime]::UtcNow.AddSeconds($Seconds) } else { [DateTime]::MaxValue }
$script:parentAt = [DateTime]::UtcNow
function Test-ParentGone {   # (checked every 2 seconds)
    if (-not $Parent -or [DateTime]::UtcNow -lt $script:parentAt) { return $false }
    $script:parentAt = [DateTime]::UtcNow.AddSeconds(2)
    -not (Get-Process -Id $Parent -ErrorAction SilentlyContinue)
}

if ($Announce) {
    if ($Instance -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$') { throw "an instance name is letters, digits, _ and - (has '$Instance')" }
    if (-not $HostName) { $HostName = Get-DefaultHost }
    $instLabels = @($Instance) + $typeLabels
    $instName = ($instLabels -join '.').ToLowerInvariant()
    $hostLabels = Get-Labels $HostName
    $hostName2 = ($hostLabels -join '.').ToLowerInvariant()
    $strings = @($Txt -split '\|' | Where-Object { $_ })
    $ttl = [Math]::Max(10, 2 * $Interval)

    function New-Answer([int]$Ttl, [int]$Id = 0, $Question = $null, [string[]]$Ips = @()) {
        $ips = @($Ips | Where-Object { $_ }); if (-not $ips) { $ips = if ($LanAddrs.Count) { $LanAddrs } else { Get-MyIPv4 } }
        $b = [Collections.Generic.List[byte]]::new()
        Add-U16 $b $Id; Add-U16 $b 0x8400; Add-U16 $b $(if ($Question) { 1 } else { 0 }); Add-U16 $b (3 + $ips.Count); Add-U16 $b 0; Add-U16 $b 0
        if ($Question) { Add-Name $b (Get-Labels $Question.Name); Add-U16 $b $Question.Type; Add-U16 $b 1 }
        Add-Record $b $typeLabels 12 1 $Ttl (Get-NameBytes $instLabels)
        $srv = [Collections.Generic.List[byte]]::new(); Add-U16 $srv 0; Add-U16 $srv 0; Add-U16 $srv $Port; Add-Name $srv $hostLabels
        $cls = if ($Id) { 1 } else { 0x8001 }   # cache-flush only in multicast answers
        Add-Record $b $instLabels 33 $cls $Ttl $srv.ToArray()
        $t = [Collections.Generic.List[byte]]::new()
        foreach ($s in $strings) { $x = [Text.Encoding]::UTF8.GetBytes($s); if ($x.Length -gt 255) { throw "TXT entry too long: $s" }; $t.Add([byte]$x.Length); $t.AddRange($x) }
        if (-not $strings) { $t.Add(0) }
        Add-Record $b $instLabels 16 $cls $Ttl $t.ToArray()
        foreach ($ip in $ips) { Add-Record $b $hostLabels 1 $cls ([Math]::Min($Ttl, 120)) ([Net.IPAddress]::Parse($ip).GetAddressBytes()) }
        $b.ToArray()
    }

    $mc = $null
    try { $mc = New-Socket 5353 } catch { $mc = $null }
    $out = if ($mc) { $mc } else { New-Socket 0 }
    $send = { param([byte[]]$pkt, $ep) [void]$out.Send($pkt, $pkt.Length, $ep) }
    $start = [DateTime]::UtcNow; $sent = 0; $next = $start
    try {
        while ([DateTime]::UtcNow -lt $deadline -and -not (Test-ParentGone)) {
            $now = [DateTime]::UtcNow
            if ($now -ge $next) {
                Send-Each $out { param($a) New-Answer $ttl -Ips $a }
                $sent++
                $next = if ($sent -eq 1) { $now.AddSeconds(1) } elseif ($sent -eq 2) { $now.AddSeconds(2) } else { $now.AddSeconds($Interval) }
            }
            if ($mc -and $mc.Client.Poll(250000, [Net.Sockets.SelectMode]::SelectRead)) {
                $ep = $null; $pkt = try { $mc.Receive([ref]$ep) } catch { continue }
                try { $q = Read-Packet $pkt } catch { continue }
                if ($q.Response) { continue }
                foreach ($qq in $q.Questions) {
                    $n = $qq.Name.ToLowerInvariant()
                    $hit = ($n -eq $typeName -and $qq.Type -in 12, 255) -or ($n -eq $instName -and $qq.Type -in 16, 33, 255) -or
                        ($n -eq $hostName2 -and $qq.Type -in 1, 255) -or ($n -eq '_services._dns-sd._udp.local' -and $qq.Type -in 12, 255)
                    if (-not $hit) { continue }
                    if ($ep.Port -ne 5353) {   # legacy unicast: answer only queriers on this machine's own networks
                        if (-not (Test-SameNet $ep.Address)) { break }
                        & $send (New-Answer ([Math]::Min($ttl, 10)) $q.Id $qq) $ep
                    }
                    else { Send-Each $out { param($a) New-Answer $ttl -Ips $a } }
                    break
                }
            } elseif (-not $mc) { Start-Sleep -Milliseconds 250 }
        }
    } finally {
        try { Send-Each $out { param($a) New-Answer 0 -Ips $a } } catch { }   # goodbye
        $out.Dispose(); if ($mc -and $mc -ne $out) { $mc.Dispose() }
    }
    exit 0
}

$known = @{}      # instance (lower) -> @{ Inst; Host; Port; Txt }
$printed = @{}
function Use-Packet([byte[]]$Pkt) {
    try { $r = Read-Packet $Pkt } catch { if ($env:AGENT_BRIDGE_MDNS_DEBUG) { [Console]::Error.WriteLine("mdns: unparsable packet ($($Pkt.Length) bytes): $_ $([Convert]::ToHexString($Pkt))") }; return }
    if ($env:AGENT_BRIDGE_MDNS_DEBUG) { [Console]::Error.WriteLine("mdns: response=$($r.Response) $(($r.Records | ForEach-Object { "$($_.Name)/$($_.Type)" }) -join ' ')") }
    if (-not $r.Response) { return }
    foreach ($rec in $r.Records) {
        if ($rec.Type -eq 12 -and $rec.Name.ToLowerInvariant() -eq $typeName -and $rec.Target.Count -gt $typeLabels.Count) {
            $inst = $rec.Target[0]
            if ($rec.Ttl -eq 0) { $known.Remove($inst.ToLowerInvariant()); continue }
            if (-not $known.ContainsKey($inst.ToLowerInvariant())) { $known[$inst.ToLowerInvariant()] = @{ Inst = $inst } }
        }
    }
    foreach ($rec in $r.Records) {
        $labels = $rec.Labels
        if ($labels.Count -ne $typeLabels.Count + 1) { continue }
        if ((($labels[1..($labels.Count - 1)]) -join '.').ToLowerInvariant() -ne $typeName) { continue }
        $k = $labels[0].ToLowerInvariant()
        if (-not $known.ContainsKey($k)) { $known[$k] = @{ Inst = $labels[0] } }
        if ($rec.Type -eq 33) { $known[$k].Host = $rec.Host; $known[$k].Port = $rec.Port }
        if ($rec.Type -eq 16) { $known[$k].Txt = ($rec.Strings -join ' ') }
    }
}
function Write-Known {
    foreach ($e in @($known.Values)) {
        if (-not $e.Host -or $null -eq $e.Txt) { continue }
        $line = "$($e.Inst)`t$($e.Host)`t$($e.Port)`t$($e.Txt)"
        if ($printed[$e.Inst] -ne $line) { $printed[$e.Inst] = $line; [Console]::Out.WriteLine($line); [Console]::Out.Flush() }
    }
}

if ($Parse) {
    Use-Packet ([Convert]::FromHexString(([IO.File]::ReadAllText($Parse)).Trim()))
    Write-Known
    exit 0
}

if ($Browse) {
    $uc = New-Socket 0
    $mc = $null
    try { $mc = New-Socket 5353 } catch { $mc = $null }
    $rnd = [Random]::new()
    function Send-Query([string[]]$Labels, [int]$QType) {
        $b = [Collections.Generic.List[byte]]::new()
        Add-U16 $b ($rnd.Next(1, 65535)); Add-U16 $b 0; Add-U16 $b 1; Add-U16 $b 0; Add-U16 $b 0; Add-U16 $b 0
        Add-Name $b $Labels; Add-U16 $b $QType; Add-U16 $b 1
        $p = $b.ToArray()
        $one = { param($a) $p }.GetNewClosure()
        Send-Each $uc $one                   # legacy unicast: answers come to $uc
        if ($mc) { Send-Each $mc $one }      # a full mDNS query: answers are multicast
    }
    $next = [DateTime]::UtcNow; $asked = 0
    try {
        while ([DateTime]::UtcNow -lt $deadline -and -not (Test-ParentGone)) {
            if ([DateTime]::UtcNow -ge $next) {
                Send-Query $typeLabels 12
                foreach ($e in @($known.Values)) { if (-not $e.Host -or $null -eq $e.Txt) { Send-Query (@($e.Inst) + $typeLabels) 255 } }
                $asked++; $next = [DateTime]::UtcNow.AddSeconds($(if ($asked -lt 4) { 1 } else { 2 }))
            }
            $socks = [Collections.Generic.List[Net.Sockets.Socket]]::new(); $socks.Add($uc.Client); if ($mc) { $socks.Add($mc.Client) }
            [Net.Sockets.Socket]::Select($socks, $null, $null, 250000)
            foreach ($s in $socks) {
                $c = if ($s -eq $uc.Client) { $uc } else { $mc }
                $ep = $null; try { Use-Packet ($c.Receive([ref]$ep)) } catch { }
            }
            Write-Known
        }
    } finally { $uc.Dispose(); if ($mc) { $mc.Dispose() } }
    exit 0
}

throw 'mdns.ps1 -Announce, -Browse or -Parse (Get-Help for the details)'
