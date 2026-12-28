# LeAudio Auto Reconnect

[English README](README.md)

让 Windows 11 上已配对的蓝牙耳机 / 音箱在回到信号范围时**自动重连**，不用每次打开蓝牙设置手动点「连接」。

专门解决采用厂商虚拟音频驱动的 **LE Audio** 耳机（如 `APXENUM` 驱动）无法被现有自动重连工具识别的问题。

## 为什么做这个项目

Windows 11 并没有基于距离感应的「靠近自动重连」开关。已配对设备断开后，是等耳机自己回连，还是手动点连接。

在 Windows 11 + Intel BE201 + `vivo Buds Clip` 上实测过两个常见工具：

| 工具 | 结果 |
|---|---|
| [Bluetooth-AutoConnect](https://github.com/alexandrepd/Bluetooth-AutoConnect) | 以 `filterId.Contains("BTH")` 判定蓝牙端点；LE Audio 驱动使用 `\\?\apxenum#...` 形式的 filter ID，设备根本列不出来 |
| [bt-autolink](https://github.com/lvusyy/bt-autolink) | 能通过 Win32 `EnableService` 发出连接请求，但对 LE Audio 的连接状态判定失效（已连接仍报未连接，循环重连），且真正断开后无法重建音频链路 |

本项目使用与 Windows 设置里「连接」按钮相同的微软官方重连属性，但**按设备名匹配音频播放端点，而不是靠 `BTH` 过滤 filter ID**，因此兼容 LE Audio 虚拟驱动。

## 工作原理

1. 枚举 Windows MMDevice 音频播放端点，通过 `IDeviceTopology` / `IConnector.GetDeviceIdConnectedTo` 取出各自连接的 KS filter。
2. 按 `config/settings.json` 中的 `DeviceNamePattern` 匹配目标设备。
3. 目标端点不为 `Active` 时，调用 `IKsControl.KsProperty` 下发 `KSPROPSETID_BtAudio`（`{7FA06C40-B8F6-4C7E-8556-E8C33A12E54D}`）的 `KSPROPERTY_ONESHOT_RECONNECT`（`0`），请求音频驱动重连。
4. 最多等待 10 秒直到端点变为 `Active`；**以端点状态作为唯一连接判据**，避免对已连接设备反复发请求。
5. 连续失败达到上限后进入可配置的冷却期。

无需管理员权限、额外 SDK 或第三方蓝牙后台程序。

## 环境要求

- Windows 10 / Windows 11
- **Windows PowerShell 5.1**（`powershell.exe`，系统自带）
- 已在 Windows 设置中配对好的蓝牙音频设备

## 快速开始

```powershell
git clone https://github.com/qin-xun/win-leaudio-autoreconnect.git
cd win-leaudio-autoreconnect
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned

# 列出检测到的音频播放端点，选择你的耳机
.\src\LeAudioAutoReconnect.ps1 -List
.\src\LeAudioAutoReconnect.ps1 -Setup

# 手动测试一次重连（先让耳机开机并靠近电脑）
.\src\LeAudioAutoReconnect.ps1 -Connect

# 安装隐藏登录自启（无需管理员）并立即启动
.\scripts\install.ps1 -StartNow
```

之后在 Windows 蓝牙设置里把耳机断开，只要耳机开机且在信号范围内，大约 8～20 秒会自动连回。

## 命令

运行 `.\src\LeAudioAutoReconnect.ps1 <参数>`：

| 参数 | 说明 |
|---|---|
| `-List` | 列出可用于 `-Setup` 的音频播放端点 |
| `-Setup` | 交互式选择设备并保存名称到 `config/settings.json` |
| `-Connect` | 发起一次重连请求，最多等待 10 秒 |
| `-Status` | 显示当前配置的设备名和端点状态 |
| `-Watch` | 前台常驻监控（Ctrl+C 停止，或在另一窗口用 `-Stop`） |
| `-Stop` | 优雅停止当前会话中的监控进程 |

## 配置

`config/settings.json`：

| 字段 | 默认值 | 含义 |
|---|---|---|
| `DeviceNamePattern` | `""` | 由 `-Setup` 保存的精确设备名（或通配符） |
| `CheckIntervalSeconds` | `8` | 端点状态检查间隔（秒） |
| `RetryIntervalSeconds` | `15` | 失败后重试间隔（秒） |
| `MaxAttempts` | `5` | 连续失败次数上限，达到后进入冷却 |
| `CooldownSeconds` | `90` | 冷却时长（秒） |
| `LogEnabled` | `true` | 写日志到 `%LOCALAPPDATA%\LeAudioAutoReconnect\watch.log`（1 MiB 轮转） |
| `MinVolumePercent` | `60` | 耳机在线时默认输出音量下限；设为 `0` 关闭 |
| `FallbackConnectExe` | `""` | 可选兜底程序（KS 请求被接受但音频流没起来时执行一次），例如 `bt-autolink.exe` |
| `FallbackConnectArgs` | `""` | 兜底程序的参数，例如 `connect "My Headset"` |

脚本使用命名互斥量保证每个会话只运行一个实例。匹配到多个端点时会**优先经典 A2DP filter**（`bthenum` / `intcbttopo`），其次才是厂商 LE Audio filter。

**音量兜底**：部分 LE Audio 耳机重连时会把自身音量同步覆盖到 Windows（例如突然变成 26% 或更低，导致「连上没声音」）。当 `MinVolumePercent > 0` 时，看护脚本会在耳机在线期间检测默认输出音量与静音状态，低于阈值自动拉回并取消静音，只在发生调整时记日志。`scripts\audio-volume.py` 使用纯 Python 3 标准库 `ctypes` 调用系统 Core Audio 接口，无需第三方包；设为 `0` 时不需要 Python。

## 自启与卸载

`scripts\install.ps1` 注册一个当前用户的计划任务 **LeAudio Auto Reconnect**，登录时以隐藏窗口运行（`-ExecutionPolicy Bypass -WindowStyle Hidden`），不需要管理员权限，也不依赖 VBScript / WSH。任务配置了单实例忽略重复启动、无运行时限、异常退出后最多自动重启 3 次（间隔 1 分钟），以降低看护进程意外停止导致「偶尔不自动连」的概率。

```powershell
.\scripts\uninstall.ps1
```

卸载只删除计划任务，配置文件与日志会保留。

## 已知限制

- 这是**基于信号范围**的自动重连，不是精确距离感应；耳机必须开机并处于可连接状态。
- 无法强行从手机已连接状态抢回耳机。若耳机优先回连手机，请关闭手机蓝牙或调整耳机的多设备连接优先级。
- 耳机彻底关机时，任何软件都无法自动重连。
- Windows 睡眠/休眠期间音频端点通常不会变为 `Active`，唤醒能力取决于固件与驱动。
- 仅负责重连音频端点，是否切换默认输出设备仍由 Windows 决定。

## 单声道 / 无输出设备：切换到经典 A2DP

部分 LE Audio 耳机在 Windows 11 上会被枚举成 **1 声道（单声道）** 端点，表现为**只有一只耳朵出声**；严重时输出设备列表里根本没有耳机。**只禁用 LE Audio 的 PnP 设备无效**，必须关掉系统总开关「可用时使用 LE 音频」：

```powershell
# 需要管理员权限；加 -Revert 可恢复 LE Audio
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\prefer-classic-audio.ps1
```

它写入 `HKLM\SYSTEM\CurrentControlSet\Services\BthAvctpSvc\Parameters\Bats` 下的 `UserPrefersClassicAudio=1` / `SystemCurrentlyPrefersClassicAudio=1` 并重启 `BthAvctpSvc`（等价于 设置 → 蓝牙和其他设备 → 设备 → 设备设置 → 关闭「可用时使用 LE 音频」）。之后经典 A2DP 节点 `BTHENUM\{0000110B-...}` 会出现，端点变为 2 声道立体声。若仍无输出设备，在蓝牙设置里删除设备后重新配对一次。

## 排查

用 `.\src\LeAudioAutoReconnect.ps1 -Connect -Verbose` 查看重连 HRESULT，再查看 `%LOCALAPPDATA%\LeAudioAutoReconnect\watch.log`：

- `No render endpoint matches '...'`：重新运行 `-Setup`；设备名可能带 `3-` 之类的序号前缀。
- `Windows rejected all reconnect requests`：确认耳机已开机且没有连着其他设备。
- `Request accepted but endpoint did not become active`：驱动接受了请求但链路未建立，把耳机放近后再试。

## 致谢

`src/BluetoothNative.cs` 改编自 MIT 许可项目 [alexandrepd/Bluetooth-AutoConnect](https://github.com/alexandrepd/Bluetooth-AutoConnect) 的 C# interop 辅助代码。

## 许可

MIT — 见 [LICENSE](LICENSE)。
