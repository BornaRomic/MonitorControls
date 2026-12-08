; ===========================================================================
;  Settings.ahk - the Monitors, Automation and Hotkeys tabs of the Settings
;  window (Ctrl+Alt+T). The Profiles tab is the tuner, in Tuner.ahk, which
;  also builds the window around all four.
;
;  Everything here writes config.ini for you - the same file, with its
;  comments kept - so there is no reason to open Notepad for day-to-day use.
;  "Edit config.ini" is still there for the rare thing that has no control.
; ===========================================================================

global SetMonLV := ""

; Rebuild the window from config.ini as it is now, on the same tab.
SettingsRefresh() {
    if !TunerGui
        return
    TunerInitVals()
    if (TunerProf != "" && TunerHasProfile(TunerProf))
        TunerLoadProfile(TunerProf)
    TunerBuild()
    TunerShowWin()
}

; Text-level edit of config.ini: one .bak kept, comments and BOM preserved.
CfgRewrite(transform) {
    txt := FileRead(CfgFile, "UTF-8")
    try FileCopy(CfgFile, CfgFile ".bak", true)
    f := FileOpen(CfgFile, "w", "UTF-8")
    f.Write(transform(txt))
    f.Close()
}

SectionTitle(g, X0, text) {
    g.SetFont("s9 bold")
    g.Add("Text", "x" X0 " y+16", text)
    g.SetFont("s9 norm")
}

