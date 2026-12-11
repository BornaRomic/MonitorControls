#Requires AutoHotkey v2.0
#SingleInstance Force
; ===========================================================================
;  MonitorControls.ahk
;
;  Global hotkeys + tray menu for brightness profiles, input switching and
;  monitor power, driven entirely by config.ini sitting next to this file.
;
;  HOTKEYS
;    Ctrl+Alt+1 .. 9      apply profile 1..9 (in config.ini order)
;    Ctrl+Alt+P           switch external monitors to the PC input
;    Ctrl+Alt+L           switch external monitors to the laptop input
;    Ctrl+Alt+I           toggle each monitor between PC and laptop
;    Ctrl+Alt+0           blank / unblank the external monitors
;    Ctrl+Alt+O           rotate the RotateTarget monitor (landscape <-> portrait)
;    Ctrl+Alt+Shift+O     force that monitor back to landscape
;    Ctrl+Alt+Up/Down     nudge brightness on everything
;    Ctrl+Alt+Shift+Up/Down   nudge only the screen the active window is on
;    Ctrl+Alt+F           toggle dimming of the screens you are not using
;    Ctrl+Alt+T           open the tuner: sliders per monitor, live preview
;    Ctrl+Alt+M           open the ControlMyMonitor GUI
;    Ctrl+Alt+R           reload after editing config.ini
;
;  External monitors are driven by calling ControlMyMonitor directly (fast).
;  The built-in laptop panel needs WMI, so that one call goes out through
;  Set-Profile.ps1 in the background.
;
;  Gamma ramps belong to Dimmer.ahk and nothing else - the profile, focus dim
;  and idle dim all want to darken the same screen, so they are multiplied
;  together rather than each writing the ramp themselves.
; ===========================================================================

SetWorkingDir A_ScriptDir

; Util.ahk   - small pure helpers, shared and unit-testable.
; Gdi.ahk    - EnumDisplayDevices, monitor geometry and the gamma-ramp
;              DllCalls, so a slider or a fade needs no PowerShell.
; Dimmer.ahk - the only thing allowed to write a gamma ramp: it multiplies the
;              profile, focus dim and idle dim together, and cross-fades.
; Auto.ahk   - schedule, focus watcher, idle watcher.
; Tuner.ahk  - the Ctrl+Alt+T window.
#Include lib\Util.ahk
#Include lib\Gdi.ahk
#Include Dimmer.ahk
#Include Auto.ahk
#Include Tuner.ahk
#Include Catalog.ahk
#Include Settings.ahk

global CfgFile := ""
global CMM := ""
global Mons := []
global Profiles := []
global ShowFeedback := true
global NudgeStep := 10
global SwitchDelay := 250
global RotateTarget := "Right"
global CurProfile := ""
; The level focus dim / idle dim come back at when toggled on - kept apart
; from FocusDim / IdleAfter, which are 0 while the feature is off.
global FocusDimSaved := 0.45
global IdleAfterSaved := 300
global FirstRun := false

LoadConfig()
DimInit()
; Repaint every ramp now rather than trusting DimNewEntry's "all at 1.0".
; A ramp from the last session can still be on screen - Fast Startup brings
; the display driver back from hibernation, and a shutdown can kill the
; script before OnQuit runs - and nothing else would ever clear it: the
; tray would say focus dim is off over a screen that is visibly dimmed.
DimCommit(0, true)
BuildTray()
BuildHotkeys()
AutoStart()
WatchDisplays()
; A moment after start, ask about any screen the catalog does not know -
; or, on the very first run, show what detection found.
if FirstRun
    SetTimer(() => ShowSettings(2), -1500)
else
    SetTimer(CheckNewMonitors, -2500)

; The gamma ramps live in the graphics driver, not in this process - exiting
; without putting them back would leave the desktop dimmed with nothing left
; running to explain why.
OnExit(OnQuit)
OnQuit(*) {
    DimResetAll()
}

; Apply whichever scheduled profile is in force right now, so starting the
; script in the evening lands on the evening profile.
if (SchedOn && AutoSchedule.Length)
    SchedCheck()

