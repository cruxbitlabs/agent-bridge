# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge update [--check | --auto]: this machine's agent-bridge, brought up to date from where it came from
# (the PowerShell twin of update.sh: the same behaviour, read that file's header).
#
#   update            a plugin from a marketplace: Claude Code's own `claude plugin marketplace update` and
#                     `claude plugin update`, then the terminal command pointed at the new folder; a git clone: a
#                     fast-forward of its branch from its upstream, only when it has no changes of its own
#   update --check    says whether there is a newer version, and changes nothing
#   update --auto     says whether Claude Code updates the plugin by itself, and where that's switched (it doesn't
#                     switch it: that is the owner's or the admin's choice, in Claude Code)
$ErrorActionPreference = 'Stop'
$Plugin = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
function Stop-Usage([string]$m) { . (Join-Path $PSScriptRoot '../ui/ui.ps1'); if (-not (Write-UiErr $m)) { [Console]::Error.WriteLine("agent-bridge: $m") }; exit 2 }
$mode = 'update'; $selfRun = $false
foreach ($a in $args) { switch ($a) { '--check' { $mode = 'check' } '--auto' { $mode = 'auto' } '--self' { $mode = 'self' } '--self-run' { $mode = 'update'; $selfRun = $true } default { Stop-Usage 'update [--check | --auto]' } } }

function Get-Ver([string]$root) {
    try { $j = Get-Content -LiteralPath (Join-Path $root '.claude-plugin/plugin.json') -Raw | ConvertFrom-Json; if ("$($j.version)" -match '^\d+(\.\d+){1,3}$') { [string]$j.version } } catch { $null }
}
function Test-Older([string]$a, [string]$b) { $a -and $b -and ([version]$a -lt [version]$b) }
function Get-Real([string]$p) { try { (Get-Item -LiteralPath $p -ErrorAction Stop).FullName.TrimEnd('\', '/') } catch { $null } }
$mine = Get-Ver $Plugin
# Only a release is installed: a commit that a tag signed by a key in this copy's .claude-plugin/release-signers points
# at (git's own SSH signing), read from the copy installed now so a release can't vouch for itself (update.sh's header)
$Pinned = Join-Path $Plugin '.claude-plugin/release-signers'
$HasPinned = (Test-Path -LiteralPath $Pinned) -and (Get-Item -LiteralPath $Pinned).Length -gt 0
function Test-Release([string]$Dir, [string]$Rev) {
    foreach ($t in @(git -C $Dir tag --points-at $Rev 'v*' 2>$null)) {
        git -C $Dir -c "gpg.ssh.allowedSignersFile=$Pinned" verify-tag $t *> $null
        if ($LASTEXITCODE -eq 0) { return $true }
    }
    $false
}
# The newest signed release among a folder's tags (update.sh's newest_release)
function Get-NewestRelease([string]$Dir) {
    $tags = @(git -C $Dir tag -l 'v*' 2>$null | Where-Object { $_ -match '^v\d{1,4}(\.\d{1,4}){1,3}$' } | Sort-Object { [version]$_.Substring(1) } -Descending)
    foreach ($t in $tags) {
        git -C $Dir -c "gpg.ssh.allowedSignersFile=$Pinned" verify-tag $t *> $null; if ($LASTEXITCODE) { continue }
        $v = try { [string]((git -C $Dir show "${t}:.claude-plugin/plugin.json" 2>$null) -join "`n" | ConvertFrom-Json).version } catch { '' }
        if ($v -ceq $t.Substring(1)) { return $t }
    }
    ''
}
# What the owner is told (update.sh's tell_available and tell_done)
$St = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }) 'agent-bridge' }
$AvailFile = Join-Path $St 'update-available'
function Set-Available([string]$V) { if (Test-Older $mine $V) { [void](New-Item -ItemType Directory -Force $St); [IO.File]::WriteAllText($AvailFile, "$V`n") } else { Remove-Item -LiteralPath $AvailFile -Force -ErrorAction SilentlyContinue } }
function Set-Done([string]$V) { Remove-Item -LiteralPath $AvailFile -Force -ErrorAction SilentlyContinue; if ($selfRun) { [IO.File]::WriteAllText((Join-Path $St 'update-done'), "$mine $V`n") } }
if ($mode -eq 'self') {
    # (at most once a day, and never in the way: a quiet run whose output goes to the state folder's update.log)
    [void](New-Item -ItemType Directory -Force $st)
    $relInstall = $Plugin -match '[\\/]agent-bridge[\\/]releases[\\/]\d'   # (a release install.ps1 put there updates itself; a developer's clone doesn't)
    if (((Test-Path -LiteralPath (Join-Path $Plugin '.git')) -and -not $relInstall) -or -not $HasPinned) { exit 0 }
    if ($Plugin -match '[\\/](scoop[\\/]apps|Cellar)[\\/]agent-bridge[\\/]') { exit 0 }   # (Scoop's or Homebrew's: they update it)
    $stamp = Join-Path $st $(if ($relInstall) { 'update-checked-release' } else { 'update-checked' })
    $last = try { [long]([IO.File]::ReadAllLines($stamp)[0]) } catch { 0 }
    if ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $last -lt 86400) { exit 0 }
    [IO.File]::WriteAllText($stamp, "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())`n")
    $log = Join-Path $st 'update.log'
    & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath --self-run *>> $log
    if ($LASTEXITCODE) { [IO.File]::WriteAllText($stamp, "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 82800)`n") }   # (it couldn't: again in an hour, not tomorrow)
    exit 0
}
if ($selfRun) { "--- $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') update --self" }
# One-way trust, kept by itself: a key here that only served as a way back goes (lib/pair/trust.ps1 says which)
if ($mode -eq 'update') { try { & (Join-Path $Plugin 'lib/pair/trust.ps1') } catch { } }