; ===========================================================================
;  Monitors
; ===========================================================================
SettingsMonitorsTab(g, X0, W) {
    global SetMonLV
    g.Add("Text", "x" X0 " y+14 w" W " cGray"
        , "Every screen you use, at every desk. Only the ones plugged in right now are touched; "
        . "the rest keep their values in each profile until they are back.")

    lv := g.Add("ListView", "x" X0 " y+8 w" W " r7 -Multi Grid NoSortHdr"
              , ["Name", "Label", "Plugged in", "Hardware id", "Serial", "Inputs"])
    for m in Mons
        lv.Add(, m.name, m.label
             , m.attached ? (m.dev != "" ? StrReplace(m.dev, "\\.\", "") : "yes") : "-"
             , m.key, m.serial
             , (m.pc != "" || m.lap != "") ? (m.pc " / " m.lap) : "")
    for c, wd in [86, 130, 70, 80, 90, 96]
        lv.ModifyCol(c, wd)
    SetMonLV := lv

    g.Add("Button", "x" X0 " y+8 w90 h24", "Rename...").OnEvent("Click", (*) => MonRename())
    g.Add("Button", "x+6 yp w90 h24", "Remove...").OnEvent("Click", (*) => MonRemove())
    g.Add("Button", "x+6 yp w90 h24", "Identify").OnEvent("Click", (*) => MonIdentify())
    g.Add("Button", "x+6 yp w110 h24", "Tune profiles").OnEvent("Click", (*) => TunerTab.Choose(1))

    unknown := UnknownDisplays()
    SectionTitle(g, X0, "Screens not in the catalog")
    if unknown.Length {
        names := []
        for d in unknown
            names.Push(d.panel (d.serial != "" ? " (" d.serial ")" : ""))
        g.Add("Text", "x" X0 " y+6 w" W, "Plugged in now: " Join(names, ", "))
        g.Add("Button", "x" X0 " y+6 w110 h24", "Add...").OnEvent("Click", (*) => MonAskAgain())
    } else {
        g.Add("Text", "x" X0 " y+6 w" W " cGray", "Every screen plugged in right now is in the catalog.")
    }
    ign := IgnoredIds()
    if ign.Length {
        g.Add("Text", "x" X0 " y+10 w" W, "Ignored (never asked about): " Join(ign, ", "))
        g.Add("Button", "x" X0 " y+6 w110 h24", "Stop ignoring").OnEvent("Click", (*) => MonUnignore())
    }

    g.Add("Button", "x" X0 " y+18 w110 h24", "Edit config.ini").OnEvent("Click", (*) => Run('notepad.exe "' CfgFile '"'))
}

MonSelected() {
    row := SetMonLV ? SetMonLV.GetNext(0) : 0
    if (!row || row > Mons.Length) {
        MsgBox("Pick a monitor in the list first.", "MonitorControls", "Iconi")
        return 0
    }
    return row
}

MonRename() {
    if !(i := MonSelected())
        return
    old := Mons[i].name
    ib := InputBox("New name for " old " - letters, digits and underscores.`n"
                 . "Every profile is updated to match.", "Rename " old, "w340 h140", old)
    if (ib.Result != "OK")
        return
    new := Trim(ib.Value)
    if (new = old)
        return
    if !RegExMatch(new, "^[A-Za-z0-9_]+$") {
        MsgBox("'" new "' is not a usable name.", "MonitorControls", "Icon!")
        return
    }
    for m in Mons
        if (m.name = new) {
            MsgBox("'" new "' is already in the catalog.", "MonitorControls", "Icon!")
            return
        }
    CfgRewrite((t) => CfgRenameMonitor(t, old, new))
    ; Carry the soft dim on screen over to the new name, so the reload does not
    ; drop it until the next profile change.
    Mons[i].name := new
    ReloadConfigLive()
    SettingsRefresh()
    Flash("Renamed " old " to " new)
}

MonRemove() {
    if !(i := MonSelected())
        return
    name := Mons[i].name
    if (MsgBox("Remove " name " from the catalog?`n`nIts values in every profile go with it. "
             . "config.ini.bak keeps the file as it was.`nIf it is plugged in, you will be asked "
             . "about it again as a new screen.", "MonitorControls", "YesNo Icon?") != "Yes")
        return
    CfgRewrite((t) => CfgRemoveMonitor(t, name))
    ReloadConfigLive()
    SettingsRefresh()
    Flash("Removed " name)
}

MonIdentify() {
    if !(i := MonSelected())
        return
    m := Mons[i]
    for d in Displays
        if (d.device = m.dev) {
            ShowScreenLabel(d, m.name, m.label, 1800)
            return
        }
    Flash(m.name " is not plugged in right now")
}

MonAskAgain() {
    for d in UnknownDisplays()
        NewAsked.Delete(MonitorIdentity(d.key, d.serial))
    CheckNewMonitors()
}

MonUnignore() {
    try IniDelete(CfgFile, "Monitors", "Ignore")
    NewAsked.Clear()
    SettingsRefresh()
    CheckNewMonitors()
}

; A big label in the middle of one screen, gone after ms.
ShowScreenLabel(d, title, sub, ms) {
    o := Gui("+AlwaysOnTop -Caption +ToolWindow +E0x20")
    o.BackColor := "1F1F1F"
    o.MarginX := 28, o.MarginY := 18
    o.SetFont("s26 cWhite bold", "Segoe UI")
    o.Add("Text", , title)
    o.SetFont("s12 cSilver norm")
    o.Add("Text", "y+2", sub)
    o.Show("Hide AutoSize")
    o.GetPos(, , &w, &h)
    o.Show("NoActivate x" (d.x + (d.w - w) // 2) " y" (d.y + (d.h - h) // 2))
    WinSetTransparent(225, o)
    SetTimer(() => o.Destroy(), -ms)
}

; ===========================================================================
;  Automation
; ===========================================================================
SettingsAutoTab(g, X0, W) {
    c := {}

    ; --- schedule ------------------------------------------------------------
    SectionTitle(g, X0, "Profile by time of day")
    raw := Clean(IniRead(CfgFile, "Options", "AutoProfile", ""))
    cb := g.Add("Checkbox", "x" X0 " y+6", "On")
    cb.Value := SchedOn
    cb.Enabled := AutoSchedule.Length > 0
    cb.OnEvent("Click", (ctl, *) => (ctl.Value != SchedOn) ? ToggleSchedule() : "")
    g.Add("Text", "x" X0 " y+8 w76 h22 +0x200", "Schedule")
    c.sched := g.Add("Edit", "x+4 yp w" (W - 90), raw)
    g.Add("Text", "x" X0 " y+6 w76 h22 +0x200", "Latitude")
    c.lat := g.Add("Edit", "x+4 yp w70", Latitude ? Latitude : "")
    g.Add("Text", "x+16 yp w64 h22 +0x200", "Longitude")
    c.lon := g.Add("Edit", "x+4 yp w70", Longitude ? Longitude : "")
    g.Add("Text", "x" X0 " y+4 w" W " cGray"
        , "e.g.  Day@07:30, CodeNight@20:30   or   Day@sunrise, Night@sunset-30  (longitude is positive east)")

    ; --- focus dim -----------------------------------------------------------
    SectionTitle(g, X0, "Dim the screens you are not using")
    cf := g.Add("Checkbox", "x" X0 " y+6", "On   (Ctrl+Alt+F)")
    cf.Value := FocusDim > 0
    cf.OnEvent("Click", (ctl, *) => SetFocusDim(ctl.Value))
    g.Add("Text", "x" X0 " y+8 w76 h22 +0x200", "Dim them to")
    sl := g.Add("Slider", "x+4 yp w200 Range5-100 Page5 NoTicks ToolTip", Round(FocusDimSaved * 100))
    lv := g.Add("Text", "x+6 yp+3 w60", Round(FocusDimSaved * 100) "%")
    sl.OnEvent("Change", (ctl, *) => (lv.Value := ctl.Value "%", SetFocusDim(FocusDim > 0, ctl.Value / 100.0)))
    g.Add("Text", "x" X0 " y+10 w76 h22 +0x200", "After (ms)")
    c.fdelay := g.Add("Edit", "x+4 yp w70 Number", FocusDelay)

    ; --- idle dim ------------------------------------------------------------
    SectionTitle(g, X0, "Dim everything when you walk away")
    ci := g.Add("Checkbox", "x" X0 " y+6", "On")
    ci.Value := IdleAfter > 0
    ci.OnEvent("Click", (ctl, *) => SetIdleDim(ctl.Value))
    g.Add("Text", "x" X0 " y+8 w76 h22 +0x200", "After (s)")
    c.idle := g.Add("Edit", "x+4 yp w70 Number", IdleAfterSaved)
    g.Add("Text", "x+16 yp w64 h22 +0x200", "Dim to (%)")
    c.idleLvl := g.Add("Edit", "x+4 yp w50 Number", Round(IdleLevel * 100))
    g.Add("Text", "x" X0 " y+8 w76 h22 +0x200", "Fade (ms)")
    c.fade := g.Add("Edit", "x+4 yp w70 Number", FadeMs)
    g.Add("Text", "x+8 yp+3 cGray", "profile changes ease in over this; 0 snaps")

    g.Add("Button", "x" X0 " y+14 w140 h26", "Save these settings").OnEvent("Click", (*) => AutoSave(c))

    ; --- this PC -------------------------------------------------------------
    SectionTitle(g, X0, "This PC")
    st := LogonTaskState()
    cl := g.Add("Checkbox", "x" X0 " y+6", "Start MonitorControls when I sign in")
    cl.Value := st.on
    cl.OnEvent("Click", (ctl, *) => SetLogonTask(ctl.Value))
    if (st.note != "")
        g.Add("Text", "x" X0 " y+4 w" W " cMaroon", st.note)

    lim := GammaLimit()
    g.Add("Text", "x" X0 " y+10 w" (W - 170)
        , (lim >= 256) ? "Windows lets gamma dimming go as dark as asked."
                       : "Windows stops gamma dimming at about half brightness (its default).")
    if (lim < 256)
        g.Add("Button", "x+8 yp-4 w160 h24", "Allow deeper dimming...").OnEvent("Click", (*) => EnableDeepDim())

    hdr := []
    for dev in HdrDevices() {
        k := DimIndexOfDevice(dev)
        hdr.Push(k ? DimName(k) : dev)
    }
    g.Add("Text", "x" X0 " y+10 w" W (hdr.Length ? " cMaroon" : "")
        , hdr.Length ? ("HDR is on for " Join(hdr, ", ") " - Windows ignores gamma there, so soft, focus and idle dim do nothing on it.")
                     : "No screen is in HDR, so gamma dimming works on all of them.")

    g.Add("Button", "x" X0 " y+12 w110 h24", "Diagnostics").OnEvent("Click", (*) => Run('"' A_ScriptDir '\3-Debug.bat"', A_ScriptDir))
    g.Add("Button", "x+6 yp w110 h24", "Edit config.ini").OnEvent("Click", (*) => Run('notepad.exe "' CfgFile '"'))
    g.Add("Button", "x+6 yp w110 h24", "Reload").OnEvent("Click", (*) => Reload())
}

AutoSave(c) {
    global FocusDelay, IdleLevel, FadeMs
    SaveOption("AutoProfile", Trim(c.sched.Value))
    SaveOption("Latitude", Trim(c.lat.Value))
    SaveOption("Longitude", Trim(c.lon.Value))
    if IsInteger(c.fdelay.Value)
        SaveOption("FocusDimDelay", c.fdelay.Value)
    if IsInteger(c.idleLvl.Value)
        SaveOption("IdleDimLevel", Format("{:.2f}", Clamp(c.idleLvl.Value / 100.0, 0.05, 1.0)))
    if IsInteger(c.fade.Value)
        SaveOption("FadeMs", c.fade.Value)
    if (IsInteger(c.idle.Value) && c.idle.Value > 0)
        SaveOption("IdleDimAfter", c.idle.Value)
    ReloadConfigLive()
    if (SchedOn && AutoSchedule.Length)
        SchedCheck()
    SettingsRefresh()
    Flash("Saved to " RegExReplace(CfgFile, ".*\\", ""))
}

; HKLM\...\ICM GdiIcmGammaRange - 256 lifts Windows' clamp on gamma ramps.
GammaLimit() {
    try return RegRead("HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ICM", "GdiIcmGammaRange")
    return 0
}

; ---------------------------------------------------------------------------
;  Start at sign-in: a scheduled task that runs AutoHotkey with this script
;  (Setup-Startup.ps1 explains why not a .bat or the Startup folder).
;  "Launch MonitorControls" is the name an older, hand-made task used.
; ---------------------------------------------------------------------------
; Which sign-in task exists, and anything wrong with it. "Launch
; MonitorControls" is an older hand-made task that ran Start-Hotkeys.bat; it is
; reported whether or not the proper task exists, since both would run.
LogonTaskState() {
    st := { on: false, note: "" }
    for name in ["MonitorControls Hotkeys", "Launch MonitorControls"] {
        if !(t := LogonTaskGet(name))
            continue
        path := ""
        try path := t.Definition.Actions.Item(1).Path
        if (path != "" && !FileExist(Trim(path, '"'))) {
            st.note := "The sign-in task '" name "' runs " path ", which no longer exists. "
                     . (st.on ? "Untick and tick the box to remove it."
                              : "Tick the box to replace it with one that starts this app.")
            continue
        }
        st.on := true
    }
    return st
}

LogonTaskGet(name) {
    try {
        svc := ComObject("Schedule.Service")
        svc.Connect()
        return svc.GetFolder("\").GetTask(name)
    }
    return 0
}

SetLogonTask(on) {
    if on {
        code := PsRunWait("Setup-Startup.ps1", "-NoStart")
        if (code != 0) {
            MsgBox("Registering the sign-in task failed - the window that opens next shows why.", "MonitorControls", "Icon!")
            PsRunVisible("Setup-Startup.ps1", "-NoStart")
            return
        }
        ; The old hand-made task would start a second copy (or nothing).
        ok := LogonTaskDelete("Launch MonitorControls")
        Flash(ok ? "MonitorControls will start when you sign in"
                 : "Registered - but the old task 'Launch MonitorControls' is still there")
    } else {
        ok := LogonTaskDelete("MonitorControls Hotkeys") && LogonTaskDelete("Launch MonitorControls")
        Flash(ok ? "MonitorControls will no longer start at sign-in"
                 : "A sign-in task could not be removed")
    }
    SettingsRefresh()
}

; Deletes a task; true once it is gone. A task registered from an elevated
; window (4-Startup-Task.bat run as administrator) can only be deleted from
; one, so on "access denied" this asks Windows for elevation - a UAC prompt.
LogonTaskDelete(name) {
    if !LogonTaskGet(name)
        return true
    try {
        svc := ComObject("Schedule.Service")
        svc.Connect()
        svc.GetFolder("\").DeleteTask(name, 0)
        return true
    }
    try RunWait('*RunAs schtasks.exe /Delete /TN "' name '" /F', , "Hide")
    return !LogonTaskGet(name)
}

; ===========================================================================
;  Hotkeys - read-only, so nobody has to open the README to find them.
; ===========================================================================
SettingsHotkeysTab(g, X0, W) {
    lv := g.Add("ListView", "x" X0 " y+14 w" W " r18 -Multi NoSortHdr", ["Keys", "Does"])
    for i, p in Profiles
        if (i <= 9)
            lv.Add(, "Ctrl+Alt+" i, "Profile " p (p = CurProfile ? "   (active)" : ""))
    rot := RotateTargetNow()
    for row in [["Ctrl+Alt+Up / Down", "Brightness up / down on every screen"]
              , ["Ctrl+Alt+Shift+Up / Down", "Brightness on the screen the active window is on"]
              , ["Ctrl+Alt+F", "Dim the screens you are not using - on / off"]
              , ["Ctrl+Alt+T", "This window"]
              , ["Ctrl+Alt+P / L", "Monitors to the PC / to the laptop"]
              , ["Ctrl+Alt+I", "Toggle each monitor between PC and laptop"]
              , ["Ctrl+Alt+0", "Blank / unblank the external monitors"]
              , ["Ctrl+Alt+O", "Rotate " rot " (landscape / portrait)"]
              , ["Ctrl+Alt+Shift+O", "Put " rot " back to landscape"]
              , ["Ctrl+Alt+M", "Open ControlMyMonitor"]
              , ["Ctrl+Alt+R", "Reload after editing config.ini"]]
        lv.Add(, row[1], row[2])
    lv.ModifyCol(1, 170)
    lv.ModifyCol(2, W - 180)
}
