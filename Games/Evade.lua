--// EVADE --------------------------------------------------------------------------------------------
-- Evade (game 3647333358) by Hexagon Development Community. Built on Vanta (Ui3 repo).
--
-- How the game works (from its own client code, ReplicatedStorage.Objects.Game and Services):
--   Characters  Every player and nextbot is a model in workspace.Players with a "Tag" attribute; nextbots
--               also have "AI". CharacterService keeps a Character object for each (DataRegistry, Model,
--               and for you Movement and Actions).
--   Movement    Runs on your client. Each frame Movement asks MoveStats:GetMoveStats() for its stats (Speed
--               1500 = 16.7 studs/s, Friction 5, AirStrafeAcceleration 182, JumpHeight 3, JumpCap 1,
--               BhopEnabled false...) and the state's move function (Run, Air, Slide...) uses them. So the
--               changes here go on top of what the game computed, and every state keeps its own speed.
--               Holding jump on a controller (Movement.XboxJumping) makes the game jump again each time
--               you land: that's the auto bhop. Your client sends Speed, State and CanBeCarried itself.
--   Actions     Boost (Dodge) is an action on a 6 s cooldown that the client times (Action.LastActivated).
--   Reviving    Interact("Revive", tag, true) starts it, Interact("Revive", tag) after ReviveLength (1.4 s)
--               finishes it. 8 studs range.
--   Tickets     Collected by distance (14 studs) through Collectibles.Invoke; the game does it as soon as
--               you are close. Other collectables (USBs, notes, CDs) need you within 4 studs.
--   Tricks      LedgeTrimp is the one trick your client reports itself (10 points, 2 s cooldown).
--   VerifyRange The server asks your client "is this character within N studs of you?" and trusts it.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local HttpService = game:GetService("HttpService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__EvadeUnload then
    pcall(Genv.__EvadeUnload)
end
Genv.__EvadeRun = (Genv.__EvadeRun or 0) + 1
local RUN = Genv.__EvadeRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__EvadeRun == RUN
end

--// Vanta \\--
local Library
do
    local ref = "main"
    local ok, sha = pcall(function()
        return HttpService:JSONDecode(game:HttpGet("https://api.github.com/repos/iamdookie1/Ui3/commits/main")).sha
    end)
    if ok and type(sha) == "string" then
        ref = sha
    end
    local base = ("https://raw.githubusercontent.com/iamdookie1/Ui3/%s/Vanta/"):format(ref)
    local prev = Genv.VantaSource
    Genv.VantaSource = base .. "src/"
    local okL, lib = pcall(function()
        return loadstring(game:HttpGet(base .. "init.lua"))()
    end)
    Genv.VantaSource = prev
    if not okL then
        error("Couldn't load Vanta: " .. tostring(lib), 0)
    end
    Library = lib
end
if not alive() then
    return
end

local IsTouch = UserInputService.TouchEnabled and not UserInputService.MouseEnabled

--// Settings \\--
local Settings = {
    -- movement
    SpeedOn = false, SpeedMult = 1.25, JumpOn = false, JumpHeight = 6, AirJumps = 0,
    AutoBhop = false, BhopMode = "Hold jump", GroundFriction = 1, SlideFriction = 1, AirControl = 1,
    NoCooldowns = false, BoostButton = IsTouch, NoRagdoll = false,
    -- survival
    BotWarn = true, AutoEscape = false, EscapeDist = 18, EscapeSafe = 60,
    VerifyRange = false, NoCarry = false,
    AutoRevive = false, ReviveTP = false, ReviveRange = 150, ReviveSafe = true, ReviveReturn = true,
    SelfRevive = false,
    -- farm
    GrabTickets = false, TicketRange = 120, GrabCollectables = false, GrabReturn = true, GrabSafe = 30,
    TrickSpam = false, TouchRewards = false,
    -- lobby
    AutoVote = false, VoteChoice = 1, DailyLogin = true, AntiAfk = true,
    -- view
    EspBots = true, EspPlayers = false, EspDowned = true, EspTickets = false, Fullbright = false, NoFog = false,
}

local Connections, Cleanups = {}, {}
local function connect(signal, fn)
    local c = signal:Connect(fn)
    Connections[#Connections + 1] = c
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "Evade", Content = text, Duration = seconds or 3 })
end
local V3 = Vector3.new
local function flat(v)
    return V3(v.X, 0, v.Z)
end

--// Game \\--
local Game = {}
local function req(...)
    local node = ReplicatedStorage
    for _, name in { ... } do
        node = node and node:WaitForChild(name, 15)
    end
    if not node then
        return nil
    end
    local ok, m = pcall(require, node)
    return ok and m or nil
end
Game.CharacterService = req("Services", "Asset", "CharacterService")
Game.State = req("Services", "Data", "ServerStateRegistryService")
Game.Collectables = req("Services", "Asset", "CollectablesService")
Game.Tricks = req("Client", "Services", "Gameplay", "TrickReporter")
local Remotes = ReplicatedStorage:WaitForChild("Remotes", 15)
local UserRemotes = ReplicatedStorage:FindFirstChild("Shared") and ReplicatedStorage.Shared:FindFirstChild("UserData")
UserRemotes = UserRemotes and UserRemotes:FindFirstChild("Remotes")
local function remote(...)
    local node = Remotes
    for _, name in { ... } do
        node = node and node:FindFirstChild(name)
    end
    return node
