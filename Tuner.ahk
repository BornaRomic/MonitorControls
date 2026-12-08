; ===========================================================================
;  Tuner.ahk - the "design a profile by eye" window  (Ctrl+Alt+T)
;
;  Editing config.ini means guessing a number, saving, pressing a hotkey and
;  looking at the result. This does the loop the other way round: drag a
;  slider, watch the screen change, press Save once it looks right.
;
;  Everything is applied live:
;     external brightness / contrast  ->  ControlMyMonitor, debounced (see
;                                         TunerFlush - DDC/CI is slow and a
;                                         drag would otherwise queue hundreds
;                                         of calls)
;     internal panel brightness       ->  Adjust-Brightness.ps1 via WMI,
;                                         debounced and fired-and-forgotten
;     soft dim / gamma / warmth       ->  DllCall straight to the GPU, instant
;
;  Save writes back into [Profile.<name>] and [Soft.<name>] of the same
;  config.ini everything else reads, so a tuned profile is an ordinary
;  profile: it works from the hotkey, the tray, and Set-Profile.ps1 at logon.
; ===========================================================================

global TunerGui   := ""
global TunerRows  := Map()   ; Mons index -> controls; only attached monitors get a row
global TunerVals  := []      ; the model, survives a rebuild
global TunerDdl   := ""
global TunerHint  := ""
global TunerLive  := true
global TunerLink  := false
global TunerSoft  := false   ; show the GPU soft-dim sliders
global TunerExtra := false   ; show the picture-preset row
global TunerProf  := ""
global TunerDirty := Map()
global TunerBusy  := false   ; suppress events while repopulating controls

global TunerTab   := ""      ; the Tab3 control
global SettingsTab := 1      ; which tab is showing - survives a rebuild
global TunerPos   := ""      ; where the window was, so a rebuild does not jump

; ---------------------------------------------------------------------------
ShowTuner() => ShowSettings(1)

; tab: 1 Profiles, 2 Monitors, 3 Automation, 4 Hotkeys
ShowSettings(tab := 1) {
    global TunerGui, TunerProf, SettingsTab
    SettingsTab := tab

    ; Rebuilt on every open: which screens are plugged in changes between
    ; opens (home, work, the sofa).
    TunerInitVals()

    ; Open on the profile that is actually applied, not the first one in the
    ; file - the question being asked is nearly always "tweak what I have".
    TunerProf := TunerHasProfile(CurProfile) ? CurProfile : (Profiles.Length ? Profiles[1] : "")

    if (TunerProf != "")
        TunerLoadProfile(TunerProf)

    TunerBuild()
    TunerShowWin()

    ; Then settle the sliders on what the screens really show. A DDC read is
    ; 50-150 ms per value, so the window appears first and catches up.
    SetTimer(() => TunerReadLive(true), -30)
}

TunerHasProfile(name) {
    for p in Profiles
        if (p = name)
            return true
    return false
}

TunerInitVals() {
    global TunerVals := []
    for m in Mons {
        TunerVals.Push({ attached: m.attached
                       , saved: ""           ; snapshot of the profile as stored
                       , include: true
                       , bright: 50
                       , useContrast: false
                       , contrast: 50
                       , soft: false
                       , level: 100          ; 5..100  -> 0.05..1.00
                       , gamma: 100          ; 30..300 -> 0.30..3.00
                       , warmth: 0           ; 0..100  -> 0.00..1.00
                       , usePreset: false
                       , preset: m.presets.Length ? m.presets[1].val : 0 })
    }
}

