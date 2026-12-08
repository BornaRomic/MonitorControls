; ===========================================================================
;  Dimmer.ahk - one owner for every gamma ramp, plus the cross-fade engine.
;
;  WHY THIS EXISTS
;
;  Three separate features want to darken the same screen:
;
;      the profile's [Soft.<name>] section   ->  base     (kept on Mons[i].base)
;      focus dim, for screens you are not on ->  focusMul
;      idle dim, for everything, after a while -> idleMul
;
;  If each of them called SetDeviceGammaRamp directly they would clobber one
;  another. Walking away from an already-dimmed CodeNight would either
;  double-dim or, worse, "restore" to full brightness on the way back and undo
;  the profile. So nothing outside this file touches a ramp: the three inputs
;  are stored separately, multiplied together, and only the product is applied.
;
;  ONE ENTRY PER ATTACHED DISPLAY
;
;  Dim[] lists the screens plugged in right now - catalogued or not. Gamma
;  needs no DDC and no config, so focus and idle dim work on a hotel TV too.
;  d.mon points back into Mons[] when the screen is in the catalog (for its
;  profile base and its panel brightness), and is 0 when it is not.
;
;  The list is rebuilt whenever Windows says the displays changed (dock,
;  undock, wake, unlock - see DisplaysChanged in MonitorControls.ahk). Windows
;  renumbers \\.\DISPLAYn on those events and often resets the ramps too, so
;  a list kept from before would aim at the wrong screen and believe a ramp
;  was on screen that Windows had already thrown away.
;
;  The same tick also drives the cross-fade, so a profile change eases in
;  instead of snapping.
;
;  Gamma is a DllCall and can run at 40 fps. DDC/CI cannot - each call costs
;  50-150 ms - so panel brightness is stepped coarsely underneath the smooth
;  gamma fade. See DimStep.
; ===========================================================================

global Dim := []              ; one per attached display
global FadeMs := 450          ; cross-fade length; 0 = snap
global FadeDdcSteps := 4      ; coarse steps for panel brightness during a fade

global DimFadeStart := 0
global DimFadeDur := 0
global DimTicking := false

; Set once Windows has refused a ramp, so the tray can offer to lift the limit.
global ClampSeen := false
global ClampNoticeShown := false

NeutralBase() => { level: 1.0, gamma: 1.0, warmth: 0.0 }

DimNewEntry(dev, mon) {
    return { dev: dev, mon: mon
           ; the two automatic multipliers
           , focusMul: 1.0, idleMul: 1.0
           ; what is on screen right now, and where it is heading
           , curLevel: 1.0, curGamma: 1.0, curWarmth: 0.0
           , fromLevel: 1.0, fromGamma: 1.0, fromWarmth: 0.0
           , tgtLevel: 1.0, tgtGamma: 1.0, tgtWarmth: 0.0
           ; panel brightness / contrast fade. -1 = nothing pending,
           ; and ddcLast -1 means "we have never set it, so do not try
           ; to fade from an unknown starting point".
           , ddcFrom: -1, ddcTo: -1, ddcLast: -1, ddcStep: 0
           , conTo: -1
           ; Windows refuses ramps it thinks are too dark. clamped says the
           ; last one was refused; floor is the darkest level it accepted.
           , clamped: false, floor: 0.05 }
}

; ---------------------------------------------------------------------------
;  (Re)build the list from what is attached right now.
;
;  fresh:=true  after a display event - Windows may have reset the ramps, so
;               every entry starts from "unknown" and the caller re-commits
;               with force.
;  fresh:=false after a config reload - same screens, so the state on screen
;               is still right and only the Mons[] indices need refreshing.
; ---------------------------------------------------------------------------
DimRebuild(fresh := true) {
    global Dim
    RefreshDisplays()
    MonResolveAll()

    old := Map()
    for d in Dim
        old[d.dev] := d

    out := []
    for disp in Displays {
        mon := 0
        for i, m in Mons
            if (m.dev != "" && m.dev = disp.device)
                mon := i
        if (!fresh && old.Has(disp.device)) {
            d := old[disp.device]
            d.mon := mon
        } else {
            d := DimNewEntry(disp.device, mon)
            d.idleMul := IdleIsDim ? IdleLevel : 1.0
        }
        out.Push(d)
    }
    Dim := out
}

DimInit() => DimRebuild(true)

DimIndexOfDevice(dev) {
    if (dev = "")
        return 0
    for i, d in Dim
        if (d.dev = dev)
            return i
    return 0
}

; The Dim entry for catalog monitor i, or "" when it is not plugged in.
DimOfMon(i) {
    for d in Dim
        if (d.mon = i)
            return d
    return ""
}

DimBase(d) => d.mon ? Mons[d.mon].base : NeutralBase()

; ---------------------------------------------------------------------------
;  Inputs. None of these touch the screen; DimCommit does that.
; ---------------------------------------------------------------------------

; The profile's soft dim for catalog monitor i. Stored on the monitor rather
; than the Dim entry, so it survives the entry being rebuilt on a dock.
DimSetBase(i, level, gamma, warmth) {
    Mons[i].base := { level:  Clamp(level,  0.05, 1.0)
                    , gamma:  Clamp(gamma,  0.3,  3.0)
                    , warmth: Clamp(warmth, 0.0,  1.0) }
}

