# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge's installer for Windows, for a machine with or without Claude Code (the twin of install.sh):
#
#   irm https://cruxbitlabs.github.io/agent-bridge/install.ps1 | iex
#   & ([scriptblock]::Create((irm https://cruxbitlabs.github.io/agent-bridge/install.ps1))) -Yes     (with options)
#   pwsh -File install.ps1 [-Version X.Y.Z] [-Yes] [-NoSetup] [-Force] [-DryRun] | -Update | -Uninstall
#
# It installs only a signed release: the newest tag v<version>, cloned at that tag and checked with git's own SSH
# signing against the release key written below, before anything changes. Then:
#   %LOCALAPPDATA%\agent-bridge\releases\<version>\   the release (the two newest are kept)
#   %LOCALAPPDATA%\agent-bridge\current.txt           the one the command runs
#   %LOCALAPPDATA%\agent-bridge\bin\agent-bridge.cmd  the command, that folder on your user PATH (install-cli)
#   agent-bridge setup                                asks, for each agent CLI it finds, whether to wire it in
# It needs no administrator, never touches SSH (pairing does that, and asks), and never moves the command off a newer
# copy or a git clone you pointed it at (-Force does). It needs PowerShell 7.4 (Windows PowerShell 5.1 is told how).
param([string]$Version = '', [switch]$Yes, [switch]$NoSetup, [switch]$Force, [switch]$DryRun, [switch]$Update, [switch]$Uninstall)
$ErrorActionPreference = 'Stop'
function Say([string]$m) { Write-Host "agent-bridge install: $m" }
function Die([string]$m) { [Console]::Error.WriteLine("agent-bridge install: $m"); exit 1 }
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    Die "this needs PowerShell 7.4 or later (this is $($PSVersionTable.PSVersion)): winget install Microsoft.PowerShell, then run it from pwsh"
}
if (-not $IsWindows) { Die 'this is the Windows installer: on macOS and Linux use install.sh (curl -fsSL https://cruxbitlabs.github.io/agent-bridge/install.sh | sh)' }

$Repo = if ($env:AGENT_BRIDGE_REPO) { $env:AGENT_BRIDGE_REPO } else { 'https://github.com/cruxbitlabs/agent-bridge.git' }
# The release key (agent-bridge-release): a release is installed only when its tag verifies against it
$Signers = 'agent-bridge-release namespaces="git" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMjJkMyZFyyi70Pax1tv6LWYWyq69npKp/UN43HsJpRy'
if ($env:AGENT_BRIDGE_TEST_SIGNERS) { $Signers = [IO.File]::ReadAllText($env:AGENT_BRIDGE_TEST_SIGNERS).Trim() }   # (the tests' own key)

$Data = Join-Path $env:LOCALAPPDATA 'agent-bridge'; $Rel = Join-Path $Data 'releases'; $CurFile = Join-Path $Data 'current.txt'
$Pwsh = (Get-Process -Id $PID).Path

if ($Uninstall) {
    $c = if (Test-Path -LiteralPath $CurFile) { [IO.File]::ReadAllText($CurFile).Trim() } else { '' }
    if (-not $c -or -not (Test-Path -LiteralPath "$c/bin/agent-bridge.ps1")) { Die "nothing to uninstall here ($CurFile doesn't name an agent-bridge)" }
    & $Pwsh -NoProfile -ExecutionPolicy Bypass -File "$c/bin/agent-bridge.ps1" uninstall; exit $LASTEXITCODE
}

# 1. What it needs (it installs none of it: it says how)
$missing = @(foreach ($t in 'git', 'ssh-keygen') { if (-not (Get-Command $t -CommandType Application -ErrorAction SilentlyContinue)) { $t } })
if ($missing) {
    foreach ($t in $missing) { [Console]::Error.WriteLine("  missing: $t  ($(switch ($t) { 'git' { 'winget install Git.Git' } default { 'Settings > Optional features > OpenSSH Client, or winget install Microsoft.OpenSSH.Preview' } }))") }
    Die "install what's missing, then run this again"
}
if ("$(git --version)" -match 'version (\d+)\.(\d+)' -and ([int]$Matches[1] -lt 2 -or ([int]$Matches[1] -eq 2 -and [int]$Matches[2] -lt 34))) { Die "git $($Matches[1]).$($Matches[2]) is too old to check a signed release (2.34 or later: winget upgrade Git.Git)" }

