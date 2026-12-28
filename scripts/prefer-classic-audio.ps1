#requires -Version 5.1
<#
.SYNOPSIS
    Switches Windows 11 between "Use LE Audio when available" and classic Bluetooth audio.

.DESCRIPTION
    Some LE Audio headsets are exposed to Windows as a 1-channel (mono) endpoint, so only
    one earbud plays, or no output device appears at all. Disabling the LE Audio PnP
    devices is not enough: Windows keeps the pairing bound to the LE Audio transport until
    the system preference is changed.

    This script writes the same values as Settings > Bluetooth & devices > Devices >
    Device settings > "Use LE Audio when available", then restarts BthAvctpSvc.

    Requires administrator privileges. Revert with -Revert.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\prefer-classic-audio.ps1

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\prefer-classic-audio.ps1 -Revert
#>
[CmdletBinding()]
param([switch]$Revert)

$ErrorActionPreference = 'Stop'

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Administrator privileges required. Run this script from an elevated PowerShell.'
}

$path = 'HKLM:\SYSTEM\CurrentControlSet\Services\BthAvctpSvc\Parameters\Bats'
if (-not (Test-Path -LiteralPath $path)) {
    throw "Registry key not found: $path (this Windows build may not support LE Audio)."
}

$before = Get-ItemProperty -LiteralPath $path
Write-Output ("BEFORE: UserPrefersClassicAudio={0}, SystemCurrentlyPrefersClassicAudio={1}, LEAudioCapableAudioDriverDetected={2}" -f `
    $before.UserPrefersClassicAudio, $before.SystemCurrentlyPrefersClassicAudio, $before.LEAudioCapableAudioDriverDetected)

$value = if ($Revert) { 0 } else { 1 }
New-ItemProperty -LiteralPath $path -Name 'UserPrefersClassicAudio' -Value $value -PropertyType DWord -Force | Out-Null
Set-ItemProperty -LiteralPath $path -Name 'SystemCurrentlyPrefersClassicAudio' -Value $value -Type DWord

try {
    Restart-Service -Name 'BthAvctpSvc' -Force -ErrorAction Stop
    Write-Output 'Restarted service: BthAvctpSvc'
}
catch {
    Write-Output "Service restart skipped: $($_.Exception.Message)"
}

$after = Get-ItemProperty -LiteralPath $path
Write-Output ("AFTER:  UserPrefersClassicAudio={0}, SystemCurrentlyPrefersClassicAudio={1}" -f `
    $after.UserPrefersClassicAudio, $after.SystemCurrentlyPrefersClassicAudio)
Write-Output ("Mode: {0}" -f $(if ($Revert) { 'LE Audio allowed' } else { 'Classic audio preferred' }))
Write-Output 'If the headset still has no output device, remove it in Settings and pair it again.'
