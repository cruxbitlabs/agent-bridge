# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge integrate, PowerShell 7 (the twin of integrate.sh): make agent-bridge usable from another agent CLI on
# this machine. The owner runs it: it changes that CLI's own files, and prints every one.
#
#   agent-bridge integrate <codex|antigravity|gemini|grok> [--dry-run] | <cli> --uninstall | --status
#
# The same as integrate.sh, with two differences on Windows: the skill is copied (links need administrator rights or
# developer mode there; run integrate again after updating the plugin), and the CLI goes on PATH as
# %LOCALAPPDATA%\agent-bridge\bin\agent-bridge.cmd, that folder added to the user's PATH.
$ErrorActionPreference = 'Stop'
$Plugin = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$OnWindows = $IsWindows -or $env:OS -eq 'Windows_NT'
function Stop-Usage([string]$m) { [Console]::Error.WriteLine("agent-bridge: $m"); exit 2 }
$cli = ''; $mode = 'install'
foreach ($a in $args) { switch ($a) { '--dry-run' { $mode = 'dry' } '--uninstall' { $mode = 'uninstall' } '--status' { $mode = 'status' } default { if ($a.StartsWith('-')) { Stop-Usage 'integrate <codex|antigravity|gemini|grok> [--dry-run|--uninstall] | integrate --status' }; $cli = $a } } }
$H = $HOME
function Get-SkillsDir([string]$c) { switch ($c) { 'codex' { "$H/.agents/skills" } 'antigravity' { "$H/.gemini/config/skills" } 'gemini' { "$H/.gemini/skills" } 'grok' { "$H/.grok/skills" } } }
function Get-HookFile([string]$c) { switch ($c) { 'codex' { "$H/.codex/hooks.json" } 'gemini' { "$H/.gemini/settings.json" } 'grok' { "$H/.grok/hooks/agent-bridge.json" } default { '' } } }
$Mark = '.agent-bridge-integrate'
function Say-Did([string]$m) { if ($mode -eq 'dry') { "would: $m" } else { $m } }
function Write-Text([string]$Path, [string]$Text) { [void](New-Item -ItemType Directory -Force (Split-Path $Path)); [IO.File]::WriteAllText($Path, $Text) }
function Get-HookCmd([string]$ev, [string]$c) {
    if ($OnWindows) { "pwsh -NoProfile -File `"$Plugin\bin\agent-bridge.ps1`" hook $ev --agent $c" } else { "`"$Plugin/bin/agent-bridge`" hook $ev --agent $c" }
}
function Get-Hooks([string]$c) {
    $e = { param($cmd, [bool]$m) $x = [ordered]@{ hooks = @([ordered]@{ type = 'command'; command = $cmd }) }; if ($m) { $x = [ordered]@{ matcher = '*' } + $x }; , @($x) }
    switch ($c) {
        'codex' { [ordered]@{ PostToolUse = (& $e (Get-HookCmd tool codex) $true) } }
        'gemini' { [ordered]@{ AfterTool = (& $e (Get-HookCmd tool gemini) $true); SessionStart = (& $e (Get-HookCmd session-start gemini) $false); SessionEnd = (& $e (Get-HookCmd session-end gemini) $false) } }
        'grok' { [ordered]@{ PostToolUse = (& $e (Get-HookCmd tool grok) $true); UserPromptSubmit = (& $e (Get-HookCmd prompt grok) $false); Stop = (& $e (Get-HookCmd stop grok) $false) } }
    }
}
# Our entries out of a hooks map (any command that runs an agent-bridge hook), everything else kept
function Remove-OurHooks($cfg) {
    if ($cfg.hooks -isnot [Collections.IDictionary]) { return $cfg }
    foreach ($k in @($cfg.hooks.Keys)) {
        if ($cfg.hooks[$k] -isnot [array] -and $cfg.hooks[$k] -isnot [Collections.IList]) { continue }
        $kept = @(foreach ($g in $cfg.hooks[$k]) {
            if ($g -is [Collections.IDictionary] -and $g.hooks) { $g.hooks = @($g.hooks | Where-Object { -not ([string]$_.command -match 'agent-bridge(\.ps1)?"? hook ') }); if ($g.hooks.Count) { $g } } else { $g } })
        if ($kept.Count) { $cfg.hooks[$k] = $kept } else { $cfg.hooks.Remove($k) }
    }
    $cfg
}
function Get-Front([string]$f) { $t = [IO.File]::ReadAllText($f); if ($t -match '(?s)^---\r?\n(.*?)\r?\n---\r?\n(.*)$') { @{ fm = $Matches[1]; body = $Matches[2] } } else { @{ fm = ''; body = $t } } }
function Get-Desc([string]$fm) { if ($fm -match '(?m)^description: (.*)$') { $Matches[1].Trim() } else { '' } }

if ($mode -eq 'status') {
    "agent-bridge on PATH: $(if (Get-Command agent-bridge -ErrorAction SilentlyContinue) { (Get-Command agent-bridge).Source } else { 'no' })"
    foreach ($c in 'codex', 'antigravity', 'gemini', 'grok') {
        $sd = Get-SkillsDir $c; $hf = Get-HookFile $c
        $n = @(Get-ChildItem -LiteralPath $sd -Directory -Filter 'agent-bridge-*' -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName $Mark) }).Count
        '{0,-12} skill: {1}  commands: {2}  hooks: {3}' -f $c, $(if (Test-Path -LiteralPath "$sd/agent-bridge") { "yes ($sd/agent-bridge)" } else { 'no' }), $n,
            $(if (-not $hf) { 'none (format not settled)' } elseif ((Test-Path -LiteralPath $hf) -and ([IO.File]::ReadAllText($hf) -match 'agent-bridge(\.ps1)?\\?"? hook ')) { "yes ($hf)" } else { 'no' })
    }
    exit 0
}
if ($cli -notin 'codex', 'antigravity', 'gemini', 'grok') { Stop-Usage 'integrate <codex|antigravity|gemini|grok> [--dry-run|--uninstall] | integrate --status' }
$sd = Get-SkillsDir $cli; $hf = Get-HookFile $cli
$skillDst = Join-Path $sd 'agent-bridge'