; ---------------------------------------------------------------------------
;  config.ini -> the model
; ---------------------------------------------------------------------------
TunerLoadProfile(name) {
    global TunerProf := name

    for i, m in Mons {
        v := TunerVals[i]

        raw := Clean(IniRead(CfgFile, "Profile." name, m.name, ""))
        if (raw = "") {
            v.include := false
        } else {
            v.include := true
            parts := StrSplit(raw, ",")
            v.bright := TunerNum(parts[1], v.bright)
            if (parts.Length > 1) {
                v.useContrast := true
                v.contrast := TunerNum(parts[2], v.contrast)
            } else {
                v.useContrast := false
            }
        }

        soft := Clean(IniRead(CfgFile, "Soft." name, m.name, ""))
        if (soft = "") {
            v.soft   := false
            v.level  := 100
            v.gamma  := 100
            v.warmth := 0
        } else {
            sp := StrSplit(soft, ",")
            v.soft   := true
            v.level  := TunerPct(sp.Has(1) ? sp[1] : "", 100)
            v.gamma  := TunerPct(sp.Has(2) ? sp[2] : "", 100)
            v.warmth := TunerPct(sp.Has(3) ? sp[3] : "", 0)
        }

        pre := Clean(IniRead(CfgFile, "Preset." name, m.name, ""))
        if (pre != "" && IsInteger(pre)) {
            v.usePreset := true
            v.preset := Integer(pre)
        } else {
            v.usePreset := false
        }

        v.saved := TunerSnapshot(v)
    }
}

; What the profile holds, so a slider that has moved away from it can say so.
TunerSnapshot(v) => { include: v.include, bright: v.bright
                    , useContrast: v.useContrast, contrast: v.contrast
                    , soft: v.soft, level: v.level, gamma: v.gamma, warmth: v.warmth }

; "20" when it matches the profile, "20  (saved 45)" when it does not.
TunerDiff(now, saved, shown := "", savedShown := "") {
    if (shown = "")
        shown := now
    if (savedShown = "")
        savedShown := saved
    return (now = saved) ? shown : (shown "  (saved " savedShown ")")
}

TunerNum(s, fallback) {
    s := Trim(s)
    return (s != "" && IsNumber(s)) ? Round(Number(s)) : fallback
}

; "0.45" -> 45 slider units
TunerPct(s, fallback) {
    s := Trim(s)
    return (s != "" && IsNumber(s)) ? Round(Number(s) * 100) : fallback
}

; Pull whatever the screens are showing right now into the sliders: panel
; brightness and contrast over DDC/CI, the built-in panel over WMI, and the
; soft dim from what Dimmer.ahk holds. Runs on every open, and from the
; "Read screens" button - so a level dialled in on the monitor's own OSD can
; be captured as a profile.
TunerReadLive(quiet := false) {
    if !TunerGui
        return
    internal := TunerReadInternal()
    for i, m in Mons {
        v := TunerVals[i]
        if !v.attached
            continue

        if (m.type = "Internal") {
            if (internal >= 0)
                v.bright := internal
        } else if (m.target != "") {
            b := RunWait('"' CMM '" /GetValue "' m.target '" 10', , "Hide")
            if (b >= 0 && b <= 100)
                v.bright := b
            c := RunWait('"' CMM '" /GetValue "' m.target '" 12', , "Hide")
            if (c >= 0 && c <= 100)
                v.contrast := c
        }

        ; The soft dim on screen is the profile's base - focus and idle dim
        ; are moods, not settings, so they are left out.
        base := m.base
        if (base.level < 0.999 || Abs(base.gamma - 1.0) > 0.005 || base.warmth > 0.005) {
            v.soft   := true
            v.level  := Round(base.level * 100)
            v.gamma  := Round(base.gamma * 100)
            v.warmth := Round(base.warmth * 100)
        }
    }
    TunerRefresh()
    if !quiet
        Flash("Read the current values off the monitors")
}

; Built-in panel brightness, 0-100, or -1. WMI straight from here - no
; PowerShell round trip.
TunerReadInternal() {
    try {
        for b in ComObjGet("winmgmts:\\.\root\wmi").ExecQuery("SELECT CurrentBrightness FROM WmiMonitorBrightness")
            return b.CurrentBrightness
    }
    return -1
}