; ---------------------------------------------------------------------------
LoadConfig() {
    global
    ; A folder shared between machines keeps one config per machine. The two
    ; cannot share a file: different ports, different ControlMyMonitor path,
    ; and only a laptop has an internal panel.
    CfgFile := A_ScriptDir "\config." A_ComputerName ".ini"
    if !FileExist(CfgFile)
        CfgFile := A_ScriptDir "\config.ini"

    ; First run: nothing to read yet, so look at the screens and write one.
    ; Detection asks every display what it supports over DDC/CI, which takes
    ; a few seconds per monitor - the console shows it working.
    if !FileExist(CfgFile) {
        if (MsgBox("There is no config.ini yet.`n`nLook at the screens plugged in now and write one?"
                 . "`n(A console window shows what is found; it closes by itself.)"
                 , "MonitorControls - first run", "OKCancel Iconi") != "OK")
            ExitApp
        RunWait('powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' A_ScriptDir '\Detect-Monitors.ps1"', A_ScriptDir)
        if !FileExist(CfgFile) {
            MsgBox "Detection did not write a config.ini.`n`nRun Detect-Monitors.ps1 from a PowerShell window to see why.", "MonitorControls", "Iconx"
            ExitApp
        }
        FirstRun := true
    }

    CMM := Clean(IniRead(CfgFile, "Paths", "ControlMyMonitor", ""))
    if (CMM = "" || !FileExist(CMM)) {
        MsgBox "ControlMyMonitor.exe not found at:`n" CMM "`n`nFix the ControlMyMonitor= line under [Paths] in config.ini.", "MonitorControls", "Iconx"
        ExitApp
    }

    ; The profile last applied, so a dock / wake can put newly attached
    ; screens on it, and the tuner opens on it.
    if (CurProfile = "")
        CurProfile := Clean(IniRead(CfgFile, "State", "LastProfile", ""))

    ShowFeedback := (Clean(IniRead(CfgFile, "Options", "ShowFeedback", "1")) != "0")
    NudgeStep    := NumOr(Clean(IniRead(CfgFile, "Options", "NudgeStep", "10")), 10)
    SwitchDelay  := NumOr(Clean(IniRead(CfgFile, "Options", "InputSwitchDelay", "250")), 250)
    RotateTarget := Clean(IniRead(CfgFile, "Options", "RotateTarget", "Right"))

    ; --- cross-fade ---------------------------------------------------------
    FadeMs       := NumOr(Clean(IniRead(CfgFile, "Options", "FadeMs", "450")), 450)
    FadeDdcSteps := NumOr(Clean(IniRead(CfgFile, "Options", "FadeDdcSteps", "4")), 4)

    ; --- schedule -----------------------------------------------------------
    Latitude  := FloatOr(Clean(IniRead(CfgFile, "Options", "Latitude", "")), 0.0)
    Longitude := FloatOr(Clean(IniRead(CfgFile, "Options", "Longitude", "")), 0.0)
    SchedParse(Clean(IniRead(CfgFile, "Options", "AutoProfile", "")))
    ; The tray toggles write an ...On= key, so what you switched off stays off
    ; after a restart. Without one, the old rule: on when there is something
    ; to do.
    SchedOn   := AutoSchedule.Length > 0 && OptionOn("AutoProfileOn", true)
    SchedLast := -1

    ; --- focus dim ----------------------------------------------------------
    lvl := FloatOr(Clean(IniRead(CfgFile, "Options", "FocusDim", "0")), 0.0)
    FocusDimSaved := (lvl > 0) ? Clamp(lvl, 0.05, 1.0) : 0.45
    FocusDim   := OptionOn("FocusDimOn", lvl > 0) ? FocusDimSaved : 0.0
    FocusDelay := NumOr(Clean(IniRead(CfgFile, "Options", "FocusDimDelay", "600")), 600)

    ; --- idle dim -----------------------------------------------------------
    secs := NumOr(Clean(IniRead(CfgFile, "Options", "IdleDimAfter", "0")), 0)
    IdleAfterSaved := (secs > 0) ? secs : 300
    IdleAfter := OptionOn("IdleDimOn", secs > 0) ? IdleAfterSaved : 0
    IdleLevel := FloatOr(Clean(IniRead(CfgFile, "Options", "IdleDimLevel", "0.35")), 0.35)
    IdleFadeMs := NumOr(Clean(IniRead(CfgFile, "Options", "IdleDimFadeMs", "1500")), 1500)
    IdleLevel := Clamp(IdleLevel, 0.05, 1.0)

    ; A reload (after the tuner saves, say) must not forget the soft dim the
    ; current profile put on each screen, or the next commit would undo it.
    oldBase := Map()
    for m in Mons
        oldBase[m.name] := m.base

    Mons := []
    for name in StrSplit(Clean(IniRead(CfgFile, "Monitors", "Names", "")), ",") {
        name := Trim(name)
        if (name = "")
            continue
        sec := "Monitor." name
        key    := Clean(IniRead(CfgFile, sec, "MonitorKey", ""))
        serial := Clean(IniRead(CfgFile, sec, "Serial", ""))

        ; What ControlMyMonitor gets handed. Never \\.\DISPLAYn - Windows
        ; renumbers those on every boot and dock. Serial first: two identical
        ; panels share a hardware id, and handed the id ControlMyMonitor
        ; just picks one of them.
        target := serial != "" ? serial : key

        Mons.Push({ name:   name
                  , label:  Clean(IniRead(CfgFile, sec, "Label", name))
                  , type:   Clean(IniRead(CfgFile, sec, "Type", "External"))
                  ; Identity. Matched against what is attached by
                  ; MonResolveAll, which fills in dev and attached.
                  , key:    key
                  , serial: serial
                  , target: target
                  , dev:    ""
                  , attached: false
                  ; The current profile's soft dim, owned by Dimmer.ahk.
                  , base:   oldBase.Has(name) ? oldBase[name] : NeutralBase()
                  ; VCP 14. Declared in config rather than probed, because
                  ; only the values a panel actually lists are accepted.
                  ; Detect-Monitors.ps1 fills this in.
                  , presets: ParsePresets(Clean(IniRead(CfgFile, sec, "Presets", "")))
                  , pc:     Clean(IniRead(CfgFile, sec, "InputPC", ""))
                  , lap:    Clean(IniRead(CfgFile, sec, "InputLaptop", "")) })
    }
    if (Mons.Length = 0) {
        MsgBox "No monitors listed under [Monitors] Names= in config.ini.", "MonitorControls", "Iconx"
        ExitApp
    }

    ; Discover [Profile.*] sections, keeping the order they appear in the file.
    Profiles := []
    for sec in StrSplit(IniRead(CfgFile), "`n") {
        sec := Trim(sec)
        if (SubStr(sec, 1, 8) = "Profile.")
            Profiles.Push(SubStr(sec, 9))
    }

    MonResolveAll()
    UpdateTrayTip()
}

