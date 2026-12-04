--// SIDESTRIKE SOCCER -----------------------------------------------------------------------------
-- lobby place 72198716631731, match place 88690722238020 (game 10772569320), built against version
-- 1193. Built on Ui3. Registered by game id so it loads in both places.
--
-- How the game works (as the client shows it, from the dump):
--   World      A Rocket League style game simulated in 2D (x along the pitch, y up, an angle) and drawn in
--              3D on the z = 0 plane. Physics is the game's own deterministic engine (SS2D.World), stepped
--              at 120 Hz (two substeps per 60 Hz tick). Units are studs; 1 stud/s = 1.137 km/h.
--   Teams      Slots 1..6, odd slots are team 1 (kick off on the left, attack +x), even are team 2. Team 2
--              sees the pitch mirrored (the game negates x when it draws, ClientState.viewFlip = -1), so
--              every overlay point is mirrored the same way.
--   Netcode    CarNet: your car is simulated locally from your inputs (prediction) and the server's state
--              corrects it. NetBridge.client.world is that predicted world; in freeplay NetBridge.localPlay
--              is a purely local simulation with only your car (so it can't affect anyone else).
--   Controls   Controls.sample() returns the stick (a WORLD-space direction: the nose target in the air,
--              the throttle direction on the ground), jump pressed, jump held, boost, air roll, reverse
--              roll and side flip. Both the online prediction and freeplay read it every tick, and the
--              server simulates the same inputs.
--   Awareness  Everyone's position, speed and boost are in the world the client runs, so the script shows a radar of
--              the whole pitch, arrows to cars off screen, who is first to the ball on each team, open net, and
--              whether you, a teammate or nobody can make a save (Aware).
--   Plays      Because the physics is deterministic, a spare copy of the match given the same inputs plays out
--              exactly like the live one. Plays (keep doing this, the autoplay line, drive and boost, a power shot,
--              jump and fly, a dodge shot, and on Deep waiting and earlier/later flips) are run on it and ranked by
--              whether and when they touch the ball, how the game rates the hit, and where the ball goes after.
--              Other cars can be left out, coast on, or be driven by their own copy of the brain. Smart play lets
--              the brain fly the best one when you are idle or a save is yours; aerial takeoff and the boost saver
--              use the same forecast. Forecasts are lined up with the match's own simulation time, not os.clock().
--   Mechanics  From SS2D.Vehicle, measured on the real physics: a flip that meets the ball while the car is still
--              early in its flip is a "powershot" (40 points to the game, a flip hit is 30); jumping 0.16 s before
--              the touch and dodging 0.09 s after the jump lands it every time. Every dodge also casts a ray
--              6.3 studs straight back out of the tail ("dodgeshot"): a ball it meets is shot along the
--              car-to-ball line at about 60 studs/s whatever the dodge direction, even from a standstill. On the
--              ground a push toward the tail turns the car round at once, so the jump goes with the stick let go
--              and the dodge comes a tick later. The autoplay, an assist and the plays all use it.
--   Server     Position claims are only accepted within 2.5 studs / 12 speed / 20 degrees (ActionSync),
--              so nothing here moves your car or the ball. Drill, course and map scores, the game's
--              activity ping, shop, trade and club calls are never touched; this script only repeats
--              calls the game's own menu buttons make (queue, rematch, skip replay, claim, spin).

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
local Settings = {
    -- ball predictor
    Predict = true, PredictHorizon = 2.5, PredictRefresh = 0.15, PredictBudget = 3, PredictThickness = 2,
    PredictMarks = true, PredictColor = Color3.fromRGB(255, 230, 90), GoalAlert = true,
    -- cars
    CarEsp = true, CarName = true, CarBoost = true, CarSpeed = true, CarFlip = true, CarTeammates = true,
    CarEta = true, CarPanel = false, LastMan = true,
    -- overlays
    Hitboxes = false, HitboxBall = true, Speedo = true, NetStats = true, MatchStats = false,
    -- replay
    ReplayKeep = 20,
    -- menu automation
    AutoSkipReplay = false, AutoRequeue = false, RequeueDelay = 8, AutoRematch = false, AutoQuests = false, AutoWheel = false,
    -- practice (freeplay only)
    TrainerPreset = "Roll to goal", TrainerBallX = 20, TrainerBallY = 14, TrainerBallVX = 0, TrainerBallVY = 0,
    TrainerCarX = -20, TrainerCarY = 1.6, TrainerBoost = 100, TrainerInfinite = true, TrainerFacing = "Right",
    SlowMo = 1,
    -- awareness: radar, arrows to off-screen cars, who is first, open net
    Radar = true, RadarSize = 220, RadarPos = "Bottom left", Offscreen = true, RoleTags = true, OpenNet = true,
    -- play simulator: what each action would do, on the game's own physics
    Plays = true, PlaysHorizon = 2.0, PlaysBudget = 3, PlaysRefresh = 0.5, PlaysTrace = true, PlaysPanel = true,
    PlaysDepth = "Normal", PlaysAfter = 2.0, PlaysCars = "Left out", SimPreset = "Custom",
    -- input assists
    AssistAnywhere = true, AssistAim = false, AssistBoost = false, AssistFlip = false, AssistRecover = false,
    AssistKickoff = false, AssistStrike = false, Bot = false, BotDodgeShot = true, AssistDodgeShot = false, AssistWheels = false, AssistWheelsAim = true, BoostReserve = 20, SimBudgetMode = "Auto", SimBudgetMax = 12,
    AssistPlay = false, PlayMode = "Saves only", AssistTakeoff = false, AssistBoostSave = false,
    -- visuals
    FovOffset = 0, LowEffects = false, CalmCamera = false,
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
    pcall(Library.Notify, Library, { Title = "SIDESTRIKE", Description = text, Time = seconds or 3 })
end
local function camera()
    return Workspace.CurrentCamera
end
local function mk(class, props)
    local ok, d = pcall(Drawing.new, class)
    if not ok then
        return nil
    end
    for k, v in props do
        d[k] = v
    end
    return d
end
local function hideAll(list, from)
    for i = from or 1, #list do
        if list[i] then
            list[i].Visible = false
        end
    end
end
-- A pool of Drawing objects of one kind, created on first use.
local function pool(class, props)
    local items = {}
    local p = {}
    function p.get(i)
        local d = items[i]
        if d == nil then
            d = mk(class, props) or false
            items[i] = d
        end
        return d
    end
    function p.hideFrom(i)
        hideAll(items, i)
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
local function hyp(x, y)
    return math.sqrt(x * x + y * y)
end
local function sign(x)
    return x > 0 and 1 or (x < 0 and -1 or 0)
end
-- For team 2 the game mirrors what it draws (x becomes -x, ClientState.viewFlip is -1), so every overlay
-- point is mirrored the same way before it is projected.
local View = { flip = 1 }
local function toScreen(cam, x, y)
    local sp, on = cam:WorldToViewportPoint(Vector3.new(x * View.flip, y, 0))
    return Vector2.new(sp.X, sp.Y), on and sp.Z > 0
end
local KMH = 1.137 -- km/h per stud/s (the game's own factor)

--// The game's own modules \\--
-- Found by path; if an executor won't let require reach them, one pass over the live tables finds them
-- by the names of their functions instead.
local Game = { mods = {}, at = {}, fails = 0, scanAt = -100 }
do
    local PATHS = {
        ClientState = { "PS", "ClientState" },
        Controls = { "PS", "Controls" },
        NetBridge = { "PS", "NetBridge" },
        Vfx = { "PS", "Vfx" },
        World = { "RS", "SS2D", "World" },
        Modes = { "RS", "Modes" },
    }
    local SIGNATURES = {
        ClientState = { "act", "on", "emit", "remotes", "myCar", "myTeam" },
        Controls = { "sample", "stick", "jump", "sideFlip", "isActive" },
        NetBridge = { "client", "localPlay", "frame", "live" },
        World = { "serialize", "deserialize", "substep", "ballState", "carState", "setInput" },
        Modes = { "scored", "kickoff", "matchRules" },
        Vfx = { "setLow", "init" },
    }
    Game.PATHS, Game.SIGNATURES = PATHS, SIGNATURES
    local function walk(path)
        local node
        if path[1] == "RS" then
            node = ReplicatedStorage
        else
            node = LocalPlayer:FindFirstChild("PlayerScripts")
        end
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
    -- The match settings the game itself uses (arena size, hitboxes, speeds), with sensible stand-ins.
    local FALLBACK = {
        W = 81.067, H = 85.12, GT = 56.747, GD = 24.32, BR = 4.75, CAR_HL = 2.69, CAR_HH = 0.95, START_BOOST = 33,
        P = { maxSpeed = 52, boostSpeed = 82, accel = 150, boostAccel = 115 },
        TEAM_COLORS = { Color3.fromRGB(255, 134, 26), Color3.fromRGB(38, 132, 255) },
    }
    -- A read-only view: the game's value where it has one, the stand-in otherwise. The game's own table
    -- is never written to.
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
    function Game.ready()
        for _, key in { "ClientState", "Controls", "NetBridge", "World" } do
            if not Game.mod(key) then
                return nil, key
            end
        end
        return true
    end
end

--// The live simulation \\--
-- Read every frame from the world the game itself is running: the predicted online world, or the local
-- freeplay world. Everything in studs.
local Sim = { snap = nil }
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
    function Sim.source()
        local cs, nb = Game.mod("ClientState"), Game.mod("NetBridge")
        if not (cs and nb) then
            return nil
        end
        local lp = nb.localPlay
        if cs.localSim and lp and lp.world then
            return { world = lp.world, mode = "freeplay", slot = lp.slot, mutators = lp.mutators, presets = lp.presets, active = lp.active, owner = lp }
        end
        local c = nb.client
        if cs.netLive and c and c.world then
            return { world = c.world, mode = "online", slot = c.slot or cs.mySlot, mutators = c.mutators, presets = c.presets, active = c.active, owner = c }
        end
        return nil
    end
    function Sim.read()
        local src = Sim.source()
        local World = Game.mod("World")
        if not (src and World) then
            Sim.snap = nil
            return nil
        end
        local cs = Game.mod("ClientState")
        View.flip = cs.viewFlip == -1 and -1 or 1
        local ok, bx, by, bvx, bvy, ba = pcall(World.ballState, src.world)
        if not ok then
            Sim.snap = nil
            return nil
        end
        local snap = {
            src = src, mode = src.mode, slot = src.slot, at = os.clock(), cars = {}, mine = nil,
            ball = { x = bx, y = by, vx = bvx, vy = bvy, a = ba },
            team = src.slot and teamOf(cs, src.slot) or 1,
        }
        local fuel = World.Tuning and World.Tuning.Settings and World.Tuning.Settings.maxBoostFuel or 100
        snap.fuel = fuel
        for i = 1, #src.world.cars do
            local okC, x, y, vx, vy, a, _, car = pcall(World.carState, src.world, i)
            if okC and car and car.body and car.body.active then
                local grounded = (car.grounded or car.partial) and true or false
                local c = {
                    slot = i, x = x, y = y, vx = vx, vy = vy, a = a, fs = car.fs or 1, us = car.us or 1, boost = car.boost or 0,
                    speed = hyp(vx, vy), grounded = grounded, boosting = car.boosting and true or false,
                    flip = (not grounded) and (car.dodges or 0) > 0 and (car.combined or 0) > 0,
                    team = teamOf(cs, i), name = nameOf(cs, i), mine = i == src.slot,
                }
                table.insert(snap.cars, c)
                if c.mine then
                    snap.mine = c
                end
            end
        end
        Sim.snap = snap
        return snap
    end
    -- "Play", "Goal", "Countdown"... for whichever simulation is running.
    function Sim.phase()
        local snap = Sim.snap
        if not snap then
            return nil
        end
        if snap.mode == "freeplay" then
            return snap.src.owner.phase
        end
        local cs = Game.mod("ClientState")
        return cs and cs.state and cs.state.phase or nil
    end
    function Sim.teamColor(team)
        local colors = Game.cfg().TEAM_COLORS
        return colors and colors[team] or Color3.new(1, 1, 1)
    end
end

--// Ball predictor \\--
-- The game's own physics is deterministic, so the future of the ball is just the game's world run
-- forward: a spare world (built the way the game builds its own) is loaded with a copy of the live state,
-- every car is taken out of the way, and it is stepped at 120 Hz in small slices so a frame is never held
-- up. The live world is only ever read.
-- One time budget per frame shared by the ball predictor, the plays and auto wheels. In Auto it follows the
-- device: it grows while frames keep up with the fastest frame time seen (the device's cap) and drops at once
-- when a frame runs long, then stays under the level that cost the frame for a few seconds. So a strong device
-- runs far more simulation per second, and a phone is never pushed into dropping frames.
local Frame = { budget = 3, ceiling = math.huge, ceilUntil = 0, best = 1 / 60, deadline = 0, began = false, status = "" }
function Frame.start(dt)
    local now = os.clock()
    Frame.began = false
    if Settings.SimBudgetMode ~= "Auto" then
        Frame.deadline = nil
        Frame.status = "Fixed: the sliders below"
        return
    end
    dt = math.clamp(dt or 1 / 60, 1 / 360, 0.5)
    Frame.best = math.min(Frame.best * 1.0005, dt) -- the device's frame cap, forgetting a lucky frame slowly
    local maxB = Settings.SimBudgetMax or 12
    if dt > Frame.best * 1.3 + 0.002 then
        Frame.ceiling, Frame.ceilUntil = math.max(Frame.budget * 0.8, 1), now + 4
        Frame.budget = math.max(Frame.budget * 0.6, 1)
    else
        local cap = now < Frame.ceilUntil and Frame.ceiling or maxB
        Frame.budget = math.min(Frame.budget + 0.08, cap, maxB)
    end
    Frame.deadline = now + Frame.budget / 1000
    Frame.status = ("Auto: %.1f ms a frame (%.0f fps cap)"):format(Frame.budget, 1 / Frame.best)
end
-- Seconds this part may run now: the fixed slider in Fixed mode, else a share of what is left of the frame.
function Frame.take(fixedMs, share)
    if not Frame.deadline then
        return fixedMs / 1000
    end
    return math.max((Frame.deadline - os.clock()) * (share or 1), 0)
end

local Pred = { path = nil, job = nil, scratch = nil, clock = 0, lastStart = -10, goal = nil, status = "Off" }
do
    local DT = 1 / 120
    local SAMPLE_EVERY = 6 -- one sample per 0.05 s
    -- Which team a ball at (x, y) would score for, by the game's own rule for the current mode.
    function Pred.scoredTeam(world, x, y)
        local cfg = Game.cfg()
        local br = cfg.BR * ((world.mut and world.mut.ballScale) or 1)
        local modes, cs = Game.mod("Modes"), Game.mod("ClientState")
        if modes and cs and type(modes.get) == "function" and type(modes.scored) == "function" then
            local okR, rules = pcall(modes.get, cs.mode)
            if okR and rules then
                local ok, team = pcall(modes.scored, rules, { x = x, y = y, BR = br, W = cfg.W, GT = cfg.GT }, world.arena)
                if ok then
                    return team
                end
            end
        end
        if math.abs(x) > cfg.W + br * 0.9 and y < cfg.GT then
            return x > 0 and 1 or 2
        end
        return nil
    end
    -- The match's own clock (its simulation time) when it can be read, so a forecast lines up with the world exactly
    -- however long a frame's work takes (the world moves once a frame, os.clock() keeps running inside it).
    function Pred.now(snap)
        snap = snap or Sim.snap
        local src = snap and snap.src
        local w = src and src.world
        local t = type(w) == "table" and w.t
        if type(t) == "number" then
            return t
        end
        return os.clock()
    end
    local function ensureScratch(src)
        local World = Game.mod("World")
        local s = Pred.scratch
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
        s = { world = w, owner = src.owner, mutators = src.mutators, mode = src.mode, idle = table.create(6, false) }
        Pred.scratch = s
        return s
    end
    -- Start a prediction from the live world. Returns false if the spare world could not be built.
    function Pred.begin(snap)
        local World = Game.mod("World")
        local s = ensureScratch(snap.src)
        if not s then
            Pred.status = "Could not build a spare world"
            return false
        end
        local okS, state = pcall(World.serialize, snap.src.world)
        if not okS then
            Pred.status = "Could not read the world"
            return false
        end
        local okD = pcall(World.deserialize, s.world, state)
        if not okD then
            Pred.status = "Could not copy the world"
            return false
        end
        for i = 1, #s.world.cars do
            pcall(World.setCarActive, s.world, i, false)
        end
        local ballScale = (s.world.mut and s.world.mut.ballScale) or 1
        Pred.job = {
            scratch = s, step = 0, steps = math.floor(Settings.PredictHorizon / DT),
            points = { { t = 0, x = snap.ball.x, y = snap.ball.y, vx = snap.ball.vx, vy = snap.ball.vy } },
            bounces = {}, goal = nil, startedAt = Pred.now(snap), br = Game.cfg().BR * ballScale,
        }
        Pred.lastStart = os.clock()
        return true
    end
    local function publish(job)
        Pred.path = { points = job.points, bounces = job.bounces, goal = job.goal, br = job.br }
        Pred.clock = job.startedAt
        Pred.goal = job.goal
        Pred.job = nil
        Pred.status = ("Predicting %.1fs ahead"):format(job.step * DT)
    end
    -- Advance the running prediction until the deadline.
    function Pred.advance(budget)
        local job = Pred.job
        if not job then
            return
        end
        local World = Game.mod("World")
        local world = job.scratch.world
        local deadline = os.clock() + budget
        while job.step < job.steps and os.clock() < deadline do
            local ok = pcall(World.substep, world, DT, job.scratch.idle)
            if not ok then
                Pred.job = nil
                Pred.status = "The game's physics refused the spare world"
                return
            end
            job.step += 1
            if job.step % SAMPLE_EVERY == 0 then
                local okB, x, y, vx, vy = pcall(World.ballState, world)
                if not okB then
                    Pred.job = nil
                    return
                end
                local prev = job.points[#job.points]
                local t = job.step * DT
                -- a sharp change of direction is a bounce
                local dot = prev.vx * vx + prev.vy * vy
                local m1, m2 = hyp(prev.vx, prev.vy), hyp(vx, vy)
                if m1 > 8 and m2 > 8 and dot / (m1 * m2) < 0.82 then
                    table.insert(job.bounces, { t = t, x = x, y = y })
                end
                table.insert(job.points, { t = t, x = x, y = y, vx = vx, vy = vy })
                local team = Pred.scoredTeam(world, x, y)
                if team then
                    job.goal = { t = t, team = team, x = x, y = y, speed = m2 }
                    publish(job)
                    return
                end
            end
        end
        if job.step >= job.steps then
            publish(job)
        end
    end
    -- Where a prediction says the ball is `elapsed` seconds after it was made.
    function Pred.at(path, elapsed)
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
    function Pred.expected(elapsed)
        return Pred.at(Pred.path, elapsed)
    end
    function Pred.step(snap)
        if not (Settings.Predict or Pred.needed) or not snap then
            Pred.job = nil
            Pred.status = (Settings.Predict or Pred.needed) and "No match to read" or "Off"
            return
        end
        local now = os.clock()
        if not Pred.job then
            local due = now - Pred.lastStart >= Settings.PredictRefresh
            if not due and Pred.path then
                -- the ball was touched: it is no longer where the prediction put it
                local ex, ey = Pred.expected(Pred.now(snap) - Pred.clock)
                if ex and hyp(snap.ball.x - ex, snap.ball.y - ey) > 3 then
                    due = now - Pred.lastStart >= 0.05
                end
            end
            if due or not Pred.path then
                if Pred.begin(snap) then
                    Frame.began = true
                end
            end
        end
        -- the forecast comes first (everything else reads it), but leaves the plays a share while they run
        Pred.advance(Frame.take(Settings.PredictBudget, Frame.playsBusy and 0.6 or 1))
    end
    function Pred.reset()
        Pred.path, Pred.job, Pred.goal = nil, nil, nil
    end
    Cleanups[#Cleanups + 1] = function()
        Pred.scratch = nil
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
    contactOff = 6.3,       -- car centre sits this far behind the ball centre at the touch
    flipLead = 0.16,        -- start the jump this long before the predicted touch
    dodgeDelay = 0.09,      -- jump to dodge
    hopExtra = 9,           -- hop over the ball this much farther than the bare minimum
    gCar = 31, aBoost = 62, -- measured: car gravity and boost acceleration in the air (studs/s^2)
    airSlack = 0.8,         -- plan aerials with this fraction of the boost acceleration
    burn = 40,              -- boost fuel burnt per second of thrust (the game's boostBurnRate; no refill in the air)
    fuelSpare = 1.15,       -- an aerial plan must fit in the fuel left with this much to spare
    dodgeRange = 6.5,       -- dodge into the ball from this close in the air
    airMinT = 0.35,         -- shortest aerial plan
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

local function sign(x) return x < 0 and -1 or 1 end
local function clamp(x, a, b) return x < a and a or (x > b and b or x) end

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
    for k = 2, K do
        local tc = (k - 1) * dtp
        if tc >= p.airMinT then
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

-- The opening hit: straight at the ball with boost, jump and flip into it.
function Brain:kickoff(v)
    local p, st, me, ball = self.p, self.st, v.me, v.ball
    local dx = ball.x - me.x
    local isKick = math.abs(ball.x) < 1.5 and ball.y < v.cfg.BR + 2 and math.abs(ball.vx) + math.abs(ball.vy) < 3 and (v.sinceKick or 0) < 6
    if not (isKick and me.grounded and dx > 0) then return nil end
    if dx <= p.kickoffFlipDist then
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
        if not infeasible and me.boost > 2 and (me.nx * ux + me.ny * uy) > 0.9 and m > 6 and self.bAcc >= 1 then
            b, self.bAcc = true, self.bAcc - 1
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
        local path = Pred.path
        if path then
            local elapsed = Pred.now(snap) - Pred.clock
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
        local g = Pred.goal
        if g and g.team ~= me.team then
            local left = math.max(0, g.t - (Pred.now() - Pred.clock))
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

--// Plays: what each action would do, on the game's own physics \\--
-- Every candidate action is played out on a spare copy of the live match with only my car in it (the other cars
-- are taken out of the way, as the ball predictor does). The world is the game's own deterministic one, so "does
-- this touch the ball, when, and where does the ball go" is its answer, not an estimate: a spare world given the
-- same inputs reproduces the live one to the last digit. After the touch the car is removed and the ball flies on
-- to see whether it scores. Candidates: keep doing what you are doing, the autoplay's line, a plain drive and
-- boost, and a jump-and-fly for a high ball. The live world is only ever read.
local Plays = { result = nil, job = nil, scratch = nil, status = "Off", lastStart = -10, human = nil, needed = false }
do
    local DT = 1 / 120
    local TICKS_AFTER = 4 -- ticks the car keeps going after a touch so the hit resolves
    Plays.LABELS = {
        hold = "Keep doing this", auto = "Best line", drive = "Drive and boost", aerial = "Jump and fly",
        flip = "Drive and power shot", wait = "Wait, then power shot", dodgeshot = "Dodge shot (ball behind you)",
    }
    -- The game's own names for a hit, as the touch events give them, and a small bonus for the ones it scores higher
    -- (a power shot is worth 40 points to it, a flip hit 30, a plain shot 20).
    Plays.HOW = { powershot = "power shot", critical = "critical hit", dodgehit = "flip hit", dodgeshot = "dodge shot", jumpshot = "jump shot", nose = "nose", roof = "roof", tail = "tail", wheels = "wheels" }
    Plays.HOW_BONUS = { powershot = 6, critical = 4, dodgehit = 3, dodgeshot = 3 }
    Plays.CAR_MODES = { "Left out", "Coast", "Chase the ball" }

    local function scratchFor(src)
        local World = Game.mod("World")
        local s = Plays.scratch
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
        s = { world = w, owner = src.owner, mutators = src.mutators, mode = src.mode }
        Plays.scratch = s
        return s
    end

    -- What to try. Quick: what you are doing and the autoplay's line. Normal adds driving, the power shot, an aerial
    -- when the ball goes high and the dodge shot when the ball is near your tail. Deep adds waiting for the ball and
    -- the autoplay with an earlier and a later flip.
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
        local me = snap.mine
        local path = Pred.path
        if not (me and path and World) then
            Plays.status = "Waiting for the ball forecast"
            return false
        end
        local s = scratchFor(snap.src)
        if not s then
            Plays.status = "Could not build a spare world"
            return false
        end
        local okS, state = pcall(World.serialize, snap.src.world)
        if not okS then
            Plays.status = "Could not read the world"
            return false
        end
        local cfg = Game.cfg()
        local side = me.team == 1 and 1 or -1
        local cands = Plays.candidates(snap, path, side, Settings.PlaysDepth)
        local h = Plays.human or {}
        -- the other cars: left out, coasting on, or each driven by its own copy of the brain chasing the ball
        local others = {}
        local mode = Settings.PlaysCars
        if mode == "Coast" or mode == "Chase the ball" then
            for _, c in snap.cars do
                if not c.mine and type(c.slot) == "number" then
                    others[#others + 1] = { slot = c.slot, side = c.team == 1 and 1 or -1, team = c.team, chase = mode == "Chase the ball" }
                end
            end
        end
        Plays.job = {
            state = state, scratch = s, cands = cands, ci = 0, slot = me.slot, side = side, team = me.team, others = others,
            after = math.max(Settings.PlaysAfter or 2, 0.5),
            cfg = { W = cfg.W, H = cfg.H, GT = cfg.GT, BR = cfg.BR }, base = math.max(Pred.now(snap) - Pred.clock, 0), pathRef = path,
            human = { sx = (h.sx or 0) * side, sy = h.sy or 0, jp = h.jp == true, jh = h.jh == true, b = h.b == true },
            results = {}, clock = Pred.clock, startedAt = os.clock(),
        }
        Plays.lastStart = os.clock()
        return true
    end

    -- The ball's forecast as a brain wants it (mirrored so its team attacks +x), k 60 Hz ticks after the job started.
    local function pathAt(job, k, side)
        side = side or job.side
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

    -- A brain's view of one car in the spare world (mirrored by `side`), or nil.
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

    -- The other cars for one tick: coasting, or their brains chasing the ball.
    local function driveOthers(job, run)
        local World = Game.mod("World")
        for _, o in run.others do
            local sx, sy, jp, jh, b = 0, 0, false, false, false
            if o.brain then
                local v = viewOf(job, run.world, o.slot, o.side, run.k)
                if v then
                    sx, sy, jp, jh, b = o.brain:step(v)
                    sx = (sx or 0) * o.side
                end
            end
            pcall(World.setInput, run.world, o.slot, sx or 0, sy or 0, jp == true, jh == true, b == true, false, false, false)
        end
    end

    local function startRun(job)
        job.ci += 1
        local cand = job.cands[job.ci]
        if not cand then
            return nil
        end
        local World = Game.mod("World")
        local w = job.scratch.world
        if not pcall(World.deserialize, w, job.state) then
            return nil
        end
        local act = table.create(6, false)
        act[job.slot] = true
        local others = {}
        local keep = {}
        for _, o in job.others do
            keep[o.slot] = true
            act[o.slot] = true
            others[#others + 1] = { slot = o.slot, side = o.side, team = o.team, brain = o.chase and Brain.new() or nil }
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
            -- what you are doing, plus the dodge the moment the ball is in the tail's range and the shot goes their way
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
        -- after the touch the ball flies on with my car gone; cars still in the play keep going
        local idle = table.create(6, false)
        for _, o in others do
            idle[o.slot] = true
        end
        return {
            cand = cand, world = w, ctl = ctl, k = 0, phase = "car", act = act, idle = idle, others = others,
            trace = {}, closest = 1e9, touch = nil, after = 0, ballSteps = 0,
        }
    end

    -- Did my car touch the ball in the two substeps just run? The game's own touch events say so; with no event
    -- list to read, a sudden change of the ball's velocity while it is close counts.
    local function touched(run, job, pvx, pvy, cx, cy)
        local World = Game.mod("World")
        local events = run.world.events
        if events then
            local hit = false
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
                        run.beaten = e[2] -- another car got there first
                    end
                end
            end
            table.clear(events)
            return hit
        end
        local ok, bx, by, bvx, bvy = pcall(World.ballState, run.world)
        return ok and hyp(bvx - pvx, bvy - pvy) > 4 and hyp(bx - cx, by - cy) < 14
    end

    -- How good a play is: a touch beats a miss, sooner is better, a ball sent toward their goal is better, a goal for
    -- me is much better and an own goal is worse than a miss. A miss is ranked by how close the car got.
    -- A hit the game rates higher (`how`) earns a little extra; a play another car's touch cuts short is a miss.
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
            closest = run.closest, trace = run.trace, goal = run.goal, goalT = run.goalT, out = run.out, how = run.how,
            beaten = run.beaten,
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
        Plays.result = {
            at = os.clock(), list = list, best = list[1], hold = hold, slot = job.slot, side = job.side, team = job.team,
            pathRef = job.pathRef, clock = job.clock,
        }
        Plays.job = nil
        Plays.status = ("%d plays tried in %.2fs"):format(#list, os.clock() - job.startedAt)
    end

    -- One unit of work: a 60 Hz tick of the car, or a short slice of the ball flying on.
    local function work(job, run)
        local World = Game.mod("World")
        local w, slot, side = run.world, job.slot, job.side
        if run.phase == "ball" then
            -- one 60 Hz tick per call, so a frame's deadline is never overrun by more than a tick
            for _ = 1, 1 do
                if #run.others > 0 then
                    driveOthers(job, run)
                    run.k += 1
                end
                pcall(World.substep, w, DT, run.idle)
                pcall(World.substep, w, DT, run.idle)
            end
            run.ballSteps += 2
            local ok, x, y = pcall(World.ballState, w)
            if not ok then
                return finish(job, run)
            end
            local team = Pred.scoredTeam(w, x, y)
            if team then
                run.goal, run.goalT = team == job.team and "me" or "foe", run.ballSteps * DT
                return finish(job, run)
            end
            if run.ballSteps * DT >= job.after then
                return finish(job, run)
            end
            return
        end
        local ok, x, y, vx, vy, a, _, car = pcall(World.carState, w, slot)
        local okB, bx, by, bvx, bvy = pcall(World.ballState, w)
        if not (ok and okB and car) then
            return finish(job, run)
        end
        if run.beaten then
            return finish(job, run)
        end
        local d = hyp(x - bx, y - by)
        if d < run.closest then
            run.closest, run.closestAt = d, run.k / 60
        end
        if run.phase == "car" and run.k >= 30 and not run.touch then
            -- nothing more can happen: the car and the ball are both still, or the car is past the ball and drawing away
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
        if #run.others > 0 then
            driveOthers(job, run)
        end
        pcall(World.setInput, w, slot, (sx or 0) * side, sy or 0, jp == true, jh == true, b == true, false, false, false)
        pcall(World.substep, w, DT, run.act)
        pcall(World.substep, w, DT, run.act)
        run.k += 1
        if run.k % 3 == 0 then
            run.trace[#run.trace + 1] = { x, y }
        end
        if run.phase == "car" then
            if touched(run, job, bvx, bvy, x, y) then
                run.touch = run.k / 60
                run.phase = "after"
            elseif run.k >= Settings.PlaysHorizon * 60 then
                return finish(job, run)
            end
        else
            touched(run, job, bvx, bvy, x, y)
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
                            Plays.job = nil
                            Plays.status = "A spare world could not be loaded"
                        end
                        return
                    end
                    job.run = run
                end
                work(job, run)
            until os.clock() >= deadline
        end)
        if not ok then
            Plays.job = nil
            Plays.status = "Failed: " .. tostring(err)
            if not Plays.reported then
                Plays.reported = true
                warn("[Sidestrike] plays: " .. tostring(err))
            end
        end
    end

    -- The latest result, if it is recent enough to act on.
    function Plays.fresh(maxAge)
        local r = Plays.result
        if r and os.clock() - r.at <= (maxAge or 0.9) then
            return r
        end
        return nil
    end

    function Plays.step(snap)
        local cs = Game.mod("ClientState")
        local mode = cs and cs.mode
        if not (Settings.Plays or Plays.needed) then
            Plays.job, Plays.status = nil, "Off"
            return
        end
        if not (snap and snap.mine) or Sim.phase() ~= "Play" or not (mode == nil or mode == "soccar") then
            Plays.job, Plays.result = nil, nil
            Plays.status = "Waiting for a Soccar match in play"
            return
        end
        -- the ball is not where the forecast the plays were made from put it: someone touched it, so the plan
        -- no longer applies
        local ref = Plays.job or Plays.result
        if ref then
            local ex, ey = Pred.at(ref.pathRef, Pred.now(snap) - ref.clock)
            if ex and hyp(snap.ball.x - ex, snap.ball.y - ey) > 3 then
                Plays.job, Plays.result = nil, nil
                Plays.lastStart = os.clock() - Settings.PlaysRefresh + 0.1
            end
        end
        if not Plays.job then
            -- never start both jobs in the same frame (a touch restarts both): the plays wait one frame
            if os.clock() - Plays.lastStart >= Settings.PlaysRefresh and Pred.path and not Frame.began then
                Plays.begin(snap)
            elseif not Pred.path then
                Plays.status = "Waiting for the ball forecast"
            end
        end
        Plays.advance(Frame.take(Settings.PlaysBudget))
        Frame.playsBusy = Plays.job ~= nil
    end
    function Plays.reset()
        Plays.job, Plays.result = nil, nil
    end
    Cleanups[#Cleanups + 1] = function()
        Plays.scratch = nil
    end
end

--// Match tracker, network readout, replay recorder \\--
local Stats = { mine = {}, goals = { 0, 0 }, fastest = 0, touches = 0, resets = 0, fx = nil }
local Net = { fps = 60 }
local Replay = { frames = {}, lastAt = 0 }
do
    function Stats.reset()
        Stats.mine, Stats.goals, Stats.fastest, Stats.touches, Stats.resets = {}, { 0, 0 }, 0, 0, 0
    end
    -- The game's own event stream: "act" (slot, action, points), "goal" (team, x, y, scorer, speed),
    -- "hit" (x, y, impact, ballSpeed, slot, angle) and "flipreset" (slot, x, y).
    function Stats.onFx(name, a1, a2, a3, a4, a5)
        if not alive() then
            return
        end
        local cs = Game.mod("ClientState")
        local me = cs and cs.mySlot
        if name == "act" then
            if a1 == me and type(a2) == "string" then
                Stats.mine[a2] = (Stats.mine[a2] or 0) + 1
            end
        elseif name == "goal" then
            if type(a1) == "number" then
                Stats.goals[a1] = (Stats.goals[a1] or 0) + 1
            end
            if type(a5) == "number" then
                Stats.fastest = math.max(Stats.fastest, a5 * KMH)
            end
        elseif name == "hit" then
            if a5 == me then
                Stats.touches += 1
                if type(a4) == "number" then
                    Stats.fastest = math.max(Stats.fastest, a4 * KMH)
                end
            end
        elseif name == "flipreset" then
            if a1 == me then
                Stats.resets += 1
            end
        end
    end
    function Stats.attach()
        local cs = Game.mod("ClientState")
        if Stats.fx or not (cs and type(cs.on) == "function") then
            return
        end
        Stats.fx = cs.on("fx", Stats.onFx)
        Stats.sess = cs.on("session", function(new, old)
            if new == nil or (old and new and old.sid ~= new.sid) or (old == nil and new) then
                Stats.reset()
            end
        end)
    end
    Cleanups[#Cleanups + 1] = function()
        if Stats.fx then
            pcall(Stats.fx)
        end
        if Stats.sess then
            pcall(Stats.sess)
        end
        Stats.fx, Stats.sess = nil, nil
    end
    function Stats.lines()
        local cs = Game.mod("ClientState")
        local m = Stats.mine
        local out = {}
        local st = cs and cs.state
        if st and type(st.s1) == "number" then
            out[#out + 1] = ("Score %d - %d"):format(st.s1, st.s2 or 0)
        end
        out[#out + 1] = ("Goals %d  Shots %d  Saves %d  Assists %d"):format(m.goal or 0, m.shot or 0, m.save or 0, m.assist or 0)
        out[#out + 1] = ("Aerials %d  Flip hits %d  Power %d  Resets %d"):format(m.aerial or 0, m.fliphit or 0, m.powershot or 0, Stats.resets)
        out[#out + 1] = ("Touches %d  Fastest %d km/h"):format(Stats.touches, math.floor(Stats.fastest + 0.5))
        return out
    end

    function Net.line()
        local nb = Game.mod("NetBridge")
        local c = nb and nb.client
        local bits = { ("FPS %d"):format(math.floor(Net.fps + 0.5)) }
        if c and type(c.rtt) == "number" then
            table.insert(bits, 1, ("PING %d ms"):format(math.floor(c.rtt * 1000 + 0.5)))
            if type(c.jitter) == "number" then
                bits[#bits + 1] = ("jitter %.1f"):format(c.jitter)
            end
            if c.stats and type(c.stats.resyncs) == "number" then
                bits[#bits + 1] = ("resyncs %d"):format(c.stats.resyncs)
            end
        end
        return table.concat(bits, "   ")
    end

    local function round(x, n)
        local k = 10 ^ n
        return math.floor(x * k + 0.5) / k
    end
    function Replay.record(snap, now)
        if now - Replay.lastAt < 0.05 then
            return
        end
        Replay.lastAt = now
        local f = { t = now, b = { snap.ball.x, snap.ball.y, snap.ball.a }, c = {} }
        for _, c in snap.cars do
            f.c[#f.c + 1] = { c.slot, c.x, c.y, c.a, c.boost }
        end
        table.insert(Replay.frames, f)
        while Replay.frames[1] and now - Replay.frames[1].t > Settings.ReplayKeep do
            table.remove(Replay.frames, 1)
        end
    end
    -- Writes the last seconds as JSON (time, ball x y angle, cars slot x y angle boost). Returns the file
    -- name, or nil and why.
    function Replay.save()
        local frames = Replay.frames
        if #frames == 0 then
            return nil, "nothing recorded yet"
        end
        local t0 = frames[1].t
        local out = { game = "Sidestrike Soccer", rate = 20, frames = {} }
        for i, f in frames do
            local cars = {}
            for k, c in f.c do
                cars[k] = { c[1], round(c[2], 2), round(c[3], 2), round(c[4], 3), round(c[5], 1) }
            end
            out.frames[i] = { round(f.t - t0, 3), round(f.b[1], 2), round(f.b[2], 2), round(f.b[3], 3), cars }
        end
        local okJ, json = pcall(HttpService.JSONEncode, HttpService, out)
        if not okJ then
            return nil, "could not encode"
        end
        if typeof(writefile) == "function" then
            local name = ("Ui3/SidestrikeReplay_%d.json"):format(os.time())
            if typeof(makefolder) == "function" then
                pcall(makefolder, "Ui3")
            end
            if pcall(writefile, name, json) then
                return name
            end
        end
        if typeof(setclipboard) == "function" and pcall(setclipboard, json) then
            return "the clipboard"
        end
        return nil, "this executor has no file access"
    end
end

--// Drawing: predictor, cars, hitboxes, panels \\--
local Overlay = {}
do
    local lines = pool("Line", { Thickness = 2, Visible = false })
    local texts = pool("Text", { Size = 13, Center = true, Outline = true, Visible = false })
    local circles = pool("Circle", { Thickness = 1, NumSides = 32, Filled = false, Visible = false })
    local squares = pool("Square", { Thickness = 1, Filled = true, Visible = false })
    local li, ti, ci, qi = 0, 0, 0, 0
    local function rect(pos, size, color, alpha)
        qi += 1
        local q = squares.get(qi)
        if q then
            q.Position, q.Size, q.Color, q.Transparency, q.Visible = pos, size, color, alpha or 1, true
        end
    end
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
            t.Text, t.Position, t.Color, t.Size, t.Center, t.Visible = str, pos, color or Color3.new(1, 1, 1), size or 13, center ~= false, true
        end
    end
    local WHITE = Color3.new(1, 1, 1)
    local GREEN, RED, YELLOW = Color3.fromRGB(90, 255, 120), Color3.fromRGB(255, 90, 90), Color3.fromRGB(255, 230, 90)
    Overlay.line, Overlay.text = line, text

    local function drawPath(cam, snap)
        local path = Pred.path
        if not (Settings.Predict and path) then
            return
        end
        local elapsed = Pred.now() - Pred.clock
        local prev, prevOn = toScreen(cam, snap.ball.x, snap.ball.y)
        prevOn = true
        local n = 0
        for _, p in path.points do
            if p.t >= elapsed then
                local s, on = toScreen(cam, p.x, p.y)
                if on and n < 70 then
                    n += 1
                    local fade = 1 - math.clamp((p.t - elapsed) / Settings.PredictHorizon, 0, 1) * 0.6
                    line(prev, s, Settings.PredictColor, Settings.PredictThickness, fade)
                end
                prev = s
            end
        end
        if Settings.PredictMarks then
            for _, b in path.bounces do
                if b.t >= elapsed then
                    local s, on = toScreen(cam, b.x, b.y)
                    if on then
                        text(("%.1fs"):format(b.t - elapsed), s + Vector2.new(0, -12), Settings.PredictColor, 11)
                    end
                end
            end
        end
        local g = path.goal
        if g then
            local s, on = toScreen(cam, g.x, g.y)
            if on then
                text(("GOAL T%d  %.1fs"):format(g.team, math.max(0, g.t - elapsed)), s + Vector2.new(0, -16), g.team == snap.team and GREEN or RED, 15)
            end
        end
    end

    local function carLabel(cam, snap, c, etaLeft)
        local s, on = toScreen(cam, c.x, c.y + 7)
        if not on then
            return
        end
        local color = Sim.teamColor(c.team)
        local bits = {}
        if Settings.CarName then
            bits[#bits + 1] = c.name
        end
        if Settings.CarBoost then
            bits[#bits + 1] = ("B%d"):format(math.floor(c.boost / snap.fuel * 100 + 0.5))
        end
        if Settings.CarSpeed then
            bits[#bits + 1] = ("%d km/h"):format(math.floor(c.speed * KMH + 0.5))
        end
        if Settings.CarFlip then
            bits[#bits + 1] = c.grounded and "ground" or (c.flip and "FLIP" or "no flip")
        end
        if Settings.CarEta and etaLeft then
            bits[#bits + 1] = ("ball %.1fs"):format(etaLeft)
        end
        local aw = Aware.bySlot and Aware.bySlot[c.slot]
        if Settings.RoleTags and aw then
            bits[#bits + 1] = Aware.tag(aw)
        end
        text(table.concat(bits, "  "), s, color, 12)
        if Settings.CarBoost then
            local w = 44
            line(s + Vector2.new(-w / 2, 10), s + Vector2.new(w / 2, 10), Color3.new(0, 0, 0), 4, 0.6)
            line(s + Vector2.new(-w / 2, 10), s + Vector2.new(-w / 2 + w * math.clamp(c.boost / snap.fuel, 0, 1), 10), color, 3, 1)
        end
    end

    local function hitbox(cam, c, cfg)
        local ca, sa = math.cos(c.a), math.sin(c.a)
        local corners = {}
        for _, k in { { 1, 1 }, { 1, -1 }, { -1, -1 }, { -1, 1 } } do
            local lx, ly = k[1] * cfg.CAR_HL, k[2] * cfg.CAR_HH
            corners[#corners + 1] = { c.x + lx * ca - ly * sa, c.y + lx * sa + ly * ca }
        end
        for i = 1, 4 do
            local a, b = corners[i], corners[i % 4 + 1]
            local sa2, onA = toScreen(cam, a[1], a[2])
            local sb, onB = toScreen(cam, b[1], b[2])
            if onA and onB then
                line(sa2, sb, Sim.teamColor(c.team), 1, 0.9)
            end
        end
    end

    -- A mini pitch: everyone, the ball and its forecast, and where each car would meet the ball. Always drawn
    -- with my team attacking to the right, like the game's own camera.
    local function radar(snap, vp)
        local cfg = Game.cfg()
        local w = math.clamp(Settings.RadarSize, 120, 420)
        local h = math.floor(w * cfg.H / (2 * cfg.W) + 0.5)
        local pos = Settings.RadarPos
        local mgn = 10
        local x0 = (pos == "Top right" or pos == "Bottom right") and (vp.X - w - mgn) or mgn
        local y0 = (pos == "Top left" or pos == "Top right") and 44 or (vp.Y - h - mgn - (IsTouch and 80 or 10))
        local me = snap.mine
        local side = me and (me.team == 1 and 1 or -1) or 1
        local function map(x, y)
            return Vector2.new(x0 + (x * side + cfg.W) / (2 * cfg.W) * w, y0 + h - math.clamp(y / cfg.H, 0, 1) * h)
        end
        rect(Vector2.new(x0, y0), Vector2.new(w, h), Color3.new(0, 0, 0), 0.4)
        local tl, tr, bl, br = Vector2.new(x0, y0), Vector2.new(x0 + w, y0), Vector2.new(x0, y0 + h), Vector2.new(x0 + w, y0 + h)
        for _, e in { { tl, tr }, { tr, br }, { br, bl }, { bl, tl } } do
            line(e[1], e[2], WHITE, 1, 0.6)
        end
        local gh = math.clamp(cfg.GT / cfg.H, 0, 1) * h
        rect(Vector2.new(x0, y0 + h - gh), Vector2.new(4, gh), GREEN, 0.55)
        rect(Vector2.new(x0 + w - 4, y0 + h - gh), Vector2.new(4, gh), RED, 0.55)
        local path = Pred.path
        if path then
            local elapsed = Pred.now() - Pred.clock
            local prev = map(snap.ball.x, snap.ball.y)
            local n = 0
            for _, p in path.points do
                if p.t >= elapsed and n < 60 then
                    n += 1
                    local nxt = map(p.x, p.y)
                    line(prev, nxt, Settings.PredictColor, 1, 0.85)
                    prev = nxt
                end
            end
        end
        for _, e in Aware.list do
            local c = e.car
            local color = Sim.teamColor(c.team)
            local at = map(c.x, c.y)
            if not e.rough and e.eta < 3 then
                local hp = map(e.hx, e.hy)
                line(hp + Vector2.new(-3, -3), hp + Vector2.new(3, 3), color, 1, 0.9)
                line(hp + Vector2.new(-3, 3), hp + Vector2.new(3, -3), color, 1, 0.9)
            end
            local fx, fy = math.cos(c.a) * c.fs * side, math.sin(c.a) * c.fs
            line(at, at + Vector2.new(fx * 8, -fy * 8), color, 2, 1)
            rect(at - Vector2.new(3, 3), Vector2.new(6, 6), color, 1)
            if c.mine then
                ci += 1
                local ring = circles.get(ci)
                if ring then
                    ring.Position, ring.Radius, ring.Color, ring.Visible = at, 7, WHITE, true
                end
            elseif Settings.RoleTags then
                text(tostring(e.role), at + Vector2.new(0, -14), color, 10)
            end
        end
        local b = map(snap.ball.x, snap.ball.y)
        ci += 1
        local ball = circles.get(ci)
        if ball then
            ball.Position, ball.Radius, ball.Color, ball.Visible = b, 4, WHITE, true
        end
    end

    -- Arrows at the edge of the screen toward cars (and the ball) that are out of view.
    local function offscreen(cam, snap, vp)
        local function mark(x, y, label, color)
            local sp, on = cam:WorldToViewportPoint(Vector3.new(x * View.flip, y, 0))
            if on and sp.Z > 0 then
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
            local m = math.sqrt(dx * dx + dy * dy)
            local tail = at - Vector2.new(dx / m * 16, dy / m * 16)
            line(tail, at, color, 3, 0.9)
            rect(at - Vector2.new(4, 4), Vector2.new(8, 8), color, 1)
            text(label, at - Vector2.new(dx / m * 26, dy / m * 26), color, 12)
        end
        for _, e in Aware.list do
            local c = e.car
            if not c.mine and (Settings.CarTeammates or c.team ~= snap.team) then
                mark(c.x, c.y, ("%s %s"):format(c.name, Aware.tag(e)), Sim.teamColor(c.team))
            end
        end
        mark(snap.ball.x, snap.ball.y, "BALL", Settings.PredictColor)
    end

    -- The simulator's answer: my car's path for the best play and for what I am doing now, and a short panel.
    local function playsDraw(cam, snap, vp, y)
        local r = Plays.fresh(2)
        if not r then
            return y
        end
        local function trace(entry, color, alpha)
            if not (entry and entry.trace) then
                return
            end
            local prev, prevOn = toScreen(cam, snap.mine.x, snap.mine.y)
            for _, pt in entry.trace do
                local sp, on = toScreen(cam, pt[1], pt[2])
                if on and prevOn then
                    line(prev, sp, color, 2, alpha)
                end
                prev, prevOn = sp, on
            end
            local last = entry.trace[#entry.trace]
            if entry.touch and last then
                local sp, on = toScreen(cam, last[1], last[2])
                if on then
                    text(("hit %.1fs"):format(entry.touch), sp + Vector2.new(0, -14), color, 12)
                end
            end
        end
        if Settings.PlaysTrace and snap.mine then
            if r.hold and r.hold ~= r.best then
                trace(r.hold, WHITE, 0.45)
            end
            trace(r.best, r.best.touch and GREEN or RED, 0.9)
        end
        if Settings.PlaysPanel then
            local function describe(e)
                if not e.touch then
                    if e.beaten then
                        return ("%s: another car gets there first"):format(e.label)
                    end
                    return ("%s: misses (%.1f studs)"):format(e.label, math.max(0, e.closest - 4))
                end
                local bits = { ("%s: hit in %.2fs"):format(e.label, e.touch) }
                local how = e.how and Plays.HOW[e.how]
                if how and Plays.HOW_BONUS[e.how] then
                    bits[#bits + 1] = how
                end
                if e.out then
                    bits[#bits + 1] = ("ball %d km/h"):format(math.floor(e.out.speed * KMH + 0.5))
                end
                if e.goal == "me" then
                    bits[#bits + 1] = "GOAL"
                elseif e.goal == "foe" then
                    bits[#bits + 1] = "OWN GOAL"
                end
                return table.concat(bits, ", ")
            end
            for i, e in r.list do
                if i > 6 then
                    break
                end
                local color = e.touch and (i == 1 and GREEN or WHITE) or Color3.fromRGB(190, 120, 120)
                text((i == 1 and "> " or "  ") .. describe(e), Vector2.new(vp.X / 2, y), color, i == 1 and 14 or 12)
                y += i == 1 and 17 or 14
            end
        end
        return y
    end

    function Overlay.step(cam, snap)
        li, ti, ci, qi = 0, 0, 0, 0
        local vp = cam.ViewportSize
        if snap then
            local cfg = Game.cfg()
            drawPath(cam, snap)
            -- who gets to the ball, from the prediction
            local bestOpp, bestMine
            for _, c in snap.cars do
                local aw = Aware.bySlot and Aware.bySlot[c.slot]
                local left = aw and aw.eta or Intercept.first(c, snap)
                if c.mine then
                    bestMine = left
                elseif c.team ~= snap.team and (not bestOpp or left < bestOpp) then
                    bestOpp = left
                end
                if Settings.CarEsp and not c.mine and (Settings.CarTeammates or c.team ~= snap.team) then
                    carLabel(cam, snap, c, left)
                end
                if Settings.Hitboxes then
                    hitbox(cam, c, cfg)
                end
            end
            if Settings.Hitboxes and Settings.HitboxBall then
                local s, on = toScreen(cam, snap.ball.x, snap.ball.y)
                local edge = toScreen(cam, snap.ball.x + cfg.BR, snap.ball.y)
                if on then
                    ci += 1
                    local ring = circles.get(ci)
                    if ring then
                        ring.Position, ring.Radius, ring.Color, ring.Visible = s, math.max((edge - s).Magnitude, 2), WHITE, true
                    end
                end
            end
            -- top banner: goal alert, then who wins the ball
            local banner, bannerColor
            local g = Pred.goal
            if Settings.GoalAlert and g then
                local left = math.max(0, g.t - (Pred.now() - Pred.clock))
                if g.team == snap.team then
                    banner, bannerColor = ("GOAL IN %.1fs"):format(left), GREEN
                else
                    banner, bannerColor = ("SAVE! %.1fs"):format(left), RED
                end
            end
            if banner then
                text(banner, Vector2.new(vp.X / 2, 96), bannerColor, 22)
            end
            if Settings.CarEta and bestMine then
                local msg
                if bestOpp then
                    local diff = bestOpp - bestMine
                    msg = diff >= 0 and ("BALL: you win by %.1fs"):format(diff) or ("BALL: they win by %.1fs"):format(-diff)
                    bannerColor = diff >= 0 and GREEN or YELLOW
                else
                    msg, bannerColor = ("BALL: you in %.1fs"):format(bestMine), WHITE
                end
                if Settings.LastMan and Intercept.lastMan(snap) then
                    msg ..= "   LAST MAN"
                end
                text(msg, Vector2.new(vp.X / 2, 122), bannerColor, 14)
            end
            local ay = 148
            if Settings.OpenNet and Aware.openNet then
                text("OPEN NET", Vector2.new(vp.X / 2, ay), GREEN, 16)
                ay += 18
            end
            local dg = Aware.danger
            if Settings.GoalAlert and dg then
                local who = dg.mine and "you can get there" or (dg.saver and ("%s can get there"):format(dg.saver.car.name) or "nobody can get there")
                text(who, Vector2.new(vp.X / 2, ay), dg.saver and YELLOW or RED, 13)
                ay += 16
            end
            if Settings.Plays and snap.mine then
                playsDraw(cam, snap, vp, ay)
            end
            if Settings.Radar and snap.mine then
                radar(snap, vp)
            end
            if Settings.Offscreen then
                offscreen(cam, snap, vp)
            end
            if Settings.Speedo and snap.mine then
                text(("%d km/h"):format(math.floor(snap.mine.speed * KMH + 0.5)), Vector2.new(vp.X / 2, vp.Y - 70), WHITE, 18)
                text(("ball %d km/h"):format(math.floor(hyp(snap.ball.vx, snap.ball.vy) * KMH + 0.5)), Vector2.new(vp.X / 2, vp.Y - 50), YELLOW, 12)
            end
            local y = 150
            if Settings.CarPanel then
                for _, c in snap.cars do
                    local flag = c.grounded and "G" or (c.flip and "F" or "-")
                    text(("%s%s  B%02d  %3d km/h  %s"):format(c.mine and ">" or " ", c.name, math.floor(c.boost / snap.fuel * 100 + 0.5), math.floor(c.speed * KMH + 0.5), flag),
                        Vector2.new(70, y), Sim.teamColor(c.team), 12, false)
                    y += 15
                end
                y += 8
            end
            if Settings.MatchStats then
                for _, ln in Stats.lines() do
                    text(ln, Vector2.new(70, y), WHITE, 12, false)
                    y += 15
                end
            end
        end
        if Settings.NetStats then
            text(Net.line(), Vector2.new(vp.X - 150, 24), WHITE, 12)
        end
        lines.hideFrom(li + 1)
        texts.hideFrom(ti + 1)
        circles.hideFrom(ci + 1)
        squares.hideFrom(qi + 1)
    end
    Overlay.text = text
end

--// Input: autoplay, assists and the ghost recorder \\--
-- Controls.sample() is what both the online prediction and freeplay read for the car's inputs every tick,
-- and the server simulates those same inputs. This wraps it: the game's own result goes in, and (only
-- when autoplay or an assist is on and allowed) an adjusted result comes out. Anything that goes wrong
-- falls back to the game's own inputs untouched.
local Input = { hooked = false, tick = 0, ticks = 0 }
local Ghost = { recording = false, playing = false, frames = {}, i = 0, shot = nil, status = "Idle" }
local Assist = { status = "Off" }
local Bot = { brain = Brain.new(), status = "Off", cache = { path = nil, shift = nil, side = nil, data = nil } }
do
    --// the brain's view of the match: mirrored so my team attacks +x, with the ball's forecast \\--
    -- The forecast was made a moment ago; its first samples are already in the past.
    function Bot.path(side)
        local path = Pred.path
        if not path then
            return nil
        end
        local pts = path.points
        local shift = math.max(math.floor((Pred.now() - Pred.clock) / 0.05 + 0.5), 0)
        local c = Bot.cache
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
    function Bot.view(snap, now)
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
        if not mine then
            return nil
        end
        local b = snap.ball
        return {
            now = now, me = mine, ball = { x = b.x * side, y = b.y, vx = b.vx * side, vy = b.vy }, cars = cars, side = side,
            cfg = { W = cfg.W, H = cfg.H, GT = cfg.GT, BR = cfg.BR }, path = Bot.path(side),
        }
    end
    -- Only the classic soccer rules are understood (the goal is the whole end wall below the crossbar).
    function Bot.supported()
        local cs = Game.mod("ClientState")
        local mode = cs and cs.mode
        return mode == nil or mode == "soccar"
    end
    -- Autoplay: one tick of the whole brain, written into `out` (the game's own input table).
    function Bot.step(out, snap, now)
        local v = Bot.view(snap, now)
        if not v then
            return false
        end
        Bot.brain.p.dodgeShots = Settings.BotDodgeShot ~= false
        Bot.brain.p.flipLead = Brain.P.flipLead
        local sx, sy, jp, jh, b, info = Bot.brain:step(v)
        out.sx, out.sy, out.jp, out.jh, out.b = sx * v.side, sy, jp, jh, b
        out.r, out.rr, out.sf = false, false, false
        Bot.status = (Bot.brain.st.first == false and "support" or "playing") .. " · " .. tostring(info)
        return true
    end

    --// assists: the human drives, the brain times the hard parts \\--
    function Assist.allowed()
        local cs = Game.mod("ClientState")
        return Settings.AssistAnywhere or (cs ~= nil and cs.localSim == true)
    end
    function Assist.wanted()
        return Settings.AssistAim or Settings.AssistBoost or Settings.AssistFlip or Settings.AssistRecover
            or Settings.AssistKickoff or Settings.AssistStrike or Settings.Bot
            or Settings.AssistPlay or Settings.AssistTakeoff or Settings.AssistBoostSave or Settings.AssistDodgeShot
            or Settings.AssistWheels
    end
    -- Smart play: the simulator found a play that touches the ball and beats what the player is doing now, so the
    -- brain flies that play (closed loop, the same controller the simulation ran) until the ball is touched. It
    -- only steps in for the car that is first to the ball, only when the player is not steering (or when a goal
    -- is coming and the save is mine), and never against a hard steer the other way.
    function Assist.smartPlay(out, v, brain)
        local res = Plays.fresh(1.2)
        local best = res and res.best
        if not (best and best.touch and best.kind ~= "hold" and res.slot == v.me.slot) then
            return nil
        end
        local hold = res.hold
        if hold and hold.touch and hold.score >= best.score - 8 then
            return nil -- what you are doing already gets there as well
        end
        local mode = Settings.PlayMode
        local idle = math.abs(out.sx) < 0.2 and math.abs(out.sy) < 0.2 and not out.jp and not out.b
        local save = Aware.danger ~= nil and Aware.danger.mine
        if not ((mode == "Always") or (mode == "Idle only" and idle) or (mode == "Saves only" and save) or (mode == "Idle and saves" and (idle or save))) then
            return nil
        end
        if not (brain:isFirst(v)) then
            return nil
        end
        brain.p.flipLead = (best.params and best.params.flipLead) or Brain.P.flipLead
        local sx, sy, jp, jh, b
        if best.kind == "dodgeshot" then
            -- your own driving until the ball is in the tail's range, then the dodge
            if not brain:dodgeShot(v, 0) then
                return nil
            end
            sx, sy, jp, jh, b = brain:startDodgeShot(v, 0.12)
        else
            sx, sy, jp, jh, b = brain:play(v, best.kind)
        end
        local side = v.side
        local wx = sx * side
        if v.me.grounded then
            if math.abs(out.sx) > 0.5 and out.sx * wx < 0 then
                return nil
            end
        else
            local hm = math.sqrt(out.sx * out.sx + out.sy * out.sy)
            if hm > 0.5 and (out.sx * wx + out.sy * sy) / hm < 0.5 then
                return nil
            end
        end
        out.sx, out.sy, out.jp, out.jh, out.b = wx, sy, jp, jh, b
        return best.label
    end
    -- Aerial takeoff: you tapped jump and a ball above a jump's reach can be met in the air, so the jump is held
    -- for the right time and aimed at where the ball will be.
    function Assist.takeoff(out, v, brain)
        if not (out.jp and v.me.grounded and v.ball.x - v.me.x > 0) then
            return false
        end
        local k, tc, ax, ay, m, _, _, infeasible = Brain.airPlan(brain, v, 17)
        if not k or infeasible or m < 1 or tc < 0.35 or tc > 2.0 then
            return false
        end
        local _, by = ballPos(v, k)
        if by < 9 then
            return false
        end
        local ux, uy = ax / m, ay / m
        startAir(brain.st, v.now, 0.2, false, 0, false, 0.22, ux, uy)
        out.sx, out.sy, out.jp, out.jh, out.b = ux * v.side, uy, true, true, false
        return true
    end
    -- Dodge shot: the ball is right behind your tail and a dodge would send it their way, so the car jumps (on the
    -- ground) and dodges: the dodge follows your stick if you are steering, otherwise it goes toward the tail so the
    -- car turns to follow the ball. The car is yours again a tenth of a second later.
    function Assist.dodgeShot(out, v, brain)
        if not brain:dodgeShot(v) then
            return false
        end
        local hx, hy = out.sx * v.side, out.sy -- the stick, mirrored like the brain's view
        local hm = math.sqrt(hx * hx + hy * hy)
        local dx, dy
        if hm > 0.3 then
            dx, dy = hx / hm, hy / hm
        end
        local sx, sy, jp, jh, b = brain:startDodgeShot(v, 0.12, dx, dy)
        out.sx, out.sy, out.jp, out.jh, out.b = sx * v.side, sy, jp, jh, b
        return true
    end
    -- Auto wheels: in the air, when the roof is about to meet the ball, a side flip (free: no jump, dodge or
    -- boost) turns the wheels to it. A wheels touch is a ball reset (jumps, dodges and boost back) and a soft
    -- touch that keeps the ball close; a roof touch is neither. The side flip swaps which side counts as the
    -- wheels on the very tick it is pressed, so the call is made at the last moment: when a quick straight-line
    -- check says the ball is close, the game's own physics runs the next few ticks on a spare copy of the match
    -- with your inputs exactly as they are (so the car's spin, its real shape and the suspension are all in it).
    -- A roof touch coming, and a side flip that turns it into a reset, is when it presses.
    Assist.WHEELS_GATE, Assist.WHEELS_TICKS = 0.2, 8
    local wheelsScratch
    local function wheelsWorld(src)
        local World = Game.mod("World")
        local s = wheelsScratch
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
        s = { world = w, owner = src.owner, mutators = src.mutators, mode = src.mode, act = { true, true, true, true, true, true } }
        wheelsScratch = s
        return s
    end
    -- Run the next few ticks with these inputs: "reset" (wheels on the ball), the touch kind ("roof", ...), or nil.
    local function wheelsTrial(snap, out, sf)
        local World = Game.mod("World")
        local s = World and wheelsWorld(snap.src)
        if not s then
            return nil
        end
        local okS, state = pcall(World.serialize, snap.src.world)
        if not okS or not pcall(World.deserialize, s.world, state) then
            return nil
        end
        local w, slot = s.world, snap.mine.slot
        local car = w.cars and w.cars[slot]
        if not car then
            return nil
        end
        local t0 = car.tBallReset
        if w.events then
            table.clear(w.events)
        end
        for k = 1, Assist.WHEELS_TICKS do
            pcall(World.setInput, w, slot, out.sx or 0, out.sy or 0, k == 1 and out.jp == true, out.jh == true,
                out.b == true, out.r == true, out.rr == true, k == 1 and sf)
            pcall(World.substep, w, 1 / 120, s.act)
            pcall(World.substep, w, 1 / 120, s.act)
            if car.tBallReset ~= t0 then
                return "reset", k
            end
            for _, e in w.events or {} do
                if e[1] == "balltouch" and e[2] == slot then
                    return tostring(e[6] or "touch"), k
                end
            end
            if w.events then
                table.clear(w.events)
            end
        end
        return nil
    end
    -- Turning for it: a side flip only turns a roof touch into a wheels touch, and most touches land on the nose,
    -- the tail or a side. So in the last moments before a touch the car is turned flat side-on to the ball (the
    -- nose square to it, whichever way is the smaller turn), and the flip then picks the wheels side.
    -- Returns the world stick direction to hold, or nil.
    function Assist.wheelsAim(snap, v)
        local me, b = snap.mine, snap.ball
        if not (me and b) or me.grounded then
            return nil
        end
        local dx, dy = b.x - me.x, b.y - me.y
        local rvx, rvy = b.vx - me.vx, b.vy - me.vy
        local rv2 = rvx * rvx + rvy * rvy
        if rv2 < 1 then
            return nil
        end
        local t = -(dx * rvx + dy * rvy) / rv2
        if t < 0.03 or t > Assist.WHEELS_AIM_T then
            return nil
        end
        local px, py = dx + rvx * t, dy + rvy * t
        local reach = (v.cfg.BR or 4.75) + 4
        if px * px + py * py > reach * reach then
            return nil
        end
        local m = math.sqrt(dx * dx + dy * dy)
        local ux, uy = dx / m, dy / m -- toward the ball now
        local nx, ny = math.cos(me.a) * me.fs, math.sin(me.a) * me.fs
        local ax, ay = -uy, ux
        if ax * nx + ay * ny < 0 then
            ax, ay = -ax, -ay
        end
        return ax, ay
    end
    Assist.WHEELS_AIM_T = 0.4
    -- Returns flip (press side flip now) and landing (a reset is a tick or two away: let go of boost so it refills).
    function Assist.wheels(snap, v, out)
        local me, b = snap.mine, snap.ball
        if not (me and b) or me.grounded then
            return false, false
        end
        -- cheap gate: is the ball anywhere near, soon?
        local dx, dy = b.x - me.x, b.y - me.y
        local rvx, rvy = b.vx - me.vx, b.vy - me.vy
        local rv2 = rvx * rvx + rvy * rvy
        local t = rv2 > 1e-6 and math.clamp(-(dx * rvx + dy * rvy) / rv2, 0, Assist.WHEELS_GATE) or 0
        local px, py = dx + rvx * t, dy + rvy * t
        if math.sqrt(px * px + py * py) > (v.cfg.BR or 4.75) + 8 then
            return false, false
        end
        local plain, k = wheelsTrial(snap, out, false)
        if plain == "reset" then
            return false, k <= 2
        end
        if plain ~= "roof" or out.sf then
            return false, false
        end
        local flipped = wheelsTrial(snap, out, true)
        return flipped == "reset", false
    end
    -- Boost saver: while you drive at the ball with boost held, boost is cut when it barely gets you there any
    -- sooner than plain driving would (the earliest touch with boost against without). Cutting it at top speed
    -- would only slow the car (this physics drops about 20 km/h a second without it), so that is left alone.
    function Assist.boostSaver(out, v)
        local me, path = v.me, v.path
        if not (out.b and me.grounded) then
            return false
        end
        if not path or v.ball.x - me.x <= 0 or out.sx * v.side < 0.3 then
            return false
        end
        local function earliest(boost)
            for k = 2, path.n do
                local t = (k - 1) * path.dt
                if Brain.eta(me.x, me.vx, boost, path.x[k] - Brain.P.contactOff) <= t then
                    return t
                end
            end
            return nil
        end
        local withBoost = earliest(100)
        if not withBoost then
            return false
        end
        local plain = earliest(0)
        return plain ~= nil and plain - withBoost < 0.12
    end

    -- Adjusts one tick of input. Returns the adjusted table, or nil to leave the game's input alone.
    function Assist.apply(out, now)
        local ctl = Game.mod("Controls")
        local snap = Sim.snap
        local me = snap and snap.mine
        if not (ctl and type(ctl.isActive) == "function" and ctl.isActive() and me) then
            Assist.status = "Waiting for a match"
            Bot.brain.st.mode = "none"
            return nil
        end
        if Sim.phase() ~= "Play" then
            Assist.status = "Waiting for play"
            Bot.brain.st.mode = "none"
            return nil
        end
        if not Bot.supported() then
            Assist.status = "Autoplay and assists understand the Soccar rules only"
            return nil
        end
        if Settings.Bot then
            if Bot.step(out, snap, now) then
                Assist.status = "Autoplay: " .. Bot.status
                return out
            end
            return nil
        end
        local v = Bot.view(snap, now)
        if not v then
            return nil
        end
        local brain, side = Bot.brain, v.side
        brain.p.flipLead, brain.p.dodgeShots = Brain.P.flipLead, true
        local did = {}
        -- a kickoff run or a flip already under way keeps going (they are the only maneuvers the assists start)
        local st = brain.st
        if st.mode == "air" and st.dodged and v.now - st.t0 > st.delay + 0.45 then
            st.mode = "none" -- the flip is done: the car is yours again
        end
        local msx, msy, mjp, mjh, mb = brain:continue(v)
        if msx then
            out.sx, out.sy, out.jp, out.jh, out.b = msx * side, msy, mjp, mjh, mb
            Assist.status = "Assisting: flip"
            return out
        end
        -- You decide when to go: no assist starts a move while the stick is centred and no button is held, and the
        -- ground ones only when you are already driving at the ball.
        local active = math.abs(out.sx) > 0.3 or math.abs(out.sy) > 0.3 or out.jp or out.jh or out.b
        local toward = out.sx * side > 0.3 or (out.b and math.abs(out.sx) <= 0.3)
        if Settings.AssistKickoff and active and toward then
            local ksx, ksy, kjp, kjh, kb = brain:kickoff(v)
            if ksx then
                out.sx, out.sy, out.jp, out.jh, out.b = ksx * side, ksy, kjp, kjh, kb
                Assist.status = "Assisting: kickoff"
                return out
            end
        end
        if Settings.AssistPlay then
            local label = Assist.smartPlay(out, v, brain)
            if label then
                Assist.status = "Assisting: smart play (" .. label .. ")"
                return out
            end
        end
        if Settings.AssistDodgeShot and active and Assist.dodgeShot(out, v, brain) then
            Assist.status = "Assisting: dodge shot"
            return out
        end
        -- One aerial, one boost budget: once the car has met the ball in this jump, assisted boost stops until it
        -- lands (chasing the ball around the air after the touch is what empties the tank).
        if v.me.grounded then
            Assist.airTouched = false
        elseif math.sqrt((v.ball.x - v.me.x) ^ 2 + (v.ball.y - v.me.y) ^ 2) < (v.cfg.BR or 4.75) + 4 then
            Assist.airTouched = true
        end
        if v.me.grounded then
            if Settings.AssistTakeoff and Assist.takeoff(out, v, brain) then
                did[#did + 1] = "takeoff"
            elseif Settings.AssistStrike and toward then
                local ssx, ssy, sjp, sjh, sb = brain:strike(v)
                if ssx then
                    out.sx, out.sy, out.jp, out.jh, out.b = ssx * side, ssy, sjp, sjh, sb
                    did[#did + 1] = "flip hit"
                end
            end
        else
            local asx, asy, ajp, _, ab, _, aiming = brain:air(v, true)
            local wx, wy = asx * side, asy -- the plan's direction, in the world
            local hx, hy = out.sx, out.sy
            local hm = math.sqrt(hx * hx + hy * hy)
            -- steering hard somewhere else is always the player's call
            local opposed = hm > 0.5 and (hx * wx + hy * wy) / hm < 0.5
            local steered = false
            if aiming and not opposed then
                if Settings.AssistAim then
                    out.sx, out.sy, steered = wx, wy, true
                    did[#did + 1] = "aim"
                end
                if Settings.AssistBoost and ab and not Assist.airTouched and v.me.boost > (Settings.BoostReserve or 0) then
                    out.b = true
                    did[#did + 1] = "boost"
                end
                if Settings.AssistFlip and ajp and v.me.flip then
                    out.jp, out.sx, out.sy, steered = true, wx, wy, true
                    did[#did + 1] = "flip"
                end
            end
            if not steered and Settings.AssistRecover and hm < 0.35 then
                -- flat, the way the car faces
                out.sx, out.sy = snap.mine.fs, 0
                did[#did + 1] = "level out"
            end
            if Settings.AssistWheels and Settings.AssistWheelsAim then
                local ax, ay = Assist.wheelsAim(snap, v)
                if ax then
                    out.sx, out.sy = ax, ay
                    did[#did + 1] = "turning wheels to the ball"
                end
            end
            if Settings.AssistWheels then
                local flip, landing = Assist.wheels(snap, v, out)
                if flip then
                    out.sf = true
                    did[#did + 1] = "wheels to the ball"
                elseif landing and out.b then
                    -- a reset refills boost only when boost is not held on that tick: let go just before
                    out.b = false
                    did[#did + 1] = "boost off for the refill"
                end
            end
        end
        if Settings.AssistBoostSave and Assist.boostSaver(out, v) then
            out.b = false
            did[#did + 1] = "saved boost"
        end
        Assist.status = #did > 0 and ("Assisting: " .. table.concat(did, ", ")) or "On, nothing to do right now"
        return out
    end

    --// the Controls.sample wrapper \\--
    function Input.process(sx, sy, jp, jh, b, r, rr, sf)
        local ctl = Input.ctl
        local active = ctl and type(ctl.isActive) == "function" and ctl.isActive()
        if Ghost.playing and active then
            local f = Ghost.frames[Ghost.i + 1]
            if f then
                Ghost.i += 1
                return f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8]
            end
            Ghost.playing, Ghost.status = false, "Finished"
        end
        -- what the player is doing, before any assist: the simulator's "keep doing this" play holds it
        local hum = Plays.human
        if not hum then
            hum = {}
            Plays.human = hum
        end
        hum.sx, hum.sy, hum.jp, hum.jh, hum.b = sx, sy, jp, jh, b
        local out = { sx = sx, sy = sy, jp = jp, jh = jh, b = b, r = r, rr = rr, sf = sf }
        if Assist.wanted() and Assist.allowed() then
            -- the world has moved on since the frame's snapshot: read it again for this very tick
            Sim.read()
            local adjusted = Assist.apply(out, Input.tick / 60)
            if adjusted then
                out = adjusted
            end
        elseif not Assist.wanted() then
            Assist.status = "Off"
            Bot.brain.st.mode = "none"
        else
            Assist.status = "Waiting for freeplay (or allow real matches)"
            Bot.brain.st.mode = "none"
        end
        if Ghost.recording and active then
            table.insert(Ghost.frames, { out.sx, out.sy, out.jp, out.jh, out.b, out.r, out.rr, out.sf })
        end
        return out.sx, out.sy, out.jp, out.jh, out.b, out.r, out.rr, out.sf
    end
    function Input.hook()
        if Input.hooked then
            return true
        end
        local ctl = Game.mod("Controls")
        if not (ctl and type(ctl.sample) == "function") then
            return false
        end
        local orig = ctl.sample
        ctl.sample = function(...)
            -- the game passes the tick it is about to simulate: timing runs on ticks, not on frames
            local t = ...
            Input.ticks += 1
            Input.tick = type(t) == "number" and t or Input.ticks
            local sx, sy, jp, jh, b, r, rr, sf = orig(...)
            if not alive() then
                return sx, sy, jp, jh, b, r, rr, sf
            end
            local ok, a1, a2, a3, a4, a5, a6, a7, a8 = pcall(Input.process, sx, sy, jp, jh, b, r, rr, sf)
            if ok then
                return a1, a2, a3, a4, a5, a6, a7, a8
            end
            return sx, sy, jp, jh, b, r, rr, sf
        end
        Input.ctl, Input.orig, Input.hooked = ctl, orig, true
        return true
    end
    function Input.unhook()
        if Input.hooked and Input.ctl then
            pcall(function()
                Input.ctl.sample = Input.orig
            end)
        end
        Input.hooked = false
    end
    -- Hooks only once something needs it; the predictor runs for the brain even with its overlay off.
    function Input.ensure()
        Pred.needed = (Assist.wanted() and Assist.allowed()) or Settings.Plays or Settings.Radar
        Plays.needed = (Settings.AssistPlay and Assist.allowed()) or false
        if not Input.hooked and (Assist.wanted() or Settings.Plays or Ghost.recording or Ghost.playing) then
            Input.hook()
        end
    end
    Cleanups[#Cleanups + 1] = Input.unhook
end

--// Practice tools (freeplay only) \\--
-- Freeplay is a local simulation with only your car in it, so none of this can touch a real match. The
-- game's own LocalPlay has what a trainer needs: placeShot (the game's drills use it), reset, the world
-- itself to save and load, and update() to slow down or step.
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
    local PRESETS = {
        ["Roll to goal"] = function(cfg)
            return { car = { x = -30, y = 1.6, boost = 33 }, ball = { x = -5, y = cfg.BR, vx = 8, vy = 0 } }
        end,
        ["High ball"] = function(cfg)
            return { car = { x = -20, y = 1.6, boost = 60 }, ball = { x = 0, y = 40, vx = 5, vy = -2 } }
        end,
        ["Shot on goal"] = function(cfg)
            return { car = { x = -10, y = 1.6, boost = 40 }, ball = { x = 30, y = 12, vx = 40, vy = 8 } }
        end,
        ["Save practice"] = function(cfg)
            return { car = { x = -cfg.W + 22, y = 1.6, boost = 50 }, ball = { x = -35, y = 15, vx = -45, vy = 6 } }
        end,
        ["Backboard"] = function(cfg)
            return { car = { x = 10, y = 1.6, boost = 60 }, ball = { x = 50, y = 10, vx = 35, vy = 15 } }
        end,
        -- the car faces its own goal and the ball rolls up behind it: dodge (any way) once it is near the tail
        ["Dodge shot"] = function(cfg)
            return { car = { x = 0, y = 1.6, boost = 50 }, ball = { x = 35, y = cfg.BR, vx = -30, vy = 0 }, face = -1 }
        end,
    }
    Trainer.PRESET_NAMES = { "Roll to goal", "High ball", "Shot on goal", "Save practice", "Backboard", "Dodge shot", "Custom" }
    -- The shot the sliders (or a preset) describe, in the shape the game's own placeShot takes.
    function Trainer.shot()
        local cfg = Game.cfg()
        local make = PRESETS[Settings.TrainerPreset]
        local p = make and make(cfg) or {
            car = { x = Settings.TrainerCarX, y = Settings.TrainerCarY, boost = Settings.TrainerBoost },
            ball = { x = Settings.TrainerBallX, y = Settings.TrainerBallY, vx = Settings.TrainerBallVX, vy = Settings.TrainerBallVY },
        }
        local face = p.face or (Settings.TrainerFacing == "Left" and -1 or 1)
        return {
            car = { x = p.car.x, y = p.car.y, angle = 0, fs = face, boost = p.car.boost, vx = 0, vy = 0, infinite = Settings.TrainerInfinite },
            ball = { x = p.ball.x, y = p.ball.y, vx = p.ball.vx, vy = p.ball.vy, spin = 0, g = 1, hold = false },
        }
    end
    function Trainer.place(shot)
        local lp = Trainer.lp()
        if not lp then
            notify("Start freeplay first", 3)
            return false
        end
        shot = shot or Trainer.shot()
        Trainer.last = shot
        lp:placeShot(shot, nil)
        Trainer.status = "Shot placed"
        return true
    end
    function Trainer.kickoff()
        local lp = Trainer.lp()
        if not lp then
            notify("Start freeplay first", 3)
            return false
        end
        Trainer.last = nil
        lp:clearShot()
        lp:reset()
        Trainer.status = "Back to kickoff"
        return true
    end
    -- Slow motion, pause and single steps all go through LocalPlay.update: the instance's own update
    -- scales the time the game hands it, the class's original does a real step.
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
        local want = Settings.SlowMo ~= 1 or Trainer.paused
        if lp and want then
            if Trainer.hookUpdate(lp) then
                Trainer.scale = Trainer.paused and 0 or Settings.SlowMo
            end
        elseif Trainer.hooked then
            Trainer.scale = 1
            Trainer.unhook()
        end
    end
    function Trainer.stepOnce()
        local lp = Trainer.lp()
        if not lp then
            notify("Start freeplay first", 3)
            return false
        end
        Trainer.paused = true
        if not Trainer.hookUpdate(lp) then
            return false
        end
        Trainer.scale = 0
        Trainer.orig(lp, lp.TICK or 1 / 60)
        return true
    end
    function Trainer.save(i)
        local lp, World = Trainer.lp(), Game.mod("World")
        if not lp then
            notify("Start freeplay first", 3)
            return false
        end
        local ok, state = pcall(World.serialize, lp.world)
        if not ok then
            return false
        end
        Trainer.states[i] = { state = state, shot = Trainer.last }
        notify(("Saved state %d"):format(i), 2)
        return true
    end
    function Trainer.load(i)
        local lp, World = Trainer.lp(), Game.mod("World")
        local s = Trainer.states[i]
        if not lp or not s then
            notify(s and "Start freeplay first" or "Nothing saved in that slot", 3)
            return false
        end
        local ok = pcall(World.deserialize, lp.world, s.state)
        if ok then
            lp.phase = "Play"
            notify(("Loaded state %d"):format(i), 2)
        end
        return ok
    end
    Cleanups[#Cleanups + 1] = Trainer.unhook

    -- Ghost: record your inputs from a placed shot (or a kickoff) and play them back exactly. The physics
    -- is deterministic, so the same inputs from the same start give the same run.
    function Ghost.start(withShot)
        local lp = Trainer.lp()
        if not lp then
            notify("Start freeplay first", 3)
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
        Input.ensure()
        return true
    end
    function Ghost.stop()
        if Ghost.recording then
            Ghost.recording = false
            Ghost.status = ("Recorded %d ticks (%.1fs)"):format(#Ghost.frames, #Ghost.frames / 60)
        end
    end
    function Ghost.play()
        local lp = Trainer.lp()
        if not lp or #Ghost.frames == 0 then
            notify(lp and "Record something first" or "Start freeplay first", 3)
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
        Input.ensure()
        return true
    end
end

--// Menu automation \\--
-- Repeats calls the game's own menu buttons make, with the arguments the game itself used: re-queue
-- sends back the exact payload you last queued with; rematch, skip replay, quest claims and the free
-- wheel spin are the buttons' own calls, made when the game's own state says the button is live.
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
    Auto.copy = copy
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
    function Auto.remember(name, payload)
        Auto.last = { kind = name, payload = copy(payload), at = os.time(), started = false, cancelled = false }
        persist()
    end
    -- The game sends every menu action through ClientState.act; this only watches queue calls go by.
    function Auto.hook()
        local cs = Game.mod("ClientState")
        if Auto.hooked or not (cs and type(cs.act) == "function") then
            return
        end
        local orig = cs.act
        cs.act = function(name, payload, ...)
            if alive() then
                if (name == "playPublic" or name == "playRanked") and type(payload) == "table" then
                    pcall(Auto.remember, name, payload)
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
                Auto.inSession = true
                Auto.sessionEndAt = nil
                if Auto.last and new.kind ~= "freeplay" and not new.tutorial then
                    Auto.last.started = true
                    pcall(persist)
                end
            elseif Auto.inSession then
                Auto.inSession = false
                Auto.sessionEndAt = os.clock()
            end
        end)
    end
    function Auto.start()
        load()
        Auto.hook()
        -- arriving back in the lobby after a match that came from your queue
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
        -- the replay's own Skip button
        if Settings.AutoSkipReplay then
            if cs.replaying and not Auto.skipped then
                Auto.skipped = true
                Auto.send("skipReplay")
                parts[#parts + 1] = "skipped a replay"
            elseif not cs.replaying then
                Auto.skipped = false
            end
        end
        -- a private match's Rematch button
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
        -- queue again with the playlist you last chose
        if Settings.AutoRequeue and Auto.sessionEndAt and now - Auto.sessionEndAt >= Settings.RequeueDelay then
            local leader = type(cs.isPartyLeader) ~= "function" or cs.isPartyLeader()
            if cs.session == nil and cs.queue == nil and leader and Auto.last and not Auto.last.cancelled then
                Auto.send(Auto.last.kind, Auto.copy(Auto.last.payload))
                Auto.requeues += 1
                parts[#parts + 1] = "queued again"
            end
            Auto.sessionEndAt = nil
        elseif Settings.AutoRequeue and Auto.sessionEndAt then
            parts[#parts + 1] = ("queueing in %ds"):format(math.ceil(Settings.RequeueDelay - (now - Auto.sessionEndAt)))
        end
        -- finished quests: the quest screen's own Claim button
        local profile = cs.profile
        if Settings.AutoQuests and type(profile) == "table" and type(profile.challenges) == "table" and now - Auto.lastClaim > 1.5 then
            for _, kind in { "daily", "weekly" } do
                local group = profile.challenges[kind]
                for i, q in ipairs(type(group) == "table" and group.list or {}) do
                    local key = kind .. i
                    if q.done and not q.claimed and not q.locked and now - (Auto.claimedAt[key] or -100) > 30 then
                        Auto.claimedAt[key] = now
                        Auto.lastClaim = now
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
        -- the wheel's free spin
        local wheel = type(profile) == "table" and profile.wheel
        if Settings.AutoWheel and type(wheel) == "table" and wheel.running and wheel.free and now - Auto.lastSpin > 12 then
            Auto.lastSpin = now
            Auto.send("wheelSpin")
            parts[#parts + 1] = "spun the free wheel"
        end
        if #parts > 0 then
            Auto.status = table.concat(parts, ", ")
        elseif not (Settings.AutoSkipReplay or Settings.AutoRematch or Settings.AutoRequeue or Settings.AutoQuests or Settings.AutoWheel) then
            Auto.status = "Off"
        else
            Auto.status = "Watching"
        end
    end
end

--// Visuals \\--
local Visuals = { base = nil, lastSet = nil }
do
    -- FOV: added on top of whatever the game set this frame, and only while a match is on screen.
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

--// Anti-AFK (Roblox's own idle kick; the game's seat AFK system is left alone) \\--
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
bind(RunService.RenderStepped, function(dt)
    if not alive() then
        return
    end
    local cam = camera()
    if not cam then
        return
    end
    Net.fps = Net.fps + (1 / math.max(dt, 1e-3) - Net.fps) * 0.05
    guard("stats", Stats.attach)
    local ok, snap = pcall(Sim.read)
    snap = ok and snap or nil
    if not snap then
        Pred.reset()
        Plays.reset()
    end
    guard("frame", Frame.start, dt)
    guard("predictor", Pred.step, snap)
    guard("aware", Aware.step, snap)
    guard("plays", Plays.step, snap)
    if snap then
        guard("replay", Replay.record, snap, os.clock())
    end
    guard("overlay", Overlay.step, cam, snap)
    guard("visuals", Visuals.fov, cam, snap)
    guard("effects", Visuals.fx)
    guard("input", Input.ensure)
    guard("trainer", Trainer.step)
end)
bind(RunService.Heartbeat, function()
    if alive() then
        guard("auto", Auto.step)
    end
end)
guard("auto start", Auto.start)

--// Inspect \\--
local function inspect()
    local out = {}
    local found = {}
    for key in Game.PATHS do
        found[#found + 1] = key .. "=" .. (Game.mod(key) and "yes" or "NO")
    end
    table.sort(found)
    out[#out + 1] = "== Modules: " .. table.concat(found, " ")
    local snap = Sim.snap
    if not snap then
        out[#out + 1] = "== No match is being simulated right now (join a match or start freeplay)"
    else
        out[#out + 1] = ("== Source %s, my slot %s, team %s, phase %s"):format(snap.mode, tostring(snap.slot), tostring(snap.team), tostring(Sim.phase()))
        out[#out + 1] = ("== Ball (%.1f, %.1f) v (%.1f, %.1f)"):format(snap.ball.x, snap.ball.y, snap.ball.vx, snap.ball.vy)
        for _, c in snap.cars do
            out[#out + 1] = ("   slot %d %s team %d at (%.1f, %.1f) v %.1f boost %.0f %s%s"):format(c.slot, c.name, c.team, c.x, c.y, c.speed, c.boost, c.grounded and "grounded" or "air", c.mine and " (me)" or "")
        end
    end
    out[#out + 1] = "== Predictor: " .. Pred.status .. (Pred.goal and (" | goal for team %d in %.1fs"):format(Pred.goal.team, Pred.goal.t) or "")
    out[#out + 1] = ("== Hooks: Controls.sample=%s ClientState.act=%s"):format(tostring(Input.hooked), tostring(Auto.hooked))
    out[#out + 1] = "== Assist: " .. Assist.status
    out[#out + 1] = "== " .. Net.line()
    return table.concat(out, "\n")
end

--// UI \\--
local Window = Library:CreateWindow({
    Title = "SIDESTRIKE SOCCER",
    Footer = "dookie hub · Ui3",
    Icon = "goal",
    Size = IsTouch and UDim2.fromOffset(520, 340) or UDim2.fromOffset(640, 520),
    ConfigFolder = "Ui3/SidestrikeSoccer",
})
local UiRefs = {} -- controls by settings key, so a preset can move them
local function toggle(box, key, text, tip, after)
    return box:AddToggle(key, {
        Text = text, Default = Settings[key], Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
            if after then
                after(v)
            end
        end,
    })
end
-- The simulator settings a preset sets. Changing one by hand makes the preset "Custom", so nothing you set is undone.
local SIM_KEYS = { PredictHorizon = true, PredictRefresh = true, PredictBudget = true, PlaysHorizon = true, PlaysBudget = true, PlaysRefresh = true, PlaysDepth = true, PlaysAfter = true, PlaysCars = true }
local PresetApplying, UiReady = false, false
local function simTouched(key, v)
    if SIM_KEYS[key] and UiReady and not PresetApplying and Settings[key] ~= v and Settings.SimPreset ~= "Custom" then
        Settings.SimPreset = "Custom"
        local ref = UiRefs.SimPreset
        if ref then
            PresetApplying = true
            pcall(function()
                ref:SetValue("Custom")
            end)
            PresetApplying = false
        end
    end
end
local function slider(box, key, text, min, max, rounding, suffix, tip)
    local ref = box:AddSlider(key, {
        Text = text, Default = Settings[key], Min = min, Max = max, Rounding = rounding, Suffix = suffix, Tooltip = tip,
        Callback = function(v)
            simTouched(key, v)
            Settings[key] = v
        end,
    })
    UiRefs[key] = ref
    return ref
end
local function dropdown(box, key, text, values, tip, after)
    local ref = box:AddDropdown(key, {
        Text = text, Values = values, Default = Settings[key], Tooltip = tip,
        Callback = function(v)
            simTouched(key, v)
            Settings[key] = v
            if after then
                after(v)
            end
        end,
    })
    UiRefs[key] = ref
    return ref
end
-- Simulation presets: more look-ahead, more plays and more time per frame cost more CPU and give better answers.
local SIM_PRESETS = {
    ["Phone (light)"] = { PredictHorizon = 2, PredictRefresh = 0.25, PredictBudget = 2, PlaysHorizon = 1.5, PlaysBudget = 2, PlaysRefresh = 0.7, PlaysDepth = "Quick", PlaysAfter = 1.5, PlaysCars = "Left out" },
    ["Balanced"] = { PredictHorizon = 2.5, PredictRefresh = 0.15, PredictBudget = 3, PlaysHorizon = 2, PlaysBudget = 3, PlaysRefresh = 0.5, PlaysDepth = "Normal", PlaysAfter = 2, PlaysCars = "Left out" },
    ["Strong"] = { PredictHorizon = 4, PredictRefresh = 0.1, PredictBudget = 6, PlaysHorizon = 3, PlaysBudget = 6, PlaysRefresh = 0.3, PlaysDepth = "Deep", PlaysAfter = 3, PlaysCars = "Coast" },
    ["Max (PC)"] = { PredictHorizon = 6, PredictRefresh = 0.05, PredictBudget = 12, PlaysHorizon = 4, PlaysBudget = 14, PlaysRefresh = 0.2, PlaysDepth = "Deep", PlaysAfter = 4, PlaysCars = "Chase the ball" },
}
local SIM_PRESET_NAMES = { "Custom", "Phone (light)", "Balanced", "Strong", "Max (PC)" }
-- Only a preset you pick sets anything: "Custom" leaves your sliders alone, and nothing is applied while the menu loads.
local function applySimPreset(name, force)
    local p = SIM_PRESETS[name]
    if not p or PresetApplying or not (UiReady or force) then
        return false
    end
    PresetApplying = true
    for k, v in pairs(p) do
        Settings[k] = v
        local ref = UiRefs[k]
        if ref then
            pcall(function()
                ref:SetValue(v)
            end)
        end
    end
    Settings.SimPreset = name
    PresetApplying = false
    return true
end
local function color(box, key, text)
    local label = box:AddLabel(text)
    pcall(function()
        label:AddColorPicker(key .. "Pick", {
            Default = Settings[key], Title = text,
            Callback = function(c)
                Settings[key] = c
            end,
        })
    end)
end
local function status(box, fn)
    local label = box:AddLabel("...", true)
    task.spawn(function()
        while alive() do
            pcall(function()
                label:SetText(fn())
            end)
            task.wait(0.5)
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
    local Tab = Window:AddTab("Ball", "circle-dot", "Predictor and alerts")
    local P = Tab:AddLeftGroupbox("Ball predictor", "route")
    toggle(P, "Predict", "Show where the ball is going", "Runs the game's own physics forward on a spare copy of the match, so bounces, walls and the ceiling are exact. It never touches the real match")
    slider(P, "PredictHorizon", "Look ahead", 0.5, 8, 1, " s", "Further ahead costs more work each time it recalculates; the brain and the plays see as far as this")
    slider(P, "PredictRefresh", "Recalculate every", 0.02, 1, 2, " s", "It also recalculates the moment the ball is touched")
    slider(P, "PredictBudget", "Time per frame", 1, 20, 0, " ms", "Lower is lighter on a phone; the prediction just takes more frames to finish. A PC can take 10 or more")
    slider(P, "PredictThickness", "Line thickness", 1, 5, 0, " px")
    toggle(P, "PredictMarks", "Mark bounces")
    color(P, "PredictColor", "Line colour")
    status(P, function()
        return Pred.status
    end)
    local A = Tab:AddRightGroupbox("Alerts and timing", "siren")
    toggle(A, "GoalAlert", "Goal and save alerts", "GOAL IN or SAVE! with the time left, from the prediction, and whether you, a teammate or nobody can get to the ball in time")
    toggle(A, "CarEta", "Who gets to the ball", "A straight drive-and-boost estimate for every car, shown on them and as a banner")
    toggle(A, "LastMan", "Last man warning")
    toggle(A, "Speedo", "Speedometer (km/h)")
end

do
    local Tab = Window:AddTab("Cars", "car", "Everyone's boost, speed, flips")
    local E = Tab:AddLeftGroupbox("On the cars", "eye")
    toggle(E, "CarEsp", "Car labels")
    toggle(E, "CarName", "Names")
    toggle(E, "CarBoost", "Boost (the game hides other cars' boost)", "Read from the match itself, with a small bar")
    toggle(E, "CarSpeed", "Speed")
    toggle(E, "CarFlip", "Flip available")
    toggle(E, "CarTeammates", "Teammates too")
    local H = Tab:AddRightGroupbox("Overlays", "layout")
    toggle(H, "CarPanel", "Car list", "All cars in a corner list")
    toggle(H, "MatchStats", "Match tracker", "Your shots, saves, assists, goals, flip resets and touches, from the game's own events")
    toggle(H, "NetStats", "Ping, jitter and FPS")
    toggle(H, "Hitboxes", "Hitboxes", "The car and ball shapes the physics actually uses")
    toggle(H, "HitboxBall", "Ball hitbox")
    local R = Tab:AddLeftGroupbox("Replay", "film")
    slider(R, "ReplayKeep", "Keep the last", 5, 60, 0, " s")
    button(R, "Save the replay", function()
        local name, why = Replay.save()
        notify(name and ("Saved to " .. name) or ("Not saved: " .. tostring(why)), 4)
    end, "Ball and car positions each 0.05 s as JSON")
end

do
    local Tab = Window:AddTab("Aware", "radar", "Where everyone is")
    local R = Tab:AddLeftGroupbox("Radar", "map")
    toggle(R, "Radar", "Mini pitch", "A small side view of the whole pitch: every car, the ball and its forecast, and where each car would meet the ball. Always drawn with your team attacking to the right")
    slider(R, "RadarSize", "Size", 120, 420, 0, " px")
    dropdown(R, "RadarPos", "Where", { "Top right", "Top left", "Bottom right", "Bottom left" }, "On a phone the bottom corners are under your thumbs")
    toggle(R, "Offscreen", "Arrows to off-screen cars", "An arrow at the edge of the screen toward every car (and the ball) you cannot see")
    local T = Tab:AddRightGroupbox("Reading the play", "eye")
    toggle(T, "RoleTags", "1st, 2nd, 3rd and LAST", "Who gets to the ball first on each team, from the forecast, and the car nearest its own goal")
    toggle(T, "OpenNet", "Open net", "Shows OPEN NET when nobody is between the ball and their goal")
end

do
    local Tab = Window:AddTab("Plays", "route", "What each action would do")
    local P = Tab:AddLeftGroupbox("Play simulator", "flask-conical")
    toggle(P, "Plays", "Show what gets the ball", "Plays actions out on a spare copy of the match with the game's own physics (keep doing what you are doing, the autoplay's line, drive and boost, a power shot, jump and fly, a dodge shot when the ball is behind you, and more on Deep) and shows which touch the ball, when, how hard and whether it scores. It never touches the real match")
    toggle(P, "PlaysTrace", "Draw the path of my car", "Green is the best play, white is what you are doing now, red means it misses")
    toggle(P, "PlaysPanel", "List the plays")
    slider(P, "PlaysHorizon", "Look ahead", 0.8, 5, 1, " s")
    slider(P, "PlaysBudget", "Time per frame", 1, 20, 0, " ms", "Lower is lighter on a phone; the answer just takes more frames to arrive. A PC can take 10 or more")
    slider(P, "PlaysRefresh", "Recalculate every", 0.1, 2, 2, " s", "It also starts over the moment the ball is touched")
    status(P, function()
        return Plays.status
    end)
    local Q = Tab:AddRightGroupbox("Simulation quality", "gauge")
    dropdown(Q, "SimBudgetMode", "Time per frame", { "Auto", "Fixed" }, "Auto (best): the predictor and the plays share one time budget that grows while your frames keep up and drops the moment a frame runs long, so a fast device does far more simulation and a phone does not stutter. Fixed uses the two Time per frame sliders")
    slider(Q, "SimBudgetMax", "Auto: most per frame", 2, 30, 0, " ms", "The most Auto will ever use in one frame")
    status(Q, function()
        return Frame.status
    end)
    dropdown(Q, "SimPreset", "Preset", SIM_PRESET_NAMES, "Picking one sets every simulator slider at once (the ball predictor's too); move any slider afterwards and it goes back to Custom, keeping your values. Higher presets look further, try more plays and use more time per frame: better answers, more CPU. Phone (light) is for weak devices, Max (PC) for strong ones", applySimPreset)
    dropdown(Q, "PlaysDepth", "Plays to try", { "Quick", "Normal", "Deep" }, "Quick: what you are doing and the autoplay's line. Normal adds driving, a power shot, an aerial and the dodge shot. Deep adds waiting for the ball and the autoplay with an earlier and a later flip")
    dropdown(Q, "PlaysCars", "Other cars", Plays.CAR_MODES, "Left out is cheapest. Coast keeps them moving the way they are going. Chase the ball drives each of them with its own copy of the brain, so a challenge or a block shows up (and plays that get beaten say so)")
    slider(Q, "PlaysAfter", "Follow the ball after the hit", 0.5, 5, 1, " s", "How long the ball flies on after a touch to see whether it scores")
end

do
    local Tab = Window:AddTab("Practice", "dumbbell", "Freeplay trainer and ghost")
    local T = Tab:AddLeftGroupbox("Shots", "target")
    status(T, function()
        return Trainer.lp() and Trainer.status or "Start freeplay to use these"
    end)
    dropdown(T, "TrainerPreset", "Shot", Trainer.PRESET_NAMES, "Custom uses the sliders below")
    dropdown(T, "TrainerFacing", "Car faces", { "Right", "Left" })
    toggle(T, "TrainerInfinite", "Infinite boost for this shot")
    button(T, "Place the shot", function()
        Trainer.place()
    end, "The game's own drill placement: ball and car where you say, no kickoff")
    button(T, "Back to kickoff", function()
        Trainer.kickoff()
    end)
    local C = Tab:AddRightGroupbox("Custom shot", "sliders-horizontal")
    slider(C, "TrainerBallX", "Ball x", -80, 80, 0, "")
    slider(C, "TrainerBallY", "Ball height", 4.75, 80, 1, "")
    slider(C, "TrainerBallVX", "Ball speed x", -100, 100, 0, "")
    slider(C, "TrainerBallVY", "Ball speed y", -100, 100, 0, "")
    slider(C, "TrainerCarX", "Car x", -80, 80, 0, "")
    slider(C, "TrainerCarY", "Car height", 1.6, 60, 1, "")
    slider(C, "TrainerBoost", "Car boost", 0, 100, 0, "")
    local Tm = Tab:AddLeftGroupbox("Time", "timer")
    slider(Tm, "SlowMo", "Speed", 0.1, 1, 2, "x", "Slows the freeplay simulation")
    Tm:AddToggle("TrainerPaused", { Text = "Pause", Default = false, Callback = function(v)
        Trainer.paused = v
    end })
    button(Tm, "Step one tick", function()
        Trainer.stepOnce()
    end)
    for i = 1, 3 do
        button(Tm, ("Save state %d"):format(i), function()
            Trainer.save(i)
        end)
        button(Tm, ("Load state %d"):format(i), function()
            Trainer.load(i)
        end)
    end
    local G = Tab:AddRightGroupbox("Ghost", "ghost")
    status(G, function()
        return Ghost.status
    end)
    button(G, "Record from the shot", function()
        Ghost.start(true)
    end, "Places the shot and records your inputs from that instant")
    button(G, "Record from kickoff", function()
        Ghost.start(false)
    end)
    button(G, "Stop recording", Ghost.stop)
    button(G, "Play it back", Ghost.play, "Starts the same shot and feeds your recorded inputs: the physics is deterministic, so it plays out the same")
end

do
    local Tab = Window:AddTab("Assist", "wand", "Autoplay and input assists")
    local B = Tab:AddLeftGroupbox("Autoplay", "bot")
    toggle(B, "Bot", "Autoplay", "Plays the car for you with a brain tuned on the game's own physics: kickoff, driving to where the ball will be, power shots, dodge shots, aerials, shots at goal, defending, and passing the first touch to a teammate who is closer. Soccar only")
    toggle(B, "BotDodgeShot", "Use dodge shots", "When the ball is right behind the car's tail, a dodge fires the game's dodge shot and sends it their way at about 200 km/h, even from a standstill or while retreating")
    status(B, function()
        return Assist.status
    end)
    local W = Tab:AddLeftGroupbox("Where", "shield")
    toggle(W, "AssistAnywhere", "Allow in real matches", "Off keeps autoplay and assists to freeplay. On works online too, because the server simulates the inputs you send: that is competitive play against other people, so it is your call")
    local A = Tab:AddRightGroupbox("Assists (you drive)", "crosshair")
    toggle(A, "AssistKickoff", "Kickoff", "When you drive or boost at the ball on a kickoff, it takes the kickoff for you: boost at the ball, jump, flip into it, then hands the car back")
    toggle(A, "AssistStrike", "Auto flip hit", "While you drive at the ball on the ground, when the ball is about to reach you and a flip would hit it hard, jumps and flips toward it at the right moment. Timed so the game counts it as a power shot (more points than a flip hit)")
    toggle(A, "AssistDodgeShot", "Auto dodge shot", "Only while you are steering or holding a button. Every dodge also shoots a ball that is right behind the car's tail. When the ball is there and the shot would go toward their goal, the car jumps and dodges (your way if you are steering): a strong clear while you retreat, or a shot with your back to it")
    toggle(A, "AssistWheels", "Auto wheels (ball reset)", "In the air, when your roof is about to hit the ball, presses side flip so your wheels touch it instead. A wheels touch gives your jumps, dodge and boost back and keeps the ball close. The side flip costs nothing. Only in the air, so only after you jump")
    toggle(A, "AssistWheelsAim", "Auto wheels: turn the car too", "With Auto wheels on: in the last 0.4 s before your car meets the ball in the air, it takes the stick and turns the car side-on to the ball so the touch lands on the top or bottom, and the side flip then makes it the wheels. Off: only the side flip, never the stick")
    toggle(A, "AssistAim", "Aerial aim", "In the air, points your nose at where the ball will be (the stick is the nose direction)")
    toggle(A, "AssistBoost", "Boost when lined up", "In the air, pulses boost to just the thrust the aerial needs, only for an aerial your fuel can finish, never below the reserve, and not again after you touch the ball until you land. On the ground boost refills faster than it burns, so only air boost is rationed")
    slider(A, "BoostReserve", "Keep in reserve (air)", 0, 60, 0, "", "The assists never spend air boost below this. Your own boost button is never limited")
    toggle(A, "AssistFlip", "Flip into the ball", "Dodges toward the ball when it is within reach and you still have a flip")
    toggle(A, "AssistRecover", "Level out", "Turns your wheels down when you are in the air and not going for the ball")
    toggle(A, "AssistTakeoff", "Aerial takeoff", "Tap jump and, when a ball above a jump's reach can be met in the air, the jump is held for the right time and aimed at where the ball will be")
    toggle(A, "AssistBoostSave", "Boost saver", "While you boost at the ball, cuts the boost when it would get you there less than a tenth of a second sooner than plain driving")
    local S = Tab:AddLeftGroupbox("Smart play", "brain")
    toggle(S, "AssistPlay", "Smart play", "Uses the play simulator: when it finds a play that touches the ball and beats what you are doing, the brain flies that play until the ball is touched. Only for the car that is first to the ball, and never against a hard steer the other way")
    dropdown(S, "PlayMode", "When", { "Saves only", "Idle and saves", "Idle only", "Always" }, "Saves only: it only steps in when a goal against you is coming and the save is yours. Idle: it also drives to the ball whenever you let go of the stick, so pick that only if you want it to play for you while you rest")
end

do
    local Tab = Window:AddTab("Auto", "workflow", "Menu automation")
    local Q = Tab:AddLeftGroupbox("Between matches", "repeat")
    toggle(Q, "AutoSkipReplay", "Skip goal replays", "Presses the replay's own Skip button")
    toggle(Q, "AutoRequeue", "Queue again after a match", "Sends back exactly what you last queued with, a few seconds after the match ends. Cancelling the queue stops it")
    slider(Q, "RequeueDelay", "Wait before queueing", 3, 30, 0, " s")
    toggle(Q, "AutoRematch", "Rematch (private matches)")
    local C = Tab:AddRightGroupbox("Rewards", "gift")
    toggle(C, "AutoQuests", "Claim finished quests", "Daily and weekly quests, with the quest screen's own Claim call")
    toggle(C, "AutoWheel", "Spin the free wheel", "When the game says the free spin is ready")
    status(C, function()
        return Auto.status .. (Auto.requeues > 0 and (" · queued again %d times"):format(Auto.requeues) or "")
    end)
end

do
    local Tab = Window:AddTab("Misc", "settings", "View and script")
    local V = Tab:AddLeftGroupbox("View", "sun")
    slider(V, "FovOffset", "Wider view", -20, 40, 0, " deg", "Added on top of the game's own FOV while a match is on screen")
    toggle(V, "LowEffects", "Low effects", "The game's own low-effects switch, without changing your saved settings")
    toggle(V, "CalmCamera", "Calm camera", "No screen shake")
    local M = Tab:AddRightGroupbox("Script", "settings")
    toggle(M, "AntiAfk", "Anti-AFK", "Stops Roblox's 20 minute idle kick. The game's own AFK takeover is not touched")
    status(M, function()
        local ready, missing = Game.ready()
        return ready and "Game modules: found" or ("Game modules: missing " .. tostring(missing))
    end)
    button(M, "Copy inspect report", function()
        local ok, text = pcall(inspect)
        if not ok then
            notify("Inspect failed: " .. tostring(text), 4)
            return
        end
        if typeof(setclipboard) == "function" then
            pcall(setclipboard, text)
            notify("Copied the inspect report", 3)
        else
            print(text)
            notify("No clipboard here: the report is in the console", 4)
        end
    end, "Which game modules were found, what is being simulated, every car, and the predictor's status")
    M:AddButton({ Text = "Unload", Func = function()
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

task.delay(1, function()
    UiReady = true -- presets only apply when you pick one, never while the menu loads
end)
notify("Loaded. Aware has the radar, Plays shows what gets the ball, assists are on the Assist tab, Practice is freeplay only", 5)