; ---------------------------------------------------------------------------
;  The Settings window: Profiles (the tuner), Monitors, Automation, Hotkeys.
;  Rebuilt from scratch when the soft-dim rows are toggled or the catalog
;  changes - a few fixed layouts is far less code than reflowing one. The
;  tab and the window position are carried across a rebuild.
; ---------------------------------------------------------------------------
TunerBuild() {
    global TunerGui, TunerRows, TunerDdl, TunerHint, TunerTab, SettingsTab, TunerPos

    if (TunerGui) {
        try {
            if DllCall("IsWindowVisible", "ptr", TunerGui.Hwnd) {
                TunerGui.GetPos(&px, &py)
                TunerPos := "x" px " y" py
            }
        }
        try SettingsTab := TunerTab.Value
        try TunerGui.Destroy()
        TunerGui := ""
    }
    TunerRows := Map()

    W    := 556          ; content width
    LBL  := 78           ; label column
    SLD  := 288          ; slider column
    VAL  := 120          ; readout column - room for "(saved 45)"
    X0   := 26           ; left edge inside the tab
    xLbl := X0 + 10
    xSld := xLbl + LBL
    xVal := xSld + SLD + 8

    g := Gui("-MaximizeBox", "MonitorControls - Settings")
    g.SetFont("s9", "Segoe UI")
    g.MarginX := 12
    g.MarginY := 12
    TunerGui := g

    TunerTab := g.Add("Tab3", "xm ym", ["Profiles", "Monitors", "Automation", "Hotkeys"])
    TunerTab.OnEvent("Change", TunerTabChanged)
    TunerTab.UseTab(1)

    ; --- header ------------------------------------------------------------
    g.Add("Text", "x" X0 " y+14 w46 h23 +0x200", "Profile")
    TunerDdl := g.Add("DropDownList", "x+4 yp w150 h300", Profiles)
    TunerSelectProfile(TunerProf)
    TunerDdl.OnEvent("Change", (*) => TunerPickProfile())

    g.Add("Button", "x+8 yp w86 h23", "Revert").OnEvent("Click", (*) => TunerRevert())
    g.Add("Button", "x+6 yp w96 h23", "Read screens").OnEvent("Click", (*) => TunerReadLive())

    ; Three lines: where the edits go, what "(saved n)" means, and which
    ; plugged-in screens this profile does not cover yet.
    TunerHint := g.Add("Text", "x" X0 " y+8 w" W " h46 cGray", "")
    TunerSetHint()

    ; --- one block per attached monitor ------------------------------------
    ; A monitor that is not plugged in has nothing to preview on, and its
    ; stored values are left exactly as they are when this profile is saved.
    away := []
    hdrDevs := HdrDevices()
    for i, m in Mons {
        v := TunerVals[i]
        if !v.attached {
            away.Push(m.name)
            continue
        }
        row := {}

        ; Gamma ramps do nothing on a screen in HDR - say so where the soft
        ; dim sliders are, rather than leave them silently dead.
        hdr := ArrayHas(hdrDevs, m.dev) ? "   -  HDR is on: soft dim has no effect here" : ""
        g.SetFont("s9 bold")
        row.inc := g.Add("Checkbox", "x" X0 " y+10 w" W " h20"
                       , m.name "    " m.label (m.type = "Internal" ? "   (built-in)" : "") hdr)
        row.inc.Value := v.include
        row.inc.OnEvent("Click", TunerToggleInclude.Bind(i))
        g.SetFont("s9 norm")

        row.b  := g.Add("Slider", "x" xSld " y+6 w" SLD " Range0-100 Page5 NoTicks", v.bright)
        row.bl := g.Add("Text", "x" xLbl " yp+2 w" LBL " h20", "Brightness")
        row.bv := g.Add("Text", "x" xVal " yp w" VAL " h20", v.bright)
        row.b.OnEvent("Change", TunerBright.Bind(i))

        if (m.type != "Internal") {
            row.con   := g.Add("Slider", "x" xSld " y+6 w" SLD " Range0-100 Page5 NoTicks", v.contrast)
            row.conOn := g.Add("Checkbox", "x" xLbl " yp+2 w" LBL " h20", "Contrast")
            row.conOn.Value := v.useContrast
            row.conOn.OnEvent("Click", TunerToggleContrast.Bind(i))
            row.conv := g.Add("Text", "x" xVal " yp w" VAL " h20", v.contrast)
            row.con.OnEvent("Change", TunerContrast.Bind(i))
        }

        if (TunerSoft) {
            row.softOn := g.Add("Checkbox", "x" xLbl " y+8 w" (W - 20) " h20"
                              , "Soft dim on the GPU - goes below the panel's own 0")
            row.softOn.Value := v.soft
            row.softOn.OnEvent("Click", TunerToggleSoft.Bind(i))

            row.lvl := g.Add("Slider", "x" xSld " y+4 w" SLD " Range5-100 Page5 NoTicks", v.level)
            g.Add("Text", "x" xLbl " yp+2 w" LBL " h20", "   Output")
            row.lvlv := g.Add("Text", "x" xVal " yp w" VAL " h20", v.level "%")
            row.lvl.OnEvent("Change", TunerSoftChange.Bind(i))

            row.gam := g.Add("Slider", "x" xSld " y+4 w" SLD " Range30-300 Page10 NoTicks", v.gamma)
            g.Add("Text", "x" xLbl " yp+2 w" LBL " h20", "   Gamma")
            row.gamv := g.Add("Text", "x" xVal " yp w" VAL " h20", TunerF2(v.gamma))
            row.gam.OnEvent("Change", TunerSoftChange.Bind(i))

            row.wrm := g.Add("Slider", "x" xSld " y+4 w" SLD " Range0-100 Page5 NoTicks", v.warmth)
            g.Add("Text", "x" xLbl " yp+2 w" LBL " h20", "   Warmth")
            row.wrmv := g.Add("Text", "x" xVal " yp w" VAL " h20", TunerF2(v.warmth))
            row.wrm.OnEvent("Change", TunerSoftChange.Bind(i))
        }

        ; Picture preset (VCP 14). Only monitors that listed their accepted
        ; values in config.ini get a row - see ParsePresets.
        if (TunerExtra && m.type != "Internal") {
            if (m.presets.Length) {
                labels := []
                for p in m.presets
                    labels.Push(p.label)
                row.pre   := g.Add("DropDownList", "x" xSld " y+8 w160", labels)
                row.preOn := g.Add("Checkbox", "x" xLbl " yp+2 w" LBL " h20", "Preset")
                row.preOn.Value := v.usePreset
                row.preOn.OnEvent("Click", TunerTogglePreset.Bind(i))
                ChoosePresetCtrl(row.pre, m.presets, v.preset)
                row.pre.OnEvent("Change", TunerPresetChange.Bind(i))
            }
        }

        TunerRows[i] := row
        TunerEnableRow(i)
        g.Add("Text", "x" X0 " y+10 w" W " h1 +0x10")     ; separator
    }
    if away.Length
        g.Add("Text", "x" X0 " y+8 w" W " cGray", "Not connected, kept as saved: " Join(away, ", "))

    ; --- footer ------------------------------------------------------------
    cLive := g.Add("Checkbox", "x" X0 " y+10 h20", "Live preview")
    cLive.Value := TunerLive
    cLive.OnEvent("Click", TunerSetLive)

    cLink := g.Add("Checkbox", "x+14 yp h20", "Link brightness")
    cLink.Value := TunerLink
    cLink.OnEvent("Click", TunerSetLink)

    cSoft := g.Add("Checkbox", "x+14 yp h20", "GPU soft dim")
    cSoft.Value := TunerSoft
    cSoft.OnEvent("Click", TunerSetSoftRows)

    cExtra := g.Add("Checkbox", "x+14 yp h20", "Picture preset")
    cExtra.Value := TunerExtra
    cExtra.OnEvent("Click", TunerSetExtraRows)

    g.Add("Button", "x" X0 " y+12 w96 h26", "Apply now").OnEvent("Click", (*) => TunerApplyAll())
    g.Add("Button", "x+6 yp w120 h26 Default", "Save").OnEvent("Click", (*) => TunerSave(TunerProf))
    g.Add("Button", "x+6 yp w110 h26", "Save as new...").OnEvent("Click", (*) => TunerSaveAs())

    ; --- the other tabs live in Settings.ahk ---------------------------------
    TunerTab.UseTab(2)
    SettingsMonitorsTab(g, X0, W)
    TunerTab.UseTab(3)
    SettingsAutoTab(g, X0, W)
    TunerTab.UseTab(4)
    SettingsHotkeysTab(g, X0, W)
    TunerTab.UseTab()

    g.Add("Button", "xm y+10 w72 h26", "Close").OnEvent("Click", (*) => TunerGui.Hide())
    TunerTab.Choose(SettingsTab)

    g.OnEvent("Close",  (*) => TunerGui.Hide())
    g.OnEvent("Escape", (*) => TunerGui.Hide())
}

