# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge link id | listen [--relay none|n0] [--port <udp>] [--to 127.0.0.1:<port>] | status
# The PowerShell twin of link.sh (read its header): the off-LAN path, experimental, through ab-link (tools/ab-link).
$ErrorActionPreference = 'Stop'
function Stop-Usage([string]$m) { . (Join-Path $PSScriptRoot '../ui/ui.ps1'); if (-not (Write-UiErr $m)) { [Console]::Error.WriteLine("agent-bridge: $m") }; exit 2 }
$cfgFile = if ($env:AGENT_BRIDGE_CONFIG) { $env:AGENT_BRIDGE_CONFIG } else { Join-Path (Join-Path $(if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }) 'agent-bridge') 'peers.json' }
$AbLink = if ($env:AGENT_BRIDGE_AB_LINK) { $env:AGENT_BRIDGE_AB_LINK } else { (Get-Command ab-link -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
function Assert-AbLink { if (-not $AbLink -or -not (Test-Path -LiteralPath $AbLink -PathType Leaf)) { Stop-Usage "ab-link isn't here: build it (cargo build --release in the plugin's tools/ab-link) and put it on PATH, or set AGENT_BRIDGE_AB_LINK to it" } }
# The peers that go through ab-link (an id is 64 hex digits; anything else is skipped)
function Get-ViaPeers {
    $c = try { [IO.File]::ReadAllText($cfgFile) | ConvertFrom-Json -AsHashtable } catch { $null }
    if ($c -isnot [Collections.IDictionary] -or $c['peers'] -isnot [Collections.IDictionary]) { return }
    foreach ($k in $c['peers'].Keys) {
        $v = $c['peers'][$k]; if ($v -isnot [Collections.IDictionary] -or $v['via'] -isnot [Collections.IDictionary]) { continue }
        $id = $v['via']['ab_link']
        if ($id -is [string] -and $id -cmatch '\A[0-9a-f]{64}\z' -and [string]$k -cmatch '\A[a-z0-9-]+\z') { [pscustomobject]@{ Peer = [string]$k; Id = $id } }
    }
}
$sub = if ($args.Count) { [string]$args[0] } else { 'status' }
$rest = @($args | Select-Object -Skip 1)
switch ($sub) {
    'id' { Assert-AbLink; & $AbLink id; exit $LASTEXITCODE }
    'listen' {
        Assert-AbLink
        $relay = 'none'; $port = '47100'; $to = '127.0.0.1:22'
        for ($i = 0; $i -lt $rest.Count; $i += 2) {
            $v = if ($i + 1 -lt $rest.Count) { [string]$rest[$i + 1] } else { '' }
            switch ([string]$rest[$i]) { '--relay' { $relay = $v } '--port' { $port = $v } '--to' { $to = $v } default { Stop-Usage 'link listen [--relay none|n0] [--port <udp>] [--to 127.0.0.1:<port>]' } }
        }
        if ($relay -cnotin 'none', 'n0') { Stop-Usage "--relay is none (direct only, no outside service) or n0 (n0's public relays and lookup: they see ids, addresses and timing)" }
        if ($port -notmatch '^\d{1,5}$' -or [int]$port -lt 1 -or [int]$port -gt 65535) { Stop-Usage '--port is a UDP port' }
        if ($to -cnotmatch '\A(127\.0\.0\.1|\[::1\]):\d{1,5}\z') { Stop-Usage "--to is this machine's own SSH port (127.0.0.1:<port>)" }
        $via = @(Get-ViaPeers)
        if (-not $via.Count) { Stop-Usage "no peer in $cfgFile has `"via`": {`"ab_link`": `"<its endpoint id>`"}: nobody would be let in" }
        [Console]::Error.WriteLine("agent-bridge: letting in $(($via | ForEach-Object Peer) -join ' ') through ab-link (UDP $port, relay $relay), to $to")
        & $AbLink listen --allow (($via | ForEach-Object Id) -join ',') --relay $relay --port $port --to $to
        exit $LASTEXITCODE
    }
    'status' {
        if ($AbLink -and (Test-Path -LiteralPath $AbLink -PathType Leaf)) { "ab-link: $AbLink"; "this machine: $(& $AbLink id 2>$null)" }
        else { 'ab-link: not here (cargo build --release in tools/ab-link; AGENT_BRIDGE_AB_LINK or PATH)' }
        $via = @(Get-ViaPeers)
        if ($via.Count) { 'peers through ab-link:'; foreach ($v in $via) { "  $($v.Peer) $($v.Id)" } } else { 'no peer goes through ab-link' }
    }
    default { Stop-Usage 'link id | listen [--relay none|n0] [--port <udp>] [--to 127.0.0.1:<port>] | status' }
}
