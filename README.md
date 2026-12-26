# LeAudio Auto Reconnect

[中文说明](README.zh-CN.md)

Automatically reconnect paired Bluetooth headphones / speakers on Windows 11 when they come back into range — no need to open Bluetooth settings and click **Connect** every time.

Built for **LE Audio** headsets whose audio endpoints are exposed by vendor virtual drivers (such as `APXENUM`), which existing Windows auto-connect tools fail to detect.

## Why this project

Windows 11 has no proximity-based "auto reconnect" switch. Once a paired headset disconnects, reconnecting is left to the device or to a manual click in Settings.

Two popular community tools were tested on a Windows 11 + Intel BE201 + `vivo Buds Clip` setup:

| Tool | Result |
|---|---|
| [Bluetooth-AutoConnect](https://github.com/alexandrepd/Bluetooth-AutoConnect) | Filters endpoints by `filterId.Contains("BTH")`. Vendor LE Audio drivers use `\\?\apxenum#...` filter IDs, so the headset is never listed. |
| [bt-autolink](https://github.com/lvusyy/bt-autolink) | Can request a connection via Win32 `EnableService`, but its connection-state detection misreads LE Audio devices and its Win32 path does not rebuild the audio link after a real disconnect. |

This project uses the same Microsoft-documented reconnect property as the Settings button, but matches the **audio render endpoint by device name instead of by `BTH` filter ID**, so LE Audio virtual drivers work too.

## How it works

1. Enumerates Windows MMDevice audio render endpoints and resolves each one's connected KS filter (`IDeviceTopology` / `IConnector.GetDeviceIdConnectedTo`).
2. Matches endpoints by `DeviceNamePattern` from `config/settings.json`.
3. When the target endpoint is not `Active`, calls `IKsControl.KsProperty` with `KSPROPSETID_BtAudio` (`{7FA06C40-B8F6-4C7E-8556-E8C33A12E54D}`) and `KSPROPERTY_ONESHOT_RECONNECT` (`0`), asking the audio driver to reconnect.
4. Waits up to 10 seconds for the endpoint to become `Active`. Uses the endpoint state as the single source of truth, so it never loops connect requests against an already-connected headset.
5. On repeated failures, backs off for a configurable cooldown.

No administrator rights, extra SDK, or background Bluetooth utility required.

## Requirements

- Windows 10 / Windows 11
- **Windows PowerShell 5.1** (`powershell.exe`, included with Windows)
- A Bluetooth audio device already paired in Windows Settings

## Quick start

```powershell
git clone https://github.com/<your-account>/win-leaudio-autoreconnect.git
cd win-leaudio-autoreconnect
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned

# List detected audio render endpoints, then pick your headset
.\src\LeAudioAutoReconnect.ps1 -List
.\src\LeAudioAutoReconnect.ps1 -Setup

# Test one reconnect request (put the headset on / nearby first)
.\src\LeAudioAutoReconnect.ps1 -Connect

# Install hidden logon startup (no admin needed) and start immediately
.\scripts\install.ps1 -StartNow
```

After that, disconnect the headset in Windows Bluetooth settings. While the headset is powered on and in range, it reconnects automatically in roughly 8–20 seconds.

## Commands

Run with `.\src\LeAudioAutoReconnect.ps1 <switch>`:

| Switch | Description |
|---|---|
| `-List` | Show all audio render endpoints available for `-Setup`. |
| `-Setup` | Interactively select a device and save its name to `config/settings.json`. |
| `-Connect` | Send one reconnect request and wait up to 10 seconds. |
| `-Status` | Show the configured pattern and current endpoint states. |
| `-Watch` | Run the foreground monitor (Ctrl+C to stop, or `-Stop` from another window). |
| `-Stop` | Gracefully stop a running monitor in the current Windows session. |

## Configuration

`config/settings.json`:

| Key | Default | Meaning |
|---|---|---|
| `DeviceNamePattern` | `""` | Exact device name (or wildcard pattern) saved by `-Setup`. |
| `CheckIntervalSeconds` | `8` | How often endpoint state is polled. |
| `RetryIntervalSeconds` | `15` | Delay between failed reconnect attempts. |
| `MaxAttempts` | `5` | Consecutive failures before cooldown. |
| `CooldownSeconds` | `90` | Pause duration after reaching `MaxAttempts`. |
| `LogEnabled` | `true` | Write logs to `%LOCALAPPDATA%\LeAudioAutoReconnect\watch.log` (1 MiB rotation). |

The monitor uses a named mutex so only one instance runs per session.

## Startup and uninstall

`scripts\install.ps1` registers a per-user scheduled task named **LeAudio Auto Reconnect** that launches hidden at logon with `-ExecutionPolicy Bypass -WindowStyle Hidden`. No administrator privileges and no VBScript / WSH dependency.

```powershell
.\scripts\uninstall.ps1
```

Uninstall removes only the scheduled task; `config/settings.json` and logs are preserved.

## Limitations

- This is **range-based**, not true distance/proximity sensing. The headset must be powered on and advertising.
- Cannot force a headset away from an active phone connection. Turn off Bluetooth on the phone (or adjust the headset's multipoint priority) if the headset prefers it.
- Powered-off headsets cannot be reconnected by any software.
- Audio endpoints may not become `Active` while Windows is asleep/hibernating; wake behavior is firmware/driver dependent.
- Only reconnecting audio endpoints is supported; switching the default output device is left to Windows.

## Troubleshooting

Run `.\src\LeAudioAutoReconnect.ps1 -Connect -Verbose` to see reconnect HRESULTs, then check `%LOCALAPPDATA%\LeAudioAutoReconnect\watch.log`.

- `No render endpoint matches '...'` — run `-Setup` again; device names may include a prefix such as `3-`.
- `Windows rejected all reconnect requests` — ensure the headset is on and not connected to another device.
- `Request accepted but endpoint did not become active` — the driver accepted the request but the link did not establish; retry with the headset closer.

## Credits

`src/BluetoothNative.cs` is derived from the MIT-licensed C# interop helper in [alexandrepd/Bluetooth-AutoConnect](https://github.com/alexandrepd/Bluetooth-AutoConnect).

## License

MIT — see [LICENSE](LICENSE).
