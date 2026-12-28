#requires -Version 5.1
<#
.SYNOPSIS
    Automatically reconnects paired Windows Bluetooth audio devices when they come back in range.

.DESCRIPTION
    Uses the documented KSPROPERTY_ONESHOT_RECONNECT property on the device's
    Windows audio KS filter (IKsControl). Unlike A2DP-only tools, it matches
    endpoints by device name rather than requiring the filter ID to contain "BTH",
    so vendor LE Audio virtual drivers (e.g. APXENUM) are supported too.

    No administrator rights, SDK, or third-party Bluetooth utility required.

.PARAMETER List
    List all Windows audio render endpoints (candidates for -Setup).

.PARAMETER Setup
    Interactively pick a paired device and save it to config/settings.json.

.PARAMETER Connect
    Attempt a single reconnect and exit.

.PARAMETER Watch
    Monitor endpoint state and reconnect automatically until stopped.

.PARAMETER Status
    Show the configured device and its current endpoint state.

.PARAMETER Stop
    Gracefully stop a running -Watch monitor in the current Windows session.

.PARAMETER ConfigPath
    Optional path to settings.json. Defaults to ..\config\settings.json.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$ConfigPath,
    [switch]$List,
    [switch]$Setup,
    [switch]$Connect,
    [switch]$Watch,
    [switch]$Status,
    [switch]$Stop
)

$ErrorActionPreference = 'Stop'

if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot '..\config\settings.json' }

$nativePath = Join-Path $PSScriptRoot 'BluetoothNative.cs'
if (-not (Test-Path -LiteralPath $nativePath -PathType Leaf)) {
    throw "Required native helper not found: $nativePath"
}
$nativeSource = Get-Content -LiteralPath $nativePath -Raw -Encoding UTF8

# Loaded CLR types cannot be replaced; isolate each native source version.
$hasher = [System.Security.Cryptography.SHA256]::Create()
try {
    $sourceHash = [BitConverter]::ToString($hasher.ComputeHash([Text.Encoding]::UTF8.GetBytes($nativeSource))).Replace('-', '')
}
finally { $hasher.Dispose() }
$namespace = "LeAudioAutoReconnect.V$sourceHash"
$audioType = "$namespace.BtAudio" -as [type]
if ($null -eq $audioType) {
    Add-Type -TypeDefinition $nativeSource.Replace('namespace BtAutoConnect', "namespace $namespace")
    $audioType = "$namespace.BtAudio" -as [type]
}

function Read-Settings([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { throw "Config file not found: $Path" }
    $settings = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($name in 'CheckIntervalSeconds', 'RetryIntervalSeconds', 'MaxAttempts', 'CooldownSeconds') {
        $value = $settings.$name
        if (($value -isnot [int] -and $value -isnot [long]) -or $value -lt 1 -or $value -gt [int]::MaxValue) {
            throw "$name must be a positive 32-bit integer in $Path"
        }
    }
    if ($settings.LogEnabled -isnot [bool]) { throw 'LogEnabled must be true or false' }
    $minVolume = $settings.MinVolumePercent
    if ($null -ne $minVolume -and (($minVolume -isnot [int] -and $minVolume -isnot [long]) -or $minVolume -lt 0 -or $minVolume -gt 100)) {
        throw 'MinVolumePercent must be an integer from 0 to 100 in ' + $Path
    }
    $settings
}

function Save-DeviceName([string]$Path, [string]$Name) {
    $settings = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    $settings.DeviceNamePattern = $Name
    $settings | ConvertTo-Json | Set-Content -LiteralPath $Path -Encoding UTF8
    Write-Host "Saved: $Name"
}

# "X Hands-Free" is the call/microphone profile of the same headset "X".
function Get-DeviceKey([string]$Name) { $Name -replace ' Hands-Free$', '' }

function Get-RenderEndpoints {
    @($audioType::GetEndpoints() | Where-Object { $_.Flow -eq 'Render' -and $_.DeviceName -and $_.FilterId })
}

function Get-TargetEndpoints([string]$Pattern) {
    if ([string]::IsNullOrWhiteSpace($Pattern)) { return @() }
    $all = @(Get-RenderEndpoints | Where-Object { $_.DeviceName -like $Pattern })
    # Try classic A2DP filters first (bthenum / Intel BT audio topology), then vendor LE Audio filters.
    $classic = @($all | Where-Object { $_.FilterId -match 'bthenum|intcbttopo|bth#' })
    $others = @($all | Where-Object { $_.FilterId -notmatch 'bthenum|intcbttopo|bth#' })
    @($classic + $others)
}

function Test-TargetConnected([string]$Pattern) {
    [bool](Get-TargetEndpoints $Pattern | Where-Object State -eq 'Active')
}

function Write-Log([string]$Message) {
    $settings = Read-Settings $ConfigPath
    if (-not $settings.LogEnabled) { return }
    $directory = Join-Path $env:LOCALAPPDATA 'LeAudioAutoReconnect'
    $path = Join-Path $directory 'watch.log'
    try {
        $null = New-Item -ItemType Directory -Path $directory -Force
        if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -ge 1MB) {
            Move-Item -LiteralPath $path -Destination "$path.1" -Force
        }
        Add-Content -LiteralPath $path -Encoding ASCII -Value ("{0:o} {1}" -f [DateTime]::Now, $Message)
    }
    catch { }
}