end
local function fire(r, ...)
    if r then
        return pcall(r.FireServer, r, ...)
    end
end
local function userRemote(name)
    return UserRemotes and UserRemotes:FindFirstChild(name)
end
function Game.state(key)
    if not Game.State then
        return nil
    end
    local ok, v = pcall(Game.State.Get, Game.State, key)
    return ok and v or nil
end

--// Characters \\--
-- One scan of workspace.Players every 0.1 s: who is a nextbot, who is downed, where they are.
local Chars = { me = nil, list = {}, bots = {}, players = {}, byTag = {} }
local function isSet(v)
    return v ~= nil and v ~= false and v ~= 0
end
function Chars.local_()
    if not Game.CharacterService then
        return nil
    end
    local ok, c = pcall(Game.CharacterService.GetLocalCharacter, Game.CharacterService)
    return ok and c or nil
end
function Chars.myRoot()
    local c = LocalPlayer.Character
    return c and c.PrimaryPart
end
function Chars.scan()
    local me = Chars.local_()
    Chars.me = me
    table.clear(Chars.byTag)
    if Game.CharacterService then
        local ok, all = pcall(Game.CharacterService.GetCharacters, Game.CharacterService)
        if ok and all then
            for _, c in all do
                if c.Tag then
                    Chars.byTag[c.Tag] = c
                end
            end
        end
    end
    table.clear(Chars.list)
    table.clear(Chars.bots)
    table.clear(Chars.players)
    local folder = Workspace:FindFirstChild("Players")
    if not folder then
        return
    end
    local mine = LocalPlayer.Character
    for _, m in folder:GetChildren() do
        local root = m:IsA("Model") and m.PrimaryPart
        if root and m ~= mine then
            local tag = m:GetAttribute("Tag")
            local c = tag and Chars.byTag[tag]
            local reg = c and c.DataRegistry
            local e = {
                model = m, root = root, tag = tag, name = m.Name, char = c,
                bot = m:GetAttribute("AI") == true or (c ~= nil and c.AI == true),
                downed = reg ~= nil and isSet(reg:Get("Downed")),
                carried = reg ~= nil and isSet(reg:Get("Carried")),
                pos = root.Position, vel = root.AssemblyLinearVelocity,
            }
            Chars.list[#Chars.list + 1] = e
            if e.bot then
                Chars.bots[#Chars.bots + 1] = e
            else
                Chars.players[#Chars.players + 1] = e
            end
        end
    end
end
function Chars.reg(key)
    local me = Chars.me
    local reg = me and me.DataRegistry
    if not reg then
        return nil
    end
    return reg:Get(key)
end
function Chars.amDowned()
    return isSet(Chars.reg("Downed"))
end
-- nearest nextbot to a point, looking `ahead` seconds along its velocity
function Chars.nearestBot(p, ahead)
    local best, bd = nil, math.huge
    for _, b in Chars.bots do
        local q = b.pos + (ahead and b.vel * ahead or Vector3.zero)
        local d = (q - p).Magnitude
        if d < bd then
            best, bd = b, d
        end
    end
    return best, bd
end

--// Teleport \\--
-- The same thing the game's own Teleport task does: set the root and clear the velocity.
local function teleport(pos, look)
    local me = Chars.me
    local root = Chars.myRoot()
    if not root then
        return false
    end
    if me and me.Movement then
        pcall(me.Movement.EndClimb, me.Movement)
    end
    local dir = flat(look or root.CFrame.LookVector)
    if dir.Magnitude < 0.05 then
        dir = V3(0, 0, -1)
    end
    root.CFrame = CFrame.lookAt(pos, pos + dir)
    root.AssemblyLinearVelocity = Vector3.zero
    if me and me.DataRegistry then
        pcall(me.DataRegistry.Set, me.DataRegistry, "Velocity", Vector3.new())
    end
    return true
end
local Busy = false

--// Movement \\--
-- Wraps your MoveStats:GetMoveStats so the game computes the stats (states, perks, tickets) and the
-- changes go on top. Nothing else in the game is replaced.
local Move = { wrapped = nil, out = {}, boostAt = 0 }
local SLIDES = { Slide = true, CarrySlide = true, EmotingSlide = true }
function Move.active()
    return Settings.SpeedOn or Settings.JumpOn or Settings.AirJumps > 0 or Settings.AutoBhop
        or Settings.GroundFriction ~= 1 or Settings.SlideFriction ~= 1 or Settings.AirControl ~= 1
end
function Move.apply(movement, s)
    if type(s) ~= "table" or not Move.active() then
        return s
    end
    local out = Move.out
    table.clear(out)
    for k, v in s do
        out[k] = v
    end
    if Settings.SpeedOn and type(s.Speed) == "number" and s.Speed > 0 then
        out.Speed = s.Speed * Settings.SpeedMult
    end
    if Settings.JumpOn and type(s.JumpHeight) == "number" then
        out.JumpHeight = math.max(s.JumpHeight, Settings.JumpHeight)
    end
    if Settings.AirJumps > 0 and type(s.JumpCap) == "number" then
        out.JumpCap = s.JumpCap + Settings.AirJumps
    end
    if Settings.AutoBhop then
        out.BhopEnabled = true
    end
    if type(s.Friction) == "number" then
        local sliding = SLIDES[movement.State or ""]
        out.Friction = s.Friction * (sliding and Settings.SlideFriction or Settings.GroundFriction)
    end
    if Settings.AirControl ~= 1 then
        if type(s.AirStrafeAcceleration) == "number" then
            out.AirStrafeAcceleration = s.AirStrafeAcceleration * Settings.AirControl
        end
        if type(s.AirAcceleration) == "number" then
            out.AirAcceleration = s.AirAcceleration * Settings.AirControl
        end
    end
    return out
end
function Move.unwrap()
    local w = Move.wrapped
    if w then
        pcall(function()
            if w.had then
                rawset(w.ms, "GetMoveStats", w.orig)
            else
                rawset(w.ms, "GetMoveStats", nil)
            end
        end)
        Move.wrapped = nil
    end
end
function Move.wrap(movement)
    local ms = movement and movement.MoveStats
    if not ms or (Move.wrapped and Move.wrapped.ms == ms) then
        return
    end
    Move.unwrap()
    local orig = ms.GetMoveStats
    if type(orig) ~= "function" then
        return
    end
    local had = rawget(ms, "GetMoveStats") ~= nil
    rawset(ms, "GetMoveStats", function(self, ...)
        local s = orig(self, ...)
        if not alive() then
            return s
        end
        local ok, r = pcall(Move.apply, movement, s)
        return ok and r or s
    end)
    Move.wrapped = { ms = ms, orig = orig, had = had }
end
function Move.dodge()
    local me = Chars.me
    local acts = me and me.Actions and me.Actions.Actions
    if not acts then
        return nil
    end
    for _, a in acts do
        if a.Name == "Dodge" then
            return a
        end
    end
    return nil
end
function Move.boost()
    local a = Move.dodge()
    if not a then
        notify("No Boost: equip the Boost (Dodge) action in your loadout")
        return
    end
    if Settings.NoCooldowns and a.Action then
        a.Action.LastActivated = 0
    end
    local ok, can = pcall(a.CanActivate, a)
    if ok and can then
        pcall(a.Activate, a)
        task.delay(0.1, function()
            pcall(a.Deactivate, a)
        end)
    end
end
Move.bhopSet = false
function Move.frame()
    local me = Chars.me
    local movement = me and me.Movement
    if not movement then
        Move.bhopSet = false
        return
    end
    Move.wrap(movement)
    -- auto bhop: the game's own "jump held on a controller" path
    if Settings.AutoBhop then
        local want = Settings.BhopMode == "Always" or movement.JumpHeldDown == true
        if Settings.BhopMode == "Always" then
            local md = Chars.reg("MoveDirection")
            want = typeof(md) == "Vector3" and md.Magnitude > 0.05
            if want then
                movement.JumpHeldDown = true
            elseif Move.bhopSet then
                movement.JumpHeldDown = false
            end
        end
        movement.XboxJumping = want
        Move.bhopSet = true
    elseif Move.bhopSet then
        movement.XboxJumping = false
        Move.bhopSet = false
    end
    if Settings.NoCooldowns and me.Actions and me.Actions.Actions then
        for _, a in me.Actions.Actions do
            if a.Info and a.Info.Cooldown and a.Action and a.Name ~= "Whistle" then
                a.Action.LastActivated = 0
            end
        end
    end
    if Settings.NoRagdoll and movement.DisableReasons and movement.DisableReasons.Ragdolling then
        movement.DisableReasons.Ragdolling = nil
    end
end

--// Survival \\--
local Escape = { at = -math.huge, last = "" }
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
local function groundAt(p)
    local list = { Workspace:FindFirstChild("Players"), Workspace:FindFirstChild("Effects"), Workspace.CurrentCamera }
    rayParams.FilterDescendantsInstances = list
    local hit = Workspace:Raycast(p + V3(0, 30, 0), V3(0, -90, 0), rayParams)
    if hit and hit.Normal.Y > 0.6 then
        return hit.Position + V3(0, 3, 0)
    end
    return nil
end
local function botGap(p)
    local _, d = Chars.nearestBot(p, 0.5)
    return d
end
function Escape.step()
    if not Settings.AutoEscape or Busy or os.clock() - Escape.at < 1.2 or #Chars.bots == 0 then
        return
    end
    local root = Chars.myRoot()
    if not root or Chars.amDowned() then
        return
    end
    local p = root.Position
    local bot, d = Chars.nearestBot(p, 0)
    if not bot then
        return
    end
    local closing = -(bot.vel:Dot((p - bot.pos).Unit))
    local soon = d < Settings.EscapeDist or (closing < -5 and d / -closing < 0.45 and d < Settings.EscapeDist * 2)
    if not soon then
        return
    end
    local best, bestGap = nil, botGap(p)
    local function try(q)
        if not q then
            return
        end
        local g = botGap(q) - math.max(0, math.abs(q.Y - p.Y) - 30) * 0.5
        if g > bestGap then
            best, bestGap = q, g
        end
    end
    for _, pl in Chars.players do
        if not pl.downed then
            try(pl.pos + V3(0, 1, 0))
        end
    end
    for i = 1, 24 do
        local a = (i / 24) * math.pi * 2 + math.random() * 0.2
        local r = 40 + math.random() * 110
        try(groundAt(p + V3(math.cos(a) * r, 0, math.sin(a) * r)))
    end
    if best and bestGap >= math.min(Settings.EscapeSafe, d + 25) then
        Escape.at = os.clock()
        teleport(best)
        Escape.last = ("Escaped %s (%d -> %d studs)"):format(bot.name, d, bestGap)
    end
end

-- VerifyRange: the game's own answer, unless it's about a nextbot and the toggle is on.
local Verify = { orig = nil, set = false }
local function verifyOriginal(tag, range)
    local found
    local folder = Workspace:FindFirstChild("Players")
    for _, child in (folder and folder:GetChildren() or {}) do
        if child:GetAttribute("Tag") == tag then
            found = child
        end
    end
    local mine = LocalPlayer.Character
    if not found or not found.PrimaryPart or not mine or not mine.Parent or not mine.PrimaryPart then
        return true
    end
    return range >= (mine.PrimaryPart.Position - found.PrimaryPart.Position).Magnitude
end
function Verify.apply(on)
    local r = remote("Character", "VerifyRange")
    if not r then
        return
    end
    if on then
        if not Verify.set then
            if typeof(getcallbackvalue) == "function" then
                local ok, f = pcall(getcallbackvalue, r, "OnClientInvoke")
                if ok and type(f) == "function" then
                    Verify.orig = f
                end
            end
            Verify.set = true
        end
        r.OnClientInvoke = function(tag, range)
            if Settings.VerifyRange and alive() then
                local c = Chars.byTag[tag]
                local folder = Workspace:FindFirstChild("Players")
                local isBot = c and c.AI == true
                if not isBot and folder then
                    for _, m in folder:GetChildren() do
                        if m:GetAttribute("Tag") == tag and m:GetAttribute("AI") == true then
                            isBot = true
                        end
                    end
                end
                if isBot then
                    return false
                end
            end
            return (Verify.orig or verifyOriginal)(tag, range)
        end
    elseif Verify.set then
        r.OnClientInvoke = Verify.orig or verifyOriginal
        Verify.set = false
    end
end

-- Reviving, through the game's own Interact calls.
local Revive = { status = "", done = 0, selfAt = -math.huge, failed = {} }
function Revive.run(t)
    Busy = true
    local interact = remote("Character", "Interact")
    local root = Chars.myRoot()
    local home = root and root.CFrame
    local far = (t.pos - root.Position).Magnitude > 7
    local function stay()
        if far and t.root.Parent then
            local side = flat(root.Position - t.root.Position)
            side = side.Magnitude > 0.1 and side.Unit * 2.5 or V3(2.5, 0, 0)
            teleport(t.root.Position + side + V3(0, 0.5, 0), -side)
        end
    end
    stay()
    task.wait(0.05)
    fire(interact, "Revive", t.tag, true)
    local len = tonumber(Chars.reg("ReviveLength")) or 1.4
    local t0 = os.clock()
    while alive() and os.clock() - t0 < len + 0.15 do
        if not t.root.Parent or Chars.amDowned() then
            break
        end
        stay()
        task.wait()
    end
    fire(interact, "Revive", t.tag)
    Revive.done += 1
    Revive.status = "Revived " .. t.name
    task.wait(0.15)
    if far and home and Settings.ReviveReturn and botGap(home.Position) > 25 then
        teleport(home.Position)
    end
    Revive.failed[t.tag] = os.clock()
    Busy = false
end
function Revive.step()
    if Chars.amDowned() then
        if Settings.SelfRevive and os.clock() - Revive.selfAt > 4 then
            Revive.selfAt = os.clock()
            fire(userRemote("UseVoucher"), "Revive")
            Revive.status = "Used a revive"
        end
        return
    end
    if not Settings.AutoRevive or Busy then
        return
    end
    local root = Chars.myRoot()
    if not root then
        return
    end
    local best, bd = nil, math.huge
    local reach = Settings.ReviveTP and Settings.ReviveRange or 7.5
    for _, pl in Chars.players do
        if pl.downed and not pl.carried and pl.tag and os.clock() - (Revive.failed[pl.tag] or -math.huge) > 3 then
            local d = (pl.pos - root.Position).Magnitude
            local safe = not Settings.ReviveSafe or botGap(pl.pos) > 22
            if d <= reach and d < bd and safe then
                best, bd = pl, d
            end
        end
    end
    if best then
        task.spawn(Revive.run, best)
    end
end
function Revive.noCarry()
    if Settings.NoCarry and Chars.me and Chars.me.DataRegistry then
        if Chars.reg("CanBeCarried") ~= false then
            pcall(Chars.me.DataRegistry.Set, Chars.me.DataRegistry, "CanBeCarried", false)
        end
    end
end

--// Farm \\--
local Farm = { status = "", tickets = 0, items = 0, tricks = 0, trickAt = -math.huge, touchAt = -math.huge }
local function eachCollectable(fn)
    local svc = Game.Collectables
    if not svc or not svc.Contexts then
        return
    end
    for _, ctx in svc.Contexts do
        for _, v in (ctx.CollectableIDs or {}) do
            if v.Ready and not v.Collected then
                local ok, model = pcall(v.GetCollectableModel, v)
                local pp = ok and model and model.PrimaryPart
                if pp and pp.Parent then
                    local ty = v.Properties and v.Properties.Type
                    fn(v, pp, ty and ty.Value)
                end
            end
        end
    end
end
function Farm.grab(v, pp, kind)
    Busy = true
    local root = Chars.myRoot()
    local home = root and root.CFrame
    teleport(pp.Position + V3(0, 1.5, 0))
    local t0 = os.clock()
    if kind == "Ticket" then
        -- the game's own Distance method picks it up next frame
        while alive() and not v.Collected and os.clock() - t0 < 0.5 do
            task.wait()
        end
    else
        task.wait(0.1)
        pcall(v.TryCollect, v)
    end
    if v.Collected then
        if kind == "Ticket" then
            Farm.tickets += 1
        else
            Farm.items += 1
        end
    else
        v.__dkSkip = os.clock()
    end
    task.wait(0.05)
    if Settings.GrabReturn and home and botGap(home.Position) > 25 then
        teleport(home.Position)
    end
    Busy = false
end
function Farm.step()
    if Busy or Chars.amDowned() or not (Settings.GrabTickets or Settings.GrabCollectables) then
        return
    end
    local root = Chars.myRoot()
    if not root then
        return
    end
    local best, bd, bkind = nil, math.huge, nil
    eachCollectable(function(v, pp, kind)
        if os.clock() - (v.__dkSkip or -math.huge) < 5 then
            return
        end
        local isTicket = kind == "Ticket"
        if (isTicket and not Settings.GrabTickets) or (not isTicket and not Settings.GrabCollectables) then
            return
        end
        local d = (pp.Position - root.Position).Magnitude
        if isTicket and d <= 12 then
            return
        end
        if d <= Settings.TicketRange and d < bd and botGap(pp.Position) > Settings.GrabSafe then
            best, bd, bkind = { v = v, pp = pp }, d, kind
        end
    end)
    if best then
        task.spawn(Farm.grab, best.v, best.pp, bkind)
    end
end
function Farm.trick()
    if not Settings.TrickSpam or not Game.Tricks or not Chars.me or Chars.amDowned() then
        return
    end
    if os.clock() - Farm.trickAt < 2.05 then
        return
    end
    Farm.trickAt = os.clock()
    local jump = math.sqrt(2 * Workspace.Gravity * 3)
    local ok, sent = pcall(Game.Tricks.Request, "LedgeTrimp", {
        Up = jump * (2.1 + math.random() * 0.6),
        ClimbedAgo = 0.05 + math.random() * 0.2,
    })
    if ok and sent then
        Farm.tricks += 1
    end
end
function Farm.touch()
    if not Settings.TouchRewards or os.clock() - Farm.touchAt < 1.1 or not Chars.me then
        return
    end
    Farm.touchAt = os.clock()
    local r = remote("Character", "TouchReward")
    for _, m in CollectionService:GetTagged("TouchReward") do
        local tag = m:GetAttribute("Tag")
        if tag and m:IsDescendantOf(Workspace) then
            fire(r, tag)
            return
        end
    end
end
if Game.Tricks and Game.Tricks.Awarded then
    pcall(function()
        connect(Game.Tricks.Awarded, function(name, value)
            Farm.status = ("Trick: %s +%s"):format(tostring(name), tostring(value))
        end)
    end)
end

--// Lobby \\--
local Lobby = { voted = nil, dailyAt = -math.huge }
function Lobby.step()
    if Settings.AutoVote then
        local voting = Game.state("Voting")
        if isSet(voting) then
            if Lobby.voted ~= voting then
                Lobby.voted = voting
                task.delay(1 + math.random(), function()
                    fire(remote("Round", "Vote"), Settings.VoteChoice)
                end)
            end
        else
            Lobby.voted = nil
        end
    end
    if Settings.DailyLogin and os.clock() - Lobby.dailyAt > 600 then
        Lobby.dailyAt = os.clock()
        fire(userRemote("ClaimDailyLogin"))
    end
end
function Lobby.redeem(code)
    code = string.upper((tostring(code or ""):gsub("^%s*(.-)%s*$", "%1")))
    if code ~= "" then
        fire(userRemote("RedeemCode"), code)
        notify("Sent code " .. code)
    end
end
connect(LocalPlayer.Idled, function()
    if Settings.AntiAfk then
        pcall(function()
            local vu = game:GetService("VirtualUser")
            vu:CaptureController()
            vu:ClickButton2(Vector2.new())
        end)
    end
end)

--// View \\--
local View = { gui = nil, tags = {}, light = nil }
local function guiRoot()
    local ok, h = pcall(function()
        return gethui and gethui() or game:GetService("CoreGui")
    end)
    return ok and h or LocalPlayer:WaitForChild("PlayerGui")
end
function View.folder()
    if not View.gui or not View.gui.Parent then
        local f = Instance.new("Folder")
        f.Name = "dk_evade_esp"
        f.Parent = guiRoot()
        View.gui = f
    end
    return View.gui
end
local function newTag(adornee)
    local b = Instance.new("BillboardGui")
    b.Size = UDim2.fromOffset(160, 34)
    b.StudsOffset = V3(0, 3.2, 0)
    b.AlwaysOnTop = true
    b.LightInfluence = 0
    b.Adornee = adornee
    local t = Instance.new("TextLabel")
    t.Size = UDim2.fromScale(1, 1)
    t.BackgroundTransparency = 1
    t.Font = Enum.Font.GothamBold
    t.TextSize = 13
    t.TextStrokeTransparency = 0.4
    t.TextColor3 = Color3.new(1, 1, 1)
    t.Parent = b
    b.Parent = View.folder()
    return { gui = b, label = t, hl = nil }
end
local BOT_RED = Color3.fromRGB(255, 70, 70)
local DOWN_ORANGE = Color3.fromRGB(255, 170, 60)
local TICKET_GOLD = Color3.fromRGB(255, 225, 90)
function View.step()
    local root = Chars.myRoot()
    local p = root and root.Position or Workspace.CurrentCamera.CFrame.Position
    local seen = {}
    local function show(key, adornee, text, color, highlight)
        seen[key] = true
        local tag = View.tags[key]
        if not tag or tag.gui.Adornee ~= adornee or not tag.gui.Parent then
            if tag then
                tag.gui:Destroy()
                if tag.hl then
                    tag.hl:Destroy()
                end
            end
            tag = newTag(adornee)
            View.tags[key] = tag
        end
        tag.label.Text = text
        tag.label.TextColor3 = color
        if highlight and not tag.hl then
            local h = Instance.new("Highlight")
            h.FillColor = color
            h.OutlineColor = color
            h.FillTransparency = 0.6
            h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            h.Adornee = highlight
            h.Parent = View.folder()
            tag.hl = h
        elseif not highlight and tag.hl then
            tag.hl:Destroy()
            tag.hl = nil
        end
    end
    for _, e in Chars.list do
        local d = math.floor((e.pos - p).Magnitude)
        if e.bot and Settings.EspBots then
            show(e.model, e.root, ("%s  %d"):format(e.name, d), BOT_RED, e.model)
        elseif not e.bot and e.downed and Settings.EspDowned then
            show(e.model, e.root, ("%s  DOWNED  %d"):format(e.name, d), DOWN_ORANGE, nil)
        elseif not e.bot and Settings.EspPlayers then
            show(e.model, e.root, ("%s  %d"):format(e.name, d), Color3.new(1, 1, 1), nil)
        end
    end
    if Settings.EspTickets then
        eachCollectable(function(v, pp, kind)
            local d = math.floor((pp.Position - p).Magnitude)
            show(v, pp, ("%s  %d"):format(kind == "Ticket" and "Ticket" or tostring(kind or "Item"), d), TICKET_GOLD, nil)
        end)
    end
    for key, tag in View.tags do
        if not seen[key] then
            tag.gui:Destroy()
            if tag.hl then
                tag.hl:Destroy()
            end
            View.tags[key] = nil
        end
    end
end
local LIGHT_KEYS = { "Brightness", "ClockTime", "FogEnd", "FogStart", "GlobalShadows", "Ambient", "OutdoorAmbient" }
function View.lighting()
    local on = Settings.Fullbright or Settings.NoFog
    if on and not View.light then
        View.light = { atmo = {} }
        for _, k in LIGHT_KEYS do
            View.light[k] = Lighting[k]
        end
    end
    if not View.light then
        return
    end
    if Settings.Fullbright then
        Lighting.Brightness = 2
        Lighting.ClockTime = 14
        Lighting.GlobalShadows = false
        Lighting.Ambient = Color3.fromRGB(180, 180, 180)
        Lighting.OutdoorAmbient = Color3.fromRGB(180, 180, 180)
    end
    if Settings.NoFog then
        Lighting.FogEnd = 1e6
        Lighting.FogStart = 1e6
        for _, a in Lighting:GetChildren() do
            if a:IsA("Atmosphere") then
                if View.light.atmo[a] == nil then
                    View.light.atmo[a] = a.Density
                end
                a.Density = 0
            end
        end
    end
    if not on then
        View.restoreLighting()
    end
end
function View.restoreLighting()
    local l = View.light
    if not l then
        return
    end
    View.light = nil
    for _, k in LIGHT_KEYS do
        pcall(function()
            Lighting[k] = l[k]
        end)
    end
    for a, dens in l.atmo do
        pcall(function()
            a.Density = dens
        end)
    end
end
function View.clear()
    for key, tag in View.tags do
        pcall(tag.gui.Destroy, tag.gui)
        if tag.hl then
            pcall(tag.hl.Destroy, tag.hl)
        end
        View.tags[key] = nil
    end
end

--// Boost button (phones) \\--
local BoostUI = {}
function BoostUI.set(on)
    if not on then
        if BoostUI.gui then
            BoostUI.gui:Destroy()
            BoostUI.gui = nil
        end
        return
    end
    if BoostUI.gui then
        return
    end
    local sg = Instance.new("ScreenGui")
    sg.Name = "dk_evade_boost"
    sg.ResetOnSpawn = false
    sg.IgnoreGuiInset = true
    local b = Instance.new("TextButton")
    b.Size = UDim2.fromOffset(78, 78)
    b.Position = BoostUI.pos or UDim2.new(1, -230, 1, -170)
    b.AnchorPoint = Vector2.new(0.5, 0.5)
    b.BackgroundColor3 = Color3.fromRGB(25, 25, 30)
    b.BackgroundTransparency = 0.25
    b.Text = "BOOST"
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.GothamBold
    b.TextSize = 15
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(1, 0)
    corner.Parent = b
    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.new(1, 1, 1)
    stroke.Transparency = 0.6
    stroke.Thickness = 2
    stroke.Parent = b
    local down, startPos, startIn, moved
    b.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
            down, moved, startPos, startIn = input, false, b.Position, input.Position
        end
    end)
    b.InputChanged:Connect(function(input)
        if down and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseMovement) then
            local d = input.Position - startIn
            if d.Magnitude > 12 then
                moved = true
            end
            if moved then
                b.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
                BoostUI.pos = b.Position
            end
        end
    end)
    b.InputEnded:Connect(function(input)
        if down and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1) then
            if not moved then
                task.spawn(Move.boost)
            end
            down = nil
        end
    end)
    b.Parent = sg
    sg.Parent = guiRoot()
    BoostUI.gui = sg