; Which catalog monitors are plugged in right now, and as which \\.\DISPLAYn.
MonResolveAll() {
    for m in Mons {
        m.dev := ResolveDisplayDevice(m.key, m.serial)
        ; A built-in panel listed before keys existed has no key; it is the
        ; laptop's own screen, so it is always there.
        m.attached := (m.dev != "") || (m.type = "Internal" && m.key = "")
    }
}

MonIndexOfDevice(dev) {
    if (dev = "")
        return 0
    for i, m in Mons
        if (m.dev = dev)
            return i
    return 0
}

; RotateTarget may list several monitors - HomeRight, WorkRight - and the
; first one plugged in right now is the one Ctrl+Alt+O turns.
RotateTargetNow() {
    names := []
    for n in StrSplit(RotateTarget, ",")
        if ((n := Trim(n)) != "")
            names.Push(n)
    for n in names
        for m in Mons
            if (m.name = n && m.attached)
                return n
    return names.Length ? names[1] : ""
}

; Reload config.ini without losing what is on screen - after the tuner saves,
; or the Settings window changes something.
ReloadConfigLive() {
    LoadConfig()
    DimRebuild(false)
    ; LoadConfig may have changed FocusDim under screens that are already
    ; dimmed. Off: lift it now, or the menu shows unticked over dim screens.
    ; On: forget the focused screen so FocusCheck applies the new level.
    if (FocusDim <= 0)
        FocusApply("")
    else
        global FocusDev := ""
    BuildTray()
    BuildHotkeys()
    AutoStart()
}

