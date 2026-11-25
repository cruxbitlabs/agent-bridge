# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: runs one step of a job on a Windows peer (pwsh -File step.ps1 <step file>).
# Stops at the first failing command, native ones too, and exits with that command's own code.
param([string]$Step)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$ProgressPreference = 'SilentlyContinue'
if ($PSStyle) { $PSStyle.OutputRendering = 'PlainText' }
try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch { }
$BridgeJob = [IO.File]::ReadAllText("$PSScriptRoot/job.json") | ConvertFrom-Json
trap {
    $code = if ($_.Exception.PSObject.Properties['ExitCode']) { $_.Exception.ExitCode } elseif ($LASTEXITCODE) { $LASTEXITCODE } else { 1 }
    "[$($BridgeJob.peer) job $($BridgeJob.name)] stopped by an error: $($_.Exception.Message)"
    exit $code
}
Set-Location -LiteralPath $BridgeJob.wt
$env:AGENT_BRIDGE_JOB = "bridge-$($BridgeJob.origin)-$($BridgeJob.name)"
$env:AGENT_BRIDGE_BUILD_DIR = $BridgeJob.build
if ($BridgeJob.cargo_target) { $env:CARGO_TARGET_DIR = $BridgeJob.build }
if ($BridgeJob.jobs) { $env:AGENT_BRIDGE_JOBS = "$($BridgeJob.jobs)"; $env:CARGO_BUILD_JOBS = "$($BridgeJob.jobs)" }
if ($BridgeJob.env) { foreach ($p in $BridgeJob.env.PSObject.Properties) { [Environment]::SetEnvironmentVariable($p.Name, [string]$p.Value) } }
"[$($BridgeJob.peer) job $($BridgeJob.name)] $([IO.Path]::GetFileNameWithoutExtension($Step)) started $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') in $($BridgeJob.wt)"
. $Step
exit ([int]$LASTEXITCODE)
