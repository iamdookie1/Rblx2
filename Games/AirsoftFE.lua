--// AIRSOFT FE --------------------------------------------------------------------------------------------------
-- Airsoft FE by Jetshark Studios (place 6792057800, game 2577700536). Built on Vanta (Ui3 repo).
--
-- How the game works (from its own client, PlayerScripts.ClientInput and ReplicatedStorage.ProjectileSystem):
--   Shooting  ClientInput builds a shot table {Config, WeaponName, Player, Character, Origin, CastRayDirection,
--             Aiming, FireCount, ...} and calls ProjectileSystem:RunProjectile(shot). That turns CastRayDirection
--             into Directions (a fixed upward tilt of 0.025 rad, 0.015 for snipers, plus random spread up to
--             Config.BulletMaxSpread degrees), sends them (ProjectileEvent) and flies a real bullet: 440 studs/s,
--             gravity (0, -70, 0). When it touches a HeadHitBox / BodyHitBox / LegsHitBox your client asks the
--             server ProjectileFunction(shot, model, part, pos). Every gun does 100000 damage: one hit, one tag.
--   Silent    RunProjectile is a field of the module table, so the shot's CastRayDirection is pointed at where
--   aim       the target will be (lead + drop) before the game's own code runs. Everything else is the game's.
--   Input     ClientInput's HandleActions("FIRE", Begin / Cancel, input) is the same call the fire button makes;
--             t11 (FIRE/AIM/SPRINT...) holds what is pressed. The game even has its own mobile auto fire.
--   Guns      Each gun's Config is a plain table (spread, recoil, sway, FireType, FireRate, UnlimitedReserve...).
--   Server    Every player carries KM_MAX_PLAYER_SPEED = 30, so speed stays at or under 30.
--   Menu      MenuCheckFunction("ChallengesFrame", info) claims a daily, ("RewardsFrame", "Get"/"Select") spins,
--             TeamFunction switches team, EndEvent votes, TagFunction(part) tags event pumpkins/gifts.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__AFUnload then
    pcall(Genv.__AFUnload)
end
Genv.__AFRun = (Genv.__AFRun or 0) + 1
local RUN = Genv.__AFRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__AFRun == RUN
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
    -- silent aim
    SilentAim = true, SilentFov = 200, SilentChance = 100, AimPart = "Body", WallCheck = true, Predict = true,
    ShowFov = true, TargetNPCs = true, SkipFriends = false,
    -- aim assist (pulls your camera a little, slows your aim on a target)
    AimAssist = true, AssistWhen = "Shooting or aiming", AssistStrength = 0.4, AssistFov = 120, AssistFriction = 0.5,
    -- aimbot (locks your camera)
    Aimbot = false, AimbotWhen = "Aiming", AimbotFov = 160, AimbotSmooth = 0.3,
    -- shooting for you
    AutoShoot = false, TriggerBot = false, TriggerFov = 30, ShootDelay = 0.05, GameAutoFire = false,
    -- gun
    NoSpread = true, NoRecoil = true, NoSway = true, FullAuto = false, FireRateMult = 1, InfiniteAmmo = false,
    ReloadMult = 1, AimSpeedMult = 1, BulletSpeedMult = 1,
    -- moving (the server's cap is 30)
    WalkBoost = false, WalkSpeed = 22, SprintSpeed = 28, NoSprintCooldown = true, FastCrouch = false,
    -- view
    Esp = true, EspHighlight = true, EspTracers = false, EspTeam = false, EspMax = 1500, AimWarn = true,
    FovChanger = false, FieldOfView = 90, GameTracers = false,
    -- farm
    AutoDeploy = false, DeployDelay = 1.5, AutoVote = false, VoteMap = "", AutoDaily = true, AutoSpin = true,
    CollectEvent = false, AntiAfk = true,
}

local Connections, Cleanups = {}, {}
local function connect(signal, fn)
    local c = signal:Connect(fn)
    Connections[#Connections + 1] = c
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "Airsoft FE", Content = text, Duration = seconds or 3 })
end
local V3 = Vector3.new
local function camera()
    return Workspace.CurrentCamera
end

--// Game \\--
local Comm = ReplicatedStorage:WaitForChild("Communication", 30)
local Remotes = {}
for _, n in { "MenuCheckFunction", "TeamFunction", "TagFunction", "EndEvent", "ToggleFunction" } do
    Remotes[n] = Comm and Comm:FindFirstChild(n)
end

local Game = {
    configs = {}, orig = {}, keys = nil, handle = nil, proj = nil, settings = nil, camInput = nil,
    scanned = 0, status = "Looking for the game's scripts...",
}
local function fnName(f)
    local ok, n = pcall(debug.info, f, "n")
    return ok and n or nil
end
local function fnSource(f)
    local ok, s = pcall(debug.info, f, "s")
    return ok and tostring(s) or ""
end
local function isConfig(t)
    return rawget(t, "BulletVelocity") ~= nil and rawget(t, "MagAmmo") ~= nil and rawget(t, "FireRate") ~= nil
end
-- one pass over the game's memory: the input table, HandleActions, the modules, every gun's Config
function Game.scan()
    Game.scanned += 1
    if typeof(getgc) ~= "function" then
        Game.status = "No getgc: silent aim and fire control need it"
        return
    end
    local ok, list = pcall(getgc, true)
    if not ok or type(list) ~= "table" then
        return
    end
    for _, v in list do
        local tv = type(v)
        if tv == "table" then
            if isConfig(v) then
                Game.configs[v] = true
            elseif not Game.keys and type(rawget(v, "FIRE")) == "table" and type(rawget(v, "AIM")) == "table" and type(rawget(v, "SPRINT")) == "table" then
                Game.keys = v
            elseif not Game.proj and type(rawget(v, "RunProjectile")) == "function" and type(rawget(v, "RunExplosion")) == "function" then
                Game.proj = v
            elseif not Game.settings and type(rawget(v, "DefaultSettings")) == "table" and rawget(v, "FieldOfView") ~= nil then
                Game.settings = v
            elseif not Game.camInput and type(rawget(v, "getRotation")) == "function" and type(rawget(v, "getZoomDelta")) == "function" then
                Game.camInput = v
            end
        elseif tv == "function" and not Game.handle then
            if fnName(v) == "HandleActions" and fnSource(v):find("ClientInput") then
                Game.handle = v
            end
        end
    end
    -- the configs are also ModuleScripts next to the viewmodels
    for _, m in camera():GetChildren() do
        local cfg = m:FindFirstChild("Config")
        if cfg and cfg:IsA("ModuleScript") then
            local okR, t = pcall(require, cfg)
            if okR and type(t) == "table" and isConfig(t) then
                Game.configs[t] = true
            end
        end
    end
    if not Game.proj then
        local okR, t = pcall(require, ReplicatedStorage:FindFirstChild("ProjectileSystem"))
        if okR and type(t) == "table" and type(rawget(t, "RunProjectile")) == "function" then
            Game.proj = t
        end
    end
    local n = 0
    for _ in Game.configs do
        n += 1
    end
    Game.status = ("Guns: %d   Silent aim: %s   Fire control: %s   Aim assist: %s"):format(n,
        Game.proj and "ready" or "not found", Game.handle and "ready" or "not found", Game.camInput and "full" or "pull only")