UpdateTrayTip() {
    tip := "MonitorControls - " (CurProfile != "" ? CurProfile : "no profile yet")
    hdr := HdrDevices()
    for k, d in Dim {
        desc := DimDescribe(k)
        if (desc = "normal")
            continue
        ; Asked to dim a screen Windows will not dim: say so rather than show a
        ; percentage that is not on the screen.
        if ArrayHas(hdr, d.dev)
            desc := "not dimmed - HDR is on"
        tip .= "`n" DimName(k) " " desc
    }
    ; Windows cuts a tray tooltip at 127 characters.
    A_IconTip := SubStr(tip, 1, 127)
}

; ---------------------------------------------------------------------------
;  Docking, undocking, waking, unlocking.
;
;  Windows renumbers \\.\DISPLAYn on all of these and often throws away the
;  gamma ramps too. Before this existed the dimmer kept the screen list from
;  startup, so after moving between desks it dimmed the wrong screen - or
;  nothing - and believed a ramp was on screen that Windows had dropped.
;
;  Events arrive in bursts (a dock fires a dozen), so they are collected and
;  handled once, after things have settled.
; ---------------------------------------------------------------------------
global DisplayForce := false

WatchDisplays() {
    OnMessage(0x7E,  (*) => DisplayEventSoon(1200, true))     ; WM_DISPLAYCHANGE
    OnMessage(0x218, OnPowerBroadcast)                        ; WM_POWERBROADCAST
    OnMessage(0x2B1, OnSessionChange)                         ; WM_WTSSESSION_CHANGE
    OnMessage(0x219, OnDeviceChange)                          ; WM_DEVICECHANGE
    DllCall("wtsapi32\WTSRegisterSessionNotification", "ptr", A_ScriptHwnd, "uint", 0)
    ; Catches what sends no message at all: a fullscreen game or a driver
    ; resetting the ramps behind our back.
    SetTimer(DimWatch, 3000)
}

OnPowerBroadcast(wParam, *) {
    if (wParam = 7 || wParam = 0x12)       ; PBT_APMRESUMESUSPEND / RESUMEAUTOMATIC
        DisplayEventSoon(2500, true)
}

OnSessionChange(wParam, *) {
    if (wParam = 8 || wParam = 1 || wParam = 3)   ; unlock / console or remote connect
        DisplayEventSoon(1200, true)
}

OnDeviceChange(wParam, *) {
    ; DBT_DEVNODES_CHANGED fires for any device, a USB stick included, so it
    ; only counts when the set of screens really changed.
    if (wParam = 7)
        DisplayEventSoon(1500, false)
}

DisplayEventSoon(delay, force) {
    global DisplayForce := DisplayForce || force
    SetTimer(DisplaysChanged, -delay)
}

DisplaySignature() {
    sig := []
    for d in Displays
        sig.Push(d.device "=" MonitorIdentity(d.key, d.serial))
    return Join(sig, ",")
}

DisplaysChanged() {
    global DisplayForce
    force := DisplayForce
    DisplayForce := false

    before := DisplaySignature()
    wasAttached := Map()
    for m in Mons
        if m.attached
            wasAttached[m.name] := true

    RefreshDisplays()
    if (!force && DisplaySignature() = before)
        return

    DimRebuild(true)        ; fresh: every ramp is unknown now
    FocusReset()
    DimCommit(0, true)      ; and repaint every one of them

    ; Screens that just appeared go onto the current profile, so docking at
    ; work in the evening lands the Dells on Night too.
    newOnes := []
    for i, m in Mons
        if (m.attached && !wasAttached.Has(m.name))
            newOnes.Push(i)
    if (CurProfile != "" && newOnes.Length) {
        ApplyProfile(CurProfile, 0, newOnes, true)
        ; A freshly plugged panel can take a few seconds before it answers
        ; DDC/CI. SetValueIfNeeded makes the second pass free when the first
        ; one landed.
        SetTimer(ApplyProfile.Bind(CurProfile, 0, newOnes, true), -6000)
    }

    BuildTray()
    UpdateTrayTip()
    CheckNewMonitors()
}


