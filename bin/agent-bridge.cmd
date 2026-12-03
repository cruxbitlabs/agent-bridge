@echo off
rem SPDX-License-Identifier: AGPL-3.0-or-later
rem agent-bridge on Windows (cmd, PowerShell): the PowerShell 7 client, bin\agent-bridge.ps1
where pwsh >NUL 2>NUL || (echo agent-bridge: it runs in PowerShell 7: winget install Microsoft.PowerShell 1>&2 & exit /b 2)
rem ((goto) ends the batch before pwsh runs, the line already expanded: pwsh's exit code is the command's, and
rem cmd never reads this file again, so an update or uninstall can replace it while it runs.)
(goto) 2>NUL & pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0agent-bridge.ps1" %*