end

--// Loops \\--
connect(RunService.Heartbeat, function()
    if not alive() then
        return
    end
    pcall(Move.frame)
end)
task.spawn(function()
    local slow = 0
    while alive() do
        pcall(Chars.scan)
        pcall(Escape.step)
        pcall(Revive.step)
        pcall(Farm.step)
        slow += 1
        if slow % 3 == 0 then
            pcall(View.step)
            pcall(Revive.noCarry)
            pcall(Farm.trick)
            pcall(Farm.touch)
            pcall(View.lighting)
        end
        if slow % 10 == 0 then
            pcall(Lobby.step)
        end
        task.wait(0.1)
    end
end)

--// Menu \\--
local Window = Library:CreateWindow({
    Title = "dookie hub",
    Subtitle = "Evade",
    Size = IsTouch and Vector2.new(620, 400) or Vector2.new(860, 580),
    Keybind = Enum.KeyCode.RightControl,
    Search = true,
})
local function toggle(box, key, text, tip, cb)
    return box:AddToggle(key, { Text = text, Description = tip, Default = Settings[key], Callback = function(v)
        Settings[key] = v
        if cb then
            cb(v)
        end
    end })
end
local function slider(box, key, text, min, max, rounding, suffix, tip)
    return box:AddSlider(key, { Text = text, Description = tip, Default = Settings[key], Min = min, Max = max,
        Increment = 1 / 10 ^ (rounding or 0), Suffix = suffix, Callback = function(v)
        Settings[key] = v
    end })