# 2. The release: the newest v<version> tag (or -Version), from git itself
function Get-VerOf([string]$Root) { try { $v = [string]([IO.File]::ReadAllText((Join-Path $Root '.claude-plugin/plugin.json')) | ConvertFrom-Json).version; if ($v -match '^\d+(\.\d+){1,3}$') { [version]$v } } catch { $null } }
if (-not $Version) {
    $tags = @(git ls-remote --tags --refs $Repo 'v*' 2>$null | ForEach-Object { if ($_ -match 'refs/tags/v(\d+(\.\d+){1,3})$') { [version]$Matches[1] } })
    if (-not $tags) { Die "couldn't read the releases from $Repo (offline, or behind a proxy? git honours https_proxy)" }
    $Version = [string]($tags | Sort-Object | Select-Object -Last 1)
}
if ($Version -notmatch '^\d+(\.\d+){1,3}$') { Die '-Version takes X.Y.Z' }
$want = [version]$Version
# The oldest release this installer installs: the first with setup and uninstall, and an update that knows releases\
$Min = [version]'0.14.0'
if ($want -lt $Min) { Die "agent-bridge $want is older than $Min, the first release this installer installs (none out yet? until then, the Claude Code plugin: https://cruxbitlabs.github.io/agent-bridge/docs/install.html)" }

# What the command runs now, and whether this may take over (never from a newer copy or a git clone, unless -Force)
[void](New-Item -ItemType Directory -Force $Rel); $RelFull = (Resolve-Path -LiteralPath $Rel).Path
$curT = if (Test-Path -LiteralPath $CurFile) { [IO.File]::ReadAllText($CurFile).Trim() } else { '' }
if ($curT -and (Test-Path -LiteralPath "$curT/bin/agent-bridge.ps1") -and -not $Force) {
    $curFull = (Resolve-Path -LiteralPath $curT).Path
    if (-not $curFull.StartsWith($RelFull, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath (Join-Path $curT '.git'))) { Die "the command runs a git clone ($curT): not replacing it (-Force does)" }
    $curV = Get-VerOf $curT
    if ($curV -and $curV -gt $want) { Die "the command runs $curV already ($curT), newer than $want (-Force installs $want anyway)" }
    if ($curV -eq $want -and $Update) { Say "up to date ($want)"; exit 0 }
}
if ($DryRun) { Say "would install $want into $Rel\$want, point $CurFile at it, put agent-bridge on your PATH$(if (-not $NoSetup -and -not $Update) { ', then run agent-bridge setup' })"; exit 0 }

# 3. Fetch it at that tag, and check the tag's signature before anything else is changed
Get-ChildItem -LiteralPath $Rel -Directory -Filter '.tmp-*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue   # (what an interrupted run left)
$tmp = Join-Path $Rel ".tmp-$Version-$PID"; $sig = "$tmp.signers"
try {
    Say "fetching agent-bridge $Version"
    git -c advice.detachedHead=false clone -q --depth 1 --branch "v$Version" $Repo $tmp 2>$null
    if ($LASTEXITCODE) { Die "couldn't fetch v$Version from $Repo" }
    [IO.File]::WriteAllText($sig, "$Signers`n")
    git -C $tmp -c "gpg.ssh.allowedSignersFile=$sig" verify-tag "v$Version" *> $null
    if ($LASTEXITCODE) { Die "v$Version isn't signed by the release key this installer pins: nothing installed" }
    if ("$(git -C $tmp rev-parse HEAD)" -ne "$(git -C $tmp rev-parse "v$Version^{commit}")") { Die "the clone isn't at v${Version}: nothing installed" }
    if ((Get-VerOf $tmp) -ne $want) { Die "v$Version's plugin.json says $(Get-VerOf $tmp): nothing installed" }

    # 4. In place: the release, what the command runs, the command on PATH
    $dest = Join-Path $Rel $Version
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
    Move-Item -LiteralPath $tmp -Destination $dest
} finally { Remove-Item -LiteralPath $tmp, $sig -Recurse -Force -ErrorAction SilentlyContinue }
[IO.File]::WriteAllText($CurFile, $dest)
& $Pwsh -NoProfile -ExecutionPolicy Bypass -File "$dest/lib/integrate/integrate.ps1" install-cli *> $null
if ($LASTEXITCODE) { Die "the release is in $dest, but agent-bridge couldn't be put on your PATH (agent-bridge install-cli says why)" }
# (the two newest releases stay: a way back if this one misbehaves)
@(Get-ChildItem -LiteralPath $Rel -Directory | Where-Object { $_.Name -match '^\d+(\.\d+){1,3}$' } | Sort-Object { [version]$_.Name }) | Select-Object -SkipLast 2 |
    Where-Object { $_.Name -ne $Version } | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
Say "installed agent-bridge $Version ($dest); the command is agent-bridge (open a new terminal if it isn't found)"

# 5. The agent CLIs on this machine, each wired in if you say so (asked once each)
if (-not $NoSetup -and -not $Update) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$dest/bin/agent-bridge.ps1", 'setup') + $(if ($Yes) { @('--yes') } else { @() })
    if ($Yes -or -not [Console]::IsInputRedirected) { & $Pwsh @a } else { Say 'next: agent-bridge setup (it asks, for each agent CLI here, whether to wire agent-bridge in)' }
}
