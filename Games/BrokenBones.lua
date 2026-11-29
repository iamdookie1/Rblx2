--// BROKEN BONES IV -------------------------------------------------------------------------------
-- place 2551991523 (game 911750776), built against version 667. Built on Ui3.
-- You ragdoll down a map, every bone you break / ligament you sprain / joint you dislocate pays out.
--
-- How the break math works (from ReplicatedFirst.Local in the dump). Every limb has a Touched handler that
-- runs on the CLIENT, so every number below is yours to change:
--
--   impact   = | speed before - speed now |            (studs/s lost in the hit)
--   angle    = acos(dot(old velocity, new velocity))   (how much the hit turned you, radians)
--   hard     = SurfaceTable[material][1]               (Snow 0.4 ... Rock 1.8, Basalt 2.5, Glass/Neon 10)
--   soft     = SurfaceTable[material][2]               (used by sprains and blood)
--   lvl      = 1.01622459126 ^ pstats.breakslevel      (the Breaks upgrade, one level = +1.6 %)
--   bone     = BoneTable[limb] = { cap, durability, sprainDurability }
--
--   BREAK    needs   impact * angle > 25 / hard * bone.durability / lvl
--            makes   random(20, impact * angle * hard / bone.durability * lvl) / 25  bones (x2 per double-breaks
--                    source), then clamps to bone.cap unless you own the splitter pass or have infinite breaks
--            pays    bone.durability * bones * 100 at the end of the run
--   SPRAIN   needs   75 / soft * bone.sprain / sprainLvl < rotational speed change
--            makes   floor(log(random(rot, rot * 2 / bone.sprain) / 25) * soft / (bone.sprain * 2) * sprainLvl)
--            pays    50 each
--   DISLOC   joint breaks when the limb's speed relative to its parent >= JointTable[limb].speed / dislocLvl
--            pays    JointTable[limb].speed * 10 each
--   Level / records / totals are sent to the server with UpdateStat; the money, level and records are the
--   game's own to accept or refuse. Nothing here calls a remote: it only edits the tables and globals the
--   game's own client code reads, so it looks exactly like the game doing the math.
--
-- Where the numbers live: BoneTable, JointTable and SurfaceTable are locals of the Local script, so they're
-- found in the garbage collector by their shape (not by value, so a reload still finds them). pstats, playing,
-- ragdolling, doublebreaks and the run's b / s / d counters are the script's globals, read through getsenv.
-- Original values are stored in getgenv and put back on unload, and the level boosts only apply while a run
-- is going so the shop prices and your saved levels are never touched.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local HttpService = game:GetService("HttpService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__BrokenBonesUnload then
    pcall(Genv.__BrokenBonesUnload)
end
Genv.__BrokenBonesRun = (Genv.__BrokenBonesRun or 0) + 1
local RUN = Genv.__BrokenBonesRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__BrokenBonesRun == RUN
end

--// Ui3 \\--
local Library
do
    local ref = "main"
    local ok, sha = pcall(function()
        return HttpService:JSONDecode(game:HttpGet("https://api.github.com/repos/iamdookie1/Ui3/commits/main")).sha
    end)
    if ok and sha then
        ref = sha
    end
    Library = loadstring(game:HttpGet(("https://raw.githubusercontent.com/iamdookie1/Ui3/%s/Ui.lua"):format(ref)))()
end
if not alive() then
    return
end

local Settings = {
    Enabled = true,
    -- break
    BreakPower = 1,        -- x surface hardness (pure: doesn't change what a break pays)
    BreakLevels = 0,       -- extra Breaks upgrade levels while running (pure)
    BoneDurability = 1,    -- bone durability / this (lower durability also lowers $ per break)
    NoCap = false,         -- every bone can break without limit
    CapMult = 1,           -- x per-bone break cap (ignored with NoCap)
    AlwaysDouble = false,  -- the game's double-breaks multiplier, always on
    -- sprain
    SprainPower = 1,       -- x surface softness
    SprainLevels = 0,
    SprainDurability = 1,  -- ligament durability / this
    -- dislocation
    DislocLevels = 0,
    JointStrength = 1,     -- joint speed needed / this (lower also lowers $ per joint)
    -- world
    GravityMult = 1,       -- x gravity (falls faster, hits harder)
    -- misc
    AntiAfk = true,
}

--// Plumbing \\--
local Connections, Cleanups = {}, {}
local function bind(signal, fn)
    local c = signal:Connect(fn)
    table.insert(Connections, c)
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "BROKEN BONES IV", Description = text, Time = seconds or 3 })
end

