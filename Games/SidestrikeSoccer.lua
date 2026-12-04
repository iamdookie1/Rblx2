--// SIDESTRIKE SOCCER (v2) ------------------------------------------------------------------------
-- Lobby place 72198716631731, match place 88690722238020 (game 10772569320). Built on Ui3.
--
-- How the game works (from its own client code):
--   World     A 2D car-soccer game: x along the pitch, y up, one angle. The game's own physics (SS2D.World) is
--             deterministic and steps at 120 Hz (two substeps a 60 Hz tick). Units here are studs.
--   Drawing   The game draws the 3D models on the z = 0 plane, but never the newest physics state: your car and
--             the ball are drawn between the last two ticks, other players online 0.055 s in the past, and team 2
--             sees everything mirrored. So every overlay here is anchored to the models the game actually
--             renders (workspace.LocalWorld.CarN.Root and .Ball.Root), and shapes come from the physics bodies
--             themselves (each car preset has its own box, offset from the car's origin).
--   Controls  Controls.sample() gives stick (a world direction), jump pressed/held, boost, air roll, reverse
--             roll and side flip; the online prediction, freeplay and the server all use those inputs.
--   Forecast  A spare copy of the match run forward on the game's own physics: bounces, walls and goals exact.
--   Tricks    Measured on the real physics. Power shot: a flip that meets the ball early in the flip. Dodge
--             shot: every dodge fires a ray out of the tail that shoots a ball behind you at ~60 studs/s.
--             Wheels reset: wheels touching the ball give jumps, dodge and boost back; a side flip (free) swaps
--             which side counts as the wheels on the tick it is pressed. Wheels pop: a jump fires the "jump
--             shot" ray out of the wheels, so with the wheels on the ball a jump shoots it ~2.4x harder than a
--             touch. Slam: the same ray, standing on the ball. Speed-flip kickoff: an early diagonal dodge reaches
--             the ball 0.07 s sooner than boosting. Air boost never refills (ground boost refills faster than it
--             burns). Landing: the game already turns the wheels to a surface it sees coming ("smart rotation").
--   Server    Position claims are checked (2.5 studs / 12 speed / 20 degrees), so nothing here moves your car or
--             the ball: everything is inputs, the same ones a player could press. The one exception is Nudge: the
--             state sent with a jump or side flip may be off by up to those limits, inside a per-second budget.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__SidestrikeUnload then
    pcall(Genv.__SidestrikeUnload)
end
Genv.__SidestrikeRun = (Genv.__SidestrikeRun or 0) + 1
local RUN = Genv.__SidestrikeRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__SidestrikeRun == RUN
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

local IsTouch = UserInputService.TouchEnabled and not UserInputService.MouseEnabled

--// Settings \\--
local Settings = {
    -- play
    Mode = "Off",              -- Off / Assist / Autoplay
    Online = true,             -- allow in real matches (off: freeplay only)
    -- tricks (Assist and Autoplay)
    TrickKickoff = true, TrickPower = true, TrickDodgeShot = true, TrickAerial = true, TrickWheels = true,
    TrickWheelsTurn = true, TrickPop = true, TrickSlam = true, TrickSave = false,
    AirReserve = 20,
    -- nudge: the state the game sends with a jump or side flip may be off by a little (server limits: 2.5 studs,
    -- 12 studs/s, 20 degrees each, and 5 studs / 15 studs/s per second in all)
    NudgeReach = false, NudgeReachAmt = 1.5,
    NudgeBoost = false, NudgeBoostAmt = 6, NudgeBoostTo = "Ball",
    NudgeAim = false, NudgeAimDeg = 12, NudgeAimMode = "Auto",
    NudgeRange = 12,
    -- see
    ShowPath = true, ShowHitboxes = false, ShowWheels = true, ShowLabels = true, ShowTeammates = true,
    ShowBanner = true, ShowRadar = true, ShowArrows = true, ShowPlays = false, ShowSpeed = true, ShowNet = true,
    PathColor = Color3.fromRGB(255, 230, 90),
    -- quality: Light / Auto / Max
    Quality = "Auto",
    -- practice
    TrainerPreset = "Roll to goal", TrainerInfinite = true, SlowMo = 1,
    -- menus
    AutoSkipReplay = false, AutoRequeue = false, RequeueDelay = 8, AutoRematch = false, AutoQuests = false, AutoWheel = false,
    -- view
    FovOffset = 0, LowEffects = false, CalmCamera = false, AntiAfk = true,
}
-- What each quality level means: the most time per frame (the budget grows up to it while frames keep up and
-- drops at once when one runs long), how far the ball is forecast, and how many plays are tried.
local QUALITY = {
    Light = { maxMs = 3, horizon = 2.0, refresh = 0.25, depth = "Quick", plays = 1.5 },
    Auto = { maxMs = 12, horizon = 3.0, refresh = 0.12, depth = "Normal", plays = 2.0 },
    Max = { maxMs = 30, horizon = 5.0, refresh = 0.05, depth = "Deep", plays = 3.0 },
}
local function Q()
    return QUALITY[Settings.Quality] or QUALITY.Auto
end

--// Plumbing \\--
local Connections, Cleanups = {}, {}
local function bind(signal, fn)
    local c = signal:Connect(fn)
    table.insert(Connections, c)
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "SIDESTRIKE", Description = text, Time = seconds or 3 })
end
local function hyp(x, y)
    return math.sqrt(x * x + y * y)
end
local function clamp(x, a, b)
    return x < a and a or (x > b and b or x)
end
local function sgn(x)
    return x < 0 and -1 or 1
