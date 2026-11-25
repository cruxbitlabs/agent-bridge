# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs

<#
.SYNOPSIS
  Lets the agent-bridge client on another machine reach this Windows machine over SSH. Run it in PowerShell as
  Administrator here. Safe to run again (for example with new source addresses).

.DESCRIPTION
  Installs OpenSSH Server and hardens it: key only, this one user only, no forwarding or tunnels of any kind. It allows
  the other machine's one public key, usable only from the given source addresses (from="..."), and a firewall rule
  for the SSH port from those addresses only (the installer's any-address rule is turned off). PowerShell 7 becomes
  the SSH shell. At the end it prints the user, this machine's addresses and the host key fingerprint, which the owner
  checks before the other machine pins it.

  Run again with new -SourceIPs, it replaces the key's line (an old from= is never kept) and the firewall rule's
  addresses. Nothing else here is changed. With -Add, the firewall rule keeps the addresses it already has and adds
  these (agent-bridge pair uses it, one peer and one key at a time).

  -SourceIPs takes addresses (192.0.2.10) or networks (192.0.2.0/24): a network lets a client that moves between
  Wi-Fi, a cable and new DHCP leases keep working. Which addresses to allow is the owner's decision, never an agent's.

  To undo: Disable-NetFirewallRule -Name agent-bridge-ssh (or Remove-NetFirewallRule), remove the key's line from the
  authorized_keys file it names, and remove the "agent-bridge" block at the top of sshd_config; or stop sshd.

.EXAMPLE
  pwsh -ExecutionPolicy Bypass -File .\enable-ssh-windows.ps1 -SourceIPs 192.0.2.10,192.0.2.11 -PubKey 'ssh-ed25519 AAAA... agent-bridge'
.EXAMPLE
  pwsh -ExecutionPolicy Bypass -File .\enable-ssh-windows.ps1 -SourceIPs 192.0.2.0/24 -PubKey 'ssh-ed25519 AAAA... agent-bridge'
#>
param(
    [Parameter(Mandatory)][string[]]$SourceIPs,
    [ValidatePattern('^((ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa) [A-Za-z0-9+/=]+( .*)?)?$')][string]$PubKey = '',
    [string]$User = $env:USERNAME,
    [int]$Port = 22,
    [switch]$Add
)
$ErrorActionPreference = 'Stop'
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this in an elevated PowerShell (Run as administrator).' }
# "a,b" arrives as one string through pwsh -File (agent-bridge pair passes it so): split it
$SourceIPs = @($SourceIPs | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
foreach ($ip in $SourceIPs) {
    $a, $bits = $ip -split '/', 2
    $okBits = ($null -eq $bits) -or ($bits -match '^\d{1,3}$' -and [int]$bits -le $(if ($a -match ':') { 128 } else { 32 }))
    if (-not [Net.IPAddress]::TryParse($a, [ref]$null) -or -not $okBits -or ($a -match '^[\d.]+$' -and ($a -split '\.').Count -ne 4)) { throw "Not an IP address or network (address/prefix): $ip" }
}
$keyBody = if ($PubKey) { ($PubKey -split ' ')[1] } else { '' }

# 1. OpenSSH Server
$cap = Get-WindowsCapability -Online | Where-Object Name -like 'OpenSSH.Server*'
if ($cap.State -ne 'Installed') { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
Set-Service sshd -StartupType Automatic
Start-Service sshd   # creates the default sshd_config on first start

# 2. Hardening. sshd uses the FIRST value it reads, so the block goes at the top; a re-run replaces it.
$cfg = "$env:ProgramData\ssh\sshd_config"
$begin = '# --- agent-bridge ---'; $end = '# --- end agent-bridge ---'
$text = Get-Content $cfg -Raw
$text = [regex]::Replace($text, "(?s)$([regex]::Escape($begin)).*?$([regex]::Escape($end))\r?\n*", '')
$block = @"
$begin
Port $Port
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PubkeyAuthentication yes
AllowUsers $User
AllowTcpForwarding no
AllowStreamLocalForwarding no
GatewayPorts no
PermitTunnel no
X11Forwarding no
AllowAgentForwarding no
MaxAuthTries 3
LoginGraceTime 30
$end

"@
Set-Content -Path $cfg -Value ($block + $text) -Encoding ascii -NoNewline

# 3. The key, usable only from the source addresses and without forwarding. An existing line for the same key is
#    replaced, so a re-run never leaves an old from= behind.
if ($PubKey) {
$opts = 'from="' + ($SourceIPs -join ',') + '",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty'
$line = "$opts $PubKey"
# Windows reads administrators' keys from ProgramData, other users' from their profile
$isAdmin = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*\$User" }).Count -gt 0
if ($isAdmin) { $keys = "$env:ProgramData\ssh\administrators_authorized_keys" }
else { $home2 = (Get-CimInstance Win32_UserProfile | Where-Object { $_.LocalPath -like "*\$User" } | Select-Object -First 1).LocalPath
    if (-not $home2) { $home2 = $HOME }; New-Item -ItemType Directory -Force "$home2\.ssh" | Out-Null; $keys = "$home2\.ssh\authorized_keys" }
$existing = @(if (Test-Path $keys) { Get-Content $keys } else { @() })
$kept = @($existing | Where-Object { $_ -and $_ -notmatch [regex]::Escape($keyBody) })
$replaced = $existing.Count - $kept.Count - @($existing | Where-Object { -not $_ }).Count
Set-Content -Path $keys -Value (@($kept) + $line) -Encoding ascii
if ($isAdmin) { icacls $keys /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null }
}

# 4. Firewall: the SSH port from the source addresses only. The installer's own rule allows any address: turn it off.
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Disable-NetFirewallRule
$remote = @($SourceIPs)
$old = Get-NetFirewallRule -Name 'agent-bridge-ssh' -ErrorAction SilentlyContinue
if ($Add -and $old) {   # keep the addresses it already admits
    $had = @(($old | Get-NetFirewallAddressFilter).RemoteAddress | Where-Object { $_ -and $_ -ne 'Any' })
    $remote = @($had + $SourceIPs | Select-Object -Unique)
}
if ($old) { $old | Remove-NetFirewallRule }
New-NetFirewallRule -Name 'agent-bridge-ssh' -DisplayName 'SSH for agent-bridge (listed addresses only)' -Direction Inbound `
    -Protocol TCP -LocalPort $Port -RemoteAddress $remote -Action Allow -Profile Any | Out-Null
# mDNS for agent-bridge's own responder (pair, advertise): UDP 5353 into PowerShell 7, from the local subnet only
$pw = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
if ($pw) {
    Get-NetFirewallRule -Name 'agent-bridge-mdns' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -Name 'agent-bridge-mdns' -DisplayName 'mDNS for agent-bridge (local subnet)' -Direction Inbound -Protocol UDP -LocalPort 5353 `
        -RemoteAddress LocalSubnet -Program $pw -Action Allow -Profile Private, Domain | Out-Null
}

# 5. PowerShell 7 as the SSH shell (agent-bridge sends PowerShell)
$pwsh = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
if ($pwsh) { New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value $pwsh -PropertyType String -Force | Out-Null }
else { Write-Warning 'PowerShell 7 (pwsh) is not installed: install it (winget install Microsoft.PowerShell) and run this again.' }

Restart-Service sshd

# 6. What the other machine needs. The owner compares the HOST KEY line before it is pinned there.
Write-Host "`nUSER: $User"
Write-Host ("ADDRESSES: " + ((Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' }).IPAddress -join ', '))
Write-Host "PORT: $Port"
if ($PubKey) { Write-Host "KEY: allowed from $($SourceIPs -join ', ') in $keys$(if ($replaced -gt 0) { " (replaced the key's old line)" })" }
Write-Host "FIREWALL: port $Port from $($remote -join ', ')"
Write-Host "HOST KEY:"
ssh-keygen -lf "$env:ProgramData\ssh\ssh_host_ed25519_key.pub"
Write-Host "sshd: $((Get-Service sshd).Status), default shell: $(if ($pwsh) { $pwsh } else { 'unchanged' })"