TunerTabChanged(*) {
    global SettingsTab := TunerTab.Value
}

; Show at the last position, so a rebuild (ticking "GPU soft dim", renaming a
; monitor) does not make the window jump back to the middle of the screen.
TunerShowWin() {
    TunerGui.Show(TunerPos)
}

TunerF2(sliderUnits) => Format("{:.2f}", sliderUnits / 100.0)

; Select by index, not by .Text - assigning a name the list does not contain
; throws "Invalid value", and the list is one failed config write away from
; not containing a profile we just saved.
TunerSelectProfile(name) {
    for j, p in Profiles {
        if (p = name) {
            TunerDdl.Choose(j)
            return j
        }
    }
    if Profiles.Length
        TunerDdl.Choose(1)
    return 0
}

TunerSetHint() {
    if !TunerHint
        return
    missing := []
    for i, v in TunerVals
        if (v.attached && !v.saved.include)
            missing.Push(Mons[i].name)
    txt := "Editing [Profile." TunerProf "] in " RegExReplace(CfgFile, ".*\\", "") ". "
         . "Sliders show the screens as they are now; (saved n) is what the profile holds."
    if missing.Length
        txt .= "`nNot in " TunerProf " yet: " Join(missing, ", ") " - tick to add, then Save."
    TunerHint.Value := txt
}

