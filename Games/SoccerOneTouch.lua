--// SOCCER: ONE TOUCH ----------------------------------------------------------------------------
-- Game 7539883665 by 64 Kicks. Places: Game 102873122717288, Pro 82486549355892, Noob 81113517804181.
-- Built on Ui3.
--
-- How the game works (from its own client code):
--   Target    The ball always has a Target (a character). If the ball touches the ground twice (a bounce faster
--             than 20 studs/s on a floor facing up) while it targets you, you lose a heart. Kicking it hands the
--             Target to whoever you aimed at. One Life mode: one heart, the ball may not bounce at all.
--   Hitting   Kick (MouseButton1) and Bump (Q) need the ball within 9.75 studs of your root on your client
--             (the server allows 32). One kick and one bump per turn. Bump pops the ball straight up (45) and
--             resets the bounce count but keeps you the target. Tricks (E) have their own ranges (6 to 60
--             studs) and cooldowns.
--   Aim       Your client sends an aim point every frame (Unreliables.PlayerInfo). The server keeps it inside an
--             oval around the target (60 x 25 studs at 30+ studs apart, smaller when close) and kicks the ball
--             on an arc that lands there. Target name goes with it.
--   Physics   BallConstructor.Update: gravity -100, radius 1.25, block casts against the arena, bounce
--             reflect x (0.8, 0.95, 0.8) and x (0.8, 1, 0.8) more on floors, rolling friction, a time scale that
--             grows during the round (x1.5 Pro, x0.75 Noob) plus 0.5 for 0.3 s after each kick.
--
-- What this does: the same physics run forward with the same casts (path, bounces, the moment it costs a heart),
-- hits the ball with whatever reaches it (kick, equipped trick, bump), picks the target and landing spot the
-- receiver is least able to reach before the second bounce, walks you to the ball, and draws all of it.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local HttpService = game:GetService("HttpService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__OneTouchUnload then
    pcall(Genv.__OneTouchUnload)
end
Genv.__OneTouchRun = (Genv.__OneTouchRun or 0) + 1
local RUN = Genv.__OneTouchRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__OneTouchRun == RUN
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
    -- hitting
    AutoHit = true,         -- kick the ball the moment it is reachable
    UseTrick = true,        -- use the equipped trick instead when it is ready and reaches
    UseBump = true,         -- bump to save a heart when a kick can't happen in time
    HitDelay = 0,           -- seconds in range before hitting (looks human)
    Reach = false,          -- hit from further than the client allows (the server allows 32)
    ReachDistance = 18,
    -- aim
    SmartAim = true,
    AimTarget = "Best",     -- Best / Lowest HP / Camera
    React = 0.2,            -- reaction time assumed for players
    Bounces = "Auto",       -- Auto / Classic / No bounce
    -- moving
    AutoMove = true,
    AutoJump = true,
    KeepAway = false,
    KeepAwayDistance = 40,
    -- see
    ShowPath = true, ShowBounces = true, ShowAim = true, ShowEsp = true, ShowBanner = true, ShowRange = false,
    PathColor = Color3.fromRGB(255, 230, 90),
    -- misc
    AntiAfk = true,
}

local Connections, Cleanups = {}, {}
local function connect(signal, fn)
    local c = signal:Connect(fn)
    Connections[#Connections + 1] = c
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "ONE TOUCH", Description = text, Time = seconds or 3 })
end
local function clamp(x, a, b)
    return x < a and a or (x > b and b or x)
end
local V3 = Vector3.new
local UP = V3(0, 1, 0)

--// Game \\--
-- The game's own modules. require() returns the instances the game is already running.
local Game = { loaded = false, status = "Waiting for the game" }
local function req(inst)
    if not inst then
        return nil
    end
    local ok, m = pcall(require, inst)
    return ok and m or nil
end
function Game.load()
    if Game.loaded then
        return true
    end
    local shared = ReplicatedFirst:FindFirstChild("Shared")
    local systems = ReplicatedStorage:FindFirstChild("Systems")
    if not (shared and systems) then
        return false
    end
    Game.Actions = Game.Actions or req(shared:FindFirstChild("Actions"))
    Game.BallCls = Game.BallCls or req(shared:FindFirstChild("BallConstructor"))
    Game.Net = Game.Net or req(shared:FindFirstChild("Network"))
    Game.AC = Game.AC or req(systems:FindFirstChild("ActionController"))
    Game.BC = Game.BC or req(systems:FindFirstChild("BallController"))
    Game.Env = Game.Env or req(ReplicatedFirst:FindFirstChild("Environment"))
    Game.loaded = (Game.Actions and Game.BallCls and Game.AC and Game.BC and Game.Net) and true or false
    Game.status = Game.loaded and "Hooked into the game" or "Game modules not ready"
    return Game.loaded
end
function Game.ball()
    if not Game.loaded then
        return nil
    end
    local ok, b = pcall(Game.BC.GetMainBall, Game.BC, "Game")
    if ok and b and not b.Destroyed and b.Arena then
        return b
    end
    return nil
end
function Game.envMul()
    local e = Game.Env and Game.Env.GetEnvironment and Game.Env.GetEnvironment()
    return e == "Pro" and 1.5 or (e == "Noob" and 0.75 or 1)
end
function Game.char()
    local c = LocalPlayer.Character
    local root = c and c.PrimaryPart
    local hum = c and c:FindFirstChildOfClass("Humanoid")
    if root and hum and hum.Health > 0 then
        return c, root, hum
    end
    return nil
end
function Game.chars()
    local folder = Workspace:FindFirstChild("Characters")
    return folder and folder:GetChildren() or {}
end
function Game.playing(c)
    return c and c.Parent and c.PrimaryPart and c:GetAttribute("InGame") and (c:GetAttribute("HP") or 0) > 0
end
function Game.isBot(c)
    return Players:GetPlayerFromCharacter(c) == nil