end
local KMH = 1.137 -- km/h per stud/s (the game's own factor)
local DT = 1 / 120 -- one physics substep

-- A pool of Drawing objects of one kind, made on first use.
local function pool(class, props)
    local items, p = {}, {}
    function p.get(i)
        local d = items[i]
        if d == nil then
            local ok, made = pcall(Drawing.new, class)
            d = ok and made or false
            if d then
                for k, v in props do
                    d[k] = v
                end
            end
            items[i] = d
        end
        return d
    end
    function p.hideFrom(i)
        for k = i, #items do
            if items[k] then
                items[k].Visible = false
            end
        end
    end
    function p.clear()
        for _, d in items do
            if d then
                pcall(d.Remove, d)
            end
        end
        items = {}
    end
    Cleanups[#Cleanups + 1] = p.clear
    return p
end

--// The game's own modules \\--
-- Found by path; if an executor won't let require reach them, one pass over the live tables finds them by the
-- names of their functions instead.
local Game = { mods = {}, at = {}, fails = 0, scanAt = -100 }
do
    local PATHS = {
        ClientState = { "PS", "ClientState" },
        Controls = { "PS", "Controls" },
        NetBridge = { "PS", "NetBridge" },
        Vfx = { "PS", "Vfx" },
        World = { "RS", "SS2D", "World" },
        Client = { "RS", "CarNet", "Client" },
        Modes = { "RS", "Modes" },
    }
    local SIGNATURES = {
        ClientState = { "act", "on", "emit", "remotes", "myCar", "myTeam" },
        Controls = { "sample", "stick", "jump", "sideFlip", "isActive" },
        NetBridge = { "client", "localPlay", "frame", "live" },
        World = { "serialize", "deserialize", "substep", "ballState", "carState", "setInput" },
        Client = { "new", "addView", "onState", "_ownInput", "_applySync" },
        Vfx = { "setLow", "init" },
        Modes = { "scored", "kickoff", "matchRules" },
    }
    Game.PATHS = PATHS
    local function walk(path)
        local node = path[1] == "RS" and ReplicatedStorage or LocalPlayer:FindFirstChild("PlayerScripts")
        for i = 2, #path do
            node = node and node:FindFirstChild(path[i])
        end
        return node
    end
    local function scan()
        if typeof(getgc) ~= "function" or os.clock() - Game.scanAt < 20 then
            return
        end
        Game.scanAt = os.clock()
        local ok, list = pcall(getgc, true)
        if not ok or type(list) ~= "table" then
            return
        end
        for _, v in list do
            if type(v) == "table" then
                for key, sig in SIGNATURES do
                    if not Game.mods[key] then
                        local good = true
                        for _, k in sig do
                            if rawget(v, k) == nil then
                                good = false
                                break
                            end
                        end
                        if good then
                            Game.mods[key] = v
                        end
                    end
                end
            end
        end
    end
    function Game.mod(key)
        local have = Game.mods[key]
        if have then
            return have
        end
        local now = os.clock()
        if Game.at[key] and now - Game.at[key] < 3 then
            return nil
        end
        Game.at[key] = now
        local m = walk(PATHS[key])
        if m and m:IsA("ModuleScript") then
            local ok, res = pcall(require, m)
            if ok and type(res) == "table" then
                Game.mods[key] = res
                return res
            end
            Game.fails += 1
        end
        if Game.fails >= 2 then
            scan()
            return Game.mods[key]
        end
        return nil
    end
    -- The match settings the game uses, with stand-ins (read only: the game's table is never written).
    local FALLBACK = {
        W = 81.067, H = 85.12, GT = 56.747, BR = 4.75,
        TEAM_COLORS = { Color3.fromRGB(255, 134, 26), Color3.fromRGB(38, 132, 255) },
    }
    function Game.cfg()
        local cs = Game.mod("ClientState")
        local cfg = cs and cs.Config
        if type(cfg) ~= "table" then
            return FALLBACK
        end
        if Game.cfgSource ~= cfg then
            Game.cfgSource = cfg
            Game.cfgView = setmetatable({}, {
                __index = function(_, k)
                    local v = cfg[k]
                    if v == nil then
                        v = FALLBACK[k]
                    end
                    return v
                end,
            })
        end
        return Game.cfgView
    end
    -- Studs per physics metre (bodies are in metres: 100 game units; a stud is 31.58 units).
    function Game.studsPerMetre()
        local World = Game.mod("World")
        local t = World and World.Tuning
        local u = t and tonumber(t.UU_PER_STUD) or 31.578947368421
        return 100 / u
    end
    function Game.ready()
        for _, key in { "ClientState", "Controls", "NetBridge", "World" } do
            if not Game.mod(key) then
                return nil, key
            end
        end
        return true
    end
    function Game.soccar()
        local cs = Game.mod("ClientState")
        local mode = cs and cs.mode
        return mode == nil or mode == "soccar"
    end
end

--// The live match \\--
-- Read from the world the game itself runs: the predicted online world, or the local freeplay world.
local Live = { snap = nil, flip = 1 }
do
    local function nameOf(cs, slot)
        local entry = cs.roster and cs.roster[slot]
        if entry then
            local plr = entry.userId and Players:GetPlayerByUserId(entry.userId)
            if plr then
                return plr.DisplayName ~= "" and plr.DisplayName or plr.Name
            end
            if type(entry.name) == "string" then
                return entry.name
            end
        end
        return "BOT " .. slot
    end
    local function teamOf(cs, slot)
        local entry = cs.roster and cs.roster[slot]
        if entry and type(entry.team) == "number" then
            return entry.team
        end
        return slot % 2 == 1 and 1 or 2
    end
    function Live.source()
        local cs, nb = Game.mod("ClientState"), Game.mod("NetBridge")
        if not (cs and nb) then
            return nil
        end
        local lp = nb.localPlay
        if cs.localSim and lp and lp.world then
            return { world = lp.world, mode = "freeplay", slot = lp.slot, mutators = lp.mutators, presets = lp.presets, owner = lp }
        end
        local c = nb.client
        if cs.netLive and c and c.world then
            return { world = c.world, mode = "online", slot = c.slot or cs.mySlot, mutators = c.mutators, presets = c.presets, owner = c }
        end
        return nil
    end
    function Live.read()
        local src = Live.source()
        local World = Game.mod("World")
        if not (src and World) then
            Live.snap = nil
            return nil
        end
        local cs = Game.mod("ClientState")
        Live.flip = cs.viewFlip == -1 and -1 or 1
        local ok, bx, by, bvx, bvy, ba = pcall(World.ballState, src.world)
        if not ok then
            Live.snap = nil
            return nil
        end
        local snap = {
            src = src, mode = src.mode, slot = src.slot, cars = {}, mine = nil,
            ball = { x = bx, y = by, vx = bvx, vy = bvy, a = ba },
            team = src.slot and teamOf(cs, src.slot) or 1,
            t = type(src.world.t) == "number" and src.world.t or os.clock(),
            fuel = World.Tuning and World.Tuning.Settings and World.Tuning.Settings.maxBoostFuel or 100,
        }
        for i = 1, #src.world.cars do
            local okC, x, y, vx, vy, a, w, car = pcall(World.carState, src.world, i)
            if okC and car and car.body and car.body.active then
                local grounded = (car.grounded or car.partial) and true or false
                local c = {
                    slot = i, x = x, y = y, vx = vx, vy = vy, a = a, w = w or 0, fs = car.fs or 1, us = car.us or 1,
                    boost = car.boost or 0, speed = hyp(vx, vy), grounded = grounded, jumps = car.jumps or 0,
                    flip = (not grounded) and (car.dodges or 0) > 0 and (car.combined or 0) > 0,
                    team = teamOf(cs, i), name = nameOf(cs, i), mine = i == src.slot, body = car.body, car = car,
                }
                table.insert(snap.cars, c)
                if c.mine then
                    snap.mine = c
                end
            end
        end
        Live.snap = snap
        return snap
    end
    function Live.phase()
        local snap = Live.snap
        if not snap then
            return nil
        end
        if snap.mode == "freeplay" then
            return snap.src.owner.phase
        end
        local cs = Game.mod("ClientState")
        return cs and cs.state and cs.state.phase or nil
    end
    function Live.teamColor(team)
        local colors = Game.cfg().TEAM_COLORS
        return colors and colors[team] or Color3.new(1, 1, 1)
    end
end

--// Frame budget \\--
-- One time budget per frame for every simulation here. It grows while frames keep up with the fastest frame time
-- seen (the device's cap) and drops at once when a frame runs long, then stays under the level that cost the frame
-- for a few seconds. A strong device runs far more simulation; a phone is never pushed into dropping frames.
local Frame = { budget = 2, ceiling = math.huge, ceilUntil = 0, best = 1 / 60, deadline = 0, began = false, status = "" }
function Frame.start(dt)
    local now = os.clock()
    Frame.began = false
    dt = clamp(dt or 1 / 60, 1 / 360, 0.5)
    Frame.best = math.min(Frame.best * 1.0005, dt)
    local maxB = Q().maxMs
    if dt > Frame.best * 1.3 + 0.002 then
        Frame.ceiling, Frame.ceilUntil = math.max(Frame.budget * 0.8, 1), now + 4
        Frame.budget = math.max(Frame.budget * 0.6, 1)
    else
        local cap = now < Frame.ceilUntil and Frame.ceiling or maxB
        Frame.budget = math.min(Frame.budget + 0.08, cap, maxB)
    end
    Frame.deadline = now + Frame.budget / 1000
    Frame.status = ("%.1f ms a frame of %d (%.0f fps cap)"):format(Frame.budget, maxB, 1 / Frame.best)
end
-- Seconds this part may use now: a share of what is left of the frame.
function Frame.take(share)
    return math.max((Frame.deadline - os.clock()) * (share or 1), 0)
end

--// Spare worlds \\--
-- A world built the way the game builds its own, loaded with a copy of the live state. The live world is only read.
local Spare = { list = {} }
function Spare.get(key, src)
    local World = Game.mod("World")
    local s = Spare.list[key]
    if s and s.owner == src.owner and s.mutators == src.mutators and s.mode == src.mode then
        return s
    end
    local ok, w = pcall(World.new, src.mutators)
    if not ok or not w then
        return nil
    end
    for slot, preset in src.presets or {} do
        pcall(World.setCarPreset, w, slot, preset)
    end
    s = { world = w, owner = src.owner, mutators = src.mutators, mode = src.mode, idle = table.create(6, false), all = { true, true, true, true, true, true } }
    Spare.list[key] = s
    return s
end
-- Copies the live world into the spare one. Returns the spare (or nil) and the serialized state for reuse.
function Spare.load(key, src, state)
    local World = Game.mod("World")
    local s = Spare.get(key, src)
    if not s then
        return nil
    end
    if not state then
        local okS, st = pcall(World.serialize, src.world)
        if not okS then
            return nil
        end
        state = st
    end
    if not pcall(World.deserialize, s.world, state) then
        return nil
    end
    -- What serialize leaves out. Training drills float the ball with no gravity until it is touched, or give it 0.3x
    -- or 0.6x gravity (LocalPlay sets ball.gravityScale), and freeplay's unlimited boost is world.mut.maxBoostScale.
    pcall(function()
        local from, to = src.world, s.world
        to.ball.gravityScale = from.ball.gravityScale
        to.mut.maxBoostScale = from.mut.maxBoostScale
        to.seekTeam, to.seekSpeed, to.seekCd = from.seekTeam, from.seekSpeed, from.seekCd
    end)
    if s.world.events then
        table.clear(s.world.events)
    end
    return s, state
end
Cleanups[#Cleanups + 1] = function()
    Spare.list = {}
end

--// Ball forecast \\--
-- A copy of the match with every car taken out, kept running ahead of the real one on the game's own physics. It
-- is not rebuilt on a timer: every frame the real ball is checked against what the copy said it would be at this
-- exact physics step (the copy runs in lockstep, so with nobody touching the ball they agree to the last digit), and
-- the copy is only extended by the 2 steps the match moved on. A touch, a bounce off a car or a correction from the
-- server makes them disagree, and then the copy is rebuilt at once, nearest part first, in the same frame.
local Forecast = { path = nil, run = nil, clock = 0, goal = nil, status = "Off", needed = false, rebuilds = 0, lastStart = -10 }
do
    local SAMPLE_EVERY = 6 -- substeps between path points (0.05 s)
    local POS_TOL, VEL_TOL = 0.1, 0.5
    -- Which team a ball at (x, y) would score for, by the match's own rules (a drill's rules and arena in training).
    function Forecast.scoredTeam(world, x, y, owner)
        local cfg = Game.cfg()
        local br = (owner and type(owner.br) == "number" and owner.br) or cfg.BR * ((world.mut and world.mut.ballScale) or 1)
        local modes = (owner and owner.Modes) or Game.mod("Modes")
        local rules = owner and type(owner.rules) == "table" and owner.rules or nil
        if not rules then
            local cs = Game.mod("ClientState")
            if modes and cs and type(modes.get) == "function" then
                local okR, r = pcall(modes.get, cs.mode)
                rules = okR and r or nil
            end
        end
        if modes and rules and type(modes.scored) == "function" then
            local ok, team = pcall(modes.scored, rules, { x = x, y = y, BR = br, W = cfg.W, GT = cfg.GT }, world.arena)
            if ok then
                return team
            end
        end
        local studs = world.arena and world.arena.studs
        local line, top = studs and studs.goalLine or cfg.W, studs and studs.goalTop or cfg.GT
        if math.abs(x) > line + br * 0.9 and y < top then
            return x > 0 and 1 or 2
        end
        return nil
    end
    -- The match's own simulation time, so forecasts line up with the world however long a frame takes.
    function Forecast.now(snap)
        snap = snap or Live.snap
        return snap and snap.t or os.clock()
    end

    local function start(snap)
        local World = Game.mod("World")
        local s = Spare.load("forecast", snap.src)
        if not s then
            Forecast.status = "Could not copy the match"
            return nil
        end
        for i = 1, #s.world.cars do
            pcall(World.setCarActive, s.world, i, false)
        end
        local b = snap.ball
        local br = Game.cfg().BR * ((s.world.mut and s.world.mut.ballScale) or 1)
        if snap.src.owner and type(snap.src.owner.br) == "number" then
            br = snap.src.owner.br
        end
        local run = {
            s = s, t0 = snap.t, step = 0, owner = snap.src.owner, br = br, done = false,
            fx = { [0] = b.x }, fy = { [0] = b.y }, fvx = { [0] = b.vx }, fvy = { [0] = b.vy }, fmin = 0,
            pts = { { step = 0, x = b.x, y = b.y, vx = b.vx, vy = b.vy } }, head = 1, bounces = {}, goal = nil,
        }
        Forecast.run = run
        Forecast.rebuilds += 1
        Forecast.lastStart = os.clock()
        return run
    end
    -- Steps the copy on to `upto` substeps after it was made, or until the deadline.
    local function extend(run, upto, deadline)
        local World = Game.mod("World")
        local w, idle = run.s.world, run.s.idle
        while run.step < upto and not run.done do
            if run.step % 4 == 0 and os.clock() > deadline then
                return
            end
            if not pcall(World.substep, w, DT, idle) then
                run.done, run.broken = true, true
                return
            end
            local okB, x, y, vx, vy = pcall(World.ballState, w)
            if not okB then
                run.done, run.broken = true, true
                return
            end
            local n = run.step + 1
            run.step = n
            run.fx[n], run.fy[n], run.fvx[n], run.fvy[n] = x, y, vx, vy
            -- the match checks for a goal once a tick (every 2 physics steps): so does the forecast
            if n % 2 == 0 and not run.goal then
                local team = Forecast.scoredTeam(w, x, y, run.owner)
                if team then
                    run.goal = { step = n, team = team, x = x, y = y, speed = hyp(vx, vy) }
                    run.done = true
                    if n % SAMPLE_EVERY ~= 0 then
                        table.insert(run.pts, { step = n, x = x, y = y, vx = vx, vy = vy })
                    end
                end
            end
            if n % SAMPLE_EVERY == 0 then
                local prev = run.pts[#run.pts]
                local m1, m2 = hyp(prev.vx, prev.vy), hyp(vx, vy)
                if m1 > 8 and m2 > 8 and (prev.vx * vx + prev.vy * vy) / (m1 * m2) < 0.82 then
                    table.insert(run.bounces, { step = n, x = x, y = y })
                end
                table.insert(run.pts, { step = n, x = x, y = y, vx = vx, vy = vy })
            end
        end
    end
    -- Does the real ball, at physics step n of the copy, sit where the copy has it?
    local function agrees(run, n, b)
        local x = run.fx[n]
        if not x then
            return false
        end
        return math.abs(b.x - x) + math.abs(b.y - run.fy[n]) <= POS_TOL
            and math.abs(b.vx - run.fvx[n]) + math.abs(b.vy - run.fvy[n]) <= VEL_TOL
    end
    -- What the rest of the script reads: points from now on, times counted from Forecast.clock.
    local function publish(run, n)
        local pts, head = run.pts, run.head
        while head < #pts and pts[head + 1].step <= n do
            head += 1
        end
        run.head = head
        local base = pts[head].step
        local out = table.create(#pts - head + 1)
        for i = head, #pts do
            local p = pts[i]
            out[#out + 1] = { t = (p.step - base) * DT, x = p.x, y = p.y, vx = p.vx, vy = p.vy }
        end
        local bounces = {}
        for _, bo in run.bounces do
            if bo.step >= base then
                bounces[#bounces + 1] = { t = (bo.step - base) * DT, x = bo.x, y = bo.y }
            end
        end
        local goal = run.goal and {
            t = (run.goal.step - base) * DT, team = run.goal.team, x = run.goal.x, y = run.goal.y, speed = run.goal.speed,
        } or nil
        Forecast.path = { points = out, bounces = bounces, goal = goal, br = run.br }
        Forecast.clock = run.t0 + base * DT
        Forecast.goal = goal
        -- forget what is behind now (the fine record and points), a few steps back
        for k = run.fmin, n - 4 do
            run.fx[k], run.fy[k], run.fvx[k], run.fvy[k] = nil, nil, nil, nil
        end
        run.fmin = math.max(run.fmin, n - 3)
        if head > 256 then
            run.pts = table.move(pts, head, #pts, 1, {})
            run.head = 1
        end
        Forecast.status = ("%.1f s ahead%s, rebuilt %d times"):format((run.step - n) * DT, run.goal and " (goal)" or "", Forecast.rebuilds)
    end

    function Forecast.step(snap)
        local want = Settings.ShowPath or Forecast.needed
        if not want or not snap then
            Forecast.run = nil
            Forecast.status = want and "No match" or "Off"
            return
        end
        local horizon = math.floor(Q().horizon / DT)
        -- the nearest second is worth a longer frame; after that the copy grows within the frame's budget
        local budget = math.max(Frame.take(Frame.playsBusy and 0.6 or 1), 0.0015)
        local deadline = os.clock() + budget
        local run = Forecast.run
        local n
        if run and run.owner == snap.src.owner and not run.broken and type(snap.t) == "number" then
            n = math.floor((snap.t - run.t0) / DT + 0.5)
            if n >= 0 and n > run.step and not run.done then
                extend(run, n, deadline + 0.004) -- catch up to now (a slow frame)
            end
            if n < 0 or not agrees(run, n, snap.ball) then
                run = nil
            end
        else
            run = nil
        end
        if not run then
            -- rebuilding many frames in a row (the ball pinned on a car, a laggy server): stay inside the budget
            local busy = os.clock() - Forecast.lastStart < 0.1
            run = start(snap)
            if not run then
                Forecast.path, Forecast.goal = nil, nil
                return
            end
            n = 0
            Frame.began = true
            extend(run, math.min(horizon, 120), os.clock() + (busy and budget or math.max(budget, 0.004))) -- the first second, now
        end
        extend(run, n + horizon, deadline)
        publish(run, n)
    end
    function Forecast.reset()
        Forecast.path, Forecast.run, Forecast.goal = nil, nil, nil
    end
    -- Where a forecast puts the ball `elapsed` seconds after its clock.
    function Forecast.at(path, elapsed)
        if not path then
            return nil
        end
        elapsed = math.max(elapsed, 0)
        local pts = path.points
        for i = 2, #pts do
            if pts[i].t >= elapsed then
                local a, b = pts[i - 1], pts[i]
                local k = (elapsed - a.t) / math.max(b.t - a.t, 1e-6)
                return a.x + (b.x - a.x) * k, a.y + (b.y - a.y) * k
            end
        end
        local last = pts[#pts]
        return last.x, last.y
    end
end
--// The brain \\--
-- Everything the bot and the assists decide, written for a car that attacks +x with its goal at -x (the
-- view mirrors team 2). It was built and tuned against the game's own physics modules: ground strikes,
-- aerial intercepts, kickoffs and defence were run thousands of ticks at a time in the real SS2D world.
-- The time tables below are measured from that physics: seconds for a car to cover D studs along +x
-- from speed V0, plain and boosting.
local Brain = {}
Brain.__index = Brain

-- Measured on the game's own physics: seconds to cover D studs along +x starting at speed V0, plain / boosting.
local DS = { 0, 5, 10, 15, 20, 30, 40, 60, 80, 100 }
local V0S = { -46, -20, 0, 20, 46, 70 }
local T_PLAIN = {
    { 0, 1.28, 1.45, 1.58, 1.70, 1.93, 2.15, 2.60, 3.03, 3.47 },
    { 0, 0.58, 0.77, 0.90, 1.03, 1.27, 1.48, 1.92, 2.37, 2.80 },
    { 0, 0.37, 0.53, 0.67, 0.78, 1.02, 1.23, 1.68, 2.12, 2.55 },
    { 0, 0.20, 0.35, 0.48, 0.60, 0.83, 1.07, 1.50, 1.93, 2.37 },
    { 0, 0.12, 0.25, 0.37, 0.47, 0.70, 0.92, 1.35, 1.78, 2.22 },
    { 0, 0.12, 0.25, 0.37, 0.47, 0.70, 0.92, 1.35, 1.78, 2.22 },
}
local T_BOOST = {
    { 0, 0.62, 0.77, 0.88, 0.98, 1.17, 1.32, 1.62, 1.90, 2.18 },
    { 0, 0.42, 0.57, 0.67, 0.77, 0.95, 1.10, 1.40, 1.68, 1.97 },
    { 0, 0.27, 0.40, 0.50, 0.58, 0.77, 0.92, 1.20, 1.48, 1.78 },
    { 0, 0.18, 0.30, 0.40, 0.48, 0.65, 0.82, 1.10, 1.38, 1.67 },
    { 0, 0.12, 0.22, 0.30, 0.38, 0.55, 0.70, 0.98, 1.27, 1.55 },
    { 0, 0.07, 0.14, 0.21, 0.29, 0.43, 0.57, 0.86, 1.14, 1.43 },
}
local function interp(tbl, v0, d)
    -- bilinear over (v0, d)
    local i = 1
    while i < #V0S - 1 and v0 > V0S[i + 1] do i += 1 end
    local f = (v0 - V0S[i]) / (V0S[i + 1] - V0S[i])
    f = f < 0 and 0 or (f > 1 and 1 or f)
    local j = 1
    while j < #DS - 1 and d > DS[j + 1] do j += 1 end
    local g
    if d > DS[#DS] then
        g = 1
        j = #DS - 1
        local t = tbl[i][#DS] * (1 - f) + tbl[i + 1][#DS] * f
        return t + (d - DS[#DS]) / 70
    end
    g = (d - DS[j]) / (DS[j + 1] - DS[j])
    local a = tbl[i][j] * (1 - g) + tbl[i][j + 1] * g
    local b = tbl[i + 1][j] * (1 - g) + tbl[i + 1][j + 1] * g
    return a * (1 - f) + b * f
end
-- Seconds for a car at x moving with vx to get to tx (any direction).
function Brain.eta(x, vx, boost, tx)
    local d = tx - x
    local dir = d >= 0 and 1 or -1
    local v0 = vx * dir
    d = math.abs(d)
    if d < 0.01 then return 0 end
    return interp(boost > 6 and T_BOOST or T_PLAIN, v0, d)
end

-- Car height (centre) after holding jump for t seconds, measured, to estimate how long a jump takes to reach a height.
local JY = { { 0, 1.6 }, { 0.1, 3.06 }, { 0.2, 4.99 }, { 0.3, 7.23 }, { 0.4, 9.21 }, { 0.5, 10.88 }, { 0.6, 12.24 }, { 0.7, 13.29 }, { 0.8, 14.02 }, { 0.9, 14.45 }, { 1.0, 14.57 } }
function Brain.riseTime(y)
    if y <= JY[1][2] then
        return 0
    end
    for i = 2, #JY do
        if y <= JY[i][2] then
            local a, b = JY[i - 1], JY[i]
            return a[1] + (b[1] - a[1]) * (y - a[2]) / (b[2] - a[2])
        end
    end
    return 1.0
end

Brain.P = {
    kickoffFlipDist = 22,   -- start the kickoff jump this far from the ball (centre to centre)
    kickoffDodge = 0.05,    -- seconds between the kickoff jump and its dodge
    speedFlip = true,       -- kickoff with a speed flip (an early diagonal dodge)
    speedFlipDist = 30,     -- speed flip: jump this far from the ball (swept on the game's physics: 0.58 s against 0.65 s boosting)
    speedFlipDodge = 0.083, -- speed flip: jump to dodge
    speedFlipUp = 0.6,      -- speed flip: the dodge's upward part (forward is 1)
    contactOff = 6.3,       -- car centre sits this far behind the ball centre at the touch
    flipLead = 0.16,        -- start the jump this long before the predicted touch
    dodgeDelay = 0.09,      -- jump to dodge
    hopExtra = 9,           -- hop over the ball this much farther than the bare minimum
    gCar = 31, aBoost = 62, -- measured: car gravity and boost acceleration in the air (studs/s^2)
    airSlack = 0.8,         -- plan aerials with this fraction of the boost acceleration
    burn = 40,              -- boost fuel burnt per second of thrust (the game's boostBurnRate; no refill in the air)
    fuelSpare = 1.15,       -- an aerial plan must fit in the fuel left with this much to spare
    dodgeRange = 6.5,       -- dodge into the ball from this close in the air
    airMinT = 0.35,         -- shortest aerial plan from the ground
    airMinFlying = 0.1,     -- shortest aerial plan once flying (the last moments before the touch)
    airLoose = 1.7,         -- the assists also aim at a plan this much harder than the boost allows (best effort)
    wrongSidePenalty = 1.2, -- seconds added to a teammate's arrival when the ball is already behind it
    supportOff = 24,        -- a supporting car waits this far goal-side of the ball
    dodgeShots = true,      -- dodge when the ball is right behind the tail (the game's dodge shot)
}

function Brain.new(p)
    local self = setmetatable({}, Brain)
    self.p = {}
    for k, v in pairs(Brain.P) do self.p[k] = v end
    for k, v in pairs(p or {}) do self.p[k] = v end
    self.st = { mode = "none", t0 = 0, n = 0 }
    return self
end

local sign = sgn

-- ball at path sample k (1 = now); falls back to a straight line when there is no forecast
local function ballPos(v, k)
    local pth = v.path
    if pth then return pth.x[k], pth.y[k], pth.vx[k], pth.vy[k] end
    local t = (k - 1) * 0.05
    return v.ball.x + v.ball.vx * t, math.max(v.ball.y + v.ball.vy * t, 4.75), v.ball.vx, v.ball.vy
end
local function pathInfo(v)
    local pth = v.path
    if pth then return pth.n, pth.dt end
    return 40, 0.05
end

-- Where the ball's path can be met in the air from the car's state (vy0 overrides the car's vertical speed,
-- for a plan that starts with a jump). Returns k, tc, ax, ay, |a|, tx, ty, infeasible.
local function airPlan(self, v, vy0)
    local p, me = self.p, v.me
    local K, dtp = pathInfo(v)
    local best, bestMag
    -- a takeoff (vy0) needs time to leave the ground; a car already flying can meet the ball any time from now
    local minT = vy0 and p.airMinT or p.airMinFlying
    for k = 2, K do
        local tc = (k - 1) * dtp
        if tc >= minT then
            local bx, by = ballPos(v, k)
            if by < v.cfg.H - 6 then
                local tx, ty = bx - 1.5, by - 1.0 -- aim for the nose-side of the ball
                local ax = 2 * (tx - me.x - me.vx * tc) / (tc * tc)
                local ay = 2 * (ty - me.y - (vy0 or me.vy) * tc) / (tc * tc) + p.gCar
                local m = math.sqrt(ax * ax + ay * ay)
                -- thrust is pulsed to the fraction the plan needs, so it burns m/aBoost of the full rate
                local fuel = math.min(m / p.aBoost, 1) * tc * p.burn * p.fuelSpare
                if m <= p.aBoost * p.airSlack and fuel <= me.boost then
                    return k, tc, ax, ay, m, tx, ty
                end
                if not bestMag or m < bestMag then
                    bestMag = m
                    best = { k, tc, ax, ay, m, tx, ty }
                end
            end
        end
    end
    if best then return best[1], best[2], best[3], best[4], best[5], best[6], best[7], true end
    return nil
end
Brain.airPlan = airPlan

-- Earliest time (s) a car could be left of the ball at contact distance, using the ETA tables. Cars on the wrong side pay a detour.
local function arriveTime(self, v, c)
    local p = self.p
    local K, dtp = pathInfo(v)
    for k = 2, K do
        local t = (k - 1) * dtp
        local bx = ballPos(v, k)
        local e = Brain.eta(c.x, c.vx, c.boost, bx - p.contactOff)
        if c.x > bx + 1 then e = e + p.wrongSidePenalty end
        if e <= t then return t end
    end
    return 99
end

-- Am I the one who should go for the ball? Everyone else holds a goal-side spot.
function Brain:isFirst(v)
    local me = v.me
    local mine = arriveTime(self, v, me)
    local best, bestSlot = mine, me.slot or 0
    local mates = 0
    for _, c in ipairs(v.cars) do
        if not c.mine and c.team == 1 then
            mates += 1
            local t = arriveTime(self, v, c)
            if t < best - 0.05 or (math.abs(t - best) <= 0.05 and (c.slot or 0) < bestSlot) then
                best, bestSlot = t, c.slot or 0
            end
        end
    end
    return bestSlot == (me.slot or 0), mates
end

local function startAir(st, now, hold, dodge, delay, boost, dur, dx, dy, ddx, ddy)
    st.mode, st.t0, st.hold, st.dodge, st.delay, st.boost, st.dur = "air", now, hold, dodge, delay, boost, dur
    st.dodged = false
    st.dx, st.dy, st.ddx, st.ddy = dx, dy, ddx or dx, ddy or dy
end

-- Aerial takeoff: the jump is held for the right time and aimed along (ux, uy); the air aim takes over after it.
function Brain:startAerial(v, ux, uy)
    startAir(self.st, v.now, 0.2, false, 0, false, 0.22, ux, uy)
    self.st.aerial, self.st.aerialUntil = true, v.now + 2
end

-- A jump (and maybe a dodge) already under way. Returns sx, sy, jp, jh, b, or nil when nothing is scripted.
function Brain:continue(v)
    local st, me = self.st, v.me
    if st.mode ~= "air" then return nil end
    local dt = v.now - st.t0
    if dt < 0 then
        st.mode = "none"
        return nil
    end
    local sx, sy, jp, jh, b = st.dx, st.dy, false, dt < st.hold, false
    if st.dodge and not st.dodged and dt >= st.delay then
        jp = true
        st.dodged = true
        sx, sy = st.ddx, st.ddy
    end
    b = st.boost and me.boost > 2 and (not st.dodged or dt < st.delay + 0.35)
    if me.grounded and dt > 0.25 or dt > (st.dur or 2.2) then
        st.mode = "none"
        return nil
    end
    if st.dodged and dt > st.delay + 0.45 then
        sx, sy = me.nx, 0
        b = false
    end
    return sx, sy, jp, jh, b
end

-- The opening hit: straight at the ball with boost, then a flip into it. With speedFlip the flip goes early and
-- diagonally (forward and up), which reaches the ball sooner than a straight flip (0.87 s against 0.92 s from the
-- centre spot on the game's physics).
function Brain.isKickoff(v)
    local ball = v.ball
    return math.abs(ball.x) < 1.5 and ball.y < v.cfg.BR + 2 and math.abs(ball.vx) + math.abs(ball.vy) < 3
end
function Brain:kickoff(v)
    local p, st, me, ball = self.p, self.st, v.me, v.ball
    local dx = ball.x - me.x
    if not (Brain.isKickoff(v) and me.grounded and dx > 0) then return nil end
    if p.speedFlip then
        if dx <= p.speedFlipDist then
            startAir(st, v.now, 0.05, true, p.speedFlipDodge, true, nil, 1, 0, 1, p.speedFlipUp)
            return 1, 0, true, true, true
        end
    elseif dx <= p.kickoffFlipDist then
        startAir(st, v.now, 0.1, true, p.kickoffDodge, true, nil, 1, 0)
        return 1, 0, true, true, true
    end
    return 1, 0, false, false, me.boost > 1
end

-- In the air: fly at the ball, dodge into it, or level out for the landing. `loose` (the assists) also follows
-- a plan that is a bit too hard to make, as the best effort.
function Brain:air(v, loose)
    local p, me, ball = self.p, v.me, v.ball
    local dx = ball.x - me.x
    local k, tc, ax, ay, m, tx, ty, infeasible = airPlan(self, v, nil)
    local info = k and string.format("air k=%d tc=%.2f a=%.0f%s", k, tc, m, infeasible and "!" or "") or "air none"
    if k and (not infeasible or (loose and m <= p.aBoost * p.airLoose)) and dx > -3 and me.y > 2.5 then
        local ux, uy = ax / m, ay / m
        if m < 3 then ux, uy = me.nx, me.ny end
        local sx, sy, jp = ux, uy, false
        -- Pulse the boost to the share of thrust the plan needs (holding it all the time overshoots and empties
        -- the tank in 2.5 s), and spend nothing on a plan the fuel or the car cannot make.
        self.bAcc = math.min((self.bAcc or 0) + clamp(m / p.aBoost, 0, 1), 1.5)
        local b = false
        local lined = (me.nx * ux + me.ny * uy) > 0.9
        if not infeasible and me.boost > 2 and lined and m > 6 and self.bAcc >= 1 then
            b, self.bAcc = true, self.bAcc - 1
        elseif infeasible and loose and lined and me.boost > 2 and tc * p.burn * p.fuelSpare <= me.boost then
            -- a bit harder than planned but the fuel covers full thrust to the touch: full thrust
            b = true
        end
        local dist = math.sqrt((ball.x - me.x) ^ 2 + (ball.y - me.y) ^ 2)
        if me.flip and dist <= p.dodgeRange and ball.vx - me.vx < 25 then
            jp = true
            local ex, ey = ball.x - me.x, ball.y - me.y
            local em = math.sqrt(ex * ex + ey * ey)
            sx, sy = ex / em, ey / em
        end
        return sx, sy, jp, false, b, info, true
    end
    return (me.vx >= 0 and 1 or -1), 0, false, false, false, info, false
end

-- When my car, carried on at its speed, reaches the ball (seconds, and where), or nil.
function Brain:contact(v)
    local p, me = self.p, v.me
    local K, dtp = pathInfo(v)
    local carV = math.max(me.vx, 0)
    for k = 1, K do
        local t = (k - 1) * dtp
        local bx, by = ballPos(v, k)
        if bx - (me.x + carV * t) <= p.contactOff + 1 and bx > me.x + carV * t - 3 then
            return t, bx, by
        end
    end
    return nil
end

-- Time to jump and flip into a ball on the ground ahead of me: starts the maneuver and returns the first inputs.
function Brain:strike(v)
    local p, me = self.p, v.me
    if not me.grounded or v.ball.x - me.x <= 0 then return nil end
    local tHit, _, hitY = self:contact(v)
    if tHit and hitY < 9.5 and tHit <= p.flipLead then
        startAir(self.st, v.now, 0.1, true, p.dodgeDelay, true, nil, 1, 0)
        return 1, 0, true, true, true
    end
    return nil
end

-- Dodge shot (the game's own "dodgeshot"): every dodge also casts a ray straight back out of the car's tail, and a
-- ball it meets within range is shot along the car-to-ball line at about 60 studs/s, whatever way the dodge goes and
-- even from a standstill. A ball rolling at the car gets most of its speed turned around too. On the game's physics
-- this check matched what the dodge did in every one of 216 placements tried.
local SHOT_RANGE = 200 / 31.578947368421 -- the ray's length: dodgeShotRange (200 units) in studs
function Brain.tailRay(cx, cy, nx, ny, bx, by, r)
    local ex, ey = bx - cx, by - cy
    local along = -(ex * nx + ey * ny)
    local perp = math.abs(ex * ny - ey * nx)
    if along <= 0 or perp >= r then
        return false
    end
    return along - math.sqrt(r * r - perp * perp) <= SHOT_RANGE
end
-- When a dodge on the next tick would fire a dodge shot that sends the ball toward their goal (at least `margin`
-- faster that way than it goes now), the ball's expected velocity after it; nil otherwise. On the ground the car
-- jumps first and dodges a tick later.
function Brain:dodgeShot(v, margin)
    local me, ball = v.me, v.ball
    if not (me.grounded or me.flip) then
        return nil
    end
    local dt = me.grounded and 1 / 60 or 0
    local cx, cy = me.x + me.vx * dt, me.y + (me.grounded and math.abs(me.ny) < 0.3 and 0.22 or me.vy * dt)
    local bx, by = ball.x + ball.vx * dt, ball.y + ball.vy * dt
    if not Brain.tailRay(cx, cy, me.nx, me.ny, bx, by, v.cfg.BR or 4.75) then
        return nil
    end
    local ex, ey = bx - cx, by - cy
    local d = math.sqrt(ex * ex + ey * ey)
    if d < 1e-3 then
        return nil
    end
    local ux, uy = ex / d, ey / d
    local imp = 60 + 0.75 * math.max(-(ux * ball.vx + uy * ball.vy), 0)
    local ovx, ovy = ball.vx + ux * imp, ball.vy + uy * imp
    if ovx < 8 or ovx < ball.vx + (margin or 15) then
        return nil
    end
    return ovx, ovy
end
-- Starts the dodge shot and returns the first inputs. The dodge goes toward the tail unless told otherwise (dx, dy):
-- the shot is the same either way, and a dodge toward the tail turns the car to follow the ball.
function Brain:startDodgeShot(v, dur, dx, dy)
    local me = v.me
    if not dx then
        dx, dy = me.nx >= 0 and -1 or 1, 0
    end
    if me.grounded then
        -- the jump with the stick let go: on the ground a push toward the tail turns the car round at once
        startAir(self.st, v.now, 0.01, true, 0.01, false, dur or 0.7, 0, 0, dx, dy)
        return 0, 0, true, true, false
    end
    startAir(self.st, v.now, 0, true, 0, false, dur or 0.7, dx, dy)
    return self:continue(v)
end

-- On the ground: strike, jump for a high ball, hop over a ball behind me, or get back.
function Brain:ground(v)
    local p, st, me, ball = self.p, self.st, v.me, v.ball
    local dx = ball.x - me.x
    local tHit = self:contact(v)
    local info = string.format("dx=%.1f tHit=%s", dx, tHit and string.format("%.2f", tHit) or "-")
    if dx > 0 then
        local sx, b = 1, me.boost > 3 and dx > 10 and me.vx < 68
        local ssx, ssy, sjp, sjh, sb = self:strike(v)
        if ssx then
            return ssx, ssy, sjp, sjh, sb, info .. " strike"
        end
        -- a ball I can only meet in the air: jump and fly at it once that works out
        local k, tc, ax, ay, m, _, _, infeasible = airPlan(self, v, 17)
        if k and not infeasible and tc >= 0.45 and tc < 1.6 and dx < 60 then
            local _, by = ballPos(v, k)
            if by > 9 then
                local ux, uy = ax / m, ay / m
                startAir(st, v.now, 0.2, false, 0, false, 0.22, ux, uy)
                return ux, uy, true, true, false, info .. string.format(" jump k=%d", k)
            end
        end
        return sx, 0, false, false, b, info
    end
    -- the ball is behind me: hop over it when I am gaining on it, otherwise fall back to my goal
    local closing = -me.vx + ball.vx
    if ball.y < 9.5 and -dx < 60 and me.vx < -15 and closing > 8 then
        local lead = closing * 0.47 + 7.4 + p.hopExtra
        if -dx <= lead then
            startAir(st, v.now, 0.6, false, 0, false, nil, -1, 0)
            return -1, 0, true, true, false, info .. " hop"
        end
    end
    return -1, 0, false, false, me.boost > 3 and -dx > 14, info .. " back"
end

-- A supporting car holds a spot goal-side of the ball.
function Brain:support(v)
    local p, me, ball = self.p, v.me, v.ball
    local rank = 0
    for _, c in ipairs(v.cars) do
        if not c.mine and c.team == 1 and (c.x < me.x or (c.x == me.x and (c.slot or 0) < (me.slot or 0))) then rank += 1 end
    end
    local spot = clamp(ball.x - p.supportOff - rank * 10, -v.cfg.W + 10, v.cfg.W - 40)
    local gap = spot - me.x
    local sx = clamp(gap * 0.12 - me.vx * 0.02, -1, 1)
    local b = me.boost > 40 and gap > 25 and me.vx < 60
    if not me.grounded then return me.nx, 0, false, false, false end
    return sx, 0, false, false, b
end

-- One tick of full autoplay: returns sx, sy, jp, jh, b (+ a short status string).
function Brain:step(v)
    local st, me = self.st, v.me
    st.n += 1
    -- the ball is right behind my tail: a dodge sends it their way at once (also from a hop over the ball, or a jump
    -- with no dodge planned; a flip already planned or done is left to finish)
    local busy = st.mode == "air" and (st.dodge or st.dodged)
    if self.p.dodgeShots and not busy and self:dodgeShot(v) then
        local sx, sy, jp, jh, b = self:startDodgeShot(v)
        return sx, sy, jp, jh, b, "dodge shot"
    end
    local sx, sy, jp, jh, b = self:continue(v)
    if sx then return sx, sy, jp, jh, b, "maneuver" end
    local first, mates = self:isFirst(v)
    st.first = first
    local info
    if first then
        sx, sy, jp, jh, b = self:kickoff(v)
        if sx then return sx, sy, jp, jh, b, "kickoff" end
    end
    if mates > 0 and not first then
        sx, sy, jp, jh, b = self:support(v)
        return sx, sy, jp, jh, b, "support"
    end
    if not me.grounded then
        local aiming
        sx, sy, jp, jh, b, info, aiming = self:air(v)
        st.still = 0
        return sx, sy, jp, jh, b, info
    end
    sx, sy, jp, jh, b, info = self:ground(v)
    -- Wedged against something (a goal lip, a wall corner): trying to drive, grounded, not moving, ball far away.
    -- A jump with a dodge toward the ball gets out of nearly anything.
    local dt = clamp(v.now - (st.lastNow or v.now), 0, 0.1)
    st.lastNow = v.now
    local ball = v.ball
    local far = (ball.x - me.x) ^ 2 + (ball.y - me.y) ^ 2 > 64
    if far and (sx ~= 0 or b) and me.vx * me.vx + me.vy * me.vy < 9 then
        st.still = (st.still or 0) + dt
    else
        st.still = math.min(st.still or 0, 0)
        if st.still < 0 then st.still += dt end
    end
    if st.still > 0.8 then
        st.still = -1.5
        st.unsticks = (st.unsticks or 0) + 1
        local dir = sign(ball.x - me.x)
        startAir(st, v.now, 0.35, true, 0.4, true, 1.3, dir, 0)
        return dir, 0, true, true, true, "unstick"
    end
    return sx, sy, jp, jh, b, info
end

-- One tick of a named play, used by the play simulator and by the smart-play assist.
--   auto    everything the autoplay would do (kickoff, drive, flip hit, aerial)
--   drive   a plain run at the ball, no jumps
--   aerial  jump now and fly at the ball
--   flip    drive at the ball and flip into it (timed for the game's power shot)
--   wait    let the ball come, then flip into it
function Brain:play(v, kind)
    if kind == "auto" then
        return self:step(v)
    end
    local st, me, ball = self.st, v.me, v.ball
    st.n += 1
    local sx, sy, jp, jh, b = self:continue(v)
    if sx then return sx, sy, jp, jh, b, "maneuver" end
    if not me.grounded then
        local ax, ay, ajp, _, ab, info = self:air(v, true)
        return ax, ay, ajp, false, ab, info
    end
    if kind == "flip" or kind == "wait" then
        local ssx, ssy, sjp, sjh, sb = self:strike(v)
        if ssx then
            return ssx, ssy, sjp, sjh, sb, "power shot"
        end
        if kind == "wait" then
            return clamp(-me.vx * 0.08, -1, 1), 0, false, false, false, "wait"
        end
    end
    if kind == "aerial" then
        local k, _, ax, ay, m = airPlan(self, v, 17)
        if k and m > 0 then
            local ux, uy = ax / m, ay / m
            startAir(st, v.now, 0.2, false, 0, false, 0.22, ux, uy)
            return ux, uy, true, true, false, "takeoff"
        end
    end
    local dx = ball.x - me.x
    if dx > 0 then
        return 1, 0, false, false, me.boost > 3 and dx > 10 and me.vx < 68, "drive"
    end
    return -1, 0, false, false, me.boost > 3 and -dx > 14, "drive back"
end

--// Reaching the ball \\--
-- A straight-line drive and boost estimate (it ignores jumping): how long a car needs to get to a point,
-- and the first point on the ball's predicted path it could be at in time.
local Intercept = {}
do
    -- Seconds for a car to get to a point: the measured ground tables for the sideways part, plus the rise
    -- for height (a jump reaches about 14 studs; beyond that it takes boost).
    function Intercept.eta(c, x, y)
        local t = Brain.eta(c.x, c.vx, c.boost, x)
        local up = y - 8
        if up > 0 then
            local rise = up <= 6 and Brain.riseTime(up + 8) or (0.95 + (up - 6) / 24)
            t = math.max(t, rise)
        end
        return t
    end
    -- Time until the car could be on the ball, and where, from the current prediction.
    function Intercept.first(c, snap)
        local path = Forecast.path
        if path then
            local elapsed = Forecast.now(snap) - Forecast.clock
            for _, p in path.points do
                local left = p.t - elapsed
                if left >= 0 and Intercept.eta(c, p.x, p.y) <= left then
                    return left, p.x, p.y
                end
            end
        end
        local b = snap.ball
        return Intercept.eta(c, b.x, b.y), b.x, b.y, true
    end
    -- True when no teammate is closer to our own goal than this car.
    function Intercept.lastMan(snap)
        local me = snap.mine
        if not me then
            return false
        end
        local own = me.team == 1 and -Game.cfg().W or Game.cfg().W
        local best, mates = math.abs(me.x - own), 0
        for _, c in snap.cars do
            if not c.mine and c.team == me.team then
                mates += 1
                if math.abs(c.x - own) < best then
                    return false
                end
            end
        end
        return mates > 0
    end
end

--// Awareness: where everyone is, who gets to the ball, what is at risk \\--
-- Computed every frame from the live cars and the ball's forecast. Nothing here moves anything.
local Aware = { list = {}, mine = nil, foe = nil, pressure = nil, defenders = 0, openNet = false, danger = nil }
do
    function Aware.step(snap)
        local list, bySlot = {}, {}
        Aware.list, Aware.bySlot, Aware.mine, Aware.foe, Aware.pressure, Aware.danger = list, bySlot, nil, nil, nil, nil
        Aware.defenders, Aware.openNet = 0, false
        local me = snap and snap.mine
        if not me then
            return
        end
        local W = Game.cfg().W
        local side = me.team == 1 and 1 or -1
        local mates, foes = {}, {}
        for _, c in snap.cars do
            local left, hx, hy, rough = Intercept.first(c, snap)
            local e = { car = c, eta = left, hx = hx, hy = hy, rough = rough and true or false, role = 0, last = false }
            list[#list + 1] = e
            bySlot[c.slot] = e
            if c.mine then
                Aware.mine = e
            end
            table.insert(c.team == me.team and mates or foes, e)
        end
        for _, group in { mates, foes } do
            table.sort(group, function(a, b)
                if a.eta ~= b.eta then
                    return a.eta < b.eta
                end
                return a.car.slot < b.car.slot
            end)
            for i, e in group do
                e.role = i
            end
            -- the car nearest its own goal is the last man
            local own = group == mates and -side * W or side * W
            local back
            for _, e in group do
                if not back or math.abs(e.car.x - own) < math.abs(back.car.x - own) then
                    back = e
                end
            end
            if back and #group > 1 then
                back.last = true
            end
        end
        Aware.foe = foes[1]
        if Aware.foe and Aware.mine then
            Aware.pressure = Aware.foe.eta - Aware.mine.eta
        end
        -- opponents between the ball and their goal
        for _, e in foes do
            if (e.car.x - snap.ball.x) * side > 0 then
                Aware.defenders += 1
            end
        end
        Aware.openNet = #foes > 0 and Aware.defenders == 0
        local g = Forecast.goal
        if g and g.team ~= me.team then
            local left = math.max(0, g.t - (Forecast.now() - Forecast.clock))
            local who
            for _, e in mates do
                if not e.rough and e.eta < left and (not who or e.eta < who.eta) then
                    who = e
                end
            end
            Aware.danger = { t = left, saver = who, mine = who ~= nil and who.car.mine == true }
        end
    end
    -- "1st", "2nd", "3rd" and LAST, for a car's label.
    function Aware.tag(e)
        local names = { "1st", "2nd", "3rd" }
        local t = names[e.role] or tostring(e.role)
        if e.last then
            t ..= " LAST"
        end
        return t
    end
end

--// Tricks that are checked on the game's own physics \\--
-- Each of these runs the next few ticks of the live match on a spare copy, with exactly the inputs that would be sent
-- (so the car's spin, its real shape, the suspension and the ball are all in it), and only acts when that run shows
-- the trick works. They only run in the short moments they could apply, so they cost little.
local Tricks = { note = nil, noteAt = -10 }
do
    -- Runs `ticks` ticks from the live state. inp(k) gives the world-space inputs for tick k. Returns what happened
    -- first to my car: { reset = k } (wheels on the ball), { how = "roof"/"jumpshot"/..., k = k } (a touch), the
    -- ball's velocity after, and whether my car landed.
    local cachedState, cachedT
    function Tricks.trial(snap, ticks, inp)
        local World = Game.mod("World")
        if not World then
            return nil
        end
        -- one copy of the live state per tick is enough for every trial this tick
        local state = (cachedT == snap.t) and cachedState or nil
        local s, st = Spare.load("tricks", snap.src, state)
        if not s then
            return nil
        end
        cachedState, cachedT = st, snap.t
        local w, slot = s.world, snap.mine.slot
        local car = w.cars and w.cars[slot]
        if not car then
            return nil
        end
        local t0 = car.tBallReset
        local res = {}
        for k = 1, ticks do
            local sx, sy, jp, jh, b, r, rr, sf = inp(k)
            pcall(World.setInput, w, slot, sx or 0, sy or 0, jp == true, jh == true, b == true, r == true, rr == true, sf == true)
            pcall(World.substep, w, DT, s.all)
            pcall(World.substep, w, DT, s.all)
            if car.tBallReset ~= t0 and not res.reset then
                res.reset = k
            end
            for _, e in w.events or {} do
                if (e[1] == "balltouch" or e[1] == "actionshot") and e[2] == slot and not res.how then
                    res.how = tostring((e[1] == "balltouch" and e[6] or e[5]) or "touch")
                    res.k = k
                end
            end
            if w.events then
                table.clear(w.events)
            end
            if (car.grounded or car.partial) and not res.landed then
                res.landed = k
            end
            if res.reset or res.how then
                -- let the hit resolve for two ticks, then read where the ball is going
                for _ = 1, 2 do
                    pcall(World.substep, w, DT, s.all)
                    pcall(World.substep, w, DT, s.all)
                end
                local ok, bx, by, bvx, bvy = pcall(World.ballState, w)
                if ok then
                    res.bvx, res.bvy = bvx, bvy
                end
                return res
            end
        end
        return res
    end
    function Tricks.say(text)
        Tricks.note, Tricks.noteAt = text, os.clock()
    end

    -- Is the ball close and closing? (a cheap straight-line check before any trial)
    local function closing(snap, within, reach)
        local me, b = snap.mine, snap.ball
        local dx, dy = b.x - me.x, b.y - me.y
        local rvx, rvy = b.vx - me.vx, b.vy - me.vy
        local rv2 = rvx * rvx + rvy * rvy
        local t = rv2 > 1e-6 and clamp(-(dx * rvx + dy * rvy) / rv2, 0, within) or 0
        local px, py = dx + rvx * t, dy + rvy * t
        return hyp(px, py) <= Game.cfg().BR + reach, t
    end
    -- The car's roof direction (the side away from the wheels), in the world.
    local function roof(c)
        return -math.sin(c.a) * c.us, math.cos(c.a) * c.us
    end
    Tricks.roof = roof

    -- Wheels reset. A side flip only turns a roof touch into a wheels touch, so in the last 0.4 s before a touch the
    -- car can also be turned side-on to the ball (nose square to it, the smaller turn), and at the last moment the
    -- physics decides whether to flip. Returns the stick to hold (turn) or nil, and flip / landing flags.
    function Tricks.wheelsTurn(snap)
        local me, b = snap.mine, snap.ball
        local near, t = closing(snap, 0.4, 4)
        if not near or t < 0.03 then
            return nil
        end
        local dx, dy = b.x - me.x, b.y - me.y
        local m = hyp(dx, dy)
        if m < 1e-3 then
            return nil
        end
        local ux, uy = dx / m, dy / m
        local nx, ny = math.cos(me.a) * me.fs, math.sin(me.a) * me.fs
        local ax, ay = -uy, ux
        if ax * nx + ay * ny < 0 then
            ax, ay = -ax, -ay
        end
        return ax, ay
    end
    function Tricks.wheels(snap, out)
        if not closing(snap, 0.2, 8) then
            return false, false
        end
        local function keep(sf)
            return function(k)
                return out.sx, out.sy, k == 1 and out.jp, out.jh, out.b, out.r, out.rr, k == 1 and sf
            end
        end
        local plain = Tricks.trial(snap, 8, keep(false))
        if not plain then
            return false, false
        end
        if plain.reset then
            return false, plain.reset <= 2
        end
        if plain.how ~= "roof" or out.sf then
            return false, false
        end
        local flipped = Tricks.trial(snap, 8, keep(true))
        return flipped ~= nil and flipped.reset ~= nil, false
    end

    -- Wheels pop. A jump fires the game's "jump shot" ray out of the wheels, so with the wheels to the ball a jump (stick
    -- let go, or it would be a dodge) shoots the ball off them. Pops when the physics says the ball then goes their way
    -- clearly faster than it would without (side: +1 when their goal is at +x). pressed: only turn a jump you pressed
    -- into a pop (compared with what that press would do as it is); otherwise only when no jump is pressed.
    function Tricks.pop(snap, out, side, pressed)
        local me = snap.mine
        if me.grounded or (me.jumps or 0) <= 0 then
            return false
        end
        if (pressed and not out.jp) or (not pressed and out.jp) then
            return false
        end
        if not closing(snap, 0.25, 6) then
            return false
        end
        local rx, ry = roof(me)
        local dx, dy = snap.ball.x - me.x, snap.ball.y - me.y
        local m = hyp(dx, dy)
        if m < 1e-3 or (dx * rx + dy * ry) / m > -0.4 then
            return false -- the wheels are not toward the ball
        end
        local plain = Tricks.trial(snap, 10, function(k)
            return out.sx, out.sy, out.jp and k == 1, out.jh, out.b, out.r, out.rr, out.sf and k == 1
        end)
        local popped = Tricks.trial(snap, 10, function(k)
            if k == 1 then
                return 0, 0, true, true, false, false, false, false
            end
            return 0, 0, false, k < 4, false
        end)
        if not (popped and popped.how == "jumpshot" and popped.bvx) then
            return false
        end
        local base = (plain and plain.bvx or snap.ball.vx) * side
        return popped.bvx * side > math.max(base + 10, 15)
    end

    -- Slam: standing on the ball, a jump with the stick let go fires the same ray down through the ball.
    function Tricks.onBall(snap)
        local me, b = snap.mine, snap.ball
        return not me.grounded and math.abs(b.x - me.x) < 4 and me.y > b.y + 3 and me.y < b.y + Game.cfg().BR + 4
    end
end

--// Plays: what each action would do, on the game's own physics \\--
-- Each candidate action is played out on a spare copy of the match with the game's own physics, and ranked by
-- whether and when it touches the ball, how the game rates the hit, and where the ball goes (a goal for or against).
local Plays = { result = nil, job = nil, status = "Off", lastStart = -10, human = nil, needed = false }
do
    local TICKS_AFTER = 4
    Plays.LABELS = {
        hold = "Keep doing this", auto = "Best line", drive = "Drive and boost", aerial = "Jump and fly",
        flip = "Drive and power shot", wait = "Wait, then power shot", dodgeshot = "Dodge shot",
    }
    Plays.HOW = { powershot = "power shot", critical = "critical hit", dodgehit = "flip hit", dodgeshot = "dodge shot", jumpshot = "wheels pop", nose = "nose", roof = "roof", tail = "tail", wheels = "wheels" }
    Plays.HOW_BONUS = { powershot = 6, critical = 4, dodgehit = 3, dodgeshot = 3, jumpshot = 3 }

    function Plays.candidates(snap, path, side, depth)
        local me, ball = snap.mine, snap.ball
        local cands = { { kind = "hold" }, { kind = "auto" } }
        if depth == "Quick" then
            return cands
        end
        local ahead = (ball.x - me.x) * side > 0
        if me.grounded and ahead then
            cands[#cands + 1] = { kind = "drive" }
            cands[#cands + 1] = { kind = "flip" }
        end
        if me.grounded then
            for _, p in path.points do
                if p.t < 2 and p.y > 8 then
                    cands[#cands + 1] = { kind = "aerial" }
                    break
                end
            end
        end
        local nose = math.cos(me.a or 0) * (me.fs or 1)
        if hyp(ball.x - me.x, ball.y - me.y) < 60 and (ball.x - me.x) * nose < 0 then
            cands[#cands + 1] = { kind = "dodgeshot" }
        end
        if depth == "Deep" then
            if me.grounded and ahead then
                cands[#cands + 1] = { kind = "wait" }
            end
            cands[#cands + 1] = { kind = "auto", params = { flipLead = 0.12 }, label = "Best line, early flip" }
            cands[#cands + 1] = { kind = "auto", params = { flipLead = 0.22 }, label = "Best line, late flip" }
        end
        return cands
    end

    function Plays.begin(snap)
        local World = Game.mod("World")
        local me, path = snap.mine, Forecast.path
        if not (me and path and World) then
            Plays.status = "Waiting for the ball forecast"
            return false
        end
        local okS, state = pcall(World.serialize, snap.src.world)
        if not okS then
            Plays.status = "Could not read the match"
            return false
        end
        local cfg = Game.cfg()
        local side = me.team == 1 and 1 or -1
        local h = Plays.human or {}
        local others = {}
        if Settings.Quality == "Max" then
            for _, c in snap.cars do
                if not c.mine then
                    others[#others + 1] = { slot = c.slot, side = c.team == 1 and 1 or -1, team = c.team }
                end
            end
        end
        Plays.job = {
            state = state, src = snap.src, cands = Plays.candidates(snap, path, side, Q().depth), ci = 0, slot = me.slot,
            side = side, team = me.team, others = others, after = 2,
            cfg = { W = cfg.W, H = cfg.H, GT = cfg.GT, BR = cfg.BR }, base = math.max(Forecast.now(snap) - Forecast.clock, 0),
            pathRef = path, human = { sx = (h.sx or 0) * side, sy = h.sy or 0, jp = h.jp == true, jh = h.jh == true, b = h.b == true },
            results = {}, clock = Forecast.clock, startedAt = os.clock(),
        }
        Plays.lastStart = os.clock()
        return true
    end

    -- The ball's forecast as a brain wants it (mirrored so its team attacks +x), k ticks after the job started.
    local function pathAt(job, k, side)
        local shift = math.floor((job.base + k / 60) / 0.05 + 0.5)
        job.cache = job.cache or {}
        local c = job.cache[side]
        if c and c.shift == shift then
            return c.data
        end
        local pts = job.pathRef.points
        local n = #pts - shift
        local data = nil
        if n >= 2 then
            data = { n = n, dt = 0.05, x = {}, y = {}, vx = {}, vy = {} }
            for i = 1, n do
                local pt = pts[i + shift]
                data.x[i], data.y[i], data.vx[i], data.vy[i] = pt.x * side, pt.y, pt.vx * side, pt.vy
            end
        end
        job.cache[side] = { shift = shift, data = data }
        return data
    end

    local function viewOf(job, w, slot, side, k)
        local World = Game.mod("World")
        local ok, x, y, vx, vy, a, _, car = pcall(World.carState, w, slot)
        local okB, bx, by, bvx, bvy = pcall(World.ballState, w)
        if not (ok and okB and car) then
            return nil
        end
        local fs = car.fs or 1
        local grounded = (car.grounded or car.partial) and true or false
        local me = {
            slot = slot, team = 1, x = x * side, y = y, vx = vx * side, vy = vy, nx = math.cos(a) * fs * side, ny = math.sin(a) * fs,
            boost = car.boost or 0, grounded = grounded, mine = true,
            flip = (not grounded) and (car.dodges or 0) > 0 and (car.combined or 0) > 0,
        }
        return {
            now = k / 60, me = me, ball = { x = bx * side, y = by, vx = bvx * side, vy = bvy }, cars = { me }, side = side,
            cfg = job.cfg, path = pathAt(job, k, side),
        }
    end

    local function startRun(job)
        job.ci += 1
        local cand = job.cands[job.ci]
        if not cand then
            return nil
        end
        local World = Game.mod("World")
        local s = Spare.load("plays", job.src, job.state)
        if not s then
            return nil
        end
        local w = s.world
        local act = table.create(6, false)
        act[job.slot] = true
        local keep = {}
        for _, o in job.others do
            keep[o.slot] = true
            act[o.slot] = true
        end
        for i = 1, #w.cars do
            if i ~= job.slot and not keep[i] then
                pcall(World.setCarActive, w, i, false)
            end
        end
        local brain = Brain.new(cand.params)
        local h = job.human
        local ctl
        if cand.kind == "hold" then
            ctl = function(_, k)
                return h.sx, h.sy, k == 0 and h.jp, h.jh, h.b
            end
        elseif cand.kind == "dodgeshot" then
            ctl = function(v, k)
                local msx, msy, mjp, mjh, mb = brain:continue(v)
                if msx then
                    return msx, msy, mjp, mjh, mb
                end
                if brain:dodgeShot(v, 0) then
                    return brain:startDodgeShot(v)
                end
                return h.sx, h.sy, k == 0 and h.jp, h.jh, h.b
            end
        else
            ctl = function(v)
                return brain:play(v, cand.kind)
            end
        end
        local idle = table.create(6, false)
        for _, o in job.others do
            idle[o.slot] = true
        end
        return { cand = cand, world = w, ctl = ctl, k = 0, phase = "car", act = act, idle = idle, trace = {}, closest = 1e9, after = 0, ballSteps = 0 }
    end

    local function touched(run, job)
        local hit = false
        local events = run.world.events
        if not events then
            return false
        end
        for i = 1, #events do
            local e = events[i]
            if e[1] == "balltouch" or e[1] == "actionshot" then
                if e[2] == job.slot then
                    hit = true
                    local how = e[1] == "balltouch" and e[6] or e[5]
                    if type(how) == "string" and (not run.how or Plays.HOW_BONUS[how]) then
                        run.how = how
                    end
                elseif not run.touch and not run.beaten and type(e[2]) == "number" then
                    run.beaten = e[2]
                end
            end
        end
        table.clear(events)
        return hit
    end

    function Plays.scoreOf(touch, vxc, goal, goalT, closest, how)
        if not touch then
            return -50 - closest
        end
        local s = 100 - touch * 12 + vxc * 0.4 + (how and Plays.HOW_BONUS[how] or 0)
        if goal == "me" then
            s += 150 - (goalT or 0) * 8
        elseif goal == "foe" then
            s -= 250
        end
        return s
    end

    local function finish(job, run)
        local c = run.cand
        local r = {
            kind = c.kind, label = c.label or Plays.LABELS[c.kind] or c.kind, params = c.params, touch = run.touch,
            closest = run.closest, trace = run.trace, goal = run.goal, goalT = run.goalT, out = run.out, how = run.how, beaten = run.beaten,
        }
        r.score = Plays.scoreOf(r.touch, r.out and r.out.vxc or 0, r.goal, r.goalT, run.closest, r.how)
        job.results[#job.results + 1] = r
        job.run = nil
    end

    local function publish(job)
        local list = job.results
        table.sort(list, function(a, b)
            return a.score > b.score
        end)
        local hold
        for _, r in list do
            if r.kind == "hold" then
                hold = r
            end
        end
        Plays.result = { at = os.clock(), list = list, best = list[1], hold = hold, slot = job.slot, side = job.side, pathRef = job.pathRef, clock = job.clock }
        Plays.job = nil
        Plays.status = ("%d plays tried in %.2fs"):format(#list, os.clock() - job.startedAt)
    end

    -- One unit of work: one 60 Hz tick of the car, or of the ball flying on after the touch.
    local function work(job, run)
        local World = Game.mod("World")
        local w, slot, side = run.world, job.slot, job.side
        if run.phase == "ball" then
            pcall(World.substep, w, DT, run.idle)
            pcall(World.substep, w, DT, run.idle)
            run.ballSteps += 2
            local ok, x, y = pcall(World.ballState, w)
            if not ok then
                return finish(job, run)
            end
            local team = Forecast.scoredTeam(w, x, y, job.src.owner)
            if team then
                run.goal, run.goalT = team == job.team and "me" or "foe", run.ballSteps * DT
                return finish(job, run)
            end
            if run.ballSteps * DT >= job.after then
                return finish(job, run)
            end
            return
        end
        local ok, x, y, vx, vy = pcall(World.carState, w, slot)
        local okB, bx, by, bvx, bvy = pcall(World.ballState, w)
        if not (ok and okB) or run.beaten then
            return finish(job, run)
        end
        local d = hyp(x - bx, y - by)
        if d < run.closest then
            run.closest, run.closestAt = d, run.k / 60
        end
        if run.phase == "car" and run.k >= 30 and not run.touch then
            if (hyp(vx, vy) < 1.5 and hyp(bvx, bvy) < 3) or (run.k / 60 - (run.closestAt or 0) > 0.35 and d > run.closest + 6) then
                return finish(job, run)
            end
        end
        local sx, sy, jp, jh, b = 0, 0, false, false, false
        if run.phase == "car" then
            local v = viewOf(job, w, slot, side, run.k)
            if v then
                sx, sy, jp, jh, b = run.ctl(v, run.k)
            end
        end
        pcall(World.setInput, w, slot, (sx or 0) * side, sy or 0, jp == true, jh == true, b == true, false, false, false)
        pcall(World.substep, w, DT, run.act)
        pcall(World.substep, w, DT, run.act)
        run.k += 1
        if run.k % 3 == 0 then
            run.trace[#run.trace + 1] = { x, y }
        end
        if run.phase == "car" then
            if touched(run, job) then
                run.touch = run.k / 60
                run.phase = "after"
            elseif run.k >= Q().plays * 60 then
                return finish(job, run)
            end
        else
            touched(run, job)
            run.after += 1
            if run.after >= TICKS_AFTER then
                local okO, ox, oy, ovx, ovy = pcall(World.ballState, w)
                if okO then
                    run.out = { vx = ovx, vy = ovy, vxc = ovx * side, speed = hyp(ovx, ovy), x = ox, y = oy }
                end
                pcall(World.setCarActive, w, slot, false)
                run.phase = "ball"
            end
        end
    end

    function Plays.advance(budget)
        local job = Plays.job
        if not job then
            return
        end
        local deadline = os.clock() + budget
        local ok, err = pcall(function()
            repeat
                local run = job.run
                if not run then
                    run = startRun(job)
                    if not run then
                        if job.ci > #job.cands and #job.results > 0 then
                            publish(job)
                        else
                            Plays.job, Plays.status = nil, "A spare world could not be loaded"
                        end
                        return
                    end
                    job.run = run
                end
                work(job, run)
            until os.clock() >= deadline
        end)
        if not ok then
            Plays.job, Plays.status = nil, "Failed: " .. tostring(err)
        end
    end

    function Plays.fresh(maxAge)
        local r = Plays.result
        if r and os.clock() - r.at <= (maxAge or 0.9) then
            return r
        end
        return nil
    end

    function Plays.step(snap)
        if not (Settings.ShowPlays or Plays.needed) then
            Plays.job, Plays.status = nil, "Off"
            Frame.playsBusy = false
            return
        end
        if not (snap and snap.mine) or Live.phase() ~= "Play" or not Game.soccar() then
            Plays.job, Plays.result = nil, nil
            Plays.status = "Waiting for a Soccar match in play"
            Frame.playsBusy = false
            return
        end
        -- the ball is not where the forecast the plays came from put it: someone touched it, start over
        local ref = Plays.job or Plays.result
        if ref then
            local ex, ey = Forecast.at(ref.pathRef, Forecast.now(snap) - ref.clock)
            if ex and hyp(snap.ball.x - ex, snap.ball.y - ey) > 3 then
                Plays.job, Plays.result = nil, nil
                Plays.lastStart = -10
            end
        end
        -- never start in the same frame as the forecast (a touch restarts both)
        if not Plays.job and os.clock() - Plays.lastStart >= 0.3 and Forecast.path and not Frame.began then
            Plays.begin(snap)
        end
        Plays.advance(Frame.take())
        Frame.playsBusy = Plays.job ~= nil
    end
    function Plays.reset()
        Plays.job, Plays.result = nil, nil
    end
end

--// Control: Assist and Autoplay \\--
-- Controls.sample() is what the online prediction, freeplay and the server all use for the car's inputs. It is
-- wrapped: the game's own inputs go in, and only when a mode is on (and allowed here) adjusted inputs come out. If
-- anything goes wrong the game's own inputs go through untouched.
--   Assist    you drive. A trick only starts when what you are doing asks for it (driving at the ball, a jump, being
--             in the air by the ball), and steering hard the other way always wins.
--   Autoplay  the brain drives, with every trick that is switched on.
local Control = { hooked = false, tick = 0, ticks = 0, status = "Off", brain = Brain.new(), cache = {}, airTouched = false }
local Ghost = { recording = false, playing = false, frames = {}, i = 0, shot = nil, status = "Idle" }
do
    -- The brain's view of the match: mirrored so my team attacks +x, with the ball forecast lined up to now.
    local function pathFor(side)
        local path = Forecast.path
        if not path then
            return nil
        end
        local pts = path.points
        local shift = math.max(math.floor((Forecast.now() - Forecast.clock) / 0.05 + 0.5), 0)
        local c = Control.cache
        if c.path == path and c.shift == shift and c.side == side then
            return c.data
        end
        local n = #pts - shift
        local data = nil
        if n >= 2 then
            data = { n = n, dt = 0.05, x = {}, y = {}, vx = {}, vy = {} }
            for i = 1, n do
                local pt = pts[i + shift]
                data.x[i], data.y[i], data.vx[i], data.vy[i] = pt.x * side, pt.y, pt.vx * side, pt.vy
            end
        end
        c.path, c.shift, c.side, c.data = path, shift, side, data
        return data
    end
    function Control.view(snap, now)
        local me = snap and snap.mine
        if not me then
            return nil
        end
        local cfg = Game.cfg()
        local side = me.team == 1 and 1 or -1
        local cars, mine = {}, nil
        for _, c in snap.cars do
            local car = {
                slot = c.slot, team = c.team == me.team and 1 or 2, x = c.x * side, y = c.y, vx = c.vx * side, vy = c.vy,
                nx = math.cos(c.a) * c.fs * side, ny = math.sin(c.a) * c.fs, boost = c.boost, grounded = c.grounded,
                flip = c.flip, mine = c.mine,
            }
            cars[#cars + 1] = car
            if c.mine then
                mine = car
            end
        end
        local b = snap.ball
        return {
            now = now, me = mine, ball = { x = b.x * side, y = b.y, vx = b.vx * side, vy = b.vy }, cars = cars, side = side,
            cfg = { W = cfg.W, H = cfg.H, GT = cfg.GT, BR = cfg.BR }, path = pathFor(side),
        }
    end

    function Control.allowed()
        local cs = Game.mod("ClientState")
        return Settings.Online or (cs ~= nil and cs.localSim == true)
    end

    -- The tricks that read the live physics, on top of whatever the brain or you are doing. Returns a label or nil.
    local function liveTricksRaw(out, snap, v, auto)
        local me = snap.mine
        if me.grounded then
            return nil
        end
        -- slam: you jump while on top of the ball, the stick is let go for that tick so it is a jump, not a dodge
        if Settings.TrickSlam and out.jp and Tricks.onBall(snap) then
            out.sx, out.sy = 0, 0
            return "slam"
        end
        if Settings.TrickPop and Tricks.pop(snap, out, v.side, not auto) then
            out.sx, out.sy, out.jp, out.jh, out.b, out.sf = 0, 0, true, true, false, false
            return "wheels pop"
        end
        -- for you, a reset only matters when it gives something back: a dodge you do not have, or boost you are missing
        local useful = auto or not me.flip or me.boost < (snap.fuel or 100) - 1
        if Settings.TrickWheels and useful then
            if Settings.TrickWheelsTurn then
                local ax, ay = Tricks.wheelsTurn(snap)
                -- your stick wins: the car is only turned when you let go of the stick or already steer that way
                local hm = hyp(out.sx, out.sy)
                if ax and (auto or hm < 0.3 or (out.sx * ax + out.sy * ay) / hm > 0.5) then
                    out.sx, out.sy = ax, ay
                end
            end
            local flip, landing = Tricks.wheels(snap, out)
            if flip then
                out.sf = true
                return "wheels reset"
            elseif landing and out.b then
                out.b = false -- a reset only refills boost when boost is not held on that tick
                return "boost off for the refill"
            end
        end
        return nil
    end

    local function liveTricks(out, snap, v, auto)
        local label = liveTricksRaw(out, snap, v, auto)
        if label then
            Tricks.say(label)
        end
        return label
    end

    -- Auto save: a goal against is coming, the save is yours, and the play simulator found a play that touches the
    -- ball and beats what you are doing: the brain flies that play until the touch.
    local function autoSave(out, v, brain)
        local dg = Aware.danger
        if not (dg and dg.mine) then
            return nil
        end
        local res = Plays.fresh(1.2)
        local best = res and res.best
        if not (best and best.touch and best.kind ~= "hold" and res.slot == v.me.slot) then
            return nil
        end
        if res.hold and res.hold.touch and res.hold.score >= best.score - 8 then
            return nil
        end
        brain.p.flipLead = (best.params and best.params.flipLead) or Brain.P.flipLead
        local sx, sy, jp, jh, b
        if best.kind == "dodgeshot" then
            if not brain:dodgeShot(v, 0) then
                return nil
            end
            sx, sy, jp, jh, b = brain:startDodgeShot(v, 0.12)
        else
            sx, sy, jp, jh, b = brain:play(v, best.kind)
        end
        out.sx, out.sy, out.jp, out.jh, out.b = sx * v.side, sy, jp, jh, b
        return "save: " .. best.label
    end

    local function tune(brain)
        brain.p.speedFlip = Settings.TrickKickoff
        brain.p.dodgeShots = Settings.TrickDodgeShot
        brain.p.flipLead = Brain.P.flipLead
    end

    function Control.autoplay(out, snap, v)
        local brain = Control.brain
        tune(brain)
        local sx, sy, jp, jh, b, info = brain:step(v)
        out.sx, out.sy, out.jp, out.jh, out.b = sx * v.side, sy, jp, jh, b
        out.r, out.rr, out.sf = false, false, false
        local label = liveTricks(out, snap, v, true)
        return "Autoplay: " .. (label or ((brain.st.first == false and "support · " or "") .. tostring(info)))
    end

    local function said(label)
        Tricks.say(label)
        return "Assist: " .. label
    end
    -- Assist does the moves for you when what you are doing already leads there, and never fights you: it does not
    -- take the stick while you steer elsewhere, never turns your boost off, and steering against a move it started
    -- hands the car straight back.
    --   driving (or boosting) at the ball:            power shot at the moment the game rates it one
    --   driving at a high ball it can meet in the air: aerial takeoff, then air aim (also on a jump press)
    --   ball rolling into your tail:                  dodge shot that sends it toward their goal
    --   driving or boosting at the ball on a kickoff: speed flip
    --   jump pressed a little early:                  held back to the power-shot / dodge-shot moment
    --   in the air:                                   wheels reset / pop / slam on your touches (see liveTricks)
    Control.armed = nil
    local function moveDir(st)
        if st.dodge and not st.dodged then
            return st.ddx or 0, st.ddy or 0
        end
        return st.dx or 0, st.dy or 0
    end
    -- Will the ball, rolling on as it is, come into the tail ray's reach within `within` seconds, with a shot their way?
    function Control.dodgeSoon(v, within)
        local me, ball = v.me, v.ball
        local rvx, rvy = ball.vx - me.vx, ball.vy - me.vy
        for k = 1, math.floor(within * 60) do
            local t = k / 60
            local bx, by = ball.x + rvx * t, ball.y + rvy * t
            if Brain.tailRay(me.x, me.y + 0.22, me.nx, me.ny, bx, by, v.cfg.BR or 4.75) then
                local ex, ey = bx - me.x, by - me.y
                local d = hyp(ex, ey)
                local ovx = d > 1e-3 and ball.vx + ex / d * (60 + 0.75 * math.max(-(ex * ball.vx + ey * ball.vy) / d, 0)) or 0
                return ovx > 8 and ovx > ball.vx + 15
            end
        end
        return false
    end
    function Control.assist(out, snap, v)
        local brain, side, me = Control.brain, v.side, v.me
        tune(brain)
        local st = brain.st
        local hx, hy = out.sx * side, out.sy -- your stick, with their goal at +x
        local hm = hyp(hx, hy)
        if st.mode == "air" and st.dodged and v.now - st.t0 > st.delay + 0.45 then
            st.mode = "none" -- the flip is done: the car is yours again
        end
        -- you steer against the move: it stops at once
        if st.mode == "air" and not st.dodged and hm > 0.5 then
            local mx, my = moveDir(st)
            local mm = hyp(mx, my)
            if mm > 0.3 and (hx * mx + hy * my) / (hm * mm) < -0.3 then
                st.mode, st.aerialUntil, Control.move = "none", nil, nil
            end
        end
        local msx, msy, mjp, mjh, mb = brain:continue(v)
        if msx then
            -- your boost is never taken away; the move adds its own (a power shot flip boosts into the ball) only
            -- above the boost you keep
            if Control.move ~= "kickoff" then
                mb = out.b or (mb and me.boost > Settings.AirReserve) or false
            end
            out.sx, out.sy, out.jp, out.jh, out.b = msx * side, msy, mjp, mjh, mb
            local label = liveTricks(out, snap, v)
            return "Assist: " .. (label or Control.move or "flip")
        end
        Control.move = nil
        st.aerial = nil
        -- kickoff: you drive or boost at the ball
        local toward = hx > 0.3 or (out.b and hm <= 0.3)
        if Settings.TrickKickoff and toward then
            local s1, s2, s3, s4, s5 = brain:kickoff(v)
            if s1 then
                Control.move = "kickoff"
                out.sx, out.sy, out.jp, out.jh, out.b = s1 * side, s2, s3, s4, s5
                return said("kickoff")
            end
        end
        if Settings.TrickSave then
            local label = autoSave(out, v, brain)
            if label then
                return said(label)
            end
        end
        if me.grounded then
            -- a dodge shot you asked for, waiting for the ball to roll into the tail's reach
            local armed = Control.armed
            if armed and armed.kind == "dodge" then
                if brain:dodgeShot(v) then
                    local s1, s2, s3, s4 = brain:startDodgeShot(v, 0.12, armed.dx, armed.dy)
                    Control.armed, Control.move = nil, "dodge shot"
                    out.sx, out.sy, out.jp, out.jh = s1 * side, s2, s3, s4
                    return said("dodge shot")
                end
                if v.now > armed.untilT then
                    Control.armed = nil
                    out.jp, out.jh = true, true
                    return "Assist: jump"
                end
                out.jp, out.jh = false, false
                return "Assist: dodge shot ready"
            end
            -- a power shot you asked for, waiting for its moment
            if armed then
                if hx < -0.3 or v.ball.x - me.x <= 0 then
                    Control.armed = nil -- you turned away: drop it
                else
                    local s1, s2, s3, s4, s5 = brain:strike(v)
                    if s1 then
                        Control.armed, Control.move = nil, "power shot"
                        out.sx, out.sy, out.jp, out.jh = s1 * side, s2, s3, s4
                        out.b = out.b or (s5 and me.boost > Settings.AirReserve) or false
                        return said("power shot")
                    end
                    if v.now > armed.untilT then
                        -- the moment never came (you slowed down or the ball changed): your jump, late
                        Control.armed = nil
                        out.jp, out.jh = true, true
                        return "Assist: jump"
                    end
                    out.jp, out.jh = false, false
                    return "Assist: power shot ready"
                end
            end
            local ahead = v.ball.x - me.x > 0
            -- power shot: you are driving at a ball you are about to reach
            if Settings.TrickPower and toward and ahead then
                local s1, s2, s3, s4, s5 = brain:strike(v)
                if s1 then
                    Control.move = "power shot"
                    out.sx, out.sy, out.jp, out.jh = s1 * side, s2, s3, s4
                    out.b = out.b or (s5 and me.boost > Settings.AirReserve) or false
                    return said("power shot")
                end
            end
            -- dodge shot: the ball is rolling into your tail and the shot clearly goes their way
            if Settings.TrickDodgeShot and not out.jp and brain:dodgeShot(v, 25) then
                local rvx, rvy = v.ball.vx - me.vx, v.ball.vy - me.vy
                if (v.ball.x - me.x) * rvx + (v.ball.y - me.y) * rvy < 0 then
                    local s1, s2, s3, s4 = brain:startDodgeShot(v, 0.12, hm > 0.3 and hx / hm or nil, hm > 0.3 and hy / hm or nil)
                    Control.move = "dodge shot"
                    out.sx, out.sy, out.jp, out.jh = s1 * side, s2, s3, s4
                    return said("dodge shot")
                end
            end
            -- aerial: you drive at a high ball that the car can meet in the air with the boost it has
            if Settings.TrickAerial and ahead and (hx > 0.3 or out.b) and not out.jp then
                local k, tc, ax, ay, m, _, _, infeasible = Brain.airPlan(brain, v, 17)
                if k and not infeasible and m >= 1 and tc >= 0.5 and tc <= 1.8 and (v.path and v.path.y[k] or 0) >= 14 then
                    local ux, uy = ax / m, ay / m
                    brain:startAerial(v, ux, uy)
                    Control.move = "aerial"
                    out.sx, out.sy, out.jp, out.jh = ux * side, uy, true, true
                    return said("aerial takeoff")
                end
            end
            if out.jp then
                -- dodge shot: the ball is behind your tail and the shot goes their way
                if Settings.TrickDodgeShot and brain:dodgeShot(v) then
                    local s1, s2, s3, s4, s5 = brain:startDodgeShot(v, 0.12, hm > 0.3 and hx / hm or nil, hm > 0.3 and hy / hm or nil)
                    Control.move = "dodge shot"
                    out.sx, out.sy, out.jp, out.jh, out.b = s1 * side, s2, s3, s4, out.b
                    return said("dodge shot")
                end
                -- the ball is coming at the tail but not in reach yet: hold the jump until it is (at most 0.4 s)
                if Settings.TrickDodgeShot and Control.dodgeSoon(v, 0.4) then
                    Control.armed = { kind = "dodge", untilT = v.now + 0.4, dx = hm > 0.3 and hx / hm or nil, dy = hm > 0.3 and hy / hm or nil }
                    out.jp, out.jh = false, false
                    return "Assist: dodge shot ready"
                end
                -- aerial takeoff: a ball above a jump's reach that can be met in the air
                if Settings.TrickAerial and ahead then
                    local k, tc, ax, ay, m, _, _, infeasible = Brain.airPlan(brain, v, 17)
                    local reach = not infeasible or m <= brain.p.aBoost * brain.p.airLoose
                    if k and reach and m >= 1 and tc >= 0.35 and tc <= 2.5 and (v.path and v.path.y[k] or 0) >= 9 then
                        local ux, uy = ax / m, ay / m
                        brain:startAerial(v, ux, uy)
                        Control.move = "aerial"
                        out.sx, out.sy, out.jp, out.jh, out.b = ux * side, uy, true, true, out.b
                        return said("aerial takeoff")
                    end
                end
                -- power shot: you jump while driving at a ball you are about to reach
                if Settings.TrickPower and ahead and hx > -0.3 then
                    local s1, s2, s3, s4, s5 = brain:strike(v)
                    if s1 then
                        Control.move = "power shot"
                        out.sx, out.sy, out.jp, out.jh = s1 * side, s2, s3, s4
                        out.b = out.b or (s5 and me.boost > Settings.AirReserve) or false
                        return said("power shot")
                    end
                    local tHit, _, hitY = brain:contact(v)
                    local lead = brain.p.flipLead
                    if tHit and hitY < 9.5 and tHit <= lead + 0.55 then
                        Control.armed = { untilT = v.now + (tHit - lead) + 0.08 }
                        out.jp, out.jh = false, false
                        return "Assist: power shot ready"
                    end
                end
            end
            return "Assist: ready"
        end
        Control.armed = nil
        local did
        -- air aim, only right after an aerial takeoff you asked for: point at where the ball will be, pulse boost to
        -- the thrust needed (never below the reserve), dodge into the ball when close. Steering against it ends it.
        -- Holding boost in the air with the stick let go or toward the ball also turns the aim on (the nose is pointed
        -- at the meeting point) for as long as you hold it.
        local window = st.aerialUntil and v.now < st.aerialUntil
        if Settings.TrickAerial and not Control.airTouched and (window or out.b) then
            local asx, asy, ajp, _, ab, _, aiming = brain:air(v, true)
            local wx, wy = asx * side, asy
            local sm = hyp(out.sx, out.sy)
            local against = sm > 0.5 and (out.sx * wx + out.sy * wy) / sm < (window and -0.2 or 0.5)
            if not window then
                ajp = false -- the dodge into the ball is only part of an aerial you took off for
            end
            -- steering against the aim for a quarter of a second ends the aerial; a moment of it only pauses it
            st.againstSince = against and (st.againstSince or v.now) or nil
            if window and against and v.now - st.againstSince > 0.25 then
                st.aerialUntil, st.againstSince = nil, nil
            elseif aiming and not against then
                out.sx, out.sy = wx, wy
                -- your boost button always boosts; the aerial adds pulses of its own only above the boost you keep
                if window then
                    out.b = out.b or (ab and me.boost > Settings.AirReserve) or false
                end
                if ajp and me.flip then
                    out.jp = true
                end
                did = "aerial"
            end
        end
        local label = liveTricks(out, snap, v)
        return "Assist: " .. (label or did or "in the air")
    end

    -- Adjusts one tick of input in place. Returns true when it changed anything.
    function Control.apply(out, now)
        local ctl = Game.mod("Controls")
        local snap = Live.snap
        if not (ctl and type(ctl.isActive) == "function" and ctl.isActive() and snap and snap.mine) then
            Control.status = "Waiting for a match"
            Control.brain.st.mode, Control.armed = "none", nil
            return false
        end
        if Live.phase() ~= "Play" then
            Control.status = "Waiting for play"
            Control.brain.st.mode, Control.armed = "none", nil
            return false
        end
        if not Game.soccar() then
            Control.status = "Soccar rules only"
            return false
        end
        local v = Control.view(snap, now)
        if not v then
            return false
        end
        -- one aerial per jump: after the car meets the ball in the air, no more assisted air boost until it lands
        -- a touch is the ball's velocity jumping (more than gravity can do in a tick) with my car right by it
        local me, ball = snap.mine, snap.ball
        local lb = Control.lastBall
        if me.grounded then
            Control.airTouched = false
        elseif lb and lb.t ~= snap.t and hyp(ball.vx - lb.vx, ball.vy - lb.vy) > 6 and hyp(ball.x - me.x, ball.y - me.y) < Game.cfg().BR + 7 then
            Control.airTouched = true
        end
        Control.lastBall = { t = snap.t, vx = ball.vx, vy = ball.vy }
        if Settings.Mode == "Autoplay" then
            Control.status = Control.autoplay(out, snap, v)
        else
            Control.status = Control.assist(out, snap, v)
        end
        return true
    end

    function Control.process(sx, sy, jp, jh, b, r, rr, sf)
        local ctl = Control.ctl
        local active = ctl and type(ctl.isActive) == "function" and ctl.isActive()
        if Ghost.playing and active then
            local f = Ghost.frames[Ghost.i + 1]
            if f then
                Ghost.i += 1
                return f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8]
            end
            Ghost.playing, Ghost.status = false, "Finished"
        end
        local hum = Plays.human or {}
        Plays.human = hum
        hum.sx, hum.sy, hum.jp, hum.jh, hum.b = sx, sy, jp, jh, b
        local out = { sx = sx, sy = sy, jp = jp, jh = jh, b = b, r = r, rr = rr, sf = sf }
        if Settings.Mode == "Off" then
            Control.status = "Off"
            Control.brain.st.mode, Control.armed = "none", nil
        elseif not Control.allowed() then
            Control.status = "Freeplay only (turn on Real matches)"
            Control.brain.st.mode, Control.armed = "none", nil
        else
            Live.read() -- the world has moved on since the frame's read: this very tick
            Control.apply(out, Control.tick / 60)
        end
        if Ghost.recording and active then
            table.insert(Ghost.frames, { out.sx, out.sy, out.jp, out.jh, out.b, out.r, out.rr, out.sf })
        end
        return out.sx, out.sy, out.jp, out.jh, out.b, out.r, out.rr, out.sf
    end
    function Control.hook()
        if Control.hooked then
            return true
        end
        local ctl = Game.mod("Controls")
        if not (ctl and type(ctl.sample) == "function") then
            return false
        end
        local orig = ctl.sample
        ctl.sample = function(...)
            local t = ...
            Control.ticks += 1
            Control.tick = type(t) == "number" and t or Control.ticks
            local sx, sy, jp, jh, b, r, rr, sf = orig(...)
            if not alive() then
                return sx, sy, jp, jh, b, r, rr, sf
            end
            local ok, a1, a2, a3, a4, a5, a6, a7, a8 = pcall(Control.process, sx, sy, jp, jh, b, r, rr, sf)
            if ok then
                return a1, a2, a3, a4, a5, a6, a7, a8
            end
            return sx, sy, jp, jh, b, r, rr, sf
        end
        Control.ctl, Control.orig, Control.hooked = ctl, orig, true
        return true
    end
    function Control.unhook()
        if Control.hooked and Control.ctl then
            pcall(function()
                Control.ctl.sample = Control.orig
            end)
        end
        Control.hooked = false
    end
    -- What needs to run this frame, and the hook once anything needs it.
    function Control.ensure()
        local on = Settings.Mode ~= "Off"
        Forecast.needed = on or Settings.ShowRadar or Settings.ShowBanner or Settings.ShowPlays
        Plays.needed = on and Settings.TrickSave
        if not Control.hooked and (on or Settings.ShowPlays or Ghost.recording or Ghost.playing) then
            Control.hook()
        end
    end
    Cleanups[#Cleanups + 1] = Control.unhook
end

--// Nudge \\--
-- Every jump or side flip online carries a copy of your car's state (CarNet.Client._ownInput, field "sync"). The
-- server adopts it when it is within ActionSync's limits, so it can be a little off in your favour:
--   Reach   the car is placed up to 2.5 studs closer to the ball at the tick you jump or side flip
--   Boost   up to 12 studs/s extra speed toward the ball or their goal on that tick (the moment of an aerial)
--   Aim     the car is turned up to 20 degrees so its wheels (or nose) point at the ball
-- The server also counts what was used: 5 studs and 15 studs/s per 60 ticks. That is tracked here and nothing over
-- it (or over 90% of a per-tick limit) is sent: too much is refused by the server and desyncs you.
local Nudge = { hooked = false, spent = {}, done = setmetatable({}, { __mode = "k" }), status = "Off", count = 0 }
do
    local LIM = { pos = 2.5, vel = 12, ang = 20, budPos = 5, budVel = 15, window = 60 }
    local SAFE = 0.9
    local function wrap(a)
        return (a + math.pi) % (2 * math.pi) - math.pi
    end
    function Nudge.on()
        return Settings.Online and (Settings.NudgeReach or Settings.NudgeBoost or Settings.NudgeAim)
    end
    local function budget(tick)
        local pos, vel, keep = 0, 0, {}
        for _, e in Nudge.spent do
            if tick - e.tick < LIM.window and e.tick <= tick then
                pos, vel = pos + e.pos, vel + e.vel
                keep[#keep + 1] = e
            end
        end
        Nudge.spent = keep
        return LIM.budPos * SAFE - pos, LIM.budVel * SAFE - vel
    end
    function Nudge.apply(client, tick, input)
        local sync = input and input.sync
        if not sync or Nudge.done[input] then
            return
        end
        Nudge.done[input] = true
        local World, snap = Game.mod("World"), Live.snap
        if not (World and snap and snap.mine and client.world and client.slot) then
            return
        end
        if Live.phase() ~= "Play" or not Game.soccar() then
            return
        end
        local _, _, _, _, _, _, car = World.carState(client.world, client.slot)
        local bx, by = World.ballState(client.world)
        if type(car) ~= "table" or type(bx) ~= "number" then
            return
        end
        local dx, dy = bx - sync.x, by - sync.y
        local d = hyp(dx, dy)
        if d < 1e-3 or d > Settings.NudgeRange then
            return
        end
        local ux, uy = dx / d, dy / d
        local freePos, freeVel = budget(tick)
        local usedPos, usedVel, parts = 0, 0, {}
        if Settings.NudgeReach and freePos > 0.05 then
            local m = math.min(Settings.NudgeReachAmt, LIM.pos * SAFE, freePos, d)
            sync.x, sync.y = sync.x + ux * m, sync.y + uy * m
            usedPos = m
            parts[#parts + 1] = ("reach %.1f"):format(m)
        end
        local airborne = not snap.mine.grounded
        if Settings.NudgeBoost and freeVel > 0.2 and (airborne or by - sync.y > 8) and d < 60 then
            local tx, ty = ux, uy
            if Settings.NudgeBoostTo == "Goal" then
                local cfg = Game.cfg()
                local side = snap.mine.team == 1 and 1 or -1
                local gx, gy = side * cfg.W - sync.x, 8 - sync.y
                local gd = hyp(gx, gy)
                if gd > 1e-3 then
                    tx, ty = gx / gd, gy / gd
                end
            end
            local m = math.min(Settings.NudgeBoostAmt, LIM.vel * SAFE, freeVel)
            sync.vx, sync.vy = sync.vx + tx * m, sync.vy + ty * m
            usedVel = m
            parts[#parts + 1] = ("speed %.1f"):format(m)
        end
        if Settings.NudgeAim then
            local mode = Settings.NudgeAimMode
            if mode == "Auto" then
                mode = airborne and "Wheels" or "Nose"
            end
            local target
            if mode == "Wheels" then
                target = math.atan2(ux * car.us, -uy * car.us)
            else
                target = math.atan2(uy * car.fs, ux * car.fs)
            end
            local delta = wrap(target - sync.a)
            local cap = math.rad(math.min(Settings.NudgeAimDeg, LIM.ang * SAFE))
            delta = delta < -cap and -cap or (delta > cap and cap or delta)
            if math.abs(delta) > 1e-3 then
                sync.a = wrap(sync.a + delta)
                parts[#parts + 1] = ("%s %.0f deg"):format(mode:lower(), math.deg(delta))
            end
        end
        if #parts > 0 then
            Nudge.spent[#Nudge.spent + 1] = { tick = tick, pos = usedPos, vel = usedVel }
            Nudge.count += 1
            Nudge.status = ("%d sent. Last: %s"):format(Nudge.count, table.concat(parts, ", "))
        end
    end
    function Nudge.hook()
        if Nudge.hooked then
            return true
        end
        local Client = Game.mod("Client")
        if not (Client and type(Client._ownInput) == "function") then
            return false
        end
        local orig = Client._ownInput
        Client._ownInput = function(self, tick, ...)
            local input = orig(self, tick, ...)
            if alive() and Nudge.on() then
                pcall(Nudge.apply, self, tick, input)
            end
            return input
        end
        Nudge.Client, Nudge.orig, Nudge.hooked = Client, orig, true
        return true
    end
    function Nudge.unhook()
        if Nudge.hooked and Nudge.Client then
            pcall(function()
                Nudge.Client._ownInput = Nudge.orig
            end)
        end
        Nudge.hooked = false
    end
    function Nudge.ensure()
        if Nudge.on() and not Nudge.hooked then
            Nudge.hook()
        end
        if not Nudge.on() then
            Nudge.status = "Off"
        end
    end
    Cleanups[#Cleanups + 1] = Nudge.unhook
end

--// Where the game draws things \\--
-- The models the game renders lag the physics (your car and the ball are drawn between the last two ticks, other
-- players online 0.055 s behind) and team 2 sees the pitch mirrored. Everything here is pinned to those models, so
-- a hitbox sits exactly on the car you see. Without a model (hidden, or not found) the physics position is used.
local Render = { folder = nil, at = -10 }
do
    local function folder()
        local f = Render.folder
        if f and f.Parent then
            return f
        end
        Render.folder = Workspace:FindFirstChild("LocalWorld")
        return Render.folder
    end
    local function rootOf(name)
        local f = folder()
        local m = f and f:FindFirstChild(name)
        local r = m and (m:FindFirstChild("Root") or (m:IsA("BasePart") and m))
        if r and r:IsA("BasePart") and r.Position.Y > -100 then
            return r
        end
        return nil
    end
    -- A car as drawn: render-space centre and the physics angle it is drawn at. The model's root is
    -- (x, y, 0) * Rz(a) * Ry(yaw) * Rx(roll) with yaw 0 or pi for the way the car faces, so the right vector's x and
    -- y are cos(yaw) * (cos a, sin a); of the two angles that fit, the one nearest the physics angle is the one.
    function Render.car(c)
        local r = rootOf("Car" .. c.slot)
        local flip = Live.flip
        if not r then
            return c.x * flip, c.y, 0, c.a, false
        end
        local p, rv = r.Position, r.CFrame.RightVector
        local a = c.a
        local m = hyp(rv.X, rv.Y)
        if m > 0.3 then
            local ar = math.atan2(rv.Y, rv.X)
            if flip == -1 then
                ar = math.pi - ar
            end
            local d = (ar - a + math.pi) % (2 * math.pi) - math.pi
            if math.abs(d) > math.pi / 2 then
                ar += math.pi
                d = (ar - a + math.pi) % (2 * math.pi) - math.pi
            end
            a = a + d
        end
        return p.X, p.Y, p.Z, a, true
    end
    function Render.ball(snap)
        local r = rootOf("Ball")
        if not r then
            return snap.ball.x * Live.flip, snap.ball.y, 0, false
        end
        local p = r.Position
        return p.X, p.Y, p.Z, true
    end

    -- The car's real outline from its physics body: every polygon fixture, in studs, in the body's own frame.
    -- Each edge is tagged roof (its normal along the roof side), wheels (the opposite side) or side.
    local shapes = setmetatable({}, { __mode = "k" })
    function Render.hull(c)
        local body = c.body
        if not body then
            return nil
        end
        local key = body.fixtures or body
        local cached = shapes[key]
        if cached and cached.us == c.us then
            return cached.polys
        end
        local spm = Game.studsPerMetre()
        local polys = {}
        for _, f in body.fixtures or {} do
            local sh = f.shape
            if type(sh) == "table" and sh.kind == "poly" and (sh.n or 0) >= 3 then
                local pts, kinds = {}, {}
                for i = 1, sh.n do
                    pts[i] = { sh.vx[i] * spm, sh.vy[i] * spm }
                    local ny = (sh.ny and sh.ny[i] or 0) * c.us
                    kinds[i] = ny > 0.7 and "roof" or (ny < -0.7 and "wheels" or "side")
                end
                polys[#polys + 1] = { pts = pts, kinds = kinds }
            end
        end
        if #polys == 0 then
            -- no fixture readable: the default box (off-centre, from the game's tuning)
            local k = 1 / 31.579
            local x0, y0, x1, y1 = -85 * k, -25 * k, 85 * k, 35 * k
            local wy, ry = c.us > 0 and y0 or y1, c.us > 0 and y1 or y0
            polys[1] = {
                pts = { { x0, wy }, { x1, wy }, { x1, ry }, { x0, ry } },
                kinds = { "wheels", "side", "roof", "side" },
            }
        end
        shapes[key] = { us = c.us, polys = polys }
        return polys
    end
    function Render.ballRadius(snap)
        local spm = Game.studsPerMetre()
        local body = snap.src and snap.src.world and snap.src.world.ball
        body = body and (body.body or body)
        for _, f in (type(body) == "table" and body.fixtures) or {} do
            local sh = f.shape
            if type(sh) == "table" and sh.kind == "circle" and type(sh.r) == "number" then
                return sh.r * spm
            end
        end
        local w = snap.src and snap.src.world
        return Game.cfg().BR * ((w and w.mut and w.mut.ballScale) or 1)
    end
end

--// Drawing \\--
local Draw = { fps = 60 }
do
    local lines = pool("Line", { Thickness = 2, Visible = false })
    local texts = pool("Text", { Size = 13, Center = true, Outline = true, Visible = false })
    local circles = pool("Circle", { Thickness = 1, NumSides = 32, Filled = false, Visible = false })
    local squares = pool("Square", { Thickness = 1, Filled = true, Visible = false })
    local li, ti, ci, qi = 0, 0, 0, 0
    local WHITE, BLACK = Color3.new(1, 1, 1), Color3.new(0, 0, 0)
    local GREEN, RED, YELLOW = Color3.fromRGB(90, 255, 120), Color3.fromRGB(255, 90, 90), Color3.fromRGB(255, 230, 90)
    local CYAN = Color3.fromRGB(110, 220, 255)

    local function line(a, b, color, thick, alpha)
        li += 1
        local l = lines.get(li)
        if l then
            l.From, l.To, l.Color, l.Thickness, l.Transparency, l.Visible = a, b, color, thick or 1, alpha or 1, true
        end
    end
    local function text(str, pos, color, size, center)
        ti += 1
        local t = texts.get(ti)
        if t then
            t.Text, t.Position, t.Color, t.Size, t.Center, t.Visible = str, pos, color or WHITE, size or 13, center ~= false, true
        end
    end
    local function circle(pos, radius, color, thick, filled)
        ci += 1
        local c = circles.get(ci)
        if c then
            c.Position, c.Radius, c.Color, c.Thickness, c.Filled, c.Visible = pos, radius, color, thick or 1, filled == true, true
        end
    end
    local function rect(pos, size, color, alpha)
        qi += 1
        local q = squares.get(qi)
        if q then
            q.Position, q.Size, q.Color, q.Transparency, q.Visible = pos, size, color, alpha or 1, true
        end
    end
    Draw.text = text

    -- Render space (already mirrored) to the screen.
    local function project(cam, x, y, z)
        local sp, on = cam:WorldToViewportPoint(Vector3.new(x, y, z or 0))
        return Vector2.new(sp.X, sp.Y), on and sp.Z > 0
    end
    -- Physics space to the screen.
    local function toScreen(cam, x, y)
        return project(cam, x * Live.flip, y, 0)
    end
    Draw.toScreen = toScreen

    -- The ball's path. It starts at the ball as drawn and joins the forecast where the forecast is now.
    local function drawPath(cam, snap)
        local path = Forecast.path
        if not (Settings.ShowPath and path) then
            return
        end
        local elapsed = Forecast.now(snap) - Forecast.clock
        local bx, by, bz = Render.ball(snap)
        local prev = project(cam, bx, by, bz)
        local n, horizon = 0, Q().horizon
        for _, p in path.points do
            if p.t >= elapsed and n < 90 then
                local s, on = toScreen(cam, p.x, p.y)
                if on then
                    n += 1
                    local fade = 1 - math.clamp((p.t - elapsed) / horizon, 0, 1) * 0.6
                    line(prev, s, Settings.PathColor, 2, fade)
                end
                prev = s
            end
        end
        for _, b in path.bounces do
            if b.t >= elapsed then
                local s, on = toScreen(cam, b.x, b.y)
                if on then
                    circle(s, 3, Settings.PathColor, 2)
                    text(("%.1f"):format(b.t - elapsed), s + Vector2.new(0, -13), Settings.PathColor, 11)
                end
            end
        end
        local g = path.goal
        if g then
            local s, on = toScreen(cam, g.x, g.y)
            if on then
                text(("GOAL %.1fs"):format(math.max(0, g.t - elapsed)), s + Vector2.new(0, -18), g.team == snap.team and GREEN or RED, 15)
            end
        end
    end

    -- The true hitbox: the car's own collision shape where the game draws the car. Wheels side green (a ball touch
    -- there is a reset), roof red, the rest in the team colour. ShowWheels alone draws just my car's wheels and roof.
    local function hull(cam, c, full)
        local rx, ry, rz, a = Render.car(c)
        local polys = Render.hull(c)
        if not polys then
            return
        end
        local ca, sa, flip = math.cos(a), math.sin(a), Live.flip
        local team = Live.teamColor(c.team)
        for _, poly in polys do
            local pts, kinds = poly.pts, poly.kinds
            local n = #pts
            local scr = table.create(n)
            local ok = true
            for i = 1, n do
                local lx, ly = pts[i][1], pts[i][2]
                local s, on = project(cam, rx + flip * (lx * ca - ly * sa), ry + lx * sa + ly * ca, rz)
                scr[i] = s
                ok = ok and on
            end
            if ok then
                for i = 1, n do
                    local kind = kinds[i]
                    if full or kind ~= "side" then
                        local color = kind == "roof" and RED or (kind == "wheels" and GREEN or team)
                        line(scr[i], scr[i % n + 1], color, kind == "side" and 1 or 3, 0.95)
                    end
                end
            end
        end
    end
    local function ballHull(cam, snap)
        local bx, by, bz = Render.ball(snap)
        local s, on = project(cam, bx, by, bz)
        if not on then
            return
        end
        local r = Render.ballRadius(snap)
        local e = project(cam, bx + r, by, bz)
        circle(s, math.max((e - s).Magnitude, 2), WHITE, 2)
    end

    local function label(cam, snap, c, eta)
        local rx, ry, rz = Render.car(c)
        local s, on = project(cam, rx, ry + 7, rz)
        if not on then
            return
        end
        local color = Live.teamColor(c.team)
        local bits = { c.name }
        bits[#bits + 1] = c.grounded and "" or (c.flip and "FLIP" or "no flip")
        local aw = Aware.bySlot and Aware.bySlot[c.slot]
        if aw then
            bits[#bits + 1] = Aware.tag(aw)
        end
        if eta and eta < 5 then
            bits[#bits + 1] = ("ball %.1fs"):format(eta)
        end
        text(table.concat(bits, "  "), s, color, 12)
        local w = 44
        local k = math.clamp(c.boost / snap.fuel, 0, 1)
        line(s + Vector2.new(-w / 2, 10), s + Vector2.new(w / 2, 10), BLACK, 4, 0.6)
        line(s + Vector2.new(-w / 2, 10), s + Vector2.new(-w / 2 + w * k, 10), color, 3, 1)
    end

    -- A mini pitch, always with my team attacking to the right.
    local function radar(snap, vp)
        local cfg = Game.cfg()
        local w = IsTouch and 170 or 220
        local h = math.floor(w * cfg.H / (2 * cfg.W) + 0.5)
        local x0, y0 = vp.X - w - 10, 44
        local me = snap.mine
        local side = me and (me.team == 1 and 1 or -1) or 1
        local function map(x, y)
            return Vector2.new(x0 + (x * side + cfg.W) / (2 * cfg.W) * w, y0 + h - math.clamp(y / cfg.H, 0, 1) * h)
        end
        rect(Vector2.new(x0, y0), Vector2.new(w, h), BLACK, 0.45)
        local gh = math.clamp(cfg.GT / cfg.H, 0, 1) * h
        rect(Vector2.new(x0, y0 + h - gh), Vector2.new(4, gh), GREEN, 0.6)
        rect(Vector2.new(x0 + w - 4, y0 + h - gh), Vector2.new(4, gh), RED, 0.6)
        local path = Forecast.path
        if path then
            local elapsed = Forecast.now(snap) - Forecast.clock
            local prev = map(snap.ball.x, snap.ball.y)
            local n = 0
            for _, p in path.points do
                if p.t >= elapsed and n < 60 then
                    n += 1
                    local nxt = map(p.x, p.y)
                    line(prev, nxt, Settings.PathColor, 1, 0.85)
                    prev = nxt
                end
            end
        end
        for _, c in snap.cars do
            local color = Live.teamColor(c.team)
            local at = map(c.x, c.y)
            local fx, fy = math.cos(c.a) * c.fs * side, math.sin(c.a) * c.fs
            line(at, at + Vector2.new(fx * 8, -fy * 8), color, 2, 1)
            rect(at - Vector2.new(3, 3), Vector2.new(6, 6), color, 1)
            if c.mine then
                circle(at, 7, WHITE, 1)
            end
        end
        circle(map(snap.ball.x, snap.ball.y), 4, WHITE, 2)
    end

    -- Arrows at the screen's edge toward cars and the ball out of view.
    local function arrows(cam, snap, vp)
        local function mark(x, y, z, str, color)
            local sp = cam:WorldToViewportPoint(Vector3.new(x, y, z))
            if sp.Z > 0 and sp.X >= 0 and sp.Y >= 0 and sp.X <= vp.X and sp.Y <= vp.Y then
                return
            end
            local cx, cy = vp.X / 2, vp.Y / 2
            local dx, dy = sp.X - cx, sp.Y - cy
            if sp.Z < 0 then
                dx, dy = -dx, -dy
            end
            if dx == 0 and dy == 0 then
                dx = 1
            end
            local k = math.min((cx - 34) / math.max(math.abs(dx), 1e-3), (cy - 34) / math.max(math.abs(dy), 1e-3))
            local at = Vector2.new(cx + dx * k, cy + dy * k)
            local m = hyp(dx, dy)
            line(at - Vector2.new(dx / m * 16, dy / m * 16), at, color, 3, 0.9)
            rect(at - Vector2.new(4, 4), Vector2.new(8, 8), color, 1)
            text(str, at - Vector2.new(dx / m * 26, dy / m * 26), color, 12)
        end
        for _, c in snap.cars do
            if not c.mine and (Settings.ShowTeammates or c.team ~= snap.team) then
                local rx, ry, rz = Render.car(c)
                mark(rx, ry, rz, c.name, Live.teamColor(c.team))
            end
        end
        local bx, by, bz = Render.ball(snap)
        mark(bx, by, bz, "BALL", Settings.PathColor)
    end

    -- What the play simulator found: the path my car would take for the best play, and a short list.
    local function plays(cam, snap, vp, y)
        local r = Plays.fresh(2)
        if not (r and snap.mine) then
            return y
        end
        local best = r.best
        if best and best.trace then
            local rx, ry, rz = Render.car(snap.mine)
            local prev, prevOn = project(cam, rx, ry, rz)
            for _, pt in best.trace do
                local sp, on = toScreen(cam, pt[1], pt[2])
                if on and prevOn then
                    line(prev, sp, best.touch and GREEN or RED, 2, 0.9)
                end
                prev, prevOn = sp, on
            end
        end
        for i, e in r.list do
            if i > 4 then
                break
            end
            local str
            if e.touch then
                local how = e.how and Plays.HOW_BONUS[e.how] and (", " .. Plays.HOW[e.how]) or ""
                local goal = e.goal == "me" and ", GOAL" or (e.goal == "foe" and ", OWN GOAL" or "")
                str = ("%s: hits in %.2fs%s%s"):format(e.label, e.touch, how, goal)
            else
                str = ("%s: %s"):format(e.label, e.beaten and "beaten to it" or "misses")
            end
            text((i == 1 and "> " or "  ") .. str, Vector2.new(vp.X / 2, y), e.touch and (i == 1 and GREEN or WHITE) or Color3.fromRGB(190, 120, 120), i == 1 and 14 or 12)
            y += i == 1 and 17 or 14
        end
        return y
    end

    local function netLine()
        local nb = Game.mod("NetBridge")
        local c = nb and nb.client
        local bits = { ("FPS %d"):format(math.floor(Draw.fps + 0.5)) }
        if Live.snap and Live.snap.mode == "online" and c and type(c.rtt) == "number" then
            table.insert(bits, 1, ("PING %d"):format(math.floor(c.rtt * 1000 + 0.5)))
        end
        return table.concat(bits, "   ")
    end

    function Draw.step(cam, snap)
        li, ti, ci, qi = 0, 0, 0, 0
        local vp = cam.ViewportSize
        if snap then
            drawPath(cam, snap)
            local bestMine, bestOpp
            for _, c in snap.cars do
                local aw = Aware.bySlot and Aware.bySlot[c.slot]
                local eta = aw and aw.eta or Intercept.first(c, snap)
                if c.mine then
                    bestMine = eta
                elseif c.team ~= snap.team and (not bestOpp or eta < bestOpp) then
                    bestOpp = eta
                end
                local shown = c.mine or Settings.ShowTeammates or c.team ~= snap.team
                if Settings.ShowHitboxes and shown then
                    hull(cam, c, true)
                elseif Settings.ShowWheels and c.mine then
                    hull(cam, c, false)
                end
                if Settings.ShowLabels and not c.mine and shown then
                    label(cam, snap, c, eta)
                end
            end
            if Settings.ShowHitboxes then
                ballHull(cam, snap)
            end
            local y = 92
            if Settings.ShowBanner then
                local g = Forecast.goal
                if g then
                    local left = math.max(0, g.t - (Forecast.now(snap) - Forecast.clock))
                    if g.team == snap.team then
                        text(("GOAL IN %.1fs"):format(left), Vector2.new(vp.X / 2, y), GREEN, 22)
                    else
                        text(("SAVE! %.1fs"):format(left), Vector2.new(vp.X / 2, y), RED, 22)
                    end
                    y += 26
                end
                if bestMine then
                    local msg, color
                    if bestOpp then
                        local d = bestOpp - bestMine
                        msg = d >= 0 and ("BALL: you by %.1fs"):format(d) or ("BALL: them by %.1fs"):format(-d)
                        color = d >= 0 and GREEN or YELLOW
                    else
                        msg, color = ("BALL: you in %.1fs"):format(bestMine), WHITE
                    end
                    if Intercept.lastMan(snap) then
                        msg ..= "   LAST BACK"
                    end
                    if Aware.openNet then
                        msg ..= "   OPEN NET"
                    end
                    text(msg, Vector2.new(vp.X / 2, y), color, 14)
                    y += 18
                end
                local dg = Aware.danger
                if dg and g and g.team ~= snap.team then
                    local who = dg.mine and "you can save it" or (dg.saver and ("%s can save it"):format(dg.saver.car.name) or "nobody can save it")
                    text(who, Vector2.new(vp.X / 2, y), dg.saver and YELLOW or RED, 13)
                    y += 16
                end
            end
            if Settings.ShowPlays then
                y = plays(cam, snap, vp, y + 4)
            end
            if Settings.ShowRadar and snap.mine then
                radar(snap, vp)
            end
            if Settings.ShowArrows then
                arrows(cam, snap, vp)
            end
            local by = vp.Y - (IsTouch and 150 or 70)
            if Settings.ShowSpeed and snap.mine then
                local me = snap.mine
                text(("%d km/h"):format(math.floor(me.speed * KMH + 0.5)), Vector2.new(vp.X / 2, by), WHITE, 18)
                local state = me.grounded and "on the ground" or (me.flip and "flip ready" or "no flip")
                text(("ball %d km/h   %s"):format(math.floor(hyp(snap.ball.vx, snap.ball.vy) * KMH + 0.5), state), Vector2.new(vp.X / 2, by + 20), YELLOW, 12)
            end
            if Settings.Mode ~= "Off" and Tricks.note and os.clock() - Tricks.noteAt < 1.2 then
                text(Tricks.note:upper(), Vector2.new(vp.X / 2, by - 26), CYAN, 16)
            end
        end
        if Settings.ShowNet then
            text(netLine(), Vector2.new(vp.X - 120, 24), WHITE, 12)
        end
        lines.hideFrom(li + 1)
        texts.hideFrom(ti + 1)
        circles.hideFrom(ci + 1)
        squares.hideFrom(qi + 1)
    end
    function Draw.clear()
        lines.hideFrom(1)
        texts.hideFrom(1)
        circles.hideFrom(1)
        squares.hideFrom(1)
    end
end

--// Practice (freeplay only) \\--
-- Freeplay is a local simulation with only your car in it, so nothing here can touch a real match. The game's own
-- LocalPlay has what a trainer needs: placeShot (its drills use it), reset, the world to save and load, and update()
-- to slow down or step.
local Trainer = { last = nil, scale = 1, states = {}, status = "Start freeplay to use these" }
do
    function Trainer.lp()
        local cs, nb = Game.mod("ClientState"), Game.mod("NetBridge")
        local lp = nb and nb.localPlay
        if cs and cs.localSim == true and lp and lp.world then
            return lp
        end
        return nil
    end
    -- Each drill: where the car and the ball start. angle turns the car (radians, nose up is +), face is which way
    -- it looks.
    local DRILLS = {
        ["Roll to goal"] = function(cfg)
            return { car = { x = -30, y = 1.6, boost = 33 }, ball = { x = -5, y = cfg.BR, vx = 8, vy = 0 } }
        end,
        ["High ball (aerial)"] = function()
            return { car = { x = -20, y = 1.6, boost = 60 }, ball = { x = 0, y = 40, vx = 5, vy = -2 } }
        end,
        ["Shot on goal"] = function()
            return { car = { x = -10, y = 1.6, boost = 40 }, ball = { x = 30, y = 12, vx = 40, vy = 8 } }
        end,
        ["Save"] = function(cfg)
            return { car = { x = -cfg.W + 22, y = 1.6, boost = 50 }, ball = { x = -35, y = 15, vx = -45, vy = 6 } }
        end,
        ["Backboard"] = function()
            return { car = { x = 10, y = 1.6, boost = 60 }, ball = { x = 50, y = 10, vx = 35, vy = 15 } }
        end,
        -- facing your own goal with the ball rolling up behind: a dodge (any way) shoots it
        ["Dodge shot"] = function(cfg)
            return { car = { x = 0, y = 1.6, boost = 50 }, ball = { x = 35, y = cfg.BR, vx = -30, vy = 0 }, face = -1 }
        end,
        -- in the air under a falling ball, roof up: Wheels reset turns the wheels to it
        ["Wheels reset"] = function()
            return { car = { x = -12, y = 22, boost = 40 }, ball = { x = -11, y = 40, vx = 0, vy = -6 } }
        end,
        -- nose up with the wheels to the ball: let go of the stick and jump
        ["Wheels pop"] = function()
            return { car = { x = -12, y = 16, boost = 40, angle = math.pi / 2 }, ball = { x = -4.5, y = 17, vx = -2, vy = 2 } }
        end,
        -- just above the ball: jump with the stick let go
        ["Slam"] = function()
            return { car = { x = 0, y = 27, boost = 40 }, ball = { x = 0, y = 20, vx = 0, vy = 0 } }
        end,
    }
    Trainer.NAMES = { "Roll to goal", "High ball (aerial)", "Shot on goal", "Save", "Backboard", "Dodge shot", "Wheels reset", "Wheels pop", "Slam" }
    function Trainer.shot()
        local make = DRILLS[Settings.TrainerPreset] or DRILLS["Roll to goal"]
        local p = make(Game.cfg())
        return {
            car = { x = p.car.x, y = p.car.y, angle = p.car.angle or 0, fs = p.face or 1, boost = p.car.boost, vx = 0, vy = 0, infinite = Settings.TrainerInfinite },
            ball = { x = p.ball.x, y = p.ball.y, vx = p.ball.vx, vy = p.ball.vy, spin = 0, g = 1, hold = false },
        }
    end
    local function need()
        local lp = Trainer.lp()
        if not lp then
            notify("Start freeplay first", 3)
        end
        return lp
    end
    function Trainer.place(shot)
        local lp = need()
        if not lp then
            return false
        end
        shot = shot or Trainer.shot()
        Trainer.last = shot
        lp:placeShot(shot, nil)
        Trainer.status = Settings.TrainerPreset .. " placed"
        return true
    end
    function Trainer.kickoff()
        local lp = need()
        if not lp then
            return false
        end
        Trainer.last = nil
        lp:clearShot()
        lp:reset()
        Trainer.status = "Back to kickoff"
        return true
    end
    -- Slow motion and pause go through LocalPlay.update: the instance's own update scales the time it is handed.
    function Trainer.hookUpdate(lp)
        if Trainer.hooked == lp then
            return true
        end
        Trainer.unhook()
        local meta = getmetatable(lp)
        local index = meta and meta.__index
        local orig = type(index) == "table" and index.update or nil
        if type(orig) ~= "function" then
            return false
        end
        lp.update = function(self, dt)
            return orig(self, dt * Trainer.scale)
        end
        Trainer.hooked, Trainer.orig = lp, orig
        return true
    end
    function Trainer.unhook()
        if Trainer.hooked then
            pcall(function()
                Trainer.hooked.update = nil
            end)
        end
        Trainer.hooked, Trainer.orig = nil, nil
    end
    function Trainer.step()
        local lp = Trainer.lp()
        if lp and (Settings.SlowMo ~= 1 or Trainer.paused) then
            if Trainer.hookUpdate(lp) then
                Trainer.scale = Trainer.paused and 0 or Settings.SlowMo
            end
        elseif Trainer.hooked then
            Trainer.scale = 1
            Trainer.unhook()
        end
    end
    function Trainer.save()
        local lp, World = need(), Game.mod("World")
        if not lp then
            return false
        end
        local ok, state = pcall(World.serialize, lp.world)
        if ok then
            Trainer.states[1] = state
            notify("Saved", 2)
        end
        return ok
    end
    function Trainer.load()
        local lp, World = need(), Game.mod("World")
        if not lp then
            return false
        end
        if not Trainer.states[1] then
            notify("Save first", 2)
            return false
        end
        local ok = pcall(World.deserialize, lp.world, Trainer.states[1])
        if ok then
            lp.phase = "Play"
        end
        return ok
    end
    Cleanups[#Cleanups + 1] = Trainer.unhook

    -- Ghost: record your inputs from the drill (or a kickoff) and play them back. The physics is deterministic, so
    -- the same inputs from the same start give the same run.
    function Ghost.start(withShot)
        if not need() then
            return false
        end
        Ghost.frames, Ghost.i, Ghost.playing = {}, 0, false
        if withShot then
            Trainer.place()
        else
            Trainer.kickoff()
        end
        Ghost.shot = Trainer.last
        Ghost.recording, Ghost.status = true, "Recording..."
        Control.ensure()
        return true
    end
    function Ghost.stop()
        if Ghost.recording then
            Ghost.recording = false
            Ghost.status = ("Recorded %.1fs"):format(#Ghost.frames / 60)
        end
    end
    function Ghost.play()
        local lp = need()
        if not lp then
            return false
        end
        if #Ghost.frames == 0 then
            notify("Record something first", 3)
            return false
        end
        Ghost.recording = false
        if Ghost.shot then
            lp:placeShot(Ghost.shot, nil)
        else
            lp:clearShot()
            lp:reset()
        end
        Ghost.i, Ghost.playing, Ghost.status = 0, true, "Playing..."
        Control.ensure()
        return true
    end
end

--// Between matches \\--
-- The calls the game's own menu buttons make, with the arguments the game itself used.
local Auto = { last = nil, status = "Off", hooked = false, claimedAt = {}, lastClaim = -10, lastSpin = -10, requeues = 0 }
do
    local FILE = "Ui3/SidestrikeQueue.json"
    local function copy(t)
        if type(t) ~= "table" then
            return t
        end
        local out = {}
        for k, v in t do
            out[k] = copy(v)
        end
        return out
    end
    local function persist()
        if typeof(writefile) ~= "function" or not Auto.last then
            return
        end
        pcall(function()
            if typeof(makefolder) == "function" then
                pcall(makefolder, "Ui3")
            end
            writefile(FILE, HttpService:JSONEncode(Auto.last))
        end)
    end
    local function load()
        if typeof(isfile) ~= "function" or typeof(readfile) ~= "function" then
            return
        end
        pcall(function()
            if isfile(FILE) then
                local data = HttpService:JSONDecode(readfile(FILE))
                if type(data) == "table" and type(data.kind) == "string" and type(data.payload) == "table" then
                    Auto.last = data
                end
            end
        end)
    end
    function Auto.send(name, payload)
        local cs = Game.mod("ClientState")
        local fn = Auto.orig or (cs and cs.act)
        if fn then
            return pcall(fn, name, payload)
        end
        return false
    end
    -- Every menu action goes through ClientState.act; this only watches queue calls go by.
    function Auto.hook()
        local cs = Game.mod("ClientState")
        if Auto.hooked or not (cs and type(cs.act) == "function") then
            return
        end
        local orig = cs.act
        cs.act = function(name, payload, ...)
            if alive() then
                if (name == "playPublic" or name == "playRanked") and type(payload) == "table" then
                    Auto.last = { kind = name, payload = copy(payload), at = os.time(), started = false, cancelled = false }
                    pcall(persist)
                elseif name == "cancelQueue" and Auto.last then
                    Auto.last.cancelled = true
                    pcall(persist)
                end
            end
            return orig(name, payload, ...)
        end
        Auto.orig, Auto.cs, Auto.hooked = orig, cs, true
        Auto.sess = cs.on and cs.on("session", function(new)
            if not alive() then
                return
            end
            if new then
                Auto.inSession, Auto.sessionEndAt = true, nil
                if Auto.last and new.kind ~= "freeplay" and not new.tutorial then
                    Auto.last.started = true
                    pcall(persist)
                end
            elseif Auto.inSession then
                Auto.inSession, Auto.sessionEndAt = false, os.clock()
            end
        end)
    end
    function Auto.start()
        load()
        Auto.hook()
        local cs = Game.mod("ClientState")
        local l = Auto.last
        if l and l.started and not l.cancelled and os.time() - (l.at or 0) < 3600 and cs and cs.session == nil then
            Auto.sessionEndAt = os.clock()
            l.started = false
            persist()
        end
    end
    function Auto.unhook()
        if Auto.hooked and Auto.cs then
            pcall(function()
                Auto.cs.act = Auto.orig
            end)
        end
        if Auto.sess then
            pcall(Auto.sess)
        end
        Auto.hooked, Auto.sess = false, nil
    end
    Cleanups[#Cleanups + 1] = Auto.unhook

    local lastRun = -1
    function Auto.step()
        local now = os.clock()
        if now - lastRun < 0.25 then
            return
        end
        lastRun = now
        local cs = Game.mod("ClientState")
        if not cs then
            return
        end
        local parts = {}
        if Settings.AutoSkipReplay then
            if cs.replaying and not Auto.skipped then
                Auto.skipped = true
                Auto.send("skipReplay")
                parts[#parts + 1] = "skipped a replay"
            elseif not cs.replaying then
                Auto.skipped = false
            end
        end
        if Settings.AutoRematch then
            local res = cs.results
            if res and res.kind == "private" and res.canRematch and not Auto.rematched then
                Auto.rematched = true
                Auto.send("rematch")
                parts[#parts + 1] = "asked for a rematch"
            elseif not res then
                Auto.rematched = false
            end
        end
        if Settings.AutoRequeue and Auto.sessionEndAt and now - Auto.sessionEndAt >= Settings.RequeueDelay then
            local leader = type(cs.isPartyLeader) ~= "function" or cs.isPartyLeader()
            if cs.session == nil and cs.queue == nil and leader and Auto.last and not Auto.last.cancelled then
                Auto.send(Auto.last.kind, copy(Auto.last.payload))
                Auto.requeues += 1
                parts[#parts + 1] = "queued again"
            end
            Auto.sessionEndAt = nil
        elseif Settings.AutoRequeue and Auto.sessionEndAt then
            parts[#parts + 1] = ("queueing in %ds"):format(math.ceil(Settings.RequeueDelay - (now - Auto.sessionEndAt)))
        end
        local profile = cs.profile
        if Settings.AutoQuests and type(profile) == "table" and type(profile.challenges) == "table" and now - Auto.lastClaim > 1.5 then
            for _, kind in { "daily", "weekly" } do
                local group = profile.challenges[kind]
                for i, q in ipairs(type(group) == "table" and group.list or {}) do
                    local key = kind .. i
                    if q.done and not q.claimed and not q.locked and now - (Auto.claimedAt[key] or -100) > 30 then
                        Auto.claimedAt[key], Auto.lastClaim = now, now
                        Auto.send("questClaim", { kind = kind, index = i })
                        parts[#parts + 1] = ("claimed %s quest %d"):format(kind, i)
                        break
                    end
                end
                if now == Auto.lastClaim then
                    break
                end
            end
        end
        local wheel = type(profile) == "table" and profile.wheel
        if Settings.AutoWheel and type(wheel) == "table" and wheel.running and wheel.free and now - Auto.lastSpin > 12 then
            Auto.lastSpin = now
            Auto.send("wheelSpin")
            parts[#parts + 1] = "spun the free wheel"
        end
        local any = Settings.AutoSkipReplay or Settings.AutoRematch or Settings.AutoRequeue or Settings.AutoQuests or Settings.AutoWheel
        Auto.status = #parts > 0 and table.concat(parts, ", ") or (any and "Watching" or "Off")
    end
end

--// View \\--
local Visuals = { base = nil, lastSet = nil }
do
    -- FOV: added on top of whatever the game set this frame, only while a match is on screen.
    function Visuals.fov(cam, snap)
        if Settings.FovOffset == 0 or not snap then
            Visuals.base, Visuals.lastSet = nil, nil
            return
        end
        local fov = cam.FieldOfView
        if Visuals.lastSet and math.abs(fov - Visuals.lastSet) < 1e-4 and Visuals.base then
            fov = Visuals.base
        else
            Visuals.base = fov
        end
        local set = math.clamp(Visuals.base + Settings.FovOffset, 1, 120)
        cam.FieldOfView = set
        Visuals.lastSet = set
    end
    -- The game's own effect switches, flipped directly so your saved settings are left alone.
    function Visuals.fx()
        local vfx, cs = Game.mod("Vfx"), Game.mod("ClientState")
        if not (vfx and cs) then
            return
        end
        local low = Settings.LowEffects or (cs.settings and cs.settings.lowEffects == true)
        local calm = Settings.CalmCamera or (cs.settings and cs.settings.reducedShake == true)
        if type(vfx.setLow) == "function" and Visuals.low ~= low then
            Visuals.low = low
            pcall(vfx.setLow, low)
        end
        if Visuals.calm ~= calm then
            Visuals.calm = calm
            pcall(function()
                vfx.calm = calm
            end)
        end
    end
    function Visuals.restore()
        Settings.LowEffects, Settings.CalmCamera = false, false
        pcall(Visuals.fx)
    end
    Cleanups[#Cleanups + 1] = Visuals.restore
end

-- Roblox's own 20 minute idle kick (the game's AFK takeover is left alone).
bind(LocalPlayer.Idled, function()
    if Settings.AntiAfk and alive() then
        pcall(function()
            local vu = game:GetService("VirtualUser")
            vu:CaptureController()
            vu:ClickButton2(Vector2.new())
        end)
    end
end)

--// Main loop \\--
local Reported = {}
local function guard(name, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok and not Reported[name] then
        Reported[name] = true
        warn(("[Sidestrike] %s: %s"):format(name, tostring(err)))
    end
end
local function frame(dt)
    if not alive() then
        return
    end
    local cam = Workspace.CurrentCamera
    if not cam then
        return
    end
    Draw.fps = Draw.fps + (1 / math.max(dt, 1e-3) - Draw.fps) * 0.05
    guard("frame", Frame.start, dt)
    local ok, snap = pcall(Live.read)
    snap = ok and snap or nil
    if not snap then
        Forecast.reset()
        Plays.reset()
    end
    guard("control", Control.ensure)
    guard("nudge", Nudge.ensure)
    guard("forecast", Forecast.step, snap)
    guard("aware", Aware.step, snap)
    guard("plays", Plays.step, snap)
    guard("draw", Draw.step, cam, snap)
    guard("view", Visuals.fov, cam, snap)
    guard("effects", Visuals.fx)
    guard("practice", Trainer.step)
end
-- The game steps its match inside its camera render step (NetBridge.step, priority Camera + 1). Running right after
-- it, in the same frame, means every forecast, assist and drawing uses the physics state that is about to be shown,
-- not the one from the frame before.
do
    local name = "SidestrikeHelper" .. tostring(math.random(1e6))
    local ok = pcall(function()
        RunService:BindToRenderStep(name, Enum.RenderPriority.Camera.Value + 2, frame)
    end)
    if ok then
        Cleanups[#Cleanups + 1] = function()
            pcall(function()
                RunService:UnbindFromRenderStep(name)
            end)
        end
    else
        bind(RunService.RenderStepped, frame)
    end
end
bind(RunService.Heartbeat, function()
    if alive() then
        guard("auto", Auto.step)
    end
end)
guard("auto start", Auto.start)

local function inspect()
    local out = {}
    local found = {}
    for _, key in { "ClientState", "Controls", "NetBridge", "Vfx", "World", "Modes" } do
        found[#found + 1] = key .. "=" .. (Game.mod(key) and "yes" or "NO")
    end
    out[#out + 1] = "== Modules: " .. table.concat(found, " ")
    local snap = Live.snap
    if not snap then
        out[#out + 1] = "== No match right now (join one or start freeplay)"
    else
        out[#out + 1] = ("== %s, slot %s, team %s, phase %s, view flip %d"):format(snap.mode, tostring(snap.slot), tostring(snap.team), tostring(Live.phase()), Live.flip)
        out[#out + 1] = ("== Ball (%.1f, %.1f) v (%.1f, %.1f)"):format(snap.ball.x, snap.ball.y, snap.ball.vx, snap.ball.vy)
        for _, c in snap.cars do
            local rx, ry, _, _, model = Render.car(c)
            out[#out + 1] = ("   slot %d %s team %d at (%.1f, %.1f) drawn at (%.1f, %.1f)%s boost %.0f%s"):format(c.slot, c.name, c.team, c.x, c.y, rx, ry, model and "" or " (no model)", c.boost, c.mine and " (me)" or "")
        end
    end
    out[#out + 1] = "== Forecast: " .. Forecast.status .. " | Plays: " .. Plays.status .. " | " .. Frame.status
    out[#out + 1] = ("== Input hook %s, menu hook %s, %s"):format(tostring(Control.hooked), tostring(Auto.hooked), Control.status)
    return table.concat(out, "\n")
end

--// Menu \\--
local Window = Library:CreateWindow({
    Title = "SIDESTRIKE SOCCER",
    Footer = "dookie hub · Ui3 · v2",
    Icon = "goal",
    Size = IsTouch and UDim2.fromOffset(500, 330) or UDim2.fromOffset(600, 480),
    ConfigFolder = "Ui3/SidestrikeSoccer2",
})
local function toggle(box, key, text, tip)
    return box:AddToggle(key, {
        Text = text, Default = Settings[key], Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
        end,
    })
end
local function slider(box, key, text, min, max, rounding, suffix, tip)
    return box:AddSlider(key, {
        Text = text, Default = Settings[key], Min = min, Max = max, Rounding = rounding, Suffix = suffix, Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
        end,
    })
end
local function dropdown(box, key, text, values, tip)
    return box:AddDropdown(key, {
        Text = text, Values = values, Default = Settings[key], Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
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
local function button(box, text, fn, tip)
    box:AddButton({ Text = text, Func = function()
        local ok, err = pcall(fn)
        if not ok then
            notify(tostring(err), 4)
        end
    end, Tooltip = tip })
end

do
    local Tab = Window:AddTab("Play", "gamepad-2", "Assist or autoplay")
    local M = Tab:AddLeftGroupbox("Mode", "wand")
    dropdown(M, "Mode", "Mode", { "Off", "Assist", "Autoplay" }, "Assist: you drive, it does the moves when what you are doing leads there (power shots, aerials, dodge shots, kickoff flips, resets). It never takes the stick while you steer elsewhere or turns your boost off, and steering against a move cancels it. Autoplay: it plays the car for you. Soccar only")
    toggle(M, "Online", "Real matches too", "Off keeps it to freeplay")
    status(M, function()
        return Control.status
    end)
    dropdown(M, "Quality", "Quality", { "Light", "Auto", "Max" }, "How much simulation it may run each frame. Auto grows while your frames keep up and backs off the moment one runs long. Light for weak phones, Max for a PC")
    status(M, function()
        return Frame.status
    end)
    local G = Tab:AddRightGroupbox("Ground tricks", "car")
    toggle(G, "TrickKickoff", "Speed-flip kickoff", "Drive or boost at the ball on a kickoff: boost, then an early diagonal flip that gets there first")
    toggle(G, "TrickPower", "Power shot", "Driving at the ball: flips into it at the moment the game rates it a power shot, boosting through the flip above Keep air boost. A jump pressed up to half a second early is held for that moment")
    toggle(G, "TrickDodgeShot", "Dodge shot", "Ball rolling into your tail: a dodge fires it toward their goal (only when the shot clearly goes their way). A jump pressed a little early waits for it")
    toggle(G, "TrickSave", "Auto save", "A goal against is coming and you are the one who can stop it: it plays the save the simulator found")
    local A = Tab:AddRightGroupbox("Air tricks", "plane")
    toggle(A, "TrickAerial", "Aerial", "Driving at a high ball the car can reach (or tap jump under it): it takes off, aims, boosts and flips into the ball (2 s at most, never below Keep air boost). Holding boost in the air also aims. Steer away to cancel")
    toggle(A, "TrickWheels", "Wheels reset", "Your roof is about to hit the ball and a reset would give you something (a flip or boost): a free side flip turns the wheels to it")
    toggle(A, "TrickWheelsTurn", "Turn for the reset", "Also turns the car side-on in the last moment so more touches become resets, only while your stick is let go or already turning that way")
    toggle(A, "TrickPop", "Wheels pop", "Wheels on the ball: a jump fires it off them about 2.4x harder than a touch")
    toggle(A, "TrickSlam", "Slam", "On top of the ball, press jump: the stick is let go for that tick so it slams the ball down")
    slider(A, "AirReserve", "Keep air boost", 0, 60, 0, "", "The aerial never spends air boost below this. Your own boost button is never limited")
    local N = Tab:AddLeftGroupbox("Nudge", "move")
    toggle(N, "NudgeReach", "Reach", "On a jump or side flip the car is placed closer to the ball, which turns a near miss into a touch or a reset. Online only")
    slider(N, "NudgeReachAmt", "Reach", 0.5, 2.5, 1, " studs", "How far toward the ball. The server allows 2.5 and 5 per second in all; the script keeps 10% under")
    toggle(N, "NudgeBoost", "Speed", "On a jump or side flip in the air (or under a high ball) the car gets extra speed, instead of burning boost")
    slider(N, "NudgeBoostAmt", "Speed", 1, 12, 1, " st/s", "Extra speed per jump or flip. The server allows 12 and 15 per second in all")
    dropdown(N, "NudgeBoostTo", "Speed toward", { "Ball", "Goal" })
    toggle(N, "NudgeAim", "Aim", "Turns the car a little at the jump or flip so its wheels (reset) or nose (shot) point at the ball")
    slider(N, "NudgeAimDeg", "Aim", 1, 20, 0, " deg", "The server allows 20 degrees each time")
    dropdown(N, "NudgeAimMode", "Aim at the ball with", { "Auto", "Wheels", "Nose" }, "Auto: wheels in the air, nose on the ground")
    slider(N, "NudgeRange", "Only near the ball", 4, 30, 0, " studs", "Nothing is nudged when the ball is farther than this")
    status(N, function()
        return Nudge.status
    end)
end

do
    local Tab = Window:AddTab("See", "eye", "What is drawn")
    local B = Tab:AddLeftGroupbox("Ball", "circle-dot")
    toggle(B, "ShowPath", "Ball path", "The game's own physics run forward: bounces, walls and goals are exact")
    pcall(function()
        B:AddLabel("Path colour"):AddColorPicker("PathColorPick", { Default = Settings.PathColor, Title = "Path colour", Callback = function(c)
            Settings.PathColor = c
        end })
    end)
    toggle(B, "ShowBanner", "Goal, save and who wins the ball")
    toggle(B, "ShowPlays", "What gets the ball", "Plays out a few actions on a copy of the match and lists which touch the ball, and draws the best one")
    status(B, function()
        return "Forecast: " .. Forecast.status
    end)
    local C = Tab:AddRightGroupbox("Cars", "car")
    toggle(C, "ShowHitboxes", "True hitboxes", "The real collision shapes, on the cars as the game draws them. Green is the wheels side (a touch there is a reset), red the roof")
    toggle(C, "ShowWheels", "My wheels and roof", "Just your car's wheels (green) and roof (red), always")
    toggle(C, "ShowLabels", "Names, boost and flip")
    toggle(C, "ShowTeammates", "Teammates too")
    toggle(C, "ShowArrows", "Arrows to off-screen cars")
    toggle(C, "ShowRadar", "Mini pitch")
    toggle(C, "ShowSpeed", "Speed")
    toggle(C, "ShowNet", "Ping and FPS")
end

do
    local Tab = Window:AddTab("Practice", "dumbbell", "Freeplay only")
    local D = Tab:AddLeftGroupbox("Drills", "target")
    status(D, function()
        return Trainer.lp() and Trainer.status or "Start freeplay to use these"
    end)
    dropdown(D, "TrainerPreset", "Drill", Trainer.NAMES)
    toggle(D, "TrainerInfinite", "Infinite boost")
    button(D, "Start the drill", function()
        Trainer.place()
    end)
    button(D, "Back to kickoff", function()
        Trainer.kickoff()
    end)
    local T = Tab:AddRightGroupbox("Time", "timer")
    slider(T, "SlowMo", "Speed", 0.1, 1, 2, "x")
    T:AddToggle("TrainerPaused", { Text = "Pause", Default = false, Callback = function(v)
        Trainer.paused = v
    end })
    button(T, "Save moment", function()
        Trainer.save()
    end)
    button(T, "Load moment", function()
        Trainer.load()
    end)
    local G = Tab:AddRightGroupbox("Ghost", "ghost")
    status(G, function()
        return Ghost.status
    end)
    button(G, "Record from the drill", function()
        Ghost.start(true)
    end)
    button(G, "Record from kickoff", function()
        Ghost.start(false)
    end)
    button(G, "Stop", Ghost.stop)
    button(G, "Play back", Ghost.play, "Same start, your recorded inputs: plays out the same")
end

do
    local Tab = Window:AddTab("More", "settings", "Menus, view, script")
    local Q = Tab:AddLeftGroupbox("Between matches", "repeat")
    toggle(Q, "AutoSkipReplay", "Skip goal replays")
    toggle(Q, "AutoRequeue", "Queue again", "Sends what you last queued with, a few seconds after the match. Cancelling the queue stops it")
    slider(Q, "RequeueDelay", "Wait", 3, 30, 0, " s")
    toggle(Q, "AutoRematch", "Rematch (private)")
    toggle(Q, "AutoQuests", "Claim quests")
    toggle(Q, "AutoWheel", "Free wheel spin")
    status(Q, function()
        return Auto.status
    end)
    local V = Tab:AddRightGroupbox("View", "sun")
    slider(V, "FovOffset", "Wider view", -20, 40, 0, " deg")
    toggle(V, "LowEffects", "Low effects")
    toggle(V, "CalmCamera", "No screen shake")
    toggle(V, "AntiAfk", "Anti-AFK")
    button(V, "Copy report", function()
        local text = inspect()
        if typeof(setclipboard) == "function" then
            pcall(setclipboard, text)
            notify("Copied", 2)
        else
            print(text)
            notify("No clipboard: it is in the console", 3)
        end
    end, "What was found and what is running, for bug reports")
    V:AddButton({ Text = "Unload", Func = function()
        if Genv.__SidestrikeUnload then
            Genv.__SidestrikeUnload()
        end
    end })
end

--// Unload \\--
local function cleanup()
    if Unloaded then
        return
    end
    Unloaded = true
    Ghost.recording, Ghost.playing = false, false
    for _, c in Connections do
        pcall(c.Disconnect, c)
    end
    for i = #Cleanups, 1, -1 do
        pcall(Cleanups[i])
    end
end
Library:OnUnload(cleanup)
Genv.__SidestrikeUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Ready. Play tab: pick Assist or Autoplay. See tab: true hitboxes.", 5)
