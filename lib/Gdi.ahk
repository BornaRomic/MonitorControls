; ===========================================================================
;  Gdi.ahk - display enumeration and gamma ramps, straight from AutoHotkey
;
;  These are the same two Windows APIs lib\Display.ps1 and lib\Gamma.ps1 wrap
;  for PowerShell. They are duplicated here on purpose: the tuner moves a
;  gamma ramp on every slider tick, and spawning powershell.exe for that would
;  cost a few hundred milliseconds a frame (Add-Type recompiles the P/Invoke
;  block in every new process). A DllCall is instant, so the slider tracks the
;  screen live.
;
;  If you change the ramp maths here, change New-GammaRamp in lib\Gamma.ps1 to
;  match - a profile saved from the tuner has to look the same when
;  Set-Profile.ps1 applies it at logon.
; ===========================================================================

; DISPLAY_DEVICEW field offsets. cb(4) DeviceName(32w) DeviceString(128w)
; StateFlags(4) DeviceID(128w) DeviceKey(128w) = 840 bytes, no padding.
global DD_SIZE   := 840
global DD_NAME   := 4
global DD_STRING := 68
global DD_STATE  := 324
global DD_ID     := 328

; ---------------------------------------------------------------------------
;  Every attached display, with the identity that survives a reboot.
;
;  \.\DISPLAYn is handed out by Windows at boot and on every dock, and moves -
;  the same panel can be DISPLAY5 today and DISPLAY9 tomorrow. The adapter's
;  child device carries MONITOR\PHLC323\{guid}\0001, and that "PHLC323" is
;  burned into the panel. Two identical monitors share it, though, so the
;  EDID's serial number is read too (from the registry, via the device
;  interface name, which names the PnP instance).
; ---------------------------------------------------------------------------
global Displays := []         ; cached EnumDisplays(), see RefreshDisplays

