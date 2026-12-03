# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge's one-way trust, kept by itself (Windows; the twin of trust.sh: read its header): pwsh trust.ps1 [--quiet]
#
# On Windows an administrator's keys are in %ProgramData%\ssh\administrators_authorized_keys, which only an elevated
# shell may change: those wait for the bridge user (0.9), with no prompt now. A standard user's own
# ~\.ssh\authorized_keys is tidied here.
$ErrorActionPreference = 'Stop'
$quiet = $args -contains '--quiet'
$state = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }) 'agent-bridge' }
$cfgFile = if ($env:AGENT_BRIDGE_CONFIG) { $env:AGENT_BRIDGE_CONFIG } else { Join-Path (Join-Path $(if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }) 'agent-bridge') 'peers.json' }
$ak = Join-Path $(if ($env:AGENT_BRIDGE_SSH_DIR) { $env:AGENT_BRIDGE_SSH_DIR } else { Join-Path $HOME '.ssh' }) 'authorized_keys'
$self = try { [string]([IO.File]::ReadAllText($cfgFile) | ConvertFrom-Json -AsHashtable)['self'] } catch { '' }
if ($self -cnotmatch '\A[a-z0-9][a-z0-9-]{0,30}\z') { exit 0 }
# First, each paired machine's key as a signer of its messages (allowed_signers, next to peers.json), for machines
# paired before 0.9 (pairing writes it since): taken from the key that lets it in here (this user's own key file, or
# an administrator's when this shell may read it), before any key goes below
$signers = Join-Path (Split-Path -Parent $cfgFile) 'allowed_signers'
$have = @(if (Test-Path -LiteralPath $signers) { [IO.File]::ReadAllLines($signers) | ForEach-Object { ($_ -split '\s+', 2)[0] } })
foreach ($kf in @($ak, (Join-Path $(if ($env:ProgramData) { $env:ProgramData } else { '/nonexistent' }) 'ssh/administrators_authorized_keys'))) {
    foreach ($l in @(try { [IO.File]::ReadAllLines($kf) } catch { @() })) {
        if ($l -cnotmatch "ssh-ed25519 (AAAAC3NzaC1lZDI1NTE5[A-Za-z0-9+/]{40,80}=*) agent-bridge ([a-z0-9-]+) to $([regex]::Escape($self))\z") { continue }
        $k = $Matches[1]; $p = $Matches[2]
        if ($p -cin $have) { continue }
        try { [void](New-Item -ItemType Directory -Force (Split-Path -Parent $signers)); [IO.File]::AppendAllText($signers, "$p namespaces=`"agent-bridge`" ssh-ed25519 $k`n"); $have += $p } catch { }
    }
}
if (-not (Test-Path -LiteralPath (Join-Path $state 'started-on')) -or -not (Test-Path -LiteralPath $ak)) { exit 0 }
function Write-Log([string]$m) { try { [IO.File]::AppendAllText((Join-Path $state 'trust.log'), "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) $m`n") } catch { }; if (-not $quiet) { $m } }
foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $state 'started-on') -File -ErrorAction SilentlyContinue)) {
    $p = $f.Name
    if ($p -cnotmatch '\A[a-z0-9][a-z0-9-]{0,30}\z') { continue }
    if (Test-Path -LiteralPath (Join-Path (Join-Path $state 'used-by') $p)) { continue }   # (work goes both ways: the key stays)
    $tag = " agent-bridge $p to $self"
    $lines = @(try { [IO.File]::ReadAllLines($ak) } catch { @() })
    $keep = @($lines | Where-Object { -not $_.EndsWith($tag) })
    if ($keep.Count -eq $lines.Count) { continue }
    $t = "$ak.agent-bridge-trust.$PID"
    try { [IO.File]::WriteAllText($t, (($keep -join "`n") + $(if ($keep.Count) { "`n" }))); Move-Item -LiteralPath $t -Destination $ak -Force } catch { Remove-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue; continue }
    Write-Log "one-way trust: $p can no longer log in here (this machine starts work on $p, and $p has started none here). Its messages still arrive: this machine's watch takes them from $p. Pairing again grants the key again."
}
exit 0
