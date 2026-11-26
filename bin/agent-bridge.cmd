@echo off
rem SPDX-License-Identifier: AGPL-3.0-or-later
rem agent-bridge on Windows (cmd, PowerShell): the PowerShell 7 client, bin\agent-bridge.ps1
where pwsh >NUL 2>NUL || (echo agent-bridge: it runs in PowerShell 7: winget install Microsoft.PowerShell 1>&2 & exit /b 2)
pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0agent-bridge.ps1" %*
exit /b %ERRORLEVEL%