EnumDisplays() {
    ; Desktop rectangles, by device name, for "which one is on the left".
    ; The count can go stale mid-loop while monitors are still coming up (boot,
    ; dock, resume): MonitorGetCount says 3, then index 3 is gone. Stop there -
    ; the WM_DISPLAYCHANGE that follows re-enumerates with the settled set.
    rects := Map()
    loop MonitorGetCount() {
        try {
            MonitorGet(A_Index, &l, &t, &r, &b)
            rects[MonitorGetName(A_Index)] := { x: l, y: t, w: r - l, h: b - t }
        } catch
            break
    }

    out := []
    i := 0
    loop {
        dd := Buffer(DD_SIZE, 0)
        NumPut("UInt", DD_SIZE, dd, 0)
        if !DllCall("user32\EnumDisplayDevicesW", "ptr", 0, "uint", i, "ptr", dd, "uint", 0)
            break
        i++

        state := NumGet(dd, DD_STATE, "UInt")
        if !(state & 1)                     ; DISPLAY_DEVICE_ATTACHED_TO_DESKTOP
            continue

        device := StrGet(dd.Ptr + DD_NAME, 32, "UTF-16")
        adapter := StrGet(dd.Ptr + DD_STRING, 128, "UTF-16")

        md := Buffer(DD_SIZE, 0)
        NumPut("UInt", DD_SIZE, md, 0)
        key := "", panel := "", serial := "", edidName := ""
        if DllCall("user32\EnumDisplayDevicesW", "wstr", device, "uint", 0, "ptr", md, "uint", 0) {
            panel := StrGet(md.Ptr + DD_STRING, 128, "UTF-16")
            parts := StrSplit(StrGet(md.Ptr + DD_ID, 128, "UTF-16"), "\")
            if (parts.Length > 1)
                key := parts[2]
        }

        ; Same call with EDD_GET_DEVICE_INTERFACE_NAME:
        ; \?\DISPLAY#DEL422D#5&1dc5c9f9&0&UID4612#{guid}
        NumPut("UInt", DD_SIZE, md, 0)
        if DllCall("user32\EnumDisplayDevicesW", "wstr", device, "uint", 0, "ptr", md, "uint", 1) {
            ip := StrSplit(StrGet(md.Ptr + DD_ID, 128, "UTF-16"), "#")
            if (ip.Length >= 3) {
                try {
                    hex := RegRead("HKLM\SYSTEM\CurrentControlSet\Enum\DISPLAY\" ip[2] "\" ip[3] "\Device Parameters", "EDID")
                    serial := EdidText(hex, 0xFF)
                    edidName := EdidText(hex, 0xFC)
                }
            }
        }

        rc := rects.Has(device) ? rects[device] : { x: 0, y: 0, w: 0, h: 0 }
        out.Push({ device: device, key: key, serial: serial
                 , panel: edidName != "" ? edidName : panel
                 , adapter: adapter
                 , primary: (state & 4) != 0
                 , x: rc.x, y: rc.y, w: rc.w, h: rc.h })
    }
    return out
}

; Re-read the attached displays. Called at start and on every display event -
; not per lookup, because it reads the registry.
RefreshDisplays() {
    global Displays := EnumDisplays()
}

; Catalog entry (hardware id + optional serial) -> current \.\DISPLAYn, or ""
; when it is not plugged in.
;
; There is deliberately no fallback to a remembered \.\DISPLAYn: after a dock
; that number belongs to whichever screen inherited it, and dimming "the right
; one" by number dimmed the wrong one.
ResolveDisplayDevice(key, serial := "") {
    if !Displays.Length
        RefreshDisplays()
    hits := []
    for d in Displays
        if MonitorMatches(key, serial, d.key, d.serial)
            hits.Push(d)
    if !hits.Length
        return ""
    ; Two identical panels and no serial to pick between them: the leftmost,
    ; deterministically.
    best := hits[1]
    for d in hits
        if (d.x < best.x)
            best := d
    return best.device
}

; ---------------------------------------------------------------------------
;  A 768-entry ramp: 256 red, then 256 green, then 256 blue, as UInt16.
;
;  bright  0.05 - 1.0   1.0 = untouched, 0.45 = 45% output
;  gamma   0.3 - 3.0    above 1.0 lifts midtones so text stays readable
;  warmth  0 - 1        pulls blue down; roughly 6500K -> 3400K at 1.0
; ---------------------------------------------------------------------------
BuildGammaRamp(bright, gamma, warmth) {
    bright := Clamp(bright, 0.05, 1.0)
    gamma  := Clamp(gamma,  0.3,  3.0)
    warmth := Clamp(warmth, 0.0,  1.0)

    mul := [1.0, 1.0 - (0.16 * warmth), 1.0 - (0.55 * warmth)]
    ramp := Buffer(768 * 2, 0)

    loop 256 {
        i := A_Index - 1
        v := i / 255.0
        if (gamma != 1.0)
            v := v ** (1.0 / gamma)
        v := v * bright

        loop 3 {
            c  := A_Index - 1
            cv := Clamp(v * mul[c + 1], 0.0, 1.0)
            NumPut("UShort", Round(cv * 65535.0), ramp, ((c * 256) + i) * 2)
        }
    }
    return ramp
}

BuildIdentityRamp() => BuildGammaRamp(1.0, 1.0, 0.0)

; ---------------------------------------------------------------------------
;  SetDeviceGammaRamp can return TRUE and quietly do nothing: Windows refuses
;  ramps it considers too extreme so an app cannot black out the screen. So
;  read it back and report a clamp rather than letting it look like success.
;  Set-SoftDim.ps1 -EnableDeepDim raises that limit.
; ---------------------------------------------------------------------------
;  verify:=false skips the read-back. A fade repaints this 40 times a second
;  per monitor, and reading 768 words back each frame to re-answer a question
;  whose answer cannot change mid-fade is pure waste - the caller checks on the
;  final frame instead.
ApplyGammaRamp(deviceName, ramp, verify := true) {
    if (deviceName = "")
        return { applied: false, clamped: false }

    hdc := DllCall("gdi32\CreateDCW", "wstr", "DISPLAY", "wstr", deviceName
                 , "ptr", 0, "ptr", 0, "ptr")
    if !hdc
        return { applied: false, clamped: false }

    ok := DllCall("gdi32\SetDeviceGammaRamp", "ptr", hdc, "ptr", ramp, "int")
    if !ok {
        ; The DC is fine, so a FALSE here is Windows refusing the ramp - the
        ; same clamp the read-back below catches when it returns TRUE instead.
        DllCall("gdi32\DeleteDC", "ptr", hdc)
        return { applied: false, clamped: true }
    }
    if !verify {
        DllCall("gdi32\DeleteDC", "ptr", hdc)
        return { applied: true, clamped: false }
    }

    back := Buffer(768 * 2, 0)
    got  := DllCall("gdi32\GetDeviceGammaRamp", "ptr", hdc, "ptr", back, "int")
    DllCall("gdi32\DeleteDC", "ptr", hdc)

    if !got
        return { applied: true, clamped: false }

    ; Compare the white point of each channel; drivers quantise, so allow slack.
    worst := 0.0
    loop 3 {
        idx  := (((A_Index - 1) * 256) + 255) * 2
        diff := Abs(NumGet(back, idx, "UShort") - NumGet(ramp, idx, "UShort")) / 65535.0
        if (diff > worst)
            worst := diff
    }
    return { applied: true, clamped: (worst > 0.08) }
}

ResetGammaRamp(deviceName) => ApplyGammaRamp(deviceName, BuildIdentityRamp())

; Current output level at white, 0.0 - 1.0, or -1 if it cannot be read.
ReadGammaLevel(deviceName) {
    if (deviceName = "")
        return -1
    hdc := DllCall("gdi32\CreateDCW", "wstr", "DISPLAY", "wstr", deviceName
                 , "ptr", 0, "ptr", 0, "ptr")
    if !hdc
        return -1
    ramp := Buffer(768 * 2, 0)
    ok := DllCall("gdi32\GetDeviceGammaRamp", "ptr", hdc, "ptr", ramp, "int")
    DllCall("gdi32\DeleteDC", "ptr", hdc)
    return ok ? (NumGet(ramp, 255 * 2, "UShort") / 65535.0) : -1
}

; ---------------------------------------------------------------------------
;  Monitor geometry
;
;  AutoHotkey's own MonitorGet* wrap EnumDisplayMonitors, and MonitorGetName
;  hands back the very same \.\DISPLAYn string the gamma calls above take -
;  so "which screen is the active window on" needs no extra P/Invoke.
; ---------------------------------------------------------------------------
MonitorDeviceAt(x, y) {
    ; Same stale-count race as EnumDisplays: a monitor dropping mid-loop means
    ; "no screen here" for now, not an error dialog.
    loop MonitorGetCount() {
        try {
            MonitorGet(A_Index, &l, &t, &r, &b)
            if (x >= l && x < r && y >= t && y < b)
                return MonitorGetName(A_Index)
        } catch
            break
    }
    return ""
}

; The screen the user is working on: the active window's centre point, falling
; back to the mouse when there is no usable window (nothing focused, or a
; minimised one, which Windows parks at -32000).
ActiveMonitorDevice() {
    try {
        if (hwnd := WinExist("A")) {
            WinGetPos(&wx, &wy, &ww, &wh, "ahk_id " hwnd)
            if (wx > -30000 && ww > 0) {
                ; Centre, not top-left: a window straddling a seam should count
                ; as being on the screen it mostly covers.
                dev := MonitorDeviceAt(wx + (ww // 2), wy + (wh // 2))
                if (dev != "")
                    return dev
            }
        }
    }
    MouseGetPos(&mx, &my)
    return MonitorDeviceAt(mx, my)
}

; ---------------------------------------------------------------------------
;  Cached ramp builder, for the fade engine.
;
;  BuildGammaRamp above raises 256 values to a power on every call. At 40
;  frames a second across three monitors that is ~90k Pow calls a second, which
;  is real CPU for something that only has to look smooth.
;
;  The expensive part - (i/255) ^ (1/gamma) - depends on gamma alone, so it is
;  memoised per gamma value. Level and warmth are then plain multiplies. Output
;  is identical to BuildGammaRamp; there is a test asserting exactly that.
; ---------------------------------------------------------------------------
global GammaShapes := Map()
global GammaScratch := Buffer(768 * 2, 0)

GammaShape(gamma) {
    key := Round(gamma * 100)
    if GammaShapes.Has(key)
        return GammaShapes[key]

    g := Clamp(key / 100.0, 0.3, 3.0)
    arr := []
    arr.Length := 256
    loop 256 {
        v := (A_Index - 1) / 255.0
        arr[A_Index] := (g = 1.0) ? v : v ** (1.0 / g)
    }
    ; A fade sweeps gamma continuously, but rounded to 2dp there are only ever
    ; a few dozen distinct values, so this never grows unbounded.
    GammaShapes[key] := arr
    return arr
}

BuildGammaRampCached(bright, gamma, warmth) {
    bright := Clamp(bright, 0.05, 1.0)
    warmth := Clamp(warmth, 0.0, 1.0)
    shape  := GammaShape(gamma)

    mR := bright
    mG := bright * (1.0 - (0.16 * warmth))
    mB := bright * (1.0 - (0.55 * warmth))

    ramp := GammaScratch
    loop 256 {
        i := A_Index - 1
        v := shape[A_Index]
        NumPut("UShort", Round(Clamp(v * mR, 0.0, 1.0) * 65535.0), ramp, i * 2)
        NumPut("UShort", Round(Clamp(v * mG, 0.0, 1.0) * 65535.0), ramp, (256 + i) * 2)
        NumPut("UShort", Round(Clamp(v * mB, 0.0, 1.0) * 65535.0), ramp, (512 + i) * 2)
    }
    return ramp
}

; ---------------------------------------------------------------------------
;  Which screens Windows is driving in HDR ("advanced colour").
;
;  Windows ignores SetDeviceGammaRamp on an HDR display - no error, the call
;  even reports success - so soft dim, focus dim and idle dim all silently do
;  nothing there. Asked through the DisplayConfig API so the UI can say so.
;
;  DISPLAYCONFIG_PATH_INFO is 72 bytes: sourceInfo (adapter LUID @0, id @8)
;  then targetInfo (adapter LUID @20, id @28). Device-info requests share a
;  20-byte header: type, size, adapter LUID, id.
; ---------------------------------------------------------------------------
HdrDevices() {
    out := []
    np := 0, nm := 0
    if DllCall("GetDisplayConfigBufferSizes", "uint", 2, "uint*", &np, "uint*", &nm)   ; QDC_ONLY_ACTIVE_PATHS
        return out
    paths := Buffer(np * 72, 0), modes := Buffer(nm * 64, 0)
    if DllCall("QueryDisplayConfig", "uint", 2, "uint*", &np, "ptr", paths, "uint*", &nm, "ptr", modes, "ptr", 0)
        return out
    loop np {
        p := paths.Ptr + (A_Index - 1) * 72

        ; DISPLAYCONFIG_SOURCE_DEVICE_NAME -> \.\DISPLAYn
        sn := Buffer(84, 0)
        NumPut("int", 1, sn, 0), NumPut("uint", 84, sn, 4)
        NumPut("int64", NumGet(p, 0, "int64"), sn, 8), NumPut("uint", NumGet(p, 8, "uint"), sn, 16)
        if DllCall("DisplayConfigGetDeviceInfo", "ptr", sn)
            continue
        dev := StrGet(sn.Ptr + 20, 32, "UTF-16")

        ; DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO: bit 0 supported, bit 1 enabled
        ac := Buffer(32, 0)
        NumPut("int", 9, ac, 0), NumPut("uint", 32, ac, 4)
        NumPut("int64", NumGet(p, 20, "int64"), ac, 8), NumPut("uint", NumGet(p, 28, "uint"), ac, 16)
        if DllCall("DisplayConfigGetDeviceInfo", "ptr", ac)
            continue
        if (NumGet(ac, 20, "uint") & 2)
            out.Push(dev)
    }
    return out
}
