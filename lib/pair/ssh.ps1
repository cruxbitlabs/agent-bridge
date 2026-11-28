# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# Which OpenSSH program runs (dot-sourced by bin/agent-bridge.ps1 and lib/pair/pair.ps1): the first on PATH, except
# on Windows Git's own MSYS build. A pwsh started from Git Bash (Claude Code's hooks, monitors and shell) finds Git's
# usr\bin first, and that ssh can't use the Windows ssh-agent, keeps no Windows key permissions and isn't the build
# the owner set up; it is used only when there is no other. A full path, so .NET's process search (System32 first)
# never picks something else.
function Get-SshTool([string]$Name) {
    $all = @(Get-Command $Name -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object Source)
    if (-not $IsWindows) { return $all | Select-Object -First 1 }
    $win = @($all | Where-Object { -not (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $_) 'msys-2.0.dll')) })
    if ($win.Count) { return $win[0] }
    $inbox = Join-Path $env:SystemRoot "System32\OpenSSH\$Name.exe"
    if (Test-Path -LiteralPath $inbox) { return $inbox }
    $all | Select-Object -First 1
}
# AGENT_BRIDGE_SSH_CONFIG: an ssh config file to use instead of ~/.ssh/config for the link (the tests' own)
function Get-SshConfigOpts { if ($env:AGENT_BRIDGE_SSH_CONFIG) { @('-F', $env:AGENT_BRIDGE_SSH_CONFIG) } else { @() } }
