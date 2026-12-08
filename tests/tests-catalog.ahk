; Included by run-tests.ahk - the config.ini catalog helpers.

cfg := "
(
[Options]
RotateTarget=Right   `; rotated by Ctrl+Alt+O
[Monitors]
Names=Left,Right,Laptop
[Monitor.Left]
Label=Philips
[Monitor.Right]
Label=Dell
[Profile.Day]
Left=20
Right=45
Laptop=80
[Soft.Night]
Right=0.75,1.00,0.00
[Preset.Day]
Right=5
)"
r := CfgRenameMonitor(cfg, "Right", "HomeRight")
Eq("rename header",            InStr(r, "[Monitor.HomeRight]") > 0, true)
Eq("rename leaves other",      InStr(r, "[Monitor.Left]") > 0, true)
Eq("rename Names",             InStr(r, "Names=Left,HomeRight,Laptop") > 0, true)
Eq("rename RotateTarget",      InStr(r, "RotateTarget=HomeRight   `; rotated") > 0, true)
Eq("rename profile key",       InStr(r, "HomeRight=45") > 0, true)
Eq("rename soft key",          InStr(r, "HomeRight=0.75") > 0, true)
Eq("rename preset key",        InStr(r, "HomeRight=5") > 0, true)
Eq("rename no stray Right=",   RegExMatch(r, "m)^Right="), 0)
Eq("rename keeps Label",       InStr(r, "Label=Dell") > 0, true)

Eq("list replace spacing",     CfgListReplace("Names=A, B ,C", "B", "X"), "Names=A, X ,C")
Eq("list drop",                CfgListReplace("Ignore=A,B,C", "B", ""), "Ignore=A,C")
Eq("list CR kept",             CfgListReplace("Names=A,B`r", "B", "X"), "Names=A,X`r")

Eq("position left",            SuggestPosition(-2560, [-2560, 0]), "Left")
Eq("position right",           SuggestPosition(0, [-2560, 0]), "Right")
Eq("position middle",          SuggestPosition(0, [-2560, 0, 2560]), "Middle")
Eq("position single",          SuggestPosition(0, [0]), "Main")

Eq("location work",            NameLocation("WorkLeft"), "Work")
Eq("location numbered",        NameLocation("HomeRight2"), "Home")
Eq("location none",            NameLocation("Laptop"), "")
Eq("unique free",              UniqueName("WorkLeft", ["HomeLeft"]), "WorkLeft")
Eq("unique taken",             UniqueName("WorkLeft", ["WorkLeft", "WorkLeft2"]), "WorkLeft3")

rm := CfgRemoveMonitor(cfg, "Left")
Eq("remove header",            InStr(rm, "[Monitor.Left]"), 0)
Eq("remove its Label",         InStr(rm, "Label=Philips"), 0)
Eq("remove keeps neighbour",   InStr(rm, "[Monitor.Right]") > 0, true)
Eq("remove from Names",        InStr(rm, "Names=Right,Laptop") > 0, true)
Eq("remove profile key",       RegExMatch(rm, "m)^Left="), 0)
Eq("remove keeps other keys",  InStr(rm, "Right=45") > 0, true)