end
local function dropdown(box, key, text, values, tip)
    return box:AddDropdown(key, { Text = text, Description = tip, Values = values, Default = Settings[key], Callback = function(v)
        Settings[key] = v
    end })
end
local function status(box, fn)
    local l = box:AddLabel({ Text = "...", Color = "SubText" })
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
    local Tab = Window:AddTab("Movement", "zap")
    local M = Tab:AddSection({ Title = "Movement", Description = "On top of the game's own stats, so states and perks still count", Side = "Left" })
    toggle(M, "SpeedOn", "Speed", "Multiplies the game's speed in every state (crouch, carry and downed keep their own slow-down)")
    slider(M, "SpeedMult", "Speed", 1, 3, 2, "x", "Big values are easy for the server to spot: 1.2-1.5 is safer")
    toggle(M, "JumpOn", "Jump height", "Raises the game's jump height")
    slider(M, "JumpHeight", "Jump height", 3, 30, 1, "", "Default is 3")
    slider(M, "AirJumps", "Extra air jumps", 0, 5, 0, "", "The game's own double jump (sound and effect included)")
    local B = Tab:AddSection({ Title = "Bhop and slide", Side = "Right" })
    toggle(B, "AutoBhop", "Auto bhop", "Jumps again the moment you land and keeps your speed, like holding jump on a controller")
    dropdown(B, "BhopMode", "Bhop when", { "Hold jump", "Always" }, "Always: whenever you're moving")
    slider(B, "GroundFriction", "Ground friction", 0.2, 2, 2, "x", "Lower keeps more speed when you land")
    slider(B, "SlideFriction", "Slide friction", 0, 2, 2, "x", "0 is an infinite slide")
    slider(B, "AirControl", "Air control", 0.5, 3, 2, "x", "Air strafe and air acceleration")
    local A = Tab:AddSection({ Title = "Actions", Side = "Left" })
    toggle(A, "NoCooldowns", "No action cooldowns", "Boost and the other timed actions are ready again right away")
    toggle(A, "BoostButton", "Boost button", "On-screen button for the game's Boost (drag it to move it)", function(v)
        BoostUI.set(v)
    end)
    A:AddKeybind("BoostKey", { Text = "Boost key", Default = "None", Mode = "Press", Callback = function()
        task.spawn(Move.boost)
    end })
    toggle(A, "NoRagdoll", "Move while ragdolled", "Ragdolling doesn't take your controls away")
