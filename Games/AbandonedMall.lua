--// ABANDONED MALL (survival) ---------------------------------------------------------------------
-- Game 10775216853. Built on Ui3.
--
-- How the game works (from its own client code):
--   Input      player_handler.tap(key) fires a virtual key press through the game's own input path.
--   Lockpick   Remotes.Lockpick "start" opens a needle-and-zone minigame (3 pins). Pressing E with the needle
--              inside the zone sets a pin; the client then sends Action("pickresult", true).
--   Actions    Everything you do is Remotes.Action:FireServer(id, ...): ("pickup", part), ("shoot", nil, look),
--              ("throw", nil, look) ... The server checks reach (Config.REACH = 9).
--   Creature   workspace.Creatures: models with State (roam/search/sniff/stalk/lurk/ambush/chase/dazed),
--              TargetId (a UserId), Stunned, Blind.
--   Items      workspace.Items: models with ItemId; ItemService.get(id).category (food, drink, medical...).
--   Stats      Attributes on you: Hunger, Thirst, Fatigue, Warmth, Sickness, Stamina. ReplicatedStorage has
--              Hour and Power.
--   Stamina    Simulated on your client every frame; it stays at 100 while FreeSprintUntil is in the future.
--   Speed      The game sets your WalkSpeed every RenderStepped.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer
local V3 = Vector3.new

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__MallUnload then
    pcall(Genv.__MallUnload)
end
Genv.__MallRun = (Genv.__MallRun or 0) + 1
local RUN = Genv.__MallRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__MallRun == RUN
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
    -- survive
    AutoLockpick = true, LockpickMode = "Perfect",
    CreatureEsp = true, CreatureWarn = true, NoiseWarn = true, ShowStats = true,
    HideEsp = true, GeneratorEsp = false,
    -- items
    ItemEsp = true, EspFood = true, EspDrink = true, EspMedical = true, EspKeys = true, EspEscape = true,
    EspWeapons = true, EspCash = true, EspOther = false, EspMaxDistance = 250,
    AutoPickup = false, PickFood = true, PickDrink = true, PickMedical = true, PickKeys = true, PickEscape = true,
    PickWeapons = true, PickCash = true, PickOther = false,
    -- fight
    SilentAim = false, Aimbot = false, AimbotHold = true, AimSmooth = 0.3, AimFov = 220, ShowFov = true, VisibleOnly = true,
    -- move
    InfiniteStamina = false, SpeedBoost = 1, Fly = false, FlySpeed = 30, Noclip = false, StepDistance = 8,
    -- world
    Fullbright = false, NoDread = false, NoChill = false,
    AntiAfk = true,
}

local Connections, Cleanups = {}, {}
local function connect(signal, fn)
    local c = signal:Connect(fn)
    Connections[#Connections + 1] = c
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "MALL", Description = text, Time = seconds or 3 })
end

--// Game \\--
local Game = { status = "Loading the game's modules" }
local function findPH()
    local mod = ReplicatedStorage:FindFirstChild("player_handler")
    if mod then
        local ok, t = pcall(require, mod)
        if ok and type(t) == "table" and t.tap then
            return t
        end
    end
    -- the game's own copy, if the require above gave a fresh one or failed
    if typeof(getgc) == "function" then
        for _, v in getgc(true) do
            if type(v) == "table" and rawget(v, "tap") and rawget(v, "Data") and rawget(v, "Remotes") then
                return v
            end
        end
    end
    return nil
end
local function reqService(name)
    local s = ReplicatedStorage:FindFirstChild("Services")
    local m = s and s:FindFirstChild(name)
    if not m then
        return nil
    end
    local ok, t = pcall(require, m)
    return ok and t or nil
