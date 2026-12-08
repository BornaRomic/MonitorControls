; ===========================================================================
;  Catalog.ahk - screens the catalog has not met yet.
;
;  config.ini lists every monitor you have used, at every desk: HomeLeft,
;  HomeRight, WorkLeft, WorkRight, Laptop. Only the ones plugged in right now
;  are touched. When a screen turns up that is not in the list, this asks once:
;
;      New screen: DELL U2722D (BBK69H3), on the left     [Add...] [Ignore] [Later]
;
;  Add      names it (location + position: WorkLeft), asks it over DDC/CI
;           what inputs and picture presets it has (Detect-Monitors.ps1
;           -AddKey), and opens the tuner so it can be given a level in each
;           profile. It starts out in none of them, so nothing changes on it
;           until you say so.
;  Ignore   remembered in [Monitors] Ignore= - a meeting-room TV never asks
;           again. Focus and idle dim still cover it; they need no catalog.
;  Later    asks again next time the app starts.
; ===========================================================================

global NewQueue    := []      ; unknown displays waiting for an answer
global NewAsked    := Map()   ; identity -> true, already asked this session
global NewGui      := ""
global NewOverlay  := ""
global NewAddedAny := false

IgnoredIds() {
    out := []
    for it in StrSplit(Clean(IniRead(CfgFile, "Monitors", "Ignore", "")), ",")
        if ((it := Trim(it)) != "")
            out.Push(it)
    return out
}

; Built-in panels answer WMI brightness and nothing else - which is how one
; is told apart from an external screen when it is added.
InternalKeys() {
    keys := []
    try {
        for b in ComObjGet("winmgmts:\\.\root\wmi").ExecQuery("SELECT InstanceName FROM WmiMonitorBrightness")
            if RegExMatch(b.InstanceName, "i)^DISPLAY\\([^\\]+)\\", &m)
                keys.Push(m[1])
    }
    return keys
}

UnknownDisplays() {
    ign := IgnoredIds()
    out := []
    for d in Displays {
        if (d.key = "" || MonIndexOfDevice(d.device))
            continue
        if ArrayHas(ign, MonitorIdentity(d.key, d.serial))
            continue
        out.Push(d)
    }
    return out
}

; Called at start and after every display change.
CheckNewMonitors() {
    for d in UnknownDisplays() {
        id := MonitorIdentity(d.key, d.serial)
        if NewAsked.Has(id)
            continue
        NewAsked[id] := true
        NewQueue.Push(d)
    }
    if (NewQueue.Length && !NewGui)
        ShowNextNew()
}

; "on the left", "in the middle", "on the right" - externals only, so the
; laptop panel beside them does not shift the answer.
NewPosition(d) {
    internal := InternalKeys()
    xs := []
    for o in Displays
        if !ArrayHas(internal, o.key)
            xs.Push(o.x)
    return ArrayHas(internal, d.key) ? "Laptop" : SuggestPosition(d.x, xs)
}

ShowNextNew() {
    global NewGui
    NewHideOverlay()
    if !NewQueue.Length {
        NewGui := ""
        if NewAddedAny {
            global NewAddedAny := false
            ShowTuner()
        }
        return
    }
    d := NewQueue[1]
    pos := NewPosition(d)
    where := (pos = "Laptop") ? "the built-in screen"
           : (pos = "Main") ? "the only external screen"
           : (pos = "Middle") ? "in the middle" : ("on the " StrLower(pos))

    g := Gui("+AlwaysOnTop +ToolWindow", "MonitorControls - new screen")
    g.SetFont("s9", "Segoe UI")
    g.MarginX := 14, g.MarginY := 12
    g.Add("Text", "w340", "A screen MonitorControls has not seen before:")
    g.SetFont("s11 bold")
    g.Add("Text", "w340 y+4", d.panel (d.serial != "" ? "   " d.serial : ""))
    g.SetFont("s9 norm")
    g.Add("Text", "w340 y+2 cGray", where "  -  " d.key (d.serial != "" ? " / " d.serial : ""))
    g.Add("Text", "w340 y+10", "Add it to give it a level in each profile. Focus and idle dim already cover it.")
    g.Add("Button", "w104 y+14 Default", "Add...").OnEvent("Click", (*) => NewAdd(d))
    g.Add("Button", "x+8 w104", "Ignore").OnEvent("Click", (*) => NewIgnore(d))
    g.Add("Button", "x+8 w104", "Later").OnEvent("Click", (*) => NewDone())
    g.OnEvent("Close", (*) => NewDone())
    g.OnEvent("Escape", (*) => NewDone())
    NewGui := g

    ; Bottom-right of the primary screen's work area, out of the way.
    g.Show("Hide AutoSize")
    g.GetPos(, , &w, &h)
    MonitorGetWorkArea(MonitorGetPrimary(), &l, &t, &r, &b)
    g.Show("NoActivate x" (r - w - 16) " y" (b - h - 16))

    NewShowOverlay(d)
}

