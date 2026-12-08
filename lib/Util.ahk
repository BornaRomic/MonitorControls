; ===========================================================================
;  Util.ahk - small pure helpers shared by every other .ahk file here.
;
;  Nothing in this file touches a monitor, the config, or the screen, which is
;  what makes it the one piece the tests can exercise directly.
;
;  Included FIRST by MonitorControls.ahk. The other files never include it -
;  AutoHotkey has no include-once, so a second #Include of the same file is a
;  duplicate-function error at load.
; ===========================================================================

; The Windows INI API keeps inline comments, so strip a trailing "; ..." here.
Clean(v) {
    return Trim(RegExReplace(v, "\s*;.*$", ""))
}

NumOr(v, fallback)   => (v != "" && IsInteger(v)) ? Integer(v) : fallback
FloatOr(v, fallback) => (v != "" && IsNumber(v))  ? Number(v)  : fallback

Clamp(v, lo, hi) => (v < lo) ? lo : ((v > hi) ? hi : v)

Join(arr, sep) {
    out := ""
    for i, v in arr
        out .= (i > 1 ? sep : "") . v
    return out
}

; "5:6500K, 11:User 1"  ->  [{val:5, label:"6500K"}, {val:11, label:"User 1"}]
; A bare "5" is accepted too and picks up the standard MCCS name.
ParsePresets(raw) {
    out := []
    for p in StrSplit(raw, ",") {
        p := Trim(p)
        if (p = "")
            continue
        if RegExMatch(p, "^(\d+)\s*:\s*(.+)$", &m)
            out.Push({ val: Integer(m[1]), label: Trim(m[2]) })
        else if IsInteger(p)
            out.Push({ val: Integer(p), label: PresetLabel(Integer(p)) })
    }
    return out
}

; The standard VCP 14 table, so a config with bare numbers still reads sensibly.
PresetLabel(v) {
    static names := Map(1, "sRGB", 2, "Display native", 3, "4000K", 4, "5000K"
                      , 5, "6500K", 6, "7500K", 7, "8200K", 8, "9300K"
                      , 9, "10000K", 10, "11500K", 11, "User 1", 12, "User 2"
                      , 13, "User 3")
    return names.Has(v) ? names[v] : ("Preset " v)
}

; ---------------------------------------------------------------------------
;  Monitor identity
; ---------------------------------------------------------------------------

; Byte n (0-based) of a REG_BINARY value as RegRead hands it back - a hex
; string, two characters a byte. -1 past the end.
HexByte(hex, n) => (StrLen(hex) >= n * 2 + 2) ? Integer("0x" SubStr(hex, n * 2 + 1, 2)) : -1

; Text from one of an EDID's four 18-byte display descriptors. tag 0xFF is the
; serial number, 0xFC the monitor name. "" when the panel has no such block.
;
; The serial is what tells two identical monitors apart: a pair of Dell
; U2722D share the hardware id DEL422D, and only this differs.
EdidText(hex, tag) {
    for o in [54, 72, 90, 108] {
        if (HexByte(hex, o) = 0 && HexByte(hex, o + 1) = 0 && HexByte(hex, o + 3) = tag) {
            s := ""
            loop 13 {
                b := HexByte(hex, o + 4 + A_Index)
                if (b <= 0 || b = 0x0A)
                    break
                s .= Chr(b)
            }
            return Trim(s)
        }
    }
    return ""
}

; How a catalog entry and an attached display are matched: the hardware id,
; plus the serial when the entry has one. An entry without a serial matches
; any panel with that id - fine until there are two of them, which is why
; "Add monitor" always records the serial.
MonitorMatches(cfgKey, cfgSerial, dispKey, dispSerial) {
    if (cfgKey = "" || dispKey != cfgKey)
        return false
    return (cfgSerial = "") || (dispSerial = cfgSerial)
}

; One string per physical panel, for remembering which ones were attached.
MonitorIdentity(key, serial) => key "|" serial

; Input source (VCP 60) as read back -> the value to compare with InputPC /
; InputLaptop. Some panels (Dell among them) repeat it in the high byte, so
; DisplayPort-1 reads back as 3855 (0x0F0F) rather than 15.
InputLow(v) => IsInteger(v) ? (Integer(v) & 0xFF) : v

; ---------------------------------------------------------------------------
;  Dimming
; ---------------------------------------------------------------------------

; Output level a screen should land on: the profile's soft dim, times focus
; dim, times idle dim - never below the darkest level Windows accepted
; (floor), and never below 5% so nothing can go fully black.
DimTarget(base, focusMul, idleMul, floor := 0.05) {
    v := Clamp(base * focusMul * idleMul, 0.05, 1.0)
    return (v < floor) ? Min(floor, 1.0) : v
}

ArrayHas(arr, v) {
    for x in arr
        if (x = v)
            return true
    return false
}
