--// BREAKING POINT 2 --------------------------------------------------------------------------------------------
-- Breaking Point 2 (place 6648893133, game 2499076778). Built on Vanta (Ui3 repo).
--
-- How the game works (from its own client, PlayerScripts.client, reached through ReplicatedStorage.library):
--   Network   library.network.send / get / sendunreliable("name", ...) (the name is rc4'd inside). What the server
--             sends lands in network.listens["name"]. Everything here goes through those same calls, and wraps the
--             game's listeners instead of replacing them, so the game's own animations and UI still run.
--   Gun       "gun give" arms you. Clicking (guns.clicked) reads mouse.Target, turns it into a player
--             (functions.parttoplayer) and asks the server: network.get("gun kill", player, isShield). The arm
--             follows mouse.Hit (guns.point). The same click tosses the potato ("toss"), picks the goose
--             ("goose"); hovering someone in a vote round votes for them ("vote").
--   Pillars   You shoot a pillar's "shield" (cracks it, attribute xen) or "sphere"; the pillar model's Value
--             holds the player's name.
--   Knife     The Blade tool fires signal "new knife" {start, target, player, attackID, damageRequest}. knife.new
--             flies it in a straight line at 135 studs/s (functions.linearprojectile, studs 4.5 per frame at 60),
--             raycasts on YOUR client and sends damageRequest on a hit. Other people's throws arrive as
--             "throw knife" with the same table.
--   Silent    The gun and the knife both read the mouse (Target / Hit), so silent aim answers those two reads
--   aim       for the game's own scripts only, and the knife's "new knife" target is moved onto where the
--             target will be when the blade gets there.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__BP2Unload then
    pcall(Genv.__BP2Unload)
end
Genv.__BP2Run = (Genv.__BP2Run or 0) + 1
local RUN = Genv.__BP2Run
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__BP2Run == RUN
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
    -- targets
    TargetMode = "Crosshair", TargetName = "", Whitelist = {}, SkipFriends = true,
    -- gun
    SilentGun = true, AutoShoot = false, ShootDelay = 0.6,
    AutoPotato = true, PotatoDelay = 0.25, AutoGoose = true, AutoVoteKill = false,
    AutoKillType = false, KillType = "Secret", AutoDice = false, DiceNumber = 0,
    -- knife
    SilentKnife = true, KnifeMode = "Crosshair", KnifeFov = 250, KnifeRange = 120, KnifeWalls = false,
    AutoThrow = false, ThrowCooldown = 0.8, RewriteSends = true, LogKnife = false,
    KnifeDodge = true, DodgeJump = true, DodgeWidth = 3.5, Juke = false, JukeRange = 60,
    -- view
    Esp = true, EspHighlight = true, AimWarn = true, ShowAim = true,
    -- lobby
    AutoMapVote = false, MapName = "", AutoPlaytime = true, AntiAfk = true, NoShake = true,
}

local Connections, Cleanups = {}, {}
local function connect(signal, fn)
    local c = signal:Connect(fn)
    Connections[#Connections + 1] = c
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "Breaking Point 2", Content = text, Duration = seconds or 3 })
end
local V3 = Vector3.new
local function flat(v)
    return V3(v.X, 0, v.Z)
end
local KNIFE_SPEED = 4.5 / 2 * 60 -- functions.linearprojectile: studs / 2 * 60 studs per second

--// Game \\--
local Game = { lib = nil }
-- ReplicatedStorage.library hands back the client table (network, cache, signal, functions, saves, gui...).
function Game.get()
    if Game.lib then
        return Game.lib
    end
    local mod = ReplicatedStorage:FindFirstChild("library")
    if not mod then
        return nil
    end
    local ok, lib = pcall(require, mod)
    if ok and lib and lib.Loaded and lib.network and lib.network.listens then
        Game.lib = lib
    end
    return Game.lib
end
function Game.mode()
    local L = Game.lib
    if not L then
        return ""
    end
    local ok, m = pcall(L.cache.get, { "gamemode" })
    return ok and m or ""
end
function Game.char(plr)
    local c = (plr or LocalPlayer).Character
    local hum = c and c:FindFirstChildOfClass("Humanoid")
    local root = c and c:FindFirstChild("HumanoidRootPart")
    if not hum or not root or hum.Health <= 0 then
        return nil
    end
    return c, root, hum
end
function Game.blade(plr, equippedOnly)
    plr = plr or LocalPlayer
    local c = plr.Character
    local b = c and c:FindFirstChild("Blade")
    if b or equippedOnly then
        return b
    end
    local bp = plr:FindFirstChildOfClass("Backpack")
    return bp and bp:FindFirstChild("Blade")
end
-- names sitting at the table (Workspace.chairs.<n>.Value)
function Game.seatedNames()
    local set = {}
    local chairs = Workspace:FindFirstChild("chairs")
    if chairs then
        for _, m in chairs:GetChildren() do
            local v = m:FindFirstChild("Value")
            if v and v:IsA("StringValue") and v.Value ~= "" then
                set[v.Value] = m
            end
        end
    end
    return set
end
-- Clicks with the game's own button handler (its MouseButton1Down connection), else fires the signal.
function Game.press(button)
    if not button then
        return false
    end
    if typeof(getconnections) == "function" then
        local ok, list = pcall(getconnections, button.MouseButton1Down)
        if ok and list and #list > 0 then
            for _, c in list do
                pcall(function()
                    if c.Function then
                        task.spawn(c.Function)
                    else
                        c:Fire()
                    end
                end)
            end
            return true
        end
    end
    if typeof(firesignal) == "function" then
        return (pcall(firesignal, button.MouseButton1Down))
    end
    return false
end

--// Network listeners \\--
-- Wraps the game's own listener: ours runs in its own thread, then the game's runs as it always did.
local Net = {}
function Net.on(name, fn)
    local L = Game.lib
    local listens = L.network.listens
    local old = listens[name]
    local mine
    mine = function(...)
        if alive() then
            task.spawn(function(...)
                local ok, err = pcall(fn, ...)
                if not ok then
                    Net.err = name .. ": " .. tostring(err)
                end
            end, ...)
        end
        if old then
            return old(...)
        end
    end
    listens[name] = mine
    table.insert(Cleanups, function()
        if listens[name] == mine then
            listens[name] = old
        end
    end)
end

--// Friends \\--
local Friends = {}
local function isFriend(plr)
    local v = Friends[plr.UserId]
    if v == nil then
        Friends[plr.UserId] = false
        task.spawn(function()
            local ok, r = pcall(LocalPlayer.IsFriendsWith, LocalPlayer, plr.UserId)
            Friends[plr.UserId] = ok and r or false
        end)
        return false
    end
    return v
end
local function skipped(plr)
    if Settings.Whitelist[plr.Name] then
        return true
    end
    return Settings.SkipFriends and isFriend(plr)
end

--// Screen \\--
local function camera()
    return Workspace.CurrentCamera
