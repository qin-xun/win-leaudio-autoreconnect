#requires -Version 5.1
<#
.SYNOPSIS
    Installs the hidden logon-startup scheduled task for LeAudio Auto Reconnect.
.DESCRIPTION
    Does not require administrator privileges. Creates a per-user scheduled task
    running Windows PowerShell 5.1 hidden at logon.
#>
[CmdletBinding()]
param(
    [switch]$StartNow,
    [string]$TaskName = 'LeAudio Auto Reconnect'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$main = Join-Path $root 'src\LeAudioAutoReconnect.ps1'
$settings = Join-Path $root 'config\settings.json'

if ($PSVersionTable.PSVersion.Major -ne 5) {
    throw 'Run this script with Windows PowerShell 5.1 (powershell.exe).'
}
if (-not (Test-Path -LiteralPath $main -PathType Leaf)) { throw "Main script not found: $main" }

$config = Get-Content -LiteralPath $settings -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace($config.DeviceNamePattern)) {
    Write-Host 'No device configured yet. Launching -Setup...'
    & $main -Setup
}

$arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $main + '"'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arguments
$trigger = New-ScheduledTaskTrigger -AtLogOn -User ("$env:USERDOMAIN\$env:USERNAME")
$taskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Hidden -StartWhenAvailable `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Seconds 0) `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $taskSettings `
    -Description 'Auto-reconnect paired Windows Bluetooth LE Audio devices when back in range' -Force | Out-Null
Write-Host "[OK] Scheduled task '$TaskName' registered (runs hidden at logon, no admin required)."

if ($StartNow) {
    Start-ScheduledTask -TaskName $TaskName
    Write-Host '[OK] Task started now.'
}

Write-Host ("Log: {0}\LeAudioAutoReconnect\watch.log" -f $env:LOCALAPPDATA)
Write-Host 'To uninstall, run scripts\uninstall.ps1.'
