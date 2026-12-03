# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge integrate, PowerShell 7 (the twin of integrate.sh): make agent-bridge usable from another agent CLI on
# this machine. The owner runs it: it changes that CLI's own files, and prints every one.
#
#   agent-bridge integrate <codex|antigravity|gemini|grok> [--dry-run] | <cli> --uninstall | --status
#   agent-bridge install-cli [--dry-run | --uninstall | --status | --fix]  the CLI on your PATH (--fix: stale user PATH entries)
#   agent-bridge install-cli --auto                                      the same, quietly, from the plugin's session hook
#
# The same as integrate.sh, with these differences on Windows: the skill is copied (links need administrator rights or
# developer mode there; run integrate again after updating the plugin); install-cli writes
# %LOCALAPPDATA%\agent-bridge\bin\agent-bridge.cmd (and an "agent-bridge" for Git Bash), that folder added to the
# user's PATH, which run the plugin from the folder named in %LOCALAPPDATA%\agent-bridge\current.txt; the plugin's
# session hook keeps that file on the plugin's current folder when Claude Code updates it. As in integrate.sh, the
# session hook runs --auto while the command is missing, never over a file that isn't agent-bridge's, and never after
# --uninstall (the marker file no-cli, next to current.txt), until install-cli is run again.
$ErrorActionPreference = 'Stop'
$Plugin = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$OnWindows = $IsWindows -or $env:OS -eq 'Windows_NT'
if (-not $OnWindows) { $Plugin = (& sh -c 'cd "$1" && pwd -P' _ $Plugin) }   # its real folder, not a link to it
function Stop-Usage([string]$m) { [Console]::Error.WriteLine("agent-bridge: $m"); exit 2 }
$what = if ($args.Count) { [string]$args[0] } else { '' }   # "integrate" or "install-cli"
$cli = ''; $mode = 'install'
foreach ($a in @($args | Select-Object -Skip 1)) { switch ($a) { '--dry-run' { $mode = 'dry' } '--uninstall' { $mode = 'uninstall' } '--status' { $mode = 'status' } '--auto' { $mode = 'auto' } '--fix' { $mode = 'fix' } default { if ($a.StartsWith('-')) { Stop-Usage 'integrate <codex|antigravity|gemini|grok> [--dry-run|--uninstall] | integrate --status | install-cli [--dry-run|--uninstall|--status|--fix]' }; $cli = $a } } }
$H = $HOME
$dry = $mode -eq 'dry'
function Say-Did([string]$m) { if ($mode -eq 'dry') { "would: $m" } else { $m } }