# --- Scoop's or Homebrew's copy: they update it (their manifest pins the release's checksum) ---
foreach ($pm in @(@('[\\/]scoop[\\/]apps[\\/]agent-bridge[\\/]', 'Scoop', 'scoop status agent-bridge', 'scoop update agent-bridge'), @('[\\/]Cellar[\\/]agent-bridge[\\/]', 'Homebrew', 'brew outdated agent-bridge', 'brew upgrade agent-bridge'))) {
    if ($Plugin -notmatch $pm[0]) { continue }
    if ($selfRun) { exit 0 }
    if ($mode -eq 'check') { "agent-bridge $Mine is $($pm[1])'s: $($pm[2]) says whether a newer one is out" } else { "agent-bridge $Mine is $($pm[1])'s: $($pm[3]) updates it" }
    exit 0
}

# --- A release install.ps1 put in releases\<version>: the newest signed release, through this copy's own installer (so
# the release key is the one installed now, never the new release's word) ---
if ($Plugin -match '[\\/]agent-bridge[\\/]releases[\\/]\d') {
    $inst = Join-Path $Plugin 'install/install.ps1'
    if (-not (Test-Path -LiteralPath $inst)) { Stop-Usage "$Plugin came from install.ps1 but has no install/install.ps1: run the installer again" }
    $repo = "$(git -C $Plugin remote get-url origin 2>$null)"; if (-not $repo) { $repo = 'https://github.com/cruxbitlabs/agent-bridge.git' }
    if ($mode -eq 'auto') { "agent-bridge $mine was installed by install.ps1: it updates itself (agent-bridge update, and once a day by itself from a session's start)"; exit 0 }
    if ($mode -eq 'check' -or $selfRun) {
        $tags = @(git ls-remote --tags --refs $repo 'v*' 2>$null | ForEach-Object { if ($_ -match 'refs/tags/v(\d+(\.\d+){1,3})$') { [version]$Matches[1] } })
        if (-not $tags) { Stop-Usage "couldn't read the releases (offline?)" }
        $latest = $tags | Sort-Object | Select-Object -Last 1; Set-Available "$latest"
        if ($selfRun) {
            if ([version]$mine -ge $latest) { "agent-bridge $mine is up to date (install.ps1)."; exit 0 }
            $env:AGENT_BRIDGE_REPO = $repo; & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $inst -Update
            if ($LASTEXITCODE) { exit $LASTEXITCODE }; Set-Done "$latest"; exit 0
        }
        if ([version]$mine -lt $latest) { "agent-bridge $mine (install.ps1): $latest is out: agent-bridge update" } else { "agent-bridge $mine (install.ps1): up to date" }
        exit 0
    }
    $env:AGENT_BRIDGE_REPO = $repo
    & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $inst -Update; exit $LASTEXITCODE
}

