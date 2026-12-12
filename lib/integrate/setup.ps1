# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge setup and uninstall from the PowerShell client (the twin of setup.sh; see it for the whole story).
#
#   agent-bridge setup [--yes]              for each agent CLI on this machine, ask once whether to wire agent-bridge in
#   agent-bridge setup --status             what's here, what you answered, what's wired, which copy the command runs
#   agent-bridge setup --forget <cli>       ask about <cli> again next time
#   agent-bridge uninstall [--yes] [--dry-run] [--purge]
#
# On Windows, install.ps1's releases, current.txt and the command (bin\) share %LOCALAPPDATA%\agent-bridge with your
# mail and logs: uninstall takes only the first three; --purge lists the rest first.
$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot; $Plugin = (Resolve-Path -LiteralPath (Join-Path $Here '../..')).Path
$Pwsh = (Get-Process -Id $PID).Path
function Stop-Usage([string]$m) { . (Join-Path $PSScriptRoot '../ui/ui.ps1'); if (-not (Write-UiErr $m)) { [Console]::Error.WriteLine("agent-bridge: $m") }; exit 2 }
. (Join-Path $Plugin 'lib/ui/ui.ps1'); if ([Console]::IsErrorRedirected) { $script:UI = $false }   # how setup looks in a console; piped, the plain lines
$Usage = 'setup [--yes] | setup --status | setup --forget <cli> | uninstall [--yes] [--dry-run] [--purge]'
$What = if ($args.Count) { [string]$args[0] } else { '' }
$Mode = 'run'; $Yes = $false; $Purge = $false; $Dry = $false; $Forget = ''
$rest = @($args | Select-Object -Skip 1)
for ($i = 0; $i -lt $rest.Count; $i++) {
    switch ([string]$rest[$i]) {
        { $_ -in '--yes', '-y' } { $Yes = $true } '--status' { $Mode = 'status' } '--dry-run' { $Dry = $true } '--purge' { $Purge = $true }
        '--forget' { $Mode = 'forget'; $i++; $Forget = if ($i -lt $rest.Count) { [string]$rest[$i] } else { '' }; if (-not $Forget) { Stop-Usage 'setup --forget <cli>' } }
        default { Stop-Usage $Usage }
    }
}

$CfgDir = Join-Path $(if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }) 'agent-bridge'; $SJ = Join-Path $CfgDir 'setup.json'
$OnWindows = $IsWindows
$Data = if ($OnWindows) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } else { Join-Path $(if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { Join-Path $HOME '.local/share' }) 'agent-bridge' }
$State = if ($OnWindows) { $Data } else { Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }) 'agent-bridge' }
$CDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
$Clis = 'claude', 'codex', 'gemini', 'grok', 'antigravity'
$Label = @{ claude = 'Claude Code'; codex = 'Codex'; gemini = 'Gemini CLI'; grok = 'Grok Build'; antigravity = 'Antigravity' }
$Bins = @{ claude = @('claude'); codex = @('codex'); gemini = @('gemini'); grok = @('grok'); antigravity = @('agy', 'antigravity') }
$HomeOf = @{ claude = $CDir; codex = "$HOME/.codex"; gemini = "$HOME/.gemini/settings.json"; grok = "$HOME/.grok"; antigravity = "$HOME/.gemini/config" }
function Get-VerOf([string]$Root) { try { [string]([IO.File]::ReadAllText((Join-Path $Root '.claude-plugin/plugin.json')) | ConvertFrom-Json).version } catch { '' } }
function Find-Bin([string]$c) { foreach ($b in $Bins[$c]) { $g = Get-Command $b -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1; if ($g) { return $g.Source } }; $null }
function Find-Cli([string]$c) { $b = Find-Bin $c; if ($b) { $b } elseif (Test-Path -LiteralPath $HomeOf[$c]) { $HomeOf[$c] } else { $null } }