# Keeps the default output volume from being silently reset by the headset driver.
# Requires Python 3 only when MinVolumePercent > 0; disabled when set to 0.
function Invoke-VolumeGuard([object]$Settings) {
    $minPercent = [int]$Settings.MinVolumePercent
    if ($minPercent -lt 1 -or $minPercent -gt 100) { return }
    $py = @('C:\Python314\python.exe', 'C:\Python313\python.exe', 'C:\Python312\python.exe') |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (-not $py) {
        $cmd = Get-Command python -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source -notlike '*WindowsApps*') { $py = $cmd.Source }
    }
    $helper = Join-Path $PSScriptRoot '..\scripts\audio-volume.py'
    if (-not $py -or -not (Test-Path -LiteralPath $helper -PathType Leaf)) { return }
    try {
        $out = (& $py $helper --min-volume $minPercent --quiet 2>&1 | Out-String).Trim()
        if ($out -and $out -notlike '*kept*') { Write-Log $out }
    }
    catch { Write-Log "VolumeGuard error: $($_.Exception.Message)" }
}

# Optional last-resort helper (for example bt-autolink) that enables the classic
# A2DP/HFP services through Win32 when the KS request alone does not start the stream.
function Invoke-FallbackConnect([object]$Settings) {
    if (-not $Settings) { return $false }
    $exe = [string]$Settings.FallbackConnectExe
    if ([string]::IsNullOrWhiteSpace($exe) -or -not (Test-Path -LiteralPath $exe -PathType Leaf)) { return $false }
    $arguments = [string]$Settings.FallbackConnectArgs
    try {
        if ([string]::IsNullOrWhiteSpace($arguments)) {
            $proc = Start-Process -FilePath $exe -Wait -PassThru -NoNewWindow
        }
        else {
            $proc = Start-Process -FilePath $exe -ArgumentList $arguments -Wait -PassThru -NoNewWindow
        }
        Write-Log ("Fallback connect executed: {0} (exit {1})" -f $exe, $proc.ExitCode)
        return $true
    }
    catch {
        Write-Log "Fallback connect error: $($_.Exception.Message)"
        return $false
    }
}

