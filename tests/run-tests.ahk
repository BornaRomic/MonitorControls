#Requires AutoHotkey v2.0
; ===========================================================================
;  run-tests.ahk - the pure helpers in lib\Util.ahk, exercised directly.
;
;  Nothing here touches a monitor, the config or the screen. Run it from a
;  terminal and read the result off stdout:
;
;      "C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe" /ErrorStdOut tests\run-tests.ahk
;
;  Exit code is the number of failures.
; ===========================================================================
#Include ..\lib\Util.ahk

global Passed := 0, Failed := 0, Out := ""

Eq(name, got, want) {
    global Passed, Failed, Out
    if (got == want) {
        Passed++
    } else {
        Failed++
        Out .= "FAIL  " name "`n      got:  " String(got) "`n      want: " String(want) "`n"
    }
}

; --- EDID --------------------------------------------------------------------
; A 128-byte EDID as RegRead returns it: hex, two characters a byte. Built
; here with a serial descriptor (0xFF) at 54 and a name descriptor (0xFC) at
; 72, padded the way panels pad them (0x0A then spaces).
EdidHex(serial, name) {
    bytes := []
    loop 128
        bytes.Push(0)
    Put(off, tag, text) {
        bytes[off + 1] := 0, bytes[off + 2] := 0, bytes[off + 3] := 0, bytes[off + 4] := tag
        loop 13 {
            c := A_Index <= StrLen(text) ? Ord(SubStr(text, A_Index, 1))
               : (A_Index = StrLen(text) + 1 ? 0x0A : 0x20)
            bytes[off + 5 + A_Index] := c
        }
    }
    ; Mark the other two descriptors as something else (a range-limits block),
    ; so only the two we placed can match.
    bytes[91 + 3] := 0xFD, bytes[109 + 3] := 0xFD
    if (serial != "")
        Put(54, 0xFF, serial)
    if (name != "")
        Put(72, 0xFC, name)
    hex := ""
    for b in bytes
        hex .= Format("{:02X}", b)
    return hex
}

h := EdidHex("BBK69H3", "DELL U2722D")
Eq("EdidText serial",           EdidText(h, 0xFF), "BBK69H3")
Eq("EdidText name",             EdidText(h, 0xFC), "DELL U2722D")
Eq("EdidText missing tag",      EdidText(EdidHex("", "X"), 0xFF), "")
Eq("EdidText short hex",        EdidText("00FF", 0xFF), "")
Eq("HexByte",                   HexByte("0A1BFF", 2), 255)
Eq("HexByte past end",          HexByte("0A", 3), -1)

; --- identity ----------------------------------------------------------------
Eq("match key+serial",          MonitorMatches("DEL422D", "BBK69H3", "DEL422D", "BBK69H3"), true)
Eq("twin with other serial",    MonitorMatches("DEL422D", "BBK69H3", "DEL422D", "J3J69H3"), false)
Eq("no serial in config",       MonitorMatches("PHLC323", "", "PHLC323", "1322131231233"), true)
Eq("other key",                 MonitorMatches("PHLC323", "", "DELD0F3", ""), false)
Eq("empty config key",          MonitorMatches("", "", "", ""), false)
; A Dell shows a different product id on each input (D0F3 on HDMI, D0F4 on
; DP), so with a serial it is the serial that decides - within one maker.
Eq("same serial, other port id", MonitorMatches("DELD0F3", "3XGSF43", "DELD0F4", "3XGSF43"), true)
Eq("same serial, other maker",  MonitorMatches("DELD0F3", "3XGSF43", "PHLC323", "3XGSF43"), false)
Eq("no serial, other port id",  MonitorMatches("DELD0F3", "", "DELD0F4", ""), false)

; --- inputs ------------------------------------------------------------------
Eq("InputLow Dell DP",          InputLow(3855), 15)
Eq("InputLow plain",            InputLow(17), 17)
Eq("InputLow not a number",     InputLow(""), "")

; --- dimming -----------------------------------------------------------------
Eq("DimTarget neutral",         DimTarget(1.0, 1.0, 1.0), 1.0)
Eq("DimTarget stacks",          Round(DimTarget(0.45, 0.6, 1.0), 3), 0.27)
Eq("DimTarget 5% floor",        DimTarget(0.05, 0.05, 0.05), 0.05)
Eq("DimTarget Windows floor",   DimTarget(0.45, 0.45, 1.0, 0.5), 0.5)
Eq("DimTarget above floor",     Round(DimTarget(0.9, 1.0, 1.0, 0.5), 3), 0.9)

; --- small helpers -----------------------------------------------------------
Eq("Clean strips comment",      Clean("45   `; night"), "45")
Eq("ArrayHas yes",              ArrayHas([1, 2, 3], 2), true)
Eq("ArrayHas no",               ArrayHas([1, 2, 3], 4), false)
p := ParsePresets("5:6500K, 11")
Eq("ParsePresets count",        p.Length, 2)
Eq("ParsePresets MCCS name",    p[2].label, "User 1")

#Include tests-catalog.ahk

FileAppend(Out . Format("{:d} passed, {:d} failed`n", Passed, Failed), "*")
ExitApp(Failed)
