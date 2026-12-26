#requires -Version 5.1
<#
.SYNOPSIS
    Removes the logon-startup scheduled task created by install.ps1.
#>
[CmdletBinding()]
param([string]$TaskName = 'LeAudio Auto Reconnect')

$ErrorActionPreference = 'Stop'
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if (-not $task) {
    Write-Host "Task '$TaskName' is not registered."
    return
}
Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
Write-Host "[OK] Task '$TaskName' removed. Config and logs are preserved."