--// Finding the game's math \\--
local GameEnv        -- getsenv of ReplicatedFirst.Local: pstats, passes, playing, ragdolling, b, s, d, breaks...
local Bones, Joints, Surfaces = {}, {}, {} -- every table matching, each { tbl, original copy }
local Found = { bones = 0, joints = 0, surfaces = 0 }

local function copyArray(t)
    local c = {}
    for i, v in t do
        c[i] = v
    end
    return c
end

-- Originals survive a reload: if a previous run stored them, those are the real numbers.
local Orig = Genv.__BrokenBonesOrig
if not Orig then
    Orig = { bones = {}, joints = {}, surfaces = {} }
    Genv.__BrokenBonesOrig = Orig
end

local function isBoneTable(t)
    return rawget(t, "UpperTorso") ~= nil and rawget(t, "Head") ~= nil and type(t.UpperTorso) == "table"
        and type(t.UpperTorso[1]) == "number" and type(t.Head) == "table" and type(t.RightFoot) == "table"
        and type(t.RightFoot[1]) == "number" and t.UpperTorso[3] ~= nil
end
local function isJointTable(t)
    return type(rawget(t, "RightFoot")) == "table" and type(t.RightFoot[1]) == "string" and type(t.RightFoot[2]) == "number"
        and type(t.RightFoot[3]) == "string" and rawget(t, "UpperTorso") == nil
end
local function isSurfaceTable(t)
    return type(rawget(t, "Snow")) == "table" and type(rawget(t, "Neon")) == "table" and type(t.Snow[1]) == "number"
        and type(rawget(t, "Glass")) == "table"
end