; ---------------------------------------------------------------------------
BuildTray() {
    T := A_TrayMenu
    T.Delete()
    for i, p in Profiles {
        label := (i <= 9) ? (p "`tCtrl+Alt+" i) : p
        T.Add(label, MenuProfile.Bind(p))
        if (p = CurProfile)
            T.Check(label)
    }
    T.Add()
    T.Add("Input: PC`tCtrl+Alt+P",      MenuInput.Bind("pc"))
    T.Add("Input: Laptop`tCtrl+Alt+L",  MenuInput.Bind("lap"))
    T.Add("Input: toggle`tCtrl+Alt+I",  MenuInput.Bind("toggle"))
    T.Add()
    T.Add("Blank monitors`tCtrl+Alt+0", MenuPower.Bind("off"))
    T.Add("Wake monitors",              MenuPower.Bind("on"))
    T.Add()
    rot := RotateTargetNow()
    T.Add("Rotate " . rot . ": landscape`tCtrl+Alt+Shift+O", MenuRotate.Bind("Landscape"))
    T.Add("Rotate " . rot . ": portrait",                    MenuRotate.Bind("Portrait"))
    T.Add("Rotate " . rot . ": toggle`tCtrl+Alt+O",          MenuRotate.Bind("Toggle"))
    T.Add("Which screen is which?",                                   (*) => ShowDisplays())
    T.Add()
    ; Menu.Check() matches on the WHOLE item text, shortcut hint and all. Hold
    ; each label in a variable so Add and Check cannot drift apart - when they
    ; do, Check throws "Nonexistent menu item" and every item after it here
    ; never gets added, leaving a mysteriously short tray menu.
    if AutoSchedule.Length {
        lSched := "Auto profile by time"
        T.Add(lSched, (*) => ToggleSchedule())
        if SchedOn
            T.Check(lSched)
        T.Add("Show schedule", (*) => MsgBox(SchedDescribe(), "MonitorControls - schedule", "Iconi"))
    }
    lFocus := "Dim unfocused screens`tCtrl+Alt+F"
    T.Add(lFocus, (*) => ToggleFocusDim())
    if (FocusDim > 0)
        T.Check(lFocus)

    lIdle := "Dim when idle"
    T.Add(lIdle, (*) => ToggleIdleDim())
    if (IdleAfter > 0)
        T.Check(lIdle)
    ; Only once Windows has actually refused a ramp - until then the limit is
    ; not getting in anyone's way.
    if ClampSeen
        T.Add("Allow deeper dimming... (admin)", (*) => EnableDeepDim())
    T.Add()
    T.Add("Settings...`tCtrl+Alt+T",     (*) => ShowSettings(1))
    T.Add("Monitors...",                 (*) => ShowSettings(2))
    T.Add("Show current values",         (*) => ShowStatus())
    T.Add("Edit config.ini",             (*) => Run('notepad.exe "' . CfgFile . '"'))
    T.Add("Open ControlMyMonitor",       (*) => Run('"' . CMM . '"'))
    T.Add("Reload`tCtrl+Alt+R",          (*) => Reload())
    T.Add("Exit",                        (*) => ExitApp())
}

MenuProfile(name, *) => ApplyProfile(name)
MenuInput(which, *)  => SwitchInput(which)
MenuPower(state, *)  => SetPower(state)
MenuRotate(o, *)     => Rotate(o)

; --- toggles for the automatic behaviour -----------------------------------
; Saved to config.ini, so the tray, the Settings window and the next restart
; all agree on what is switched on.
OptionOn(key, default) {
    v := Clean(IniRead(CfgFile, "Options", key, ""))
    return (v = "") ? default : (v != "0")
}

SaveOption(key, value) {
    try IniWrite(value, CfgFile, "Options", key)
}