TunerSetLive(ctrl, *) {
    global TunerLive := ctrl.Value
}

TunerSetLink(ctrl, *) {
    global TunerLink := ctrl.Value
}

TunerSetSoftRows(ctrl, *) {
    global TunerSoft := ctrl.Value
    TunerBuild()
    TunerShowWin()
}

TunerSetExtraRows(ctrl, *) {
    global TunerExtra := ctrl.Value
    TunerBuild()
    TunerShowWin()
}

; The preset dropdown lists labels, but the profile stores the VCP value, so
; the two are mapped through the monitor's own Presets= list.
ChoosePresetCtrl(ctrl, presets, val) {
    for j, p in presets {
        if (p.val = val) {
            ctrl.Choose(j)
            return
        }
    }
    if presets.Length
        ctrl.Choose(1)
}

TunerPresetValue(i) {
    row := TunerRows[i]
    idx := row.pre.Value
    ps  := Mons[i].presets
    return (idx >= 1 && idx <= ps.Length) ? ps[idx].val : 0
}

; ---------------------------------------------------------------------------
;  Push the model back into the controls, without changing the layout.
; ---------------------------------------------------------------------------
TunerRefresh() {
    global TunerBusy := true
    for i, row in TunerRows {
        v := TunerVals[i]
        row.inc.Value := v.include
        row.b.Value   := v.bright
        if row.HasProp("con") {
            row.conOn.Value := v.useContrast
            row.con.Value   := v.contrast
        }
        if row.HasProp("lvl") {
            row.softOn.Value := v.soft
            row.lvl.Value    := v.level
            row.gam.Value    := v.gamma
            row.wrm.Value    := v.warmth
        }
        TunerReadouts(i)
        if row.HasProp("pre") {
            row.preOn.Value := v.usePreset
            ChoosePresetCtrl(row.pre, Mons[i].presets, v.preset)
        }
        TunerEnableRow(i)
    }
    global TunerBusy := false
    TunerSetHint()
}

