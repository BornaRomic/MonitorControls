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
    if (cfgKey = "")
        return false
    ; With a serial, the serial decides, within one maker (the first three
    ; letters). Some panels report a different product id on each input - a
    ; Dell S3220DGF is DELD0F3 on HDMI and DELD0F4 on DisplayPort - so the
    ; full id would lose the monitor whenever the cable moves.
    if (cfgSerial != "")
        return dispSerial = cfgSerial && SubStr(dispKey, 1, 3) = SubStr(cfgKey, 1, 3)
    return dispKey = cfgKey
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

; ---------------------------------------------------------------------------
;  The monitor catalog in config.ini
;
;  Text in, text out, so every comment in the file survives - the Windows INI
;  API cannot rename a section or a key, and rewriting the file from parsed
;  values would throw the comments away.
; ---------------------------------------------------------------------------

; Rename a catalog monitor everywhere config.ini mentions it: its
; [Monitor.<name>] header, Names= and RotateTarget=, Ignore= aside, and its key
; in every [Profile.*], [Soft.*] and [Preset.*] section.
CfgRenameMonitor(text, old, new) {
    out := []
    sec := ""
    for line in StrSplit(text, "`n") {
        t := Trim(line, " `t`r")
        if RegExMatch(t, "^\[(.+)\]$", &m) {
            sec := m[1]
            if (sec = "Monitor." old)
                line := RegExReplace(line, "i)\[Monitor\.\Q" old "\E\]", "[Monitor." new "]")
        } else if ((sec = "Monitors" && RegExMatch(t, "i)^Names\s*="))
                || (sec = "Options"  && RegExMatch(t, "i)^RotateTarget\s*="))) {
            line := CfgListReplace(line, old, new)
        } else if (RegExMatch(sec, "i)^(Profile|Soft|Preset)\.")
                && RegExMatch(line, "i)^(\s*)\Q" old "\E(\s*=)", &k)) {
            line := k[1] new SubStr(line, StrLen(k[1]) + StrLen(old) + 1)
        }
        out.Push(line)
    }
    return Join(out, "`n")
}

; In a "key=a, b,c" line, swap item old for new ("" drops it), keeping the
; spacing and any trailing comment.
CfgListReplace(line, old, new) {
    eq := InStr(line, "=")
    if !eq
        return line
    head := SubStr(line, 1, eq)
    rest := SubStr(line, eq + 1)
    cmt := ""
    if RegExMatch(rest, "\s+;.*$", &c) {
        cmt := c[0]
        rest := SubStr(rest, 1, StrLen(rest) - StrLen(cmt))
    }
    cr := ""
    if (SubStr(rest, -1) = "`r") {
        cr := "`r"
        rest := SubStr(rest, 1, -1)
    }
    items := []
    for it in StrSplit(rest, ",") {
        if (Trim(it) = old) {
            if (new = "")
                continue
            it := StrReplace(it, Trim(it), new)
        }
        items.Push(it)
    }
    return head Join(items, ",") cmt cr
}

; Where a new screen sits, as the second half of its suggested name. Built-in
; panels are left out of the ranking - "WorkRight" should mean the right-hand
; external at work, even with the laptop open beside it.
SuggestPosition(x, xs) {
    lo := x, hi := x
    for v in xs {
        lo := Min(lo, v)
        hi := Max(hi, v)
    }
    if (xs.Length <= 1)
        return "Main"
    if (x = lo)
        return "Left"
    if (x = hi)
        return "Right"
    return "Middle"
}

; "WorkLeft" -> "Work", "HomeRight2" -> "Home", "Laptop" -> "". The first half
; of each catalog name, so "Add monitor" can offer the places already in use.
NameLocation(name) {
    if RegExMatch(name, "i)^(.+?)(Left|Right|Middle|Center|Centre|Main)\d*$", &m)
        return m[1]
    return ""
}

; A name not yet in the catalog: WorkLeft, else WorkLeft2, WorkLeft3...
UniqueName(want, taken) {
    if !ArrayHas(taken, want)
        return want
    n := 2
    while ArrayHas(taken, want n)
        n++
    return want n
}

; Take a catalog monitor out of config.ini: its [Monitor.<name>] section, its
; entry in Names= and RotateTarget=, and its key in every profile section.
; Everything else - comments included - is left exactly as it was.
CfgRemoveMonitor(text, name) {
    out := []
    sec := ""
    skipping := false
    for line in StrSplit(text, "`n") {
        t := Trim(line, " `t`r")
        if RegExMatch(t, "^\[(.+)\]$", &m) {
            sec := m[1]
            skipping := (sec = "Monitor." name)
            if skipping
                continue
        } else if skipping {
            ; The section's own lines go; a comment banner that introduces the
            ; NEXT section (it starts with "; ===" or "; ---") is kept.
            if !RegExMatch(t, "^;\s*[=-]{10,}")
                continue
            skipping := false
        } else if ((sec = "Monitors" && RegExMatch(t, "i)^Names\s*="))
                || (sec = "Options"  && RegExMatch(t, "i)^RotateTarget\s*="))) {
            line := CfgListReplace(line, name, "")
        } else if (RegExMatch(sec, "i)^(Profile|Soft|Preset)\.")
                && RegExMatch(t, "i)^\Q" name "\E\s*=")) {
            continue
        }
        out.Push(line)
    }
    return Join(out, "`n")
}