# --- A git clone (a developer's copy): its branch, fast-forwarded from its upstream ---
if (Test-Path -LiteralPath (Join-Path $Plugin '.git')) {
    if ($mode -eq 'auto') { "agent-bridge $mine runs from a git clone ($Plugin): Claude Code's auto-update is for plugins from a marketplace; this one updates with git (agent-bridge update)"; exit 0 }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Stop-Usage "git isn't on PATH: $Plugin is a git clone" }
    $br = (git -C $Plugin symbolic-ref -q --short HEAD 2>$null); if ($LASTEXITCODE -or -not $br) { Stop-Usage "the clone at $Plugin isn't on a branch (a detached HEAD): update it with git yourself" }
    $up = (git -C $Plugin rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>$null); if ($LASTEXITCODE -or -not $up) { Stop-Usage "branch $br of $Plugin has no upstream to update from: update it with git yourself" }
    git -C $Plugin fetch -q 2>$null; if ($LASTEXITCODE) { Stop-Usage "couldn't fetch $up for $Plugin (offline?)" }
    $behind = [int](git -C $Plugin rev-list --count 'HEAD..@{u}'); $ahead = [int](git -C $Plugin rev-list --count '@{u}..HEAD')
    $latest = try { ((git -C $Plugin show '@{u}:.claude-plugin/plugin.json' 2>$null) -join "`n" | ConvertFrom-Json).version } catch { $null }
    if ($mode -eq 'check') {
        if ($behind) { "agent-bridge $mine (git clone, branch $br): $behind commit(s) behind $up$(if ($latest) { ", which is $latest" }): agent-bridge update" }
        else { "agent-bridge $mine (git clone, branch $br): up to date with $up" }
        exit 0
    }
    if (-not $behind) { "agent-bridge $mine is up to date with $up."; exit 0 }
    if (git -C $Plugin status --porcelain --untracked-files=no) { Stop-Usage "$Plugin has changes of its own: nothing updated (commit or stash them, then agent-bridge update)" }
    if ($ahead) { Stop-Usage "branch $br has $ahead commit(s) $up doesn't: nothing updated (merge or rebase it yourself)" }
    if ($HasPinned) {
        git -C $Plugin fetch -q --tags 2>$null
        if (-not (Test-Release $Plugin '@{u}')) { Stop-Usage "the newest commit on $up isn't a signed release (no tag on it that release-signers verifies): nothing updated" }
    }
    git -C $Plugin merge -q --ff-only '@{u}'; if ($LASTEXITCODE) { Stop-Usage "the fast-forward from $up failed: nothing updated" }
    "Updated: agent-bridge $mine -> $(Get-Ver $Plugin) ($behind commit(s) from $up). Claude Code sessions open now load it after /reload-plugins."
    exit 0
}