end

function Game.char(plr)
    local c = (plr or LocalPlayer).Character
    local hum = c and c:FindFirstChildWhichIsA("Humanoid")
    local root = c and (c:FindFirstChild("HumanoidRootPart") or c.PrimaryPart)
    if not hum or not root or hum.Health <= 0 then
        return nil
    end
    return c, root, hum
end
function Game.contents()
    local cc = Workspace:FindFirstChild("CURRENT-CONTENTS")
    return cc and cc:FindFirstChildWhichIsA("Folder")
end
function Game.holding(key)
    local k = Game.keys and Game.keys[key]
    return type(k) == "table" and k.Holding == true
end
local GunCache = { at = -1 }
function Game.gun()
    -- the equipped viewmodel's config (the game's own WeaponFunction), looked up 5 times a second
    local now = os.clock()
    if now - GunCache.at < 0.2 then
        return GunCache.cfg, GunCache.name
    end
    GunCache.at = now
    GunCache.cfg, GunCache.name = Game.gunNow()
    return GunCache.cfg, GunCache.name
end
function Game.gunNow()
    local wf = Comm and Comm:FindFirstChild("WeaponFunction")
    if wf then
        local ok, vm = pcall(wf.Invoke, wf)
        if ok and typeof(vm) == "Instance" then
            local cfg = vm:FindFirstChild("Config")
            local okR, t = false, nil
            if cfg then
                okR, t = pcall(require, cfg)
            end
            if okR and type(t) == "table" then
                return t, vm.Name
            end
        end
    end
    return nil
end
local FAKE_TOUCH = { KeyCode = Enum.KeyCode.Break, UserInputType = Enum.UserInputType.Touch, Position = Vector3.zero }
function Game.press(action, down)
    if not Game.handle then
        if action == "FIRE" then
            if down and typeof(mouse1press) == "function" then
                pcall(mouse1press)
            elseif not down and typeof(mouse1release) == "function" then
                pcall(mouse1release)
            end
        end
        return
    end
    pcall(Game.handle, action, down and Enum.UserInputState.Begin or Enum.UserInputState.Cancel, FAKE_TOUCH)
end

--// Friends \\--
local Friends = {}
local function isFriend(plr)
    local f = Friends[plr.UserId]
    if f == nil then
        -- asked once in the background, so the aim loop never waits on it
        Friends[plr.UserId] = false
        task.spawn(function()
            local ok, r = pcall(LocalPlayer.IsFriendsWith, LocalPlayer, plr.UserId)
            Friends[plr.UserId] = ok and r or false
        end)
        return false
    end
    return f
end

--// Targets \\--
local Targets = { npcs = {}, npcAt = 0 }
local function isEnemy(plr)
    if plr == LocalPlayer then
        return false
    end
    if plr.Team and LocalPlayer.Team and not plr.Neutral and plr.Team == LocalPlayer.Team then
        return false
    end
    if Settings.SkipFriends and isFriend(plr) then
        return false
    end
    return true
end
local function partOf(model, which)
    if which == "Head" then
        return model:FindFirstChild("HeadHitBox") or model:FindFirstChild("Head")
    elseif which == "Legs" then
        return model:FindFirstChild("LegsHitBox") or model:FindFirstChild("HumanoidRootPart")
    end
    return model:FindFirstChild("BodyHitBox") or model:FindFirstChild("HumanoidRootPart") or model:FindFirstChild("Torso")
        or model:FindFirstChild("UpperTorso")