if ($mode -eq 'uninstall') {
    if ((Test-Path -LiteralPath $skillDst) -and ((Get-Item -LiteralPath $skillDst -Force).LinkType -or (Test-Path -LiteralPath (Join-Path $skillDst $Mark)))) { Say-Did "remove $skillDst"; Remove-Item -LiteralPath $skillDst -Recurse -Force }
    foreach ($d in @(Get-ChildItem -LiteralPath $sd -Directory -Filter 'agent-bridge-*' -ErrorAction SilentlyContinue)) { if (Test-Path -LiteralPath (Join-Path $d.FullName $Mark)) { Say-Did "remove $($d.FullName)"; Remove-Item -LiteralPath $d.FullName -Recurse -Force } }
    if ($cli -eq 'gemini' -and (Test-Path -LiteralPath "$H/.gemini/commands/agent-bridge")) { Say-Did "remove $H/.gemini/commands/agent-bridge"; Remove-Item -LiteralPath "$H/.gemini/commands/agent-bridge" -Recurse -Force }
    if ($hf -and (Test-Path -LiteralPath $hf)) {
        if ($cli -eq 'grok') { Say-Did "remove $hf"; Remove-Item -LiteralPath $hf -Force }
        else { $c = try { [IO.File]::ReadAllText($hf) | ConvertFrom-Json -AsHashtable } catch { $null }; if ($c -is [Collections.IDictionary]) { Say-Did "remove agent-bridge's hooks from $hf"; [IO.File]::WriteAllText($hf, ((Remove-OurHooks $c) | ConvertTo-Json -Depth 30)) } }
    }
    '(agent-bridge on PATH stays: other CLIs may use it)'
    exit 0
}
$dry = $mode -eq 'dry'
# 1. On PATH
if ($OnWindows) {
    $bin = Join-Path $env:LOCALAPPDATA 'agent-bridge\bin'; $cmd = Join-Path $bin 'agent-bridge.cmd'
    Say-Did "write $cmd"
    if (-not $dry) { Write-Text $cmd "@echo off`r`npwsh -NoProfile -ExecutionPolicy Bypass -File `"$Plugin\bin\agent-bridge.ps1`" %*`r`nexit /b %ERRORLEVEL%`r`n" }
    $up = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not (@($up -split ';') -contains $bin)) { Say-Did "add $bin to your user PATH (new terminals see it)"; if (-not $dry) { [Environment]::SetEnvironmentVariable('Path', ($(if ($up) { "$up;" } else { '' }) + $bin), 'User') } }
} else {
    $lb = "$H/.local/bin"; $l = "$lb/agent-bridge"
    if (-not ((Test-Path -LiteralPath $l) -and (Get-Item -LiteralPath $l -Force).Target -eq "$Plugin/bin/agent-bridge")) {
        if ((Test-Path -LiteralPath $l) -and -not (Get-Item -LiteralPath $l -Force).LinkType) { Stop-Usage "$l exists and isn't a link: move it away first" }
        Say-Did "link $l -> $Plugin/bin/agent-bridge"; if (-not $dry) { [void](New-Item -ItemType Directory -Force $lb); [void](New-Item -ItemType SymbolicLink -Force -Path $l -Target "$Plugin/bin/agent-bridge") }
    }
}
# 2. The skill (a copy on Windows, a link elsewhere)
if ($OnWindows) {
    if ((Test-Path -LiteralPath $skillDst) -and -not (Test-Path -LiteralPath (Join-Path $skillDst $Mark))) { Stop-Usage "$skillDst exists and isn't agent-bridge's: move it away first" }
    Say-Did "copy the skill to $skillDst"
    if (-not $dry) { Remove-Item -LiteralPath $skillDst -Recurse -Force -ErrorAction SilentlyContinue; Copy-Item -Recurse -LiteralPath "$Plugin/skills/agent-bridge" -Destination $skillDst; [IO.File]::WriteAllText((Join-Path $skillDst $Mark), '') }
} elseif (-not ((Test-Path -LiteralPath $skillDst) -and (Get-Item -LiteralPath $skillDst -Force).Target -eq "$Plugin/skills/agent-bridge")) {
    if ((Test-Path -LiteralPath $skillDst) -and -not (Get-Item -LiteralPath $skillDst -Force).LinkType) { Stop-Usage "$skillDst exists and isn't a link: move it away first" }
    Say-Did "link $skillDst -> $Plugin/skills/agent-bridge"; if (-not $dry) { [void](New-Item -ItemType Directory -Force $sd); [void](New-Item -ItemType SymbolicLink -Force -Path $skillDst -Target "$Plugin/skills/agent-bridge") }
}
# 3. The slash commands
$cmds = @(Get-ChildItem -LiteralPath "$Plugin/commands" -Filter '*.md' -File | Sort-Object Name)
if ($cli -eq 'gemini') {
    $out = "$H/.gemini/commands/agent-bridge"; Say-Did "write $out/*.toml (/agent-bridge:<name>)"
    if (-not $dry) {
        Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($f in $cmds) { $x = Get-Front $f.FullName; $b = $x.body -replace '`\$ARGUMENTS`', '`{{args}}`' -replace '\$ARGUMENTS', '{{args}}' -replace '"""', '\"\"\"'
            Write-Text "$out/$($f.BaseName).toml" ("description = $(ConvertTo-Json (Get-Desc $x.fm))`nprompt = `"`"`"`n$b`n`"`"`"`n") }
    }
} else {
    Say-Did "write $sd/agent-bridge-<command>/SKILL.md for $(($cmds | ForEach-Object BaseName) -join ',')"
    if (-not $dry) {
        foreach ($d in @(Get-ChildItem -LiteralPath $sd -Directory -Filter 'agent-bridge-*' -ErrorAction SilentlyContinue)) { if (Test-Path -LiteralPath (Join-Path $d.FullName $Mark)) { Remove-Item -LiteralPath $d.FullName -Recurse -Force } }
        foreach ($f in $cmds) {
            $x = Get-Front $f.FullName; $r = "the user's request (what they wrote after the command)"
            $b = $x.body -replace '`\$ARGUMENTS` \(the user''s request[^)]*\)', $r -replace '`\$ARGUMENTS`', $r -replace '\$ARGUMENTS', "<the user's request>"
            $dir = Join-Path $sd "agent-bridge-$($f.BaseName)"
            Write-Text (Join-Path $dir 'SKILL.md') "---`nname: agent-bridge-$($f.BaseName)`ndescription: $(Get-Desc $x.fm) (agent-bridge)`ndisable-model-invocation: true`n---`n`n$b"
            [IO.File]::WriteAllText((Join-Path $dir $Mark), '')
        }
    }
}
# 4. The activity hooks
if (-not $hf) { "hooks: none for $cli (its hook format isn't settled yet); agent-bridge monitor shows what it does on peers, not its tool calls" }
else {
    $c = [ordered]@{}
    if (Test-Path -LiteralPath $hf) {
        $c = try { [IO.File]::ReadAllText($hf) | ConvertFrom-Json -AsHashtable } catch { $null }
        if ($c -isnot [Collections.IDictionary]) { Stop-Usage "$hf isn't a JSON object: not touching it" }
        if (-not (Test-Path -LiteralPath "$hf.agent-bridge.bak") -and -not $dry) { Copy-Item -LiteralPath $hf -Destination "$hf.agent-bridge.bak" }
    }
    Say-Did "add agent-bridge's activity hooks to $hf"
    if (-not $dry) {
        $c = Remove-OurHooks $c
        if ($c.hooks -isnot [Collections.IDictionary]) { $c.hooks = [ordered]@{} }
        $new = Get-Hooks $cli
        foreach ($k in $new.Keys) { $c.hooks[$k] = @(@($c.hooks[$k] | Where-Object { $_ }) + $new[$k]) }
        Write-Text $hf ($c | ConvertTo-Json -Depth 30)
    }
    switch ($cli) { 'codex' { 'next: trust them in Codex (/hooks)' } 'grok' { 'next: trust them in Grok (/hooks-trust)' } }
}
if ($cli -eq 'codex') { "note: Codex's default sandbox has no network: let agent-bridge run outside it when Codex asks (or allow network in its config); that's the owner's choice" }
"Done: start $cli in a project and ask it to run ``agent-bridge peers``."