# --- A plugin from a marketplace: through Claude Code's own commands ---
# Claude Code's CLI: on PATH, or where its installers put it
$ClaudeExe = (Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $ClaudeExe) { $ClaudeExe = @('.local/bin/claude.exe', '.local/bin/claude', '.claude/local/claude.exe', '.claude/local/claude' | ForEach-Object { Join-Path $HOME $_ } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }) | Select-Object -First 1 }
if (-not $ClaudeExe) { Stop-Usage "agent-bridge at $Plugin isn't a git clone, and Claude Code's CLI (claude) isn't here to update it: update it in Claude Code (/plugin), or where it came from" }
function claude { & $ClaudeExe @args }
$list = try { @((claude plugin list --json 2>$null) -join "`n" | ConvertFrom-Json) } catch { Stop-Usage 'claude plugin list failed' }
$mineAll = @($list | Where-Object { "$($_.id)" -like 'agent-bridge@*' })
$hereReal = Get-Real $Plugin
$pick = @($mineAll | Where-Object { (Get-Real "$($_.installPath)") -eq $hereReal }) | Select-Object -First 1
if (-not $pick -and $mineAll.Count -eq 1) { $pick = $mineAll[0] }
if (-not $pick) { Stop-Usage "this agent-bridge ($Plugin) isn't a plugin Claude Code has installed: update it where it came from" }
$id = [string]$pick.id; $scope = if ($pick.scope) { [string]$pick.scope } else { 'user' }; $mkt = $id.Substring('agent-bridge@'.Length)
if ($mkt -notmatch '^[A-Za-z0-9._-]+$') { Stop-Usage "unexpected marketplace name '$mkt'" }