; A big label on the screen in question, so "which one is that?" answers
; itself. Click-through, and gone as soon as the question is.
NewShowOverlay(d) {
    global NewOverlay
    if (d.w <= 0)
        return
    o := Gui("+AlwaysOnTop -Caption +ToolWindow +E0x20")   ; WS_EX_TRANSPARENT
    o.BackColor := "1F1F1F"
    o.MarginX := 28, o.MarginY := 18
    o.SetFont("s26 cWhite bold", "Segoe UI")
    o.Add("Text", , "This screen")
    o.SetFont("s12 cSilver norm")
    o.Add("Text", "y+2", d.panel (d.serial != "" ? "  " d.serial : ""))
    o.Show("Hide AutoSize")
    o.GetPos(, , &w, &h)
    o.Show("NoActivate x" (d.x + (d.w - w) // 2) " y" (d.y + (d.h - h) // 2))
    WinSetTransparent(225, o)
    NewOverlay := o
}

NewHideOverlay() {
    global NewOverlay
    if NewOverlay {
        try NewOverlay.Destroy()
        NewOverlay := ""
    }
}

NewDone() {
    global NewGui
    if NewGui {
        try NewGui.Destroy()
        NewGui := ""
    }
    if NewQueue.Length
        NewQueue.RemoveAt(1)
    ShowNextNew()
}

NewIgnore(d) {
    ign := IgnoredIds()
    id := MonitorIdentity(d.key, d.serial)
    if !ArrayHas(ign, id)
        ign.Push(id)
    try IniWrite(Join(ign, ","), CfgFile, "Monitors", "Ignore")
    Flash(d.panel " will not be asked about again (Settings > Monitors to undo)")
    NewDone()
}

; ---------------------------------------------------------------------------
;  Naming it. Location + position, so profiles read "WorkLeft=20" and stay
;  readable with five screens in the catalog.
; ---------------------------------------------------------------------------
NewAdd(d) {
    if NewGui
        NewGui.Hide()

    pos := NewPosition(d)
    taken := []
    locs := []
    for m in Mons {
        taken.Push(m.name)
        if ((l := NameLocation(m.name)) != "" && !ArrayHas(locs, l))
            locs.Push(l)
    }
    for l in ["Home", "Work"]
        if !ArrayHas(locs, l)
            locs.Push(l)

    ; Adding to a desk that already has catalogued screens? Same location.
    ; Otherwise this is a new desk, and the box starts empty.
    loc := ""
    for m in Mons
        if (m.attached && m.type != "Internal" && (l := NameLocation(m.name)) != "") {
            loc := l
            break
        }

    g := Gui("+AlwaysOnTop +ToolWindow +Owner", "Add " d.panel)
    g.SetFont("s9", "Segoe UI")
    g.MarginX := 14, g.MarginY := 12
    g.Add("Text", "w300", "Name it by where it is: the location, then the position.")
    g.Add("Text", "xm y+12 w70 h23 +0x200", "Location")
    cLoc := g.Add("ComboBox", "x+4 yp w150", locs)
    cLoc.Text := loc
    g.Add("Text", "xm y+8 w70 h23 +0x200", "Position")
    cPos := g.Add("ComboBox", "x+4 yp w150", ["Left", "Middle", "Right", "Main", "Laptop"])
    cPos.Text := pos
    g.Add("Text", "xm y+12 w70 h23 +0x200", "Name")
    cName := g.Add("Edit", "x+4 yp w150")
    g.Add("Text", "xm y+8 w70 h23 +0x200", "Label")
    cLabel := g.Add("Edit", "x+4 yp w220", d.panel)
    cHint := g.Add("Text", "xm y+8 w300 cGray", "")
    g.Add("Button", "xm y+12 w96 Default", "Add").OnEvent("Click", (*) => Submit())
    g.Add("Button", "x+8 w96", "Cancel").OnEvent("Click", (*) => Cancel())
    g.OnEvent("Close", (*) => Cancel())
    g.OnEvent("Escape", (*) => Cancel())

    ; The name follows Location / Position until it is typed into by hand.
    ; Setting .Value fires the Edit's own Change event, hence "setting".
    st := { manual: false, setting: false }
    Suggest(*) {
        if st.manual
            return
        p := cPos.Text = "Laptop" ? "Laptop" : Trim(cLoc.Text) . cPos.Text
        st.setting := true
        cName.Value := UniqueName(RegExReplace(p, "[^A-Za-z0-9_]", ""), taken)
        st.setting := false
    }
    Typed(*) {
        if !st.setting
            st.manual := true
    }
    cLoc.OnEvent("Change", Suggest)
    cPos.OnEvent("Change", Suggest)
    cName.OnEvent("Change", Typed)
    Suggest()
    g.Show()

    Cancel() {
        g.Destroy()
        if NewGui
            NewGui.Show("NoActivate")
    }

    Submit() {
        name := Trim(cName.Value)
        if !RegExMatch(name, "^[A-Za-z0-9_]+$") {
            cHint.Value := "Letters, digits and underscores only."
            return
        }
        if ArrayHas(taken, name) {
            cHint.Value := "'" name "' is already in the catalog."
            return
        }
        label := Trim(cLabel.Value)
        type := ArrayHas(InternalKeys(), d.key) ? "Internal" : "External"
        cHint.Value := "Asking the monitor what it supports..."
        g.Opt("+Disabled")
        code := PsRunWait("Detect-Monitors.ps1", "-AddKey " d.key
             . (d.serial != "" ? " -AddSerial " d.serial : "")
             . " -AddName " name
             . ' -AddLabel "' StrReplace(label, '"', "") '"'
             . " -AddType " type)
        g.Destroy()
        if (code != 0) {
            MsgBox("Adding " name " failed (exit code " code ").`n`nThe console that opens next shows why.", "MonitorControls", "Icon!")
            PsRunVisible("Detect-Monitors.ps1", "-AddKey " d.key " -AddSerial " d.serial " -AddName " name " -AddType " type)
            if NewGui
                NewGui.Show("NoActivate")
            return
        }
        ReloadConfigLive()
        global NewAddedAny := true
        Flash("Added " name " - give it a level in each profile")
        NewDone()
    }
}