ToggleSchedule() {
    global SchedOn := !SchedOn
    global SchedLast := -1
    SaveOption("AutoProfileOn", SchedOn ? 1 : 0)
    AutoStart()
    if SchedOn
        SchedCheck()
    BuildTray()
    Flash("Auto profile by time: " (SchedOn ? "on" : "off"))
}

ToggleFocusDim() {
    SetFocusDim(FocusDim <= 0)
    Flash((FocusDim > 0) ? Format("Unfocused screens dim to {:d}%", Round(FocusDim * 100))
                         : "Unfocused screens: no longer dimmed")
}

SetFocusDim(on, level := "") {
    global FocusDimSaved
    if (level != "")
        FocusDimSaved := Clamp(level, 0.05, 1.0)
    SaveOption("FocusDimOn", on ? 1 : 0)
    SaveOption("FocusDim", Format("{:.2f}", FocusDimSaved))
    FocusSetEnabled(on ? FocusDimSaved : 0)
    BuildTray()
}

ToggleIdleDim() {
    SetIdleDim(IdleAfter <= 0)
    Flash((IdleAfter > 0) ? ("Idle dim: after " IdleAfter " s") : "Idle dim: off")
}

SetIdleDim(on, secs := "") {
    global IdleAfter, IdleAfterSaved, IdleIsDim
    if (secs != "" && secs > 0)
        IdleAfterSaved := Integer(secs)
    SaveOption("IdleDimOn", on ? 1 : 0)
    SaveOption("IdleDimAfter", IdleAfterSaved)
    IdleAfter := on ? IdleAfterSaved : 0
    if (!on && IdleIsDim) {
        IdleIsDim := false
        for i, d in Dim
            DimSetIdle(i, 1.0)
        DimCommit(250)
    }
    AutoStart()
    BuildTray()
}

BuildHotkeys() {
    for i, p in Profiles {
        if (i > 9)
            break
        Hotkey("^!" . i, ApplyProfileHK.Bind(p))
    }
    Hotkey("^!p",    (*) => SwitchInput("pc"))
    Hotkey("^!l",    (*) => SwitchInput("lap"))
    Hotkey("^!i",    (*) => SwitchInput("toggle"))
    Hotkey("^!0",    (*) => SetPower("toggle"))
    Hotkey("^!o",    (*) => Rotate("Toggle"))
    Hotkey("^!+o",   (*) => Rotate("Landscape"))
    Hotkey("^!Up",    (*) => Nudge(NudgeStep))
    Hotkey("^!Down",  (*) => Nudge(-NudgeStep))
    ; Shift narrows the same gesture to the screen the active window is on.
    Hotkey("^!+Up",   (*) => Nudge(NudgeStep, true))
    Hotkey("^!+Down", (*) => Nudge(-NudgeStep, true))
    Hotkey("^!f",     (*) => ToggleFocusDim())
    Hotkey("^!t",     (*) => ShowSettings(1))
    Hotkey("^!m",     (*) => Run('"' . CMM . '"'))
    Hotkey("^!r",     (*) => Reload())
}

ApplyProfileHK(name, *) => ApplyProfile(name)

; Lifts Windows' gamma clamp. Needs admin and a sign-out, so it runs in a
; visible elevated window that explains itself.
EnableDeepDim() {
    try Run('*RunAs powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File "'
          . A_ScriptDir . '\Set-SoftDim.ps1" -EnableDeepDim')
}

; ---------------------------------------------------------------------------
CmmRun(args) {
    global CMM
    RunWait('"' CMM '" ' args, , "Hide")
}

; Fire and forget. Only for intermediate fade steps, where waiting 50-150 ms
; for the panel to answer would stall the gamma fade on the same timer, and
; where a dropped write does not matter because the final step is synchronous.
CmmRunAsync(args) {
    global CMM
    try Run('"' CMM '" ' args, , "Hide")
}

PsRun(scriptName, args) {
    cmd := 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "'
         . A_ScriptDir . '\' . scriptName . '" ' . args
    Run(cmd, , "Hide")
}