; The numbers next to the sliders, with "(saved n)" wherever the screen has
; moved away from what the profile holds. Only compared when the profile
; covers this monitor - otherwise there is nothing saved to differ from.
TunerReadouts(i) {
    row := TunerRows[i]
    v   := TunerVals[i]
    s   := v.saved
    cmp := s.include
    row.bv.Value := cmp ? TunerDiff(v.bright, s.bright) : v.bright
    if row.HasProp("con")
        row.conv.Value := (cmp && s.useContrast) ? TunerDiff(v.contrast, s.contrast) : v.contrast
    if row.HasProp("lvl") {
        sl := s.soft ? s.level  : 100
        sg := s.soft ? s.gamma  : 100
        sw := s.soft ? s.warmth : 0
        row.lvlv.Value := cmp ? TunerDiff(v.level, sl, v.level "%", sl "%") : v.level "%"
        row.gamv.Value := cmp ? TunerDiff(v.gamma, sg, TunerF2(v.gamma), TunerF2(sg)) : TunerF2(v.gamma)
        row.wrmv.Value := cmp ? TunerDiff(v.warmth, sw, TunerF2(v.warmth), TunerF2(sw)) : TunerF2(v.warmth)
    }
}

TunerEnableRow(i) {
    row := TunerRows[i]
    v   := TunerVals[i]

    row.b.Enabled := v.include
    if row.HasProp("con") {
        row.conOn.Enabled := v.include
        row.con.Enabled   := v.include && v.useContrast
    }
    if row.HasProp("lvl") {
        ; A monitor that is not attached right now has no \\.\DISPLAYn, so
        ; there is nothing to hang a gamma ramp on.
        attached := (Mons[i].dev != "")
        row.softOn.Enabled := v.include && attached
        on := v.include && v.soft && attached
        row.lvl.Enabled := on
        row.gam.Enabled := on
        row.wrm.Enabled := on
    }
    if row.HasProp("pre") {
        row.preOn.Enabled := v.include
        row.pre.Enabled   := v.include && v.usePreset
    }
}

; ---------------------------------------------------------------------------
;  Slider and checkbox handlers
; ---------------------------------------------------------------------------
TunerBright(i, ctrl, *) {
    if TunerBusy
        return
    v := TunerVals[i]
    delta := ctrl.Value - v.bright
    v.bright := ctrl.Value
    TunerReadouts(i)
    TunerMark(i)

    ; Linked mode moves the others by the same STEP, not to the same value.
    ; Different panels sit at wildly different numbers for the same apparent
    ; brightness - Left 20 against Right 45 here - so matching them outright
    ; would throw away the balance you just spent time finding.
    if (TunerLink && delta != 0) {
        global TunerBusy := true
        for j, other in TunerVals {
            if (j = i || !other.include || !TunerRows.Has(j))
                continue
            other.bright := Clamp(other.bright + delta, 0, 100)
            TunerRows[j].b.Value  := other.bright
            TunerReadouts(j)
            TunerMark(j)
        }
        global TunerBusy := false
    }
    TunerSchedule()
}

TunerContrast(i, ctrl, *) {
    if TunerBusy
        return
    TunerVals[i].contrast := ctrl.Value
    TunerReadouts(i)
    TunerMark(i)
    TunerSchedule()
}

TunerSoftChange(i, *) {
    if TunerBusy
        return
    row := TunerRows[i]
    v   := TunerVals[i]
    v.level  := row.lvl.Value
    v.gamma  := row.gam.Value
    v.warmth := row.wrm.Value
    TunerReadouts(i)
    if TunerLive
        TunerApplySoft(i)          ; a DllCall, so no debounce needed
}

TunerToggleInclude(i, ctrl, *) {
    TunerVals[i].include := ctrl.Value
    TunerEnableRow(i)
    if TunerLive {
        if ctrl.Value
            TunerApplyOne(i)
        TunerApplySoft(i)          ; unticking has to lift any ramp too
    }
}

