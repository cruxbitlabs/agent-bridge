# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
#Requires -Version 7.4

<#
.SYNOPSIS
  Lets the agent-bridge client on another machine reach this Windows machine over SSH. Run it in PowerShell as
  Administrator here. Safe to run again (for example with new source addresses).

.DESCRIPTION
  Installs OpenSSH Server and hardens it: key only, only the users it let in (this one, and those of earlier runs), no
  forwarding or tunnels of any kind; the old sshd_config is kept until sshd -t accepts the new one. It allows
  the other machine's one public key, usable only from the given source addresses (from="..."), and a firewall rule
  for the SSH port from those addresses only (the installer's any-address rule is turned off). PowerShell 7 becomes
  the SSH shell. At the end it prints the user, this machine's addresses and the host key fingerprint, which the owner
  checks before the other machine pins it.

  Run again with new -SourceIPs, it replaces the key's line (an old from= is never kept) and the firewall rule's
  addresses. Nothing else here is changed. With -Add, the firewall rule keeps the addresses it already has and adds
  these (agent-bridge pair uses it, one peer and one key at a time); a key tagged "agent-bridge <peer> to <this>"
  replaces that peer's earlier line, whatever its key.

  Without -SourceIPs (and -PubKey) it only sets up and hardens the server and lets nobody in yet: what
  agent-bridge pair needs before it starts (the host key). A failed run on a machine that had no SSH server leaves
  that server stopped.

  It needs PowerShell 7.4 or later (pwsh), not Windows PowerShell 5.1.

  -SourceIPs takes addresses (192.0.2.10) or networks (192.0.2.0/24): a network lets a client that moves between
  Wi-Fi, a cable and new DHCP leases keep working. Which addresses to allow is the owner's decision, never an agent's.

  To undo: Disable-NetFirewallRule -Name agent-bridge-ssh (or Remove-NetFirewallRule), remove the key's line from the
  authorized_keys file it names, and remove the "agent-bridge" block at the top of sshd_config; or stop sshd.

.EXAMPLE
  pwsh -ExecutionPolicy Bypass -File .\enable-ssh-windows.ps1 -SourceIPs 192.0.2.10,192.0.2.11 -PubKey 'ssh-ed25519 AAAA... agent-bridge'
.EXAMPLE
  pwsh -ExecutionPolicy Bypass -File .\enable-ssh-windows.ps1 -SourceIPs 192.0.2.0/24 -PubKey 'ssh-ed25519 AAAA... agent-bridge'
.EXAMPLE
  pwsh -ExecutionPolicy Bypass -File .\enable-ssh-windows.ps1     # the server only, before agent-bridge pair
#>
param(
    [string[]]$SourceIPs = @(),
    [ValidatePattern('^((ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa) [A-Za-z0-9+/=]+( .*)?)?$')][string]$PubKey = '',
    [string]$User = $env:USERNAME,
    [int]$Port = 22,
    [switch]$Add,
    [ValidatePattern('^(agent-bridge [a-z0-9-]+ to [a-z0-9-]+)?$')][string]$Remove = '',
    # A messages-only key (agent-bridge pair --messages-only): the command its line runs, whatever the other side asks
    # for. Only the one agent-bridge pair builds is taken: this machine's own serve.ps1, through the folder that
    # install-cli keeps in current.txt.
    [ValidatePattern('^(& \(\(Get-Content -LiteralPath ''[^''"`$;|&<>]+\\agent-bridge\\current\.txt'' -TotalCount 1\)\.Trim\(\) \+ ''\\lib\\peer\\serve\.ps1''\) --peer [a-z0-9][a-z0-9-]{0,30}; exit \$LASTEXITCODE)?$')][string]$Command = '',
    # -Limit 'agent-bridge <peer> to <this>' (agent-bridge pair <peer> --limit): that peer's key lines get -Command
    # (messages only), or lose their command (with no -Command: a full key again). Nothing else changes.
    [ValidatePattern('^(agent-bridge [a-z0-9-]+ to [a-z0-9-]+)?$')][string]$Limit = '',
    [string]$Log = ''   # agent-bridge pair passes one: an elevated window closes, so its output would be lost
)
$ErrorActionPreference = 'Stop'
if ($Log) { try { Start-Transcript -LiteralPath $Log -Force | Out-Null } catch { } }
trap { if ($Log) { "FAILED: $($_.Exception.Message)" | Out-Host; try { Stop-Transcript | Out-Null } catch { } }; break }
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this in an elevated PowerShell (Run as administrator).' }

# Where sshd reads $User's keys: ProgramData for an administrator (Windows' default sshd_config, "Match Group
# administrators"), else the user's profile. By SID: a name may differ from its profile folder (Microsoft accounts) or
# be translated, and an administrator elevated with another's credentials runs this as someone else.
$userSid = try { ([Security.Principal.NTAccount]::new($User)).Translate([Security.Principal.SecurityIdentifier]).Value } catch { '' }
$isAdmin = ($userSid -and @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction SilentlyContinue | Where-Object { "$($_.SID)" -eq $userSid }).Count -gt 0) -or
    ($userSid -eq [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)   # (this elevated shell is that user's)
$adminKeys = "$env:ProgramData\ssh\administrators_authorized_keys"

# Starts sshd only if it isn't running, and checks that it runs. Start-Service on a running sshd can fail ("disabled or
# no enabled devices", seen with PowerShell 7.6 on Windows 11 26300), which stopped the script before the peer's key
# was written; sc.exe is the fallback when Start-Service fails on a stopped one.
function Start-Sshd {
    if ((Get-Service sshd).Status -eq 'Running') { return }
    try { Start-Service sshd } catch { & sc.exe start sshd | Out-Null }
    try { (Get-Service sshd).WaitForStatus('Running', [TimeSpan]::FromSeconds(15)) } catch { }
    if ((Get-Service sshd).Status -ne 'Running') { throw "sshd didn't start (Get-Service sshd says $((Get-Service sshd).Status)): see the System event log" }
}
function Restart-Sshd {
    if ((Get-Service sshd).Status -eq 'Running') {
        Stop-Service sshd
        try { (Get-Service sshd).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(15)) } catch { }
    }
    Start-Sshd
}
$userHome = if ($userSid) { (Get-CimInstance Win32_UserProfile -Filter "SID='$userSid'" -ErrorAction SilentlyContinue).LocalPath }
if (-not $userHome) { $userHome = $HOME }
$keys = if ($isAdmin) { $adminKeys } else { "$userHome\.ssh\authorized_keys" }
function Protect-AdminKeys { icacls $adminKeys /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null }   # (else sshd ignores it)
# An address list entry as the firewall keeps it ("192.0.2.0/255.255.255.0"), or as from= has it, as address/bits
function ConvertTo-Cidr([string]$e) {
    $a, $m = $e -split '/', 2
    if (-not $m) { return "$a/32" }
    if ($m -match '^\d+$') { return "$a/$m" }
    $bits = 0; foreach ($b in ([Net.IPAddress]::Parse($m)).GetAddressBytes()) { for ($i = 7; $i -ge 0; $i--) { if ($b -band (1 -shl $i)) { $bits++ } } }
    "$a/$bits"
}