end
function Game.enemies(me)
    local out = {}
    local team = me and me:GetAttribute("Team")
    for _, c in Game.chars() do
        if c ~= me and Game.playing(c) then
            local t = c:GetAttribute("Team")
            if not (team and t and team == t) then
                out[#out + 1] = c
            end
        end
    end
    return out
end
-- Ground bounces allowed before a heart is lost.
Game.maxHp = 0
function Game.allowed()
    if Settings.Bounces == "Classic" then
        return 1
    elseif Settings.Bounces == "No bounce" then
        return 0
    end
    local m = 0
    for _, c in Game.chars() do
        if c:GetAttribute("InGame") then
            m = math.max(m, c:GetAttribute("HP") or 0)
        end
    end
    Game.maxHp = math.max(Game.maxHp, m)
    return Game.maxHp >= 2 and 1 or 0
end
connect(Workspace:GetAttributeChangedSignal("CurrentMap"), function()
    Game.maxHp = 0
end)
function Game.ping()
    local ok, p = pcall(function()
        return LocalPlayer:GetNetworkPing()
    end)
    return ok and p or 0.1
end
-- The floor under a point, from the arena itself.
function Game.floor(ball, x, z, fallback)
    local hit = Workspace:Raycast(V3(x, ball.Arena.Base.Position.Y + 150, z), V3(0, -400, 0), ball.Params)
    return hit and hit.Position.Y or fallback, hit
end

--// Phys \\--
--@@PHYS_BEGIN
-- Ports of the game's own ball maths (ReplicatedFirst.Shared.BallConstructor).
local Phys = { R = 1.25 }

-- CalculateKickVelocity: the arc from s to the aim point p (grav = -ball.Gravity, 100).
function Phys.kickVelocity(sx, sy, sz, px, py, pz, grav)
    local ddx, ddy, ddz = sx - px, sy - py, sz - pz
    local apex = math.max(10, math.sqrt(ddx * ddx + ddy * ddy + ddz * ddz) / 4)
    if math.abs(sy - py) <= 8 then
        py = sy
    end
    local hx, hz = px - sx, pz - sz
    local hd = math.sqrt(hx * hx + hz * hz)
    if hd < 0.001 then
        return 0, 0, 0
    end
    local slope = math.clamp(-((py - sy) / hd), 0, 1)
    local w = 1 - slope
    local top = math.max(py + apex * w, sy + 0.1, py + 0.1)
    local up, down = top - sy, top - py
    if grav <= 0 or up < -100 or down < -100 then
        return 0, 0, 0
    end
    local t1 = math.sqrt(math.max(0.01, math.abs(up)) * 2 / grav)
    local T = t1 + math.sqrt(math.max(0.01, math.abs(down)) * 2 / grav)
    if T <= 0.0001 then
        return 0, 0, 0
    end
    local vy = grav * t1
    local vh = hd / T
    local ang = math.atan2(hz, hx)
    local k = slope * slope * 2
    local rx = math.cos(ang) * vh * w + (px - sx) / T * k
    local ry = vy * w + (py - sy) / T * k
    local rz = math.sin(ang) * vh * w + (pz - sz) / T * k
    if rx * rx + ry * ry + rz * rz > 1e6 then
        return 0, 0, 0
    end
    return rx, ry, rz
end

-- The aim oval: CFrame.lookAt(targetXZ, kickerXZ). Local x is sideways, local z is away from the kicker.
-- Returns the frame and the half sizes the game clamps to.
function Phys.oval(kx, kz, tx, tz)
    local fx, fz = kx - tx, kz - tz
    local d = math.sqrt(fx * fx + fz * fz)
    if d < 1e-4 then
        return nil
    end
    fx, fz = fx / d, fz / d
    local s = math.clamp((d + 10) / 40, 0, 1)
    -- right = look x up = (-fz, 0, fx)
    return { fx = fx, fz = fz, rx = -fz, rz = fx, a = 60 * s / 2, b = 25 * s / 2, tx = tx, tz = tz }
end
function Phys.ovalWorld(o, lx, lz)
    -- world = T + right * lx - look * lz
    return o.tx + o.rx * lx - o.fx * lz, o.tz + o.rz * lx - o.fz * lz
end
function Phys.ovalLocal(o, x, z)
    local dx, dz = x - o.tx, z - o.tz
    return dx * o.rx + dz * o.rz, -(dx * o.fx + dz * o.fz)
end

-- One step of BallConstructor.Update on a flat floor at floorY (no walls but the arena bounds).
-- st: x y z vx vy vz reg act; W: g dt slope abil mod game envMul floor bx0 bx1 bz0 bz1 ymin ymax.
-- Returns true when the step bounced on the floor faster than 20 (the bounce that counts).
function Phys.flatStep(st, W)
    local R = Phys.R
    local ts = (st.reg + st.act + W.abil) * W.mod
    local d = W.dt * ts
    if W.game then
        st.reg = st.reg + d / 75 * W.envMul
    end
    st.act = math.max(0, st.act - W.slope * W.dt)
    local x, y, z = st.x, st.y, st.z
    local vx, vy, vz = st.vx, st.vy - W.g * d, st.vz
    local nx, ny, nz = x + vx * d, y + vy * d, z + vz * d
    local dx, dy, dz = nx - x, ny - y, nz - z
    local dl = math.sqrt(dx * dx + dy * dy + dz * dz)
    local counted = false
    if dl > 0 and (vx ~= 0 or vy ~= 0 or vz ~= 0) then
        local uy = dy / dl
        -- Blockcast of a cube of side R from the old centre, R past the new one.
        if uy < 0 and y + uy * (R + dl) - R / 2 <= W.floor then
            vy = -vy * 0.95
            vx, vz = vx * 0.64, vz * 0.64
            counted = vx * vx + vy * vy + vz * vz > 400
        end
    end
    nx = math.clamp(nx, W.bx0, W.bx1)
    ny = math.clamp(ny, W.ymin, W.ymax)
    nz = math.clamp(nz, W.bz0, W.bz1)
    -- Ground ray of 1.2 R: snaps onto the floor and rolls with friction.
    if ny - W.floor <= R * 1.2 and ny >= W.floor then
        ny = W.floor + R * 1.2
        local h = math.sqrt(vx * vx + vz * vz)
        if h > 0 then
            local k = math.max(0, h - h * 0.2 * d) / h
            vx, vz = vx * k, vz * k
        end
    end
    st.x, st.y, st.z, st.vx, st.vy, st.vz = nx, ny, nz, vx, vy, vz
    return counted
end

-- The same step with the arena's real geometry: the exact casts the game makes.
function Phys.realStep(st, W, params)
    local R = Phys.R
    local ts = (st.reg + st.act + W.abil) * W.mod
    local d = W.dt * ts
    if W.game then
        st.reg = st.reg + d / 75 * W.envMul
    end
    st.act = math.max(0, st.act - W.slope * W.dt)
    local p = st.p
    local v = st.v + V3(0, -W.g * d, 0)
    local np = p + v * d
    local delta = np - p
    local counted, bounced = false, false
    if v.Magnitude > 0 and delta.Magnitude > 0 then
        local hit = Workspace:Blockcast(CFrame.lookAt(p, np), V3(R, R, R), delta.Unit * (R + delta.Magnitude), params)
        if not hit then
            hit = Workspace:Raycast(p, delta, params)
            if hit then
                np = hit.Position + delta.Unit * R
            end
        end
        if hit then
            local n = hit.Normal
            local r = (v - 2 * v:Dot(n) * n) * V3(0.8, 0.95, 0.8)
            if n.Y > 0.8 then
                r = r * V3(0.8, 1, 0.8)
            end
            v = r
            bounced = true
            counted = n.Y > 0.8 and v.Magnitude > 20
        end
    end
    np = V3(math.clamp(np.X, W.bx0, W.bx1), math.clamp(np.Y, W.ymin, W.ymax), math.clamp(np.Z, W.bz0, W.bz1))
    local g = Workspace:Raycast(np, V3(0, -R * 1.2, 0), params)
    if g then
        np = g.Position + V3(0, R * 1.2, 0)
        local h = V3(v.X, 0, v.Z)
        local hm = h.Magnitude
        if hm > 0 then
            v = h - h.Unit * math.clamp(hm * 0.2 * d, 0, hm) + V3(0, v.Y, 0)
        end
    end
    st.p, st.v = np, v
    return counted, bounced
end

-- The world the steps need, read from a ball.
function Phys.world(ball, dt)
    local size, pos = ball.Arena.Base.Size * 0.5, ball.Arena.Base.Position
    local R = Phys.R
    return {
        g = -(ball.Gravity or -100), dt = dt, slope = 0.5 / 0.3,
        abil = (ball.TimeScale and ball.TimeScale.Ability) or 0, mod = ball.TimeScaleModifier or 1,
        game = ball.Type == "Game", envMul = Game.envMul(),
        bx0 = pos.X - size.X + R, bx1 = pos.X + size.X - R,
        bz0 = pos.Z - size.Z + R, bz1 = pos.Z + size.Z - R,
        ymin = pos.Y + size.Y / 2 + R, ymax = pos.Y + 100,
        floor = pos.Y + size.Y,
    }
end
--@@PHYS_END

--// Forecast \\--
-- The ball run forward from where it is now, with the real casts, every frame. A run is kept while the ball
-- still agrees with it (so the work is spread out) and rebuilt the moment it doesn't.
local Forecast = {
    path = {},        -- { t = seconds from now, p = Vector3 }
    bounces = {},     -- { t, p, counted }
    damageT = nil, damageP = nil,
    status = "No ball", rebuilds = 0,
}
local Run = nil
local DT_MIN = 1 / 120
local HORIZON = 3
local BUDGET = 0.0015

local function timescaleNow(ball)
    local ts = ball.TimeScale or {}
    return ts.Regular or 0.7, ts.Actions or 0
end

function Forecast.build(ball, now, dt)
    local W = Phys.world(ball, dt)
    local reg, act = timescaleNow(ball)
    if Forecast.lastAct and act < Forecast.lastAct and Forecast.lastActT then
        local s = (Forecast.lastAct - act) / math.max(1e-3, now - Forecast.lastActT)
        if s > 0.2 and s < 20 then
            W.slope = s
        end
    end
    Run = {
        t0 = now, W = W, st = { p = ball.Position, v = ball.Velocity, reg = reg, act = act },
        pts = { { t = 0, p = ball.Position, v = ball.Velocity } }, n = 0,
        bounces = {}, counted = (ball.ActionCache and ball.ActionCache.GroundBounces) or 0,
        allowed = Game.allowed(), done = false, target = ball.Target,
    }
    Forecast.rebuilds += 1
end

function Forecast.extend(ball, deadline)
    local r = Run
    local params = ball.Params
    while not r.done and r.n * r.W.dt < HORIZON do
        if os.clock() > deadline then
            break
        end
        local counted, bounced = Phys.realStep(r.st, r.W, params)
        r.n += 1
        local t = r.n * r.W.dt
        r.pts[#r.pts + 1] = { t = t, p = r.st.p, v = r.st.v }
        if bounced then
            r.bounces[#r.bounces + 1] = { t = t, p = r.st.p, counted = counted }
        end
        if counted then
            r.counted += 1
            if r.target and r.counted > r.allowed then
                r.damageT, r.damageP = t, r.st.p
                r.done = true
            end
        end
    end
end

-- Where the run says the ball is e seconds after it started.
local function runAt(r, e)
    local dt = r.W.dt
    local i = e / dt
    local a = math.floor(i)
    local pa, pb = r.pts[a + 1], r.pts[a + 2]
    if not pa then
        return nil
    end
    if not pb then
        return pa.p, pa.v
    end
    local f = i - a
    return pa.p:Lerp(pb.p, f), pa.v:Lerp(pb.v, f)
end

function Forecast.step(ball, now, frameDt)
    if not ball or ball.Frozen then
        Run = nil
        Forecast.path, Forecast.bounces, Forecast.damageT, Forecast.damageP = {}, {}, nil, nil
        Forecast.status = ball and "Ball frozen" or "No ball"
        return
    end
    local _, act = timescaleNow(ball)
    if ball.BezierConnection or ball.UpdateThread and ball.Velocity.Magnitude < 1e-3 then
        -- a trick curve or a kick wind-up: the ball is being placed by the game, not by physics
        Run = nil
        Forecast.path, Forecast.bounces, Forecast.damageT, Forecast.damageP = {}, {}, nil, nil
        Forecast.status = "Ball on a trick curve"
        Forecast.lastAct, Forecast.lastActT = act, now
        return
    end
    local dt = math.max(DT_MIN, frameDt)
    local fresh = false
    if Run and Run.target == ball.Target and math.abs(Run.W.dt - dt) < 0.004 then
        local p, v = runAt(Run, now - Run.t0)
        if not p or (p - ball.Position).Magnitude > 0.6 or (v - ball.Velocity).Magnitude > 4 then
            fresh = true
        end
    else
        fresh = true
    end
    if fresh then
        Forecast.build(ball, now, dt)
    end
    Forecast.lastAct, Forecast.lastActT = act, now
    Forecast.extend(ball, os.clock() + (fresh and math.max(BUDGET, 0.003) or BUDGET))
    -- publish, relative to now
    local e = now - Run.t0
    local path = { { t = 0, p = ball.Position } }
    for _, s in Run.pts do
        if s.t > e then
            path[#path + 1] = { t = s.t - e, p = s.p }
        end
    end
    local bounces = {}
    for _, b in Run.bounces do
        if b.t > e then
            bounces[#bounces + 1] = { t = b.t - e, p = b.p, counted = b.counted }
        end
    end
    Forecast.path, Forecast.bounces = path, bounces
    Forecast.damageT = Run.damageT and Run.damageT - e or nil
    Forecast.damageP = Run.damageP
    Forecast.status = ("%.1f s ahead, rebuilt %d times"):format(math.max(0, Run.n * Run.W.dt - e), Forecast.rebuilds)
end

-- The ball e seconds from now (nil past the forecast).
function Forecast.at(e)
    local path = Forecast.path
    for i = 2, #path do
        if path[i].t >= e then
            local a, b = path[i - 1], path[i]
            local f = (e - a.t) / math.max(1e-6, b.t - a.t)
            return a.p:Lerp(b.p, f)
        end
    end
    return nil
end

--// Reach \\--
-- How far a root can be from the ball and still hit it.
local Reach = {}
function Reach.kick()
    return (Settings.Reach and math.max(9.75, Settings.ReachDistance)) or 9.75
end
-- Horizontal radius left at a height difference dy (the game measures straight 3D distance to the root).
function Reach.flat(range, dy)
    if math.abs(dy) >= range then
        return nil
    end
    return math.sqrt(range * range - dy * dy)
end

--// Aim \\--
-- For every enemy, kicks to points across their oval are played out on the flat-floor port, against how fast
-- they can get within reach (35 studs/s once targeted, their reaction time, a jump). The point they are worst at
-- reaching before the heart-costing bounce wins.
local Hit = { firedAt = 0, inRangeSince = nil, status = "Idle", last = "" }
local Aim = {
    target = nil, point = nil, ray = nil, score = nil, damageT = nil, changedAt = 0,
    results = {}, order = {}, cursor = 0, status = "Idle",
}
local RINGS = { 0, 0.45, 0.75, 0.93 }
local SPOKES = 10
local SIM_DT = 1 / 30

-- How well the receiver can reach a kick to (px, pz). Higher is better for us.
local function scoreKick(ctx, rec, px, pz)
    local W = ctx.W
    local vx, vy, vz = Phys.kickVelocity(ctx.sx, ctx.sy, ctx.sz, px, W.floor, pz, W.g)
    if vx == 0 and vy == 0 and vz == 0 then
        return -1e9, nil
    end
    local st = { x = ctx.sx, y = ctx.sy, z = ctx.sz, vx = vx, vy = vy, vz = vz, reg = ctx.reg, act = 0.5 }
    local counted, allowed = 0, ctx.allowed
    local worst = 1e9
    local t = 0
    local react, speed, range = rec.react, rec.speed, rec.range
    local qx, qz, qvx, qvz, hy = rec.x, rec.z, rec.vx, rec.vz, rec.hy
    local damageT = nil
    while t < 4 do
        local c = Phys.flatStep(st, W)
        t += SIM_DT
        if c then
            counted += 1
        end
        -- can they be within range of the ball at t?
        local lead = math.min(t, react)
        local ex, ez = qx + qvx * lead, qz + qvz * lead
        local dx, dz = st.x - ex, st.z - ez
        local hd = math.sqrt(dx * dx + dz * dz)
        local dy = st.y - hy
        local lift = (t > react + 0.2) and 8 or 0
        if dy > 0 then
            dy = math.max(0, dy - lift)
        end
        local rr = Reach.flat(range, dy)
        if rr then
            local m = hd - rr - speed * math.max(0, t - react)
            if m < worst then
                worst = m
            end
        end
        if counted > allowed then
            damageT = t
            break
        end
    end
    if worst == 1e9 then
        worst = 50
    end
    return worst - 0.3 * (damageT or 4), damageT
end

-- What we need about one receiver.
local function receiver(c, floorY)
    local root = c.PrimaryPart
    local v = root.AssemblyLinearVelocity
    local mod = (c:GetAttribute("SpeedModifier") or 1) * (c:GetAttribute("SpeedMultiplier_Terminator") or 1)
    local bot = Game.isBot(c)
    return {
        x = root.Position.X, z = root.Position.Z, vx = v.X, vz = v.Z,
        hy = floorY + 3, speed = 35 * mod, range = bot and 8 or 9.75, react = bot and 0.05 or Settings.React,
    }
end

-- Best point in one enemy's oval.
function Aim.evaluate(ball, me, root, enemy)
    local W = Phys.world(ball, SIM_DT)
    local tpos = enemy.PrimaryPart.Position
    local floorY = Game.floor(ball, tpos.X, tpos.Z, W.floor)
    W.floor = floorY
    local o = Phys.oval(root.Position.X, root.Position.Z, tpos.X, tpos.Z)
    if not o then
        return nil
    end
    local look = Workspace.CurrentCamera.CFrame.LookVector
    local s = root.Position + look * 1.5
    local reg = timescaleNow(ball)
    local ctx = { W = W, sx = s.X, sy = s.Y, sz = s.Z, reg = reg, allowed = Game.allowed() }
    local rec = receiver(enemy, floorY)
    local best, bx, bz, bt = -1e9, nil, nil, nil
    for ri, r in RINGS do
        local n = ri == 1 and 1 or SPOKES
        for k = 0, n - 1 do
            local a = (k + (ri % 2) * 0.5) / n * math.pi * 2
            local lx, lz = math.cos(a) * o.a * r, math.sin(a) * o.b * r
            local px, pz = Phys.ovalWorld(o, lx, lz)
            px, pz = math.clamp(px, W.bx0, W.bx1), math.clamp(pz, W.bz0, W.bz1)
            local sc, dT = scoreKick(ctx, rec, px, pz)
            if sc > best then
                best, bx, bz, bt = sc, px, pz, dT
            end
        end
    end
    if not bx then
        return nil
    end
    return { score = best, x = bx, z = bz, damageT = bt, at = os.clock(), oval = o, floor = floorY }
end

function Aim.clear()
    Aim.target, Aim.point, Aim.ray, Aim.score, Aim.damageT = nil, nil, nil, nil, nil
end

function Aim.ready(now)
    return Aim.point ~= nil and now - Aim.changedAt > math.max(0.08, Game.ping() + 0.03)
end

function Aim.step(ball, me, root, mine, now)
    if not (Settings.SmartAim and ball and me) then
        Aim.clear()
        Aim.status = Settings.SmartAim and "No ball" or "Off"
        return
    end
    if not mine then
        Aim.clear()
        Aim.results = {}
        Aim.status = "Waiting to be the target"
        return
    end
    if now - Hit.firedAt < 0.5 then
        Aim.status = "Locked for the kick"
        return
    end
    local enemies = Game.enemies(me)
    if #enemies == 0 then
        Aim.clear()
        Aim.status = "No one to aim at"
        return
    end
    -- one enemy a frame
    Aim.cursor = Aim.cursor % #enemies + 1
    local e = enemies[Aim.cursor]
    local res = Aim.evaluate(ball, me, root, e)
    Aim.results[e] = res
    -- pick
    local camTarget = nil
    if Settings.AimTarget == "Camera" and Aim.origGAP then
        local ok, _, t = pcall(Aim.origGAP, Game.BC)
        camTarget = ok and t or nil
    end
    local minHp = math.huge
    for _, c in enemies do
        minHp = math.min(minHp, c:GetAttribute("HP") or 0)
    end
    local pick, pickScore = nil, -math.huge
    for _, c in enemies do
        local r = Aim.results[c]
        if r and os.clock() - r.at < 0.6 then
            local ok = true
            if Settings.AimTarget == "Lowest HP" and (c:GetAttribute("HP") or 0) > minHp then
                ok = false
            elseif Settings.AimTarget == "Camera" and camTarget and c ~= camTarget then
                ok = false
            end
            if ok then
                local sc = r.score + (((c:GetAttribute("HP") or 2) <= 1) and 2 or 0)
                if c == Aim.target then
                    sc += 1 -- don't flip between near-equal choices
                end
                if sc > pickScore then
                    pick, pickScore = c, sc
                end
            end
        end
    end
    if not pick then
        return
    end
    local r = Aim.results[pick]
    local floorY, ray = Game.floor(ball, r.x, r.z, r.floor)
    local point = V3(r.x, floorY, r.z)
    if pick ~= Aim.target or not Aim.point or (Aim.point - point).Magnitude > 4 then
        Aim.changedAt = now
    end
    Aim.target, Aim.point, Aim.ray, Aim.score, Aim.damageT, Aim.oval = pick, point, ray, r.score, r.damageT, r.oval
    Aim.status = ("%s, %s"):format(pick.Name, r.score > 0 and ("out of reach by %.1f"):format(r.score) or "reachable")
end

--// Hit \\--
-- Uses the game's own actions. In range it presses the action like the button does (ActionController). With
-- Reach on and the ball further than the client allows, it plays the same action locally and sends the same
-- DoAction message the button sends; the server checks its own, wider range.
local function info(name, me, ball)
    local obj = Game.AC:GetInputObject(name)
    if not (obj and obj.Enabled) then
        return nil
    end
    local ok, fn = pcall(obj.Activation)
    if not ok or type(fn) ~= "function" then
        return nil
    end
    local ok2, data = pcall(fn)
    if not ok2 or type(data) ~= "table" then
        return nil
    end
    data.MoveDirection = me.Humanoid.MoveDirection
    return data, obj
end

local function verify(name, me, ball)
    local act = Game.Actions[name]
    if not act then
        return false
    end
    local data = info(name, me, ball) or {}
    local ok, can = pcall(act.Verify, me, data, ball)
    return ok and can
end

local function regular(name, me, ball)
    local act = Game.Actions[name]
    local ok, can = pcall(act.RegularChecks, me, ball)
    if not (ok and can) then
        return false
    end
    if name ~= "Trick" and Workspace:GetServerTimeNow() - (ball.ActionTime or 0) < (ball.ActionLength or 0) then
        return false
    end
    return true
end

-- Press it the way the button does.
local function press(name)
    task.spawn(function()
        pcall(Game.AC.FireAction, Game.AC, name)
    end)
end

-- The same action from further away.
local function reachHit(name, me, ball)
    local data, obj = info(name, me, ball)
    if not data then
        return false
    end
    local act = Game.Actions[name]
    -- the target the server will use (Verify fills it the same way)
    pcall(act.Verify, me, data, ball)
    if obj.Invoke then
        ball.ActionTime = Workspace:GetServerTimeNow()
        ball.ActionLength = 1
        Game.Net:FireServer("DoAction", name, ball.ID, data)
    else
        task.spawn(function()
            pcall(act.Activation, me, data, ball, function()
                pcall(act.Done, me, data, ball)
            end)
        end)
        Game.Net:FireServer("DoAction", name, ball.ID, data)
    end
    return true
end

local function trickReady(me, ball)
    local obj = Game.AC:GetInputObject("Trick")
    if not (obj and obj.Enabled) then
        return false
    end
    local cd = Game.Actions.Trick.Cooldowns[me]
    if cd and cd > Workspace:GetServerTimeNow() then
        return false
    end
    return regular("Trick", me, ball)
end

function Hit.step(ball, me, root, mine, now)
    if not (Settings.AutoHit and ball and me and mine) then
        Hit.inRangeSince = nil
        Hit.status = Settings.AutoHit and (mine and "No ball" or "Not the target") or "Off"
        return
    end
    if now - Hit.firedAt < 0.35 then
        return
    end
    local dist = (ball.Position - root.Position).Magnitude
    local soon = Forecast.at(0.12)
    local leaving = soon and (soon - root.Position).Magnitude > dist + 0.5
    local danger = (Forecast.damageT and Forecast.damageT < 0.35) or false

    -- trick first: its own check says whether it reaches
    if Settings.UseTrick and trickReady(me, ball) and verify("Trick", me, ball) then
        if not Settings.SmartAim or Aim.ready(now) or danger or leaving then
            Hit.firedAt, Hit.last = now, "trick"
            press("Trick")
            Hit.status = "Trick"
            return
        end
    end

    local kickOk = regular("KickBall", me, ball)
    local inClient = kickOk and verify("KickBall", me, ball)
    local inReach = kickOk and (inClient or (Settings.Reach and dist <= Reach.kick()))
    if inReach then
        Hit.inRangeSince = Hit.inRangeSince or now
        local waited = now - Hit.inRangeSince >= Settings.HitDelay
        local aimed = not Settings.SmartAim or Aim.ready(now)
        if (waited and aimed) or danger or leaving then
            Hit.firedAt = now
            if inClient then
                press("KickBall")
                Hit.last, Hit.status = "kick", "Kick"
            else
                reachHit("KickBall", me, ball)
                Hit.last, Hit.status = "reach kick", ("Kick from %.1f studs"):format(dist)
            end
            return
        end
        Hit.status = aimed and "Waiting the hit delay" or "Settling the aim"
        return
    end
    Hit.inRangeSince = nil

    -- bump when a kick can't happen and the heart is about to go
    if Settings.UseBump and not kickOk and danger and regular("BumpBall", me, ball) then
        if verify("BumpBall", me, ball) then
            Hit.firedAt, Hit.last, Hit.status = now, "bump", "Bump"
            press("BumpBall")
            return
        elseif Settings.Reach and dist <= Reach.kick() then
            Hit.firedAt, Hit.last, Hit.status = now, "reach bump", "Bump from further"
            reachHit("BumpBall", me, ball)
            return
        end
    end
    Hit.status = ("Ball %.1f studs away"):format(dist)
end

--// Move \\--
-- Walks you to where you meet the ball (Humanoid:MoveTo), only while you aren't moving yourself.
local Move = { active = false, status = "Idle", point = nil }
local Controls = nil
task.spawn(function()
    pcall(function()
        local pm = LocalPlayer:WaitForChild("PlayerScripts", 10):WaitForChild("PlayerModule", 10)
        Controls = require(pm):GetControls()
    end)
end)
local MOVE_KEYS = { Enum.KeyCode.W, Enum.KeyCode.A, Enum.KeyCode.S, Enum.KeyCode.D, Enum.KeyCode.Up, Enum.KeyCode.Down, Enum.KeyCode.Left, Enum.KeyCode.Right }
local function userMoving()
    if Controls then
        local ok, v = pcall(Controls.GetMoveVector, Controls)
        if ok and v and v.Magnitude > 0.05 then
            return true
        end
    end
    if UserInputService:GetFocusedTextBox() then
        return false
    end
    for _, k in MOVE_KEYS do
        if UserInputService:IsKeyDown(k) then
            return true
        end
    end
    return false
end

local function stopMove(hum, root)
    if Move.active then
        Move.active = false
        pcall(hum.MoveTo, hum, root.Position)
    end
    Move.point = nil
end

-- Earliest point on the forecast we can be in range of.
local function intercept(root, hum, ball)
    local range = Reach.kick() - 1
    local speed = math.max(1, hum.WalkSpeed)
    local rp = root.Position
    local last = nil
    for i = 2, #Forecast.path do
        local s = Forecast.path[i]
        local dy = s.p.Y - rp.Y
        local lift = Settings.AutoJump and 8 or 0
        local dyEff = dy > 0 and math.max(0, dy - lift) or dy
        local rr = Reach.flat(range, dyEff)
        if rr then
            local dx, dz = s.p.X - rp.X, s.p.Z - rp.Z
            local hd = math.sqrt(dx * dx + dz * dz)
            if hd - rr <= speed * s.t then
                return s, dy
            end
            last = s
        end
        if Forecast.damageT and s.t > Forecast.damageT then
            break
        end
    end
    return last, last and (last.p.Y - rp.Y) or 0
end

function Move.step(ball, me, root, hum, mine, now)
    if not (ball and me and hum) then
        Move.status = "Idle"
        return
    end
    if userMoving() then
        if Move.active then
            Move.active = false
        end
        Move.point = nil
        Move.status = "You are moving"
        return
    end
    if mine and Settings.AutoMove then
        local s, dy = intercept(root, hum, ball)
        local goal = s and s.p or ball.Position
        local dist = (ball.Position - root.Position).Magnitude
        if dist <= Reach.kick() - 1 then
            goal = ball.Position
        end
        Move.point = V3(goal.X, root.Position.Y, goal.Z)
        hum:MoveTo(Move.point)
        Move.active = true
        if Settings.AutoJump and s and dy and dy > Reach.kick() - 2 and hum.FloorMaterial ~= Enum.Material.Air then
            local hd = (V3(s.p.X, 0, s.p.Z) - V3(root.Position.X, 0, root.Position.Z)).Magnitude
            if s.t < 0.45 and hd < Reach.kick() + 6 then
                hum.Jump = true
            end
        end
        Move.status = s and ("Meeting the ball in %.2f s"):format(s.t) or "Chasing"
        return
    end
    if not mine and Settings.KeepAway and ball.Target and ball.Target ~= me and ball.Target.PrimaryPart then
        local kp = ball.Target.PrimaryPart.Position
        local away = V3(root.Position.X - kp.X, 0, root.Position.Z - kp.Z)
        local d = away.Magnitude
        if d < Settings.KeepAwayDistance - 2 then
            local dir = d > 0.1 and away.Unit or V3(1, 0, 0)
            local W = Phys.world(ball, 1 / 60)
            local gx = clamp(kp.X + dir.X * (Settings.KeepAwayDistance + 2), W.bx0 + 5, W.bx1 - 5)
            local gz = clamp(kp.Z + dir.Z * (Settings.KeepAwayDistance + 2), W.bz0 + 5, W.bz1 - 5)
            Move.point = V3(gx, root.Position.Y, gz)
            hum:MoveTo(Move.point)
            Move.active = true
            Move.status = "Keeping away from " .. ball.Target.Name
            return
        end
    end
    stopMove(hum, root)
    Move.status = "Idle"
end

--// Hooks \\--
-- Smart aim feeds the game's own aim: GetAimPosition picks who (the Target name sent to the server) and
-- ProcessAimPosition picks where (the AimPosition sent, and the aim marker the game draws).
local Hooks = { done = false }
function Hooks.install()
    if Hooks.done or not Game.loaded then
        return
    end
    local BC, Cls = Game.BC, Game.BallCls
    local origGAP, origPAP = BC.GetAimPosition, Cls.ProcessAimPosition
    if type(origGAP) ~= "function" or type(origPAP) ~= "function" then
        return
    end
    Aim.origGAP = origGAP
    BC.GetAimPosition = function(self, ...)
        local p, t = origGAP(self, ...)
        if alive() and Settings.SmartAim and Aim.target and Aim.target.Parent then
            return p, Aim.target
        end
        return p, t
    end
    Cls.ProcessAimPosition = function(self, kicker, target, look, ...)
        if alive() and Settings.SmartAim and Aim.point and look ~= nil and kicker == LocalPlayer.Character and target == Aim.target then
            return Aim.point, Aim.ray
        end
        return origPAP(self, kicker, target, look, ...)
    end
    Hooks.done = true
    Cleanups[#Cleanups + 1] = function()
        if BC.GetAimPosition ~= origGAP then
            BC.GetAimPosition = origGAP
        end
        if Cls.ProcessAimPosition ~= origPAP then
            Cls.ProcessAimPosition = origPAP
        end
    end
end

--// Draw \\--
local Draw = { ok = typeof(Drawing) == "table" or type(Drawing) == "table" }
local Pools = {}
local function pool(class)
    local p = Pools[class]
    if not p then
        p = { list = {}, used = 0 }
        Pools[class] = p
    end
    return p
end
local function take(class)
    if not Draw.ok then
        return nil
    end
    local p = pool(class)
    p.used += 1
    local o = p.list[p.used]
    if not o then
        local ok, made = pcall(Drawing.new, class)
        if not ok then
            Draw.ok = false
            return nil
        end
        o = made
        if class == "Text" then
            o.Center, o.Outline, o.Size = true, true, 15
        elseif class == "Circle" then
            o.Filled, o.NumSides, o.Thickness = false, 24, 2
        else
            o.Thickness = 2
        end
        p.list[p.used] = o
    end
    o.Visible = true
    return o
end
local function beginDraw()
    for _, p in Pools do
        p.used = 0
    end
end
local function endDraw()
    for _, p in Pools do
        for i = p.used + 1, #p.list do
            p.list[i].Visible = false
        end
    end
end
Cleanups[#Cleanups + 1] = function()
    for _, p in Pools do
        for _, o in p.list do
            pcall(function()
                o:Remove()
            end)
        end
    end
end

local function screen(p)
    local v, on = Workspace.CurrentCamera:WorldToViewportPoint(p)
    return Vector2.new(v.X, v.Y), v.Z > 0, on
end
local function line(a, b, color, thick)
    local sa, fa = screen(a)
    local sb, fb = screen(b)
    if not (fa and fb) then
        return
    end
    local l = take("Line")
    if l then
        l.From, l.To, l.Color, l.Thickness, l.Transparency = sa, sb, color, thick or 2, 1
    end
end
local function circle(p, radius, color)
    local s, front = screen(p)
    if not front then
        return
    end
    local c = take("Circle")
    if c then
        c.Position, c.Radius, c.Color, c.Transparency = s, radius, color, 1
    end
end
local function text(p, str, color, size)
    local s, front = screen(p)
    if not front then
        return
    end
    local t = take("Text")
    if t then
        t.Position, t.Text, t.Color, t.Size = s, str, color, size or 15
    end
end
local function ring(center, radius, color)
    local prev = nil
    for i = 0, 24 do
        local a = i / 24 * math.pi * 2
        local p = center + V3(math.cos(a) * radius, 0, math.sin(a) * radius)
        if prev then
            line(prev, p, color, 1)
        end
        prev = p
    end
end

local RED, ORANGE, GREEN, WHITE, CYAN = Color3.fromRGB(255, 70, 60), Color3.fromRGB(255, 160, 50), Color3.fromRGB(80, 230, 120), Color3.new(1, 1, 1), Color3.fromRGB(90, 200, 255)
local Banner = nil

function Draw.frame(ball, me, root, mine, now)
    beginDraw()
    if ball then
        -- path
        if Settings.ShowPath and #Forecast.path > 1 then
            local path = Forecast.path
            local stepN = math.max(1, math.floor(#path / 90))
            local firstBounce = Forecast.bounces[1] and Forecast.bounces[1].t or math.huge
            local prev = path[1]
            for i = 1 + stepN, #path, stepN do
                local s = path[i]
                local col = Settings.PathColor
                if Forecast.damageT and s.t > Forecast.damageT - 0.5 then
                    col = RED
                elseif s.t > firstBounce then
                    col = ORANGE
                end
                line(prev.p, s.p, col, 2)
                prev = s
            end
        end
        if Settings.ShowBounces then
            local n = (ball.ActionCache and ball.ActionCache.GroundBounces) or 0
            for _, b in Forecast.bounces do
                if b.counted then
                    n += 1
                    circle(b.p, 7, n > Game.allowed() and RED or ORANGE)
                    text(b.p + V3(0, 3, 0), ("%d  %.2fs"):format(n, b.t), n > Game.allowed() and RED or ORANGE, 14)
                end
            end
            if Forecast.damageT and Forecast.damageP then
                local who = ball.Target and ball.Target.Name or "?"
                text(Forecast.damageP + V3(0, 6, 0), ("%s loses a heart in %.2f s"):format(who, Forecast.damageT), RED, 16)
            end
        end
        -- range
        if Settings.ShowRange and root then
            ring(root.Position - V3(0, 2.8, 0), 9.75, mine and GREEN or WHITE)
            if Settings.Reach then
                ring(root.Position - V3(0, 2.8, 0), Reach.kick(), CYAN)
            end
        end
        -- aim
        if Settings.ShowAim and mine and Aim.point and Aim.oval then
            local o = Aim.oval
            local y = Aim.point.Y + 0.3
            local prev = nil
            for i = 0, 32 do
                local a = i / 32 * math.pi * 2
                local x, z = Phys.ovalWorld(o, math.cos(a) * o.a, math.sin(a) * o.b)
                local p = V3(x, y, z)
                if prev then
                    line(prev, p, CYAN, 1)
                end
                prev = p
            end
            circle(Aim.point, 9, GREEN)
            text(Aim.point + V3(0, 4, 0), Aim.target and ("aim: " .. Aim.target.Name) or "aim", GREEN, 14)
        end
        if Settings.ShowAim and Move.point and Move.active then
            circle(Move.point, 5, WHITE)
        end
    end
    -- players
    if Settings.ShowEsp then
        for _, c in Game.chars() do
            if c ~= me and Game.playing(c) then
                local hp = c:GetAttribute("HP") or 0
                local isTarget = ball and ball.Target == c
                local d = root and math.floor((c.PrimaryPart.Position - root.Position).Magnitude) or 0
                local label = ("%s  %s  %dm%s"):format(c.Name, string.rep("<3", hp), d, isTarget and "  TARGET" or "")
                text(c.PrimaryPart.Position + V3(0, 4.5, 0), label, isTarget and RED or (Aim.target == c and GREEN or WHITE), 14)
            end
        end
    end
    endDraw()
    -- banner
    if Banner then
        local show = Settings.ShowBanner and ball ~= nil
        Banner.Visible = show and Draw.ok
        if show then
            local cam = Workspace.CurrentCamera
            Banner.Position = Vector2.new(cam.ViewportSize.X / 2, 70)
            if mine then
                local parts = { "YOU ARE THE TARGET" }
                if Forecast.damageT then
                    parts[#parts + 1] = ("heart in %.2f s"):format(Forecast.damageT)
                end
                parts[#parts + 1] = Hit.status
                if Aim.target then
                    parts[#parts + 1] = "aim " .. Aim.status
                end
                Banner.Text = table.concat(parts, "  |  ")
                Banner.Color = RED
            else
                local t = ball.Target
                Banner.Text = t and ("Ball on %s%s"):format(t.Name, Forecast.damageT and ("  |  heart in %.2f s"):format(Forecast.damageT) or "") or "Ball free"
                Banner.Color = WHITE
            end
        end
    end
end
if Draw.ok then
    local ok, b = pcall(Drawing.new, "Text")
    if ok then
        Banner = b
        Banner.Center, Banner.Outline, Banner.Size, Banner.Visible = true, true, 20, false
        Cleanups[#Cleanups + 1] = function()
            pcall(function()
                Banner:Remove()
            end)
        end
    end
end

--// Frame \\--
local Frame = { avg = 1 / 60, status = "", err = nil }
local function frame(dt)
    if not alive() then
        return
    end
    Frame.avg = Frame.avg + (math.clamp(dt, 1 / 240, 0.1) - Frame.avg) * 0.1
    if not Game.load() then
        return
    end
    Hooks.install()
    local now = os.clock()
    local ball = Game.ball()
    local me, root, hum = Game.char()
    local mine = ball ~= nil and me ~= nil and ball.Target == me
    local ok, err = pcall(function()
        Forecast.step(ball, now, Frame.avg)
        if me then
            Aim.step(ball, me, root, mine, now)
            Hit.step(ball, me, root, mine, now)
            Move.step(ball, me, root, hum, mine, now)
        end
        Draw.frame(ball, me, root, mine, now)
    end)
    if not ok then
        Frame.err = tostring(err)
    end
    Frame.status = ("%.0f fps%s"):format(1 / Frame.avg, Frame.err and (" | last error: " .. Frame.err:sub(1, 80)) or "")
end
connect(RunService.Heartbeat, frame)

--// Anti-AFK \\--
pcall(function()
    local vu = game:GetService("VirtualUser")
    connect(LocalPlayer.Idled, function()
        if Settings.AntiAfk then
            vu:CaptureController()
            vu:ClickButton2(Vector2.new())
        end
    end)
end)

--// Menu \\--
local Window = Library:CreateWindow({
    Title = "SOCCER: ONE TOUCH",
    Footer = "dookie hub · Ui3",
    Icon = "goal",
    Size = IsTouch and UDim2.fromOffset(500, 330) or UDim2.fromOffset(580, 460),
    ConfigFolder = "Ui3/SoccerOneTouch",
})
local function toggle(box, key, label, tip)
    return box:AddToggle(key, {
        Text = label, Default = Settings[key], Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
        end,
    })
end
local function slider(box, key, label, min, max, rounding, suffix, tip)
    return box:AddSlider(key, {
        Text = label, Default = Settings[key], Min = min, Max = max, Rounding = rounding, Suffix = suffix, Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
        end,
    })
end
local function dropdown(box, key, label, values, tip)
    return box:AddDropdown(key, {
        Text = label, Values = values, Default = Settings[key], Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
        end,
    })
end
local function status(box, fn)
    local l = box:AddLabel("...", true)
    task.spawn(function()
        while alive() do
            pcall(function()
                l:SetText(fn())
            end)
            task.wait(0.3)
        end
    end)
end

do
    local Tab = Window:AddTab("Play", "gamepad-2", "Hitting, aim and moving")
    local H = Tab:AddLeftGroupbox("Hitting", "zap")
    toggle(H, "AutoHit", "Auto hit", "When you are the target, hits the ball the moment it is in reach, with the game's own actions")
    toggle(H, "UseTrick", "Use my trick", "Uses your equipped trick instead of a kick when it is off cooldown and its own range reaches (some reach 20 to 60 studs)")
    toggle(H, "UseBump", "Bump to save", "If a kick can't happen and the ball is about to cost a heart, bumps it up (resets the bounces)")
    slider(H, "HitDelay", "Hit delay", 0, 0.4, 2, " s", "Time in range before it hits. 0 is instant")
    toggle(H, "Reach", "Extended reach", "Hits from further than the 9.75 the client allows. The server allows 32, but a far hit can be cancelled with lag and stands out")
    slider(H, "ReachDistance", "Reach", 9.75, 30, 1, " studs")
    status(H, function()
        return "Hit: " .. Hit.status
    end)
    local A = Tab:AddRightGroupbox("Smart aim", "crosshair")
    toggle(A, "SmartAim", "Smart aim", "Picks who to kick at and where in their oval, by playing out each kick against how fast they can get to it before the heart-costing bounce. Works for your own clicks too")
    dropdown(A, "AimTarget", "Kick at", { "Best", "Lowest HP", "Camera" }, "Best: whoever is least able to reach it (one-heart players count extra). Camera: who you look at, best spot")
    slider(A, "React", "Their reaction", 0, 0.6, 2, " s", "How long a player takes to start running (bots are taken as instant)")
    dropdown(A, "Bounces", "Mode", { "Auto", "Classic", "No bounce" }, "How many bounces are allowed. Auto reads it from the hearts")
    status(A, function()
        return "Aim: " .. Aim.status
    end)
    local M = Tab:AddRightGroupbox("Moving", "footprints")
    toggle(M, "AutoMove", "Run to the ball", "When you are the target, walks you to where you meet the ball. Moving yourself always wins")
    toggle(M, "AutoJump", "Jump for high balls")
    toggle(M, "KeepAway", "Keep away from the kicker", "When someone else has the ball, keeps you this far from them (more time to react)")
    slider(M, "KeepAwayDistance", "Distance", 20, 70, 0, " studs")
    status(M, function()
        return "Move: " .. Move.status
    end)
end

do
    local Tab = Window:AddTab("See", "eye", "What is drawn")
    local B = Tab:AddLeftGroupbox("Ball", "circle-dot")
    toggle(B, "ShowPath", "Ball path", "The game's ball physics run forward with the same arena casts. Orange after the first bounce, red near the heart loss")
    pcall(function()
        B:AddLabel("Path colour"):AddColorPicker("PathColorPick", { Default = Settings.PathColor, Title = "Path colour", Callback = function(c)
            Settings.PathColor = c
        end })
    end)
    toggle(B, "ShowBounces", "Bounces and heart timer")
    toggle(B, "ShowBanner", "Top banner")
    status(B, function()
        return "Forecast: " .. Forecast.status
    end)
    local P = Tab:AddRightGroupbox("Players", "users")
    toggle(P, "ShowEsp", "Names, hearts, target")
    toggle(P, "ShowAim", "Aim oval and spot", "The oval the server allows around your target, and the spot smart aim picked")
    toggle(P, "ShowRange", "My reach", "White/green: the 9.75 hit range. Blue: extended reach")
end

do
    local Tab = Window:AddTab("More", "settings", "Script")
    local S = Tab:AddLeftGroupbox("Script", "settings")
    toggle(S, "AntiAfk", "Anti-AFK")
    status(S, function()
        return Game.status .. " | " .. Frame.status
    end)
    S:AddButton({ Text = "Unload", Func = function()
        if Genv.__OneTouchUnload then
            Genv.__OneTouchUnload()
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
    pcall(function()
        local _, root, hum = Game.char()
        if hum and Move.active then
            hum:MoveTo(root.Position)
        end
    end)
end
Library:OnUnload(cleanup)
Genv.__OneTouchUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Ready. Play tab: auto hit, smart aim, run to the ball. See tab: ball path.", 5)