TunerToggleContrast(i, ctrl, *) {
    TunerVals[i].useContrast := ctrl.Value
    TunerEnableRow(i)
    if (TunerLive && ctrl.Value) {
        TunerMark(i)
        TunerSchedule()
    }
}

TunerToggleSoft(i, ctrl, *) {
    TunerVals[i].soft := ctrl.Value
    TunerEnableRow(i)
    if TunerLive
        TunerApplySoft(i)          ; unticking resets the ramp
}

TunerPresetChange(i, *) {
    if TunerBusy
        return
    TunerVals[i].preset := TunerPresetValue(i)
    if TunerLive
        TunerApplyPreset(i)
}

TunerTogglePreset(i, ctrl, *) {
    TunerVals[i].usePreset := ctrl.Value
    TunerEnableRow(i)
    if (TunerLive && ctrl.Value)
        TunerApplyPreset(i)
}

; A preset switch makes the panel re-latch its whole picture pipeline, which
; can take a beat and can move brightness and contrast with it - so it is sent
; on its own rather than folded into the debounced brightness pass.
TunerApplyPreset(i) {
    m := Mons[i]
    v := TunerVals[i]
    if (!v.attached || !v.include || !v.usePreset || m.target = "")
        return
    CmmRun('/SetValue "' m.target '" 14 ' v.preset)
}

TunerPickProfile() {
    name := TunerDdl.Text
    if (name = "")
        return
    TunerLoadProfile(name)
    TunerRefresh()
    if TunerLive
        TunerApplyAll()
}

TunerRevert() {
    TunerLoadProfile(TunerProf)
    TunerRefresh()
    TunerApplyAll()
    Flash("Reverted to the saved '" TunerProf "'")
}

; ---------------------------------------------------------------------------
;  Applying
;
;  DDC/CI costs roughly 50-150 ms a call, so a slider drag is coalesced into
;  one pass 180 ms after the last movement rather than one call per tick.
; ---------------------------------------------------------------------------
TunerMark(i) {
    TunerDirty[i] := true
}

TunerSchedule() {
    if TunerLive
        SetTimer(TunerFlush, -180)
}

TunerFlush() {
    pending := TunerDirty
    global TunerDirty := Map()
    for i in pending
        TunerApplyOne(i)
}

TunerApplyOne(i) {
    m := Mons[i]
    v := TunerVals[i]
    if (!v.attached || !v.include)
        return

    if (m.type = "Internal") {
        PsRun("Adjust-Brightness.ps1", "-Set " v.bright " -Only " m.name)
        return
    }
    if (m.target = "")
        return

    CmmRun('/SetValueIfNeeded "' m.target '" 10 ' v.bright)
    if v.useContrast
        CmmRun('/SetValueIfNeeded "' m.target '" 12 ' v.contrast)
}

; Soft dim goes through Dimmer.ahk like everything else, so a preview composes
; with focus dim and idle dim instead of being stamped on by the next tick.
; Duration 0: the slider under your finger already is the animation.
TunerApplySoft(i) {
    v := TunerVals[i]
    if (Mons[i].dev = "")
        return

    if (!v.include || !v.soft)
        DimSetBase(i, 1.0, 1.0, 0.0)
    else
        DimSetBase(i, v.level / 100.0, v.gamma / 100.0, v.warmth / 100.0)

    DimCommit(0)

    ; Asked for darker than Windows allows: Dimmer.ahk holds the screen at the
    ; darkest level it accepted, so say why the slider stopped doing anything.
    d := DimOfMon(i)
    if (d && v.include && v.soft && d.floor > 0.051 && v.level / 100.0 < d.floor)
        Flash(Mons[i].name ": Windows will not go below " Round(d.floor * 100) "%.`n"
            . "Tray menu > Allow deeper dimming lifts the limit.")
}

TunerApplyAll() {
    global TunerDirty := Map()
    for i, v in TunerVals {
        if !v.attached
            continue
        TunerApplyOne(i)
        TunerApplyPreset(i)
        TunerApplySoft(i)
    }
}

