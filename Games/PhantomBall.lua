--// Phantom Ball -- auto parry, auto clash + spam, ball aim, visuals.
--
-- Built against a script dump of the live game (place 12979690461, game
-- 4538598064, version 7172: Dumps/PhantomBallDump.txt). What the game's own scripts show:
--  * The ball is the server's. Clients get snapshots (BallSnapshot) that
--    ReplicatedStorage.TS.BallReplicator.BallReplicator keeps in .history,
--    with the server time, position, direction, speed, acceleration (7/s),
--    max speed (600), curve, grace and the target's UserId, and it replays
--    them with the server's own movement (SimulateFrom / SampleHistory).
--  * A parry is DeflectAbility:Deflect() -> SendPress(): a 35 byte buffer (a
--    byte that says the clicks are under Workspace.CPS_LIMIT, the camera
--    position and look direction, a u16 sequence number and the server time)
--    fired to _G.pbq (the per player "pu_<UserId>" remote, renamed to "")
--    and repeated on its "u" child. The script always presses through the
--    game's own SendPress so the layout and the sequence number are right.
--  * The server then opens a parry window: 850ms at base speed (16) down to
--    200ms at max speed (600); in a clash at least 220-320ms. The ball is
--    parried if it comes within your DeflectRange (8.5, up to 16 with
--    Resilience) while the window is open, or during the grace it gives once
--    the ball reaches you (ping * 2 - 50ms, at most 350ms). A press while the
--    ball is more than 30% of the window away is flagged as early. The block
--    cooldown is 1.45s (0.6s down to 0.38s in a clash), reset by a parry.
--  * A clash is two players within 35 studs with a parry in the last second
--    (Workspace LastParryAt / LastParryBy / LastParryTarget).
--  * Where the ball goes next: the alive player whose root is closest to the
--    look direction of your camera, as the server last heard it. The camera
--    is sent by CameraSync through Network:CSendEvent(2.4544348798342524E+76,
--    cframe, move) about 30 times a second and kept as the CamCFrame
--    attribute. The server only checks the position (within 64 studs of
--    you), never the direction, so aiming is the camera sync with the look
--    turned to the chosen player.
--  * Remotes.ReqDef, ":)", "__" and the numbered ones are never used by the
--    client: likely traps, so this never touches them.
--
-- Auto parry: every frame the ball is played forward to the moment the
-- server would get a press (now + your ping) with the server's own replay,
-- and the time it needs to reach your range is worked out the way the server
-- works out "early" (speed and acceleration). It presses inside the safe part
-- of the window, so the server never flags it and the cooldown is never spent
-- on a miss. Once the ball is close its flight is timed with the game's own
-- movement step by step (curves and homing counted), the lead is the one way
-- latency (half of GetNetworkPing's round trip), and the safety margin grows
-- with how much your ping wobbles.
--
-- The menu is Vanta, from the Ui3 repo.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local Workspace = workspace

local LocalPlayer = Players.LocalPlayer

-- A second run of the script shuts the first one down.
local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if type(Genv.__PhantomBallStop) == "function" then pcall(Genv.__PhantomBallStop) end

--// lifecycle ---------------------------------------------------------------

local Connections = {}
local Unloaded = false
local Restore = {} -- functions that undo a hook

local function track(connection)
    Connections[#Connections + 1] = connection
    return connection
end

--// settings ----------------------------------------------------------------

local Parry = {
    Enabled = false,
    Timing = 0.25,        -- press once the ball is this share of the window away (the server flags past 0.3)
    Safety = 35,          -- ms: the press always goes at least this long (plus a frame) before the ball arrives
    PingComp = true,      -- play the ball forward by your latency
    PingScale = 1,
    Simulate = true,      -- time the flight with the game's own movement (curves, homing) once it is close
    Clash = true,         -- clash handling (see ClashMode)
    ClashMode = "Smart",  -- Smart: timed presses, including just before the ball comes back / Spam: spam while in a clash
    ClashDistance = 45,   -- how close the other player has to be for a back and forth to count as a clash
    Spam = false,         -- the spam switch
    SpamHeld = false,     -- the spam key, while held
    SpamCps = 26,
    Method = "Game",      -- Game: the game's own Deflect / Direct: the game's SendPress, with the block effects played here
}

-- the on screen spam button, for touch screens
local Pad = { Enabled = false, Size = 70, Held = false, Locked = false }

local Aim = {
    Enabled = false,
    Mode = "Farthest",    -- Farthest / Closest / Random / Player
    Player = nil,         -- the name, for Player mode
    Packet = true,        -- also turn the camera inside the parry packet
}

local Visual = {
    Ball = true,
    BallColor = Color3.fromRGB(255, 255, 255),
    MineColor = Color3.fromRGB(255, 70, 70),
    Path = true,
    PathColor = Color3.fromRGB(120, 200, 255),
    Tracer = true,
    TracerColor = Color3.fromRGB(255, 200, 80),
    Hud = true,
    Range = true,
    RangeColor = Color3.fromRGB(120, 255, 160),
    Ranges = false,       -- everyone's parry range above their head
}

local Stats = { Presses = 0, Parries = 0, Misses = 0, Status = "loading", LastEta = nil, LastWindow = nil }

local Library -- the Ui3 menu, loaded last

--// the game's modules ------------------------------------------------------

local CAM_SYNC = 2.4544348798342524E+76
local PARRY_EVENT = 1.1338355046430509E+76 -- sent to everyone on every parry: (ball position, parrier UserId, speed)
-- BR, GameBall, Network, DeflectClass, GameInfo, CAnim, Bindables, BallFeel, Deflect (the live ability)
local Game = {}

local function req(...)
    local node = ReplicatedStorage
    for _, name in ipairs({ ... }) do
        node = node and node:WaitForChild(name, 15)
    end
    if not node then return nil end
    local ok, result = pcall(require, node)
    return ok and result or nil
end

local function myRoot()
    local char = LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not root or not hum or hum.Health <= 0 then return nil end
    return root, hum, char
end

local function rootOf(player)
    local char = player and player.Character
    return char and char:FindFirstChild("HumanoidRootPart")
end

local function alive(player)
    local lives = player:GetAttribute("Lives")
    return type(lives) == "number" and lives > 0
end

local function ballPart()
    local info = Game.GameInfo
    local ball = info and info.BallModel
    if typeof(ball) == "Instance" and ball.Parent then return ball end
    return Workspace:FindFirstChild("GameBall")
end

--// where the ball really is ------------------------------------------------

-- GetNetworkPing is the round trip. It is smoothed (spikes don't throw the
-- timing about) and its jitter kept, so the safety margin can cover a press
-- that arrives a little later than usual.
local PingAvg, PingJitter, PingAt = nil, 0, 0
local function rawPing()
    local ok, value = pcall(LocalPlayer.GetNetworkPing, LocalPlayer)
    return ok and type(value) == "number" and math.clamp(value, 0, 1) or 0.1
end

local function samplePing()
    local now = os.clock()
    if PingAvg and now - PingAt < 1 / 30 then return end
    PingAt = now
    local value = rawPing()
    if not PingAvg then PingAvg = value return end
    PingJitter += (math.abs(value - PingAvg) - PingJitter) * 0.1
    PingAvg += (value - PingAvg) * 0.15
end

local function ping()
    samplePing()
    return PingAvg or 0.1
end

local function jitter()
    return math.clamp(PingJitter, 0, 0.06)
end

-- How long a press takes to reach the server: half the round trip, or the
-- age the game itself measures on its ball snapshots (one way already) if
-- that is worse. The old version used the full round trip, which played the
-- ball half a ping too far and could press early enough to be flagged.
local function latency()
    local measured = Game.BR and tonumber(Game.BR.smoothedAge) or 0
    return math.clamp(math.max(ping() * 0.5, measured), 0, 0.4)
end

-- Who the ball is after. Two places say so: the snapshots, and the target
-- attribute the server sets the moment it changes target. Whichever changed
-- last is the newer one.
local TargetSeen = { Attr = nil, AttrAt = 0, Snap = nil, SnapAt = 0 }
track(Workspace:GetAttributeChangedSignal("GameBallTarget"):Connect(function()
    TargetSeen.Attr, TargetSeen.AttrAt = Workspace:GetAttribute("GameBallTarget"), os.clock()
end))

local function ballTarget(last)
    local snap = last and last.targetId
    if snap ~= TargetSeen.Snap then TargetSeen.Snap, TargetSeen.SnapAt = snap, os.clock() end
    local attr = TargetSeen.Attr
    if TargetSeen.AttrAt > TargetSeen.SnapAt and type(attr) == "number" and attr > 0 then return attr end
    return snap
end

-- The ball at the moment the server would get a press sent now: the latest
-- snapshot replayed forward with the game's own movement, homing on where the
-- server sees you (your position one latency ago). The game's own sampling
-- stops 0.3s past a snapshot, which on a slow connection froze the ball short
-- of you at high speed; this plays it forward up to a second.
local function ballState(dt)
    local br = Game.BR
    if not br or not br.hasState then return nil end
    local history = br.history
    if type(history) ~= "table" or #history == 0 then return nil end
    local now = Workspace:GetServerTimeNow()
    local lead = Parry.PingComp and latency() * Parry.PingScale or 0
    local at = now + lead + (dt or 0) * 0.5
    local last = history[#history]
    local root = myRoot()
    local target = ballTarget(last)
    -- when the press lands the server has your position from the moment it
    -- was sent (it travels with the same one way delay), so that is now
    local aimAt
    if target == LocalPlayer.UserId and root then
        aimAt = root.Position
    end
    local pos
    if at >= last.serverTime then
        local ok, result = pcall(br.SimulateFrom, br, last, at - last.serverTime, aimAt or last.targetPosition, 1)
        if ok and typeof(result) == "Vector3" then pos = result end
    end
    if not pos then
        local a, b = history[1], history[2]
        for i = #history, 1, -1 do
            if at >= history[i].serverTime then
                a, b = history[i], history[i + 1]
                break
            end
        end
        local ok, result = pcall(br.SampleHistory, br, a, b, at)
        if ok and typeof(result) == "Vector3" then pos = result end
    end
    if not pos then
        local ball = ballPart()
        pos = ball and ball.Position
    end
    if not pos then return nil end
    local accel = tonumber(last.accel) or 0
    local top = math.max(tonumber(last.maxSpeed) or 0, tonumber(last.speed) or 0)
    local speed = math.min((tonumber(last.speed) or 0) + accel * math.max(at - last.serverTime, 0), top)
    return {
        Pos = pos, Speed = speed, Accel = accel, Target = target,
        Grace = last.grace == true, Locked = last.locked == true, Snap = last, Lead = lead,
        Me = aimAt or (root and root.Position), At = at,
    }
end

-- seconds for the ball to cover `gap`, the way the server judges "early"
local function eta(gap, speed, accel)
    if gap <= 0 then return 0 end
    if accel > 1e-4 then return (-speed + math.sqrt(speed * speed + 2 * accel * gap)) / accel end
    if speed > 1e-4 then return gap / speed end
    return math.huge
end

-- Seconds until the ball is inside `range` of `me`, played forward with the
-- game's own movement, so curves and homing are counted (a straight line
-- guess is too early on a curve and too late on a ball that cuts in). Steps
-- through the flight, then narrows the crossing down. nil if it can't.
local function flightTime(state, me, range, guess)
    local br, last = Game.BR, state.Snap
    if not br or type(br.SimulateFrom) ~= "function" or not last or not state.At then return nil end
    local base = state.At - last.serverTime
    if base < 0 then return nil end
    local function gap(dt)
        local ok, p = pcall(br.SimulateFrom, br, last, base + dt, me, 1)
        if not ok or typeof(p) ~= "Vector3" then return nil end
        return (p - me).Magnitude - range
    end
    local g = gap(0)
    if not g then return nil end
    if g <= 0 then return 0 end
    local horizon = math.clamp((guess or 0.5) * 2 + 0.1, 0.15, 1.5)
    local step = math.clamp(horizon / 24, 1 / 240, 1 / 30)
    local prev, t = 0, step
    while t <= horizon + 1e-6 do
        g = gap(t)
        if not g then return nil end
        if g <= 0 then
            local lo, hi = prev, t
            for _ = 1, 6 do
                local mid = (lo + hi) * 0.5
                local gm = gap(mid)
                if gm and gm <= 0 then hi = mid else lo = mid end
            end
            return hi
        end
        prev, t = t, t + step
    end
    return nil
end

-- the server's parry window for this speed: 850ms at base speed down to
-- 200ms at max, at least the clash minimum in a clash, then squeezed by the
-- clash pressure (long clashes shrink it), with the game's own functions
local function window(speed, clash)
    local gb = Game.GameBall
    local base, top = 16, 600
    if gb then
        local okB, b = pcall(gb.GetBaseSpeed, gb)
        local okT, t = pcall(gb.GetMaxSpeed, gb)
        if okB and type(b) == "number" then base = b end
        if okT and type(t) == "number" and t > base then top = t end
    end
    local t = math.clamp((speed - base) / (top - base), 0, 1)
    local w = 0.85 + (0.2 - 0.85) * t
    if clash then
        local minW = 0.22 + 0.1 * math.clamp((speed - base) / 250, 0, 1)
        if gb then
            local ok, m = pcall(gb.GetClashMinWindow, gb, speed)
            if ok and type(m) == "number" then minW = m end
        end
        w = math.max(w, minW)
        if gb then
            local ok, squeezed = pcall(gb.ApplyClashPressure, gb, w, LocalPlayer)
            if ok and type(squeezed) == "number" and squeezed > 0 then w = squeezed end
        end
    end
    return w
end

-- Your parry range. A Resilience range is cut back to the base 8.5 in a close
-- rally (a clash with the other player within the range + 8, at least 20
-- studs), the same rule the server uses to judge the press.
local BASE_RANGE = 8.5
local function myRange()
    local range = LocalPlayer:GetAttribute("DeflectRange")
    range = type(range) == "number" and range or BASE_RANGE
    if range <= BASE_RANGE then return range end
    local gb = Game.GameBall
    if not gb then return range end
    local ok, inClash = pcall(gb.IsInClash, gb, LocalPlayer)
    if not ok or not inClash then return range end
    local by = Workspace:GetAttribute("LastParryBy")
    if by == LocalPlayer.UserId then by = Workspace:GetAttribute("LastParryTarget") end
    local other = type(by) == "number" and Players:GetPlayerByUserId(by)
    local root, otherRoot = myRoot(), other and rootOf(other)
    if not root or not otherRoot then return range end
    local okK, kill = pcall(gb.GetKillDistance, gb)
    kill = okK and type(kill) == "number" and kill or 4
    if (root.Position - otherRoot.Position).Magnitude <= math.max(20, range + kill + 4) then
        return BASE_RANGE
    end
    return range
end

--// clashes -----------------------------------------------------------------
-- Every parry is announced to everyone (who, and how fast the ball went). A
-- clash is you and one other player parrying it back and forth: both of you
-- parried in the last moments, and they are close. The game's own check
-- (a parry in the last second, within 35 studs) is used as well.

local Parries = {} -- { By = UserId, At = os.clock(), Speed }

local function noteParry(by, speed)
    if type(by) ~= "number" then return end
    Parries[#Parries + 1] = { By = by, At = os.clock(), Speed = tonumber(speed) }
    if #Parries > 12 then table.remove(Parries, 1) end
end

local function lastParryBy(id, within)
    for i = #Parries, 1, -1 do
        local p = Parries[i]
        if os.clock() - p.At > within then return nil end
        if p.By == id then return p end
    end
    return nil
end

-- the player you are in a clash with, or nil
local function clashPartner()
    local root = myRoot()
    if not root or #Parries == 0 then return nil end
    local newest = Parries[#Parries]
    if os.clock() - newest.At > 1.4 then return nil end
    local mine = lastParryBy(LocalPlayer.UserId, 1.6)
    local other
    for i = #Parries, 1, -1 do
        local p = Parries[i]
        if os.clock() - p.At > 1.6 then break end
        if p.By ~= LocalPlayer.UserId then
            other = Players:GetPlayerByUserId(p.By)
            break
        end
    end
    local otherRoot = other and rootOf(other)
    if mine and otherRoot and (otherRoot.Position - root.Position).Magnitude <= Parry.ClashDistance then
        return other
    end
    -- the game's own idea of it
    local gb = Game.GameBall
    if gb then
        local ok, inClash = pcall(gb.IsInClash, gb, LocalPlayer)
        if ok and inClash then
            local by, to = Workspace:GetAttribute("LastParryBy"), Workspace:GetAttribute("LastParryTarget")
            local id = by == LocalPlayer.UserId and to or by
            return type(id) == "number" and Players:GetPlayerByUserId(id) or other
        end
    end
    return nil
end

--// pressing ----------------------------------------------------------------

local AimTarget = nil -- the player the ball is being sent to (ball aim, below)
local aimCFrame       -- the camera the server is told about (ball aim, below)

local function deflect()
    local d = Game.Deflect
    if d and os.clock() - (Game.DeflectSeen or 0) < 1 then return d end
    return nil
end

local function ready()
    local d = deflect()
    if not d then return false end
    if type(d.IsAvailable) == "function" then
        local ok, available = pcall(d.IsAvailable, d, true)
        if ok then return available == true end
    end
    return (tonumber(d.Cooldown) or 0) <= 0
end

-- The game's parry remotes (version 7172): the packet goes to _G.pbq (the
-- renamed "pu_<UserId>") and is repeated on its "u" child.
local function renvG()
    local ok, renv = pcall(function() return getrenv and getrenv() end)
    local g = ok and type(renv) == "table" and rawget(renv, "_G")
    return type(g) == "table" and g or nil
end

local function isParryRemote(remote)
    local g = renvG()
    if g and (remote == rawget(g, "pbq") or remote == rawget(g, "did2u") or remote == rawget(g, "did2")) then return true end
    local remotes = ReplicatedStorage:FindFirstChild("Remotes")
    local pu = remotes and remotes:FindFirstChild("pu_" .. LocalPlayer.UserId)
    return pu ~= nil and (remote == pu or remote.Parent == pu)
end

local function typing()
    local focused = UserInputService:GetFocusedTextBox()
    return focused ~= nil
end

-- The game counts your clicks over the last second and sends the press as
-- spam once it reaches Workspace.CPS_LIMIT; the oldest clicks are let go
-- before each press so the packet stays a real one.
local function trimClicks(d)
    local clicks = type(d) == "table" and rawget(d, "ClickInstances")
    if type(clicks) == "table" and #clicks > 20 then
        local keep = {}
        for i = #clicks - 19, #clicks do keep[#keep + 1] = clicks[i] end
        d.ClickInstances = keep
    end
end

-- what the game's own block plays on your side: the block animation, the
-- block feedback and the cooldown on the button
local function playBlock(d)
    pcall(function() d:SetCooldown(d:GetBlockCooldown(), true) end)
    if Game.CAnim then pcall(Game.CAnim.SendStatus, Game.CAnim, "BlockStatus", 1) end
    if Game.Bindables then
        pcall(function() Game.Bindables:GetEvent("LocalBlockFeedback"):Fire(false, true, 0) end)
    end
end

-- Both ways go through the game's own sender, so the packet always has the
-- current layout (35 bytes since version 7172: a press byte, the camera, a
-- sequence number and the server time) and the game's own sequence counter.
-- Game: the game's Deflect. Direct: straight to SendPress, skipping the
-- client side checks, with the block effects played here.
local function press(spam)
    if typing() then return false end
    local d = deflect()
    if not d then return false end
    if spam then Stats.Spam = (Stats.Spam or 0) + 1 else Stats.Presses += 1 end
    trimClicks(d)
    if Parry.Method == "Direct" and type(d.SendPress) == "function" then
        local wasReady = ready()
        local ok = pcall(d.SendPress, d, 1)
        if ok and wasReady then playBlock(d) end
        return ok
    end
    return (pcall(d.Deflect, d))
end

--// ball aim ----------------------------------------------------------------

local RandomPick = nil

local function sameTeam(player)
    local mine = LocalPlayer:GetAttribute("PlayerTeam")
    if mine == nil or mine == "" then return false end
    return player:GetAttribute("PlayerTeam") == mine
end

local function candidates()
    local list = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer and alive(player) and player:GetAttribute("IsCloaked") ~= true and not sameTeam(player) then
            local root = rootOf(player)
            local hum = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
            if root and hum and hum.Health > 0 then list[#list + 1] = { Player = player, Root = root } end
        end
    end
    return list
end

-- Random re-rolls after every parry (RandomPick is cleared then)
local function chooseTarget()
    local me = myRoot()
    local list = candidates()
    if not me or #list == 0 then return nil end
    -- a dark sealed player always gets it, whatever the camera says
    for _, c in ipairs(list) do
        if c.Player:GetAttribute("DarkSealed") == true then return c.Player end
    end
    if Aim.Mode == "Player" then
        for _, c in ipairs(list) do
            if c.Player.Name == Aim.Player then return c.Player end
        end
    elseif Aim.Mode == "Random" then
        for _, c in ipairs(list) do
            if c.Player == RandomPick then return RandomPick end
        end
        RandomPick = list[math.random(1, #list)].Player
        return RandomPick
    end
    local best, bestScore = nil, nil
    for _, c in ipairs(list) do
        local d = (c.Root.Position - me.Position).Magnitude
        local score = Aim.Mode == "Closest" and -d or d
        if not bestScore or score > bestScore then best, bestScore = c.Player, score end
    end
    return best
end

-- the camera the server is told about: your own, looking at the target
function aimCFrame(real)
    local me = myRoot()
    local target = AimTarget and rootOf(AimTarget)
    if not Aim.Enabled or not me or not target then return real end
    local pos = typeof(real) == "CFrame" and real.Position or me.Position
    -- the server ignores a camera more than 64 studs from you
    if (pos - me.Position).Magnitude > 60 then pos = me.Position + Vector3.new(0, 4, 0) end
    if (target.Position - pos).Magnitude < 0.5 then return real end
    return CFrame.lookAt(pos, target.Position)
end

local OriginalSend = nil

local function installAim()
    local net = Game.Network
    if not net or OriginalSend then return end
    local original = net.CSendEvent
    if type(original) ~= "function" then return end
    OriginalSend = original
    net.CSendEvent = function(self, id, ...)
        if id == CAM_SYNC and Aim.Enabled and AimTarget then
            local cf, move = ...
            return original(self, id, aimCFrame(cf), move)
        end
        return original(self, id, ...)
    end
    Restore[#Restore + 1] = function()
        if net.CSendEvent ~= original then net.CSendEvent = original end
    end
end

local function sendCamera(cf)
    if not OriginalSend or not Game.Network then return end
    local root, hum = myRoot()
    if not root then return end
    local move = root.CFrame:VectorToObjectSpace(hum.MoveDirection)
    pcall(OriginalSend, Game.Network, CAM_SYNC, cf, move)
end

-- The parry packet carries a camera too. One namecall hook for the whole
-- session (they can't be removed), which only acts while this script runs.
local function installPacketHook()
    if Genv.__PhantomBallHooked or typeof(hookmetamethod) ~= "function" or typeof(getnamecallmethod) ~= "function" then return end
    Genv.__PhantomBallHooked = true
    local original
    local function onNamecall(self, ...)
        local rewrite = Genv.__PhantomBallPacket
        if rewrite and getnamecallmethod() == "FireServer" then
            local packet = ...
            if typeof(packet) == "buffer" and buffer.len(packet) >= 25 then
                pcall(rewrite, self, packet)
            end
        end
        return original(self, ...)
    end
    if typeof(newcclosure) == "function" then onNamecall = newcclosure(onNamecall) end
    original = hookmetamethod(game, "__namecall", onNamecall)
end

Genv.__PhantomBallPacket = function(remote, packet)
    if not Aim.Enabled or not Aim.Packet or not AimTarget then return end
    if not isParryRemote(remote) then return end
    local real = CFrame.new(buffer.readf32(packet, 1), buffer.readf32(packet, 5), buffer.readf32(packet, 9))
    local cf = aimCFrame(real)
    buffer.writef32(packet, 1, cf.Position.X)
    buffer.writef32(packet, 5, cf.Position.Y)
    buffer.writef32(packet, 9, cf.Position.Z)
    buffer.writef32(packet, 13, cf.LookVector.X)
    buffer.writef32(packet, 17, cf.LookVector.Y)
    buffer.writef32(packet, 21, cf.LookVector.Z)
end

--// loading the game's modules ------------------------------------------------

task.spawn(function()
    Game.BR = (req("TS", "BallReplicator", "BallReplicator") or {}).BallReplicator
    Game.GameBall = (req("TS", "Gameplay", "GameBall") or {}).GameBall
    Game.Network = (req("TS", "Network", "Network") or {}).Network
    Game.GameInfo = (req("TS", "GameInfo") or {}).GameInfo
    Game.DeflectClass = (req("TS", "Abilities", "DeflectAbility") or {}).DeflectAbility
    -- what the game's block plays on your side, for the direct packet
    Game.CAnim = (req("TS", "CAnimationManager") or {}).CAnimationManager
    Game.Bindables = (req("TS", "BindableManager") or {}).BindableManager
    Game.BallFeel = req("TS", "BallReplicator", "BallFeel")
    if Unloaded then return end
    -- the live Deflect ability is caught on its per frame tick, so a re-made
    -- one (they are rebuilt whenever abilities sync) is picked up at once
    local class = Game.DeflectClass
    if type(class) == "table" and type(class.OnClientTick) == "function" then
        local originalTick = class.OnClientTick
        class.OnClientTick = function(self, dt, ...)
            if type(self) == "table" and self.Owner == LocalPlayer then
                Game.Deflect, Game.DeflectSeen = self, os.clock()
            end
            return originalTick(self, dt, ...)
        end
        Restore[#Restore + 1] = function()
            if class.OnClientTick ~= originalTick then class.OnClientTick = originalTick end
        end
    end
    installAim()
    installPacketHook()
    Stats.Status = Game.BR and "ready" or "ball replicator not found"
end)

--// every frame ---------------------------------------------------------------

local LastTarget = nil
local LastCamSend = 0
local SpamDebt = 1
local LastLives = LocalPlayer:GetAttribute("Lives")
local Announced = false -- parries are coming in from the game's own announcement

track(LocalPlayer:GetAttributeChangedSignal("Lives"):Connect(function()
    local lives = LocalPlayer:GetAttribute("Lives")
    if type(lives) == "number" and type(LastLives) == "number" and lives < LastLives then Stats.Misses += 1 end
    LastLives = lives
end))

-- the game's "someone parried" announcement, to everyone
task.spawn(function()
    local ts = ReplicatedStorage:WaitForChild("TS", 20)
    local folder = ts and ts:WaitForChild("GeneratedNetworkRemotes", 20)
    local remote = folder and folder:WaitForChild("RE_" .. tostring(PARRY_EVENT), 20)
    if not remote or Unloaded then return end
    track(remote.OnClientEvent:Connect(function(_, by, speed)
        Announced = true
        noteParry(by, speed)
        if by == LocalPlayer.UserId then
            Stats.Parries += 1
            RandomPick = nil
        end
    end))
end)

-- the server tells you when your press was too early to count (the ball
-- more than 30% of the window away) or was spam; counted so you can see the
-- timing is landing
local EARLY_EVENT = 6.900142363970396E+76
task.spawn(function()
    local ts = ReplicatedStorage:WaitForChild("TS", 20)
    local folder = ts and ts:WaitForChild("GeneratedNetworkRemotes", 20)
    local remote = folder and folder:WaitForChild("RE_" .. tostring(EARLY_EVENT), 20)
    if not remote or Unloaded then return end
    track(remote.OnClientEvent:Connect(function()
        Stats.Early = (Stats.Early or 0) + 1
    end))
end)

local function serverClash()
    local gb = Game.GameBall
    if not gb then return false end
    local ok, result = pcall(gb.IsInClash, gb, LocalPlayer)
    return ok and result == true
end

-- the parry decision; runs twice a frame (before drawing and after physics)
-- so a fast ball is caught as early as possible
local function decide(state, root, dt)
    local partner = Parry.Clash and clashPartner() or nil
    local clash = partner ~= nil
    local w = window(state.Speed, clash)
    local me = state.Me or root.Position
    local dist = (state.Pos - me).Magnitude
    local t = eta(dist - myRange(), state.Speed, state.Accel)
    local mine = state.Target == LocalPlayer.UserId
    -- close enough to matter: the real flight, curve and homing included
    Stats.Simulated = false
    if mine and Parry.Simulate and t < w * 2 + 0.25 then
        local sim = flightTime(state, me, myRange(), t)
        if sim then t, Stats.Simulated = sim, true end
    end
    -- the press has to beat the ball by at least a frame and the safety
    -- margin (plus how much your ping is wobbling), and never so early that
    -- the window closes before it arrives
    local floor = math.max(dt, 1 / 240) * 1.5 + Parry.Safety / 1000 + jitter()
    local limit = math.min(math.max(w * Parry.Timing, floor), w * 0.85)
    if clash and Parry.ClashMode == "Smart" then limit = w * 0.9 end
    Stats.LastEta, Stats.LastWindow, Stats.Clash, Stats.Speed, Stats.Distance, Stats.Limit = t, w, clash, state.Speed, dist, limit
    Stats.Partner = partner

    if mine then
        if not Parry.Enabled then
            Stats.Status = "ball on you"
            return
        end
        if not ready() then
            Stats.Status = "block recharging"
            return
        end
        if state.Grace or t <= limit then
            if press(false) then
                Stats.Status = ("pressed %.0fms before it lands (window %.0fms%s)"):format(t * 1000, w * 1000, clash and ", clash" or "")
            end
        else
            Stats.Status = ("ball on you, %.0fms out (presses at %.0fms)"):format(t * 1000, limit * 1000)
        end
        return
    end

    -- in a clash the ball comes straight back: press while it is still on
    -- your partner, so your window is already open when it lands on you. Only
    -- when the server counts it as a clash too (otherwise a press costs the
    -- full cooldown)
    if Parry.Enabled and clash and Parry.ClashMode == "Smart" and state.Target == partner.UserId and ready() and serverClash() then
        local proot = rootOf(partner)
        if proot then
            local theirRange = partner:GetAttribute("DeflectRange")
            theirRange = type(theirRange) == "number" and theirRange or 8.5
            local toThem = eta((state.Pos - proot.Position).Magnitude - theirRange, state.Speed, state.Accel)
            -- their parry speeds it up by 12
            local back = math.max((proot.Position - me).Magnitude - myRange(), 0) / math.max(state.Speed + 12, 1)
            local arrive = toThem + back
            if arrive <= w * 0.75 and press(false) then
                Stats.Status = ("clash: pressed for the return, %.0fms out"):format(arrive * 1000)
                return
            end
        end
    end
    Stats.Status = clash and ("clash with " .. partner.DisplayName) or "ball on someone else"
end

local function frameStep(dt, phase)
    local root = myRoot()
    local state = ballState(dt)

    if phase == "render" then
        -- without the announcement, a parry is the ball leaving a player who
        -- is still alive
        if state then
            if not Announced and LastTarget and state.Target ~= LastTarget then
                local from = Players:GetPlayerByUserId(LastTarget)
                if from and alive(from) then
                    noteParry(LastTarget)
                    if LastTarget == LocalPlayer.UserId then
                        Stats.Parries += 1
                        RandomPick = nil
                    end
                end
            end
            LastTarget = state.Target
        end

        -- aim: who the ball goes to next, told to the server ahead of the parry
        if Aim.Enabled and root then
            local target = chooseTarget()
            local changed = target ~= AimTarget
            AimTarget = target
            if target and (changed or os.clock() - LastCamSend > 1 / 30) then
                LastCamSend = os.clock()
                local cam = Workspace.CurrentCamera
                sendCamera(aimCFrame(cam and cam.CFrame or root.CFrame))
            end
        elseif AimTarget then
            AimTarget = nil
            local cam = Workspace.CurrentCamera
            if cam then sendCamera(cam.CFrame) end
        end

        -- spam: the key, the on screen button, or a clash in spam mode; an
        -- exact rate however the frame rate goes
        local clashSpam = Parry.Enabled and Parry.Clash and Parry.ClashMode == "Spam" and Stats.Clash
        if root and (Parry.Spam or Parry.SpamHeld or Pad.Held or Pad.Locked or clashSpam) then
            SpamDebt += dt * math.clamp(Parry.SpamCps, 1, 200)
            local sent = 0
            while SpamDebt >= 1 and sent < 10 do
                press(true)
                SpamDebt -= 1
                sent += 1
            end
            SpamDebt = math.min(SpamDebt, 3)
        else
            SpamDebt = 1
        end
    end

    if not state or not root then
        Stats.Status = not Game.BR and "loading the game" or (not root and "no character" or "no ball")
        Stats.LastEta, Stats.LastWindow, Stats.Clash = nil, nil, false
        return
    end
    decide(state, root, dt)
end

track(RunService.RenderStepped:Connect(function(dt)
    if Unloaded then return end
    local ok, err = pcall(frameStep, dt, "render")
    if not ok then Stats.Status = "error: " .. tostring(err) end
end))
track(RunService.Heartbeat:Connect(function(dt)
    if Unloaded then return end
    pcall(frameStep, dt, "physics")
end))

--// visuals --------------------------------------------------------------------

local Holder = Instance.new("Folder")
Holder.Name = "PB_" .. HttpService:GenerateGUID(false):sub(1, 6)
do
    local ok, hui = pcall(function() return gethui and gethui() or game:GetService("CoreGui") end)
    Holder.Parent = ok and hui or LocalPlayer:WaitForChild("PlayerGui")
end

local BallHighlight = Instance.new("Highlight")
BallHighlight.FillTransparency = 0.6
BallHighlight.OutlineTransparency = 0
BallHighlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
BallHighlight.Parent = Holder

local RangeSphere = Instance.new("SphereHandleAdornment")
RangeSphere.Transparency = 0.85
RangeSphere.AlwaysOnTop = false
RangeSphere.ZIndex = 1
RangeSphere.Parent = Holder

local HasDrawing = typeof(Drawing) == "table" and type(Drawing.new) == "function"
local Drawings = {}
local function draw(kind, props)
    if not HasDrawing then return nil end
    local ok, obj = pcall(Drawing.new, kind)
    if not ok then return nil end
    for k, v in pairs(props) do pcall(function() obj[k] = v end) end
    obj.Visible = false
    Drawings[#Drawings + 1] = obj
    return obj
end

local PATH_STEPS = 10
local PathLines = {}
for i = 1, PATH_STEPS do PathLines[i] = draw("Line", { Thickness = 2, Transparency = 1 }) end
local TracerLine = draw("Line", { Thickness = 1.5, Transparency = 1 })
local TracerText = draw("Text", { Size = 15, Center = true, Outline = true, Transparency = 1 })
local HudText = draw("Text", { Size = 16, Center = true, Outline = true, Transparency = 1, Color = Color3.new(1, 1, 1) })
local BarBack = draw("Square", { Filled = true, Transparency = 0.6, Color = Color3.fromRGB(20, 20, 26) })
local BarSafe = draw("Square", { Filled = true, Transparency = 0.5, Color = Color3.fromRGB(110, 230, 140) })
local BarBall = draw("Square", { Filled = true, Transparency = 1, Color = Color3.fromRGB(255, 255, 255) })

local function hide(obj) if obj then obj.Visible = false end end

local function screen(pos)
    local cam = Workspace.CurrentCamera
    if not cam then return nil end
    local point, onScreen = cam:WorldToViewportPoint(pos)
    if not onScreen or point.Z <= 0 then return nil end
    return Vector2.new(point.X, point.Y)
end

local RangeTags = setmetatable({}, { __mode = "k" })
local function rangeTag(player)
    local tag = RangeTags[player]
    if tag and tag.Parent then return tag end
    tag = Instance.new("BillboardGui")
    tag.Size = UDim2.fromOffset(80, 18)
    tag.StudsOffset = Vector3.new(0, 3.2, 0)
    tag.AlwaysOnTop = true
    tag.Parent = Holder
    local label = Instance.new("TextLabel")
    label.Name = "Text"
    label.BackgroundTransparency = 1
    label.Size = UDim2.fromScale(1, 1)
    label.Font = Enum.Font.GothamBold
    label.TextSize = 13
    label.TextStrokeTransparency = 0.4
    label.Parent = tag
    RangeTags[player] = tag
    return tag
end

local function drawStep()
    local root = myRoot()
    local ball = ballPart()
    local br = Game.BR
    local last = br and br.history and br.history[#br.history]
    local mine = last and last.targetId == LocalPlayer.UserId

    -- the ball
    BallHighlight.Adornee = (Visual.Ball and ball) or nil
    BallHighlight.Enabled = Visual.Ball and ball ~= nil
    local color = mine and Visual.MineColor or Visual.BallColor
    BallHighlight.FillColor, BallHighlight.OutlineColor = color, color

    -- your range
    RangeSphere.Adornee = (Visual.Range and root) or nil
    RangeSphere.Visible = Visual.Range and root ~= nil
    RangeSphere.Radius = myRange()
    RangeSphere.Color3 = Visual.RangeColor

    -- where it is going, with the game's own replay
    local target = last and type(last.targetId) == "number" and Players:GetPlayerByUserId(last.targetId)
    local targetRoot = target and rootOf(target)
    if Visual.Path and br and last and ball and targetRoot then
        local prev = ball.Position
        for i = 1, PATH_STEPS do
            local line = PathLines[i]
            local ok, pos = pcall(br.SimulateFrom, br, last, math.max(Workspace:GetServerTimeNow() - last.serverTime, 0) + i * 0.08, targetRoot.Position, 1)
            local a, b = screen(prev), ok and typeof(pos) == "Vector3" and screen(pos)
            if line and a and b then
                line.From, line.To, line.Color = a, b, Visual.PathColor
                line.Transparency = 1 - (i - 1) / PATH_STEPS * 0.7
                line.Visible = true
            else
                hide(line)
            end
            if ok and typeof(pos) == "Vector3" then prev = pos end
        end
    else
        for _, line in ipairs(PathLines) do hide(line) end
    end

    -- who it is after
    if Visual.Tracer and ball and targetRoot and TracerLine then
        local a, b = screen(ball.Position), screen(targetRoot.Position)
        if a and b then
            TracerLine.From, TracerLine.To, TracerLine.Color, TracerLine.Visible = a, b, Visual.TracerColor, true
            TracerText.Position = b - Vector2.new(0, 28)
            TracerText.Text = target == LocalPlayer and "YOU" or target.DisplayName
            TracerText.Color = target == LocalPlayer and Visual.MineColor or Visual.TracerColor
            TracerText.Visible = true
        else
            hide(TracerLine)
            hide(TracerText)
        end
    else
        hide(TracerLine)
        hide(TracerText)
    end

    -- the timing bar: the ball's time to reach you against the window, with
    -- the safe part (where it presses) in green
    local cam = Workspace.CurrentCamera
    if Visual.Hud and HudText and cam and Stats.LastWindow then
        local size = cam.ViewportSize
        local w, h = 260, 8
        local x, y = size.X / 2 - w / 2, size.Y - 150
        local shown = math.min(Stats.LastEta or math.huge, Stats.LastWindow * 2)
        BarBack.Position, BarBack.Size, BarBack.Visible = Vector2.new(x, y), Vector2.new(w, h), true
        local safe = (Stats.Limit or Parry.Timing * Stats.LastWindow) / Stats.LastWindow
        BarSafe.Position, BarSafe.Size, BarSafe.Visible = Vector2.new(x, y), Vector2.new(w * math.clamp(safe / 2, 0, 1), h), true
        BarBall.Position = Vector2.new(x + w * math.clamp(shown / (Stats.LastWindow * 2), 0, 1) - 1, y - 3)
        BarBall.Size, BarBall.Visible = Vector2.new(3, h + 6), mine == true
        HudText.Position = Vector2.new(size.X / 2, y - 22)
        HudText.Text = ("%s   %.0f studs/s   %s   window %.0fms%s%s"):format(
            mine and "ON YOU" or (target and target.DisplayName or "-"),
            Stats.Speed or 0,
            Stats.LastEta and Stats.LastEta < 10 and ("%.0fms out"):format(Stats.LastEta * 1000) or "-",
            Stats.LastWindow * 1000,
            Stats.Clash and "   CLASH" or "",
            AimTarget and ("   aim: " .. AimTarget.DisplayName) or "")
        HudText.Color = mine and Visual.MineColor or Color3.new(1, 1, 1)
        HudText.Visible = true
    else
        hide(HudText)
        hide(BarBack)
        hide(BarSafe)
        hide(BarBall)
    end

    -- everyone's range
    for _, player in ipairs(Players:GetPlayers()) do
        local proot = rootOf(player)
        if Visual.Ranges and proot and alive(player) then
            local tag = rangeTag(player)
            tag.Adornee = proot
            local range = player:GetAttribute("DeflectRange")
            range = type(range) == "number" and range or 8.5
            tag.Text.Text = ("%.1f"):format(range)
            tag.Text.TextColor3 = range > 8.6 and Color3.fromRGB(255, 160, 90) or Color3.fromRGB(220, 220, 220)
            tag.Enabled = true
        elseif RangeTags[player] then
            RangeTags[player].Enabled = false
        end
    end
end

track(RunService.RenderStepped:Connect(function()
    if Unloaded then return end
    pcall(drawStep)
end))

--// on screen spam button -----------------------------------------------------------
-- For touch screens: a small round button you can drag anywhere by the bar on
-- top of it. Hold it to spam; the lock under it keeps spamming without
-- holding.

local PadGui = Instance.new("ScreenGui")
PadGui.Name = "PBPad_" .. HttpService:GenerateGUID(false):sub(1, 6)
PadGui.ResetOnSpawn = false
PadGui.IgnoreGuiInset = true
PadGui.DisplayOrder = 60
PadGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
PadGui.Enabled = false
do
    local ok, hui = pcall(function() return gethui and gethui() or game:GetService("CoreGui") end)
    PadGui.Parent = ok and hui or LocalPlayer:WaitForChild("PlayerGui")
end

local PAD_DARK = Color3.fromRGB(24, 24, 30)
local PAD_ON = Color3.fromRGB(235, 70, 70)
local PAD_TEXT = Color3.fromRGB(240, 240, 245)

local PadFrame = Instance.new("Frame")
PadFrame.BackgroundTransparency = 1
PadFrame.AnchorPoint = Vector2.new(1, 0.5)
PadFrame.Position = UDim2.new(1, -24, 0.55, 0)
PadFrame.Parent = PadGui

local PadGrip = Instance.new("TextLabel")
PadGrip.BackgroundColor3 = PAD_DARK
PadGrip.BackgroundTransparency = 0.25
PadGrip.Text = "drag"
PadGrip.TextColor3 = Color3.fromRGB(160, 160, 170)
PadGrip.Font = Enum.Font.GothamBold
PadGrip.TextScaled = true
PadGrip.Active = true
PadGrip.Parent = PadFrame
local gripCorner = Instance.new("UICorner")
gripCorner.CornerRadius = UDim.new(1, 0)
gripCorner.Parent = PadGrip
local gripPad = Instance.new("UIPadding")
gripPad.PaddingTop, gripPad.PaddingBottom = UDim.new(0, 3), UDim.new(0, 3)
gripPad.Parent = PadGrip

local PadButton = Instance.new("TextButton")
PadButton.BackgroundColor3 = PAD_DARK
PadButton.BackgroundTransparency = 0.15
PadButton.AutoButtonColor = false
PadButton.Text = ""
PadButton.Parent = PadFrame
local buttonCorner = Instance.new("UICorner")
buttonCorner.CornerRadius = UDim.new(1, 0)
buttonCorner.Parent = PadButton
local buttonStroke = Instance.new("UIStroke")
buttonStroke.Thickness = 2
buttonStroke.Color = PAD_ON
buttonStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
buttonStroke.Parent = PadButton
local PadLabel = Instance.new("TextLabel")
PadLabel.BackgroundTransparency = 1
PadLabel.Size = UDim2.fromScale(0.8, 0.55)
PadLabel.Position = UDim2.fromScale(0.1, 0.18)
PadLabel.Font = Enum.Font.GothamBlack
PadLabel.Text = "SPAM"
PadLabel.TextColor3 = PAD_TEXT
PadLabel.TextScaled = true
PadLabel.Parent = PadButton
local PadRate = Instance.new("TextLabel")
PadRate.BackgroundTransparency = 1
PadRate.Size = UDim2.fromScale(0.6, 0.2)
PadRate.Position = UDim2.fromScale(0.2, 0.68)
PadRate.Font = Enum.Font.GothamBold
PadRate.TextColor3 = Color3.fromRGB(190, 190, 200)
PadRate.TextScaled = true
PadRate.Parent = PadButton

local PadLock = Instance.new("TextButton")
PadLock.BackgroundColor3 = PAD_DARK
PadLock.BackgroundTransparency = 0.25
PadLock.AutoButtonColor = false
PadLock.Font = Enum.Font.GothamBold
PadLock.TextScaled = true
PadLock.TextColor3 = PAD_TEXT
PadLock.Parent = PadFrame
local lockCorner = Instance.new("UICorner")
lockCorner.CornerRadius = UDim.new(1, 0)
lockCorner.Parent = PadLock
local lockPad = Instance.new("UIPadding")
lockPad.PaddingTop, lockPad.PaddingBottom = UDim.new(0, 3), UDim.new(0, 3)
lockPad.Parent = PadLock

local function layoutPad()
    local size = math.clamp(Pad.Size, 44, 140)
    local bar = math.floor(size * 0.3)
    PadFrame.Size = UDim2.fromOffset(size, size + bar * 2 + 8)
    PadGrip.Size = UDim2.fromOffset(math.floor(size * 0.7), bar)
    PadGrip.Position = UDim2.fromOffset(math.floor(size * 0.15), 0)
    PadButton.Size = UDim2.fromOffset(size, size)
    PadButton.Position = UDim2.fromOffset(0, bar + 4)
    PadLock.Size = UDim2.fromOffset(math.floor(size * 0.7), bar)
    PadLock.Position = UDim2.fromOffset(math.floor(size * 0.15), size + bar + 8)
end

local function paintPad()
    local on = Pad.Held or Pad.Locked
    PadButton.BackgroundColor3 = on and PAD_ON or PAD_DARK
    PadRate.Text = ("%d/s"):format(math.floor(Parry.SpamCps + 0.5))
    PadLock.Text = Pad.Locked and "LOCKED" or "lock"
    PadLock.BackgroundColor3 = Pad.Locked and PAD_ON or PAD_DARK
end

layoutPad()
paintPad()

local function isPress(input)
    return input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1
end

-- hold to spam; it stops when that finger lifts, wherever it went
local PadInput = nil
PadButton.InputBegan:Connect(function(input)
    if not isPress(input) then return end
    PadInput = input
    Pad.Held = true
    paintPad()
end)
track(UserInputService.InputEnded:Connect(function(input)
    if PadInput and (input == PadInput or (input.UserInputType == Enum.UserInputType.MouseButton1 and PadInput.UserInputType == Enum.UserInputType.MouseButton1)) then
        PadInput = nil
        Pad.Held = false
        paintPad()
    end
end))

PadLock.Activated:Connect(function()
    Pad.Locked = not Pad.Locked
    paintPad()
end)

-- dragging by the bar on top
do
    local dragInput, dragStart, startPos
    PadGrip.InputBegan:Connect(function(input)
        if isPress(input) then dragInput, dragStart, startPos = input, input.Position, PadFrame.Position end
    end)
    track(UserInputService.InputChanged:Connect(function(input)
        if not dragInput then return end
        if input == dragInput or (input.UserInputType == Enum.UserInputType.MouseMovement and dragInput.UserInputType == Enum.UserInputType.MouseButton1) then
            local delta = input.Position - dragStart
            PadFrame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end))
    track(UserInputService.InputEnded:Connect(function(input)
        if input == dragInput or (dragInput and input.UserInputType == Enum.UserInputType.MouseButton1) then dragInput = nil end
    end))
end

local function setPad(on)
    Pad.Enabled = on
    PadGui.Enabled = on
    if not on then
        Pad.Held, Pad.Locked, PadInput = false, false, nil
        paintPad()
    end
end

--// teardown -----------------------------------------------------------------------

local function unload()
    if Unloaded then return end
    Unloaded = true
    Parry.Enabled, Parry.Spam, Parry.SpamHeld, Aim.Enabled = false, false, false, false
    -- the server hears your real camera again
    local cam = Workspace.CurrentCamera
    if cam then pcall(sendCamera, cam.CFrame) end
    Genv.__PhantomBallPacket = nil
    for _, undo in ipairs(Restore) do pcall(undo) end
    for _, connection in ipairs(Connections) do pcall(function() connection:Disconnect() end) end
    table.clear(Connections)
    for _, obj in ipairs(Drawings) do pcall(function() obj:Remove() end) end
    Pad.Held, Pad.Locked = false, false
    pcall(function() Holder:Destroy() end)
    pcall(function() PadGui:Destroy() end)
end

Genv.__PhantomBallStop = function()
    unload()
    if Library then pcall(function() Library:Unload() end) end
end

--// ui (Vanta, from the Ui3 repo) ---------------------------------------------------
-- Pinned to the newest commit of Ui3 so every Vanta file comes from the same one.

do
    local ref = "main"
    local ok, sha = pcall(function()
        return HttpService:JSONDecode(game:HttpGet("https://api.github.com/repos/iamdookie1/Ui3/commits/main")).sha
    end)
    if ok and type(sha) == "string" then ref = sha end
    local base = ("https://raw.githubusercontent.com/iamdookie1/Ui3/%s/Vanta/"):format(ref)
    local prev = Genv.VantaSource
    Genv.VantaSource = base .. "src/"
    local okL, lib = pcall(function() return loadstring(game:HttpGet(base .. "init.lua"))() end)
    Genv.VantaSource = prev
    if not okL then
        unload()
        error("Phantom Ball: couldn't load Vanta: " .. tostring(lib), 0)
    end
    Library = lib
end

local Window = Library:CreateWindow({
    Title = "Phantom Ball",
    Subtitle = "auto parry",
    Keybind = Enum.KeyCode.RightShift,
    Size = Vector2.new(860, 600),
})

Library:OnUnload(unload)

local function every(interval, fn)
    task.spawn(function()
        while not Unloaded and not Library.Unloaded do
            pcall(fn)
            task.wait(interval)
        end
    end)
end

local function playerNames()
    local list = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer then list[#list + 1] = player.Name end
    end
    table.sort(list, function(a, b) return a:lower() < b:lower() end)
    return list
end

do
    local Tab = Window:AddTab("Parry", "shield")

    local overview = Tab:AddSection({ Title = "Overview", Description = "What auto parry is doing", Side = "Left" })
    local counts = overview:AddParagraph({ Title = "Parries 0   Presses 0   Lives lost 0", Content = "" })
    local status = overview:AddLabel({ Text = "status: loading", Color = "SubText" })
    every(0.15, function()
        local tries = Stats.Parries + Stats.Misses
        counts:SetTitle(("Parries %d   Presses %d%s   Early %d   Lives lost %d%s"):format(
            Stats.Parries, Stats.Presses, (Stats.Spam or 0) > 0 and (" +" .. Stats.Spam) or "", Stats.Early or 0, Stats.Misses,
            tries > 0 and ("   (%.0f%% saved)"):format(Stats.Parries / tries * 100) or ""))
        counts:SetContent(("ball %s studs/s   ping %.0fms ±%.0f   one way %.0fms   %s%s"):format(
            Stats.Speed and ("%.0f"):format(Stats.Speed) or "-", ping() * 1000, jitter() * 1000, latency() * 1000,
            deflect() and "block found" or "waiting for the block ability",
            Stats.Simulated and "   curve timed" or ""))
        status:SetText("status: " .. tostring(Stats.Status))
    end)

    local parry = Tab:AddModule("pb_parry", {
        Title = "Auto parry",
        Description = "blocks the ball inside the safe part of the server's window",
        Side = "Left",
        Default = Parry.Enabled,
        Callback = function(v) Parry.Enabled = v end,
    })
    parry:AddKeybind("pb_parry_key", { Text = "Key", Default = "None", Bind = parry })
    parry:AddSlider("pb_timing", {
        Text = "Press at (share of the window)",
        Min = 0.05, Max = 0.6, Default = Parry.Timing, Increment = 0.01,
        Callback = function(v) Parry.Timing = v end,
    })
    parry:AddLabel({ Text = "The server flags a press past 0.30 as early; 0.15 - 0.28 is safe. Lower is later.", Color = "SubText" })
    parry:AddSlider("pb_safety", {
        Text = "Safety margin",
        Min = 0, Max = 120, Default = Parry.Safety, Increment = 1, Suffix = "ms",
        Callback = function(v) Parry.Safety = v end,
    })
    local adv = parry:AddGroup({ Title = "Timing", Collapsed = true })
    adv:AddToggle("pb_sim", {
        Text = "Curve-aware timing",
        Description = "times the last stretch with the game's own ball movement",
        Default = Parry.Simulate,
        Callback = function(v) Parry.Simulate = v end,
    })
    adv:AddToggle("pb_pingcomp", {
        Text = "Ping compensation",
        Description = "plays the ball forward by your one way latency",
        Default = Parry.PingComp,
        Callback = function(v) Parry.PingComp = v end,
    })
    adv:AddSlider("pb_pingscale", {
        Text = "Ping scale",
        Min = 0, Max = 2, Default = Parry.PingScale, Increment = 0.05, Suffix = "x",
        Callback = function(v) Parry.PingScale = v end,
    })
    adv:AddDropdown("pb_method", {
        Text = "Press with",
        Values = { "Game", "Direct" },
        Default = Parry.Method,
        Callback = function(v) Parry.Method = v or "Game" end,
    })

    local clash = Tab:AddModule("pb_clash", {
        Title = "Auto clash",
        Description = "handles back and forth with one other player",
        Side = "Right",
        Default = Parry.Clash,
        Callback = function(v) Parry.Clash = v end,
    })
    clash:AddDropdown("pb_clash_mode", {
        Text = "In a clash",
        Values = { "Smart", "Spam" },
        Default = Parry.ClashMode,
        Callback = function(v) Parry.ClashMode = v or "Smart" end,
    })
    clash:AddSlider("pb_clash_dist", {
        Text = "Clash distance",
        Min = 15, Max = 80, Default = Parry.ClashDistance, Increment = 1, Suffix = " studs",
        Callback = function(v) Parry.ClashDistance = v end,
    })
    local clashStatus = clash:AddLabel({ Text = "clash: none", Color = "SubText" })
    every(0.2, function()
        clashStatus:SetText(Stats.Clash and Stats.Partner and ("clash: with " .. Stats.Partner.DisplayName) or "clash: none")
    end)

    local spam = Tab:AddSection({ Title = "Spam", Description = "Presses the block over and over", Side = "Right" })
    spam:AddToggle("pb_spam", {
        Text = "Spam",
        Default = false,
        Callback = function(v) Parry.Spam = v end,
    })
    spam:AddKeybind("pb_spam_key", {
        Text = "Spam while held",
        Default = "None",
        Mode = "Hold",
        Callback = function(state) Parry.SpamHeld = state == true end,
    })
    spam:AddSlider("pb_cps", {
        Text = "Clicks a second",
        Min = 5, Max = 200, Default = Parry.SpamCps, Increment = 1, Suffix = "/s",
        Callback = function(v)
            Parry.SpamCps = v
            paintPad()
        end,
    })
    local touch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
    spam:AddToggle("pb_pad", {
        Text = "Spam button on screen",
        Description = "hold to spam, drag by the bar, lock keeps it going",
        Default = touch,
        Callback = function(v) setPad(v) end,
    })
    if touch then setPad(true) end
    spam:AddSlider("pb_pad_size", {
        Text = "Button size",
        Min = 44, Max = 140, Default = Pad.Size, Increment = 1, Suffix = "px",
        Callback = function(v)
            Pad.Size = v
            layoutPad()
        end,
    })
end

do
    local Tab = Window:AddTab("Aim", "crosshair")

    local aim = Tab:AddModule("pb_aim", {
        Title = "Aim the ball",
        Description = "the server sends it where your camera faces; this tells it you face the chosen player",
        Side = "Left",
        Default = Aim.Enabled,
        Callback = function(v) Aim.Enabled = v end,
    })
    aim:AddKeybind("pb_aim_key", { Text = "Key", Default = "None", Bind = aim })
    aim:AddDropdown("pb_aim_mode", {
        Text = "Send it to",
        Values = { "Farthest", "Closest", "Random", "Player" },
        Default = Aim.Mode,
        Callback = function(v) Aim.Mode = v or "Farthest" end,
    })
    local playerDrop = aim:AddDropdown("pb_aim_player", {
        Text = "Player (for \"Player\")",
        Values = playerNames(),
        AllowNone = true,
        Searchable = true,
        Callback = function(v) Aim.Player = v end,
    })
    local function refresh() pcall(function() playerDrop:SetValues(playerNames()) end) end
    track(Players.PlayerAdded:Connect(refresh))
    track(Players.PlayerRemoving:Connect(function() task.defer(refresh) end))
    aim:AddToggle("pb_aim_packet", {
        Text = "Aim the parry packet too",
        Description = "needs hookmetamethod",
        Default = Aim.Packet,
        Callback = function(v) Aim.Packet = v end,
    })
    local aimStatus = aim:AddLabel({ Text = "aim: off", Color = "SubText" })
    every(0.25, function()
        aimStatus:SetText(not Aim.Enabled and "aim: off"
            or (AimTarget and ("aim: sending it to " .. AimTarget.DisplayName .. " (@" .. AimTarget.Name .. ")"))
            or "aim: nobody to send it to")
    end)

    local rules = Tab:AddSection({ Title = "Rules", Side = "Right" })
    rules:AddLabel("Teammates, cloaked players and players out of lives are never picked. A Dark Sealed player always gets it, that is the game's rule.")
end

do
    local Tab = Window:AddTab("Visuals", "eye")

    local look = Tab:AddSection({ Title = "Ball", Description = "The ball, its path and target", Side = "Left" })
    look:AddToggle("pb_v_ball", { Text = "Highlight the ball", Default = Visual.Ball, Callback = function(v) Visual.Ball = v end })
    look:AddColorPicker("pb_v_ball_c", { Text = "Ball color", Default = Visual.BallColor, Callback = function(c) Visual.BallColor = c end })
    look:AddColorPicker("pb_v_mine_c", { Text = "On you", Default = Visual.MineColor, Callback = function(c) Visual.MineColor = c end })
    look:AddToggle("pb_v_path", { Text = "Predicted path", Description = "the next 0.8s, from the game's own movement", Default = Visual.Path, Callback = function(v) Visual.Path = v end })
    look:AddColorPicker("pb_v_path_c", { Text = "Path color", Default = Visual.PathColor, Callback = function(c) Visual.PathColor = c end })
    look:AddToggle("pb_v_tracer", { Text = "Target tracer", Default = Visual.Tracer, Callback = function(v) Visual.Tracer = v end })
    look:AddColorPicker("pb_v_tracer_c", { Text = "Tracer color", Default = Visual.TracerColor, Callback = function(c) Visual.TracerColor = c end })

    local hud = Tab:AddSection({ Title = "You", Description = "Timing and ranges", Side = "Right" })
    hud:AddToggle("pb_v_hud", { Text = "Timing bar", Description = "green is where auto parry presses", Default = Visual.Hud, Callback = function(v) Visual.Hud = v end })
    hud:AddToggle("pb_v_range", { Text = "My parry range", Default = Visual.Range, Callback = function(v) Visual.Range = v end })
    hud:AddColorPicker("pb_v_range_c", { Text = "Range color", Default = Visual.RangeColor, Callback = function(c) Visual.RangeColor = c end })
    hud:AddToggle("pb_v_ranges", { Text = "Everyone's range", Description = "orange is grown by Resilience", Default = Visual.Ranges, Callback = function(v) Visual.Ranges = v end })
    if not HasDrawing then hud:AddLabel({ Text = "This executor has no Drawing library: the path, tracer and timing bar can't show.", Color = "SubText" }) end
end

Window:AddSettingsTab({ Title = "Settings", Icon = "settings" })