end
-- where you aim on screen: the mouse, or the middle of the screen on a phone (the game's Center Aim)
local function aimPoint()
    local cam = camera()
    if IsTouch then
        return cam.ViewportSize / 2
    end
    return UserInputService:GetMouseLocation()
end
local function screenDist(pos)
    local cam = camera()
    local sp, on = cam:WorldToViewportPoint(pos)
    if not on or sp.Z <= 0 then
        return math.huge
    end
    return (Vector2.new(sp.X, sp.Y) - aimPoint()).Magnitude
end

--// Pillars \\--
-- Every pillar's sphere and shield, by the name in its Value (rescanned at most every 2 s, only in Pillars).
local Pillars = { map = {}, at = 0 }
function Pillars.scan()
    local now = os.clock()
    if now - Pillars.at < 3 then
        return Pillars.map
    end
    Pillars.at = now
    local map = {}
    for _, d in Workspace:GetDescendants() do
        if (d.Name == "sphere" or d.Name == "shield") and d:IsA("BasePart") then
            local v = d.Parent and d.Parent:FindFirstChild("Value")
            local name = v and v:IsA("StringValue") and v.Value
            if name and name ~= "" then
                local e = map[name] or {}
                e[d.Name] = d
                map[name] = e
            end
        end
    end
    Pillars.map = map
    return map
end
-- the part to shoot on plr's pillar: an unbroken shield first, else the sphere
function Pillars.part(plr)
    local e = Pillars.scan()[plr.Name]
    if not e then
        return nil
    end
    local L = Game.lib
    if L and L.ignore and L.ignore:FindFirstChild("e" .. plr.UserId) then
        return nil -- its shield is being broken
    end
    local sh = e.shield
    if sh and sh.Parent and not sh.Parent:GetAttribute("xen") and sh.Transparency < 1 then
        return sh, true
    end
    if e.sphere and e.sphere.Parent then
        return e.sphere, false
    end
end

--// Targets \\--
local Targets = { last = nil }
-- who the gun / potato / goose / vote goes to: alive, not you, at the table if anyone is, not skipped
function Targets.gunList()
    local seated = Game.seatedNames()
    local anySeated = next(seated) ~= nil
    local pillars = Game.mode() == "Pillars"
    local out = {}
    for _, plr in Players:GetPlayers() do
        if plr ~= LocalPlayer and not skipped(plr) then
            local c = plr.Character
            local hum = c and c:FindFirstChildOfClass("Humanoid")
            local head = c and (c:FindFirstChild("Head") or c:FindFirstChild("Torso"))
            if hum and hum.Health > 0 and head then
                local part, shield = head, false
                if pillars then
                    part, shield = Pillars.part(plr)
                end
                if part and (pillars or not anySeated or seated[plr.Name]) then
                    out[#out + 1] = { plr = plr, part = part, shield = shield }
                end
            end
        end
    end
    return out
end
function Targets.pick(list, mode, name)
    if #list == 0 then
        return nil
    end
    if mode == "Player" and name ~= "" then
        local lname = name:lower()
        for _, t in list do
            if t.plr.Name:lower():find(lname, 1, true) or t.plr.DisplayName:lower():find(lname, 1, true) then
                return t
            end
        end
    end
    if mode == "Random" then
        -- keep the same random one while they're still a target
        if Targets.last then
            for _, t in list do
                if t.plr == Targets.last then
                    return t
                end
            end
        end
        local t = list[math.random(1, #list)]
        Targets.last = t.plr
        return t
    end
    local _, root = Game.char()
    local best, bestV = nil, math.huge
    for _, t in list do
        local v
        if mode == "Nearest" and root then
            v = (t.part.Position - root.Position).Magnitude
        else
            v = screenDist(t.part.Position)
            if v == math.huge and root then
                v = 1e6 + (t.part.Position - root.Position).Magnitude -- off screen: nearest of those last
            end
        end
        if v < bestV then
            best, bestV = t, v
        end
    end
    return best
end
function Targets.gun()
    return Targets.pick(Targets.gunList(), Settings.TargetMode, Settings.TargetName)
end

--// Knife \\--
local Knife = { log = {}, thrown = 0, lastThrow = 0, inputAt = 0, status = "", current = nil, target = nil }
local function torsoOf(c)
    return c and (c:FindFirstChild("Torso") or c:FindFirstChild("UpperTorso") or c:FindFirstChild("HumanoidRootPart"))
end
-- where the blade should go to meet plr's torso: it flies straight at 135 studs/s
function Knife.lead(plr, start)
    local c = plr.Character
    local torso = torsoOf(c)
    local root = c and c:FindFirstChild("HumanoidRootPart")
    if not torso then
        return nil
    end
    local pos = torso.Position
    local vel = root and root.AssemblyLinearVelocity or Vector3.zero
    local h = flat(vel)
    if h.Magnitude > 60 then
        h = h.Unit * 60
    end
    vel = h + V3(0, math.clamp(vel.Y, -40, 40) * 0.5, 0)
    local p = pos
    for _ = 1, 3 do
        local t = (p - start).Magnitude / KNIFE_SPEED
        p = pos + vel * t
    end
    return p
end
-- What the game's blade passes through: its own ignore list (functions.getknifeignore: you, the ignore folder,
-- everything tagged "ignorelist", tools' handles). Glass and invisible walls are in there.
function Knife.ignoreList()
    local L = Game.lib
    local list
    if L and L.functions and L.functions.getknifeignore then
        local ok, r = pcall(L.functions.getknifeignore, true)
        if ok and type(r) == "table" then
            list = table.clone(r)
        end
    end
    list = list or { LocalPlayer.Character, L and L.ignore }
    return list
end
-- can a blade from start reach plr (nothing but them in the way)? Parts you can't see don't count.
function Knife.clear(plr, start, point, ignore)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local list = table.clone(ignore or Knife.ignoreList())
    local dir = point - start
    for _ = 1, 4 do
        params.FilterDescendantsInstances = list
        local hit = Workspace:Raycast(start, dir.Unit * (dir.Magnitude + 2), params)
        if not hit then
            return true
        end
        local inst = hit.Instance
        if inst:IsDescendantOf(plr.Character) then
            return true
        end
        if (inst.Transparency or 0) < 0.9 then
            return false
        end
        list[#list + 1] = inst
    end
    return false
end
function Knife.start()
    local c = LocalPlayer.Character
    local arm = c and (c:FindFirstChild("Right Arm") or c:FindFirstChild("RightHand"))
    local head = c and c:FindFirstChild("Head")
    return (arm and arm.Position) or (head and head.Position)
end
-- Who to throw at: anyone the blade can hurt (the game's checkhit: no ForceField, not "seated"), in range,
-- inside the FOV when aiming by crosshair, with a clear line. loose: if nobody is clear, the best one anyway.
function Knife.pick(start, loose)
    start = start or Knife.start()
    if not start then
        return nil
    end
    local ignore = Knife.ignoreList()
    local best, bestV, any, anyV = nil, math.huge, nil, math.huge
    local why = { range = 0, fov = 0, wall = 0, safe = 0 }
    for _, plr in Players:GetPlayers() do
        if plr ~= LocalPlayer then
            local c, root = Game.char(plr)
            if c then
                if skipped(plr) or c:FindFirstChildOfClass("ForceField") or c:GetAttribute("seated") then
                    why.safe += 1
                else
                    local d = (root.Position - start).Magnitude
                    local sd = screenDist(root.Position)
                    local v = Settings.KnifeMode == "Nearest" and d or sd
                    if d > Settings.KnifeRange then
                        why.range += 1
                    else
                        if v < anyV then
                            any, anyV = plr, v
                        end
                        if Settings.KnifeMode ~= "Nearest" and sd > Settings.KnifeFov then
                            why.fov += 1
                        elseif v < bestV then
                            local p = Knife.lead(plr, start)
                            if p and (Settings.KnifeWalls or Knife.clear(plr, start, p, ignore)) then
                                best, bestV = plr, v
                            else
                                why.wall += 1
                            end
                        end
                    end
                end
            end
        end
    end
    Knife.why = ("%d out of range, %d outside fov, %d behind walls, %d can't be hit"):format(why.range, why.fov, why.wall, why.safe)
    if not best and loose then
        return any
    end
    return best
end
function Knife.note(text)
    table.insert(Knife.log, 1, os.date("%X") .. " " .. text)
    while #Knife.log > 6 do
        table.remove(Knife.log)
    end
end

--// Aim (what the game's scripts read from the mouse) \\--
-- Aim.part / Aim.hit are what mouse.Target / mouse.Hit say to the game's own scripts; nil = the real mouse.
local Aim = { part = nil, hit = nil, force = nil, hooked = false, why = "" }
local Gun = { armed = false, armedAt = 0, potato = false, goose = false, vote = false, status = "Waiting for the gun" }

function Aim.update()
    Aim.part, Aim.hit, Aim.why = nil, nil, ""
    if Aim.force then
        Aim.part, Aim.hit, Aim.why = Aim.force, CFrame.new(Aim.force.Position), "auto"
        return
    end
    local wantGun = Settings.SilentGun and (Gun.armed or Gun.potato or Gun.goose or Gun.vote)
    if wantGun then
        local t = Targets.gun()
        if t then
            Aim.part, Aim.hit, Aim.why = t.part, CFrame.new(t.part.Position), t.plr.Name
        end
        return
    end
    if (Settings.SilentKnife or Settings.AutoThrow) and Game.blade(nil, true) then
        local start = Knife.start()
        local plr = start and Knife.pick(start)
        Knife.target = plr
        local p = plr and Knife.lead(plr, start)
        if p then
            Knife.current = p
            if Settings.SilentKnife then
                Aim.part, Aim.hit, Aim.why = torsoOf(plr.Character), CFrame.new(p), plr.Name
            end
        else
            Knife.current = nil
        end
    else
        Knife.target, Knife.current = nil, nil
    end
end

function Aim.hook()
    if Aim.hooked then
        return true
    end
    if typeof(hookmetamethod) ~= "function" then
        return false
    end
    local Mouse = LocalPlayer:GetMouse()
    local cc = typeof(checkcaller) == "function" and checkcaller or function()
        return false
    end
    local wrap = typeof(newcclosure) == "function" and newcclosure or function(f)
        return f
    end
    local old
    old = hookmetamethod(game, "__index", wrap(function(self, key)
        if self == Mouse and Aim.part and not Unloaded and (Aim.force or not cc()) then
            if key == "Target" or key == "target" then
                return Aim.part
            elseif key == "Hit" or key == "hit" then
                return Aim.hit
            end
        end
        return old(self, key)
    end))
    Aim.hooked = true
    return true
end

-- No shake: drops the camera kick and flash the gun and bombs give you (their own writes only).
local Shake = { hooked = false, drop = { guns = true, bomb = true } }
function Shake.hook()
    if Shake.hooked or typeof(hookmetamethod) ~= "function" or typeof(getcallingscript) ~= "function" then
        return
    end
    local cc = typeof(checkcaller) == "function" and checkcaller or function()
        return false
    end
    local wrap = typeof(newcclosure) == "function" and newcclosure or function(f)
        return f
    end
    local Lighting = game:GetService("Lighting")
    local old
    old = hookmetamethod(game, "__newindex", wrap(function(self, key, value)
        if Settings.NoShake and not Unloaded and (key == "FieldOfView" or key == "CFrame" or key == "Brightness" or key == "CameraOffset") then
            local watched = key == "CameraOffset" or self == Workspace.CurrentCamera
                or (key == "Brightness" and typeof(self) == "Instance" and self.Parent == Lighting)
            if watched and not cc() then
                local ok, s = pcall(getcallingscript)
                if ok and s and Shake.drop[s.Name] then
                    return
                end
            end
        end
        return old(self, key, value)
    end))
    Shake.hooked = true
end

--// Gun \\--
-- The guns module's own input handler (its clicked()), found once among UserInputService.InputBegan's.
function Gun.handler()
    if Gun.fn ~= nil then
        return Gun.fn or nil
    end
    Gun.fn = false
    if typeof(getconnections) ~= "function" then
        return nil
    end
    local ok, list = pcall(getconnections, UserInputService.InputBegan)
    if not ok then
        return nil
    end
    for _, c in list do
        local f = c.Function
        if f then
            local okS, src = pcall(debug.info, f, "s")
            if okS and type(src) == "string" and src:find("guns", 1, true) then
                Gun.fn = f
                break
            end
        end
    end
    return Gun.fn or nil
end
local FakeClick = { UserInputType = Enum.UserInputType.MouseButton1, KeyCode = Enum.KeyCode.Unknown,
    UserInputState = Enum.UserInputState.Begin, Position = Vector3.zero }
-- A click through the game's own handler, with the mouse on t. Without it, the same network call it makes.
function Gun.click(t, kind)
    local f = Aim.hooked and Gun.handler()
    if f then
        Aim.force = t.part
        Aim.update()
        local ok = pcall(f, FakeClick, false)
        Aim.force = nil
        if ok then
            return true
        end
    end
    local L = Game.lib
    if kind == "gun" then
        return (pcall(L.network.get, "gun kill", t.plr, t.shield or nil))
    elseif kind == "potato" then
        return (pcall(L.network.send, "toss", t.plr))
    elseif kind == "goose" then
        return (pcall(L.network.send, "goose", t.plr))
    end
end

function Gun.autoShoot()
    if not Settings.AutoShoot then
        return
    end
    task.wait(math.max(Settings.ShootDelay, 0.05))
    local tries = 0
    while alive() and Gun.armed and Settings.AutoShoot and tries < 8 do
        local t = Targets.gun()
        if t then
            Gun.status = "Shooting " .. t.plr.Name
            Gun.click(t, "gun")
            tries += 1
            if Game.mode() ~= "Last Shot" then
                Gun.armed = false
                break
            end
        end
        task.wait(1.2)
    end
end

function Gun.init()
    Net.on("gun give", function()
        Gun.armed, Gun.armedAt = true, os.clock()
        Gun.status = "You have the gun"
        Gun.autoShoot()
    end)
    Net.on("disable point", function()
        Gun.armed = false
        Gun.status = "Waiting for the gun"
    end)
    Net.on("jam", function()
        Gun.status = "The gun jammed"
    end)
    Net.on("givepotato", function()
        Gun.potato = true
        if Settings.AutoPotato then
            task.wait(math.max(Settings.PotatoDelay, 0.05))
            local t = Gun.potato and Targets.gun()
            if t then
                Gun.click(t, "potato")
            end
        end
    end)
    Net.on("takepotato", function()
        Gun.potato = false
    end)
    Net.on("goose", function()
        Gun.goose = true
        if Settings.AutoGoose then
            task.wait(0.25)
            local t = Targets.gun()
            if t then
                Gun.click(t, "goose")
            end
        end
        task.wait(5)
        Gun.goose = false
    end)
    Net.on("nogoose", function()
        Gun.goose = false
    end)
    Net.on("vote", function()
        Gun.vote = true
        -- the game votes for whoever the mouse is on (silent aim); without the hook, the vote call itself
        if Settings.AutoVoteKill and not Aim.hooked then
            task.wait(0.3)
            local t = Targets.gun()
            if t then
                pcall(Game.lib.network.send, "vote", t.plr)
            end
        end
    end)
    Net.on("no vote", function()
        Gun.vote = false
    end)
    -- kill type: the game's own Secret / Public buttons
    Net.on("opendecision", function()
        if not Settings.AutoKillType then
            return
        end
        task.wait(0.4)
        local gui = Game.lib.ScreenGui
        local d = gui and gui:FindFirstChild("decision")
        local b = d and d:FindFirstChild(Settings.KillType:lower())
        if not Game.press(b) then
            pcall(Game.lib.network.send, "kill type", Settings.KillType:lower())
            if d then
                d.Visible = false
            end
        end
    end)
    -- dice: the number the game tells you comes next, else yours, else a random one
    Net.on("dice", function(nextNumber)
        if not Settings.AutoDice then
            return
        end
        task.wait(0.4)
        local gui = Game.lib.ScreenGui
        local d = gui and gui:FindFirstChild("decision2")
        local buttons = {}
        if d then
            for _, b in d:GetChildren() do
                if b:IsA("TextButton") and tonumber(b.Text) then
                    buttons[#buttons + 1] = b
                end
            end
        end
        local want = tonumber(nextNumber) or (Settings.DiceNumber > 0 and Settings.DiceNumber) or nil
        local pick
        for _, b in buttons do
            if want and tonumber(b.Text) == want then
                pick = b
            end
        end
        pick = pick or buttons[math.random(1, math.max(#buttons, 1))]
        if pick and Game.press(pick) then
            return
        end
        local n = want or (pick and tonumber(pick.Text)) or 1
        pcall(Game.lib.network.send, "dice", n)
        if d then
            d.Visible = false
        end
    end)
end

--// Knife hooks \\--
function Knife.init()
    local L = Game.lib
    -- your throw: the blade goes to where the target will be
    local sig = L.signal
    local oldFire = sig.fire
    sig.fire = function(name, ...)
        if alive() and type(name) == "string" and name:lower() == "new knife" then
            local a = ...
            if type(a) == "table" and a.player == LocalPlayer and not a.isReplicated then
                Knife.lastThrow = os.clock()
                Knife.thrown += 1
                local result = "silent aim off"
                if Settings.SilentKnife and typeof(a.start) == "Vector3" then
                    local plr = Knife.target or Knife.pick(a.start, true)
                    local p = plr and Knife.lead(plr, a.start)
                    if p then
                        -- the point the blade's own remote was just told, if it went first; same target either way
                        if Knife.sentAt and os.clock() - Knife.sentAt < 0.35 and Knife.sentTo then
                            p = Knife.sentTo
                        end
                        Knife.orig, Knife.new, Knife.rewriteAt = a.target, p, os.clock()
                        a.target = p
                        result = "-> " .. plr.Name
                    else
                        result = "nobody: " .. tostring(Knife.why)
                    end
                    Knife.status = "Last throw " .. result
                end
                if Settings.LogKnife then
                    Knife.note("signal new knife " .. result)
                end
            end
        end
        return oldFire(name, ...)
    end
    table.insert(Cleanups, function()
        if sig.fire ~= oldFire then
            sig.fire = oldFire
        end
    end)

    -- What the Blade sends the server around a throw: logged, and the aim point it sends moved too
    local net = L.network
    local function swap(name, ...)
        local n = select("#", ...)
        if n == 0 or not alive() or name == "b" then
            return ...
        end
        local now = os.clock()
        local throwing = now - Knife.inputAt < 0.35 or now - (Knife.rewriteAt or 0) < 0.35
        if not throwing or not Game.blade(nil, true) then
            return ...
        end
        local args = table.pack(...)
        if Settings.LogKnife then
            local types = {}
            for i = 1, n do
                types[i] = typeof(args[i])
            end
            Knife.note(tostring(name) .. "(" .. table.concat(types, ", ") .. ")")
        end
        if Settings.SilentKnife and Settings.RewriteSends then
            local to = (Knife.rewriteAt and now - Knife.rewriteAt < 0.35 and Knife.new) or Knife.current
            local start = Knife.start()
            if to and start then
                for i = 1, n do
                    local v = args[i]
                    if typeof(v) == "Vector3" then
                        if (Knife.orig and (v - Knife.orig).Magnitude < 0.05) or (v - start).Magnitude > 6 then
                            args[i] = to
                        end
                    end
                end
            end
        end
        return table.unpack(args, 1, n)
    end
    for _, key in { "send", "sendunreliable", "get" } do
        local old = net[key]
        if type(old) == "function" then
            local mine = function(name, ...)
                return old(name, swap(name, ...))
            end
            net[key] = mine
            table.insert(Cleanups, function()
                if net[key] == mine then
                    net[key] = old
                end
            end)
        end
    end
    connect(UserInputService.InputBegan, function(input)
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
            if Game.blade(nil, true) then
                Knife.inputAt = os.clock()
            end
        end
    end)

    Knife.hookRemotes()

    -- their throws: step out of the line
    Net.on("throw knife", function(a)
        if type(a) ~= "table" or a.player == LocalPlayer or not Settings.KnifeDodge then
            return
        end
        Knife.dodge(a.start, a.target)
    end)
end

-- The Blade talks to the server through its own remote, not the game's network module: every FireServer /
-- InvokeServer on a remote inside your Blade, or on any other remote right as you throw, is logged, and the
-- aim it carries (a far point, or a CFrame from your hand) moved onto the target.
function Knife.rewriteArgs(args, n)
    local to = (Knife.rewriteAt and os.clock() - Knife.rewriteAt < 0.35 and Knife.new) or Knife.current
    local start = Knife.start()
    if not to or not start then
        return false
    end
    local changed = false
    for i = 1, n do
        local v = args[i]
        local t = typeof(v)
        if t == "Vector3" then
            if (Knife.orig and (v - Knife.orig).Magnitude < 0.05) or (v - start).Magnitude > 6 then
                args[i], changed = to, true
            end
        elseif t == "CFrame" then
            if (v.Position - start).Magnitude <= 6 then
                args[i], changed = CFrame.lookAt(v.Position, to), true
            else
                args[i], changed = CFrame.new(to) * v.Rotation, true
            end
        end
    end
    if changed then
        Knife.sentTo, Knife.sentAt = to, os.clock()
    end
    return changed
end
function Knife.hookRemotes()
    if Knife.remoteHooked or typeof(hookmetamethod) ~= "function" or typeof(getnamecallmethod) ~= "function" then
        return
    end
    local cc = typeof(checkcaller) == "function" and checkcaller or function()
        return false
    end
    local wrap = typeof(newcclosure) == "function" and newcclosure or function(f)
        return f
    end
    -- the game's network module's own remotes (already handled by the send wrapper)
    local skip = {}
    local folder = ReplicatedStorage:FindFirstChild("network")
    if folder then
        for _, r in folder:GetChildren() do
            skip[r] = true
        end
    end
    local old
    old = hookmetamethod(game, "__namecall", wrap(function(self, ...)
        if Unloaded or Knife.busy then
            return old(self, ...)
        end
        local m = getnamecallmethod()
        if (m == "FireServer" or m == "InvokeServer") and not skip[self] and not cc() then
            local blade = Knife.equipped
            local now = os.clock()
            local mine = blade and Knife.remotes[self]
            local throwing = blade and (now - Knife.inputAt < 0.35 or now - (Knife.rewriteAt or 0) < 0.35)
            if mine or throwing then
                Knife.busy = true
                local n = select("#", ...)
                local args = table.pack(...)
                local ok, changed = pcall(function()
                    return Settings.SilentKnife and Settings.RewriteSends and Knife.rewriteArgs(args, n)
                end)
                if Settings.LogKnife then
                    pcall(function()
                        local types = {}
                        for i = 1, n do
                            types[i] = typeof(args[i]) == "string" and ('"' .. tostring(args[i]):sub(1, 16) .. '"') or typeof(args[i])
                        end
                        Knife.note(("remote %s:%s(%s)%s"):format(self.Name, m, table.concat(types, ", "), ok and changed and " aimed" or ""))
                    end)
                end
                Knife.busy = false
                return old(self, table.unpack(args, 1, n))
            end
        end
        return old(self, ...)
    end))
    Knife.remoteHooked = true
end
-- the remotes inside your Blade, refreshed when it's equipped
Knife.remotes = {}
function Knife.watch()
    local blade = Game.blade(nil, true)
    if blade == Knife.equipped then
        return
    end
    Knife.equipped = blade
    Knife.remotes = {}
    if blade then
        for _, d in blade:GetDescendants() do
            if d:IsA("RemoteEvent") or d:IsA("RemoteFunction") or d:IsA("UnreliableRemoteEvent") then
                Knife.remotes[d] = true
            end
        end
    end
end

--// Moving (the PlayerModule's move) \\--
local Steer = { dir = nil, untilT = 0, jump = false }
function Steer.hook()
    if Steer.controls then
        return true
    end
    local ps = LocalPlayer:FindFirstChild("PlayerScripts")
    local pm = ps and ps:FindFirstChild("PlayerModule")
    if not pm then
        return false
    end
    local ok, mod = pcall(require, pm)
    local controls = ok and mod and mod.GetControls and mod:GetControls()
    if not controls then
        return false
    end
    Steer.controls = controls
    Steer.orig = controls.moveFunction or function(plr, v, rel)
        plr:Move(v, rel)
    end
    controls.moveFunction = function(plr, v, rel)
        if Steer.dir and alive() then
            return Steer.orig(plr, Steer.dir, false)
        end
        return Steer.orig(plr, v, rel)
    end
    table.insert(Cleanups, function()
        if Steer.controls then
            Steer.controls.moveFunction = Steer.orig
        end
    end)
    return true
end
function Steer.go(dir, seconds, jump)
    dir = flat(dir)
    if dir.Magnitude < 1e-3 then
        return
    end
    Steer.dir = dir.Unit
    Steer.untilT = os.clock() + seconds
    if jump then
        local _, _, hum = Game.char()
        if hum then
            hum.Jump = true
        end
    end
end
function Steer.step()
    if Steer.dir and os.clock() > Steer.untilT then
        Steer.dir = nil
    end
    if Steer.dir and not Steer.controls then
        local _, _, hum = Game.char()
        if hum then
            hum:Move(Steer.dir, false)
        end
    end
end

-- A blade from start toward target: if it passes within DodgeWidth of you, run sideways off its line (and jump).
function Knife.dodge(start, target)
    if typeof(start) ~= "Vector3" or typeof(target) ~= "Vector3" then
        return
    end
    local c, root, hum = Game.char()
    if not c or hum.Sit or c:GetAttribute("seated") then
        return
    end
    local dir = target - start
    if dir.Magnitude < 0.1 then
        return
    end
    dir = dir.Unit
    local p = root.Position
    local s = (p - start):Dot(dir)
    if s < 0 or s > KNIFE_SPEED * 5 then
        return
    end
    local off = p - (start + dir * s)
    if off.Magnitude > Settings.DodgeWidth then
        return
    end
    local side = flat(off)
    if side.Magnitude < 0.2 then
        side = flat(dir):Cross(V3(0, 1, 0))
        if math.random() < 0.5 then
            side = -side
        end
    end
    Steer.go(side, 0.45, Settings.DodgeJump)
    Knife.status = ("Dodged a blade (%.0f studs out)"):format(s)
end

-- Knife Tag: someone holding the blade out and looking at you -> zigzag so their lead misses
local Juke = { side = 1, flipAt = 0 }
function Juke.step()
    if not Settings.Juke or Game.mode() ~= "Knife Tag" or Game.blade(nil, false) then
        return
    end
    local c, root, hum = Game.char()
    if not c or hum.Sit then
        return
    end
    for _, plr in Players:GetPlayers() do
        if plr ~= LocalPlayer and Game.blade(plr, true) then
            local _, r = Game.char(plr)
            if r then
                local to = root.Position - r.Position
                if to.Magnitude < Settings.JukeRange and flat(r.CFrame.LookVector):Dot(flat(to).Unit) > 0.85 then
                    local now = os.clock()
                    if now > Juke.flipAt then
                        Juke.side = -Juke.side
                        Juke.flipAt = now + 0.25 + math.random() * 0.2
                    end
                    local across = flat(to).Unit:Cross(V3(0, 1, 0)) * Juke.side
                    if not Steer.dir or os.clock() > Steer.untilT - 0.05 then
                        Steer.go(across + flat(to).Unit * 0.3, 0.1, false)
                    end
                    return
                end
            end
        end
    end
end

-- Auto throw: blade out, someone clear to hit -> the tool's own Activate (silent aim puts it on them)
function Knife.autoThrow()
    if not Settings.AutoThrow then
        return
    end
    local blade = Game.blade(nil, false)
    if not blade then
        return
    end
    local now = os.clock()
    if now - Knife.lastThrow < Settings.ThrowCooldown or now - (Knife.tryAt or 0) < Settings.ThrowCooldown then
        return
    end
    if blade.Parent ~= LocalPlayer.Character then
        local _, _, hum = Game.char()
        if hum then
            pcall(hum.EquipTool, hum, blade)
        end
        return
    end
    if not Knife.target then
        return
    end
    Knife.tryAt = now
    Knife.inputAt = now
    pcall(blade.Activate, blade)
    -- no throw from Activate: a click where the target is drawn
    task.delay(0.3, function()
        if Knife.lastThrow < now and alive() and Knife.target and typeof(Knife.current) == "Vector3" then
            local vim = game:FindService("VirtualInputManager") or game:GetService("VirtualInputManager")
            local sp = camera():WorldToViewportPoint(Knife.current)
            Knife.inputAt = os.clock()
            pcall(function()
                vim:SendMouseButtonEvent(sp.X, sp.Y, 0, true, game, 0)
                vim:SendMouseButtonEvent(sp.X, sp.Y, 0, false, game, 0)
            end)
        end
    end)
end

--// ESP \\--
local Esp = { tags = {}, highlights = {} }
local EspRoot
do
    local parent = (typeof(gethui) == "function" and gethui()) or game:GetService("CoreGui")
    local ok = pcall(function()
        EspRoot = Instance.new("Folder")
        EspRoot.Name = "bp2_esp"
        EspRoot.Parent = parent
    end)
    if not ok then
        EspRoot = Instance.new("Folder")
        EspRoot.Parent = LocalPlayer:WaitForChild("PlayerGui")
    end
    table.insert(Cleanups, function()
        EspRoot:Destroy()
    end)
end
-- is plr's gun arm pointed at you? (their arm aim replicates to everyone: network "b")
function Esp.aimingAt(plr, myHead)
    local c = plr.Character
    local arm = c and c:FindFirstChild("Right Arm")
    if not arm or not myHead then
        return false
    end
    local dir = -arm.CFrame.UpVector
    local to = myHead.Position - arm.Position
    if to.Magnitude > 200 or to.Magnitude < 1 then
        return false
    end
    return dir:Dot(to.Unit) > 0.985
end
function Esp.tag(plr)
    local e = Esp.tags[plr]
    if e and e.gui.Parent then
        return e
    end
    local gui = Instance.new("BillboardGui")
    gui.Name = plr.Name
    gui.AlwaysOnTop = true
    gui.Size = UDim2.fromOffset(200, 40)
    gui.StudsOffset = V3(0, 3, 0)
    gui.MaxDistance = 600
    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.fromScale(1, 1)
    label.Font = Enum.Font.GothamBold
    label.TextSize = 13
    label.TextStrokeTransparency = 0.4
    label.TextColor3 = Color3.new(1, 1, 1)
    label.RichText = true
    label.Parent = gui
    gui.Parent = EspRoot
    e = { gui = gui, label = label }
    Esp.tags[plr] = e
    return e
end
function Esp.clear(plr)
    local e = Esp.tags[plr]
    if e then
        e.gui:Destroy()
        Esp.tags[plr] = nil
    end
    local h = Esp.highlights[plr]
    if h then
        h:Destroy()
        Esp.highlights[plr] = nil
    end
end
Esp.warned = {}
function Esp.step()
    if not Settings.Esp then
        for plr in Esp.tags do
            Esp.clear(plr)
        end
        return
    end
    local myChar, myRoot = Game.char()
    local myHead = myChar and myChar:FindFirstChild("Head")
    local gunhold = Workspace:FindFirstChild("gunhold")
    local seated = Game.seatedNames()
    for _, plr in Players:GetPlayers() do
        if plr ~= LocalPlayer then
            local c, root = Game.char(plr)
            if not c then
                Esp.clear(plr)
            else
                local e = Esp.tag(plr)
                e.gui.Adornee = c:FindFirstChild("Head") or root
                local bits = { plr.DisplayName }
                local color
                if myRoot then
                    bits[#bits + 1] = ("%dm"):format(math.floor((root.Position - myRoot.Position).Magnitude))
                end
                if gunhold and gunhold:FindFirstChild(plr.Name) then
                    bits[#bits + 1] = '<font color="#ffaa33">GUN</font>'
                    color = Color3.fromRGB(255, 170, 50)
                end
                if Game.blade(plr, false) then
                    bits[#bits + 1] = '<font color="#ff4444">BLADE</font>'
                    color = Color3.fromRGB(255, 60, 60)
                end
                local aiming = (seated[plr.Name] or (gunhold and gunhold:FindFirstChild(plr.Name))) and Esp.aimingAt(plr, myHead)
                if aiming then
                    bits[#bits + 1] = '<font color="#ff2222">AIMING AT YOU</font>'
                    color = Color3.fromRGB(255, 30, 30)
                    if Settings.AimWarn and os.clock() - (Esp.warned[plr] or 0) > 4 then
                        Esp.warned[plr] = os.clock()
                        notify(plr.DisplayName .. " is aiming at you", 2)
                    end
                end
                if skipped(plr) then
                    bits[#bits + 1] = '<font color="#66ff88">safe</font>'
                end
                if Aim.part and Aim.part:IsDescendantOf(c) or (Aim.why == plr.Name) then
                    bits[#bits + 1] = '<font color="#00e1ff">TARGET</font>'
                    color = color or Color3.fromRGB(0, 225, 255)
                end
                e.label.Text = table.concat(bits, "  ")
                local h = Esp.highlights[plr]
                if Settings.EspHighlight and color then
                    if not h or not h.Parent then
                        h = Instance.new("Highlight")
                        h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
                        h.FillTransparency = 0.7
                        h.Parent = EspRoot
                        Esp.highlights[plr] = h
                    end
                    h.Adornee = c
                    h.FillColor = color
                    h.OutlineColor = color
                elseif h then
                    h:Destroy()
                    Esp.highlights[plr] = nil
                end
            end
        end
    end
end
connect(Players.PlayerRemoving, function(plr)
    Esp.clear(plr)
    Friends[plr.UserId] = nil
end)

-- a ring on screen where silent aim is sending it
local AimDot
do
    local ok = pcall(function()
        local sg = Instance.new("ScreenGui")
        sg.Name = "bp2_aim"
        sg.IgnoreGuiInset = true
        sg.ResetOnSpawn = false
        sg.Parent = EspRoot.Parent
        AimDot = Instance.new("Frame")
        AimDot.Size = UDim2.fromOffset(14, 14)
        AimDot.AnchorPoint = Vector2.new(0.5, 0.5)
        AimDot.BackgroundTransparency = 1
        AimDot.Visible = false
        local s = Instance.new("UIStroke")
        s.Color = Color3.fromRGB(0, 225, 255)
        s.Thickness = 2
        s.Parent = AimDot
        local r = Instance.new("UICorner")
        r.CornerRadius = UDim.new(1, 0)
        r.Parent = AimDot
        AimDot.Parent = sg
        table.insert(Cleanups, function()
            sg:Destroy()
        end)
    end)
    if not ok then
        AimDot = nil
    end
end

--// Lobby \\--
local Lobby = { status = "", votedId = nil }
function Lobby.mapVote(data)
    if not Settings.AutoMapVote or type(data) ~= "table" or type(data.votes) ~= "table" or #data.votes == 0 then
        return
    end
    local id = data.mapVoteId or tostring(#data.votes) .. tostring(data.votes[1][1])
    if Lobby.votedId == id then
        return
    end
    local pick, best = nil, -1
    local want = Settings.MapName:lower()
    for _, v in data.votes do
        local name = tostring(v[1])
        if want ~= "" and name:lower():find(want, 1, true) then
            pick = name
            break
        end
        local n = tonumber(v[2]) or 0
        if n > best then
            pick, best = name, n
        end
    end
    if pick then
        Lobby.votedId = id
        pcall(Game.lib.network.send, "map vote", pick)
        Lobby.status = "Voted " .. pick
    end
end
-- playtime rewards: the game's own claim call for every reward whose time has come
function Lobby.playtime()
    local L = Game.lib
    local ok, save = pcall(L.saves.get)
    local pt = ok and save and save.playtimerewards
    local info = L.directory and L.directory.playtime and L.directory.playtime.info
    if not pt or not info then
        return
    end
    for k, v in pairs(info) do
        local idx = tonumber(k)
        if idx and idx > (pt.claimed or 0) and (pt.time or 0) >= (v.time or math.huge) then
            local okC, r = pcall(L.network.get, "playtime", idx)
            if okC and r then
                Lobby.status = "Claimed playtime reward " .. idx
            end
            return
        end
    end
end
function Lobby.setting(name, value)
    local L = Game.lib
    if not L then
        return false
    end
    local s = L and L.gui and L.gui.settings and L.gui.settings[name]
    if s and s.enable then
        return (pcall(s.enable, s, value, true))
    end
    return (pcall(L.network.send, "change setting", name, value))
end
function Lobby.gameSetting(name)
    local L = Game.lib
    local ok, v = pcall(function()
        return L.settingscmds.get(name)
    end)
    return ok and v
end
function Lobby.redeem(code)
    code = tostring(code or ""):gsub("%s", "")
    if code == "" then
        return
    end
    local L = Game.lib
    local ok, r = pcall(L.network.get, "check code", code)
    pcall(L.network.send, "redeem code", code)
    notify(("Code %s: %s"):format(code, ok and tostring(r) or "check failed"), 4)
end

--// Start \\--
local Started = false
local function start()
    local L = Game.get()
    if not L or Started then
        return Started
    end
    Started = true
    local ok, err = pcall(function()
        Gun.init()
        Knife.init()
    end)
    if not ok then
        Net.err = tostring(err)
    end
    pcall(function()
        local c = L.cache.changed({ "mapVoting" }, Lobby.mapVote)
        if c then
            table.insert(Cleanups, function()
                pcall(function()
                    c:Disconnect()
                end)
            end)
        end
        Lobby.mapVote(L.cache.get({ "mapVoting" }))
    end)
    if not Aim.hook() then
        notify("Your executor has no hookmetamethod: silent aim only works through auto shoot / auto throw", 6)
    end
    Shake.hook()
    Steer.hook()
    return true
end

-- anti-afk
connect(LocalPlayer.Idled, function()
    if Settings.AntiAfk then
        pcall(function()
            local vu = game:GetService("VirtualUser")
            vu:CaptureController()
            vu:ClickButton2(Vector2.new())
        end)
    end
end)
connect(LocalPlayer.CharacterAdded, function()
    Gun.armed, Gun.potato, Gun.goose, Gun.vote = false, false, false, false
    Steer.dir = nil
end)

-- every frame: aim first (before the game's scripts read the mouse), then moves
RunService:BindToRenderStep("__bp2", Enum.RenderPriority.Input.Value, function()
    if not alive() or not Started then
        return
    end
    local ok, err = pcall(function()
        if Gun.armed and os.clock() - Gun.armedAt > 40 then
            Gun.armed = false
        end
        Knife.watch()
        Aim.update()
        Juke.step()
        Knife.autoThrow()
        Steer.step()
        if AimDot then
            local show = Settings.ShowAim and Aim.hit ~= nil
            if show then
                local sp, on = camera():WorldToViewportPoint(Aim.hit.Position)
                show = on
                AimDot.Position = UDim2.fromOffset(sp.X, sp.Y)
            end
            AimDot.Visible = show
        end
    end)
    if not ok then
        Aim.err = tostring(err)
        Aim.part, Aim.force = nil, nil
    end
end)
table.insert(Cleanups, function()
    pcall(RunService.UnbindFromRenderStep, RunService, "__bp2")
end)

task.spawn(function()
    local espAt, ptAt = 0, 0
    while alive() do
        if not Started then
            start()
        else
            local now = os.clock()
            if now - espAt > 0.15 then
                espAt = now
                pcall(Esp.step)
            end
            if Settings.AutoPlaytime and now - ptAt > 5 then
                ptAt = now
                pcall(Lobby.playtime)
            end
        end
        task.wait(0.05)
    end
end)

--// Menu \\--
local Window = Library:CreateWindow({
    Title = "dookie hub",
    Subtitle = "Breaking Point 2",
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
    local Tab = Window:AddTab("Gun", "crosshair")
    local G = Tab:AddSection({ Title = "Gun", Description = "Through the game's own click, so the arm, recoil and kill all play", Side = "Left" })
    toggle(G, "SilentGun", "Silent aim", "Wherever you click, the game's gun (and potato, goose, vote) goes to your target")
    toggle(G, "AutoShoot", "Auto shoot", "Shoots your target as soon as the server gives you the gun")
    slider(G, "ShootDelay", "Shoot after", 0, 4, 1, " s", "Wait this long after getting the gun (looks more human)")
    status(G, function()
        local h = Aim.hooked and "" or "\nSilent aim needs hookmetamethod (auto shoot still works)"
        return Gun.status .. (Aim.why ~= "" and ("\nAiming at: " .. Aim.why) or "") .. h
            .. (Net.err and ("\nError: " .. Net.err:sub(1, 100)) or "") .. (Aim.err and ("\nAim error: " .. Aim.err:sub(1, 100)) or "")
    end)

    local T = Tab:AddSection({ Title = "Target", Description = "Who the gun, potato, goose and vote go to", Side = "Right" })
    dropdown(T, "TargetMode", "Pick", { "Crosshair", "Nearest", "Random", "Player" },
        "Crosshair: closest to your mouse / middle of the screen. Player: the name below")
    T:AddInput("TargetName", { Text = "Player", Placeholder = "name or display name", Default = "", Finished = true, Callback = function(v)
        Settings.TargetName = tostring(v or "")
    end })
    toggle(T, "SkipFriends", "Never your friends", "Friends are never targeted")
    T:AddDropdown("Whitelist", { Text = "Never these players", Values = {}, Default = {}, Players = true, ExcludeLocalPlayer = true, Multi = true,
        Callback = function(v)
            local set = {}
            if type(v) == "table" then
                for k, on in v do
                    if type(k) == "string" and on then
                        set[k] = true
                    elseif type(on) == "string" then
                        set[on] = true
                    end
                end
            end
            Settings.Whitelist = set
        end })

    local R = Tab:AddSection({ Title = "Rounds", Side = "Left" })
    toggle(R, "AutoPotato", "Auto toss potato", "Tosses the hot potato to your target")
    slider(R, "PotatoDelay", "Toss after", 0, 3, 2, " s")
    toggle(R, "AutoGoose", "Auto goose", "Picks your target when you get the goose")
    toggle(R, "AutoVoteKill", "Auto vote", "Votes your target in vote rounds (silent aim already does this when it's on)")
    toggle(R, "AutoKillType", "Auto kill type", "Presses Secret or Public for you")
    dropdown(R, "KillType", "Kill type", { "Secret", "Public" })
    toggle(R, "AutoDice", "Auto dice", "Picks the number the game says comes next, else yours below")
    slider(R, "DiceNumber", "Dice number", 0, 6, 0, "", "0: random")
end
do
    local Tab = Window:AddTab("Knife", "sword")
    local K = Tab:AddSection({ Title = "Blade", Description = "Leads the blade (135 studs/s) onto where they'll be", Side = "Left" })
    toggle(K, "SilentKnife", "Silent aim", "Every throw goes to your target, wherever you aim")
    dropdown(K, "KnifeMode", "Pick", { "Crosshair", "Nearest" }, "Crosshair: closest to your aim, inside the FOV")
    slider(K, "KnifeFov", "FOV", 50, 1000, 0, " px")
    slider(K, "KnifeRange", "Range", 20, 300, 0, " studs")
    toggle(K, "KnifeWalls", "Through walls", "Also picks people behind something (the blade still stops on walls)")
    toggle(K, "AutoThrow", "Auto throw", "Equips the blade and throws when someone is clear to hit")
    slider(K, "ThrowCooldown", "Throw every", 0.3, 3, 1, " s")
    status(K, function()
        local t = Knife.target and ("Target: " .. Knife.target.Name) or ("No target" .. (Knife.why and (" (" .. Knife.why .. ")") or ""))
        return t .. (Knife.status ~= "" and ("\n" .. Knife.status) or "") .. ("\nYour throws seen: %d"):format(Knife.thrown)
    end)
    local D = Tab:AddSection({ Title = "Dodging", Side = "Right" })
    toggle(D, "KnifeDodge", "Dodge blades", "When a blade is thrown on a line through you, runs off it")
    toggle(D, "DodgeJump", "Jump too", "Jumps while dodging (lifts your torso over low throws)")
    slider(D, "DodgeWidth", "Dodge when within", 1.5, 8, 1, " studs", "How close to the blade's line counts")
    toggle(D, "Juke", "Juke (Knife Tag)", "Zigzags while the blade holder looks at you, so their lead misses")
    slider(D, "JukeRange", "Juke range", 15, 150, 0, " studs")
    local A = Tab:AddSection({ Title = "Advanced", Side = "Right" })
    toggle(A, "RewriteSends", "Also move what the blade sends", "Moves the aim point the Blade sends the server around a throw")
    toggle(A, "LogKnife", "Log blade calls", "Lists what the Blade sends when you throw (for fixing aim)")
    status(A, function()
        return #Knife.log > 0 and table.concat(Knife.log, "\n") or "Nothing logged"
    end)
end
do
    local Tab = Window:AddTab("View", "eye")
    local E = Tab:AddSection({ Title = "ESP", Side = "Left" })
    toggle(E, "Esp", "Players", "Name, distance, GUN, BLADE, who's aiming at you, your target")
    toggle(E, "EspHighlight", "Highlight", "Gun holders orange, the blade red, your target blue")
    toggle(E, "AimWarn", "Warn when aimed at", "A notification when someone points the gun at you")
    toggle(E, "ShowAim", "Show silent aim point", "A ring where your shot or blade is going")
    toggle(E, "NoShake", "No camera shake", "Drops the gun's and bombs' camera kick and flash", function(v)
        if v then
            Shake.hook()
        end
    end)
    local P = Tab:AddSection({ Title = "Game settings", Description = "The game's own settings", Side = "Right" })
    for _, name in { "Hide Effects NEW", "Optimize2", "Hide Chat", "Kill SFX" } do
        local text = name == "Optimize2" and "Optimize" or (name:gsub(" NEW", ""))
        local default = name == "Kill SFX"
        if Started then
            default = Lobby.gameSetting(name) == true
        end
        P:AddToggle("gs_" .. name, { Text = text, Default = default, Callback = function(v)
            -- only when it differs from the game's own value (the toggle's first callback is just its default)
            if Started and Lobby.gameSetting(name) ~= v then
                Lobby.setting(name, v)
            end
        end })
    end
end
do
    local Tab = Window:AddTab("Lobby", "gift")
    local L = Tab:AddSection({ Title = "Farm", Side = "Left" })
    toggle(L, "AutoPlaytime", "Claim playtime rewards", "Claims each playtime reward as soon as its time is up")
    toggle(L, "AntiAfk", "Anti AFK", "Stops the idle kick")
    toggle(L, "AutoMapVote", "Auto map vote", "Votes the map below, or the one winning")
    L:AddInput("MapName", { Text = "Map", Placeholder = "empty: the one winning", Default = "", Finished = true, Callback = function(v)
        Settings.MapName = tostring(v or "")
        Lobby.votedId = nil
    end })
    L:AddButton({ Text = "Turn on the game's Autoclaim", Callback = function()
        Lobby.setting("Autoclaim", true)
    end })
    L:AddButton({ Text = "Claim weekly group gift", Callback = function()
        pcall(Game.lib.network.send, "group weekly gift")
    end })
    status(L, function()
        return Lobby.status ~= "" and Lobby.status or "Playtime rewards are checked every 5 s"
    end)
    local C = Tab:AddSection({ Title = "Codes", Side = "Right" })
    C:AddInput("Code", { Text = "Redeem code", Placeholder = "code", Default = "", Finished = true, Callback = function(v)
        if Started then
            task.spawn(Lobby.redeem, v)
        end
    end })
    C:AddButton({ Text = "Unload", Confirm = true, Callback = function()
        if Genv.__BP2Unload then
            Genv.__BP2Unload()
        end
    end })
end
Window:AddSettingsTab({ Title = "Settings", Icon = "settings" })

--// Unload \\--
local function cleanup()
    if Unloaded then
        return
    end
    Unloaded = true
    Steer.dir = nil
    Aim.part, Aim.force = nil, nil
    for _, c in Connections do
        pcall(c.Disconnect, c)
    end
    for i = #Cleanups, 1, -1 do
        pcall(Cleanups[i])
    end
end
Library:OnUnload(cleanup)
Genv.__BP2Unload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Ready. Gun tab: silent aim and auto shoot. Knife tab: silent aim, auto throw and dodging.", 5)