; ---------------------------------------------------------------------------
;  Saving - straight back into config.ini, so a tuned profile is an ordinary
;  profile that the hotkeys, the tray menu and Set-Profile.ps1 all pick up.
; ---------------------------------------------------------------------------
TunerSave(name) {
    if (name = "") {
        TunerSaveAs()
        return
    }

    ; IniWrite edits in place and cannot be undone, and config.ini is hand
    ; commented - keep one copy back.
    try FileCopy(CfgFile, CfgFile ".bak", true)

    ; Two passes so the [Profile.x] keys land together and the [Soft.x] keys
    ; land together, instead of Windows interleaving two new sections.
    if TunerSectionIsNew("Profile." name)
        TunerEndWithBlankLine()

    for i, m in Mons {
        v := TunerVals[i]
        ; Not plugged in: nothing was previewed, so nothing is changed.
        if !v.attached
            continue
        if !v.include {
            try IniDelete(CfgFile, "Profile." name, m.name)
            continue
        }
        val := "" v.bright
        if (m.type != "Internal" && v.useContrast)
            val .= "," v.contrast
        IniWrite(val, CfgFile, "Profile." name, m.name)
    }

    softNew := TunerSectionIsNew("Soft." name)
    for i, m in Mons {
        v := TunerVals[i]
        if !v.attached
            continue
        if (!v.include || !v.soft) {
            try IniDelete(CfgFile, "Soft." name, m.name)
            continue
        }
        if softNew {
            TunerEndWithBlankLine()
            softNew := false
        }
        IniWrite(Format("{:.2f},{:.2f},{:.2f}", v.level / 100.0, v.gamma / 100.0, v.warmth / 100.0)
               , CfgFile, "Soft." name, m.name)
    }

    TunerSaveSection("Preset." name, "usePreset", "preset")

    ; What is on screen is now what the profile holds.
    for v in TunerVals
        v.saved := TunerSnapshot(v)

    ; A profile that did not exist a moment ago needs a tray entry and a
    ; Ctrl+Alt+n of its own.
    ReloadConfigLive()

    global TunerProf := name
    TunerDdl.Delete()
    TunerDdl.Add(Profiles)
    idx := TunerSelectProfile(name)
    TunerRefresh()

    Flash("Saved [Profile." name "]" (idx && idx <= 9 ? "   -   Ctrl+Alt+" idx : ""))
}

; One simple integer per monitor, written only when its checkbox is ticked.
; Used for [Preset.<profile>].
TunerSaveSection(section, flagProp, valueProp) {
    isNew := TunerSectionIsNew(section)
    for i, m in Mons {
        v := TunerVals[i]
        if !v.attached
            continue
        if (!v.include || m.type = "Internal" || !v.%flagProp%) {
            try IniDelete(CfgFile, section, m.name)
            continue
        }
        if isNew {
            TunerEndWithBlankLine()
            isNew := false
        }
        IniWrite(v.%valueProp%, CfgFile, section, m.name)
    }
}

TunerSectionIsNew(section) {
    return (IniRead(CfgFile, section, , "") = "")
}

; Windows appends a brand new section straight onto the last line, which turns
; a hand-commented config into a wall of text after a few saves. Give it a
; blank line to land after.
TunerEndWithBlankLine() {
    try {
        txt := FileRead(CfgFile)
        if (txt = "" || RegExMatch(txt, "\R\R$"))
            return
        FileAppend(RegExMatch(txt, "\R$") ? "`r`n" : "`r`n`r`n", CfgFile)
    }
}

TunerSaveAs() {
    ib := InputBox("Name for the new profile - letters, digits and underscores only.`n"
                 . "It becomes a [Profile.<name>] section in config.ini."
                 , "Save as new profile", "w380 h150", TunerProf)
    if (ib.Result != "OK")
        return

    name := Trim(ib.Value)
    if !RegExMatch(name, "^[A-Za-z0-9_]+$") {
        MsgBox "'" name "' is not a usable profile name.`n`nUse letters, digits and underscores only.", "MonitorControls", "Icon!"
        return
    }
    TunerSave(name)
}
