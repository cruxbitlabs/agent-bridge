# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# pwsh -File tests/windows-setup.ps1: agent-bridge setup and uninstall from the PowerShell client, in temp folders
# (USERPROFILE, LOCALAPPDATA, the user PATH in a file), with stand-in CLIs: never this user's own profile or registry.
$ErrorActionPreference = 'Continue'
$R = Split-Path -Parent $PSScriptRoot
$T = Join-Path ([IO.Path]::GetTempPath()) ('absetup-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
New-Item -ItemType Directory -Force "$T/home", "$T/la", "$T/bin" | Out-Null
foreach ($b in 'claude', 'codex', 'agy') { [IO.File]::WriteAllText("$T/bin/$b.cmd", "@echo $b %*>> `"$T\calls`"`r`n") }
$pw = (Get-Process -Id $PID).Path
$pass = 0; $fail = 0
function Ok($m) { $script:pass++; "ok    $m" }; function Bad($m, $o) { $script:fail++; "FAIL  $m"; @($o) | Select-Object -Last 6 | ForEach-Object { "      $_" } }
# (set here, before each child pwsh starts: its $HOME comes from USERPROFILE at startup)
$env:USERPROFILE = "$T/home"; $env:HOME = "$T/home"; $env:LOCALAPPDATA = "$T/la"; $env:CLAUDE_CONFIG_DIR = "$T/home/.claude"; $env:XDG_CONFIG_HOME = $null
$env:AGENT_BRIDGE_PATH_TARGET = "file:$T/userpath.txt"; $env:PATH = "$T\bin;$(Split-Path $pw);C:\Windows\System32"; $env:AGENT_BRIDGE_SETUP_INPUT = '-'; $env:AGENT_BRIDGE_CONFIG = $null
function S([string]$in) { @($in | & $pw -NoProfile -File "$R/bin/agent-bridge.ps1" @args 2>&1 | ForEach-Object { "$_" }) }
$x = S "y`nn`nn`n" setup
if (($x -join "`n") -match 'Install the agent-bridge plugin in Claude Code' -and ($x -join "`n") -match 'Codex: left as it is' -and ($x -join "`n") -match 'Antigravity: left as it is') { Ok 'setup asks about each CLI found (claude, codex, agy)' } else { Bad 'setup asks' $x }
$calls = if (Test-Path "$T/calls") { Get-Content "$T/calls" } else { @() }
if (($calls -join '|') -match 'claude plugin marketplace add cruxbitlabs/agent-bridge\|claude plugin install agent-bridge@cruxbitlabs') { Ok 'a yes for Claude Code adds the marketplace, installs the plugin' } else { Bad 'claude calls' $calls }
$a = Get-Content "$T/home/.config/agent-bridge/setup.json" -Raw | ConvertFrom-Json
if ($a.claude -eq 'yes' -and $a.codex -eq 'no' -and $a.antigravity -eq 'no' -and -not $a.gemini) { Ok 'the answers are remembered (and only for what was found)' } else { Bad 'answers' $a }
$x = S '' setup
if (($x -join "`n") -match 'Codex: no \(answered before' -and -not (($x -join "`n") -match '\[Y/n\]')) { Ok 'a second run asks nothing' } else { Bad 'second run' $x }
[void](S '' setup --forget codex); $x = S "y`n" setup
if (($x -join "`n") -match 'Wire agent-bridge into Codex' -and (Test-Path "$T/home/.agents/skills/agent-bridge")) { Ok '--forget asks again; a yes runs integrate (the skill is in ~/.agents/skills)' } else { Bad 'forget + yes' $x }
$x = S '' setup --status
if (($x -join "`n") -match 'codex\s+\S+codex\.cmd\s+answer: yes\s+skill: yes' -and ($x -join "`n") -match 'gemini\s+not found') { Ok 'setup --status: found, answer, wired' } else { Bad 'status' $x }
# a stale PATH entry is reported, and install-cli --fix takes only it away
[IO.File]::WriteAllText("$T/userpath.txt", "C:\Windows;C:\gone\agent-bridge\bin")
$x = S '' setup --status
if (($x -join "`n") -match 'stale: C:\\gone\\agent-bridge\\bin') { Ok 'setup --status reports a stale agent-bridge PATH entry' } else { Bad 'stale' $x }
[void](S '' install-cli --fix)
if ((Get-Content "$T/userpath.txt" -Raw).Trim() -eq 'C:\Windows') { Ok 'install-cli --fix removes it, and nothing else' } else { Bad 'fix' (Get-Content "$T/userpath.txt" -Raw) }
# uninstall: nothing without a yes, then everything it lists
[void](S '' install-cli)
$x = S "n`n" uninstall
if (($x -join "`n") -match "Codex \(integrate codex --uninstall\)" -and ($x -join "`n") -match 'nothing removed' -and (Test-Path "$T/home/.agents/skills/agent-bridge")) { Ok 'uninstall lists what it takes back, and a no removes nothing' } else { Bad 'uninstall no' $x }
$x = @('' | & cmd.exe /d /c "`"$T\la\agent-bridge\bin\agent-bridge.cmd`" uninstall --yes 2>&1" | ForEach-Object { "$_" }); $ec = $LASTEXITCODE
if ($ec -eq 0 -and ($x -join "`n") -notmatch 'batch file cannot be found') { Ok 'uninstall through the .cmd itself: exit 0, and no "batch file cannot be found"' } else { Bad "uninstall via .cmd (exit $ec)" $x }
if (-not (Test-Path "$T/home/.agents/skills/agent-bridge") -and -not (Test-Path "$T/la/agent-bridge/bin/agent-bridge.cmd") -and -not (Test-Path "$T/home/.config/agent-bridge/setup.json") -and ((Get-Content "$T/userpath.txt" -Raw) -notmatch 'agent-bridge')) { Ok 'uninstall --yes: the wiring, the command, its PATH entry and the answers are gone' } else { Bad 'uninstall yes' $x }
New-Item -ItemType Directory -Force "$T/home/.config/agent-bridge" | Out-Null; '{"peers":{"mac":{}}}' | Set-Content "$T/home/.config/agent-bridge/peers.json"
$x = S '' uninstall --purge --yes
if (($x -join "`n") -match 'agent-bridge unpair mac' -and (Test-Path "$T/home/.config/agent-bridge/peers.json")) { Ok '--purge stops while there are peers, and says to unpair them' } else { Bad 'purge peers' $x }
Remove-Item -Recurse -Force $T -ErrorAction SilentlyContinue
"$pass passed, $fail failed"
if ($fail) { exit 1 }