# The answers
function Get-Answers { try { $o = [IO.File]::ReadAllText($SJ) | ConvertFrom-Json -AsHashtable; if ($o -is [Collections.IDictionary]) { $o } else { @{} } } catch { @{} } }
function Set-Answer([string]$c, [string]$v) {   # ('' forgets)
    $o = Get-Answers; if ($v) { $o[$c] = $v } else { $o.Remove($c) }
    [void](New-Item -ItemType Directory -Force $CfgDir); $t = "$SJ.tmp-$PID"; [IO.File]::WriteAllText($t, ($o | ConvertTo-Json)); Move-Item -LiteralPath $t -Destination $SJ -Force
}

# Asking: on this console; AGENT_BRIDGE_SETUP_INPUT=- reads stdin (the tests). Redirected input and no -: nobody to ask.
$CanAsk = $env:AGENT_BRIDGE_SETUP_INPUT -eq '-' -or -not [Console]::IsInputRedirected
function Ask([string]$q, [string]$def = 'y') {   # 0 yes, 1 no, 2 nobody to ask
    if ($Yes) { return 0 }
    if (-not $CanAsk) { return 2 }
    if ($script:UI) { Write-UiQ $q; [Console]::Error.Write("    $(Get-UiC 2 $(if ($def -eq 'y') { 'Type y or n (just Enter means yes):' } else { 'Type y or n (just Enter means no):' })) ") }
    else { [Console]::Error.Write("$q $(if ($def -eq 'y') { '[Y/n]' } else { '[y/N]' }) ") }
    $a = if ($env:AGENT_BRIDGE_SETUP_INPUT -eq '-') { [Console]::In.ReadLine() } else { Read-Host }
    if ($null -eq $a) { [Console]::Error.WriteLine(''); return 2 }
    switch -Regex ($a.Trim()) { '^(?i)y(es)?$' { 0 } '^(?i)no?$' { 1 } '^$' { if ($def -eq 'y') { 0 } else { 1 } } default { 1 } }
}

# Claude Code: the plugin
function Test-ClaudePlugin {
    if ("$Plugin\".Replace('/', '\').StartsWith("$CDir\plugins\".Replace('/', '\'), [StringComparison]::OrdinalIgnoreCase)) { return $true }
    try { $ip = [IO.File]::ReadAllText("$CDir/plugins/installed_plugins.json") | ConvertFrom-Json -AsHashtable; @($ip.plugins.Keys | Where-Object { $_ -like 'agent-bridge@*' }).Count -gt 0 } catch { $false }
}
function Show-ClaudeByHand { '  in Claude Code: /plugin marketplace add cruxbitlabs/agent-bridge, then /plugin install agent-bridge@cruxbitlabs' }
function Install-ClaudePlugin {
    if (Test-ClaudePlugin) { 'Claude Code: the agent-bridge plugin is installed already'; return }
    $cb = Find-Bin 'claude'; if (-not $cb) { 'Claude Code: no claude command here (an IDE-only install?):'; Show-ClaudeByHand; return }
    $km = try { [IO.File]::ReadAllText("$CDir/plugins/known_marketplaces.json") | ConvertFrom-Json -AsHashtable } catch { @{} }
    if (-not ($km -is [Collections.IDictionary] -and $km.ContainsKey('cruxbitlabs'))) {
        'Claude Code: claude plugin marketplace add cruxbitlabs/agent-bridge'
        $null | & $cb plugin marketplace add cruxbitlabs/agent-bridge
        if ($LASTEXITCODE) { "Claude Code: that didn't work (offline?):"; Show-ClaudeByHand; return }
    }
    'Claude Code: claude plugin install agent-bridge@cruxbitlabs'
    $null | & $cb plugin install agent-bridge@cruxbitlabs
    if ($LASTEXITCODE) { "Claude Code: that didn't work:"; Show-ClaudeByHand }
}
# integrate.ps1 in its own pwsh (its variables are its own), in this console: no window
function Invoke-Integrate { $null | & $Pwsh -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Here 'integrate.ps1') @args }
function Set-Wired([string]$c) {
    if ($c -eq 'claude') { Install-ClaudePlugin; return }
    if (-not (Test-Path -LiteralPath $HomeOf[$c])) { "$($Label[$c]): $($HomeOf[$c]) isn't there yet (it hasn't been run here): integrate makes what agent-bridge needs" }
    if ($script:UI) { Invoke-Integrate integrate $c 2>&1 | ForEach-Object { "$_" } } else { Invoke-Integrate integrate $c | Out-Host }
    if ($LASTEXITCODE) { "$($Label[$c]): integrate didn't finish (above): agent-bridge integrate $c tries again" }
}

