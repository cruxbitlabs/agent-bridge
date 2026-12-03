# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# Which of this machine's interfaces are the LAN (dot-sourced by lib/pair/pair.ps1 and lib/discovery/mdns.ps1).
# Not the LAN: VPN tunnels, container and VM networks, whose addresses a peer would be let in from, or announced on, for
# nothing (on Windows by the adapter's type and driver description, which the owner can't rename; elsewhere by name).
# A peer reached over a VPN: AGENT_BRIDGE_MY_IPS, or pair --network on the other side.
$NotLanName = '^(lo|utun|tun|tap|wg|ipsec|ppp|gif|stf|awdl|llw|anpi|bridge[1-9][0-9][0-9]|docker|br-|veth|virbr|vmnet|vboxnet|vnic|cni|flannel|cali|kube|lxc|lxd|incus|podman|tailscale|zt)'
$NotLanDesc = 'Hyper-V|VirtualBox|VMware|Docker|WSL|TAP-|WireGuard|Wintun|Tailscale|ZeroTier|OpenVPN|Npcap|Cisco AnyConnect|Fortinet|Pulse Secure|Tunnel|VPN'
function Test-LanInterface($n) {
    # (type 53, a vendor's own virtual adapter: how some VPN apps' tunnels show up)
    if ($n.NetworkInterfaceType -in 'Loopback', 'Tunnel', 'Ppp' -or [int]$n.NetworkInterfaceType -eq 53) { return $false }
    if ($IsWindows) { $n.Description -notmatch $NotLanDesc -and $n.Name -notlike 'vEthernet*' } else { $n.Name -notmatch $NotLanName }
}
# This machine's IPv4 LAN addresses, one entry per address: @{ Addr; Bits } (the prefix length of its network). When
# no interface is the LAN, the others that are up: better them than none.
function Get-LanAddrs {
    $up = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' })
    $lan = @($up | Where-Object { Test-LanInterface $_ }); if (-not $lan) { $lan = $up }
    $seen = @{}
    foreach ($n in $lan) {
        foreach ($u in $n.GetIPProperties().UnicastAddresses) {
            $a = $u.Address.ToString()
            if ($u.Address.AddressFamily -ne 'InterNetwork' -or $a -like '127.*' -or $a -like '169.254.*' -or $seen[$a]) { continue }
            $seen[$a] = $true
            $bits = 0; try { foreach ($b in $u.IPv4Mask.GetAddressBytes()) { for ($i = 7; $i -ge 0; $i--) { if ($b -band (1 -shl $i)) { $bits++ } } } } catch { $bits = 24 }   # (IPv4Mask: on every OS)
            @{ Addr = $a; Bits = $bits }
        }
    }
}