# --- install-cli: the CLI on PATH, run from the plugin's current folder (kept there by the plugin's session hook) ---
$WrapperMark = 'written by agent-bridge install-cli'
if ($OnWindows) {
    $AbData = Join-Path $env:LOCALAPPDATA 'agent-bridge'; $CurFile = Join-Path $AbData 'current.txt'
    $CliBin = Join-Path $AbData 'bin'; $Wrapper = Join-Path $CliBin 'agent-bridge.cmd'; $ShWrapper = Join-Path $CliBin 'agent-bridge'
    $Cur = $null
} else {
    $Cur = "$(if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { "$H/.local/share" })/agent-bridge/current"
    $CliBin = "$H/.local/bin"; $Wrapper = "$CliBin/agent-bridge"
}
$NoCli = if ($OnWindows) { Join-Path $AbData 'no-cli' } else { "$(Split-Path $Cur)/no-cli" }   # install-cli --uninstall: the session hook stays away
# Not Windows: ~/.local/bin on the terminal's PATH through one marked line in the login shell's profile (as integrate.sh)
$ProfileMark = '# added by agent-bridge install-cli (agent-bridge install-cli --uninstall removes it)'
$ZDot = if ($env:ZDOTDIR) { $env:ZDOTDIR } else { $H }
function Get-ProfileFile {
    switch (Split-Path -Leaf ([string]$env:SHELL)) {
        'zsh' { "$ZDot/.zprofile" }
        'bash' { if (Test-Path -LiteralPath "$H/.bash_profile") { "$H/.bash_profile" } elseif (Test-Path -LiteralPath "$H/.bash_login") { "$H/.bash_login" } else { "$H/.profile" } }
        { $_ -in 'sh', 'dash', 'ksh' } { "$H/.profile" }
        default { '' }
    }
}
function Get-ProfilesWithLine { foreach ($f in "$ZDot/.zprofile", "$H/.bash_profile", "$H/.bash_login", "$H/.profile") { if ((Test-Path -LiteralPath $f) -and [IO.File]::ReadAllText($f).Contains($ProfileMark)) { $f } } }
function Test-PathHasBin {
    if (@($env:PATH -split ':') -contains $CliBin) { return $true }
    foreach ($f in "$ZDot/.zshenv", "$ZDot/.zprofile", "$ZDot/.zshrc", "$H/.bash_profile", "$H/.bash_login", "$H/.profile", "$H/.bashrc") {
        if ((Test-Path -LiteralPath $f) -and [IO.File]::ReadAllText($f) -match ('(\$HOME|\$\{HOME\}|~|' + [regex]::Escape($H) + ')/\.local/bin')) { return $true }
    }
    $false
}
function Test-Ours([string]$f) { (Test-Path -LiteralPath $f) -and -not (Get-Item -LiteralPath $f -Force).LinkType -and [IO.File]::ReadAllText($f).Contains($WrapperMark) }
function Get-CmdWrapper { "@echo off`r`nrem agent-bridge on your PATH ($WrapperMark; agent-bridge install-cli --uninstall removes it). It runs the`r`nrem plugin wherever Claude Code keeps it now: the plugin's session hook keeps current.txt pointing there.`r`nsetlocal`r`nset `"AB_ROOT=`"`r`nset /p AB_ROOT=<`"%LOCALAPPDATA%\agent-bridge\current.txt`"`r`nif not exist `"%AB_ROOT%\bin\agent-bridge.ps1`" (echo agent-bridge: no plugin at `"%AB_ROOT%`": start a Claude Code session once, or run install-cli from the plugin 1>&2& exit /b 2)`r`n(goto) 2>nul & pwsh -NoProfile -ExecutionPolicy Bypass -File `"%AB_ROOT%\bin\agent-bridge.ps1`" %*`r`n" }
# ((goto) ends the batch before pwsh runs, the line already expanded: pwsh's exit code is the command's, and cmd never
# reads this file again, so uninstall can remove it while it runs, without "The batch file cannot be found")
function Get-ShWrapper {
    if ($OnWindows) {   # for Git Bash, which doesn't run a .cmd by its bare name
        "#!/bin/sh`n# agent-bridge on your PATH for Git Bash ($WrapperMark)`nd=`"`$LOCALAPPDATA`"; command -v cygpath >/dev/null 2>&1 && d=`"`$(cygpath -u `"`$d`")`"`nr=`"`$(head -1 `"`$d/agent-bridge/current.txt`" 2>/dev/null | tr -d '\r')`"; command -v cygpath >/dev/null 2>&1 && [ -n `"`$r`" ] && r=`"`$(cygpath -u `"`$r`")`"`n[ -x `"`$r/bin/agent-bridge`" ] || { echo `"agent-bridge: no plugin at `$r: start a Claude Code session once, or run install-cli from the plugin`" >&2; exit 2; }`nexec `"`$r/bin/agent-bridge`" `"`$@`"`n"
    } else {
        "#!/bin/sh`n# agent-bridge on your PATH ($WrapperMark; agent-bridge install-cli --uninstall removes it). It runs`n# the plugin wherever Claude Code keeps it now: the plugin's session hook keeps the link below pointing there.`nc='$($Cur.Replace("'", "'\''"))'/bin/agent-bridge`n[ -x `"`$c`" ] || { echo `"agent-bridge: no plugin at `$c: start a Claude Code session once (its hook finds the plugin again), or run install-cli from the plugin`" >&2; exit 2; }`nexec `"`$c`" `"`$@`"`n"
    }
}
# The user PATH, edited in the registry as it is, so entries like %USERPROFILE%\bin stay unexpanded. Tests set
# AGENT_BRIDGE_PATH_TARGET=file:<path>, and then that file stands in for it: a test never writes this user's registry.
function Get-UserPathRaw {
    if ($env:AGENT_BRIDGE_PATH_TARGET -like 'file:*') { $f = $env:AGENT_BRIDGE_PATH_TARGET.Substring(5); return $(if (Test-Path -LiteralPath $f) { [IO.File]::ReadAllText($f).Trim() } else { '' }) }
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $false)
    try { [string]$k.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } finally { if ($k) { $k.Close() } }
}
function Set-UserPathRaw([string]$Raw) {
    if ($env:AGENT_BRIDGE_PATH_TARGET -like 'file:*') { [IO.File]::WriteAllText($env:AGENT_BRIDGE_PATH_TARGET.Substring(5), $Raw); return }
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try { $k.SetValue('Path', $Raw, [Microsoft.Win32.RegistryValueKind]::ExpandString) } finally { $k.Close() }
    [Environment]::SetEnvironmentVariable('AGENT_BRIDGE_PATH_CHANGED', '1', 'User'); [Environment]::SetEnvironmentVariable('AGENT_BRIDGE_PATH_CHANGED', $null, 'User')   # (tells open programs)
}
# (the same folder however it is written: case, a trailing \, %VARIABLES% expanded)
function Test-SameDir([string]$A, [string]$B) { $n = { param($x) [Environment]::ExpandEnvironmentVariables($x).TrimEnd('\', '/').Replace('/', '\') }; [string]::Equals((& $n $A), (& $n $B), [StringComparison]::OrdinalIgnoreCase) }
function Add-UserPath([string]$Dir) {
    $raw = Get-UserPathRaw
    if (@($raw -split ';' | Where-Object { $_ -and (Test-SameDir $_ $Dir) }).Count) { return $false }
    $new = $(if ($raw) { "$($raw.TrimEnd(';'));" } else { '' }) + $Dir
    if ($new.Length -gt 2047) { Stop-Usage "your user PATH would be $($new.Length) characters, past what Windows takes (2047): add $Dir to it yourself, or make room" }
    if ($dry) { return $true }
    Set-UserPathRaw $new
    $true
}
function Remove-UserPath([string]$Dir) {   # only that folder, the rest as it was
    $raw = Get-UserPathRaw
    $keep = @($raw -split ';' | Where-Object { $_ -and -not (Test-SameDir $_ $Dir) })
    if ($keep.Count -eq @($raw -split ';' | Where-Object { $_ }).Count) { return $false }
    if (-not $dry) { Set-UserPathRaw ($keep -join ';') }
    $true
}
# (user PATH entries of an agent-bridge that's gone: a test's or an old install's folder that isn't there any more)
function Get-StalePath { @((Get-UserPathRaw) -split ';' | Where-Object { $_ -match 'agent-bridge' -and -not (Test-Path -LiteralPath ([Environment]::ExpandEnvironmentVariables($_))) }) }
function Test-UserPathHas([string]$Dir) {   # in the user PATH in the registry: new terminals have it
    @((Get-UserPathRaw) -split ';' | Where-Object { $_ -and (Test-SameDir $_ $Dir) }).Count -gt 0
}
function Install-Cli {
    if (Test-Path -LiteralPath $NoCli) { Say-Did "remove $NoCli (the plugin's session hook keeps the command up to date again)"; if (-not $dry) { Remove-Item -LiteralPath $NoCli -Force } }
    foreach ($w in @($Wrapper) + $(if ($OnWindows) { @($ShWrapper) } else { @() })) {
        if ((Test-Path -LiteralPath $w) -and -not (Get-Item -LiteralPath $w -Force).LinkType -and -not (Test-Ours $w) -and -not ($OnWindows -and $w -eq $Wrapper -and [IO.File]::ReadAllText($w).Contains('agent-bridge.ps1'))) { Stop-Usage "$w exists and isn't agent-bridge's: move it away first" }
    }
    if ($OnWindows) {
        if (-not (Test-Path -LiteralPath $CurFile) -or [IO.File]::ReadAllText($CurFile).Trim() -ne $Plugin) { Say-Did "write $CurFile ($Plugin)"; if (-not $dry) { [void](New-Item -ItemType Directory -Force $AbData); [IO.File]::WriteAllText($CurFile, $Plugin) } }
        foreach ($x in @(@($Wrapper, (Get-CmdWrapper)), @($ShWrapper, (Get-ShWrapper)))) {
            if (-not (Test-Path -LiteralPath $x[0]) -or [IO.File]::ReadAllText($x[0]) -cne $x[1]) { Say-Did "write $($x[0])"; if (-not $dry) { [void](New-Item -ItemType Directory -Force $CliBin); [IO.File]::WriteAllText($x[0], $x[1]) } }
        }
        if (Add-UserPath $CliBin) { Say-Did "add $CliBin to your user PATH (new terminals see it)" }
    } else {
        $t = if (Test-Path -LiteralPath $Cur) { (Get-Item -LiteralPath $Cur -Force).LinkTarget } else { '' }
        if ($t -ne $Plugin) { Say-Did "link $Cur -> $Plugin"; if (-not $dry) { [void](New-Item -ItemType Directory -Force (Split-Path $Cur)); [void](New-Item -ItemType SymbolicLink -Force -Path $Cur -Target $Plugin) } }
        $text = Get-ShWrapper
        if (-not (Test-Ours $Wrapper) -or [IO.File]::ReadAllText($Wrapper) -cne $text) {
            Say-Did "write $Wrapper (runs $Cur/bin/agent-bridge)"
            if (-not $dry) { [void](New-Item -ItemType Directory -Force $CliBin); Remove-Item -LiteralPath $Wrapper -Force -ErrorAction SilentlyContinue; [IO.File]::WriteAllText($Wrapper, $text); & chmod 755 $Wrapper }
        }
        if (-not (Test-PathHasBin)) {
            $p = Get-ProfileFile
            if (-not $p) { "note: $CliBin isn't on your PATH: add it in your shell's profile (export PATH=`"`$HOME/.local/bin:`$PATH`"), then open a new terminal" }
            else { Say-Did "add $CliBin to your PATH in $p (new terminals see it)"; if (-not $dry) { [IO.File]::AppendAllText($p, "`nexport PATH=`"`$HOME/.local/bin:`$PATH`"  $ProfileMark`n") } }
        }
    }
}
if ($what -eq 'install-cli') {
    switch ($mode) {
        'status' {
            "plugin: $Plugin"
            if ($OnWindows) { "current: $(if (Test-Path -LiteralPath $CurFile) { "$CurFile -> $([IO.File]::ReadAllText($CurFile).Trim())" } else { 'none (agent-bridge install-cli makes it)' })" }
            else { "link: $(if (Test-Path -LiteralPath $Cur) { "$Cur -> $((Get-Item -LiteralPath $Cur -Force).LinkTarget)" } else { 'none (agent-bridge install-cli makes it)' })" }
            "command: $(if (Test-Ours $Wrapper) { $Wrapper } else { 'none (agent-bridge install-cli)' })"
            "on PATH: $(if (Get-Command agent-bridge -ErrorAction SilentlyContinue) { "yes ($((Get-Command agent-bridge).Source))" } elseif ($(if ($OnWindows) { Test-UserPathHas $CliBin } else { Test-PathHasBin })) { "in new terminals ($CliBin, from your shell's profile)" } else { 'no' })"
            if ($OnWindows) { foreach ($x in Get-StalePath) { "stale: $x is on your user PATH but isn't there any more (agent-bridge install-cli --fix takes it off)" } }
            "automatic: $(if (Test-Path -LiteralPath $NoCli) { 'off (install-cli --uninstall turned it off; agent-bridge install-cli turns it back on)' } else { "on (each Claude Code session puts the command in place when it's missing)" })"
        }
        'uninstall' {
            foreach ($w in @($Wrapper) + $(if ($OnWindows) { @($ShWrapper) } else { @() })) { if (Test-Ours $w) { Say-Did "remove $w"; if (-not $dry) { Remove-Item -LiteralPath $w -Force } } }
            if ($OnWindows) {
                if (Test-Path -LiteralPath $CurFile) { Say-Did "remove $CurFile"; if (-not $dry) { Remove-Item -LiteralPath $CurFile -Force } }
                if (Test-UserPathHas $CliBin) { Say-Did "remove $CliBin from your user PATH"; [void](Remove-UserPath $CliBin) }
            }
            elseif (Test-Path -LiteralPath $Cur) { Say-Did "remove $Cur"; if (-not $dry) { Remove-Item -LiteralPath $Cur -Force } }
            if (-not $OnWindows) {
                foreach ($p in @(Get-ProfilesWithLine)) {
                    Say-Did "remove the PATH line agent-bridge added to $p"
                    if (-not $dry) { [IO.File]::WriteAllLines($p, [string[]]@([IO.File]::ReadAllLines($p) | Where-Object { -not $_.Contains($ProfileMark) })) }
                }
            }
            if (-not (Test-Path -LiteralPath $NoCli)) { Say-Did "write $NoCli (Claude Code sessions leave the command out from now on; agent-bridge install-cli brings it back)"; if (-not $dry) { [void](New-Item -ItemType Directory -Force (Split-Path $NoCli)); [IO.File]::WriteAllText($NoCli, '') } }
            '(other agent CLIs set up with integrate use them too: run integrate <cli> --uninstall for those)'
        }
        'fix' {   # the user PATH entries Get-StalePath finds, and nothing else
            if (-not $OnWindows) { 'nothing to fix: install-cli --fix is for the user PATH on Windows'; break }
            $st = @(Get-StalePath); if (-not $st.Count) { 'nothing to fix'; break }
            foreach ($x in $st) { "remove $x from your user PATH (it isn't there any more)"; [void](Remove-UserPath $x) }
        }
        'auto' {   # from the plugin's session hook: quiet, and never in the owner's way
            # (one-way trust, kept by itself: a key here that only served as a way back goes; lib/pair/trust.ps1, logged)
            try { & (Join-Path $Plugin 'lib/pair/trust.ps1') --quiet *> $null } catch { }
            # (each machine keeps itself up to date: a signed release at most once a day, in the background; update.ps1 --self)
            try { Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Plugin 'lib/integrate/update.ps1'), '--self') -WindowStyle Hidden | Out-Null } catch { }
            if (Test-Path -LiteralPath $NoCli) { exit 0 }
            if ((Test-Path -LiteralPath $Wrapper) -and -not (Get-Item -LiteralPath $Wrapper -Force).LinkType -and -not (Test-Ours $Wrapper) -and -not ($OnWindows -and [IO.File]::ReadAllText($Wrapper).Contains('agent-bridge.ps1'))) { exit 0 }
            try { [void](Install-Cli *>&1) } catch { }
        }
        default { Install-Cli; if (-not $dry) { "Done: 'agent-bridge' runs this plugin from any terminal on this machine (agent-bridge pair, agent-bridge peers...)." } }
    }
    exit 0
}
function Get-SkillsDir([string]$c) { switch ($c) { 'codex' { "$H/.agents/skills" } 'antigravity' { "$H/.gemini/config/skills" } 'gemini' { "$H/.gemini/skills" } 'grok' { "$H/.grok/skills" } } }
function Get-HookFile([string]$c) { switch ($c) { 'codex' { "$H/.codex/hooks.json" } 'gemini' { "$H/.gemini/settings.json" } 'grok' { "$H/.grok/hooks/agent-bridge.json" } default { '' } } }
$Mark = '.agent-bridge-integrate'
function Write-Text([string]$Path, [string]$Text) { [void](New-Item -ItemType Directory -Force (Split-Path $Path)); [IO.File]::WriteAllText($Path, $Text) }
# Each hook runs the plugin through install-cli's command or link, so a plugin update doesn't break it
function Get-HookCmd([string]$ev, [string]$c) {
    if ($OnWindows) { "`"$Wrapper`" hook $ev --agent $c" } else { "`"$Cur/bin/agent-bridge`" hook $ev --agent $c" }
}
function Get-Hooks([string]$c) {
    $e = { param($cmd, [bool]$m) $x = [ordered]@{ hooks = @([ordered]@{ type = 'command'; command = $cmd }) }; if ($m) { $x = [ordered]@{ matcher = '*' } + $x }; , @($x) }
    # (pull: before each prompt, the mail that came since the session was last told, as its additionalContext)
    $e2 = { param($cmd, $cmd2) , @([ordered]@{ hooks = @([ordered]@{ type = 'command'; command = $cmd }, [ordered]@{ type = 'command'; command = $cmd2 }) }) }
    switch ($c) {
        # (Codex 0.172: PermissionRequest runs when it is about to ask its owner for approval; Stop when a turn ends)
        'codex' { [ordered]@{ PostToolUse = (& $e (Get-HookCmd tool codex) $true); PermissionRequest = (& $e (Get-HookCmd notify codex) $true)
                UserPromptSubmit = (& $e2 (Get-HookCmd prompt codex) (Get-HookCmd pull codex)); Stop = (& $e (Get-HookCmd stop codex) $false)
                SessionStart = (& $e (Get-HookCmd session-start codex) $false); SessionEnd = (& $e (Get-HookCmd session-end codex) $false) } }
        'gemini' { [ordered]@{ AfterTool = (& $e (Get-HookCmd tool gemini) $true); SessionStart = (& $e (Get-HookCmd session-start gemini) $false); SessionEnd = (& $e (Get-HookCmd session-end gemini) $false)
                BeforeAgent = (& $e (Get-HookCmd pull gemini) $true) } }
        'grok' { [ordered]@{ PostToolUse = (& $e (Get-HookCmd tool grok) $true); UserPromptSubmit = (& $e2 (Get-HookCmd prompt grok) (Get-HookCmd pull grok)); Stop = (& $e (Get-HookCmd stop grok) $false) } }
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
    '(agent-bridge on PATH stays: other CLIs may use it; agent-bridge install-cli --uninstall removes it)'
    exit 0
}
# 1. On PATH (install-cli)
Install-Cli
# 2. The skill (a copy on Windows, a link elsewhere)
if ($OnWindows) {
    if ((Test-Path -LiteralPath $skillDst) -and -not (Test-Path -LiteralPath (Join-Path $skillDst $Mark))) { Stop-Usage "$skillDst exists and isn't agent-bridge's: move it away first" }
    Say-Did "copy the skill to $skillDst"
    if (-not $dry) { Remove-Item -LiteralPath $skillDst -Recurse -Force -ErrorAction SilentlyContinue; Copy-Item -Recurse -LiteralPath "$Plugin/skills/agent-bridge" -Destination $skillDst; [IO.File]::WriteAllText((Join-Path $skillDst $Mark), '') }
} elseif (-not ((Test-Path -LiteralPath $skillDst) -and (Get-Item -LiteralPath $skillDst -Force).Target -eq "$Cur/skills/agent-bridge")) {
    if ((Test-Path -LiteralPath $skillDst) -and -not (Get-Item -LiteralPath $skillDst -Force).LinkType) { Stop-Usage "$skillDst exists and isn't a link: move it away first" }
    Say-Did "link $skillDst -> $Cur/skills/agent-bridge"; if (-not $dry) { [void](New-Item -ItemType Directory -Force $sd); [void](New-Item -ItemType SymbolicLink -Force -Path $skillDst -Target "$Cur/skills/agent-bridge") }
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