end
do
    local Tab = Window:AddTab("Survival", "shield")
    local S = Tab:AddSection({ Title = "Nextbots", Side = "Left" })
    toggle(S, "AutoEscape", "Auto escape", "When a nextbot is about to reach you, jumps you to the spot furthest from every bot (other players or open ground nearby)")
    slider(S, "EscapeDist", "Escape when closer than", 8, 40, 0, " studs")
    slider(S, "EscapeSafe", "Land at least", 30, 150, 0, " studs away")
    toggle(S, "VerifyRange", "Out of nextbot range (test)", "When the server asks your game whether a nextbot is within reach of you, it says no. Can't see what the server uses it for; test it")
    toggle(S, "NoCarry", "Can't be carried", "Tells the server you can't be picked up (your game sends this value itself)")
    status(S, function()
        local root = Chars.myRoot()
        local bot, d = nil, nil
        if root then
            bot, d = Chars.nearestBot(root.Position, 0)
        end
        local line = bot and ("Closest bot: %s, %d studs"):format(bot.name, d) or "No nextbots"
        return line .. (Escape.last ~= "" and ("\n" .. Escape.last) or "")
    end)
    local R = Tab:AddSection({ Title = "Reviving", Description = "The game's own revive: 1.4 s, 8 studs", Side = "Right" })
    toggle(R, "AutoRevive", "Auto revive", "Revives downed players next to you")
    toggle(R, "ReviveTP", "Go to them", "Teleports to downed players within range, revives, and comes back")
    slider(R, "ReviveRange", "Range", 10, 500, 0, " studs")
    toggle(R, "ReviveSafe", "Skip if a bot is near them", "Doesn't go to someone with a nextbot within 22 studs")
    toggle(R, "ReviveReturn", "Come back after")
    toggle(R, "SelfRevive", "Revive yourself", "Uses one of your revives when you're downed (costs one)")
    status(R, function()
        return ("Revived %d%s"):format(Revive.done, Revive.status ~= "" and ("  |  " .. Revive.status) or "")
    end)