end
function Game.load()
    if Game.loaded then
        return true
    end
    Game.PH = Game.PH or findPH()
    Game.Items = Game.Items or reqService("ItemService")
    Game.Config = Game.Config or reqService("GameConfig")
    local R = ReplicatedStorage:FindFirstChild("Remotes")
    Game.Action = Game.Action or (R and R:FindFirstChild("Action"))
    local missing = {}
    for _, k in { "PH", "Items", "Config", "Action" } do
        if not Game[k] then
            missing[#missing + 1] = k
        end
    end
    Game.loaded = #missing == 0
    Game.status = Game.loaded and "Hooked into the game" or ("Missing: " .. table.concat(missing, ", "))
    return Game.loaded
end
function Game.char()
    local c = LocalPlayer.Character
    local hum = c and c:FindFirstChildOfClass("Humanoid")
    local root = c and c:FindFirstChild("HumanoidRootPart")
    if hum and root and hum.Health > 0 then
        return c, root, hum
    end
    return nil
end
function Game.data()
    return Game.PH and Game.PH.Data or {}
end

--// Creature \\--
local Creature = {}
local STATE_TEXT = {
    roam = "wandering", search = "searching", sniff = "sniffing", stalk = "STALKING", lurk = "lurking",
    ambush = "AMBUSH", chase = "CHASING", dazed = "dazed",
}
function Creature.list()
    local f = Workspace:FindFirstChild("Creatures")
    local out = {}
    if f then
        for _, m in f:GetChildren() do
            local r = m:IsA("Model") and (m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart)
            if r then
                out[#out + 1] = m
            end
        end
    end
    return out
end
function Creature.root(m)
    return m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart
end
function Creature.aimPart(m)
    return m:FindFirstChild("Head") or Creature.root(m)
end
function Creature.hunting(m)
    local s = m:GetAttribute("State")
    return (s == "chase" or s == "stalk" or s == "ambush") and m:GetAttribute("TargetId") == LocalPlayer.UserId
end
function Creature.describe(m)
    local s = m:GetAttribute("State")
    local t = STATE_TEXT[s] or tostring(s or "?")
    if m:GetAttribute("Stunned") then
        t = "stunned"
    elseif m:GetAttribute("Blind") then
        t = t .. ", blind"
    end
    local tid = m:GetAttribute("TargetId")
    if tid then
        local p = Players:GetPlayerByUserId(tid)
        t = t .. (tid == LocalPlayer.UserId and " YOU" or (p and (" " .. p.DisplayName) or ""))
    end
    return t
end

--// Aim \\--
local Aim = { part = nil, status = "Idle" }
local function visible(from, part)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = { LocalPlayer.Character, Workspace.CurrentCamera }
    local hit = Workspace:Raycast(from, part.Position - from, params)
    return not hit or hit.Instance:IsDescendantOf(part.Parent)
end
function Aim.pick()
    local cam = Workspace.CurrentCamera
    local center = cam.ViewportSize / 2
    local best, bestD = nil, Settings.AimFov
    for _, m in Creature.list() do
        local part = Creature.aimPart(m)
        local s, on = cam:WorldToViewportPoint(part.Position)
        if on and s.Z > 0 then
            local d = (Vector2.new(s.X, s.Y) - center).Magnitude
            if d < bestD and (not Settings.VisibleOnly or visible(cam.CFrame.Position, part)) then
                best, bestD = part, d
            end
        end
    end
    Aim.part = best
    Aim.status = best and ("Creature, %d px from center"):format(bestD) or "No creature in the circle"
    return best
end

-- Silent aim: your "shoot" and "throw" carry the direction you look; this points it at the creature.
local Hooks = {}
function Hooks.install()
    if Hooks.done or not Game.Action or typeof(hookmetamethod) ~= "function" then
        return
    end
    local action = Game.Action
    local old
    local function handler(self, ...)
        if self == action and alive() and Settings.SilentAim and getnamecallmethod() == "FireServer" and not checkcaller() then
            local a = table.pack(...)
            if (a[1] == "shoot" or a[1] == "throw") and typeof(a[3]) == "Vector3" then
                local part = Aim.pick()
                if part then
                    a[3] = (part.Position - Workspace.CurrentCamera.CFrame.Position).Unit
                    return old(self, table.unpack(a, 1, a.n))
                end
            end
        end
        return old(self, ...)
    end
    old = hookmetamethod(game, "__namecall", typeof(newcclosure) == "function" and newcclosure(handler) or handler)
    Hooks.done = true
    Cleanups[#Cleanups + 1] = function()
        pcall(hookmetamethod, game, "__namecall", old)
    end
end

--// Lockpick \\--
-- Plays the game's own minigame: presses E (through the game's input) when the needle is in the zone.
local Lockpick = { lastTap = 0, status = "Waiting for a lock" }
function Lockpick.step()
    local PH = Game.PH
    if not (Settings.AutoLockpick and PH and PH.Data and PH.Data.picking) then
        if Lockpick.status ~= "Waiting for a lock" and not (PH and PH.Data and PH.Data.picking) then
            Lockpick.status = "Waiting for a lock"
        end
        return
    end
    local gui = LocalPlayer:FindFirstChild("PlayerGui")
    gui = gui and gui:FindFirstChild("lockpick")
    local track = gui and gui:FindFirstChild("Panel") and gui.Panel:FindFirstChild("Track")
    local zone, needle = track and track:FindFirstChild("Zone"), track and track:FindFirstChild("Needle")
    if not (zone and needle) then
        return
    end
    local n = needle.Position.X.Scale
    if Settings.LockpickMode == "Fast" then
        zone.Position = UDim2.fromScale(n, zone.Position.Y.Scale)
    end
    local z, half = zone.Position.X.Scale, zone.Size.X.Scale / 2
    if math.abs(n - z) <= half * 0.6 and os.clock() - Lockpick.lastTap > 0.08 then
        Lockpick.lastTap = os.clock()
        PH.tap(Enum.KeyCode.E)
        Lockpick.status = "Picking..."
    end
end

--// Items \\--
local Items = { cache = {}, cacheAt = -math.huge, tried = {}, status = "Idle" }
local ESCAPE_PARTS = {}
local KEY_IDS = {}
function Items.setup()
    if Items.ready or not (Game.Config and Game.Items) then
        return
    end
    for _, group in { Game.Config.ESCAPE, Game.Config.TRUCK } do
        if type(group) == "table" and type(group.parts) == "table" then
            for _, id in group.parts do
                ESCAPE_PARTS[id] = true
            end
        end
    end
    for _, id in Game.Items.KEYS or {} do
        KEY_IDS[id] = true
    end
    Items.ready = true
end
-- food / drink / medical / keys / escape / weapons / cash / other
function Items.group(id)
    if not id then
        return "other"
    end
    if KEY_IDS[id] or id:find("^key_") then
        return "keys"
    end
    if ESCAPE_PARTS[id] or id:find("^truck_") or id == "gas_can" then
        return "escape"
    end
    local ok, def = pcall(Game.Items.get, id)
    local cat = ok and def and def.category
    if cat == "food" or cat == "drink" or cat == "medical" or cat == "cash" then
        return cat
    elseif cat == "weapon" or cat == "ammo" or cat == "throwable" then
        return "weapons"
    end
    return "other"
end
function Items.name(m, id)
    local ok, def = pcall(Game.Items.get, id)
    return (ok and def and def.name) or (id or m.Name):gsub("_", " ")
end
function Items.list()
    if os.clock() - Items.cacheAt < 0.5 then
        return Items.cache
    end
    local out = {}
    local f = Workspace:FindFirstChild("Items")
    if f then
        for _, m in f:GetChildren() do
            local id = m:GetAttribute("ItemId")
            if id then
                local ok, pivot = pcall(m.GetPivot, m)
                if ok then
                    out[#out + 1] = { model = m, id = id, group = Items.group(id), pos = pivot.Position }
                end
            end
        end
    end
    Items.cache, Items.cacheAt = out, os.clock()
    return out
end
local PICK_KEY = { food = "PickFood", drink = "PickDrink", medical = "PickMedical", keys = "PickKeys", escape = "PickEscape",
    weapons = "PickWeapons", cash = "PickCash", other = "PickOther" }
local ESP_KEY = { food = "EspFood", drink = "EspDrink", medical = "EspMedical", keys = "EspKeys", escape = "EspEscape",
    weapons = "EspWeapons", cash = "EspCash", other = "EspOther" }
function Items.step()
    if not Settings.AutoPickup or not Game.Action then
        return
    end
    local c, root = Game.char()
    if not c or Game.data().picking or Game.data().sleeping then
        return
    end
    local camPos = Workspace.CurrentCamera.CFrame.Position
    local now, sent = os.clock(), 0
    for _, it in Items.list() do
        local m = it.model
        if m.Parent and Settings[PICK_KEY[it.group]] and (now - (Items.tried[m] or -math.huge)) > 1.5 then
            local pos = m:GetPivot().Position
            if (pos - root.Position).Magnitude <= 7.5 and (pos - camPos).Magnitude <= 8.5 then
                local part = m.PrimaryPart or m:FindFirstChildWhichIsA("BasePart", true)
                if part then
                    Items.tried[m] = now
                    Game.Action:FireServer("pickup", part)
                    Items.status = "Picked up " .. Items.name(m, it.id)
                    sent += 1
                    if sent >= 2 then
                        return
                    end
                end
            end
        end
    end
end

--// Move \\--
local Move = { noclipped = {}, setSpeed = nil, status = "On foot", log = {} }
local function mlog(text)
    table.insert(Move.log, 1, ("[%s] %s"):format(os.date("%H:%M:%S"), text))
    while #Move.log > 10 do
        table.remove(Move.log)
    end
end
local function moveInput()
    local cam = Workspace.CurrentCamera
    local dir = Vector3.zero
    if UserInputService:IsKeyDown(Enum.KeyCode.W) then
        dir += cam.CFrame.LookVector
    end
    if UserInputService:IsKeyDown(Enum.KeyCode.S) then
        dir -= cam.CFrame.LookVector
    end
    if UserInputService:IsKeyDown(Enum.KeyCode.D) then
        dir += cam.CFrame.RightVector
    end
    if UserInputService:IsKeyDown(Enum.KeyCode.A) then
        dir -= cam.CFrame.RightVector
    end
    local _, _, hum = Game.char()
    if dir.Magnitude < 0.01 and hum and hum.MoveDirection.Magnitude > 0.05 then
        dir = hum.MoveDirection
    end
    local up = 0
    if UserInputService:IsKeyDown(Enum.KeyCode.Space) then
        up += 1
    end
    if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.Q) then
        up -= 1
    end
    return dir.Magnitude > 0.01 and dir.Unit or Vector3.zero, up
end
local function setNoclip(model, on)
    for _, p in model:GetDescendants() do
        if p:IsA("BasePart") then
            if on and p.CanCollide then
                Move.noclipped[p] = true
                p.CanCollide = false
            end
        end
    end
end
local function restoreNoclip()
    for p in Move.noclipped do
        if p.Parent then
            p.CanCollide = true
        end
    end
    Move.noclipped = {}
end
Cleanups[#Cleanups + 1] = restoreNoclip

-- Stamina: the game keeps it at 100 while FreeSprintUntil (on you) is in the future. Set only on your side.
local Stamina = { saved = nil, applied = false }
function Stamina.step()
    if Settings.InfiniteStamina then
        local want = Workspace:GetServerTimeNow() + 3600
        local cur = LocalPlayer:GetAttribute("FreeSprintUntil") or 0
        if not Stamina.applied then
            Stamina.saved, Stamina.applied = cur, true
        end
        if cur < want - 1800 then
            LocalPlayer:SetAttribute("FreeSprintUntil", want)
        end
    elseif Stamina.applied then
        Stamina.applied = false
        LocalPlayer:SetAttribute("FreeSprintUntil", Stamina.saved ~= 0 and Stamina.saved or nil)
    end
end
Cleanups[#Cleanups + 1] = function()
    Settings.InfiniteStamina = false
    Stamina.step()
end

-- Runs after the game's RenderStepped has set WalkSpeed for this frame.
function Move.stepped()
    local c, root, hum = Game.char()
    if not c then
        return
    end
    if Settings.SpeedBoost ~= 1 and hum.WalkSpeed > 0 and hum.WalkSpeed ~= Move.setSpeed then
        Move.setSpeed = hum.WalkSpeed * Settings.SpeedBoost
        hum.WalkSpeed = Move.setSpeed
    end
    if Settings.Noclip then
        setNoclip(c, true)
    elseif next(Move.noclipped) then
        restoreNoclip()
    end
end
function Move.heartbeat(dt)
    local c, root = Game.char()
    if not c then
        return
    end
    if Settings.Fly then
        local dir, up = moveInput()
        root.AssemblyLinearVelocity = dir * Settings.FlySpeed + V3(0, up * Settings.FlySpeed, 0)
    end
    -- put-back watch
    local pos, vel = root.Position, root.AssemblyLinearVelocity
    if Move.last then
        local expected = Move.last.pos + Move.last.vel * dt
        local off = (pos - expected).Magnitude
        if off > 6 + Move.last.vel.Magnitude * dt and not Move.justMoved then
            mlog(("Put back %.0f studs (moving %.0f studs/s)"):format(off, Move.last.vel.Magnitude))
        end
    end
    Move.justMoved = false
    Move.last = { pos = pos, vel = vel }
    Move.status = ("%s, %.0f studs/s, walk speed %.1f"):format(Settings.Fly and "Flying" or "On foot", vel.Magnitude, c:FindFirstChildOfClass("Humanoid").WalkSpeed)
end
function Move.teleport(cf, why)
    local c, root = Game.char()
    if not c then
        return
    end
    c:PivotTo(cf)
    Move.justMoved = true
    Move.last = nil
    mlog(why .. ", watch for a put-back")
end

--// Places \\--
local function nearestTagged(tag)
    local _, root = Game.char()
    if not root then
        return nil
    end
    local best, bestD
    for _, m in CollectionService:GetTagged(tag) do
        if m:IsDescendantOf(Workspace) then
            local ok, p = pcall(m.GetPivot, m)
            if ok then
                local d = (p.Position - root.Position).Magnitude
                if not bestD or d < bestD then
                    best, bestD = m, d
                end
            end
        end
    end
    return best, bestD
end

--// Stats \\--
local Stats = {}
function Stats.text()
    local a = function(k)
        local v = LocalPlayer:GetAttribute(k)
        return type(v) == "number" and math.floor(v + 0.5) or "?"
    end
    local hour = ReplicatedStorage:GetAttribute("Hour")
    local clock = "?"
    if type(hour) == "number" then
        local h = math.floor(hour) % 24
        clock = ("%02d:%02d"):format(h, math.floor((hour % 1) * 60))
    end
    local cfg = Game.Config or {}
    local night = ""
    if type(hour) == "number" and cfg.DUSK_HOUR and cfg.DAWN_HOUR then
        local h = hour % 24
        if h >= cfg.DUSK_HOUR or h < cfg.DAWN_HOUR then
            night = " NIGHT"
        else
            local left = (cfg.DUSK_HOUR - h) * (cfg.SECONDS_PER_HOUR or 40)
            night = (" (night in %d:%02d)"):format(left // 60, math.floor(left % 60))
        end
    end
    local power = ReplicatedStorage:GetAttribute("Power") == false and "  POWER OUT" or ""
    return ("%s%s%s\nHunger %s  Thirst %s  Fatigue %s  Warmth %s  Sickness %s  Stamina %s"):format(
        clock, night, power, a("Hunger"), a("Thirst"), a("Fatigue"), a("Warmth"), a("Sickness"), a("Stamina"))
end

-- How far the noise you make right now carries (the game's own formula).
function Stats.noise()
    local c, root = Game.char()
    if not c or not (Game.Config and Game.Config.moveNoise) then
        return 0
    end
    local v = root.AssemblyLinearVelocity
    local speed = V3(v.X, 0, v.Z).Magnitude
    local ok, r = pcall(Game.Config.moveNoise, speed, Game.data().crouching == true)
    return ok and type(r) == "number" and r or 0
end

--// World \\--
local World = { saved = nil }
function World.step()
    local on = Settings.Fullbright or Settings.NoDread or Settings.NoChill
    if on and not World.saved then
        World.saved = { Ambient = Lighting.Ambient, OutdoorAmbient = Lighting.OutdoorAmbient, Brightness = Lighting.Brightness,
            FogEnd = Lighting.FogEnd, GlobalShadows = Lighting.GlobalShadows, Exposure = Lighting.ExposureCompensation, fx = {} }
    end
    if Settings.Fullbright then
        Lighting.Ambient, Lighting.OutdoorAmbient = Color3.new(0.7, 0.7, 0.7), Color3.new(0.7, 0.7, 0.7)
        Lighting.Brightness, Lighting.GlobalShadows, Lighting.FogEnd = 2, false, 1e6
        for _, a in Lighting:GetChildren() do
            if a:IsA("Atmosphere") then
                World.saved.fx[a] = World.saved.fx[a] or { Density = a.Density }
                a.Density = 0
            end
        end
    end
    local dread = Lighting:FindFirstChild("Dread")
    if dread and Settings.NoDread and dread.Enabled ~= nil then
        World.saved.fx[dread] = World.saved.fx[dread] or { Enabled = dread.Enabled }
        dread.Enabled = false
    end
    local pg = LocalPlayer:FindFirstChild("PlayerGui")
    local chill = pg and pg:FindFirstChild("chill")
    if chill and Settings.NoChill then
        World.saved.fx[chill] = World.saved.fx[chill] or { Enabled = chill.Enabled }
        chill.Enabled = false
    end
    if not on and World.saved then
        World.restore()
    end
end
function World.restore()
    local s = World.saved
    if not s then
        return
    end
    World.saved = nil
    Lighting.Ambient, Lighting.OutdoorAmbient, Lighting.Brightness = s.Ambient, s.OutdoorAmbient, s.Brightness
    Lighting.FogEnd, Lighting.GlobalShadows, Lighting.ExposureCompensation = s.FogEnd, s.GlobalShadows, s.Exposure
    for inst, props in s.fx do
        if inst.Parent then
            for k, v in props do
                inst[k] = v
            end
        end
    end
end
Cleanups[#Cleanups + 1] = World.restore

--// Draw \\--
local Draw = { ok = typeof(Drawing) == "table" }
local Pools = {}
local function take(class)
    if not Draw.ok then
        return nil
    end
    local p = Pools[class]
    if not p then
        p = { list = {}, used = 0 }
        Pools[class] = p
    end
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
            o.Center, o.Outline, o.Size = true, true, 14
        elseif class == "Circle" then
            o.Filled, o.NumSides, o.Thickness = false, 48, 1
        end
        p.list[p.used] = o
    end
    o.Visible = true
    return o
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
local function label(pos, text, color, size)
    local cam = Workspace.CurrentCamera
    local s, on = cam:WorldToViewportPoint(pos)
    if not on or s.Z <= 0 then
        return
    end
    local t = take("Text")
    if t then
        t.Position, t.Text, t.Color, t.Size = Vector2.new(s.X, s.Y), text, color, size or 14
    end
end
local COL = {
    food = Color3.fromRGB(240, 200, 110), drink = Color3.fromRGB(110, 190, 255), medical = Color3.fromRGB(120, 255, 140),
    keys = Color3.fromRGB(255, 225, 60), escape = Color3.fromRGB(255, 120, 230), weapons = Color3.fromRGB(255, 150, 80),
    cash = Color3.fromRGB(150, 255, 110), other = Color3.fromRGB(200, 200, 200),
    creature = Color3.fromRGB(255, 60, 50), calm = Color3.fromRGB(255, 170, 90), hide = Color3.fromRGB(150, 220, 255),
    gen = Color3.fromRGB(230, 230, 120), white = Color3.new(1, 1, 1),
}
local Banner, StatLine
function Draw.frame()
    for _, p in Pools do
        p.used = 0
    end
    local cam = Workspace.CurrentCamera
    local _, root = Game.char()
    local here = root and root.Position or cam.CFrame.Position
    if Settings.ItemEsp then
        for _, it in Items.list() do
            if Settings[ESP_KEY[it.group]] and it.model.Parent then
                local d = (it.pos - here).Magnitude
                if d <= Settings.EspMaxDistance then
                    label(it.pos + V3(0, 1, 0), ("%s  %dm"):format(Items.name(it.model, it.id), math.floor(d)), COL[it.group],
                        (it.group == "keys" or it.group == "escape") and 15 or 13)
                end
            end
        end
    end
    local warn = {}
    local noise = Stats.noise()
    for _, m in Creature.list() do
        local pos = Creature.root(m).Position
        local d = (pos - here).Magnitude
        local hunting = Creature.hunting(m)
        if Settings.CreatureEsp then
            label(pos + V3(0, 5, 0), ("CREATURE  %s  %dm"):format(Creature.describe(m), math.floor(d)), hunting and COL.creature or COL.calm, 16)
        end
        if Settings.CreatureWarn then
            if hunting then
                warn[#warn + 1] = ("IT'S AFTER YOU (%dm)"):format(math.floor(d))
            elseif d < 60 then
                warn[#warn + 1] = ("Creature close: %dm, %s"):format(math.floor(d), Creature.describe(m))
            end
        end
        if Settings.NoiseWarn and noise > 0 and d <= noise then
            warn[#warn + 1] = ("TOO LOUD: it can hear you (%dm, your noise reaches %dm)"):format(math.floor(d), math.floor(noise))
        end
    end
    if Settings.HideEsp then
        local m, d = nearestTagged("HideSpot")
        if m then
            label(m:GetPivot().Position + V3(0, 3, 0), ("Hide  %dm"):format(math.floor(d)), COL.hide, 14)
        end
    end
    if Settings.GeneratorEsp then
        for _, g in CollectionService:GetTagged("Generator") do
            if g:IsDescendantOf(Workspace) then
                local pos = g:GetPivot().Position
                local d = (pos - here).Magnitude
                if d <= Settings.EspMaxDistance then
                    label(pos + V3(0, 3, 0), ("Generator %s  fuel %s  %dm"):format(g:GetAttribute("On") and "ON" or "off",
                        tostring(math.floor(g:GetAttribute("Fuel") or 0)), math.floor(d)), COL.gen, 13)
                end
            end
        end
    end
    if (Settings.SilentAim or Settings.Aimbot) and Settings.ShowFov then
        local circ = take("Circle")
        if circ then
            circ.Position, circ.Radius, circ.Color, circ.Transparency = cam.ViewportSize / 2, Settings.AimFov, COL.white, 0.5
        end
    end
    for _, p in Pools do
        for i = p.used + 1, #p.list do
            p.list[i].Visible = false
        end
    end
    if Banner then
        Banner.Visible = #warn > 0
        Banner.Text = table.concat(warn, "   |   ")
        Banner.Position = Vector2.new(cam.ViewportSize.X / 2, 70)
    end
    if StatLine then
        StatLine.Visible = Settings.ShowStats
        if Settings.ShowStats then
            StatLine.Text = Stats.text() .. (noise > 0 and ("\nNoise reaches %d studs"):format(math.floor(noise)) or "")
            StatLine.Position = Vector2.new(cam.ViewportSize.X / 2, cam.ViewportSize.Y - 110)
        end
    end
end
if Draw.ok then
    local ok1, b = pcall(Drawing.new, "Text")
    local ok2, s = pcall(Drawing.new, "Text")
    if ok1 and ok2 then
        Banner, StatLine = b, s
        Banner.Center, Banner.Outline, Banner.Size, Banner.Color, Banner.Visible = true, true, 18, COL.creature, false
        StatLine.Center, StatLine.Outline, StatLine.Size, StatLine.Color, StatLine.Visible = true, true, 14, COL.white, false
        Cleanups[#Cleanups + 1] = function()
            pcall(function()
                Banner:Remove()
                StatLine:Remove()
            end)
        end
    end
end

--// Aimbot (camera) \\--
local function aimbot(dt)
    if not Settings.Aimbot then
        return
    end
    if Settings.AimbotHold and not UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) then
        return
    end
    local part = Aim.pick()
    if part then
        local cam = Workspace.CurrentCamera
        local goal = CFrame.lookAt(cam.CFrame.Position, part.Position)
        local k = 1 - (1 - math.clamp(Settings.AimSmooth, 0.01, 1)) ^ (dt * 60)
        cam.CFrame = cam.CFrame:Lerp(goal, k)
    end
end

--// Frame \\--
local Frame = { err = nil }
local function step(name, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        Frame.err = name .. ": " .. tostring(err)
    end
end
connect(RunService.RenderStepped, function(dt)
    if not alive() then
        return
    end
    step("lockpick", Lockpick.step)
    step("aimbot", aimbot, dt)
end)
connect(RunService.Stepped, function()
    if alive() then
        step("move", Move.stepped)
    end
end)
connect(RunService.Heartbeat, function(dt)
    if not alive() then
        return
    end
    Game.load()
    Items.setup()
    Hooks.install()
    step("items", Items.step)
    step("stamina", Stamina.step)
    step("fly", Move.heartbeat, dt)
    step("world", World.step)
    step("draw", Draw.frame)
end)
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
    Title = "ABANDONED MALL",
    Footer = "dookie hub · Ui3",
    Icon = "skull",
    Size = IsTouch and UDim2.fromOffset(520, 340) or UDim2.fromOffset(620, 480),
    ConfigFolder = "Ui3/AbandonedMall",
})
local function toggle(box, key, text, tip)
    return box:AddToggle(key, { Text = text, Default = Settings[key], Tooltip = tip, Callback = function(v)
        Settings[key] = v
    end })
end
local function slider(box, key, text, min, max, rounding, suffix, tip)
    return box:AddSlider(key, { Text = text, Default = Settings[key], Min = min, Max = max, Rounding = rounding, Suffix = suffix, Tooltip = tip, Callback = function(v)
        Settings[key] = v
    end })
end
local function dropdown(box, key, text, values, tip)
    return box:AddDropdown(key, { Text = text, Values = values, Default = Settings[key], Tooltip = tip, Callback = function(v)
        Settings[key] = v
    end })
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
local function button(box, text, fn, tip)
    box:AddButton({ Text = text, Func = function()
        local ok, err = pcall(fn)
        if not ok then
            notify(tostring(err), 4)
        end
    end, Tooltip = tip })
end

do
    local Tab = Window:AddTab("Survive", "heart-pulse", "Creature, locks, stats")
    local C = Tab:AddLeftGroupbox("Creature", "skull")
    toggle(C, "CreatureEsp", "Creature ESP", "Where it is, what it's doing and who it's after")
    toggle(C, "CreatureWarn", "Warn when it's after you or close")
    toggle(C, "NoiseWarn", "Warn when it can hear you", "Uses the game's own footstep noise range")
    toggle(C, "HideEsp", "Nearest hiding spot")
    toggle(C, "GeneratorEsp", "Generators (on/off, fuel)")
    local L = Tab:AddRightGroupbox("Locks", "key-round")
    toggle(L, "AutoLockpick", "Auto lockpick", "Plays the lock minigame for you with the game's own E press")
    dropdown(L, "LockpickMode", "Mode", { "Perfect", "Fast" }, "Perfect: waits for the needle. Fast: moves the zone onto the needle")
    status(L, function()
        return Lockpick.status
    end)
    local S = Tab:AddRightGroupbox("Stats", "activity")
    toggle(S, "ShowStats", "Show stats on screen")
    status(S, Stats.text)
end

do
    local Tab = Window:AddTab("Items", "package", "ESP and pickup")
    local E = Tab:AddLeftGroupbox("Item ESP", "eye")
    toggle(E, "ItemEsp", "Item ESP")
    for _, g in { { "EspKeys", "Keys" }, { "EspEscape", "Escape parts (truck, radio, gas)" }, { "EspFood", "Food" }, { "EspDrink", "Drinks" },
        { "EspMedical", "Medical" }, { "EspWeapons", "Weapons and ammo" }, { "EspCash", "Cash" }, { "EspOther", "Everything else" } } do
        toggle(E, g[1], g[2])
    end
    slider(E, "EspMaxDistance", "Max distance", 30, 1000, 0, " studs")
    local P = Tab:AddRightGroupbox("Auto pick up", "hand")
    toggle(P, "AutoPickup", "Auto pick up", "Picks up items you walk past, inside the game's own reach")
    for _, g in { { "PickKeys", "Keys" }, { "PickEscape", "Escape parts" }, { "PickFood", "Food" }, { "PickDrink", "Drinks" },
        { "PickMedical", "Medical" }, { "PickWeapons", "Weapons and ammo" }, { "PickCash", "Cash" }, { "PickOther", "Everything else" } } do
        toggle(P, g[1], g[2])
    end
    status(P, function()
        return Items.status
    end)
end

do
    local Tab = Window:AddTab("Fight", "crosshair", "Guns and throws")
    local G = Tab:AddLeftGroupbox("Aim", "target")
    toggle(G, "SilentAim", "Silent aim", "Your shots and throws go toward the creature in the circle")
    toggle(G, "Aimbot", "Aimbot (camera)")
    toggle(G, "AimbotHold", "Only while right mouse is held")
    slider(G, "AimSmooth", "Aimbot speed", 0.02, 1, 2, "")
    local O = Tab:AddRightGroupbox("Target", "circle")
    slider(O, "AimFov", "Circle size", 30, 600, 0, " px")
    toggle(O, "ShowFov", "Show the circle")
    toggle(O, "VisibleOnly", "Only when visible")
    status(O, function()
        return Aim.status
    end)
end

do
    local Tab = Window:AddTab("Move", "footprints", "Stamina, speed and tests")
    local M = Tab:AddLeftGroupbox("Movement", "user")
    toggle(M, "InfiniteStamina", "Infinite stamina", "Uses the game's own free-sprint timer, set on your side only")
    slider(M, "SpeedBoost", "Speed x", 1, 2, 2, "", "Multiplies the speed the game gives you. Small values are safer")
    toggle(M, "Fly", "Fly (test)", "WASD + Space / Ctrl (or Q)")
    slider(M, "FlySpeed", "Fly speed", 5, 100, 0, " studs/s")
    toggle(M, "Noclip", "Noclip (test)")
    local T = Tab:AddRightGroupbox("Teleport tests", "flask-conical")
    slider(T, "StepDistance", "Step distance", 2, 60, 0, " studs")
    button(T, "Step forward", function()
        local _, root = Game.char()
        if not root then
            return
        end
        local cam = Workspace.CurrentCamera
        local f = V3(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
        f = f.Magnitude > 0.01 and f.Unit or V3(0, 0, -1)
        Move.teleport(LocalPlayer.Character:GetPivot() + f * Settings.StepDistance, ("Stepped %d studs"):format(Settings.StepDistance))
    end)
    button(T, "Go to nearest hiding spot", function()
        local m, d = nearestTagged("HideSpot")
        if not m then
            notify("No hiding spot found", 3)
            return
        end
        Move.teleport(m:GetPivot() + m:GetPivot().LookVector * 3, ("Moved %d studs to a hiding spot"):format(math.floor(d)))
    end, "Puts you in front of it; press E to hide")
    status(T, function()
        return Move.status
    end)
    status(T, function()
        return #Move.log > 0 and table.concat(Move.log, "\n") or "No put-backs yet"
    end)
    button(T, "Copy results", function()
        local text = Move.status .. "\n" .. table.concat(Move.log, "\n")
        if typeof(setclipboard) == "function" then
            setclipboard(text)
            notify("Copied", 2)
        end
    end)
end

do
    local Tab = Window:AddTab("More", "settings", "World and script")
    local W = Tab:AddLeftGroupbox("Screen (yours only)", "sun")
    toggle(W, "Fullbright", "Fullbright")
    toggle(W, "NoDread", "No dread effect")
    toggle(W, "NoChill", "No frost on screen")
    local S = Tab:AddRightGroupbox("Script", "settings")
    toggle(S, "AntiAfk", "Anti-AFK")
    status(S, function()
        return Game.status .. (Frame.err and ("\nLast error: " .. Frame.err:sub(1, 120)) or "")
    end)
    S:AddButton({ Text = "Unload", Func = function()
        if Genv.__MallUnload then
            Genv.__MallUnload()
        end
    end })
end

--// Unload \\--
local function cleanup()
    if Unloaded then
        return
    end
    for i = #Cleanups, 1, -1 do
        pcall(Cleanups[i])
    end
    Unloaded = true
    for _, c in Connections do
        pcall(c.Disconnect, c)
    end
end
Library:OnUnload(cleanup)
Genv.__MallUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Ready. Survive tab: creature ESP and auto lockpick are on.", 5)