DimSetFocus(k, mul) => Dim[k].focusMul := Clamp(mul, 0.05, 1.0)
DimSetIdle(k, mul)  => Dim[k].idleMul  := Clamp(mul, 0.05, 1.0)

; Panel brightness / contrast for catalog monitor i on the next commit.
; contrast -1 leaves contrast alone. Ignored when the monitor is not attached.
DimSetDdc(i, brightness, contrast := -1) {
    d := DimOfMon(i)
    if !d
        return
    d.ddcFrom := d.ddcLast
    d.ddcTo   := brightness
    d.conTo   := contrast
    d.ddcStep := 0
}

; Panel brightness was changed by something other than a fade (a nudge, the
; monitor's own OSD). We no longer know the value, so the next fade must not
; pretend to know where it is starting from.
DimForgetDdc(i) {
    if (d := DimOfMon(i))
        d.ddcLast := -1
}

; ---------------------------------------------------------------------------
;  Work out where every screen should end up and start easing towards it.
;  durMs -1 uses the configured FadeMs; 0 snaps. force re-writes every ramp
;  even when nothing seems to have changed - after a display event the ramp
;  Windows holds is not the one we last wrote.
; ---------------------------------------------------------------------------
DimCommit(durMs := -1, force := false) {
    global DimFadeStart, DimFadeDur, DimTicking

    if (durMs < 0)
        durMs := FadeMs

    pending := force && Dim.Length
    for d in Dim {
        b := DimBase(d)
        d.fromLevel  := d.curLevel
        d.fromGamma  := d.curGamma
        d.fromWarmth := d.curWarmth

        d.tgtLevel  := DimTarget(b.level, d.focusMul, d.idleMul, d.floor)
        d.tgtGamma  := b.gamma
        d.tgtWarmth := b.warmth

        if (Abs(d.tgtLevel - d.curLevel) > 0.002
         || Abs(d.tgtGamma - d.curGamma) > 0.002
         || Abs(d.tgtWarmth - d.curWarmth) > 0.002
         || d.ddcTo >= 0)
            pending := true
    }
    if !pending
        return

    if (durMs <= 0) {
        DimFadeDur := 0
        DimStep(1.0)
        DimFinish()
        return
    }

    DimFadeStart := A_TickCount
    DimFadeDur   := durMs
    if !DimTicking {
        DimTicking := true
        SetTimer(DimTick, 25)
    }
}

; ---------------------------------------------------------------------------
DimTick() {
    global DimTicking

    t := (DimFadeDur > 0) ? ((A_TickCount - DimFadeStart) / DimFadeDur) : 1.0
    if (t > 1.0)
        t := 1.0

    DimStep(t)

    if (t >= 1.0) {
        SetTimer(DimTick, 0)
        DimTicking := false
        DimFinish()
    }
}

DimStep(t) {
    e := t * t * (3.0 - 2.0 * t)          ; smoothstep - no abrupt start or stop

    for k, d in Dim {
        ; --- gamma: cheap, so it moves every tick ---------------------------
        lvl := d.fromLevel  + (d.tgtLevel  - d.fromLevel)  * e
        gam := d.fromGamma  + (d.tgtGamma  - d.fromGamma)  * e
        wrm := d.fromWarmth + (d.tgtWarmth - d.fromWarmth) * e

        if (t >= 1.0
         || Abs(lvl - d.curLevel) > 0.002
         || Abs(gam - d.curGamma) > 0.002
         || Abs(wrm - d.curWarmth) > 0.002)
            DimApplyRamp(k, lvl, gam, wrm, t >= 1.0)

        ; --- panel brightness: expensive, so it moves in coarse steps -------
        m := d.mon ? Mons[d.mon] : ""
        if (d.ddcTo >= 0 && m && m.type != "Internal" && m.target != "") {
            steps := (FadeDdcSteps < 1) ? 1 : FadeDdcSteps
            ; Nothing to fade from on the first ever apply, or when something
            ; else moved the panel - go straight to the final value.
            if (d.ddcFrom < 0)
                steps := 1

            si := Ceil(e * steps)
            if (si < 1)
                si := 1

            if (si > d.ddcStep) {
                d.ddcStep := si
                if (si >= steps) {
                    ; The last step is authoritative and synchronous, so the
                    ; panel is guaranteed to land exactly on the target even if
                    ; an intermediate write was dropped.
                    CmmRun('/SetValueIfNeeded "' m.target '" 10 ' d.ddcTo)
                    if (d.conTo >= 0)
                        CmmRun('/SetValueIfNeeded "' m.target '" 12 ' d.conTo)
                    d.ddcLast := d.ddcTo
                } else {
                    ; Intermediate steps are fire-and-forget: waiting on DDC
                    ; here would stall the gamma fade sharing this timer.
                    v := Round(d.ddcFrom + (d.ddcTo - d.ddcFrom) * (si / steps))
                    CmmRunAsync('/SetValue "' m.target '" 10 ' v)
                }
            }
        }
    }
}

; final:=true only on the last frame of a fade, where it is worth paying for
; the read-back that tells us whether Windows clamped the ramp.
DimApplyRamp(k, lvl, gam, wrm, final := true) {
    d := Dim[k]
    d.curLevel := lvl, d.curGamma := gam, d.curWarmth := wrm

    ; Hand the identity ramp back when nothing is being asked for, rather than
    ; leaving a computed-but-neutral ramp in place.
    if (lvl >= 0.999 && Abs(gam - 1.0) < 0.005 && wrm < 0.005) {
        ResetGammaRamp(d.dev)
        d.clamped := false
        return
    }
    res := ApplyGammaRamp(d.dev, BuildGammaRampCached(lvl, gam, wrm), final)
    if !final
        return
    d.clamped := res.clamped
    if res.clamped
        DimFindFloor(k, lvl, gam, wrm)
}

; ---------------------------------------------------------------------------
;  Windows refused that ramp - by default it will not let an app take a screen
;  much below half, and stacked dimming (CodeNight x unfocused x idle) gets
;  there easily. Rather than leave the screen at whatever it had before,
;  step up to the darkest level Windows does accept, remember it as this
;  screen's floor so the next commit aims there directly, and say so once.
; ---------------------------------------------------------------------------
DimFindFloor(k, lvl, gam, wrm) {
    global ClampSeen, ClampNoticeShown
    d := Dim[k]
    lv := lvl
    ok := false
    while (lv < 1.0) {
        lv := Min(1.0, lv + 0.05)
        res := ApplyGammaRamp(d.dev, BuildGammaRampCached(lv, gam, wrm), true)
        if !res.clamped {
            ok := true
            break
        }
    }
    if !ok {
        ; Even full level with this gamma / warmth is refused - put the screen
        ; back to normal rather than leave a stale ramp behind.
        ResetGammaRamp(d.dev)
        lv := 1.0, gam := 1.0, wrm := 0.0
    }
    d.curLevel := lv, d.curGamma := gam, d.curWarmth := wrm
    d.floor := lv
    d.clamped := false

    if !ClampSeen {
        ClampSeen := true
        try BuildTray()
    }
    if !ClampNoticeShown {
        ClampNoticeShown := true
        name := d.mon ? Mons[d.mon].name : d.dev
        TrayTip("Windows will not dim " name " below " Round(lv * 100) "%, so it is held there.`n"
              . "Tray menu > Allow deeper dimming lifts that limit (admin, then sign out)."
              , "MonitorControls", "Iconi")
    }
}

; ---------------------------------------------------------------------------
;  Watchdog. Fullscreen games, some driver events and the odd wake reset the
;  ramps without telling anyone. Every few seconds, read back the white point
;  of each screen we are deliberately dimming and repaint it if Windows has
;  dropped it. Screens we are not dimming are left alone, so this never
;  fights another app (f.lux, a calibration loader) over a neutral screen.
; ---------------------------------------------------------------------------
DimWatch() {
    if DimTicking
        return
    for k, d in Dim {
        if (d.curLevel >= 0.999 && Abs(d.curGamma - 1.0) < 0.005 && d.curWarmth < 0.005)
            continue
        got := ReadGammaLevel(d.dev)
        if (got >= 0 && Abs(got - d.curLevel) > 0.03)
            DimApplyRamp(k, d.curLevel, d.curGamma, d.curWarmth, true)
    }
}

DimFinish() {
    for d in Dim {
        d.ddcTo   := -1
        d.conTo   := -1
        d.ddcFrom := -1
        d.ddcStep := 0
    }
}

; Everything back to untouched - used when the script exits, so it never
; leaves a dimmed screen behind.
DimResetAll() {
    SetTimer(DimTick, 0)
    global DimTicking := false
    for m in Mons
        m.base := NeutralBase()
    for d in Dim {
        d.focusMul := 1.0, d.idleMul := 1.0
        if (d.dev != "") {
            ResetGammaRamp(d.dev)
            d.curLevel := 1.0, d.curGamma := 1.0, d.curWarmth := 0.0
        }
    }
    DimFinish()
}

; A one-line summary of what is currently pulling a screen down.
DimDescribe(k) {
    d := Dim[k]
    b := DimBase(d)
    bits := []
    if (b.level < 0.999)
        bits.Push(Format("profile {:d}%", Round(b.level * 100)))
    if (d.focusMul < 0.999)
        bits.Push(Format("unfocused {:d}%", Round(d.focusMul * 100)))
    if (d.idleMul < 0.999)
        bits.Push(Format("idle {:d}%", Round(d.idleMul * 100)))
    if (d.floor > 0.051 && d.tgtLevel <= d.floor + 0.001)
        bits.Push("held at Windows' limit")
    if !bits.Length
        return "normal"
    return Format("{:d}%", Round(d.tgtLevel * 100)) " (" Join(bits, ", ") ")"
}

DimName(k) {
    d := Dim[k]
    if d.mon
        return Mons[d.mon].name
    for disp in Displays
        if (disp.device = d.dev)
            return disp.panel != "" ? disp.panel : d.dev
    return d.dev
}