end
do
    local Tab = Window:AddTab("Farm", "gift")
    local F = Tab:AddSection({ Title = "Tickets and collectables", Side = "Left" })
    toggle(F, "GrabTickets", "Grab tickets", "Teleports to the nearest ticket, lets the game pick it up, and comes back")
    toggle(F, "GrabCollectables", "Grab collectables", "USBs, notes and CDs (Collectable Found trick)")
    slider(F, "TicketRange", "Range", 20, 1000, 0, " studs")
    slider(F, "GrabSafe", "Skip if a bot is within", 0, 80, 0, " studs")
    toggle(F, "GrabReturn", "Come back after")
    status(F, function()
        return ("Tickets %d, collectables %d"):format(Farm.tickets, Farm.items)
    end)
    local T = Tab:AddSection({ Title = "Points", Side = "Right" })
    toggle(T, "TrickSpam", "Ledge trimp points (test)", "Reports the Ledge Trimp trick every 2 s through the game's own reporter (10 points each). The server may check it")
    toggle(T, "TouchRewards", "Touch rewards (test)", "Claims touch rewards on the map by their tag, from anywhere")
    status(T, function()
        return ("Trimps sent %d%s"):format(Farm.tricks, Farm.status ~= "" and ("  |  " .. Farm.status) or "")
    end)
