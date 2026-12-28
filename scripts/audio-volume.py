"""Query/guard Windows default audio output volume using pure ctypes COM (no third-party packages).

Usage:
  python audio-volume.py                      # show default endpoints, volume and mute
  python audio-volume.py --set-volume 60      # force default output volume to 60%
  python audio-volume.py --min-volume 60      # raise volume only if below 60%, unmute if muted
  python audio-volume.py --min-volume 60 --quiet   # single-line output for watcher logs
"""
import ctypes
import sys
import uuid
from ctypes import wintypes

ole32 = ctypes.windll.ole32
ole32.CoInitialize.argtypes = [ctypes.c_void_p]
ole32.CoInitialize.restype = ctypes.c_long
ole32.CoCreateInstance.argtypes = [
    ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)
]
ole32.CoCreateInstance.restype = ctypes.c_long
ole32.CoUninitialize.argtypes = []
ole32.CoUninitialize.restype = None


class GUID(ctypes.Structure):
    _fields_ = [
        ("Data1", wintypes.DWORD),
        ("Data2", wintypes.WORD),
        ("Data3", wintypes.WORD),
        ("Data4", ctypes.c_ubyte * 8),
    ]


def make_guid(text):
    return GUID.from_buffer_copy(uuid.UUID(text).bytes_le)


CLSID_ENUM = make_guid("{BCDE0395-E52F-467C-8E3D-C4579291692E}")
IID_ENUM = make_guid("{A95664D2-9614-4F35-A746-DE8DB63617E6}")
IID_ENDPOINT_VOL = make_guid("{5CDF2C82-841E-4546-9722-0CF74078229A}")
GUID_NULL = make_guid("{00000000-0000-0000-0000-000000000000}")


def vcall(ptr, index, restype, *argtypes):
    vtbl = ctypes.cast(ptr.value, ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p)))[0]
    fn = ctypes.WINFUNCTYPE(restype, ctypes.c_void_p, *argtypes)(vtbl[index])
    return lambda *args: fn(ptr, *args)


def open_volume(get_default, role=0):
    dev = ctypes.c_void_p()
    hr = get_default(0, role, ctypes.byref(dev))
    if hr < 0:
        return None, None, "GetDefaultAudioEndpoint 0x%08X" % (hr & 0xFFFFFFFF)
    get_id = vcall(dev, 5, ctypes.c_long, ctypes.POINTER(ctypes.c_wchar_p))
    dev_id = ctypes.c_wchar_p()
    get_id(ctypes.byref(dev_id))
    act = vcall(dev, 3, ctypes.c_long, ctypes.POINTER(GUID), ctypes.c_int, ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p))
    vol_obj = ctypes.c_void_p()
    hr = act(ctypes.byref(IID_ENDPOINT_VOL), 23, None, ctypes.byref(vol_obj))
    if hr < 0:
        return dev_id.value, None, "Activate 0x%08X" % (hr & 0xFFFFFFFF)
    return dev_id.value, vol_obj, None


def read_volume(vol_obj):
    get_scalar = vcall(vol_obj, 9, ctypes.c_long, ctypes.POINTER(ctypes.c_float))
    get_mute = vcall(vol_obj, 15, ctypes.c_long, ctypes.POINTER(wintypes.BOOL))
    level = ctypes.c_float()
    mute = wintypes.BOOL()
    get_scalar(ctypes.byref(level))
    get_mute(ctypes.byref(mute))
    return level.value * 100.0, bool(mute.value)


def write_volume(vol_obj, pct, unmute=True):
    set_scalar = vcall(vol_obj, 7, ctypes.c_long, ctypes.c_float, ctypes.POINTER(GUID))
    hr = set_scalar(pct / 100.0, ctypes.byref(GUID_NULL))
    hr_mute = 0
    if unmute:
        set_mute = vcall(vol_obj, 14, ctypes.c_long, wintypes.BOOL, ctypes.POINTER(GUID))
        hr_mute = set_mute(False, ctypes.byref(GUID_NULL))
    return hr, hr_mute


def main():
    args = sys.argv[1:]
    quiet = "--quiet" in args
    args = [a for a in args if a != "--quiet"]
    action = args[0] if args else None
    value = float(args[1]) if len(args) >= 2 else None

    ole32.CoInitialize(None)
    enum = ctypes.c_void_p()
    hr = ole32.CoCreateInstance(
        ctypes.byref(CLSID_ENUM), None, 23, ctypes.byref(IID_ENUM), ctypes.byref(enum)
    )
    if hr < 0:
        print("VolumeGuard: CoCreateInstance failed 0x%08X" % (hr & 0xFFFFFFFF))
        return 1

    get_default = vcall(enum, 4, ctypes.c_long, ctypes.c_int, ctypes.c_int, ctypes.POINTER(ctypes.c_void_p))

    if action in ("--min-volume", "--set-volume") and value is not None:
        dev_id, vol_obj, err = open_volume(get_default, 0)
        if err or vol_obj is None:
            print("VolumeGuard: %s" % err)
            return 1
        current, muted = read_volume(vol_obj)
        if action == "--min-volume" and current >= value and not muted:
            print("VolumeGuard: kept %.0f%%" % current)
            return 0
        hr_set, hr_mute = write_volume(vol_obj, value if (action == "--set-volume" or current < value) else current)
        if hr_set < 0:
            print("VolumeGuard: SetMasterVolumeLevelScalar failed 0x%08X" % (hr_set & 0xFFFFFFFF))
            return 1
        new_level, new_mute = read_volume(vol_obj)
        label = "raised" if new_level > current else "unmuted" if muted else "set"
        print("VolumeGuard: %s %.0f%% -> %.0f%% (mute=%s)" % (label, current, new_level, new_mute))
        return 0

    roles = [(0, "eMultimedia (default)"), (1, "eCommunications")]
    for role, label in roles:
        dev_id, vol_obj, err = open_volume(get_default, role)
        if not quiet:
            print("%s: %s" % (label, dev_id))
        if err or vol_obj is None:
            print("  ERROR: %s" % err)
            continue
        level, muted = read_volume(vol_obj)
        print("%s  Volume=%.0f%% Mute=%s" % ("" if quiet else "  ", level, muted))
    ole32.CoUninitialize()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
