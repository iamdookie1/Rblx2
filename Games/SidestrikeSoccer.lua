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
    -- input assists
    AssistAnywhere = false, AssistAim = false, AssistAimBlend = 1, AssistBoost = false, AssistFlip = false,
    AssistRecover = false, AssistKickoff = false, Bot = false, BotShoot = true, AssistMinAngle = 25,
    AssistFlipRange = 14, KickoffFlipDist = 26,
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
                    slot = i, x = x, y = y, vx = vx, vy = vy, a = a, fs = car.fs or 1, boost = car.boost or 0,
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
            bounces = {}, goal = nil, startedAt = os.clock(), br = Game.cfg().BR * ballScale,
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
    -- Where the last prediction says the ball is `elapsed` seconds after it was made.
    function Pred.expected(elapsed)
        local path = Pred.path
        if not path then
            return nil
        end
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
    function Pred.step(snap)
        if not Settings.Predict or not snap then
            Pred.job = nil
            Pred.status = Settings.Predict and "No match to read" or "Off"
            return
        end
        local now = os.clock()
        if not Pred.job then
            local due = now - Pred.lastStart >= Settings.PredictRefresh
            if not due and Pred.path then
                -- the ball was touched: it is no longer where the prediction put it
                local ex, ey = Pred.expected(now - Pred.clock)
                if ex and hyp(snap.ball.x - ex, snap.ball.y - ey) > 3 then
                    due = now - Pred.lastStart >= 0.05
                end
            end
            if due or not Pred.path then
                Pred.begin(snap)
            end
        end
        Pred.advance(Settings.PredictBudget / 1000)
    end
    function Pred.reset()
        Pred.path, Pred.job, Pred.goal = nil, nil, nil
    end
    Cleanups[#Cleanups + 1] = function()
        Pred.scratch = nil
    end
end

--// Reaching the ball \\--
-- A straight-line drive and boost estimate (it ignores jumping): how long a car needs to get to a point,
-- and the first point on the ball's predicted path it could be at in time.
local Intercept = {}
do
    function Intercept.eta(c, x, y)
        local P = Game.cfg().P or {}
        local boosting = c.boost > 4
        local cap = boosting and (P.boostSpeed or 82) or (P.maxSpeed or 52)
        local acc = boosting and (P.boostAccel or 115) or (P.accel or 150)
        local dx, dy = x - c.x, y - c.y
        local d = hyp(dx, dy)
        if d < 0.01 then
            return 0
        end
        local v0 = math.clamp((c.vx * dx + c.vy * dy) / d, 0, cap)
        local tAcc = (cap - v0) / acc
        local dAcc = (v0 + cap) / 2 * tAcc
        if d <= dAcc then
            return (-v0 + math.sqrt(v0 * v0 + 2 * acc * d)) / acc
        end
        return tAcc + (d - dAcc) / cap
    end
    -- Time until the car could be on the ball, and where, from the current prediction.
    function Intercept.first(c, snap)
        local path = Pred.path
        if path then
            local elapsed = os.clock() - Pred.clock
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
    local li, ti, ci = 0, 0, 0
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
        local elapsed = os.clock() - Pred.clock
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

    function Overlay.step(cam, snap)
        li, ti, ci = 0, 0, 0
        local vp = cam.ViewportSize
        if snap then
            local cfg = Game.cfg()
            drawPath(cam, snap)
            -- who gets to the ball, from the prediction
            local bestOpp, bestMine
            for _, c in snap.cars do
                local left = Intercept.first(c, snap)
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
                local left = math.max(0, g.t - (os.clock() - Pred.clock))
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
    end
    Overlay.text = text
end

--// Input: assists, the chase bot and the ghost recorder \\--
-- Controls.sample() is what both the online prediction and freeplay read for the car's inputs every tick,
-- and the server simulates those same inputs. This wraps it: the game's own result goes in, and (only
-- when an assist is on and allowed) an adjusted result comes out. Anything that goes wrong falls back to
-- the game's own inputs untouched.
local Input = { hooked = false }
local Ghost = { recording = false, playing = false, frames = {}, i = 0, shot = nil, status = "Idle" }
local Assist = { holdUntil = 0, lastFlip = -10, combo = nil, kick = nil, status = "Off" }
local Bot = {}
do
    local function noseDot(me, ux, uy)
        return math.cos(me.a) * me.fs * ux + math.sin(me.a) * me.fs * uy
    end
    -- The first point on the ball's path this car could be at in time, or the ball itself.
    local function target(me, snap)
        local left, tx, ty = Intercept.first(me, snap)
        return tx, ty, left
    end
    -- Point the stick (a world direction: the nose target in the air) at (tx, ty). Returns the unit
    -- direction and the distance, or nil when already on top of it.
    local function aim(out, me, tx, ty, blend)
        local dx, dy = tx - me.x, ty - me.y
        local d = hyp(dx, dy)
        if d < 0.5 then
            return nil
        end
        local ux, uy = dx / d, dy / d
        local mag = hyp(out.sx, out.sy)
        local ox, oy = ux, uy
        if mag > 0.05 and blend < 1 then
            ox, oy = out.sx / mag * (1 - blend) + ux * blend, out.sy / mag * (1 - blend) + uy * blend
            local m = hyp(ox, oy)
            if m > 1e-6 then
                ox, oy = ox / m, oy / m
            end
        end
        out.sx, out.sy = ox, oy
        return ux, uy, d
    end
    local function boostIfAligned(out, me, ux, uy)
        if me.boost > 2 and noseDot(me, ux, uy) >= math.cos(math.rad(Settings.AssistMinAngle)) then
            out.b = true
        end
    end
    local function jump(out, now)
        out.jp, out.jh = true, true
        Assist.holdUntil = now + 0.2
    end
    -- A jump, then 0.1 s later a dodge toward (ux, uy). `start` begins one; returns true while one runs.
    function Assist.runCombo(out, now, ux, uy, start)
        local c = Assist.combo
        if not c then
            if not start then
                return false
            end
            Assist.combo = { at = now }
            jump(out, now)
            return true
        end
        if now - c.at >= 0.1 then
            out.jp = true
            out.sx, out.sy = ux, uy
            Assist.combo = nil
            Assist.lastFlip = now
        end
        return true
    end

    -- The kickoff run: straight at the ball with boost, then a jump and a flip into it.
    function Assist.kickoff(out, me, snap, now)
        local b, cfg = snap.ball, Game.cfg()
        local atCenter = math.abs(b.x) < 2 and b.y < cfg.BR + 4 and hyp(b.vx, b.vy) < 2
        local k = Assist.kick
        if not k then
            if not (atCenter and me.grounded and math.abs(me.x) > 12) then
                return false
            end
            k = { stage = "drive" }
            Assist.kick = k
        end
        if k.stage == "done" then
            if not atCenter then
                Assist.kick = nil
            end
            return false
        end
        local dirx = sign(b.x - me.x)
        if dirx == 0 then
            dirx = me.team == 1 and 1 or -1
        end
        out.sx, out.sy = dirx, 0
        if me.boost > 0 then
            out.b = true
        end
        if k.stage == "drive" then
            if math.abs(b.x - me.x) <= Settings.KickoffFlipDist then
                Assist.runCombo(out, now, dirx, 0, true)
                k.stage = "flipping"
            end
        elseif k.stage == "flipping" then
            if not Assist.runCombo(out, now, dirx, 0, false) then
                k.stage = "done"
            end
        end
        return true
    end

    -- A simple chase: get behind the ball (from the goal we attack), drive at it, jump for high balls,
    -- flip into it when close, and in the air point at where it will be.
    function Bot.step(out, me, snap, now)
        if Assist.kickoff(out, me, snap, now) then
            return
        end
        local tx, ty = target(me, snap)
        local attack = me.team == 1 and 1 or -1
        if me.grounded then
            local wrongSide = (me.x - tx) * attack > -2
            local dirx = wrongSide and -attack or sign(tx - me.x)
            if dirx == 0 then
                dirx = attack
            end
            local gap = math.abs(tx - me.x)
            out.sx, out.sy = dirx, 0
            out.b = me.boost > 5 and (gap > 28 or (wrongSide and gap > 15)) and (me.fs == dirx or math.abs(me.vx) < 6) or false
            if Assist.combo then
                -- a flip is already under way: keep driving, then dodge toward the ball
                local ux, uy = aim({ sx = 0, sy = 0 }, me, tx, ty, 1)
                Assist.runCombo(out, now, ux or attack, uy or 0, false)
                return
            end
            if not wrongSide then
                if ty > 14 and gap < 20 then
                    jump(out, now)
                elseif Settings.BotShoot and ty < 12 and gap < Settings.AssistFlipRange and now - Assist.lastFlip > 1 then
                    local ux, uy = aim({ sx = 0, sy = 0 }, me, tx, ty, 1)
                    Assist.runCombo(out, now, ux or attack, uy or 0, true)
                end
            end
        else
            local ux, uy, d = aim(out, me, tx, ty, 1)
            if ux then
                boostIfAligned(out, me, ux, uy)
                if me.flip and d <= Settings.AssistFlipRange and now - Assist.lastFlip > 0.5 then
                    out.jp = true
                    out.sx, out.sy = ux, uy
                    Assist.lastFlip = now
                end
            end
        end
    end

    function Assist.allowed()
        local cs = Game.mod("ClientState")
        return Settings.AssistAnywhere or (cs ~= nil and cs.localSim == true)
    end
    function Assist.wanted()
        return Settings.AssistAim or Settings.AssistBoost or Settings.AssistFlip or Settings.AssistRecover
            or Settings.AssistKickoff or Settings.Bot
    end
    -- Adjusts one tick of input. Returns the adjusted table, or nil to leave the game's input alone.
    function Assist.apply(out)
        local ctl = Game.mod("Controls")
        local snap = Sim.snap
        local me = snap and snap.mine
        if not (ctl and type(ctl.isActive) == "function" and ctl.isActive() and me) then
            Assist.status = "Waiting for a match"
            return nil
        end
        if Sim.phase() ~= "Play" then
            Assist.status = "Waiting for play"
            return nil
        end
        local now = os.clock()
        if now < Assist.holdUntil then
            out.jh = true
        end
        if Settings.Bot then
            Bot.step(out, me, snap, now)
            Assist.status = "Bot is playing"
            return out
        end
        local did = {}
        if Settings.AssistKickoff and Assist.kickoff(out, me, snap, now) then
            did[#did + 1] = "kickoff"
        end
        if Assist.combo then
            Assist.runCombo(out, now, out.sx, out.sy, false)
        end
        if not me.grounded then
            local tx, ty = target(me, snap)
            local ux, uy, d
            if Settings.AssistAim then
                ux, uy, d = aim(out, me, tx, ty, Settings.AssistAimBlend)
                if ux then
                    did[#did + 1] = "aim"
                end
            else
                local dx, dy = tx - me.x, ty - me.y
                d = hyp(dx, dy)
                if d > 0.5 then
                    ux, uy = dx / d, dy / d
                end
            end
            if ux and Settings.AssistBoost then
                boostIfAligned(out, me, ux, uy)
                did[#did + 1] = "boost"
            end
            if ux and Settings.AssistFlip and me.flip and d <= Settings.AssistFlipRange and now - Assist.lastFlip > 0.5 and me.y > 2.5 then
                out.jp = true
                out.sx, out.sy = ux, uy
                Assist.lastFlip = now
                did[#did + 1] = "flip"
            end
            if Settings.AssistRecover and not (Settings.AssistAim and ux and d < 80) then
                out.sx, out.sy = me.fs, 0
                did[#did + 1] = "recover"
            end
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
        local out = { sx = sx, sy = sy, jp = jp, jh = jh, b = b, r = r, rr = rr, sf = sf }
        if Assist.wanted() and Assist.allowed() then
            local adjusted = Assist.apply(out)
            if adjusted then
                out = adjusted
            end
        elseif not Assist.wanted() then
            Assist.status = "Off"
        else
            Assist.status = "Waiting for freeplay (or allow online)"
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
    -- Hooks only once something needs it.
    function Input.ensure()
        if not Input.hooked and (Assist.wanted() or Ghost.recording or Ghost.playing) then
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
    }
    Trainer.PRESET_NAMES = { "Roll to goal", "High ball", "Shot on goal", "Save practice", "Backboard", "Custom" }
    -- The shot the sliders (or a preset) describe, in the shape the game's own placeShot takes.
    function Trainer.shot()
        local cfg = Game.cfg()
        local make = PRESETS[Settings.TrainerPreset]
        local p = make and make(cfg) or {
            car = { x = Settings.TrainerCarX, y = Settings.TrainerCarY, boost = Settings.TrainerBoost },
            ball = { x = Settings.TrainerBallX, y = Settings.TrainerBallY, vx = Settings.TrainerBallVX, vy = Settings.TrainerBallVY },
        }
        local face = Settings.TrainerFacing == "Left" and -1 or 1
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
    end
    guard("predictor", Pred.step, snap)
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
    slider(P, "PredictHorizon", "Look ahead", 0.5, 5, 1, " s")
    slider(P, "PredictRefresh", "Recalculate every", 0.05, 0.6, 2, " s", "It also recalculates the moment the ball is touched")
    slider(P, "PredictBudget", "Time per frame", 1, 8, 0, " ms", "Lower is lighter on a phone; the prediction just takes more frames to finish")
    slider(P, "PredictThickness", "Line thickness", 1, 5, 0, " px")
    toggle(P, "PredictMarks", "Mark bounces")
    color(P, "PredictColor", "Line colour")
    status(P, function()
        return Pred.status
    end)
    local A = Tab:AddRightGroupbox("Alerts and timing", "siren")
    toggle(A, "GoalAlert", "Goal and save alerts", "GOAL IN or SAVE! with the time left, from the prediction")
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
    local Tab = Window:AddTab("Assist", "wand", "Input assists and a chase bot")
    local W = Tab:AddLeftGroupbox("Where", "shield")
    toggle(W, "AssistAnywhere", "Allow in real matches", "Off keeps every assist to freeplay. On works online too, because the server simulates the inputs you send: that is competitive play against other people, so it is your call")
    status(W, function()
        return Assist.status
    end)
    local A = Tab:AddLeftGroupbox("Assists", "crosshair")
    toggle(A, "AssistAim", "Aerial aim", "In the air, points your nose at where the ball will be (the stick is the nose direction)")
    slider(A, "AssistAimBlend", "Aim strength", 0.1, 1, 2, "", "Below 1 mixes with your own stick")
    toggle(A, "AssistBoost", "Boost when lined up")
    slider(A, "AssistMinAngle", "Lined up within", 5, 60, 0, " deg")
    toggle(A, "AssistFlip", "Flip into the ball", "Dodges toward the ball when it is close and you still have a flip")
    slider(A, "AssistFlipRange", "Flip range", 6, 30, 0, " studs")
    toggle(A, "AssistRecover", "Level out", "Turns your wheels down when you are in the air and not going for the ball")
    toggle(A, "AssistKickoff", "Kickoff run", "Boost straight at the ball, then jump and flip into it")
    slider(A, "KickoffFlipDist", "Kickoff flip distance", 10, 50, 0, " studs")
    local B = Tab:AddRightGroupbox("Bot", "bot")
    toggle(B, "Bot", "Chase bot", "Plays the car for you: gets behind the ball, drives and boosts at it, jumps for high balls, flips into it. Untuned: try it in freeplay first")
    toggle(B, "BotShoot", "Bot flips into the ball")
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

notify("Loaded. Ball shows the prediction; Practice and Assist work in freeplay", 5)