end
do
    local Tab = Window:AddTab("View", "eye")
    local E = Tab:AddSection({ Title = "ESP", Side = "Left" })
    toggle(E, "EspBots", "Nextbots", "Red, with distance")
    toggle(E, "EspDowned", "Downed players", "Orange")
    toggle(E, "EspPlayers", "Players")
    toggle(E, "EspTickets", "Tickets and collectables", "Gold")
    local L = Tab:AddSection({ Title = "Lighting", Side = "Right" })
    toggle(L, "Fullbright", "Fullbright", "Beats the Darkness round")
    toggle(L, "NoFog", "No fog", "Beats the Fog round")
    status(L, function()
        local round = Game.state("RoundStatus")
        local t = Game.state("Time")
        local special = Game.state("SpecialRound")
        return ("Round: %s  |  Time: %s%s"):format(tostring(round or "-"), tostring(t and math.floor(tonumber(t) or 0) or "-"),
            isSet(special) and ("  |  Special: " .. tostring(special)) or "")
    end)
end
do
    local Tab = Window:AddTab("Lobby", "home")
    local L = Tab:AddSection({ Title = "Lobby", Side = "Left" })
    toggle(L, "AutoVote", "Auto vote", "Votes the choice below when voting starts")
    slider(L, "VoteChoice", "Vote for choice", 1, 4, 0, "", "1 is the left-most card")
    toggle(L, "DailyLogin", "Claim daily login")
    toggle(L, "AntiAfk", "Anti AFK", "Stops the idle kick")
    local C = Tab:AddSection({ Title = "Codes", Side = "Right" })
    C:AddInput("Code", { Text = "Redeem code", Placeholder = "code", Default = "", Finished = true, Callback = function(v)
        task.spawn(Lobby.redeem, v)
    end })
    C:AddButton({ Text = "Unload", Confirm = true, Callback = function()
        if Genv.__EvadeUnload then
            Genv.__EvadeUnload()
        end
    end })