# Requests a reconnect and waits for the target render endpoint to become Active.
function Invoke-Reconnect([string]$Pattern, [int]$TimeoutSeconds, [System.Threading.WaitHandle]$StopSignal, [object]$Settings) {
    $endpoints = Get-TargetEndpoints $Pattern
    if ($endpoints.Count -eq 0) { throw "No render endpoint matches '$Pattern'. Run with -Setup or -List first." }
    if ($endpoints | Where-Object State -eq 'Active') { return 'AlreadyConnected' }

    $accepted = $false
    $failures = @()
    foreach ($e in $endpoints) {
        if ($StopSignal -and $StopSignal.WaitOne(0)) { return 'Cancelled' }
        $hr = $audioType::Reconnect($e.FilterId)
        $code = '0x{0:X8}' -f $hr
        Write-Verbose ("Reconnect HRESULT {0} for {1}" -f $code, $e.FilterId)
        if ($hr -ge 0) { $accepted = $true; break }
        $failures += $code
    }
    if (-not $accepted) {
        throw "Windows rejected all reconnect requests (HRESULT: $($failures -join ', '))."
    }

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if ($StopSignal) {
            if ($StopSignal.WaitOne(250)) { return 'Cancelled' }
        }
        else { Start-Sleep -Milliseconds 250 }
        if (Test-TargetConnected $Pattern) { return 'Connected' }
    }

    if (Invoke-FallbackConnect $Settings) {
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while ((Get-Date) -lt $deadline) {
            if ($StopSignal) {
                if ($StopSignal.WaitOne(250)) { return 'Cancelled' }
            }
            else { Start-Sleep -Milliseconds 250 }
            if (Test-TargetConnected $Pattern) { return 'Connected' }
        }
    }

    'TimedOut'
}

function Stop-Watcher {
    try { $signal = [System.Threading.EventWaitHandle]::OpenExisting('Local\LeAudioAutoReconnect.Stop') }
    catch [System.Threading.WaitHandleCannotBeOpenedException] {
        Write-Host 'No monitor is running in this session.'
        return
    }
    $mutex = $null
    $acquired = $false
    try {
        $null = $signal.Set()
        $mutex = New-Object System.Threading.Mutex($false, 'Local\LeAudioAutoReconnect.Watch')
        try { $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds(20)) }
        catch [System.Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw 'Monitor did not stop within 20 seconds.' }
        Write-Host 'Monitor stopped.'
    }
    finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        if ($mutex) { $mutex.Dispose() }
        $signal.Dispose()
    }
}