# -Remove 'agent-bridge <peer> to <this>' (agent-bridge unpair): that peer's key lines go, from both key files, and the
# firewall rule keeps only the addresses other keys still use. Nothing else changes (sshd reads the files at each login).
if ($Remove) {
    $gone = @(); $kept = @()
    foreach ($kf in @($adminKeys, "$userHome\.ssh\authorized_keys") | Select-Object -Unique) {
        if (-not (Test-Path -LiteralPath $kf)) { continue }
        $lines = @(Get-Content -LiteralPath $kf)
        $out = @($lines | Where-Object { -not $_.EndsWith(" $Remove") })
        $kept += $out
        if ($out.Count -eq $lines.Count) { continue }
        $gone += @($lines | Where-Object { $_.EndsWith(" $Remove") })
        Set-Content -LiteralPath $kf -Value $out -Encoding ascii
        if ($kf -eq $adminKeys) { Protect-AdminKeys }
        Write-Host "KEY: removed the line tagged '$Remove' from $kf"
    }
    $fromOf = { param($l) if ($l -match '^from="([^"]*)"') { @($Matches[1] -split ',' | ForEach-Object { ConvertTo-Cidr $_ }) } }
    $used = @($kept | ForEach-Object { & $fromOf $_ })
    $drop = @($gone | ForEach-Object { & $fromOf $_ } | Where-Object { $_ -notin $used } | Select-Object -Unique)
    $rule = Get-NetFirewallRule -Name 'agent-bridge-ssh' -ErrorAction SilentlyContinue
    if ($rule -and $drop) {
        $rest = @(($rule | Get-NetFirewallAddressFilter).RemoteAddress | Where-Object { $_ -and $_ -ne 'Any' -and (ConvertTo-Cidr $_) -notin $drop })
        if ($rest) { Set-NetFirewallRule -Name 'agent-bridge-ssh' -RemoteAddress $rest; Write-Host "FIREWALL: port $Port from $($rest -join ', ')" }
        else { Disable-NetFirewallRule -Name 'agent-bridge-ssh'; Write-Host "FIREWALL: agent-bridge's rule admits nobody now (turned off)" }
    }
    if (-not $gone) { Write-Host "KEY: no line tagged '$Remove' here" }
    exit 0
}
if ($Limit) {
    $n = 0
    foreach ($kf in @($adminKeys, "$userHome\.ssh\authorized_keys") | Select-Object -Unique) {
        if (-not (Test-Path -LiteralPath $kf)) { continue }
        $changed = $false
        $out = @(foreach ($l in @(Get-Content -LiteralPath $kf)) {
            if ($l.EndsWith(" $Limit") -and $l -cmatch '\A(from="[^"]*"),(no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty)(,command="[^"]*")? (ssh-ed25519 [A-Za-z0-9+/=]+ .*)\z') {
                $changed = $true; $n++
                "$($Matches[1]),$($Matches[2])$(if ($Command) { ',command="' + $Command + '"' }) $($Matches[4])"
            } else { $l }
        })
        if (-not $changed) { continue }
        Set-Content -LiteralPath $kf -Value $out -Encoding ascii
        if ($kf -eq $adminKeys) { Protect-AdminKeys }
        Write-Host "KEY: the line tagged '$Limit' in $kf $(if ($Command) { 'runs only serve now (messages only)' } else { 'is a full one again' })"
    }
    if (-not $n) { throw "no line tagged '$Limit' that agent-bridge wrote: pair with that machine first" }
    exit 0
}
# "a,b" arrives as one string through pwsh -File (agent-bridge pair passes it so): split it
$SourceIPs = @($SourceIPs | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
foreach ($ip in $SourceIPs) {
    $a, $bits = $ip -split '/', 2
    $okBits = ($null -eq $bits) -or ($bits -match '^\d{1,3}$' -and [int]$bits -le $(if ($a -match ':') { 128 } else { 32 }))
    if (-not [Net.IPAddress]::TryParse($a, [ref]$null) -or -not $okBits -or ($a -match '^[\d.]+$' -and ($a -split '\.').Count -ne 4)) { throw "Not an IP address or network (address/prefix): $ip" }
}
if ($PubKey -and -not $SourceIPs) { throw 'A -PubKey needs -SourceIPs: the addresses it may be used from.' }
$keyBody = if ($PubKey) { ($PubKey -split ' ')[1] } else { '' }
$keyTag = if ($PubKey) { (($PubKey -split ' ', 3) + '')[2] } else { '' }   # "agent-bridge <peer> to <this machine>" from pairing

# 1. OpenSSH Server. On a machine that had none, the installer's firewall rule (any address) goes off before sshd
#    first starts with its default settings (passwords on), and a failure below stops it again.
$svc = Get-Service sshd -ErrorAction SilentlyContinue
# A service Windows has marked for deletion still runs, can't be started, and is gone once it stops: restarting it would
# take the SSH server away. Seen when a Windows OpenSSH.Server install waits for a reboot next to the OpenSSH MSI.
$svcKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\sshd'
if ($svc -and (Get-ItemProperty $svcKey -ErrorAction SilentlyContinue).DeleteFlag -eq 1) {
    $pending = @(Get-WindowsCapability -Online -Name 'OpenSSH.Server*' -ErrorAction SilentlyContinue | Where-Object State -ne 'Installed' | Where-Object State -ne 'NotPresent')
    throw ("Windows has marked the sshd service for deletion$(if ($pending) { " (OpenSSH.Server is $($pending[0].State): it finishes at the next reboot)" }), so nothing was changed: " +
        "restarting it would remove it. Restart Windows (or reinstall OpenSSH), check that 'Get-Service sshd' runs, then run this again.")
}
$fresh = -not $svc; $wasRunning = $svc -and $svc.Status -eq 'Running'; $startType = if ($svc) { $svc.StartType } else { 'Manual' }
if ($fresh) {   # (an installed server, from Windows' optional features or the MSI, is used as it is: no slow, online lookup)
    $cap = Get-WindowsCapability -Online | Where-Object Name -like 'OpenSSH.Server*'
    if ($cap.State -ne 'Installed') { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
    Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Disable-NetFirewallRule
}
try {
# Started at boot on a server this run installs (or one that was disabled); an existing one keeps the owner's choice
if ($fresh -or $startType -eq 'Disabled') { Set-Service sshd -StartupType Automatic }
Start-Sshd   # creates the default sshd_config on first start
# The host key's public half is public (every client sees it): let this machine's users read it, so pairing can
# announce it without an elevated shell. The private keys stay as the installer set them.
$hkPub = "$env:ProgramData\ssh\ssh_host_ed25519_key.pub"
if (Test-Path -LiteralPath $hkPub) { icacls $hkPub /grant '*S-1-5-11:R' | Out-Null }

# 2. Hardening. sshd uses the FIRST value it reads, so the block goes at the top; a re-run replaces it.
$cfg = "$env:ProgramData\ssh\sshd_config"
$begin = '# --- agent-bridge ---'; $end = '# --- end agent-bridge ---'
$text = Get-Content $cfg -Raw
# Users an earlier run let in stay in (another administrator's pairing must not be shut out by this one)
$users = @(@([regex]::Matches($text, "(?s)$([regex]::Escape($begin)).*?$([regex]::Escape($end))") | ForEach-Object {
        [regex]::Matches($_.Value, '(?m)^AllowUsers[ \t]+(.+)$') | ForEach-Object { $_.Groups[1].Value -split '\s+' } }) + $User |
    Where-Object { $_ } | Select-Object -Unique)
$text = [regex]::Replace($text, "(?s)$([regex]::Escape($begin)).*?$([regex]::Escape($end))\r?\n*", '')
$block = @"
$begin
Port $Port
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PubkeyAuthentication yes
AllowUsers $($users -join ' ')
AllowTcpForwarding no
AllowStreamLocalForwarding no
GatewayPorts no
PermitTunnel no
X11Forwarding no
AllowAgentForwarding no
MaxAuthTries 3
LoginGraceTime 30
ClientAliveInterval 15
ClientAliveCountMax 3
$end

"@
# A copy first; the new config goes live only if sshd accepts it, otherwise the copy comes back. The one from before
# agent-bridge ever changed it stays too (.agent-bridge-orig).
$backup = "$cfg.agent-bridge-prev"
if (-not (Test-Path -LiteralPath "$cfg.agent-bridge-orig")) { Copy-Item -LiteralPath $cfg -Destination "$cfg.agent-bridge-orig" }
Copy-Item -LiteralPath $cfg -Destination $backup -Force
Set-Content -Path $cfg -Value ($block + $text) -Encoding utf8NoBOM -NoNewline
# Checked by the sshd the service runs (a machine may have more than one OpenSSH: the first on PATH may be another)
$sshdExe = ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\sshd' -ErrorAction SilentlyContinue).ImagePath -replace '^"([^"]+)".*$', '$1')
if (-not $sshdExe -or -not (Test-Path -LiteralPath $sshdExe)) { $sshdExe = (Get-Command sshd -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
if (-not $sshdExe) { $sshdExe = "$env:WINDIR\System32\OpenSSH\sshd.exe" }
$check = & $sshdExe -t -f $cfg 2>&1
if ($LASTEXITCODE) {
    Copy-Item -LiteralPath $backup -Destination $cfg -Force
    throw "sshd rejected the new configuration, so the previous one is back: $($check -join ' ')"
}

# 3. The key, usable only from the source addresses and without forwarding. An existing line for the same key is
#    replaced, so a re-run never leaves an old from= behind.
if ($PubKey) {
$opts = 'from="' + ($SourceIPs -join ',') + '",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty'
if ($Command) { $opts += ',command="' + $Command + '"' }
$line = "$opts $PubKey"
if (-not $isAdmin) { New-Item -ItemType Directory -Force "$userHome\.ssh" | Out-Null }   # ($keys: above)
$existing = @(if (Test-Path $keys) { Get-Content $keys } else { @() })
if ($keyTag -cmatch '^agent-bridge [a-z0-9-]+ to [a-z0-9-]+$') {
    # From pairing: that peer's earlier line goes (a reinstalled peer has a new key), and an agent-bridge line for this
    # key under another name; a line for the same key that agent-bridge didn't write (the owner's own) stays as it is
    $kept = @($existing | Where-Object { $_ -and -not $_.EndsWith(" $keyTag") -and -not ($_.Contains($keyBody) -and $_ -cmatch ' agent-bridge [a-z0-9-]+ to [a-z0-9-]+$') })
} else { $kept = @($existing | Where-Object { $_ -and $_ -notmatch [regex]::Escape($keyBody) }) }
$replaced = $existing.Count - $kept.Count - @($existing | Where-Object { -not $_ }).Count
Set-Content -Path $keys -Value (@($kept) + $line) -Encoding ascii
# By SID: the group names are translated on non-English Windows
if ($isAdmin) {
    icacls $keys /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
    if (@($kept | Where-Object { $_ -notmatch '^\s*#' }).Count) { Write-Warning "$keys is shared by every administrator on this machine: each key in it can log in as each administrator in AllowUsers ($($users -join ', '))." }
}
}

# 4. Firewall: the SSH port from the source addresses only. The installer's own rule allows any address: turn it off.
#    The rule is changed in place, so no moment passes without it (or with it admitting more).
$instOn = [string](Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue).Enabled -eq 'True'
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Disable-NetFirewallRule
$remote = @($SourceIPs)
$old = Get-NetFirewallRule -Name 'agent-bridge-ssh' -ErrorAction SilentlyContinue
if ($old -and ($Add -or -not $SourceIPs)) {   # keep the addresses it already admits
    $had = @(($old | Get-NetFirewallAddressFilter).RemoteAddress | Where-Object { $_ -and $_ -ne 'Any' })
    $remote = @($had + $SourceIPs | Select-Object -Unique)
}
if ($old -and $remote) {
    Set-NetFirewallRule -Name 'agent-bridge-ssh' -Direction Inbound -Protocol TCP -LocalPort $Port -RemoteAddress $remote -Action Allow -Profile Private, Domain -Enabled True
} elseif ($remote) {
    New-NetFirewallRule -Name 'agent-bridge-ssh' -DisplayName 'SSH for agent-bridge (listed addresses only)' -Direction Inbound `
        -Protocol TCP -LocalPort $Port -RemoteAddress $remote -Action Allow -Profile Private, Domain | Out-Null
}
# mDNS for agent-bridge's own responder (pair, advertise): UDP 5353 into PowerShell 7, from the local subnet only
$pw = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
if ($pw) {
    Get-NetFirewallRule -Name 'agent-bridge-mdns' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -Name 'agent-bridge-mdns' -DisplayName 'mDNS for agent-bridge (local subnet)' -Direction Inbound -Protocol UDP -LocalPort 5353 `
        -RemoteAddress LocalSubnet -Program $pw -Action Allow -Profile Private, Domain | Out-Null
}
# Other enabled rules that let the SSH port (or sshd itself) in still do, whatever this one admits: the owner hears of them
# (all filters at once: this script runs elevated, where that is allowed and takes a second; rule by rule takes half a minute)
$alsoOpen = @(@(Get-NetFirewallPortFilter -ErrorAction SilentlyContinue | Where-Object { "$($_.Protocol)" -eq 'TCP' -and @($_.LocalPort) -contains "$Port" } | Get-NetFirewallRule -ErrorAction SilentlyContinue) +
    @(Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue | Where-Object { $_.Program -like '*\sshd.exe' } | Get-NetFirewallRule -ErrorAction SilentlyContinue) |
    Where-Object { "$($_.Enabled)" -eq 'True' -and "$($_.Direction)" -eq 'Inbound' -and "$($_.Action)" -eq 'Allow' -and $_.Name -ne 'agent-bridge-ssh' } | Sort-Object Name -Unique |
    ForEach-Object { "'$($_.DisplayName)' (from $((@(($_ | Get-NetFirewallAddressFilter).RemoteAddress)) -join ', '))" })

# 5. PowerShell 7 as the SSH shell (agent-bridge sends PowerShell)
$pwsh = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
if ($pwsh) { New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value $pwsh -PropertyType String -Force | Out-Null }
else { Write-Warning 'PowerShell 7 (pwsh) is not installed: install it (winget install Microsoft.PowerShell) and run this again.' }

Restart-Sshd
} catch {
    # Leave a server this run brought up the way it found it: stopped, and not started at boot
    if (-not $wasRunning) { Stop-Service sshd -ErrorAction SilentlyContinue }
    else { try { Start-Sshd } catch { Write-Warning "sshd was running before this run and is not now: $_" } }   # others use it too
    if ($fresh -or -not $wasRunning) { Set-Service sshd -StartupType $startType -ErrorAction SilentlyContinue }
    throw
}

# 6. What the other machine needs. The owner compares the HOST KEY line before it is pinned there.
Write-Host "`nUSER: $User"
Write-Host ("ADDRESSES: " + ((Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' }).IPAddress -join ', '))
Write-Host "PORT: $Port"
if ($PubKey) { Write-Host "KEY: allowed from $($SourceIPs -join ', ') in $keys$(if ($replaced -gt 0) { " (replaced the key's old line)" })" }
Write-Host $(if ($remote) { "FIREWALL: port $Port from $($remote -join ', ') (Private and Domain networks; a network marked Public stays closed)" } else { "FIREWALL: port $Port admits nobody yet (agent-bridge pair adds each peer's addresses)" })
if ($instOn) { Write-Host "FIREWALL: turned off the OpenSSH installer's rule, which let port $Port in from any address" }
foreach ($o in $alsoOpen) { Write-Warning "another firewall rule still lets SSH in: $o. agent-bridge's rule doesn't limit it: turn it off (wf.msc) if only the listed addresses should reach this machine." }
Write-Host "HOST KEY:"
ssh-keygen -lf "$env:ProgramData\ssh\ssh_host_ed25519_key.pub"
Write-Host "sshd: $((Get-Service sshd).Status), default shell: $(if ($pwsh) { $pwsh } else { 'unchanged' })"