end
Window:AddSettingsTab({ Title = "Settings", Icon = "settings" })

-- settings that act the moment they change
task.spawn(function()
    local lastVerify, lastBoost
    while alive() do
        if Settings.VerifyRange ~= lastVerify then
            lastVerify = Settings.VerifyRange
            pcall(Verify.apply, Settings.VerifyRange)
        end
        if Settings.BoostButton ~= lastBoost then
            lastBoost = Settings.BoostButton
            pcall(BoostUI.set, Settings.BoostButton)
        end
        task.wait(0.25)
    end
end)

--// Unload \\--
local function cleanup()
    if Unloaded then
        return
    end
    Unloaded = true
    Move.unwrap()
    pcall(function()
        local me = Chars.local_()
        if me and me.Movement and Move.bhopSet then
            me.Movement.XboxJumping = false
        end
        if me and me.DataRegistry and Settings.NoCarry then
            me.DataRegistry:Set("CanBeCarried", true)
        end
    end)
    pcall(Verify.apply, false)
    pcall(View.restoreLighting)
    pcall(View.clear)
    pcall(BoostUI.set, false)
    if View.gui then
        pcall(View.gui.Destroy, View.gui)
    end
    for _, c in Connections do
        pcall(c.Disconnect, c)
    end
    for i = #Cleanups, 1, -1 do
        pcall(Cleanups[i])
    end
end
Library:OnUnload(cleanup)
Genv.__EvadeUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Ready. Movement, Survival (nextbots, reviving), Farm and View tabs.", 5)