function Watch-Target([object]$Settings) {
    $pattern = $Settings.DeviceNamePattern
    $mutex = New-Object System.Threading.Mutex($false, 'Local\LeAudioAutoReconnect.Watch')
    $stopSignal = $null
    $ownsMutex = $false
    try {
        try { $ownsMutex = $mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] { $ownsMutex = $true }
        if (-not $ownsMutex) { throw 'A monitor is already running in this session.' }
        $stopSignal = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, 'Local\LeAudioAutoReconnect.Stop')
        $null = $stopSignal.Reset()
        Write-Log "Monitoring started: $pattern"
        $failures = 0
        $nextAttempt = [DateTime]::MinValue

        while (-not $stopSignal.WaitOne(0)) {
            try {
                if (Test-TargetConnected $pattern) {
                    if ($failures -gt 0) { Write-Log 'Endpoint active; failure streak reset' }
                    $failures = 0
                    $nextAttempt = [DateTime]::MinValue
                    Invoke-VolumeGuard $Settings
                }
                elseif ([DateTime]::Now -ge $nextAttempt) {
                    $endpoints = Get-TargetEndpoints $pattern
                    if ($endpoints.Count -eq 0) {
                        Write-Log 'No matching render endpoint found'
                        $failures++
                        $nextAttempt = [DateTime]::Now.AddSeconds($Settings.RetryIntervalSeconds)
                    }
                    else {
                        try {
                            $result = Invoke-Reconnect $pattern 10 $stopSignal $Settings
                            Write-Log "Reconnect result: $result"
                            if ($result -eq 'Connected' -or $result -eq 'AlreadyConnected') {
                                $failures = 0
                                $nextAttempt = [DateTime]::MinValue
                            }
                            elseif ($result -eq 'Cancelled') { break }
                            else { $failures++ }
                        }
                        catch {
                            Write-Log "Reconnect error: $($_.Exception.Message)"
                            $failures++
                        }

                        if ($failures -ge $Settings.MaxAttempts) {
                            $nextAttempt = [DateTime]::Now.AddSeconds($Settings.CooldownSeconds)
                            Write-Log ("Max attempts reached; cooling down $($Settings.CooldownSeconds)s")
                        }
                        elseif ($nextAttempt -le [DateTime]::Now) {
                            $nextAttempt = [DateTime]::Now.AddSeconds($Settings.RetryIntervalSeconds)
                        }
                    }
                }
            }
            catch { Write-Log "Error: $($_.Exception.Message)" }
            $null = $stopSignal.WaitOne([int]($Settings.CheckIntervalSeconds * 1000))
        }
    }
    catch {
        if ($ownsMutex) { Write-Log "Monitoring error: $($_.Exception.Message)" }
        throw
    }
    finally {
        if ($stopSignal) { $stopSignal.Dispose() }
        if ($ownsMutex) {
            Write-Log 'Monitoring stopped.'
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

$actionCount = [int]$List.IsPresent + [int]$Setup.IsPresent + [int]$Connect.IsPresent + [int]$Watch.IsPresent + [int]$Status.IsPresent + [int]$Stop.IsPresent
if ($actionCount -gt 1) { throw 'Use only one of -List, -Setup, -Connect, -Watch, -Status or -Stop.' }

if ($Stop) { Stop-Watcher; return }
$settings = Read-Settings $ConfigPath

if ($List) {
    $devices = Get-RenderEndpoints | ForEach-Object { Get-DeviceKey $_.DeviceName } | Sort-Object -Unique
    Write-Host "`nAudio render endpoints (candidates for -Setup):"
    for ($i = 0; $i -lt $devices.Count; $i++) { Write-Host ("  [{0}] {1}" -f ($i + 1), $devices[$i]) }
    if ($devices.Count -eq 0) { Write-Host '  (none)' }
    return
}

if ($Setup -or [string]::IsNullOrWhiteSpace($settings.DeviceNamePattern)) {
    $devices = @(Get-RenderEndpoints | ForEach-Object { $_.DeviceName } | Sort-Object -Unique)
    if ($devices.Count -eq 0) { throw 'No audio render endpoints found.' }
    Write-Host "`nAudio render endpoints:"
    for ($i = 0; $i -lt $devices.Count; $i++) { Write-Host ("  [{0}] {1}" -f ($i + 1), $devices[$i]) }
    do { $n = (Read-Host "Choose a device (1-$($devices.Count))") -as [int] }
    until ($n -ge 1 -and $n -le $devices.Count)
    Save-DeviceName $ConfigPath $devices[$n - 1]
    $settings = Read-Settings $ConfigPath
    if ($Setup) { return }
}

if ($Status) {
    $targets = @(Get-TargetEndpoints $settings.DeviceNamePattern)
    Write-Host "Configured pattern: $($settings.DeviceNamePattern)"
    if ($targets.Count -eq 0) { Write-Host 'State: endpoint not found' }
    else {
        $targets | ForEach-Object { Write-Host ("  {0} [{1}] state={2}" -f $_.DeviceName, $_.Flow, $_.State) }
    }
    return
}

if ($Connect) {
    Write-Host "Connecting to '$($settings.DeviceNamePattern)'..."
    $result = Invoke-Reconnect $settings.DeviceNamePattern 10 $null $settings
    Write-Host "Result: $result"
    if ($result -eq 'Connected' -or $result -eq 'AlreadyConnected') { Invoke-VolumeGuard $settings }
    return
}

if ($Watch) {
    Write-Host "Monitoring '$($settings.DeviceNamePattern)'. Press Ctrl+C to stop, or run -Stop."
    Watch-Target $settings
    return
}

Write-Host "Configured device: $($settings.DeviceNamePattern)"
Write-Host 'Use -List, -Setup, -Connect, -Status, -Watch or -Stop.'