; Same, but waits and hands back the exit code, so a failure can be surfaced
; instead of vanishing into a hidden window.
PsRunWait(scriptName, args) {
    cmd := 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "'
         . A_ScriptDir . '\' . scriptName . '" ' . args
    return RunWait(cmd, , "Hide")
}

; Re-runs a script in a console window that stays open, so the error is readable.
PsRunVisible(scriptName, args) {
    cmd := 'powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File "'
         . A_ScriptDir . '\' . scriptName . '" ' . args
    Run(cmd)
}

Flash(text) {
    global ShowFeedback
    if !ShowFeedback
        return
    ToolTip text
    SetTimer(() => ToolTip(), -1400)
}

; ---------------------------------------------------------------------------
;  Apply a profile.
;
;  Brightness, contrast and the soft-dim base are handed to Dimmer.ahk, which
;  cross-fades them together on one timer. The colour preset is set outright
;  - it is a mode switch, not a level, so there is nothing to ease.
;
;  The gamma ramps are NOT delegated to Set-Profile.ps1 any more: focus dim and
;  idle dim also move them, so they need a single owner inside this process.
;  PowerShell is still called for the internal panel's WMI brightness, with
;  -NoSoft so it keeps its hands off the ramps. Run on its own from a shell or
;  at logon, Set-Profile.ps1 still does the whole job.
; ---------------------------------------------------------------------------
; only: an array of Mons indices to restrict the panel changes to (the soft
; dim base is set for every monitor regardless - one that is not plugged in
; picks it up when it appears). quiet: no tooltip, and the schedule is not
; told a human chose this - used when a dock re-applies the current profile.
ApplyProfile(name, fadeMs := -1, only := "", quiet := false) {
    global CurProfile
    if (name != CurProfile || !quiet) {
        CurProfile := name
        ; Remembered across restarts: the tuner opens on it, and a dock puts
        ; new screens on it.
        try IniWrite(name, CfgFile, "State", "LastProfile")
    }
    parts := []
    internalTouched := false

    for i, m in Mons {
        ; Soft dim first, and for EVERY monitor - a monitor with no entry in
        ; [Soft.<name>] must be reset to neutral, or switching from CodeNight
        ; back to Day would leave the screen dark.
        sraw := Clean(IniRead(CfgFile, "Soft." name, m.name, ""))
        if (sraw != "") {
            s := StrSplit(sraw, ",")
            DimSetBase(i, FloatOr(Trim(s[1]), 1.0)
                        , s.Length > 1 ? FloatOr(Trim(s[2]), 1.0) : 1.0
                        , s.Length > 2 ? FloatOr(Trim(s[3]), 0.0) : 0.0)
        } else {
            DimSetBase(i, 1.0, 1.0, 0.0)
        }

        raw := Clean(IniRead(CfgFile, "Profile." name, m.name, ""))
        if (raw = "" || !m.attached)
            continue
        if (IsObject(only) && !ArrayHas(only, i))
            continue

        v := StrSplit(raw, ",")
        bright := Trim(v[1])
        contrast := v.Length > 1 ? Trim(v[2]) : ""

        if (m.type = "Internal") {
            parts.Push(m.name ": " bright "%")
            internalTouched := true
            continue
        }
        if (m.target = "" || !IsInteger(bright))
            continue

        DimSetDdc(i, Integer(bright), (contrast != "" && IsInteger(contrast)) ? Integer(contrast) : -1)
        parts.Push(m.name ": " bright (contrast != "" ? "/" contrast : ""))

        pre := Clean(IniRead(CfgFile, "Preset." name, m.name, ""))
        if (pre != "" && IsInteger(pre)) {
            CmmRun('/SetValueIfNeeded "' m.target '" 14 ' pre)
            parts.Push(m.name " " PresetLabel(Integer(pre)))
        }
    }

    DimCommit(fadeMs)
    if internalTouched
        PsRun("Set-Profile.ps1", "-Name " name " -NonDdcOnly -NoSoft")

    BuildTray()             ; moves the check mark
    UpdateTrayTip()
    if quiet
        return

    ; Choosing a profile by hand parks the schedule on the current slot, so it
    ; will not immediately overwrite the choice. The next boundary still fires.
    SchedMarkManual()

    Flash(parts.Length ? (name "  -  " Join(parts, "   ")) : ("Profile '" name "' matched no connected monitors"))
}