local function keep(list, store, t)
    for _, entry in list do
        if entry.tbl == t then
            return
        end
    end
    local snap = {}
    for k, v in t do
        if type(v) == "table" then
            snap[k] = copyArray(v)
        end
    end
    -- If an earlier run saved originals for an equal-shaped table, trust them over what's in the table now.
    local prior = store[#list + 1]
    if prior then
        snap = prior
    else
        store[#list + 1] = snap
    end
    table.insert(list, { tbl = t, orig = snap })
end

local function locate()
    local okEnv, env = pcall(function()
        local scr = ReplicatedFirst:FindFirstChild("Local")
        return scr and getsenv(scr)
    end)
    if okEnv and type(env) == "table" then
        GameEnv = env
    end
    local ok, gc = pcall(getgc, true)
    if not ok then
        return
    end
    for _, t in gc do
        if type(t) == "table" then
            local good = pcall(function()
                if isBoneTable(t) then
                    keep(Bones, Orig.bones, t)
                elseif isJointTable(t) then
                    keep(Joints, Orig.joints, t)
                elseif isSurfaceTable(t) then
                    keep(Surfaces, Orig.surfaces, t)
                end
            end)
            if not good then
                continue
            end
        end
    end
    Found.bones, Found.joints, Found.surfaces = #Bones, #Joints, #Surfaces
end
locate()
if not alive() then
    return
end

local function genvar(name)
    if not GameEnv then
        return nil
    end
    local ok, v = pcall(function()
        return GameEnv[name]
    end)
    return ok and v or nil
end
local function setgenvar(name, value)
    if not GameEnv then
        return false
    end
    return (pcall(function()
        GameEnv[name] = value
    end))
end

--// Applying the options \\--
-- Table edits are cheap, so every change just rewrites each table from its original.
local function applyTables()
    local on = Settings.Enabled
    for _, e in Bones do
        for name, orig in e.orig do
            local row = e.tbl[name]
            if type(row) == "table" then
                if on then
                    row[1] = Settings.NoCap and 1e9 or math.max(1, math.floor(orig[1] * Settings.CapMult + 0.5))
                    row[2] = orig[2] / Settings.BoneDurability
                    row[3] = orig[3] / Settings.SprainDurability
                else
                    row[1], row[2], row[3] = orig[1], orig[2], orig[3]
                end
            end
        end
    end
    for _, e in Joints do
        for name, orig in e.orig do
            local row = e.tbl[name]
            if type(row) == "table" then
                row[2] = on and orig[2] / Settings.JointStrength or orig[2]
            end
        end
    end
    for _, e in Surfaces do
        for name, orig in e.orig do
            local row = e.tbl[name]
            if type(row) == "table" then
                if on then
                    row[1] = orig[1] * Settings.BreakPower
                    row[2] = orig[2] * Settings.SprainPower
                else
                    row[1], row[2] = orig[1], orig[2]
                end
            end
        end
    end
end

-- Levels: the game's own number is remembered and a boosted one written only while a run is going.
local LevelKeys = { breakslevel = "BreakLevels", sprainslevel = "SprainLevels", dislocationslevel = "DislocLevels" }
local Real = {}     -- key -> the game's real level
local Written = {}  -- key -> what this script last wrote there
local function releaseLevels()
    local pstats = genvar("pstats")
    if type(pstats) ~= "table" then
        return
    end
    for key in LevelKeys do
        if Written[key] ~= nil and pstats[key] == Written[key] and Real[key] ~= nil then
            pstats[key] = Real[key]
        end
        Written[key] = nil
    end
end
local function stepLevels()
    local pstats = genvar("pstats")
    if type(pstats) ~= "table" then
        return
    end
    local active = Settings.Enabled and genvar("playing") == true
    for key, setting in LevelKeys do
        local cur = pstats[key]
        if type(cur) == "number" then
            -- Something other than us changed it (a purchase): that's the new real level.
            if Written[key] == nil or cur ~= Written[key] then
                Real[key] = cur
                Written[key] = nil
            end
            if active and Settings[setting] > 0 then
                local want = Real[key] + Settings[setting]
                pstats[key] = want
                Written[key] = want
            elseif Written[key] ~= nil then
                pstats[key] = Real[key]
                Written[key] = nil
            end
        end
    end
end

-- Double breaks: forced while a run is going, put back to what the game had after.
local DoubleForced, DoubleBefore = false, nil
local function stepDouble()
    local want = Settings.Enabled and Settings.AlwaysDouble and genvar("playing") == true
    if want then
        if not DoubleForced then
            DoubleBefore = genvar("doublebreaks")
            DoubleForced = true
        end
        setgenvar("doublebreaks", true)
    elseif DoubleForced then
        setgenvar("doublebreaks", DoubleBefore)
        DoubleForced, DoubleBefore = false, nil
    end
end

-- Gravity: the game rewrites it every 0.2 s, so this just rewrites it every frame on top.
local GravityBase = 39.2
local function stepGravity()
    if Settings.Enabled and Settings.GravityMult ~= 1 then
        local base = 39.2
        local passes, pstats = genvar("passes"), genvar("pstats")
        if type(passes) == "table" and type(pstats) == "table" then
            base = 39.2 * ((passes.gravity and not pstats.gravitydisabled) and 2 or 1) * (pstats.supergravity and 5 or 1)
        end
        GravityBase = base
        Workspace.Gravity = base * Settings.GravityMult
    end
end

bind(RunService.Heartbeat, function()
    if not alive() then
        return
    end
    pcall(stepLevels)
    pcall(stepDouble)
    pcall(stepGravity)
end)

local function refresh()
    applyTables()
    if not Settings.Enabled then
        pcall(releaseLevels)
        Workspace.Gravity = GravityBase
    end
end

-- Anti-AFK
local VirtualUser = game:GetService("VirtualUser")
bind(LocalPlayer.Idled, function()
    if Settings.AntiAfk and alive() then
        pcall(function()
            VirtualUser:CaptureController()
            VirtualUser:ClickButton2(Vector2.new())
        end)
    end
end)

--// UI \\--
local Window = Library:CreateWindow({
    Title = "BROKEN BONES IV",
    Footer = "dookie hub · Ui3",
    Icon = "bone",
    Size = UDim2.fromOffset(640, 520),
    ConfigFolder = "Ui3/BrokenBones",
})
local function toggle(box, key, text, tip, after)
    return box:AddToggle(key, {
        Text = text, Default = Settings[key], Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
            applyTables()
            if after then
                after(v)
            end
        end,
    })
end
local function slider(box, key, text, min, max, rounding, suffix, tip)
    return box:AddSlider(key, {
        Text = text, Default = Settings[key], Min = min, Max = max, Rounding = rounding, Suffix = suffix, Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
            applyTables()
        end,
    })
end
local function status(box, fn)
    local label = box:AddLabel("...", true)
    task.spawn(function()
        while alive() do
            pcall(function()
                label:SetText(fn())
            end)
            task.wait(0.4)
        end
    end)
end
local function fmt(n)
    if type(n) ~= "number" then
        return "-"
    end
    if n >= 1e9 then
        return ("%.2fB"):format(n / 1e9)
    elseif n >= 1e6 then
        return ("%.2fM"):format(n / 1e6)
    elseif n >= 1e4 then
        return ("%.1fK"):format(n / 1e3)
    end
    return tostring(math.floor(n))
end

do
    local Tab = Window:AddTab("Breaks", "bone", "Break math")
    local M = Tab:AddLeftGroupbox("Master", "power")
    toggle(M, "Enabled", "Change the break math", "Off puts every original number back", function()
        refresh()
    end)
    status(M, function()
        if not GameEnv then
            return "Game script not found: nothing can be changed"
        end
        return ("Bone tables %d · joint tables %d · surface tables %d\nPlaying: %s · this run %s bones, %s sprains, %s dislocations"):format(
            Found.bones, Found.joints, Found.surfaces, tostring(genvar("playing") == true),
            fmt(genvar("b")), fmt(genvar("s")), fmt(genvar("d")))
    end)

    local B = Tab:AddLeftGroupbox("Bones", "bone")
    slider(B, "BreakPower", "Break power", 1, 50, 1, "x",
        "Multiplies every surface's hardness. Both the number of bones a hit makes AND the chance it breaks at all. Payout per bone stays the same")
    slider(B, "BreakLevels", "Extra Breaks levels", 0, 400, 0, " lvl",
        "Adds Breaks upgrade levels while a run is going (each is +1.6 %). Your real level and shop prices are untouched")
    slider(B, "BoneDurability", "Bone fragility", 1, 50, 1, "x",
        "Divides every bone's durability: they break at a gentler hit and break more. Durability is also what each bone pays, so $ per bone drops by the same amount")
    toggle(B, "NoCap", "No per-bone cap", "Every bone can break without limit (the splitter pass / infinite breaks, built in)")
    slider(B, "CapMult", "Bone cap x", 1, 100, 0, "x", "Multiplies how many breaks each bone can take. Ignored while the cap is off")
    toggle(B, "AlwaysDouble", "Always double breaks", "Holds the game's own double-breaks multiplier on for the whole run")

    local S = Tab:AddRightGroupbox("Ligaments", "link")
    slider(S, "SprainPower", "Sprain power", 1, 50, 1, "x", "Multiplies every surface's softness: easier to sprain, more per hit")
    slider(S, "SprainLevels", "Extra Sprains levels", 0, 400, 0, " lvl", "Adds Sprains upgrade levels while a run is going")
    slider(S, "SprainDurability", "Ligament fragility", 1, 50, 1, "x", "Divides ligament durability: sprains sooner and more")

    local D = Tab:AddRightGroupbox("Joints", "unlink")
    slider(D, "DislocLevels", "Extra Dislocations levels", 0, 400, 0, " lvl", "Adds Dislocations upgrade levels while a run is going")
    slider(D, "JointStrength", "Joint fragility", 1, 20, 1, "x",
        "Divides the speed a joint needs to dislocate. Joint payout is that same speed, so each pays less")

    local W = Tab:AddLeftGroupbox("World", "globe")
    slider(W, "GravityMult", "Gravity", 1, 10, 1, "x", "Heavier you fall faster and hit harder. The game's own gravity stays the base")
end

do
    local Tab = Window:AddTab("Run", "chart", "This run and the math")
    local R = Tab:AddLeftGroupbox("This run", "bone")
    status(R, function()
        local breaks = genvar("breaks")
        local parts = {}
        if type(breaks) == "table" then
            for name, n in breaks do
                if type(n) == "number" and n > 0 then
                    table.insert(parts, ("%s %s"):format(name, fmt(n)))
                end
            end
            table.sort(parts)
        end
        return ("Bones %s · Sprains %s · Dislocations %s\n%s"):format(fmt(genvar("b")), fmt(genvar("s")), fmt(genvar("d")),
            #parts > 0 and table.concat(parts, "\n") or "No breaks yet")
    end)
    local L = Tab:AddRightGroupbox("Your upgrades", "zap")
    status(L, function()
        local p = genvar("pstats")
        if type(p) ~= "table" then
            return "Stats not loaded yet"
        end
        local function lvl(key)
            local real = Real[key] or p[key]
            return type(real) == "number" and real or 0
        end
        return ("Breaks lvl %d (x%.2f) · Sprains lvl %d · Dislocations lvl %d\nMoney $%s · Total breaks %s · Record %s"):format(
            lvl("breakslevel"), 1.01622459126 ^ lvl("breakslevel"), lvl("sprainslevel"), lvl("dislocationslevel"),
            fmt(p.money), fmt(p.totalbreaks), fmt(p.recordbreaks))
    end)
    L:AddLabel("Money, level and records are sent to the server with every run's UpdateStat, so the server decides what it accepts. Huge settings are a good way to get noticed: raise them a bit at a time.", true)
end

do
    local Tab = Window:AddTab("Misc", "settings", "Utilities")
    local M = Tab:AddLeftGroupbox("Utilities", "settings")
    toggle(M, "AntiAfk", "Anti-AFK")
    M:AddButton({ Text = "Re-scan the game's tables", Func = function()
        locate()
        applyTables()
        notify(("Found %d bone, %d joint, %d surface tables"):format(Found.bones, Found.joints, Found.surfaces), 3)
    end })
    M:AddButton({ Text = "Restore the original math", Func = function()
        local was = Settings.Enabled
        Settings.Enabled = false
        refresh()
        Settings.Enabled = was
        notify("Originals restored until you change an option", 3)
    end })
    M:AddButton({ Text = "Unload", Func = function()
        if Genv.__BrokenBonesUnload then
            Genv.__BrokenBonesUnload()
        end
    end })
end

--// Unload \\--
local function cleanup()
    if Unloaded then
        return
    end
    Unloaded = true
    for _, c in Connections do
        pcall(c.Disconnect, c)
    end
    for i = #Cleanups, 1, -1 do
        pcall(Cleanups[i])
    end
    Settings.Enabled = false
    pcall(applyTables)
    pcall(releaseLevels)
    if DoubleForced then
        setgenvar("doublebreaks", DoubleBefore)
    end
    Workspace.Gravity = GravityBase
end
Library:OnUnload(cleanup)
Genv.__BrokenBonesUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

refresh()
notify(Found.bones > 0 and "Loaded" or "Loaded (game tables not found: use Re-scan once you're in a run)", 4)