end
local RayParams = RaycastParams.new()
RayParams.FilterType = Enum.RaycastFilterType.Exclude
pcall(function()
    RayParams.CollisionGroup = "Players"
end)
-- can a bullet get from `from` to `part`? (the game's bullets skip terrain, the camera and the map's Invis folder)
function Targets.clear(from, part, model)
    local ignore = { camera(), Workspace.Terrain, model }
    local me = LocalPlayer.Character
    if me then
        ignore[#ignore + 1] = me
    end
    local folder = Game.contents()
    local invis = folder and folder:FindFirstChild("Invis")
    if invis then
        ignore[#ignore + 1] = invis
    end
    local weapons = Workspace:FindFirstChild("CharacterWeapons")
    if weapons then
        ignore[#ignore + 1] = weapons
    end
    RayParams.FilterDescendantsInstances = ignore
    local hit = Workspace:Raycast(from, part.Position - from, RayParams)
    return hit == nil
end
function Targets.list()
    local out = {}
    for _, plr in Players:GetPlayers() do
        if isEnemy(plr) then
            local c, root, hum = Game.char(plr)
            if c and not c:FindFirstChildWhichIsA("ForceField") then
                out[#out + 1] = { model = c, root = root, hum = hum, plr = plr }
            end
        end
    end
    if Settings.TargetNPCs then
        if os.clock() - Targets.npcAt > 2 then
            Targets.npcAt = os.clock()
            Targets.npcs = {}
            local folder = Game.contents()
            if folder then
                for _, m in folder:GetChildren() do
                    if m:IsA("Model") and not Players:GetPlayerFromCharacter(m) and m:FindFirstChildWhichIsA("Humanoid") then
                        Targets.npcs[#Targets.npcs + 1] = m
                    end
                end
            end
        end
        for _, m in Targets.npcs do
            local hum = m.Parent and m:FindFirstChildWhichIsA("Humanoid")
            local root = m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart
            if hum and root and hum.Health > 0 and not m:FindFirstChildWhichIsA("ForceField") then
                out[#out + 1] = { model = m, root = root, hum = hum }
            end
        end
    end
    return out
end
local function screenCenter()
    local vp = camera().ViewportSize
    return Vector2.new(vp.X / 2, vp.Y / 2)
end
-- the enemy closest to the middle of the screen, inside `fov` pixels
function Targets.best(fov, needClear)
    local cam = camera()
    local center = screenCenter()
    local camPos = cam.CFrame.Position
    local best, bestD
    for _, t in Targets.list() do
        local part = partOf(t.model, Settings.AimPart) or t.root
        local sp, on = cam:WorldToViewportPoint(part.Position)
        if on and sp.Z > 0 then
            local d = (Vector2.new(sp.X, sp.Y) - center).Magnitude
            if d <= fov and (not bestD or d < bestD) and (not needClear or Targets.clear(camPos, part, t.model)) then
                best, bestD = t, d
                t.part = part
                t.screen = d
            end
        end
    end
    return best
end

--// Aim maths \\--
local Aim = { target = nil, shots = 0, redirected = 0, err = nil }
-- where to aim so a bullet of `speed` (with `gravity`) from `origin` meets the target
function Aim.point(origin, t, speed, gravity)
    local pos = t.part.Position
    if not Settings.Predict then
        return pos
    end
    local vel = t.root.AssemblyLinearVelocity
    vel = V3(vel.X, math.clamp(vel.Y, -40, 40), vel.Z)
    speed = math.max(speed or 440, 1)
    local time = (pos - origin).Magnitude / speed
    for _ = 1, 3 do
        time = ((pos + vel * time) - origin).Magnitude / speed
    end
    local g = gravity or V3(0, -70, 0)
    return pos + vel * time - g * (0.5 * time * time)
end
-- the game tilts every shot up a little (0.025 rad, snipers aiming 0.015, BOW/RPG 0.01, M32 0.075): take it back off
function Aim.tilt(weapon, cfg, aiming)
    if weapon == "BOW" or weapon == "RPG-7" then
        return 0.01
    elseif weapon == "M32" then
        return 0.075
    elseif cfg and cfg.SniperType ~= "None" then
        return 0.015
    end
    return 0.025
end
function Aim.direction(from, to, tilt)
    local look = CFrame.lookAt(from, to)
    return (look * CFrame.Angles(-(tilt or 0), 0, 0)).LookVector
end

--// Silent aim (the shot table, before RunProjectile reads it) \\--
local Silent = { hooked = false, old = nil }
function Silent.redirect(shot)
    if not Settings.SilentAim or type(shot) ~= "table" or shot.Player ~= LocalPlayer or shot.Directions or shot.Grenade then
        return
    end
    Aim.shots += 1
    if Settings.SilentChance < 100 and math.random() * 100 > Settings.SilentChance then
        return
    end
    local t = Aim.target
    if not t or not t.part or not t.part.Parent then
        return
    end
    local origin = shot.Origin
    if typeof(origin) ~= "Vector3" then
        return
    end
    local cfg = shot.Config
    local to = Aim.point(origin, t, cfg and cfg.BulletVelocity, cfg and cfg.BulletGravity)
    local dir = Aim.direction(origin, to, Aim.tilt(shot.WeaponName, cfg, shot.Aiming))
    shot.CastRayDirection = dir * 1000
    Aim.redirected += 1
end
function Silent.hook()
    if Silent.hooked or not Game.proj then
        return
    end
    local old = rawget(Game.proj, "RunProjectile")
    if type(old) ~= "function" then
        return
    end
    Silent.old = old
    Game.proj.RunProjectile = function(self, shot, ...)
        local ok, err = pcall(Silent.redirect, shot)
        if not ok then
            Aim.err = tostring(err)
        end
        return old(self, shot, ...)
    end
    Silent.hooked = true
    table.insert(Cleanups, function()
        if Game.proj and Silent.old then
            Game.proj.RunProjectile = Silent.old
        end
    end)
end

--// Aim assist + aimbot (the camera) \\--
local Assist = { friction = 1, hooked = false, active = false }
local Touches = {}
connect(UserInputService.InputBegan, function(input)
    if input.UserInputType == Enum.UserInputType.Touch then
        Touches[input] = true
    end
end)
connect(UserInputService.InputEnded, function(input)
    Touches[input] = nil
end)
local function whenOk(mode)
    if mode == "Always" then
        return true
    end
    local firing, aiming = Game.holding("FIRE"), Game.holding("AIM")
    if not Game.keys then
        -- no input table: treat a held mouse button / any touch as shooting
        firing = UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) or next(Touches) ~= nil
        aiming = UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
    end
    if mode == "Aiming" then
        return aiming
    elseif mode == "Shooting" then
        return firing
    end
    return firing or aiming
end
function Assist.hookFriction()
    if Assist.hooked or not Game.camInput then
        return
    end
    local ci = Game.camInput
    local old = rawget(ci, "getRotation")
    if type(old) ~= "function" then
        return
    end
    ci.getRotation = function(...)
        local r = old(...)
        if Assist.friction < 1 and typeof(r) == "Vector2" then
            return r * Assist.friction
        end
        return r
    end
    Assist.hooked = true
    table.insert(Cleanups, function()
        if rawget(ci, "getRotation") ~= old then
            ci.getRotation = old
        end
    end)
end
local function turnCamera(t, rate, dt)
    local cam = camera()
    local cf = cam.CFrame
    local cfg = Game.gun()
    local to = Aim.point(cf.Position, t, cfg and cfg.BulletVelocity, Vector3.zero)
    local want = (to - cf.Position).Unit
    local alpha = 1 - (1 - math.clamp(rate, 0, 1)) ^ (dt * 60)
    local look = cf.LookVector:Lerp(want, alpha)
    if look.Magnitude > 0.01 then
        cam.CFrame = CFrame.lookAt(cf.Position, cf.Position + look.Unit)
    end
end
function Assist.step(dt)
    Assist.friction = 1
    Assist.active = false
    if not Game.char() then
        return
    end
    if Settings.Aimbot and whenOk(Settings.AimbotWhen) then
        local t = Targets.best(Settings.AimbotFov, Settings.WallCheck)
        if t then
            Assist.active = true
            turnCamera(t, 1 - Settings.AimbotSmooth * 0.95, dt)
            return
        end
    end
    if Settings.AimAssist and whenOk(Settings.AssistWhen) then
        local t = Targets.best(Settings.AssistFov, true)
        if t then
            Assist.active = true
            -- stronger the closer the target is to the crosshair, like a controller's aim assist
            local near = 1 - math.clamp(t.screen / Settings.AssistFov, 0, 1)
            turnCamera(t, Settings.AssistStrength * 0.12 * (0.35 + near), dt)
            Assist.friction = 1 - Settings.AssistFriction * near
        end
    end
end

--// Shooting for you \\--
local Shoot = { down = false, since = 0, last = 0, status = "" }
function Shoot.release()
    if Shoot.down then
        Shoot.down = false
        Game.press("FIRE", false)
    end
end
function Shoot.step()
    local want = false
    if Game.char() and Aim.target then
        if Settings.AutoShoot and Settings.SilentAim then
            want = true
        elseif Settings.TriggerBot and Aim.target.screen and Aim.target.screen <= Settings.TriggerFov then
            want = true
        end
    end
    local now = os.clock()
    if not want then
        Shoot.firstSeen = nil
        Shoot.release()
        return
    end
    Shoot.firstSeen = Shoot.firstSeen or now
    if now - Shoot.firstSeen < Settings.ShootDelay then
        return
    end
    local cfg = Game.gun()
    local auto = cfg and (cfg.FireType == "Auto" or cfg.FireType == "Auto-Burst")
    if not Shoot.down then
        Shoot.down, Shoot.since = true, now
        Game.press("FIRE", true)
    elseif not auto and now - Shoot.since > 0.06 then
        -- semi guns: let go so the next press fires again (the game keeps the fire rate)
        Shoot.release()
    end
end

--// Gun mods (the gun's own Config table) \\--
local Mods = {}
local MOD_KEYS = {
    "BulletMaxSpread", "CanRecoil", "FireRecoilMin", "FireRecoilMax", "ScopeRecoilX", "ScopeRecoilY", "MaxRotRecoilY",
    "MaxPosRecoilZ", "MaxPosRecoilY", "CanSway", "CanBobble", "ScopeSwayX", "ScopeSwayY", "ScopeSwingX", "ScopeSwingY",
    "FireType", "FireRate", "RapidFireRate", "UnlimitedReserve", "ReloadSpeed", "AimSpeed", "EquipSpeed",
    "BulletVelocity", "SprintWalkSpeed", "DoubleSprintWalkSpeed", "DoubleSprintCooldown", "DoubleSprintLength",
    "CrouchWalkSpeed",
}
function Mods.apply()
    for cfg in Game.configs do
        local o = Game.orig[cfg]
        if not o then
            o = {}
            for _, k in MOD_KEYS do
                o[k] = rawget(cfg, k)
            end
            Game.orig[cfg] = o
        end
        local function set(k, v)
            if o[k] ~= nil and cfg[k] ~= v then
                cfg[k] = v
            end
        end
        local function num(k, f)
            if type(o[k]) == "number" then
                set(k, f(o[k]))
            end
        end
        set("BulletMaxSpread", Settings.NoSpread and 0 or o.BulletMaxSpread)
        set("CanRecoil", (not Settings.NoRecoil) and o.CanRecoil)
        for _, k in { "FireRecoilMin", "FireRecoilMax", "ScopeRecoilX", "ScopeRecoilY", "MaxRotRecoilY", "MaxPosRecoilZ", "MaxPosRecoilY" } do
            set(k, Settings.NoRecoil and 0 or o[k])
        end
        set("CanSway", (not Settings.NoSway) and o.CanSway)
        set("CanBobble", (not Settings.NoSway) and o.CanBobble)
        for _, k in { "ScopeSwayX", "ScopeSwayY", "ScopeSwingX", "ScopeSwingY" } do
            set(k, Settings.NoSway and 0 or o[k])
        end
        set("FireType", (Settings.FullAuto and o.FireType ~= "Auto-Burst") and "Auto" or o.FireType)
        num("FireRate", function(v)
            return v > 0 and v / Settings.FireRateMult or v
        end)
        num("RapidFireRate", function(v)
            return v > 0 and v / Settings.FireRateMult or v
        end)
        set("UnlimitedReserve", Settings.InfiniteAmmo or o.UnlimitedReserve)
        num("ReloadSpeed", function(v)
            return v * Settings.ReloadMult
        end)
        num("AimSpeed", function(v)
            return v * Settings.AimSpeedMult
        end)
        num("EquipSpeed", function(v)
            return v * Settings.AimSpeedMult
        end)
        num("BulletVelocity", function(v)
            return v * Settings.BulletSpeedMult
        end)
        -- moving: never past the server's 30
        num("SprintWalkSpeed", function(v)
            return math.min(math.max(v, Settings.SprintSpeed - 4), 30)
        end)
        num("DoubleSprintWalkSpeed", function(v)
            return math.min(math.max(v, Settings.SprintSpeed), 30)
        end)
        num("DoubleSprintCooldown", function(v)
            return Settings.NoSprintCooldown and 0 or v
        end)
        num("DoubleSprintLength", function(v)
            return Settings.NoSprintCooldown and 9999 or v
        end)
        num("CrouchWalkSpeed", function(v)
            return Settings.FastCrouch and math.max(v, 16) or v
        end)
    end
    local gs = Game.settings
    if gs then
        -- only what you turned on is touched, and put back when you turn it off
        local function force(key, on, value)
            Game.gsOrig = Game.gsOrig or {}
            if on then
                if Game.gsOrig[key] == nil then
                    Game.gsOrig[key] = { v = gs[key] }
                end
                if gs[key] ~= value then
                    gs[key] = value
                end
            elseif Game.gsOrig[key] then
                gs[key] = Game.gsOrig[key].v
                Game.gsOrig[key] = nil
            end
        end
        force("FieldOfView", Settings.FovChanger, Settings.FieldOfView)
        force("Tracers", Settings.GameTracers, true)
        force("AutoFire", Settings.GameAutoFire, true)
    end
end
function Mods.restore()
    for cfg, o in Game.orig do
        for k, v in o do
            cfg[k] = v
        end
    end
end
table.insert(Cleanups, Mods.restore)
table.insert(Cleanups, function()
    if Game.settings and Game.gsOrig then
        for k, o in Game.gsOrig do
            Game.settings[k] = o.v
        end
    end
end)

--// Moving \\--
local function moveStep()
    local _, _, hum = Game.char()
    if hum and Settings.WalkBoost then
        local ws = hum.WalkSpeed
        -- only the plain walk (15/16): sprint, crouch and aim keep the game's own speeds
        if ws >= 14.9 and ws < Settings.WalkSpeed and ws <= 16.1 then
            hum.WalkSpeed = math.min(Settings.WalkSpeed, 30)
        end
    end
end

--// ESP \\--
local Esp = { tags = {}, highlights = {}, lines = {}, weapons = {}, weaponsAt = 0, warned = {} }
local EspRoot
do
    local parent = (typeof(gethui) == "function" and gethui()) or game:GetService("CoreGui")
    local ok = pcall(function()
        EspRoot = Instance.new("Folder")
        EspRoot.Name = "af_esp"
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
local HasDrawing = typeof(Drawing) == "table" and type(Drawing.new) == "function"
function Esp.weaponOf(plr)
    if os.clock() - Esp.weaponsAt > 0.5 then
        Esp.weaponsAt = os.clock()
        Esp.weapons = {}
        local folder = Workspace:FindFirstChild("CharacterWeapons")
        Esp.weaponNames = {}
        if folder then
            for _, m in folder:GetChildren() do
                Esp.weaponNames[#Esp.weaponNames + 1] = m.Name
            end
        end
    end
    local got = Esp.weapons[plr]
    if got == nil then
        -- "<name>_<gun>_" or "<name>_<gun>_1" (dual wield)
        local prefix = plr.Name .. "_"
        got = false
        for _, n in Esp.weaponNames or {} do
            if n:sub(1, #prefix) == prefix then
                got = n:sub(#prefix + 1):gsub("_%d*$", "")
                break
            end
        end
        Esp.weapons[plr] = got
    end
    return got or nil
end
function Esp.clear(key)
    local e = Esp.tags[key]
    if e then
        e.gui:Destroy()
        Esp.tags[key] = nil
    end
    local h = Esp.highlights[key]
    if h then
        h:Destroy()
        Esp.highlights[key] = nil
    end
    local l = Esp.lines[key]
    if l then
        pcall(l.Remove, l)
        Esp.lines[key] = nil
    end
end
table.insert(Cleanups, function()
    for k in Esp.tags do
        Esp.clear(k)
    end
    for k in Esp.lines do
        Esp.clear(k)
    end
end)
function Esp.tag(key)
    local e = Esp.tags[key]
    if e and e.gui.Parent then
        return e
    end
    local gui = Instance.new("BillboardGui")
    gui.AlwaysOnTop = true
    gui.Size = UDim2.fromOffset(220, 36)
    gui.StudsOffset = V3(0, 3, 0)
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
    Esp.tags[key] = e
    return e
end
-- is plr's head pointed at you with nothing in the way?
function Esp.aimingAt(c, myHead)
    local head = c:FindFirstChild("Head")
    if not head or not myHead then
        return false
    end
    local to = myHead.Position - head.Position
    if to.Magnitude > 400 or to.Magnitude < 2 then
        return false
    end
    return head.CFrame.LookVector:Dot(to.Unit) > 0.992
end
function Esp.step()
    if not Settings.Esp then
        for k in Esp.tags do
            Esp.clear(k)
        end
        return
    end
    local myChar, myRoot = Game.char()
    local myHead = myChar and myChar:FindFirstChild("Head")
    local cam = camera()
    local seen = {}
    for _, plr in Players:GetPlayers() do
        if plr ~= LocalPlayer then
            local c, root = Game.char(plr)
            local enemy = isEnemy(plr)
            local dist = (c and myRoot) and (root.Position - myRoot.Position).Magnitude or 0
            if c and (enemy or Settings.EspTeam) and dist <= Settings.EspMax then
                seen[plr] = true
                local e = Esp.tag(plr)
                e.gui.Adornee = c:FindFirstChild("Head") or root
                local bits = { plr.DisplayName }
                if myRoot then
                    bits[#bits + 1] = ("%dm"):format(dist)
                end
                local gun = Esp.weaponOf(plr)
                if gun then
                    bits[#bits + 1] = '<font color="#ffcc55">' .. gun .. "</font>"
                end
                if c:FindFirstChildWhichIsA("ForceField") then
                    bits[#bits + 1] = '<font color="#88ccff">spawn shield</font>'
                end
                local color = enemy and Color3.fromRGB(255, 70, 70) or Color3.fromRGB(70, 150, 255)
                if enemy and Esp.aimingAt(c, myHead) then
                    bits[#bits + 1] = '<font color="#ff2222">AIMING AT YOU</font>'
                    color = Color3.fromRGB(255, 160, 0)
                    if Settings.AimWarn and os.clock() - (Esp.warned[plr] or 0) > 4 then
                        Esp.warned[plr] = os.clock()
                        notify(plr.DisplayName .. " is aiming at you", 2)
                    end
                end
                if Aim.target and Aim.target.model == c then
                    bits[#bits + 1] = '<font color="#00e1ff">TARGET</font>'
                    color = Color3.fromRGB(0, 225, 255)
                end
                e.label.Text = table.concat(bits, "  ")
                local h = Esp.highlights[plr]
                if Settings.EspHighlight then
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
                if Settings.EspTracers and HasDrawing then
                    local l = Esp.lines[plr]
                    if not l then
                        local ok, d = pcall(Drawing.new, "Line")
                        if ok then
                            l = d
                            l.Thickness = 1.5
                            Esp.lines[plr] = l
                        end
                    end
                    if l then
                        local sp, on = cam:WorldToViewportPoint(root.Position)
                        l.Visible = on and sp.Z > 0
                        l.From = Vector2.new(cam.ViewportSize.X / 2, cam.ViewportSize.Y)
                        l.To = Vector2.new(sp.X, sp.Y)
                        l.Color = color
                    end
                elseif Esp.lines[plr] then
                    pcall(Esp.lines[plr].Remove, Esp.lines[plr])
                    Esp.lines[plr] = nil
                end
            end
        end
    end
    for k in Esp.tags do
        if not seen[k] then
            Esp.clear(k)
        end
    end
    for k in Esp.lines do
        if not seen[k] then
            Esp.clear(k)
        end
    end
end
connect(Players.PlayerRemoving, function(plr)
    Esp.clear(plr)
    Friends[plr.UserId] = nil
end)

-- the FOV rings in the middle of the screen
local Rings = {}
do
    pcall(function()
        local sg = Instance.new("ScreenGui")
        sg.Name = "af_fov"
        sg.IgnoreGuiInset = true
        sg.ResetOnSpawn = false
        sg.Parent = EspRoot.Parent
        local function ring(color)
            local f = Instance.new("Frame")
            f.AnchorPoint = Vector2.new(0.5, 0.5)
            f.Position = UDim2.fromScale(0.5, 0.5)
            f.BackgroundTransparency = 1
            f.Visible = false
            local s = Instance.new("UIStroke")
            s.Color = color
            s.Thickness = 1.5
            s.Transparency = 0.3
            s.Parent = f
            local r = Instance.new("UICorner")
            r.CornerRadius = UDim.new(1, 0)
            r.Parent = f
            f.Parent = sg
            return f
        end
        Rings.silent = ring(Color3.fromRGB(0, 225, 255))
        Rings.assist = ring(Color3.fromRGB(120, 255, 140))
        table.insert(Cleanups, function()
            sg:Destroy()
        end)
    end)
end
local function ringsStep()
    if Rings.silent then
        Rings.silent.Visible = Settings.ShowFov and Settings.SilentAim
        Rings.silent.Size = UDim2.fromOffset(Settings.SilentFov * 2, Settings.SilentFov * 2)
    end
    if Rings.assist then
        Rings.assist.Visible = Settings.ShowFov and (Settings.AimAssist or Settings.Aimbot)
        local r = Settings.Aimbot and Settings.AimbotFov or Settings.AssistFov
        Rings.assist.Size = UDim2.fromOffset(r * 2, r * 2)
    end
end

--// Menu and farming (the game's own buttons and calls) \\--
local Farm = { status = "", deployAt = nil, lastDaily = -1e9, lastSpin = -1e9, lastEvent = -1e9, voted = nil }
local function fireButton(button)
    if not button then
        return false
    end
    local fired = false
    for _, sigName in { "MouseButton1Down", "MouseButton1Click", "Activated" } do
        local okS, sig = pcall(function()
            return button[sigName]
        end)
        if okS and sig then
            if typeof(getconnections) == "function" then
                local ok, list = pcall(getconnections, sig)
                if ok and type(list) == "table" then
                    for _, c in list do
                        if c.Function or c.Fire then
                            pcall(function()
                                c:Fire()
                            end)
                            fired = true
                        end
                    end
                end
            elseif typeof(firesignal) == "function" then
                fired = pcall(firesignal, sig) or fired
            end
        end
    end
    return fired
end
local function menuGui()
    local pg = LocalPlayer:FindFirstChild("PlayerGui")
    return pg and pg:FindFirstChild("MenuGui"), pg and pg:FindFirstChild("GameGui")
end
-- waits `Settings.DeployDelay` in one state before pressing that state's button
local function after(key)
    if Farm.waiting ~= key then
        Farm.waiting, Farm.deployAt = key, os.clock() + Settings.DeployDelay
        return false
    end
    if os.clock() >= Farm.deployAt then
        Farm.waiting = nil
        return true
    end
    return false
end
function Farm.deploy()
    local mg, gg = menuGui()
    if not mg then
        return
    end
    -- tagged: the "menu" button on the elimination screen takes you back to the menu
    local elim = gg and gg:FindFirstChild("EliminateFrame")
    local display = elim and elim:FindFirstChild("DisplayFrame")
    local menuButton = display and display:FindFirstChild("MenuButton", true)
    if menuButton and elim.Visible and display.Visible and not Game.char() then
        if after("menu") then
            fireButton(menuButton)
            Farm.status = "Back to the menu"
        end
        return
    end
    local main = mg:FindFirstChild("MainMenuFrame")
    local menuFrame = main and main:FindFirstChild("MenuFrame")
    local deploy = menuFrame and menuFrame:FindFirstChild("DeployButton")
    local title = deploy and deploy:FindFirstChild("Title")
    if main and main.Visible and title and title.Text == "DEPLOY" and not LocalPlayer.Character then
        if after("deploy") then
            fireButton(deploy:FindFirstChild("Button") or deploy)
            Farm.status = "Deployed"
        end
        return
    end
    Farm.waiting = nil
end
function Farm.vote()
    local mg = menuGui()
    local main = mg and mg:FindFirstChild("MainMenuFrame")
    local vf = main and main:FindFirstChild("VoteFrame")
    local list = vf and vf.Visible and vf:FindFirstChild("ContentsFrame")
    if not list then
        Farm.voted = nil
        return
    end
    local options, mine = {}, nil
    for _, b in list:GetChildren() do
        local mapName = b:FindFirstChild("MapName")
        if mapName and b.Name ~= "Vote" and b.Visible then
            options[#options + 1] = b
            local sel = b:FindFirstChild("Selector")
            if sel and sel.Visible then
                mine = b
            end
        end
    end
    if #options == 0 then
        return
    end
    local want
    local pref = Settings.VoteMap:lower()
    if pref ~= "" then
        for _, b in options do
            local text = (b.MapName.Text .. " " .. (b:FindFirstChild("GamemodeName") and b.GamemodeName.Text or "")):lower()
            if text:find(pref, 1, true) then
                want = b
                break
            end
        end
    end
    if not want then
        local best = -1
        for _, b in options do
            local n = tonumber(b:FindFirstChild("Number") and b.Number.Text) or 0
            if n > best then
                best, want = n, b
            end
        end
    end
    if want and want ~= mine and Farm.voted ~= want then
        Farm.voted = want
        fireButton(want)
        Farm.status = "Voted " .. want.MapName.Text
    end
end
function Farm.daily()
    local mg = menuGui()
    local main = mg and mg:FindFirstChild("MainMenuFrame")
    local ch = main and main:FindFirstChild("ChallengesFrame")
    local daily = ch and ch:FindFirstChild("DailyFrame")
    if not daily or not Remotes.MenuCheckFunction then
        return
    end
    for _, f in daily:GetChildren() do
        local st = f:IsA("Frame") and f.Name ~= "Challenge" and f:FindFirstChild("Status")
        if st and tostring(st.Text):match("^CLAIM ") then
            local ok, r = pcall(Remotes.MenuCheckFunction.InvokeServer, Remotes.MenuCheckFunction, "ChallengesFrame", f.Name)
            if ok and r then
                st.Text = "CLAIMED | RESET?"
                Farm.status = "Claimed: " .. f.Name
            end
            task.wait(0.5)
        end
    end
end
function Farm.spin()
    local rf = Remotes.MenuCheckFunction
    if not rf then
        return
    end
    local ok, _, _, spins = pcall(rf.InvokeServer, rf, "RewardsFrame", "Get")
    if ok and type(spins) == "number" and spins > 0 then
        local ok2, won, failed = pcall(rf.InvokeServer, rf, "RewardsFrame", "Select")
        if ok2 and won and not failed then
            Farm.status = "Spun the rewards wheel"
        end
    end
end
function Farm.event()
    local tf = Remotes.TagFunction
    local root = Workspace:FindFirstChild("CURRENT-CONTENTS")
    if not tf or not root or not Game.char() then
        return
    end
    local n = 0
    for _, d in root:GetDescendants() do
        if (d.Name == "TagPumpkin" or d.Name == "TagGift") and d:IsA("BasePart") and not d:GetAttribute("afTagged") then
            local ok, r = pcall(tf.InvokeServer, tf, d)
            if ok and r then
                n += 1
                pcall(d.SetAttribute, d, "afTagged", true)
            end
            task.wait(0.3)
        end
    end
    if n > 0 then
        Farm.status = ("Tagged %d event items"):format(n)
    end
end
local function antiAfk()
    if typeof(getconnections) == "function" then
        local ok, list = pcall(getconnections, LocalPlayer.Idled)
        if ok and type(list) == "table" then
            for _, c in list do
                pcall(function()
                    c:Disable()
                end)
            end
            return
        end
    end
    connect(LocalPlayer.Idled, function()
        if Settings.AntiAfk then
            local vu = game:GetService("VirtualUser")
            pcall(function()
                vu:CaptureController()
                vu:ClickButton2(Vector2.new())
            end)
        end
    end)
end

--// Start \\--
Game.scan()
Silent.hook()
Assist.hookFriction()
if Settings.AntiAfk then
    antiAfk()
end
-- some tables show up only after you deploy the first time: look again a few times
task.spawn(function()
    while alive() and Game.scanned < 4 and not (Game.proj and Game.handle and Game.keys and next(Game.configs)) do
        task.wait(10)
        if not alive() then
            break
        end
        Game.scan()
        Silent.hook()
        Assist.hookFriction()
    end
end)

pcall(function()
    RunService:BindToRenderStep("af_aim", Enum.RenderPriority.Camera.Value + 1, function(dt)
        if not alive() then
            return
        end
        -- the silent aim target for the next shot (the hook reads it)
        if Settings.SilentAim or Settings.TriggerBot or Settings.AutoShoot then
            local fov = Settings.SilentAim and Settings.SilentFov or Settings.TriggerFov
            Aim.target = Game.char() and Targets.best(fov, Settings.WallCheck) or nil
        else
            Aim.target = nil
        end
        local ok, err = pcall(Assist.step, dt)
        if not ok then
            Aim.err = tostring(err)
        end
    end)
end)
table.insert(Cleanups, function()
    pcall(RunService.UnbindFromRenderStep, RunService, "af_aim")
end)
connect(RunService.Heartbeat, function()
    if not alive() then
        return
    end
    pcall(Shoot.step)
    pcall(moveStep)
    ringsStep()
end)
table.insert(Cleanups, Shoot.release)
task.spawn(function()
    while alive() do
        pcall(Esp.step)
        task.wait(0.1)
    end
end)
task.spawn(function()
    while alive() do
        pcall(Mods.apply)
        if Settings.AutoDeploy then
            pcall(Farm.deploy)
        end
        if Settings.AutoVote then
            pcall(Farm.vote)
        end
        task.wait(0.5)
    end
end)
task.spawn(function()
    while alive() do
        local now = os.clock()
        if Settings.AutoDaily and now - Farm.lastDaily > 15 then
            Farm.lastDaily = now
            pcall(Farm.daily)
        end
        if Settings.AutoSpin and now - Farm.lastSpin > 60 then
            Farm.lastSpin = now
            pcall(Farm.spin)
        end
        if Settings.CollectEvent and now - Farm.lastEvent > 8 then
            Farm.lastEvent = now
            pcall(Farm.event)
        end
        task.wait(1)
    end
end)

--// Menu \\--
local Window = Library:CreateWindow({
    Title = "dookie hub",
    Subtitle = "Airsoft FE",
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
-- every slider steps by 0.1 (or finer)
local function slider(box, key, text, min, max, suffix, tip, inc)
    return box:AddSlider(key, { Text = text, Description = tip, Default = Settings[key], Min = min, Max = max,
        Increment = inc or 0.1, Suffix = suffix, Callback = function(v)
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
local WHEN = { "Shooting or aiming", "Shooting", "Aiming", "Always" }

do
    local Tab = Window:AddTab("Aim", "crosshair")
    local S = Tab:AddSection({ Title = "Silent aim", Description = "Every shot flies to your target, with lead and bullet drop", Side = "Left" })
    toggle(S, "SilentAim", "Silent aim", "Your bullets curve onto the enemy nearest your crosshair (inside the FOV)")
    slider(S, "SilentFov", "FOV", 20, 800, " px")
    slider(S, "SilentChance", "Hit chance", 0, 100, "%", "Lower looks more human")
    dropdown(S, "AimPart", "Aim at", { "Body", "Head", "Legs" }, "Every hit tags, so Body is the biggest and safest")
    toggle(S, "WallCheck", "Wall check", "Only targets you can actually hit (bullets stop on walls)")
    toggle(S, "Predict", "Lead moving targets", "Aims where they'll be when the bullet gets there, plus drop")
    toggle(S, "ShowFov", "Show FOV rings", "Blue: silent aim. Green: aim assist / aimbot")
    toggle(S, "TargetNPCs", "Target bots / dummies too")
    toggle(S, "SkipFriends", "Never your friends")
    status(S, function()
        local t = Aim.target
        return Game.status
            .. "\nTarget: " .. (t and (t.plr and t.plr.DisplayName or t.model.Name) or "none")
            .. ("\nShots redirected: %d / %d"):format(Aim.redirected, Aim.shots)
            .. (Aim.err and ("\nError: " .. Aim.err:sub(1, 120)) or "")
    end)

    local A = Tab:AddSection({ Title = "Aim assist", Description = "Like a controller: a gentle pull and slower aim on targets", Side = "Right" })
    toggle(A, "AimAssist", "Aim assist", "Pulls your crosshair toward the nearest enemy and slows it down on them")
    dropdown(A, "AssistWhen", "Works while", WHEN)
    slider(A, "AssistStrength", "Pull strength", 0, 1, "", "0.1 is barely there, 1 is strong")
    slider(A, "AssistFov", "Assist FOV", 20, 500, " px")
    slider(A, "AssistFriction", "Slowdown on target", 0, 0.9, "", "How much your aim slows down over an enemy")

    local B = Tab:AddSection({ Title = "Aimbot", Description = "Locks your camera onto the target", Side = "Right" })
    toggle(B, "Aimbot", "Aimbot", "Turns your camera onto the enemy nearest your crosshair")
    dropdown(B, "AimbotWhen", "Works while", WHEN)
    slider(B, "AimbotFov", "Aimbot FOV", 20, 800, " px")
    slider(B, "AimbotSmooth", "Smoothness", 0, 1, "", "0 snaps, higher is smoother")

    local T = Tab:AddSection({ Title = "Shooting for you", Description = "Through the game's own fire button", Side = "Left" })
    toggle(T, "AutoShoot", "Auto shoot", "Fires whenever silent aim has a target it can hit", function(v)
        if not v then
            Shoot.release()
        end
    end)
    toggle(T, "TriggerBot", "Triggerbot", "Fires when an enemy is right under your crosshair", function(v)
        if not v then
            Shoot.release()
        end
    end)
    slider(T, "TriggerFov", "Triggerbot radius", 5, 150, " px")
    slider(T, "ShootDelay", "Shoot after", 0, 1, " s", "Wait this long after a target shows up")
    toggle(T, "GameAutoFire", "Game's own auto fire", "The game's mobile auto fire setting, forced on")
end
do
    local Tab = Window:AddTab("Gun", "zap")
    local G = Tab:AddSection({ Title = "Gun mods", Description = "Every gun's own Config", Side = "Left" })
    toggle(G, "NoSpread", "No spread", "Bullets go exactly where you aim")
    toggle(G, "NoRecoil", "No recoil", "No kick, also when scoped")
    toggle(G, "NoSway", "No sway / bob", "Steady gun and scope")
    toggle(G, "FullAuto", "Full auto", "Hold to fire on every gun")
    toggle(G, "InfiniteAmmo", "Infinite reserve", "The game's own UnlimitedReserve flag")
    status(G, function()
        local cfg, name = Game.gun()
        if not cfg then
            return "No gun out"
        end
        return ("%s: %s, every %.2fs, spread %.2f, %d studs/s"):format(name, tostring(cfg.FireType), cfg.FireRate or 0,
            cfg.BulletMaxSpread or 0, cfg.BulletVelocity or 0)
    end)
    local F = Tab:AddSection({ Title = "Speeds", Description = "Higher fire rate / bullet speed may be checked by the server", Side = "Right" })
    slider(F, "FireRateMult", "Fire rate", 1, 3, "x")
    slider(F, "ReloadMult", "Reload speed", 1, 3, "x")
    slider(F, "AimSpeedMult", "Aim / equip speed", 1, 3, "x")
    slider(F, "BulletSpeedMult", "Bullet speed", 1, 3, "x", "Faster bullets need less lead")
end
do
    local Tab = Window:AddTab("Player", "user")
    local M = Tab:AddSection({ Title = "Moving", Description = "The server kicks past 30 studs/s, so everything stays under it", Side = "Left" })
    toggle(M, "WalkBoost", "Faster walk", "Your normal walk speed")
    slider(M, "WalkSpeed", "Walk speed", 16, 30, "")
    slider(M, "SprintSpeed", "Sprint speed", 24, 30, "", "Double sprint speed (single sprint is 4 less)")
    toggle(M, "NoSprintCooldown", "Endless double sprint", "No cooldown and no time limit")
    toggle(M, "FastCrouch", "Fast crouch", "Crouch walk at full speed")
    local P = Tab:AddSection({ Title = "Team", Side = "Right" })
    P:AddButton({ Text = "Switch team", Callback = function()
        if Remotes.TeamFunction then
            local ok, r = pcall(Remotes.TeamFunction.InvokeServer, Remotes.TeamFunction)
            notify(ok and r and "Switched team" or "The game said no (teams full or locked)", 3)
        end
    end })
end
do
    local Tab = Window:AddTab("Visuals", "eye")
    local E = Tab:AddSection({ Title = "ESP", Side = "Left" })
    toggle(E, "Esp", "Players", "Name, distance, gun, spawn shield, who's aiming at you")
    toggle(E, "EspHighlight", "Highlight", "Enemies red, teammates blue, aiming at you orange, your target cyan")
    toggle(E, "EspTracers", "Tracers", "Lines from the bottom of the screen" .. (HasDrawing and "" or " (needs Drawing)"))
    toggle(E, "EspTeam", "Show teammates")
    slider(E, "EspMax", "Max distance", 100, 3000, " studs")
    toggle(E, "AimWarn", "Warn when aimed at", "A notification when an enemy looks right at you")
    local C = Tab:AddSection({ Title = "Camera", Description = "The game's own settings", Side = "Right" })
    toggle(C, "FovChanger", "Field of view", "Past the game's own limit")
    slider(C, "FieldOfView", "FOV", 50, 120, "")
    toggle(C, "GameTracers", "Force bullet tracers", "Turns the game's tracers on even if they're off in its settings")
end
do
    local Tab = Window:AddTab("Farm", "gift")
    local L = Tab:AddSection({ Title = "Auto", Side = "Left" })
    toggle(L, "AutoDeploy", "Auto deploy", "Presses Deploy (and Menu after you're tagged) for you")
    slider(L, "DeployDelay", "Deploy after", 0, 10, " s")
    toggle(L, "AutoVote", "Auto vote", "Votes the map / mode below, else the one winning")
    L:AddInput("VoteMap", { Text = "Map or mode", Placeholder = "empty: the one winning", Default = "", Finished = true, Callback = function(v)
        Settings.VoteMap = tostring(v or "")
        Farm.voted = nil
    end })
    toggle(L, "AutoDaily", "Claim daily challenges", "Claims each finished daily for its Credits")
    toggle(L, "AutoSpin", "Spin the rewards wheel", "Spins whenever you have a spin")
    toggle(L, "CollectEvent", "Tag event items", "Tags pumpkins / gifts on the map when there's an event")
    toggle(L, "AntiAfk", "Anti AFK", "Stops the idle kick", function(v)
        if v then
            antiAfk()
        end
    end)
    status(L, function()
        return Farm.status ~= "" and Farm.status or "Waiting"
    end)
    local S = Tab:AddSection({ Title = "Server", Side = "Right" })
    S:AddButton({ Text = "Prestige now", Confirm = true, Callback = function()
        if Remotes.MenuCheckFunction then
            local ok, r = pcall(Remotes.MenuCheckFunction.InvokeServer, Remotes.MenuCheckFunction, "PrestigeFrame")
            notify(ok and r and ("Prestige " .. tostring(r)) or "Not ready to prestige yet", 3)
        end
    end })
    S:AddButton({ Text = "Rejoin", Callback = function()
        pcall(TeleportService.TeleportToPlaceInstance, TeleportService, game.PlaceId, game.JobId, LocalPlayer)
    end })
    S:AddButton({ Text = "Server hop", Callback = function()
        task.spawn(function()
            local ok, data = pcall(function()
                return HttpService:JSONDecode(game:HttpGet(("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Desc&limit=100"):format(game.PlaceId)))
            end)
            if ok and type(data) == "table" and type(data.data) == "table" then
                for _, s in data.data do
                    if s.id ~= game.JobId and (s.playing or 0) < (s.maxPlayers or 0) then
                        pcall(TeleportService.TeleportToPlaceInstance, TeleportService, game.PlaceId, s.id, LocalPlayer)
                        return
                    end
                end
            end
            notify("No other server found", 3)
        end)
    end })
    S:AddButton({ Text = "Unload", Confirm = true, Callback = function()
        if Genv.__AFUnload then
            Genv.__AFUnload()
        end
    end })
end
Window:AddSettingsTab({ Title = "Settings", Icon = "settings" })

--// Unload \\--
local function cleanup()
    if Unloaded then
        return
    end
    Shoot.release()
    Unloaded = true
    for _, c in Connections do
        pcall(c.Disconnect, c)
    end
    for i = #Cleanups, 1, -1 do
        pcall(Cleanups[i])
    end
end
Library:OnUnload(cleanup)
Genv.__AFUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Ready. Aim tab: silent aim, aim assist, aimbot, auto shoot. Gun tab: no spread / recoil.", 5)