SwitchInput(which) {
    parts := []
    for m in Mons {
        if (m.type = "Internal" || m.target = "" || !m.attached)
            continue

        want := ""
        if (which = "pc")
            want := m.pc
        else if (which = "lap")
            want := m.lap
        else {
            ; toggle: read the live value and flip
            if (m.pc = "" || m.lap = "")
                continue
            ; ControlMyMonitor returns the current value as its exit code
            if (!IsInteger(m.pc) || !IsInteger(m.lap)) {
                parts.Push(m.name ": bad input value")
                continue
            }
            ; InputLow: Dells read DisplayPort-1 back as 3855, not 15.
            cur := InputLow(RunWait('"' . CMM . '" /GetValue "' . m.target . '" 60', , "Hide"))
            want := (cur = Integer(m.pc)) ? m.lap : m.pc
        }

        ; No input configured (a monitor only one machine ever uses, like the
        ; ones at work) - nothing to switch, and nothing worth saying.
        if (want = "")
            continue
        CmmRun('/SetValue "' m.target '" 60 ' want)
        parts.Push(m.name ": " want)
        if (SwitchDelay > 0)
            Sleep SwitchDelay
    }
    label := (which = "pc") ? "PC" : (which = "lap") ? "Laptop" : "toggled"
    Flash("Input -> " label "`n" Join(parts, "   "))
}

SetPower(state) {
    for m in Mons {
        if (m.type = "Internal" || m.target = "" || !m.attached)
            continue
        if (state = "off")
            CmmRun('/SetValue "' m.target '" D6 4')
        else if (state = "on")
            CmmRun('/SetValue "' m.target '" D6 1')
        else
            CmmRun('/SwitchValue "' m.target '" D6 1 4')
    }
    Flash("Monitor power: " state)
}

; activeOnly restricts the nudge to the screen the active window is sitting on,
; which is what Ctrl+Alt+Shift+Up/Down does. Without it every monitor moves.
Nudge(delta, activeOnly := false) {
    only := 0
    if activeOnly {
        only := MonIndexOfDevice(ActiveMonitorDevice())
        if !only {
            Flash("That screen is not in the catalog - add it under Settings > Monitors")
            return
        }
    }

    hasInternal := false
    internalName := ""
    for i, m in Mons {
        if (only && i != only)
            continue
        if !m.attached
            continue
        if (m.type = "Internal") {
            hasInternal := true
            internalName := m.name
            continue
        }
        if (m.target != "") {
            CmmRun('/ChangeValue "' m.target '" 10 ' delta)
            ; The panel moved without going through a fade, so the value the
            ; fade engine thinks it last set is now wrong. Forget it rather
            ; than fading from a stale number next time.
            DimForgetDdc(i)
        }
    }
    if hasInternal
        PsRun("Adjust-Brightness.ps1", "-Delta " delta
            . (only ? (' -Only ' internalName) : " -InternalOnly"))

    Flash((only ? Mons[only].name " " : "Brightness ") (delta > 0 ? "+" : "") delta)
}

Rotate(orientation) {
    ; Rotation is a Windows display setting, not a DDC/CI one, so this goes
    ; through the PowerShell script rather than ControlMyMonitor.
    code := PsRunWait("Set-Orientation.ps1", "-Orientation " orientation)
    if (code = 0) {
        Flash(RotateTargetNow() " -> " orientation)
        return
    }
    ; Don't pretend it worked - show the reason in a window that stays open.
    Flash("Rotation failed - opening the error")
    PsRunVisible("Set-Orientation.ps1", "-Orientation " orientation)
}

ShowDisplays() {
    Run('powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File "' . A_ScriptDir . '\Set-Orientation.ps1" -List')
}

ShowStatus() {
    Run('powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File "' . A_ScriptDir . '\Set-Profile.ps1" -List')
}
