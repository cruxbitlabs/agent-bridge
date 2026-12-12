# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge, with no command, in a console: the twin of welcome.sh (read it). Same lines.
param([string]$Version = '')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ui.ps1')
$cfgHome = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }
$userCfg = if ($env:AGENT_BRIDGE_CONFIG) { $env:AGENT_BRIDGE_CONFIG } else { "$cfgHome/agent-bridge/peers.json" }
function Get-OsName([string]$O) { switch ($O) { 'macos' { 'macOS' } 'linux' { 'Linux' } 'windows' { 'Windows' } default { '?' } } }

$self = ''; $def = ''; $peers = @(); $note = ''
if (Test-Path -LiteralPath $userCfg -PathType Leaf) {
    try {
        $c = [IO.File]::ReadAllText($userCfg) | ConvertFrom-Json -AsHashtable
        if ($c -isnot [Collections.IDictionary] -or ($null -ne $c['peers'] -and $c['peers'] -isnot [Collections.IDictionary])) { throw 'not an object' }
        $self = [string]$c['self']; $def = [string]$c['default_peer']
        if ($c['peers']) {
            $peers = @(foreach ($k in $c['peers'].Keys) { if ($k -cmatch '\A[a-z0-9][a-z0-9-]*\z') { $v = $c['peers'][$k]; , @($k, $(if ($v -is [Collections.IDictionary]) { [string]$v['os'] } else { '' })) } })
        }
    } catch { $note = "$userCfg isn't valid: check it with: jq . '$userCfg'" }
}
if ($env:AGENT_BRIDGE_SELF) { $self = $env:AGENT_BRIDGE_SELF }
if (-not $self) { $self = (([Environment]::MachineName -split '\.')[0].ToLowerInvariant() -replace '[^a-z0-9-]', '-') -replace '^-+', ''; if ($self.Length -gt 24) { $self = $self.Substring(0, 24) } }

function Write-Row([string]$L, [string]$T) { Out-Line "  $(Get-UiC 2 $L.PadRight(12))  $T" }
function Write-Cmd([string]$C, [string]$T) { Out-Line "    $(Get-UiC 36 $C.PadRight(26))  $T" }

# The logo (logo.ans, 79 columns: both clients print that one file), where it fits and can be drawn; else the name
$cols = try { [Console]::WindowWidth } catch { 0 }; if ($cols -le 0) { $cols = 80 }
Out-Line ''
if ($script:UU -and $cols -ge 79) {
    foreach ($l in [IO.File]::ReadAllLines((Join-Path $PSScriptRoot 'logo.ans'))) { Out-Line $(if ($script:UC) { $l } else { $l -replace "$($script:Esc)\[[0-9;]*m", '' }) }
    Out-Line ''
} else { Out-Line "  $(Get-UiC '1;36' (Get-UiArrow)) $(Get-UiC 1 'agent-bridge')" }
Out-Line "  Your other machines, one command away.  $(Get-UiC 2 $(if ($Version) { "v$Version" }))"; Out-Line ''
Write-Row 'This machine' "$(Get-UiC 1 $self)  $(Get-UiC 2 $(if ($IsMacOS) { 'macOS' } elseif ($IsLinux) { 'Linux' } else { 'Windows' }))"
if ($peers.Count) {
    $l = 'Paired with'
    foreach ($p in $peers) {
        $d = Get-OsName $p[1]; if ($p[0] -ceq $def) { $d += "$(Get-UiDot)default" }
        Write-Row $l "$(Get-UiC 1 $p[0])  $(Get-UiC 2 $d)"; $l = ''
    }
} elseif (-not $note) { Write-Row 'Paired with' 'no machines yet' }
if ($note) { Out-Line ''; Write-UiLine warn $note }
Out-Line ''
if ($peers.Count) {
    Out-Line "  $(Get-UiC 1 'What next')"
    Write-Cmd 'agent-bridge peers' 'see which machines are up'
    Write-Cmd 'agent-bridge monitor' 'watch every machine, agent and job'
    Write-Cmd 'agent-bridge pair' 'add another machine'
} elseif (-not $note) {
    Out-Line "  $(Get-UiC 1 'Connect your first machine')"
    Write-Cmd 'agent-bridge pair --check' 'see if this machine is ready'
    Write-Cmd 'agent-bridge pair' 'run it on both machines, then compare the code'
}
Write-Cmd 'agent-bridge help' 'every command'
Out-Line ''