if ($mode -eq 'auto') {
    # Where Claude Code reads it, first that answers: a settings file's extraKnownMarketplaces entry, then the
    # /plugin toggle (known_marketplaces.json), then its default (on only for Anthropic's own marketplaces)
    $v = $null; $from = ''
    $sf = Join-Path $HOME '.claude/settings.json'
    if (Test-Path -LiteralPath $sf) { try { $x = (Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json -AsHashtable).extraKnownMarketplaces.$mkt.autoUpdate; if ($null -ne $x) { $v = [bool]$x; $from = "$sf (extraKnownMarketplaces)" } } catch { } }
    $kf = Join-Path $HOME '.claude/plugins/known_marketplaces.json'
    if ($null -eq $v -and (Test-Path -LiteralPath $kf)) { try { $x = (Get-Content -LiteralPath $kf -Raw | ConvertFrom-Json -AsHashtable).$mkt.autoUpdate; if ($null -ne $x) { $v = [bool]$x; $from = 'the /plugin toggle' } } catch { } }
    if ($null -eq $v) { $v = $false; $from = "not set: Claude Code's default is off for a marketplace that isn't Anthropic's, unless it was added from claude.ai" }
    if ($v) { "Auto-update is on for $mkt ($from): Claude Code updates agent-bridge by itself, in the background a few minutes into a session." }
    else { "Auto-update is off for $mkt ($from). To turn it on: /plugin > Marketplaces > $mkt > Enable auto-update (or `"autoUpdate`": true on its extraKnownMarketplaces entry in your settings). Until then: agent-bridge update." }
    if ("$env:DISABLE_AUTOUPDATER$env:DISABLE_UPDATES") { "Note: DISABLE_AUTOUPDATER or DISABLE_UPDATES is set here, which turns Claude Code's updates off (FORCE_AUTOUPDATE_PLUGINS=1 keeps plugins updating)." }
    '(Settings an admin manages override all of these.)'
    exit 0
}

claude plugin marketplace update $mkt *> $null; if ($LASTEXITCODE) { Stop-Usage "couldn't refresh the $mkt marketplace (offline?): claude plugin marketplace update $mkt" }
# The version the marketplace offers now: its catalog's agent-bridge entry, when that is a folder in the marketplace
$latest = $null
$loc = try { (@((claude plugin marketplace list --json 2>$null) -join "`n" | ConvertFrom-Json) | Where-Object { $_.name -eq $mkt } | Select-Object -First 1).installLocation } catch { $null }
if ($loc) {
    $s = try { ((Get-Content -LiteralPath (Join-Path $loc '.claude-plugin/marketplace.json') -Raw | ConvertFrom-Json).plugins | Where-Object { $_.name -eq 'agent-bridge' } | Select-Object -First 1).source } catch { $null }
    if ($s -is [string]) { $latest = Get-Ver (Join-Path $loc ($s -replace '^\./', '')) }
}
# What counts is the newest signed release, not the newest commit (update.sh says why)
$rel = ''
if ($HasPinned -and $loc -and (Test-Path -LiteralPath (Join-Path $loc '.git'))) {
    git -C $loc fetch -q --tags 2>$null
    $rel = Get-NewestRelease $loc; if ($rel) { $latest = $rel.Substring(1) }
    # (a newer tag none of this copy's keys signed: never installed, and never passed over in silence)
    $odd = [string](@(git -C $loc tag -l 'v[0-9]*' | Where-Object { $_ -match '^v\d{1,4}(\.\d{1,4}){1,3}$' } | ForEach-Object { [version]$_.Substring(1) } | Sort-Object) | Select-Object -Last 1)
    if ($odd -and $rel -and (Test-Older $rel.Substring(1) $odd) -and (Test-Older $mine $odd)) { [Console]::Error.WriteLine("agent-bridge: $odd is out, but no release key this copy knows signed it: not installed (docs/install.md, Updating, says what to do)") }
}
if ($latest) { Set-Available $latest }
if ($mode -eq 'check') {
    if (-not $latest) { "agent-bridge $mine ($id): the $mkt marketplace doesn't say its version here: agent-bridge update gets the latest" }
    elseif (Test-Older $mine $latest) { "agent-bridge $mine ($id): $latest is out: agent-bridge update" }
    else { "agent-bridge $mine ($id): up to date" }
    exit 0
}
if ($latest -and -not (Test-Older $mine $latest)) { "agent-bridge $mine is up to date ($id)."; exit 0 }
# Only a release: the marketplace's clone must sit on a commit a signed tag points at
if ($HasPinned) {
    if (-not $loc -or -not (Test-Path -LiteralPath (Join-Path $loc '.git'))) { Stop-Usage "the $mkt marketplace isn't a git clone here, so its release can't be verified: nothing updated" }
    if (-not $rel) { Stop-Usage "the $mkt marketplace has no signed release (no tag that release-signers verifies): nothing updated" }
}
# Claude Code installs what the marketplace's clone holds: that is the release for this one update, then its branch again
$back = ''
if ($rel -and "$(git -C $loc rev-parse HEAD)" -ne "$(git -C $loc rev-parse "$rel^{commit}")") {
    if (git -C $loc status --porcelain --untracked-files=no) { Stop-Usage "the $mkt marketplace's clone ($loc) has changes of its own: nothing updated" }
    $back = "$(git -C $loc symbolic-ref -q --short HEAD)"; if (-not $back) { $back = "$(git -C $loc rev-parse HEAD)" }
    git -C $loc checkout -q --detach $rel 2>$null
    if ($LASTEXITCODE) { git -C $loc checkout -q $back 2>$null; Stop-Usage "couldn't put the $mkt marketplace's clone on ${rel}: nothing updated" }
}
# No -y: a marketplace-declared install command is shown to a person and confirmed, never accepted for them
try { $out = @(claude plugin update $id --scope $scope 2>&1); $urc = $LASTEXITCODE } finally { if ($back) { git -C $loc checkout -q $back 2>$null } }
if ($urc) { Stop-Usage "claude plugin update $id failed: $(@($out | Where-Object { "$_".Trim() }) | Select-Object -Last 1)" }
$now = try { @((claude plugin list --json 2>$null) -join "`n" | ConvertFrom-Json) | Where-Object { $_.id -eq $id } } catch { @() }
$new = (@($now | Where-Object { $_.scope -eq $scope }) + @($now) | Select-Object -First 1).installPath
if (-not $new -or -not (Test-Path -LiteralPath $new)) { Stop-Usage "claude plugin update $id ran, but Claude Code doesn't say where agent-bridge is now: start a Claude Code session once (its hook finds it)" }
if ($rel -and (Get-Ver $new) -ne $rel.Substring(1)) { Stop-Usage "Claude Code installed agent-bridge $(Get-Ver $new), not the release $($rel.Substring(1)): look at it with claude plugin list" }
Set-Done (Get-Ver $new)
# The terminal command, on the new folder (what the session hook does at the next session, now)
try { & pwsh -NoProfile -File (Join-Path $new 'lib/integrate/integrate.ps1') install-cli --auto *> $null } catch { }
"Updated: agent-bridge $mine -> $(Get-Ver $new) ($id). The terminal command runs it now; Claude Code sessions open now load it after /reload-plugins."
