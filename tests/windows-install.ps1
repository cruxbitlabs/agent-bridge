# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# pwsh -File tests/windows-install.ps1
param([string]$Root = (Split-Path -Parent $PSScriptRoot))
# install.ps1 end to end in temp folders (LOCALAPPDATA, USERPROFILE, the user PATH in a file), against a local repository
# whose tags are signed with a test key. Never this user's own registry or profile.
$ErrorActionPreference = 'Continue'
$T = Join-Path ([IO.Path]::GetTempPath()) ('abinst-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
$pass = 0; $fail = 0
function Ok($m) { $script:pass++; "ok    $m" }; function Bad($m, $o) { $script:fail++; "FAIL  $m"; @($o) | Select-Object -Last 4 | ForEach-Object { "      $_" } }
New-Item -ItemType Directory -Force "$T/src", "$T/la", "$T/home" | Out-Null
foreach ($f in @(git -C $Root ls-files) + 'install/install.ps1', 'install/install.sh') { $d = Join-Path "$T/src" $f; New-Item -ItemType Directory -Force (Split-Path $d) | Out-Null; Copy-Item -LiteralPath (Join-Path $Root $f) $d -Force }
$v = ([IO.File]::ReadAllText("$T/src/.claude-plugin/plugin.json") | ConvertFrom-Json).version
ssh-keygen -q -t ed25519 -N '' -C test -f "$T/key"
ssh-keygen -q -t ed25519 -N '' -C other -f "$T/other"
[IO.File]::WriteAllText("$T/signers", "tester namespaces=`"git`" $((Get-Content "$T/key.pub" -Raw).Trim().Split(' ')[0..1] -join ' ')`n")
git -C "$T/src" init -q; git -C "$T/src" add -A; git -C "$T/src" -c user.email=t@t -c user.name=t -c core.autocrlf=false commit -qm "release $v"
function Tag($key, $ver) { git -C "$T/src" tag -d "v$ver" *> $null; if ($key) { git -C "$T/src" -c gpg.format=ssh -c "user.signingkey=$key" -c user.email=t@t -c user.name=t tag -s "v$ver" -m "v$ver" } else { git -C "$T/src" tag -a "v$ver" -m "v$ver" }; Remove-Item -Recurse -Force "$T/repo.git" -ErrorAction SilentlyContinue; git clone -q --bare "$T/src" "$T/repo.git" }
Tag "$T/key" $v
$envs = @{ LOCALAPPDATA = "$T/la"; USERPROFILE = "$T/home"; AGENT_BRIDGE_REPO = "$T/repo.git"; AGENT_BRIDGE_TEST_SIGNERS = "$T/signers"; AGENT_BRIDGE_PATH_TARGET = "file:$T/userpath.txt"; AGENT_BRIDGE_CLI = 'off'; AGENT_BRIDGE_CONFIG = "$T/home/.config/agent-bridge/peers.json" }
function I { $s = ($envs.GetEnumerator() | ForEach-Object { "`$env:$($_.Key) = '$($_.Value)'; " }) -join ''; @(pwsh -NoProfile -Command "$s & '$T/src/install/install.ps1' -NoSetup $($args -join ' ')" 2>&1 | ForEach-Object { "$_" }) }
function AB { $s = ($envs.GetEnumerator() | ForEach-Object { "`$env:$($_.Key) = '$($_.Value)'; " }) -join ''; $c = [IO.File]::ReadAllText("$T/la/agent-bridge/current.txt").Trim(); @(pwsh -NoProfile -Command "$s & '$c/bin/agent-bridge.ps1' $($args -join ' ')" 2>&1 | ForEach-Object { "$_" }) }
$D = "$T/la/agent-bridge"
$x = I; if ($x -match "installed agent-bridge $v") { Ok "installs the signed release ($v)" } else { Bad 'install' $x }
if ([IO.File]::ReadAllText("$D/current.txt").Trim() -like "*releases*$v") { Ok "current.txt names releases\$v" } else { Bad 'current.txt' (Get-Content "$D/current.txt") }
if ((Test-Path "$D/bin/agent-bridge.cmd") -and (Get-Content "$D/bin/agent-bridge.cmd" -Raw) -match 'agent-bridge') { Ok 'the command is %LOCALAPPDATA%\agent-bridge\bin\agent-bridge.cmd' } else { Bad 'no .cmd' }
$up = if (Test-Path "$T/userpath.txt") { Get-Content "$T/userpath.txt" -Raw } else { '' }
if (@($up -split ';' | Where-Object { $_ -like "*agent-bridge\bin" -or $_ -like "*agent-bridge/bin" }).Count -eq 1) { Ok 'the user PATH (the test''s file) has the bin folder once' } else { Bad 'user PATH' $up }
$x = I -Force; $up = Get-Content "$T/userpath.txt" -Raw; if (@($up -split ';' | Where-Object { $_ -like '*agent-bridge*bin' }).Count -eq 1) { Ok 'a second run adds nothing twice' } else { Bad 'second run' $up }
$x = I -Update; if ($x -match "up to date \($v\)") { Ok '-Update: up to date' } else { Bad '-Update' $x }
Tag "$T/other" $v; Remove-Item -Recurse -Force "$D/releases/$v"; [IO.File]::WriteAllText("$D/current.txt", 'C:\nonexistent')
$x = I; if ($x -match "isn't signed by the release key") { Ok 'a tag signed by another key installs nothing' } else { Bad 'other key' $x }
if (-not (Test-Path "$D/releases/$v") -and -not (Get-ChildItem "$D/releases" -Force | Where-Object Name -like '.tmp*')) { Ok 'and leaves nothing behind' } else { Bad 'left behind' (Get-ChildItem "$D/releases" -Force).Name }
Tag '' $v; $x = I; if ($x -match "isn't signed by the release key") { Ok 'an unsigned tag installs nothing' } else { Bad 'unsigned' $x }
Tag "$T/key" $v; [IO.File]::WriteAllText("$D/current.txt", "$T/src")
$x = I; if ($x -match 'runs a git clone') { Ok "a git clone the command runs isn't replaced" } else { Bad 'dev clone' $x }
Remove-Item "$D/current.txt"; [void](I); $x = I -Version 0.1.0; if ($x -match 'older than 0.14.0') { Ok 'a -Version older than the first it installs (0.14.0) installs nothing' } else { Bad 'older' $x }
# a newer signed release: update --check sees it, update installs it through the installed copy's install.ps1
$p = [version]$v; $v2 = "$($p.Major).$($p.Minor).$($p.Build + 1)"
foreach ($f in '.claude-plugin/plugin.json', 'bin/agent-bridge.ps1', 'bin/agent-bridge') { $c = [IO.File]::ReadAllText("$T/src/$f"); [IO.File]::WriteAllText("$T/src/$f", $c.Replace("`"version`": `"$v`"", "`"version`": `"$v2`"").Replace("`$AbVersion = '$v'", "`$AbVersion = '$v2'").Replace("AB_VERSION=$v", "AB_VERSION=$v2")) }
git -C "$T/src" -c user.email=t@t -c user.name=t commit -qam "release $v2"; Tag "$T/key" $v2
$x = AB update --check; if ($x -match "$([regex]::Escape($v2)) is out") { Ok "update --check sees $v2" } else { Bad 'update --check' $x }
$x = AB update; if ($x -match "installed agent-bridge $([regex]::Escape($v2))") { Ok "update installs $v2, verified" } else { Bad 'update' $x }
$x = AB version; if ($x -match "agent-bridge $([regex]::Escape($v2))") { Ok 'and the command runs it' } else { Bad 'version after update' $x }
# uninstall's part for the PATH: only its folder leaves the user PATH
[IO.File]::WriteAllText("$T/userpath.txt", "C:\keep;%USERPROFILE%\bin;$D\bin")
$s = ($envs.GetEnumerator() | ForEach-Object { "`$env:$($_.Key) = '$($_.Value)'; " }) -join ''; $c = [IO.File]::ReadAllText("$D/current.txt").Trim()
[void](pwsh -NoProfile -Command "$s & '$c/lib/integrate/integrate.ps1' install-cli --uninstall" 2>&1)
if ((Get-Content "$T/userpath.txt" -Raw).Trim() -eq 'C:\keep;%USERPROFILE%\bin') { Ok 'install-cli --uninstall takes its folder off the user PATH, the rest as it was (unexpanded)' } else { Bad 'PATH after uninstall' (Get-Content "$T/userpath.txt" -Raw) }
Remove-Item -Recurse -Force $T -ErrorAction SilentlyContinue
"$pass passed, $fail failed"
if ($fail) { exit 1 }