# Which copy this is: what installed it decides what updates and removes it
function Get-SourceOf([string]$p) {
    $n = { param($x) ($x.Replace('/', '\').TrimEnd('\') + '\') }
    $rel = Join-Path $Data 'releases'
    if ((Test-Path -LiteralPath $rel) -and (& $n $p).StartsWith((& $n (Resolve-Path -LiteralPath $rel).Path), [StringComparison]::OrdinalIgnoreCase)) { return $(if ($OnWindows) { 'install.ps1' } else { 'install.sh' }) }
    if ((& $n $p).StartsWith((& $n $CDir) + 'plugins\', [StringComparison]::OrdinalIgnoreCase)) { return 'Claude Code plugin' }
    if ($p -match '[\\/]scoop[\\/]apps[\\/]') { return 'Scoop' }
    if ($p -match '[\\/](Cellar|homebrew|linuxbrew)[\\/]') { return 'Homebrew' }
    if (Test-Path -LiteralPath (Join-Path $p '.git')) { 'git clone' } else { 'other' }
}
function Get-IntegrateStatus { $s = @(Invoke-Integrate integrate --status); $m = @{}; foreach ($l in $s) { if ("$l" -match '^(\S+)\s+(skill: .*)$') { $m[$Matches[1]] = $Matches[2] } }; $m }

switch ($What) {
    'setup' {
        if ($Mode -eq 'forget') {
            if ($Forget -notin $Clis) { Stop-Usage "setup --forget <$($Clis -join '|')>" }
            Set-Answer $Forget ''; "agent-bridge setup asks about $($Label[$Forget]) again next time"; exit 0
        }
        if ($Mode -eq 'status' -and $script:UI) {
            Write-UiHead 'agent-bridge setup' "v$(Get-VerOf $Plugin)$(Get-UiDot)$(Get-SourceOf $Plugin)"
            $st = Get-IntegrateStatus
            foreach ($c in $Clis) {
                $w = Find-Cli $c; $n = Get-UiC 1 $Label[$c].PadRight(12)
                if (-not $w) { Out-Line "  $(Get-UiG todo) $n  $(Get-UiC 2 'not on this machine')"; continue }
                $on = if ($c -eq 'claude') { Test-ClaudePlugin } else { $st[$c] -match 'skill: yes' }
                if ($on) { Out-Line "  $(Get-UiG done) $n  connected      $(Get-UiC 2 $w)" } else { Out-Line "  $(Get-UiG warn) $n  $(Get-UiC 33 'not connected')  $(Get-UiC 2 $w)" }
            }
            Out-Line ''
            foreach ($l in @(Invoke-Integrate install-cli --status)) { if ("$l" -match '^(current|link|on PATH|stale):') { Write-UiWrap 2 "$l" } }
            Out-Line ''; exit 0
        }
        if ($Mode -eq 'status') {
            "agent-bridge $(Get-VerOf $Plugin), from $Plugin ($(Get-SourceOf $Plugin))"
            foreach ($l in @(Invoke-Integrate install-cli --status)) { if ("$l" -match '^(current|link|on PATH|stale):') { "$l" } }
            $st = Get-IntegrateStatus; $ans = Get-Answers
            foreach ($c in $Clis) {
                $w = Find-Cli $c; $a = if ($ans[$c]) { $ans[$c] } else { 'not asked' }
                $wired = if ($c -eq 'claude') { "plugin: $(if (Test-ClaudePlugin) { 'installed' } else { 'not installed' })" } else { $st[$c] }
                '{0,-12} {1,-34} answer: {2,-9} {3}' -f $c, $(if ($w) { $w } else { 'not found' }), $a, $wired
            }
            exit 0
        }
        $any = $false; $asked = $false; $nobody = $false; $again = $false; $ans = Get-Answers
        if ($script:UI) { Write-UiHead 'Set up agent-bridge' 'in the agent tools on this machine' }
        foreach ($c in $Clis) {
            $w = Find-Cli $c; if (-not $w) { continue }; $any = $true
            if ($ans[$c] -and -not $Yes -and $script:UI) {
                if ($ans[$c] -ceq 'yes') { Write-UiCheck ok "$($Label[$c]): you said yes before" } else { Out-Line "  $(Get-UiG todo) $($Label[$c])  $(Get-UiC 2 'you said no before')" }
                $again = $true; continue
            }
            if ($ans[$c] -and -not $Yes) { "$($Label[$c]): $($ans[$c]) (answered before; agent-bridge setup --forget $c asks again)"; continue }
            $q = if ($c -eq 'claude') { "Install the agent-bridge plugin in Claude Code ($w)?" } else { "Wire agent-bridge into $($Label[$c]) ($w)?" }
            if ($script:UI) { $q = "Connect agent-bridge to $($Label[$c])?"; if (-not $Yes) { Out-Line ''; Write-UiWrap 4 "found at $w" } }
            switch (Ask $q) {
                0 { Set-Answer $c 'yes'; $asked = $true; if ($script:UI) { Out-Line ''; Set-Wired $c | ForEach-Object { Write-UiWrap 4 "$_" } } else { Set-Wired $c } }
                1 { Set-Answer $c 'no'; $asked = $true; if ($script:UI) { Out-Line "  $(Get-UiG todo) $($Label[$c]): skipped, nothing changed" } else { "$($Label[$c]): left as it is" } }
                default { $nobody = $true }
            }
        }
        if ($script:UI) {
            Out-Line ''
            if (-not $any) { Write-UiLine warn 'No agent tools found here'; Write-UiWrap 4 'Looked for Claude Code, Codex, Gemini CLI, Grok Build and Antigravity. The agent-bridge command works on its own.' '0' }
            elseif ($nobody) { Write-UiLine warn 'Nothing was connected'; Write-UiWrap 4 'There was no terminal to ask on. Run agent-bridge setup in a terminal, or agent-bridge setup --yes.' '0' }
            else { Write-UiLine ok 'Setup is done'; Out-Line ''; Write-UiTitle 'What next'; Write-UiCmd 'agent-bridge setup --status' "see what's connected" 34; if ($again) { Write-UiCmd 'agent-bridge setup --forget <cli>' 'be asked about a tool again' 34 }; Write-UiCmd 'agent-bridge pair' 'connect another machine' 34 }
            Out-Line ''; exit 0
        }
        if (-not $any) { 'agent-bridge setup: no agent CLI found here (Claude Code, Codex, Gemini CLI, Grok Build, Antigravity); the command works on its own' }
        if ($nobody) { 'agent-bridge setup: no terminal to ask on, so nothing was wired: run agent-bridge setup in a terminal (or setup --yes)' }
        if ($asked) { 'agent-bridge setup: done (agent-bridge setup --status shows it all)' }
        exit 0
    }
    'uninstall' {
        $src = Get-SourceOf $Plugin
        $st = Get-IntegrateStatus
        $wired = @(foreach ($c in 'codex', 'gemini', 'grok', 'antigravity') { if ($st[$c] -match 'skill: yes|hooks: yes|commands: [1-9]') { $c } })
        $rel = Join-Path $Data 'releases'
        if ($script:UI) { Write-UiHead 'Uninstall agent-bridge' 'from this machine'; Write-UiTitle 'This will be removed' } else { 'agent-bridge uninstall takes back, on this machine:' }
        foreach ($c in $wired) { "  - agent-bridge's wiring in $($Label[$c]) (integrate $c --uninstall)" }
        '  - the agent-bridge command and the PATH entry install-cli added (install-cli --uninstall)'
        if (Test-Path -LiteralPath $rel) { "  - the releases $(if ($OnWindows) { 'install.ps1' } else { 'install.sh' }) keeps ($rel)" }
        if (Test-Path -LiteralPath $SJ) { "  - setup's answers ($SJ)" }
        $keys = @(); $purgeDirs = @()
        if ($Purge) {
            $peers = @(try { @(([IO.File]::ReadAllText((Join-Path $CfgDir 'peers.json')) | ConvertFrom-Json -AsHashtable).peers.Keys) } catch { })
            if ($peers.Count) {
                [Console]::Error.WriteLine('--purge: you still have peers; unpair each first, so no key of theirs stays trusted here:')
                foreach ($p in $peers) { [Console]::Error.WriteLine("  agent-bridge unpair $p") }; exit 1
            }
            $keys = @(Get-ChildItem -LiteralPath (Join-Path $HOME '.ssh') -Filter 'agent_bridge_*' -File -ErrorAction SilentlyContinue | ForEach-Object FullName)
            $purgeDirs = @($CfgDir, $State | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -Unique)
            '  and with --purge, your agent-bridge data too:'
            foreach ($d in $purgeDirs) { "  - $d$(if ($d -eq $CfgDir) { ' (configuration)' } else { ' (mail, logs, activity)' })" }
            foreach ($k in $keys) { "  - $k" }
        } else { '  (your configuration, keys, mail and pairings stay: --purge lists those too)' }
        switch ($src) {
            'Claude Code plugin' { '  The Claude Code plugin itself stays: claude plugin uninstall agent-bridge@cruxbitlabs removes it.' }
            'Scoop' { "  Scoop's copy stays: scoop uninstall agent-bridge removes it." }
            'Homebrew' { "  Homebrew's copy stays: brew uninstall agent-bridge removes it." }
            'git clone' { "  This git clone ($Plugin) stays." }
        }
        if ($src -ne 'Claude Code plugin' -and (Test-ClaudePlugin)) { '  The Claude Code plugin stays too: claude plugin uninstall agent-bridge@cruxbitlabs removes it.' }
        if ($Dry) { exit 0 }
        if ($script:UI) { Out-Line '' }
        switch (Ask $(if ($script:UI) { 'Remove agent-bridge from this machine?' } else { 'Go ahead?' }) 'n') { 0 { } 1 { if ($script:UI) { Out-Line ''; Out-Line "  $(Get-UiG todo) Nothing was removed"; Out-Line '' } else { 'nothing removed' }; exit 0 } default { Stop-Usage 'no terminal to ask on: agent-bridge uninstall --yes' } }
        foreach ($c in $wired) { Invoke-Integrate integrate $c --uninstall | Out-Host; if ($LASTEXITCODE) { "($($Label[$c]): integrate $c --uninstall didn't finish)" } }
        Invoke-Integrate install-cli --uninstall | Where-Object { "$_" -notlike '(other agent CLIs*' } | Out-Host
        Remove-Item -LiteralPath $SJ -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $rel) {
            "remove $rel"
            Remove-Item -LiteralPath $rel -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $rel) { "(some of $rel is in use: close what runs it, then remove the folder)" }
        }
        if ($Purge) {
            foreach ($d in $purgeDirs) { "remove $d"; Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
            foreach ($k in $keys) { "remove $k"; Remove-Item -LiteralPath $k -Force -ErrorAction SilentlyContinue }
            # (the off switch install-cli --uninstall wrote lives there too: kept while a Claude Code plugin would put the command back)
            if ($OnWindows -and (Test-ClaudePlugin)) { [void](New-Item -ItemType Directory -Force $Data); [IO.File]::WriteAllText((Join-Path $Data 'no-cli'), '') }
        }
        if ($script:UI) { Out-Line ''; Write-UiLine ok 'agent-bridge is uninstalled'; Write-UiWrap 4 'Open a new terminal: this one still remembers the old command.'; Out-Line ''; exit 0 }
        'agent-bridge is uninstalled from this machine (open a new terminal: the old PATH stays in this one)'
        exit 0
    }
    default { Stop-Usage $Usage }
}
