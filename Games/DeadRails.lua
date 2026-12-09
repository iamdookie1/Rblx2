--// DEAD RAILS -----------------------------------------------------------------------------------
-- Game 7018190066 by RCM Games. Built on Vanta (Ui3 repo).
--
-- How the game works (from its own client code):
--   Guns      WeaponController._fireSingleBullet(gun, burst, opts) casts the pellets on the client from an origin
--             CFrame (the camera, or opts.originOverride), with the game's own seeded spread, and sends
--             Remotes.Weapon.Shoot(time, gun, origin, {pellet = humanoid}). The server re-checks it.
--   Melee     pickMeleeTarget(tool) picks one target in MeleeUtil.getRange(tool); the swing is
--             Remotes.Events.SwingMelee(tool, time, target server entity).
--   Items     Every object model carries entity_client / entity_server attributes. Pickup(serverEntity) picks
--             up anything with the ECS Pickupable component (10 stud reach), Store(serverEntity) puts a
--             Storable item in the sack you hold. Bonds aren't picked up: they're collected with the Collect action,
--             Remotes.Actionable(serverEntity), within maxInteractDistance (10), rate limited to 10 a second.
--   Map       The server builds the map: rails in Workspace.RailSegments (plan_id "rail:N", in order along the
--             track), buildings in Towns / TownBuildings / RandomBuildings / SafeZones / RandomEvents, special
--             places tagged MapgenPlacement. The bond farm rides along that.
--   Dragging  The dragged object is simulated on your client and held targetDragDistance studs in front of
--             the camera (DraggingStateResource).
--   Sprint    ClientSprint: stamina is simulated on the client and corrected from the server; setSpeedScale
--             multiplies the walk speed the game computes.
--   Mounts    A horse (a Horse class player or a saddled wild horse) is a Seat. SeatOwnershipHandler.server
--             hands out the physics of a seated assembly, and the server anti-cheat answers by taking it back.
--             The Mount tests here find out how far that goes.
--   Enemies   Tagged Enemy (also Zombie, Outlaw, Supernatural).

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__DeadRailsUnload then
    pcall(Genv.__DeadRailsUnload)
end
Genv.__DeadRailsRun = (Genv.__DeadRailsRun or 0) + 1
local RUN = Genv.__DeadRailsRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__DeadRailsRun == RUN
end

--// Vanta \\--
-- Loaded from the newest commit of the Ui3 repo (pinned to its sha, so every Vanta file comes from the same commit).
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
    -- combat
    SilentAim = false, SilentNoSpread = true, Aimbot = false, AimbotHold = true, AimSmooth = 0.25, Triggerbot = false, AutoReload = true,
    AimFov = 180, ShowFov = true, AimPlayers = false, VisibleOnly = true, AimPart = "Head",
    MeleeAura = false,
    -- items
    AutoPickup = false, PickupBonds = true, PickupAmmo = true, PickupHealing = true, PickupOther = false,
    AutoStore = false, LongDrag = false, DragDistance = 14,
    -- see
    EspItems = true, EspValuables = true, EspAmmo = false, EspHealing = false, EspOther = false, EspMaxDistance = 400, BondFarm = false, FastFarm = false, FastHorseRange = 600, FastNext = "Leave to the lobby", FarmSpeed = 400, FarmDepth = 12, FarmGrabDepth = 2.5, FarmTeleport = 120, FarmHop = 3000, FarmDwell = 0.4, FarmReach = 450, FarmSafeHealth = 45, FarmReset = true, FarmNoclip = true, FarmEndWait = 30, ShowSellPrice = false, SellPriceAll = true,
    EspEnemies = true, EspPlayers = true, DangerWarn = true, ShowTrain = true,
    -- move (on foot)
    WalkScale = 1, FootFly = false, FootFlySpeed = 40, FootNoclip = false,
    InfiniteStamina = false,
    -- mount tests
    MountFly = false, MountFlySpeed = 60, MountSpeed = false, MountSpeedValue = 60, MountNoclip = false,
    MountHover = false, MountHoverHeight = 12, StepDistance = 10, JumpPower = 60,
    -- world
    Fullbright = false, NoFog = false, AlwaysDay = false,
    AntiAfk = true,
}

local Connections, Cleanups = {}, {}
local function connect(signal, fn)
    local c = signal:Connect(fn)
    Connections[#Connections + 1] = c
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "Dead Rails", Content = text, Duration = seconds or 3 })
end
local V3 = Vector3.new

--// Game \\--
local Game = { status = "Loading the game's modules" }
local function req(path)
    local inst = ReplicatedStorage
    for part in path:gmatch("[^%.]+") do
        inst = inst and inst:FindFirstChild(part)
    end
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
    Game.WC = Game.WC or req("Client.Game.Controllers.WeaponController")
    Game.World = Game.World or req("Shared.Universe.ECS.world")
    Game.C = Game.C or req("Shared.Universe.ECS.components")
    Game.Remotes = Game.Remotes or req("Shared.Universe.Remotes")
    Game.Melee = Game.Melee or req("Client.Game.Melee.ClientMeleeHandler")
    Game.PickMelee = Game.PickMelee or req("Client.Game.Melee.pickMeleeTarget")
    Game.MeleeUtil = Game.MeleeUtil or req("Shared.Game.Melee.MeleeUtil")
    Game.MeleeAttr = Game.MeleeAttr or req("Shared.Game.Melee.MeleeAttributes")
    Game.Sprint = Game.Sprint or req("Client.Game.Sprint.ClientSprint")
    Game.loaded = Game.WC and Game.World and Game.C and Game.Remotes and true or false
    local missing = {}
    for _, k in { "WC", "World", "C", "Remotes", "Melee", "PickMelee", "MeleeUtil", "Sprint" } do
        if not Game[k] then
            missing[#missing + 1] = k
        end
    end
    Game.status = #missing == 0 and "Hooked into the game" or ("Missing: " .. table.concat(missing, ", "))
    return Game.loaded
end
function Game.char()
    local c = LocalPlayer.Character
    local hum = c and c:FindFirstChildOfClass("Humanoid")
    local root = c and (c:FindFirstChild("HumanoidRootPart") or c.PrimaryPart)
    if hum and root and hum.Health > 0 then
        return c, root, hum
    end
    return nil
end
function Game.remote(name)
    local R = Game.Remotes
    if not R then
        return nil
    end
    local r = R[name]
    if r == nil and R.Events then
        r = R.Events[name]
    end
    return r
end
function Game.has(entity, compName)
    local W, C = Game.World, Game.C
    if not (W and C and entity and C[compName]) then
        return false
    end
    local ok, v = pcall(W.has, W, entity, C[compName])
    return ok and v
end
function Game.serverEntity(model)
    return model:GetAttribute("entity_server") or model:GetAttribute("serverEntity")
end
function Game.clientEntity(model)
    return model:GetAttribute("entity_client") or model:GetAttribute("clientEntity")
end
function Game.equipped()
    local c = LocalPlayer.Character
    return c and c:FindFirstChildOfClass("Tool")
end
function Game.isGun(tool)
    local cfg = tool and tool:FindFirstChild("WeaponConfiguration")
    local t = cfg and cfg:FindFirstChild("WeaponType")
    return cfg and (not t or t.Value == "Gun") and tool:FindFirstChild("ClientWeaponState") ~= nil
end
-- What the item sells for: the replicated Valuable component of its entity (falls back to a "Value" attribute).
function Game.sellValue(model)
    local W, C = Game.World, Game.C
    if W and C and C.Valuable then
        for _, e in { Game.clientEntity(model), Game.serverEntity(model) } do
            local ok, v = pcall(W.get, W, e, C.Valuable)
            if ok and type(v) == "number" then
                return v
            end
        end
    end
    local a = model:GetAttribute("Value")
    return type(a) == "number" and a or nil
end
local function alive3(m)
    local h = m and m:FindFirstChildOfClass("Humanoid")
    return h and h.Health > 0 and m:IsDescendantOf(Workspace), h
end
function Game.enemies()
    local out, seen = {}, {}
    for _, tag in { "Enemy", "Zombie", "Outlaw", "Supernatural" } do
        for _, m in CollectionService:GetTagged(tag) do
            if m:IsA("Model") and not seen[m] and alive3(m) then
                seen[m] = true
                out[#out + 1] = m
            end
        end
    end
    return out
end
function Game.otherPlayers()
    local out = {}
    for _, p in Players:GetPlayers() do
        if p ~= LocalPlayer and p.Character and alive3(p.Character) then
            out[#out + 1] = p.Character
        end
    end
    return out
end
local function groundBelow(pos, ignore)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = ignore
    local hit = Workspace:Raycast(pos, V3(0, -2000, 0), params)
    return hit and (pos.Y - hit.Position.Y) or math.huge
end

--// Aim \\--
-- Picks the target nearest the crosshair inside the field of view.
local Aim = { target = nil, part = nil, status = "Idle" }
local function aimPart(m)
    return m:FindFirstChild(Settings.AimPart) or m:FindFirstChild("Head") or m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart
end
local function visible(from, part, ignore)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = ignore
    local hit = Workspace:Raycast(from, part.Position - from, params)
    return not hit or hit.Instance:IsDescendantOf(part.Parent)
end
-- The part to shoot: the chosen one if a shot from the camera reaches it, else another body part that it does reach.
local BODY = { "Head", "UpperTorso", "Torso", "HumanoidRootPart", "LowerTorso", "Left Arm", "Right Arm", "LeftUpperArm", "RightUpperArm",
    "Left Leg", "Right Leg", "LeftUpperLeg", "RightUpperLeg" }
local function hittable(m, first, from, ignore)
    if first and visible(from, first, ignore) then
        return first
    end
    for _, n in BODY do
        local p = m:FindFirstChild(n)
        if p and p:IsA("BasePart") and p ~= first and visible(from, p, ignore) then
            return p
        end
    end
    return nil
end
function Aim.pick()
    local cam = Workspace.CurrentCamera
    local me = LocalPlayer.Character
    local list = Game.enemies()
    if Settings.AimPlayers then
        for _, c in Game.otherPlayers() do
            list[#list + 1] = c
        end
    end
    local center = cam.ViewportSize / 2
    local best, bestD, bestPart = nil, Settings.AimFov, nil
    for _, m in list do
        local part = aimPart(m)
        if part then
            local s, on = cam:WorldToViewportPoint(part.Position)
            if on and s.Z > 0 then
                local d = (Vector2.new(s.X, s.Y) - center).Magnitude
                if d < bestD then
                    local shot = hittable(m, part, cam.CFrame.Position, { me, cam })
                    if shot or not Settings.VisibleOnly then
                        best, bestD, bestPart = m, d, shot or part
                    end
                end
            end
        end
    end
    Aim.target, Aim.part = best, bestPart
    Aim.status = best and ("%s (%d px)"):format(best.Name, bestD) or "No target in the circle"
    return best, bestPart
end

-- Silent aim: the shot leaves the camera pointed straight at a part of the target the shot can reach. With
-- "No spread" the gun's spread and bloom are zeroed for that one shot (the game adds several degrees of random
-- spread per shot, more while moving, which is what made the shots land barely closer than normal).
local SPREAD_VALUES = { "SpreadAngle", "MoveSpreadAngle", "MaxSpreadAngle", "BloomPerShot", "ADSAngle", "ADSTime" }
local function withoutSpread(gun, fn, ...)
    local cfg = gun and gun:FindFirstChild("WeaponConfiguration")
    local saved = {}
    if cfg and Settings.SilentNoSpread then
        for _, n in SPREAD_VALUES do
            local v = cfg:FindFirstChild(n)
            if v and v:IsA("ValueBase") and type(v.Value) == "number" then
                saved[v] = v.Value
                v.Value = 0
            end
        end
    end
    local res = table.pack(pcall(fn, ...))
    for v, val in saved do
        v.Value = val
    end
    if not res[1] then
        error(res[2], 0)
    end
    return table.unpack(res, 2, res.n)
end
local Hooks = {}
function Hooks.install()
    if Hooks.done or not Game.WC then
        return
    end
    local WC = Game.WC
    local orig = WC._fireSingleBullet
    if type(orig) ~= "function" then
        return
    end
    WC._fireSingleBullet = function(gun, burst, opts, ...)
        if alive() and Settings.SilentAim and not (opts and opts.originOverride) then
            local _, part = Aim.pick()
            if part then
                local cam = Workspace.CurrentCamera
                local o = opts and table.clone(opts) or {}
                o.originOverride = CFrame.lookAt(cam.CFrame.Position, part.Position)
                return withoutSpread(gun, orig, gun, burst, o, ...)
            end
        end
        return orig(gun, burst, opts, ...)
    end
    Hooks.done = true
    Cleanups[#Cleanups + 1] = function()
        WC._fireSingleBullet = orig
    end
end

local Combat = { status = "Idle", lastSwing = -math.huge, lastTrigger = -math.huge }
function Combat.step(dt)
    local c, root = Game.char()
    if not c then
        return
    end
    local tool = Game.equipped()
    local cam = Workspace.CurrentCamera
    -- camera aimbot
    if Settings.Aimbot and (not Settings.AimbotHold or UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)) then
        local _, part = Aim.pick()
        if part then
            local goal = CFrame.lookAt(cam.CFrame.Position, part.Position)
            local k = 1 - (1 - math.clamp(Settings.AimSmooth, 0.01, 1)) ^ (dt * 60)
            cam.CFrame = cam.CFrame:Lerp(goal, k)
        end
    end
    -- triggerbot: an enemy under the crosshair
    if Settings.Triggerbot and Game.isGun(tool) and os.clock() - Combat.lastTrigger > 0.05 then
        local ray = cam:ViewportPointToRay(cam.ViewportSize.X / 2, cam.ViewportSize.Y / 2)
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { c, cam }
        local hit = Workspace:Raycast(ray.Origin, ray.Direction * 1000, params)
        local model = hit and hit.Instance:FindFirstAncestorOfClass("Model")
        local isEnemy = false
        while model do
            if CollectionService:HasTag(model, "Enemy") or (Settings.AimPlayers and Players:GetPlayerFromCharacter(model)) then
                isEnemy = alive3(model) and true or false
                break
            end
            model = model.Parent and model.Parent:FindFirstAncestorOfClass("Model")
        end
        if isEnemy then
            Combat.lastTrigger = os.clock()
            pcall(Game.WC.FireBullet, tool)
        end
    end
    -- reload when empty
    if Settings.AutoReload and Game.isGun(tool) then
        local st = tool.ClientWeaponState
        local ammo, reloading = st:FindFirstChild("CurrentAmmo"), st:FindFirstChild("IsReloading")
        if ammo and ammo.Value <= 0 and not (reloading and reloading.Value) and os.clock() - (Combat.lastReload or -math.huge) > 1 then
            Combat.lastReload = os.clock()
            pcall(Game.WC.ReloadGun, tool)
        end
    end
    -- melee aura: the game's own target pick, only when an enemy is within the weapon's reach
    if Settings.MeleeAura and tool and CollectionService:HasTag(tool, "MeleeTool") and Game.PickMelee and Game.MeleeUtil then
        local okCd, onCd = pcall(Game.MeleeUtil.isOnCooldown, tool)
        if okCd and not onCd and os.clock() - Combat.lastSwing > 0.15 then
            local okR, range = pcall(Game.MeleeUtil.getRange, tool)
            range = okR and range or 8
            local near = false
            for _, e in Game.enemies() do
                if (e:GetPivot().Position - root.Position).Magnitude <= range then
                    near = true
                    break
                end
            end
            if near then
                local okT, target = pcall(Game.PickMelee, tool)
                local remote = Game.remote("SwingMelee")
                if okT and target and remote then
                    Combat.lastSwing = os.clock()
                    local t = Workspace:GetServerTimeNow()
                    if Game.MeleeAttr then
                        pcall(Game.MeleeUtil.setLocalState, tool, Game.MeleeAttr.last_attack_time, t)
                        pcall(Game.MeleeUtil.setLocalState, tool, Game.MeleeAttr.charge_start_time, nil)
                    end
                    remote:FireServer(tool, t, target)
                    if Game.Melee and Game.Melee.OnAttack then
                        pcall(Game.Melee.OnAttack.Fire, Game.Melee.OnAttack, tool)
                    end
                    Combat.status = "Swung"
                end
            end
        end
    end
end

--// Items \\--
local Items = { status = "Idle", tried = {} }
local function category(name)
    local n = name:lower()
    if n:find("bond") then
        return "bond"
    elseif n:find("gold") or n:find("silver") or n:find("valuable") or n:find("painting") or n:find("watch") or n:find("tablet") or n:find("statue") then
        return "valuable"
    elseif n:find("ammo") or n:find("shell") then
        return "ammo"
    elseif n:find("bandage") or n:find("snake_oil") or n:find("medkit") or n:find("heal") then
        return "healing"
    end
    return "other"
end
Items.category = category
local function itemFolders()
    local out = {}
    for _, n in { "RuntimeItems", "ObjectModels" } do
        local f = Workspace:FindFirstChild(n)
        if f then
            out[#out + 1] = f
        end
    end
    return out
end
-- Loose item models (the scan is spread out: refreshed twice a second).
Items.cache, Items.cacheAt = {}, 0
function Items.list()
    if os.clock() - Items.cacheAt < 0.5 then
        return Items.cache
    end
    local out = {}
    for _, f in itemFolders() do
        for _, m in f:GetChildren() do
            if m:IsA("Model") and Game.serverEntity(m) then
                out[#out + 1] = m
            end
        end
    end
    Items.cache, Items.cacheAt = out, os.clock()
    return out
end
local function wanted(cat)
    return (cat == "bond" and Settings.PickupBonds) or (cat == "ammo" and Settings.PickupAmmo) or (cat == "healing" and Settings.PickupHealing)
        or ((cat == "valuable" or cat == "other") and Settings.PickupOther)
end
function Items.step()
    local c, root = Game.char()
    if not c then
        return
    end
    local now = os.clock()
    if Settings.AutoPickup then
        local pickup = Game.remote("Pickup")
        for _, m in Items.list() do
            local ok, pivot = pcall(m.GetPivot, m)
            if ok and (pivot.Position - root.Position).Magnitude <= 9.5 and wanted(category(m.Name)) then
                local ce = Game.clientEntity(m)
                if (now - (Items.tried[m] or -math.huge)) > 1 and (not ce or Game.has(ce, "Pickupable") or category(m.Name) == "bond") then
                    Items.tried[m] = now
                    if category(m.Name) == "bond" then
                        -- bonds aren't picked up, they're collected (the game's Collect action)
                        local act = Game.remote("Actionable")
                        if act then
                            act:FireServer(Game.serverEntity(m))
                            Items.status = "Collected a bond"
                        end
                    elseif pickup then
                        pickup:FireServer(Game.serverEntity(m))
                        Items.status = "Picked up " .. m.Name
                    end
                end
            end
        end
    end
    if Settings.AutoStore then
        local tool = Game.equipped()
        if tool and tool.Name == "Sack" then
            local store = Game.remote("Store")
            for _, m in Items.list() do
                local ok, pivot = pcall(m.GetPivot, m)
                local ce = Game.clientEntity(m)
                if ok and ce and (pivot.Position - root.Position).Magnitude <= 9.5 and Game.has(ce, "Storable") and (now - (Items.tried[m] or -math.huge)) > 1 then
                    Items.tried[m] = now
                    if store then
                        store:FireServer(Game.serverEntity(m))
                        Items.status = "Stored " .. m.Name
                    end
                end
            end
        end
    end
    if Settings.LongDrag and Game.World and Game.C and Game.C.DraggingStateResource then
        local W, C = Game.World, Game.C
        local ok, r = pcall(W.get_resource, W, C.DraggingStateResource)
        if ok and r and r.draggingEntity and r.targetDragDistance ~= Settings.DragDistance then
            local copy = table.clone(r)
            copy.targetDragDistance = Settings.DragDistance
            pcall(W.insert_resource, W, C.DraggingStateResource, copy)
        end
    end
end
-- What you are dragging right now (the model), if anything.
function Items.dragged()
    local W, C = Game.World, Game.C
    if not (W and C and C.DraggingStateResource) then
        return nil
    end
    local ok, r = pcall(W.get_resource, W, C.DraggingStateResource)
    local e = ok and r and r.draggingEntity
    if not e then
        return nil
    end
    local ok2, m = pcall(W.get, W, e, C.ModelInstance)
    return ok2 and m or nil
end

--// Train \\--
local Train = { status = "No train", start = nil }
function Train.model()
    for _, m in CollectionService:GetTagged("Train") do
        if m:IsA("Model") and m:IsDescendantOf(Workspace) then
            return m
        end
    end
    return nil
end
function Train.step()
    local t = Train.model()
    if not t or not t.PrimaryPart then
        Train.status = "No train"
        return
    end
    local p = t.PrimaryPart.Position
    Train.start = Train.start or p
    local speed = t.PrimaryPart.AssemblyLinearVelocity.Magnitude
    local attrs = {}
    for k, v in t:GetAttributes() do
        if type(v) == "number" and not k:find("entity") and not k:find("Entity") then
            attrs[#attrs + 1] = ("%s %.0f"):format(k, v)
        elseif type(v) == "boolean" then
            attrs[#attrs + 1] = ("%s %s"):format(k, tostring(v))
        end
    end
    Train.status = ("%.0f studs/s, %.0f studs travelled%s"):format(speed, (p - Train.start).Magnitude, #attrs > 0 and (" | " .. table.concat(attrs, ", ")) or "")
end
function Train.fuelZone()
    local t = Train.model()
    return t and t:FindFirstChild("FuelZone", true)
end

--// Move \\--
-- Your own speed, fly and noclip on foot, and the mount (horse) tests. Everything that moves something records
-- what happened next in Probe, so you can see where the server puts it back.
local Move = { status = "On foot", noclipped = {}, mount = nil }
local Farm -- the bond farm (below) takes over the horse while it runs

local function mountRoot(hum)
    local seat = hum and hum.SeatPart
    if not seat then
        return nil
    end
    local model = seat:FindFirstAncestorOfClass("Model")
    return seat.AssemblyRootPart or seat, model, seat
end

local function moveInput()
    local cam = Workspace.CurrentCamera
    local dir = Vector3.zero
    local look, right = cam.CFrame.LookVector, cam.CFrame.RightVector
    if UserInputService:IsKeyDown(Enum.KeyCode.W) then
        dir += look
    end
    if UserInputService:IsKeyDown(Enum.KeyCode.S) then
        dir -= look
    end
    if UserInputService:IsKeyDown(Enum.KeyCode.D) then
        dir += right
    end
    if UserInputService:IsKeyDown(Enum.KeyCode.A) then
        dir -= right
    end
    local c, _, hum = Game.char()
    if dir.Magnitude < 0.01 and hum and hum.MoveDirection.Magnitude > 0.05 then
        dir = hum.MoveDirection -- thumbstick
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
    if not model then
        return
    end
    for _, p in model:GetDescendants() do
        if p:IsA("BasePart") then
            if on then
                if p.CanCollide then
                    Move.noclipped[p] = true
                    p.CanCollide = false
                end
            elseif Move.noclipped[p] then
                p.CanCollide = true
                Move.noclipped[p] = nil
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

--// Probe \\--
-- Watches the thing you move: who owns its physics, and every time it lands somewhere it wasn't heading
-- (a put-back). Keeps the highest and fastest it held for 2 s without being put back.
local Probe = { log = {}, owner = nil, last = nil, heldHeight = 0, heldSpeed = 0, since = os.clock(), status = "Idle" }
local function plog(text)
    table.insert(Probe.log, 1, ("[%s] %s"):format(os.date("%H:%M:%S"), text))
    while #Probe.log > 14 do
        table.remove(Probe.log)
    end
end
Probe.add = plog
local function owns(part)
    if typeof(isnetworkowner) == "function" then
        local ok, v = pcall(isnetworkowner, part)
        if ok then
            return v
        end
    end
    return nil
end
function Probe.step(part, label, ignore, dt)
    if not part then
        Probe.last = nil
        Probe.status = "Not moving anything"
        return
    end
    local pos, vel = part.Position, part.AssemblyLinearVelocity
    local o = owns(part)
    if Probe.owner ~= nil and o ~= nil and o ~= Probe.owner then
        plog(("%s: %s physics"):format(label, o and "you got the" or "the server TOOK the"))
        Probe.since = os.clock()
    end
    Probe.owner = o
    local h = groundBelow(pos, ignore)
    if Probe.last and Probe.last.part == part then
        local expected = Probe.last.pos + Probe.last.vel * dt
        local off = (pos - expected).Magnitude
        if off > 6 + Probe.last.vel.Magnitude * dt then
            plog(("%s put back %.0f studs (was %.0f up, %.0f studs/s)"):format(label, off, Probe.last.h, Probe.last.vel.Magnitude))
            Probe.since = os.clock()
        end
    end
    if os.clock() - Probe.since > 2 then
        Probe.heldHeight = math.max(Probe.heldHeight, h < 1e6 and h or 0)
        Probe.heldSpeed = math.max(Probe.heldSpeed, vel.Magnitude)
    end
    Probe.last = { part = part, pos = pos, vel = vel, h = h < 1e6 and h or 0 }
    Probe.status = ("%s: %s, %.0f up, %.0f studs/s | held %.0f up, %.0f studs/s"):format(
        label, o == nil and "owner unknown" or (o and "you own it" or "server owns it"), h < 1e6 and h or 0, vel.Magnitude, Probe.heldHeight, Probe.heldSpeed)
end
function Probe.reset()
    Probe.log, Probe.heldHeight, Probe.heldSpeed, Probe.since = {}, 0, 0, os.clock()
end

function Move.step(dt)
    local c, root, hum = Game.char()
    if not c then
        return
    end
    local mroot, mmodel = mountRoot(hum)
    Move.mount = mmodel
    local dir, up = moveInput()
    if mroot then
        -- riding
        local ignore = { c, mmodel }
        local driving = false
        if Farm.on then
            driving = true
        elseif Settings.MountFly then
            local v = dir * Settings.MountFlySpeed + V3(0, up * Settings.MountFlySpeed, 0)
            mroot.AssemblyLinearVelocity = v
            mroot.AssemblyAngularVelocity = Vector3.zero
            driving = true
        elseif Settings.MountHover then
            local h = groundBelow(mroot.Position, ignore)
            local vy = math.clamp((Settings.MountHoverHeight - h) * 4, -40, 40)
            local flat = V3(dir.X, 0, dir.Z)
            local hv = flat.Magnitude > 0.01 and flat.Unit * (Settings.MountSpeed and Settings.MountSpeedValue or 30) or Vector3.zero
            mroot.AssemblyLinearVelocity = V3(hv.X, vy, hv.Z)
            driving = true
        elseif Settings.MountSpeed then
            local flat = V3(dir.X, 0, dir.Z)
            if flat.Magnitude > 0.01 then
                local v = flat.Unit * Settings.MountSpeedValue
                mroot.AssemblyLinearVelocity = V3(v.X, mroot.AssemblyLinearVelocity.Y, v.Z)
                driving = true
            end
        end
        if Settings.MountNoclip then
            setNoclip(mmodel, true)
            setNoclip(c, true)
        end
        Move.status = ("Riding %s%s"):format(mmodel and mmodel.Name or "?", driving and " (script moving it)" or "")
        Probe.step(mroot, "Mount", ignore, dt)
        return
    end
    -- on foot
    if Game.Sprint and Game.Sprint.setSpeedScale then
        pcall(Game.Sprint.setSpeedScale, "__dr_walk", Settings.WalkScale ~= 1 and Settings.WalkScale or nil)
    end
    if Settings.FootFly then
        root.AssemblyLinearVelocity = dir * Settings.FootFlySpeed + V3(0, up * Settings.FootFlySpeed, 0)
    end
    if Settings.FootNoclip then
        setNoclip(c, true)
    end
    Move.status = Settings.FootFly and "Flying on foot" or "On foot"
    Probe.step(root, "You", { c }, dt)
end

-- One-off tests (buttons).
function Move.step_forward()
    local c, root, hum = Game.char()
    if not c then
        return
    end
    local mroot, mmodel = mountRoot(hum)
    local target = mmodel or c
    local cam = Workspace.CurrentCamera
    local fwd = V3(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
    fwd = fwd.Magnitude > 0.01 and fwd.Unit or V3(0, 0, -1)
    target:PivotTo(target:GetPivot() + fwd * Settings.StepDistance)
    Probe.last = nil
    plog(("%s stepped %d studs forward, watch for a put-back"):format(mmodel and "Mount" or "You", Settings.StepDistance))
end
function Move.jump()
    local c, root, hum = Game.char()
    if not c then
        return
    end
    local mroot = mountRoot(hum)
    local part = mroot or root
    local v = part.AssemblyLinearVelocity
    part.AssemblyLinearVelocity = V3(v.X, Settings.JumpPower, v.Z)
    plog(("%s launched up at %d studs/s"):format(mroot and "Mount" or "You", Settings.JumpPower))
end

-- Infinite stamina: the client's own stamina state, topped up (the server may still correct it).
local Stamina = { state = nil, max = nil, status = "Off" }
function Stamina.find()
    if Stamina.state or not Game.Sprint then
        return Stamina.state
    end
    if typeof(debug) == "table" and debug.getupvalues then
        local ok, ups = pcall(debug.getupvalues, Game.Sprint.getStamina)
        if ok then
            for _, v in ups do
                if type(v) == "table" and type(rawget(v, "stamina")) == "number" then
                    Stamina.state = v
                end
            end
        end
    end
    return Stamina.state
end
function Stamina.step()
    if not Settings.InfiniteStamina then
        Stamina.status = "Off"
        return
    end
    local st = Stamina.find()
    if not st then
        Stamina.status = "Stamina state not found (sprint once first)"
        return
    end
    Stamina.max = math.max(Stamina.max or 0, st.stamina)
    st.stamina = Stamina.max
    st.exhausted = false
    Stamina.status = ("Holding at %.2f"):format(Stamina.max)
end

--// Bond farm \\--
-- Rides your horse along the rails, past every building the server has built, picks up every bond it sees (the
-- game's own Collect action, 10 stud reach), and resets your character once nothing is left. It slows down while
-- the world around it is still loading in, waits at each building until no more items appear, and climbs out of
-- reach to heal whenever your health drops, so you don't die with bonds still on the map.
-- The fastest farm uses its own values for these, whatever the sliders say.
local FAST = { FarmTeleport = 0, FarmHop = 1e6, FarmSpeed = 3000, FarmDwell = 0.15, FarmEndWait = 8, FarmNoclip = true,
    FarmReset = false, FarmDepth = 12, FarmGrabDepth = 2.5, FarmReach = 3000, FarmSafeHealth = 50 }
local function F(k)
    if Settings.FastFarm and FAST[k] ~= nil then
        return FAST[k]
    end
    return Settings[k]
end
local function farmWanted()
    return Settings.BondFarm or Settings.FastFarm
end
Farm = { on = false, status = "Off", bonds = 0, visited = {}, failed = {}, attempts = {}, places = {}, rails = {}, ghosts = {},
    scanAt = 0, adds = 0, addRate = 0, addsAt = os.clock(), lastAdd = 0, scale = 1, progress = 0, idleSince = nil }
local PLACE_FOLDERS = { "Towns", "TownBuildings", "RandomBuildings", "SafeZones", "RandomEvents" }
local function bbox(model)
    local ok, cf, size = pcall(model.GetBoundingBox, model)
    if ok and cf then
        return cf.Position, size
    end
    local lo, hi
    for _, p in model:GetDescendants() do
        if p:IsA("BasePart") then
            local h = p.Size / 2
            lo = lo and lo:Min(p.Position - h) or p.Position - h
            hi = hi and hi:Max(p.Position + h) or p.Position + h
        end
    end
    if not lo then
        return nil
    end
    return (lo + hi) / 2, hi - lo
end
local function railIndex(m)
    local id = m:GetAttribute("plan_id")
    return type(id) == "string" and tonumber(id:match("^rail:(%d+)")) or nil
end
-- Rails in order along the track: their plan numbers, or their distance from the start when they have none.
function Farm.scanRails()
    local out = {}
    local f = Workspace:FindFirstChild("RailSegments")
    local origin = Workspace:FindFirstChild("StartingZone")
    local o = origin and select(1, bbox(origin)) or V3(0, 0, 0)
    if f then
        for _, m in f:GetChildren() do
            if m:IsA("Model") then
                local ok, piv = pcall(m.GetPivot, m)
                if ok then
                    out[#out + 1] = { pos = piv.Position, idx = railIndex(m) or (piv.Position - o).Magnitude / 1000 }
                end
            end
        end
    end
    table.sort(out, function(a, b)
        return a.idx < b.idx
    end)
    for i, r in out do
        r.order = i
    end
    Farm.rails, Farm.origin = out, o
end
-- How long this mode's track is (the game's own GameModes values; 80 km when the mode doesn't say).
local function mapLength()
    local modes = req("Shared.Universe.GameMode.GameModes")
    local id = ReplicatedStorage:GetAttribute("GameModeId")
    local m = modes and id and modes[id]
    local v = m and m.values and m.values.MapLength
    if type(v) ~= "number" then
        local d = req("Shared.Universe.GameMode.GameModeDefaults")
        v = d and d.values and d.values.MapLength
    end
    return type(v) == "number" and v or 80000
end
-- Real buildings only: models from the building folders and the special places (kind "POI.*"), that are tall
-- enough to walk into, have enough parts, aren't flat, and aren't ore, baseplates, rocks, trees or decor.
-- A town is split into the buildings in it.
-- Whole words only ("IronOre" is ore, "GeneralStore" is not; "Tree" is junk, "Street" is not).
local JUNK = {}
for _, j in { "ore", "ores", "baseplate", "baseplates", "plate", "ground", "terrain", "rock", "rocks", "boulder", "tree", "trees",
    "bush", "bushes", "grass", "cactus", "decor", "rail", "rails", "railsegment", "track", "fence", "lamp", "sign", "pole",
    "barrel", "crate", "path", "road", "bridge", "water", "formation", "stone", "stones" } do
    JUNK[j] = true
end
local function words(str)
    local out = {}
    str = str:gsub("(%l)(%u)", "%1 %2"):gsub("(%u)(%u%l)", "%1 %2")
    for w in str:lower():gmatch("%a+") do
        out[#out + 1] = w
    end
    return out
end
local function junkName(m)
    for _, w in words(m.Name .. " " .. tostring(m:GetAttribute("kind") or "")) do
        if JUNK[w] then
            return true
        end
    end
    return false
end
-- Counts parts without building the whole descendant list (stops at cap).
local function partCount(m, cap)
    local n = 0
    local function walk(x)
        for _, d in x:GetChildren() do
            if n >= cap then
                return
            end
            if d:IsA("BasePart") then
                n += 1
            end
            walk(d)
        end
    end
    walk(m)
    return n
end
local function isEntity(m)
    return CollectionService:HasTag(m, "ModelInstance") or m:FindFirstChildOfClass("Humanoid") ~= nil
end
local function isBuilding(m)
    if not m:IsA("Model") or junkName(m) or isEntity(m) then
        return false
    end
    local c, size = bbox(m)
    if not c then
        return false
    end
    local wide = math.max(size.X, size.Z)
    return size.Y >= 7 and wide >= 8 and wide <= 400 and size.Y < wide * 4 and partCount(m, 6) >= 6, c, size
end
-- The buildings in a place. Towns and POIs keep theirs in a "Buildings" folder (Gunsmith, TradingPost, ...), next to
-- lamp posts, trusses, NPCs and the like: when that folder is there, only what's in it counts.
local function buildingsIn(m, out, depth)
    if junkName(m) or isEntity(m) then
        return
    end
    local folder = m:FindFirstChild("Buildings")
    if folder and folder:IsA("Folder") then
        for _, ch in folder:GetChildren() do
            if ch:IsA("Model") and not isEntity(ch) then
                out[#out + 1] = ch
            end
        end
        return
    end
    local found = false
    if depth < 3 then
        for _, ch in m:GetChildren() do
            if (ch:IsA("Folder") or ch:IsA("Model")) and not junkName(ch) and not isEntity(ch) then
                if ch:IsA("Model") and isBuilding(ch) and not ch:FindFirstChild("Buildings") then
                    out[#out + 1] = ch
                    found = true
                else
                    local before = #out
                    buildingsIn(ch, out, depth + 1)
                    found = found or #out > before
                end
            end
        end
    end
    if not found and isBuilding(m) then
        out[#out + 1] = m
    end
end
-- Each place is looked through again only when what's in it changed (it streams in bit by bit), a few per pass,
-- so there's no stutter from walking every building over and over.
local function placeSig(m)
    local f = m:FindFirstChild("Buildings")
    return #m:GetChildren() * 1000 + (f and #f:GetChildren() or 0)
end
function Farm.scanPlaces()
    local roots = {}
    for _, n in PLACE_FOLDERS do
        local f = Workspace:FindFirstChild(n)
        if f then
            for _, m in f:GetChildren() do
                if m:IsA("Model") then
                    roots[#roots + 1] = m
                end
            end
        end
    end
    for _, m in CollectionService:GetTagged("MapgenPlacement") do
        local kind = m:GetAttribute("kind")
        if m:IsA("Model") and type(kind) == "string" and kind:find("^POI%.") and m:IsDescendantOf(Workspace) then
            roots[#roots + 1] = m
        end
    end
    local list, budget = {}, 4
    for _, m in roots do
        local cached = Farm.places[m]
        local sig = placeSig(m)
        if budget > 0 and (not cached or (cached.sig ~= sig and os.clock() - cached.at > 1)) then
            budget -= 1
            local found = {}
            buildingsIn(m, found, 0)
            cached = { at = os.clock(), sig = sig, points = {} }
            for _, bm in found do
                local c = bbox(bm)
                if c then
                    cached.points[#cached.points + 1] = { pos = c, model = bm, key = bm }
                end
            end
            Farm.places[m] = cached
        end
        if cached then
            for _, w in cached.points do
                if w.model.Parent then
                    list[#list + 1] = w
                end
            end
        end
    end
    Farm.points = list
end
function Farm.bondList()
    local out = {}
    for _, f in itemFolders() do
        for _, m in f:GetChildren() do
            if m:IsA("Model") and category(m.Name) == "bond" and not Farm.failed[m] and Game.serverEntity(m) then
                local ok, piv = pcall(m.GetPivot, m)
                if ok then
                    out[#out + 1] = { model = m, pos = piv.Position }
                end
            end
        end
    end
    return out
end
-- Where along the track a point is: the order of the rail nearest to it.
local function trackOrder(pos)
    local best, bestD = 0, math.huge
    for _, r in Farm.rails do
        local d = (V3(r.pos.X, 0, r.pos.Z) - V3(pos.X, 0, pos.Z)).Magnitude
        if d < bestD then
            best, bestD = r.order, d
        end
    end
    return best, bestD
end
local function flatDist(a, b)
    return V3(a.X - b.X, 0, a.Z - b.Z).Magnitude
end
-- Collect: the server checks you're within reach of the bond (maxInteractDistance 10) where IT sees you, and
-- takes at most 10 of these a second. So it fires once your new spot has had time to reach the server (your
-- ping plus a frame), then retries quickly, and never goes over 9 a second.
Farm.sent = {}
local function canSend(now)
    local keep = {}
    for _, t in Farm.sent do
        if now - t < 1 then
            keep[#keep + 1] = t
        end
    end
    Farm.sent = keep
    return #keep < 9
end
function Farm.collect(m, now)
    local se = Game.serverEntity(m)
    local r = Game.remote("Actionable")
    if se and r and canSend(now) then
        Farm.sent[#Farm.sent + 1] = now
        r:FireServer(se)
        return true
    end
    return false
end
local function ping()
    local ok, p = pcall(LocalPlayer.GetNetworkPing, LocalPlayer)
    return ok and type(p) == "number" and p or 0.1
end
-- The ground (baseplates and terrain, not roofs) under x, z.
local function groundY(x, z, refY, ignore)
    local params = RaycastParams.new()
    local inc = {}
    for _, n in { "Baseplates", "StartingBaseplate" } do
        local f = Workspace:FindFirstChild(n)
        if f then
            inc[#inc + 1] = f
        end
    end
    if Workspace:FindFirstChildOfClass("Terrain") then
        inc[#inc + 1] = Workspace.Terrain
    end
    local from = V3(x, refY + 400, z)
    if #inc > 0 then
        params.FilterType = Enum.RaycastFilterType.Include
        params.FilterDescendantsInstances = inc
        local hit = Workspace:Raycast(from, V3(0, -1500, 0), params)
        if hit then
            return hit.Position.Y
        end
    end
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = ignore
    local hit = Workspace:Raycast(from, V3(0, -1500, 0), params)
    return hit and hit.Position.Y or nil
end
function Farm.start()
    Farm.on, Farm.bonds, Farm.visited, Farm.failed, Farm.attempts = true, 0, {}, {}, {}
    Farm.places, Farm.progress, Farm.idleSince, Farm.dwell, Farm.last, Farm.checked = {}, 0, nil, nil, nil, 0
    Farm.startedAt, Farm.teleports, Farm.arrivedAt, Farm.spot, Farm.lastGround = os.clock(), 0, nil, nil, nil
    Farm.ghosts, Farm.frontierN, Farm.mapLength = {}, 0, mapLength()
    Farm.streamed, Farm.streamFail, Farm.streamSpots, Farm.streamPending = {}, 0, {}, {}
    Farm.gainSig, Farm.gainAt, Farm.tkey = nil, nil, nil
    Farm.status = "Starting"
end
function Farm.stop(why)
    Farm.on = false
    Farm.status = why or "Off"
    Farm.target = nil
end
function Farm.finish()
    local n = Farm.bonds
    Farm.stop(("Done: %d bonds in %d s"):format(n, math.floor(os.clock() - (Farm.startedAt or os.clock()))))
    Farm.done = true -- stays done until the switch is turned off and on again
    notify(Farm.status .. (F("FarmReset") and ", resetting" or ""), 5)
    if F("FarmReset") then
        local _, _, hum = Game.char()
        if hum then
            hum.Health = 0
        end
    end
end
-- Put the horse at p: hops of up to FarmHop studs a frame when it's far (a teleport), flying at FarmSpeed when
-- it's close, and a dead stop on the spot. Returns true once it's there.
local function driveTo(mroot, pos, p, dt)
    local d = p - pos
    local dist = d.Magnitude
    local cf = mroot.CFrame
    if dist <= math.max(F("FarmSpeed") * dt, 0.3) then
        mroot.CFrame = cf + d
        mroot.AssemblyLinearVelocity = Vector3.zero
        mroot.AssemblyAngularVelocity = Vector3.zero
        return true, false
    end
    if dist > F("FarmTeleport") then
        local hop = math.min(dist, F("FarmHop"))
        mroot.CFrame = cf + d.Unit * hop
        mroot.AssemblyLinearVelocity = Vector3.zero
        mroot.AssemblyAngularVelocity = Vector3.zero
        Farm.teleports += 1
        return hop >= dist - 0.01, true
    end
    mroot.AssemblyLinearVelocity = d.Unit * F("FarmSpeed")
    mroot.AssemblyAngularVelocity = Vector3.zero
    return false, false
end
-- Ask the server to send what's around a spot without going there (the game streams the map in). A building whose
-- surroundings came back counts as checked: its items are loaded, so any bond in it shows up in the list.
-- Without streaming everything is sent anyway. Falls back to going there when the request doesn't work.
Farm.streamed, Farm.streamBusy, Farm.streamFail, Farm.streamSpots, Farm.streamPending = {}, 0, 0, {}, {}
local function streamingOn()
    local ok, on = pcall(function()
        return Workspace.StreamingEnabled
    end)
    return not ok or on ~= false
end
function Farm.streamAt(p, key)
    if Farm.streamFail >= 3 or Farm.streamBusy >= 6 then
        return false
    end
    local cell = key or V3(math.floor(p.X / 150), 0, math.floor(p.Z / 150))
    local t = Farm.streamSpots[cell]
    if t and os.clock() - t < 4 then
        return false
    end
    Farm.streamSpots[cell] = os.clock()
    Farm.streamBusy += 1
    if key then
        Farm.streamPending[key] = true
    end
    task.spawn(function()
        local ok = pcall(LocalPlayer.RequestStreamAroundAsync, LocalPlayer, p, 3)
        Farm.streamBusy -= 1
        if key then
            Farm.streamPending[key] = nil
        end
        if ok then
            Farm.streamFail = 0
            if key then
                Farm.streamed[key] = true
                Farm.checked += 1
            end
        else
            Farm.streamFail += 1
        end
    end)
    return true
end
function Farm.step(dt)
    if farmWanted() and not Farm.on and not Farm.done then
        Farm.start()
    elseif not farmWanted() then
        Farm.done = false
        if Farm.on then
            Farm.stop("Off")
        end
    end
    if not Farm.on then
        return
    end
    local c, root, hum = Game.char()
    if not c then
        Farm.status = "Waiting for your character"
        return
    end
    local mroot, mmodel = mountRoot(hum)
    if not mroot then
        Farm.status = "Get on a horse first"
        return
    end
    local now = os.clock()
    if now - Farm.addsAt >= 0.5 then
        Farm.addRate = Farm.adds / (now - Farm.addsAt)
        Farm.adds, Farm.addsAt = 0, now
    end
    if now - Farm.scanAt > 0.4 then
        Farm.scanAt = now
        Farm.scanRails()
        Farm.scanPlaces()
    end
    local pos = mroot.Position
    local ignore = { c, mmodel, Workspace:FindFirstChild("RuntimeItems") }
    local myOrder = trackOrder(pos)
    Farm.progress = math.max(Farm.progress, myOrder)
    local fallY = (Workspace.FallenPartsDestroyHeight or -500) + 60
    -- underground under x, z: nothing above ground can reach you there
    -- (no ground found there, e.g. over a gap: keep the last ground height seen, never sink further each frame)
    local function under(x, z, extra)
        local g = groundY(x, z, Farm.lastGround or pos.Y, ignore)
        if g then
            Farm.lastGround = g
        else
            g = Farm.lastGround or (pos.Y + F("FarmDepth"))
        end
        return V3(x, math.max(g - F("FarmDepth") - (extra or 0), fallY), z)
    end
    local spot, label, kind, bond
    -- 1. hurt: deeper down, wait to heal
    local hp = hum.Health / math.max(hum.MaxHealth, 1)
    if hp < F("FarmSafeHealth") / 100 or (Farm.healing and hp < 0.9) then
        Farm.healing = true
        spot, kind, label = under(pos.X, pos.Z, 20), "heal", ("Healing underground (%d%%)"):format(math.floor(hp * 100))
    else
        Farm.healing = false
    end
    -- 2. the nearest bond: come up right under it, grab, go back down
    local bonds = Farm.bondList()
    if not spot then
        local bestD
        local flight = math.max(0.25, 2 * ping() + 0.1)
        for _, b in bonds do
            local a = Farm.attempts[b.model]
            -- asked for already and the answer isn't back yet: on to the next one meanwhile
            if not (a and a.n > 0 and now - a.at < flight) then
                local dd = (b.pos - pos).Magnitude
                if not bestD or dd < bestD then
                    bond, bestD = b, dd
                end
            end
        end
        if bond then
            spot, kind, label = bond.pos - V3(0, F("FarmGrabDepth"), 0), "bond", ("Grabbing a bond (%d studs)"):format(math.floor(bestD))
        end
    end
    -- 2b. a bond that unloaded before it was picked up (you moved away): back to where it was, wait for it to load
    local ghost
    if not spot then
        local bestD
        for _, g in Farm.ghosts do
            local dd = flatDist(g.pos, pos)
            if not bestD or dd < bestD then
                ghost, bestD = g, dd
            end
        end
        if ghost then
            spot, kind, label = ghost.pos - V3(0, F("FarmGrabDepth"), 0), "ghost", ("Going back for a bond that unloaded (%d studs)"):format(math.floor(bestD))
        end
    end
    -- 3. the nearest building not checked yet (anywhere along the track)
    local building
    if not spot then
        local bestD
        for _, w in Farm.points or {} do
            if not Farm.visited[w.key] then
                if not w.offTrack and #Farm.rails > 0 then
                    w.offTrack = select(2, trackOrder(w.pos))
                end
                if not w.offTrack or w.offTrack <= F("FarmReach") then
                    local dd = flatDist(w.pos, pos)
                    if not bestD or dd < bestD then
                        building, bestD = w, dd
                    end
                end
            end
        end
        if building then
            spot, kind, label = under(building.pos.X, building.pos.Z), "building", ("Checking %s (%d studs)"):format(building.model.Name, math.floor(bestD))
        end
    end
    -- 4. nothing left in range: straight to the end of what's built, and wait there for more
    if not spot then
        local last = Farm.rails[#Farm.rails]
        local prev = Farm.rails[#Farm.rails - 1]
        local far = last and last.pos
        if far and prev then
            local dir = V3(far.X - prev.pos.X, 0, far.Z - prev.pos.Z)
            if dir.Magnitude > 1 then
                far += dir.Unit * 250
            end
        end
        if far then
            Farm.streamAt(far)
            spot, kind = under(far.X, far.Z), "frontier"
        else
            spot, kind = under(pos.X, pos.Z), "frontier"
        end
    end
    -- nothing new (bonds, buildings, track) for 45 s: call the run done whatever else is going on
    local sig = Farm.bonds .. ":" .. Farm.checked .. ":" .. Farm.frontierN
    if sig ~= Farm.gainSig then
        Farm.gainSig, Farm.gainAt = sig, now
    elseif now - (Farm.gainAt or now) > 45 then
        plog("Farm: nothing new for 45 s, finishing the run")
        Farm.finish()
        return
    end
    -- never stuck on one target: give up on it after a few seconds
    local tkey = (building and building.key) or ghost or kind
    if tkey ~= Farm.tkey then
        Farm.tkey, Farm.tsince = tkey, now
        Farm.progressAt = now
    elseif (building or ghost) and now - Farm.tsince > 4 then
        if building then
            Farm.visited[building.key] = true
            Farm.checked += 1
        elseif ghost then
            table.remove(Farm.ghosts, table.find(Farm.ghosts, ghost) or #Farm.ghosts + 1)
        end
        Farm.tkey = nil
        plog("Farm: gave up on a target after 4 s")
    end
    -- go
    local arrived, jumped = driveTo(mroot, pos, spot, dt)
    if jumped or not arrived then
        Farm.arrivedAt, Farm.spot = nil, nil
    elseif not Farm.spot or (Farm.spot - spot).Magnitude > 1 then
        Farm.arrivedAt, Farm.spot = now, spot
    end
    local settled = Farm.arrivedAt and now - Farm.arrivedAt or 0
    if kind == "bond" and Farm.arrivedAt then
        -- Your new spot goes to the server with the next physics send, before a remote fired after it, so 3 frames
        -- here is enough: fire for every bond in reach, stay 2 more frames so it's sent from here, then move on
        -- while the answer comes back (a bond still there after that gets asked again).
        if settled >= 3 / 60 then
            local here = spot + V3(0, F("FarmGrabDepth"), 0)
            local flight = math.max(0.25, 2 * ping() + 0.1)
            for _, b in bonds do
                if (b.pos - here).Magnitude <= 8 then
                    local a = Farm.attempts[b.model] or { n = 0, at = -math.huge }
                    Farm.attempts[b.model] = a
                    if now - a.at >= flight and Farm.collect(b.model, now) then
                        a.n += 1
                        a.at = now
                        if a.n > 10 then
                            Farm.failed[b.model] = true
                            plog("Farm: a bond wouldn't collect, skipped it")
                        end
                    end
                end
            end
        end
        local a = Farm.attempts[bond.model]
        if a and a.n > 0 and a.at >= (Farm.arrivedAt or math.huge) and now - a.at >= 2 / 60 then
            -- sent: it drops out of the choice above until the answer is due
            Farm.arrivedAt, Farm.spot = nil, nil
        end
        label = "Collecting a bond"
    elseif kind == "building" and Farm.arrivedAt then
        -- stay until nothing new has loaded in for a moment
        -- (the server has to see you here and send what's inside back: two pings at least)
        local least = 2 * ping() + 0.1
        if Farm.dwellModel ~= building.model then
            Farm.dwellModel, Farm.dwellChangedAt = building.model, now
        end
        local quiet = now - math.max(Farm.itemAddAt or 0, Farm.dwellChangedAt or 0, Farm.arrivedAt)
        if (quiet > F("FarmDwell") and settled > least) or settled > least + 1.5 then
            -- one stop covers everything right around it
            for _, w in Farm.points or {} do
                if not Farm.visited[w.key] and flatDist(w.pos, building.pos) <= 30 then
                    Farm.visited[w.key] = true
                    Farm.checked += 1
                end
            end
            Farm.visited[building.key] = true
        end
    end
    if kind == "ghost" and Farm.arrivedAt and settled > 2 * ping() + 0.4 then
        -- it would have loaded by now: gone (someone else took it)
        table.remove(Farm.ghosts, table.find(Farm.ghosts, ghost))
    end
    if kind == "frontier" then
        -- more track loaded in: not the end yet, start the wait over
        local last = Farm.rails[#Farm.rails]
        if last and last.idx > Farm.frontierN + 1e-6 then
            Farm.frontierN, Farm.idleSince = last.idx, nil
        end
        -- the end of the map itself (the mode's track length) needs no long wait
        local atEnd = last and Farm.origin and flatDist(last.pos, Farm.origin) >= Farm.mapLength * 0.97
        local need = atEnd and 1.5 or F("FarmEndWait")
        if Farm.arrivedAt then
            Farm.idleSince = Farm.idleSince or now
            local waited = now - Farm.idleSince
            label = atEnd and "At the end of the map, last look around"
                or ("At the end of the loaded track, waiting for more (%d/%d s)"):format(math.floor(waited), need)
            if waited > need then
                Farm.finish()
                return
            end
        else
            label = "Nothing left in range: jumping to the end of the track"
        end
    else
        Farm.idleSince = nil
    end
    Farm.target = spot
    Farm.status = ("%s | %d bonds | %d in sight | %d/%d buildings | %d jumps"):format(label or "", Farm.bonds, #bonds,
        Farm.checked, #(Farm.points or {}), Farm.teleports)
end
-- count what loads in (cheap: one increment per new instance), and bonds that disappear near us = collected
connect(Workspace.DescendantAdded, function(inst)
    Farm.adds += 1
    local now = os.clock()
    Farm.lastAdd = now
    if not Farm.on then
        return
    end
    -- what matters for "is this building loaded": items arriving, and the building itself still filling in
    local par = inst.Parent
    if par and (par.Name == "RuntimeItems" or par.Name == "ObjectModels") and par.Parent == Workspace then
        Farm.itemAddAt = now
    elseif Farm.dwellModel and inst:IsDescendantOf(Farm.dwellModel) then
        Farm.dwellChangedAt = now
    end
end)
connect(Workspace.DescendantRemoving, function(inst)
    if not Farm.on or category(inst.Name) ~= "bond" or not inst:IsA("Model") then
        return
    end
    if Farm.attempts[inst] then
        Farm.bonds += 1
        Farm.attempts[inst] = nil
        return
    end
    -- gone while we were far from it: it unloaded, so remember where it was and come back for it
    local ok, piv = pcall(inst.GetPivot, inst)
    local _, root = Game.char()
    if ok and root and flatDist(piv.Position, root.Position) > 60 then
        for _, g in Farm.ghosts do
            if (g.pos - piv.Position).Magnitude < 4 then
                return
            end
        end
        table.insert(Farm.ghosts, { pos = piv.Position })
    end
end)

--// Fastest auto farm \\--
-- The whole loop by itself: in the lobby it presses Play (the game's own PlayClient.play), in a run it gets on the
-- nearest free saddled horse, the bond farm sweeps everything with its fastest values, 0.5 s after the last bond it
-- resets you (the game's own ResetCharacter) and picks Play again on the end screen (EndDecision). The script is
-- queued for the next server with this switch on, so it carries on there.
local Fast = { status = "Off", queued = false, horse = nil, scanAt = 0, mountAt = 0, playAt = -math.huge }
local SCRIPT_URL = "https://raw.githubusercontent.com/iamdookie1/Rblx2/main/Games/DeadRails.lua"
local STATS_FILE = "DeadRailsFastFarm.json"
function Fast.loadStats()
    local ok, data = pcall(function()
        return HttpService:JSONDecode(readfile(STATS_FILE))
    end)
    Fast.stats = ok and type(data) == "table" and data or { runs = 0, bonds = 0, since = os.time() }
end
function Fast.saveStats()
    pcall(function()
        writefile(STATS_FILE, HttpService:JSONEncode(Fast.stats))
    end)
end
Fast.loadStats()
function Fast.queue()
    local q = (typeof(queue_on_teleport) == "function" and queue_on_teleport)
        or (typeof(queueonteleport) == "function" and queueonteleport)
        or (typeof(syn) == "table" and syn.queue_on_teleport)
        or (typeof(fluxus) == "table" and fluxus.queue_on_teleport)
    if not q then
        return false
    end
    local ok = pcall(q, ("getgenv().DeadRailsFastFarm = true\nloadstring(game:HttpGet(%q))()"):format(SCRIPT_URL))
    return ok
end
local function placeType()
    local pt = ReplicatedStorage:FindFirstChild("PlaceType")
    return pt and pt.Value or "Game"
end
-- A free horse: not a player, not an enemy, saddled (it has a seat) with nobody on it and no cart hooked up.
local function seatOf(m)
    return m:FindFirstChildWhichIsA("VehicleSeat", true) or m:FindFirstChildWhichIsA("Seat", true)
end
function Fast.findHorse(root)
    local carts = {}
    for _, m in CollectionService:GetTagged("ModelInstance") do
        if m.Name:lower():find("cart") then
            local a = m:FindFirstChild("AttachedHorse", true)
            if a and a:IsA("ObjectValue") and a.Value then
                carts[a.Value] = true
            end
        end
    end
    local best, bestD
    for _, m in CollectionService:GetTagged("ModelInstance") do
        if m:IsA("Model") and m:IsDescendantOf(Workspace) and not carts[m] and not Players:GetPlayerFromCharacter(m)
            and not CollectionService:HasTag(m, "Enemy") then
            local ce = Game.clientEntity(m)
            local horse = m.Name:lower():find("horse") ~= nil or (ce and Game.has(ce, "Horse"))
            local seat = horse and seatOf(m)
            if seat and seat.Occupant == nil then
                local d = (seat.Position - root.Position).Magnitude
                if d <= Settings.FastHorseRange and (not bestD or d < bestD) then
                    best, bestD = m, d
                end
            end
        end
    end
    return best, bestD
end
function Fast.mount(c, root, hum, now)
    if now - Fast.scanAt > 0.5 or not (Fast.horse and Fast.horse.Parent) then
        Fast.scanAt = now
        Fast.horse = Fast.findHorse(root)
    end
    local m = Fast.horse
    if not m then
        Fast.status = ("No free saddled horse within %d studs, waiting"):format(Settings.FastHorseRange)
        return
    end
    local seat = seatOf(m)
    if not seat or seat.Occupant then
        Fast.horse = nil
        return
    end
    if now - Fast.mountAt > 0.4 then
        Fast.mountAt = now
        -- stand on the saddle (the server seats you on touch), and ask to sit as well
        root.AssemblyLinearVelocity = Vector3.zero
        root.CFrame = seat.CFrame + V3(0, 2, 0)
        pcall(seat.Sit, seat, hum)
        if typeof(firetouchinterest) == "function" then
            pcall(firetouchinterest, root, seat, 0)
            pcall(firetouchinterest, root, seat, 1)
        end
    end
    Fast.status = "Getting on " .. m.Name
end
function Fast.step()
    if not Settings.FastFarm then
        Fast.status = "Off"
        Fast.doneAt, Fast.resetSent, Fast.leaveAt = nil, nil, nil
        Genv.DeadRailsFastFarm = nil
        return
    end
    if not Fast.queued then
        Fast.queued = Fast.queue()
    end
    local now = os.clock()
    if placeType() == "Lobby" then
        -- Solo starts straight away (no matchmaking wait); press it every 2 s until the teleport
        if now - Fast.playAt > 2 then
            Fast.playAt = now
            local pc = req("Client.Lobby.Play.PlayClient")
            if pc then
                if type(pc.choose) == "function" then
                    pcall(pc.choose, { queue = "Solo" })
                end
                if type(pc.play) == "function" then
                    task.delay(0.3, function()
                        pcall(pc.play)
                    end)
                end
            end
        end
        Fast.status = "In the lobby: starting a Solo run"
        return
    end
    if Farm.done then
        -- every bond is in: reset 0.5 s later, then Play again until the teleport happens
        if not Fast.doneAt then
            Fast.doneAt = now
            Fast.stats.runs += 1
            Fast.stats.bonds += Farm.bonds
            Fast.saveStats()
        end
        -- fastest: leave for the lobby yourself (skips the 15 s self revive, the end screen and its countdown)
        local leave = Settings.FastNext == "Leave to the lobby" and not Fast.leaveFailed
        if leave and not Fast.resetSent and now - Fast.doneAt >= 0.5 and now - Fast.doneAt < 12 then
            if now - (Fast.leaveAt or -math.huge) > 6 then
                Fast.leaveAt = now
                local lobby
                local pu = req("Shared.Universe.Place.PlaceUtil")
                if pu and type(pu.counterpartPlaceId) == "function" then
                    local ok, id = pcall(pu.counterpartPlaceId)
                    lobby = ok and id or nil
                end
                if not lobby then
                    local ids = req("Shared.Universe.Place.PlaceIds")
                    lobby = ids and ids.RELEASE_LOBBY or 116495829188952
                end
                local ok, err = pcall(function()
                    game:GetService("TeleportService"):Teleport(lobby, LocalPlayer)
                end)
                if not ok then
                    Fast.leaveFailed = true
                    plog("Fast farm: couldn't leave for the lobby (" .. tostring(err) .. "), resetting instead")
                end
            end
            Fast.status = ("Run done (%d bonds): leaving for the lobby"):format(Farm.bonds)
            return
        end
        -- otherwise (or if leaving didn't work in 20 s): reset and pick Play again on the end screen
        if not Fast.resetSent and now - Fast.doneAt >= (leave and 12 or 0.5) then
            Fast.resetSent = now
            local r = Game.remote("ResetCharacter")
            if r then
                r:FireServer()
            end
        end
        if Fast.resetSent then
            local _, _, hum = Game.char()
            if hum and now - Fast.resetSent > 1.5 then
                hum.Health = 0
            end
            if now - (Fast.againAt or 0) > 1 then
                Fast.againAt = now
                local e = Game.remote("EndDecision")
                if e then
                    e:FireServer(false)
                end
            end
        end
        Fast.status = ("Run done (%d bonds): reset, playing again"):format(Farm.bonds)
        return
    end
    local c, root, hum = Game.char()
    if not c then
        Fast.status = "Waiting for your character"
        return
    end
    if not mountRoot(hum) then
        Fast.mount(c, root, hum, now)
        return
    end
    Fast.status = "Farming: " .. Farm.status
end
function Fast.summary()
    local st = Fast.stats
    local mins = math.max((os.time() - (st.since or os.time())) / 60, 1 / 60)
    return ("%d runs, %d bonds since you started it (%.0f per 10 min)"):format(st.runs, st.bonds, st.bonds / mins * 10)
end
-- a teleport the game refuses: go the reset way at once
pcall(function()
    connect(game:GetService("TeleportService").TeleportInitFailed, function(plr, result, msg)
        if plr == LocalPlayer and Settings.FastFarm and Fast.doneAt then
            Fast.leaveFailed = true
            plog("Fast farm: the lobby teleport failed (" .. tostring(msg) .. "), resetting instead")
        end
    end)
end)
-- a queued load from the last server starts it straight away
if Genv.DeadRailsFastFarm then
    Settings.FastFarm = true
end

--// World \\--
local World = { saved = nil }
function World.step()
    local on = Settings.Fullbright or Settings.NoFog or Settings.AlwaysDay
    if on and not World.saved then
        World.saved = { Ambient = Lighting.Ambient, OutdoorAmbient = Lighting.OutdoorAmbient, Brightness = Lighting.Brightness,
            ClockTime = Lighting.ClockTime, FogEnd = Lighting.FogEnd, GlobalShadows = Lighting.GlobalShadows, atmos = {} }
        for _, a in Lighting:GetChildren() do
            if a:IsA("Atmosphere") then
                World.saved.atmos[a] = a.Density
            end
        end
    end
    if Settings.Fullbright then
        Lighting.Ambient, Lighting.OutdoorAmbient = Color3.new(0.75, 0.75, 0.75), Color3.new(0.75, 0.75, 0.75)
        Lighting.Brightness, Lighting.GlobalShadows = 2, false
    end
    if Settings.NoFog then
        Lighting.FogEnd = 1e6
        for _, a in Lighting:GetChildren() do
            if a:IsA("Atmosphere") then
                a.Density = 0
            end
        end
    end
    if Settings.AlwaysDay then
        Lighting.ClockTime = 13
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
    Lighting.ClockTime, Lighting.FogEnd, Lighting.GlobalShadows = s.ClockTime, s.FogEnd, s.GlobalShadows
    for a, d in s.atmos do
        if a.Parent then
            a.Density = d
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
    bond = Color3.fromRGB(255, 220, 60), valuable = Color3.fromRGB(255, 170, 40), ammo = Color3.fromRGB(150, 200, 255),
    healing = Color3.fromRGB(120, 255, 140), other = Color3.fromRGB(210, 210, 210), price = Color3.fromRGB(120, 255, 120),
    enemy = Color3.fromRGB(255, 80, 70), player = Color3.fromRGB(100, 180, 255), warn = Color3.fromRGB(255, 60, 60),
}
local Banner = nil
function Draw.frame()
    beginDraw()
    local c, root = Game.char()
    local cam = Workspace.CurrentCamera
    local here = root and root.Position or cam.CFrame.Position
    local priced = {}
    if Settings.EspItems then
        for _, m in Items.list() do
            local cat = category(m.Name)
            local show = (cat == "bond" or (cat == "valuable" and Settings.EspValuables) or (cat == "ammo" and Settings.EspAmmo)
                or (cat == "healing" and Settings.EspHealing) or (cat == "other" and Settings.EspOther))
            if show then
                local ok, pivot = pcall(m.GetPivot, m)
                if ok then
                    local d = (pivot.Position - here).Magnitude
                    if d <= Settings.EspMaxDistance then
                        local price = Settings.ShowSellPrice and Game.sellValue(m)
                        priced[m] = true
                        label(pivot.Position, ("%s%s  %dm"):format(m.Name:gsub("_", " "), price and price > 0 and ("  $" .. math.floor(price)) or "",
                            math.floor(d)), COL[cat], cat == "bond" and 16 or 13)
                    end
                end
            end
        end
    end
    -- sell prices on everything sellable nearby (corpses, loot on the train...) that the item ESP didn't label
    if Settings.ShowSellPrice and Settings.SellPriceAll then
        for _, m in CollectionService:GetTagged("Sellable") do
            if not priced[m] and m:IsA("Model") and m:IsDescendantOf(Workspace) and not (c and m:IsDescendantOf(c)) then
                local ok, pivot = pcall(m.GetPivot, m)
                if ok then
                    local d = (pivot.Position - here).Magnitude
                    local price = d <= Settings.EspMaxDistance and Game.sellValue(m)
                    if price and price > 0 then
                        label(pivot.Position, ("$%d"):format(math.floor(price)), COL.price, 13)
                    end
                end
            end
        end
    end
    -- what you're dragging, with its price, near the crosshair
    if Settings.ShowSellPrice then
        local dm = Items.dragged()
        local price = dm and Game.sellValue(dm)
        if price then
            local t = take("Text")
            if t then
                t.Position, t.Text, t.Color, t.Size = cam.ViewportSize / 2 + Vector2.new(0, 40),
                    ("%s sells for $%d"):format(dm.Name:gsub("_", " "), math.floor(price)), COL.price, 16
            end
        end
    end
    local behind = {}
    if Settings.EspEnemies or Settings.DangerWarn then
        for _, e in Game.enemies() do
            local _, h = alive3(e)
            local pos = e:GetPivot().Position
            local d = (pos - here).Magnitude
            if Settings.EspEnemies and d <= Settings.EspMaxDistance then
                label(pos + V3(0, 3.5, 0), ("%s  %d/%d  %dm"):format(e.Name, math.floor(h.Health), math.floor(h.MaxHealth), math.floor(d)), COL.enemy, 13)
            end
            if Settings.DangerWarn and d < 35 and cam.CFrame.LookVector:Dot((pos - cam.CFrame.Position).Unit) < 0 then
                behind[#behind + 1] = ("%s %dm"):format(e.Name, math.floor(d))
            end
        end
    end
    if Settings.EspPlayers then
        for _, p in Players:GetPlayers() do
            local ch = p.Character
            if p ~= LocalPlayer and ch and alive3(ch) then
                local _, h = alive3(ch)
                local pos = ch:GetPivot().Position
                label(pos + V3(0, 3.5, 0), ("%s  %d hp  %dm"):format(p.DisplayName, math.floor(h.Health), math.floor((pos - here).Magnitude)), COL.player, 13)
            end
        end
    end
    if (Settings.SilentAim or Settings.Aimbot) and Settings.ShowFov then
        local circ = take("Circle")
        if circ then
            circ.Position, circ.Radius, circ.Color, circ.Transparency = cam.ViewportSize / 2, Settings.AimFov, Color3.new(1, 1, 1), 0.6
        end
        if Aim.part then
            local s, on = cam:WorldToViewportPoint(Aim.part.Position)
            if on then
                local dot = take("Circle")
                if dot then
                    dot.Position, dot.Radius, dot.Color, dot.Transparency = Vector2.new(s.X, s.Y), 6, COL.enemy, 1
                end
            end
        end
    end
    endDraw()
    if Banner then
        local parts = {}
        if Settings.DangerWarn and #behind > 0 then
            parts[#parts + 1] = "BEHIND YOU: " .. table.concat(behind, ", ")
        end
        if Settings.DangerWarn and (Lighting.ClockTime >= 18.5 or Lighting.ClockTime < 6) and not Settings.AlwaysDay then
            parts[#parts + 1] = "NIGHT"
        end
        if Settings.ShowTrain and Train.status ~= "No train" then
            parts[#parts + 1] = "Train " .. Train.status
        end
        Banner.Visible = Draw.ok and #parts > 0
        Banner.Text = table.concat(parts, "   |   ")
        Banner.Position = Vector2.new(cam.ViewportSize.X / 2, 60)
        Banner.Color = #behind > 0 and COL.warn or Color3.new(1, 1, 1)
    end
end
if Draw.ok then
    local ok, b = pcall(Drawing.new, "Text")
    if ok then
        Banner = b
        Banner.Center, Banner.Outline, Banner.Size, Banner.Visible = true, true, 17, false
        Cleanups[#Cleanups + 1] = function()
            pcall(function()
                Banner:Remove()
            end)
        end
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
connect(RunService.Heartbeat, function(dt)
    if not alive() then
        return
    end
    Game.load()
    Hooks.install()
    step("combat", Combat.step, dt)
    step("items", Items.step)
    step("train", Train.step)
    step("move", Move.step, dt)
    step("fast", Fast.step)
    step("farm", Farm.step, dt)
    step("stamina", Stamina.step)
    step("world", World.step)
    step("draw", Draw.frame)
end)
-- noclip has to win against the physics step that turns collisions back on
connect(RunService.Stepped, function()
    if not alive() then
        return
    end
    local c, _, hum = Game.char()
    if not c then
        return
    end
    local _, mmodel = mountRoot(hum)
    local farmClip = Farm.on and (Settings.FarmNoclip or Settings.FastFarm) and mmodel ~= nil
    if Settings.FootNoclip or (mmodel and Settings.MountNoclip) or farmClip then
        setNoclip(c, true)
    end
    if mmodel and (Settings.MountNoclip or farmClip) then
        setNoclip(mmodel, true)
    end
    if not Settings.FootNoclip and not (mmodel and Settings.MountNoclip) and not farmClip and next(Move.noclipped) then
        restoreNoclip()
    end
end)

-- Anti-AFK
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
    Title = "dookie hub",
    Subtitle = "Dead Rails",
    Size = IsTouch and Vector2.new(620, 400) or Vector2.new(860, 580),
    Keybind = Enum.KeyCode.RightControl,
    Search = true,
})
-- Elements use the Settings keys as their flags, so configs save them under the same names.
local function toggle(box, key, text, tip)
    return box:AddToggle(key, { Text = text, Description = tip, Default = Settings[key], Callback = function(v)
        Settings[key] = v
    end })
end
local function module(tab, key, title, tip, side)
    return tab:AddModule(key, { Title = title, Description = tip, Side = side, Default = Settings[key], Callback = function(v)
        Settings[key] = v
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
local function button(box, text, fn)
    box:AddButton(text, function()
        local ok, err = pcall(fn)
        if not ok then
            notify(tostring(err), 4)
        end
    end)
end

do
    local Tab = Window:AddTab("Combat", "crosshair")
    local G = module(Tab, "SilentAim", "Silent aim", "shots go straight at a reachable part of the target in the circle", "Left")
    toggle(G, "SilentNoSpread", "No spread", "Zeroes the gun's random spread and bloom for those shots")
    local A = module(Tab, "Aimbot", "Aimbot", "turns your camera onto the target", "Left")
    toggle(A, "AimbotHold", "Only while right mouse is held")
    slider(A, "AimSmooth", "Speed", 0.02, 1, 2, "")
    module(Tab, "Triggerbot", "Triggerbot", "fires when an enemy is under your crosshair", "Left")
    local O = Tab:AddSection({ Title = "Targets", Description = "Who silent aim and aimbot pick", Side = "Right" })
    slider(O, "AimFov", "Circle size", 30, 600, 0, " px")
    toggle(O, "ShowFov", "Show the circle")
    toggle(O, "VisibleOnly", "Only visible targets")
    toggle(O, "AimPlayers", "Players too", "Only matters where PvP is on")
    dropdown(O, "AimPart", "Aim at", { "Head", "HumanoidRootPart", "UpperTorso", "Torso" })
    status(O, function()
        return "Target: " .. Aim.status
    end)
    local M = Tab:AddSection({ Title = "Melee and ammo", Side = "Right" })
    toggle(M, "MeleeAura", "Melee aura", "Swings by itself when an enemy is within your melee weapon's reach")
    toggle(M, "AutoReload", "Reload when empty")
end

do
    local Tab = Window:AddTab("Items", "package")
    local P = module(Tab, "AutoPickup", "Auto pick up", "picks up items you walk past, with the game's own pickup", "Left")
    toggle(P, "PickupBonds", "Bonds")
    toggle(P, "PickupAmmo", "Ammo")
    toggle(P, "PickupHealing", "Bandages and healing")
    toggle(P, "PickupOther", "Everything else")
    status(P, function()
        return Items.status
    end)
    module(Tab, "AutoStore", "Auto store in sack", "with the Sack out, stores storable items you walk past", "Right")
    local D = module(Tab, "LongDrag", "Drag distance", "holds what you drag this far in front of the camera", "Right")
    slider(D, "DragDistance", "Distance", 4, 40, 0, " studs")
    local F = Tab:AddSection({ Title = "Train", Side = "Left" })
    button(F, "Drop dragged item in the firebox", function()
        local m = Items.dragged()
        local zone = Train.fuelZone()
        if not m then
            notify("Drag something first", 3)
            return
        end
        if not zone then
            notify("No train fuel zone found", 3)
            return
        end
        m:PivotTo(CFrame.new(zone.Position + V3(0, 1, 0)))
        notify("Moved " .. m.Name .. " into the firebox", 3)
    end)
end

do
    local Tab = Window:AddTab("See", "eye")
    local I = module(Tab, "EspItems", "Item ESP", "names and distance; bonds always show", "Left")
    toggle(I, "EspValuables", "Valuables (gold, silver...)")
    toggle(I, "EspAmmo", "Ammo")
    toggle(I, "EspHealing", "Healing")
    toggle(I, "EspOther", "Everything else")
    slider(I, "EspMaxDistance", "Max distance", 50, 2000, 0, " studs")
    local P = module(Tab, "ShowSellPrice", "Sell prices", "what items sell for, and the price of what you're dragging", "Left")
    toggle(P, "SellPriceAll", "Every sellable nearby", "Also corpses and loot already on the train")
    local E = Tab:AddSection({ Title = "Enemies and players", Side = "Right" })
    toggle(E, "EspEnemies", "Enemies (health, distance)")
    toggle(E, "EspPlayers", "Players")
    toggle(E, "DangerWarn", "Warn: enemies behind, night")
    toggle(E, "ShowTrain", "Train speed and distance")
    status(E, function()
        return "Train: " .. Train.status
    end)
end

do
    local Tab = Window:AddTab("Farm", "coins")
    local FF = module(Tab, "FastFarm", "Fastest auto farm", "gets on a free horse, takes every bond, 0.5 s later goes straight to the next run, and carries on in the next server", "Left")
    dropdown(FF, "FastNext", "After a run", { "Leave to the lobby", "Die and play again" },
        "Leaving starts the next run about 30 s sooner: no self revive, end screen or countdown")
    slider(FF, "FastHorseRange", "Horse search range", 50, 5000, 0, " studs", "Waits until a free saddled horse is this close")
    FF:AddButton("Reset the run count", function()
        Fast.stats = { runs = 0, bonds = 0, since = os.time() }
        Fast.saveStats()
    end)
    status(FF, function()
        return Fast.status .. "\n" .. Fast.summary()
    end)
    local B = module(Tab, "BondFarm", "Bond farm", "ride a horse first: checks every building, grabs every bond, then resets you", "Left")
    slider(B, "FarmSpeed", "Speed up close", 50, 3000, 0, " studs/s", "Flying speed for short moves; anything farther is a jump")
    slider(B, "FarmTeleport", "Jump past", 20, 1000, 0, " studs", "Targets farther than this are jumped to instead of flown to")
    slider(B, "FarmHop", "Jump size", 200, 20000, 0, " studs", "The longest jump in one frame")
    slider(B, "FarmDepth", "Depth underground", 4, 60, 0, " studs", "Rides this far under the ground, out of reach of everything")
    slider(B, "FarmGrabDepth", "Grab from below", 0, 7, 1, " studs", "How far under a bond the horse comes up to collect it (the reach is 10)")
    slider(B, "FarmDwell", "Wait at each building", 0, 3, 1, " s", "Leaves once nothing new has loaded in for this long")
    slider(B, "FarmReach", "Off-track reach", 100, 3000, 0, " studs", "How far from the rails a building can be")
    slider(B, "FarmSafeHealth", "Heal below", 10, 90, 0, "%", "Goes deeper and waits to heal when your health drops below this")
    slider(B, "FarmEndWait", "Wait at the end", 5, 120, 0, " s", "At the end of the built track, how long it waits for more before it's done")
    toggle(B, "FarmNoclip", "Noclip while farming", "Needed to ride underground")
    toggle(B, "FarmReset", "Reset when done", "Resets your character once every bond is collected")
    status(B, function()
        return Farm.status
    end)
end

do
    local Tab = Window:AddTab("Move", "footprints")
    local F = Tab:AddSection({ Title = "On foot", Side = "Left" })
    slider(F, "WalkScale", "Walk speed x", 0.5, 3, 2, "", "Multiplies the walk speed the game itself computes")
    toggle(F, "InfiniteStamina", "Infinite stamina (test)", "Tops up the client's stamina. The server can still correct it")
    status(F, function()
        return "Stamina: " .. Stamina.status
    end)
    local FF = module(Tab, "FootFly", "Fly (test)", "WASD + Space / Ctrl (or Q) to go down", "Left")
    slider(FF, "FootFlySpeed", "Speed", 10, 150, 0, " studs/s")
    module(Tab, "FootNoclip", "Noclip (test)", "walk through walls", "Left")
    local MF = module(Tab, "MountFly", "Mount fly", "ride a horse first; WASD + Space / Ctrl (or Q)", "Right")
    slider(MF, "MountFlySpeed", "Speed", 10, 200, 0, " studs/s")
    local MS = module(Tab, "MountSpeed", "Mount speed", "sets the horse's ground speed while you steer", "Right")
    slider(MS, "MountSpeedValue", "Ground speed", 10, 200, 0, " studs/s")
    local MH = module(Tab, "MountHover", "Hover", "holds the horse this high above the ground", "Right")
    slider(MH, "MountHoverHeight", "Height", 3, 100, 0, " studs")
    module(Tab, "MountNoclip", "Mount noclip", "no collisions for you and the horse (while you own its physics)", "Right")
    local T = Tab:AddSection({ Title = "One-off tests", Description = "If the server puts you back, the log says how far", Side = "Left" })
    slider(T, "StepDistance", "Step distance", 2, 100, 0, " studs")
    button(T, "Step forward", Move.step_forward)
    slider(T, "JumpPower", "Launch speed", 20, 300, 0, " studs/s")
    button(T, "Launch up", Move.jump)
    status(T, function()
        return Move.status .. "\n" .. Probe.status
    end)
    status(T, function()
        return #Probe.log > 0 and table.concat(Probe.log, "\n") or "No put-backs or ownership changes yet"
    end)
    T:AddButtonRow({
        { Text = "Reset results", Callback = Probe.reset },
        { Text = "Copy results", Callback = function()
            local text = Probe.status .. "\n" .. table.concat(Probe.log, "\n")
            if typeof(setclipboard) == "function" then
                setclipboard(text)
                notify("Copied", 2)
            else
                print(text)
            end
        end },
    })
end

do
    local Tab = Window:AddTab("More", "sun")
    local W = Tab:AddSection({ Title = "World", Description = "Your screen only", Side = "Left" })
    toggle(W, "Fullbright", "Fullbright")
    toggle(W, "NoFog", "No fog")
    toggle(W, "AlwaysDay", "Always day")
    local S = Tab:AddSection({ Title = "Script", Side = "Right" })
    toggle(S, "AntiAfk", "Anti-AFK")
    S:AddButtonRow({
        { Text = "Rejoin", Callback = function()
            game:GetService("TeleportService"):Teleport(game.PlaceId, LocalPlayer)
        end },
        { Text = "Server hop", Callback = function()
            -- the emptiest public server of this place that isn't this one and has room
            local ok, err = pcall(function()
                local url = ("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100"):format(game.PlaceId)
                local data = HttpService:JSONDecode(game:HttpGet(url))
                local best
                for _, sv in data.data or {} do
                    if sv.id ~= game.JobId and (sv.playing or 0) < (sv.maxPlayers or 0) and (not best or sv.playing < best.playing) then
                        best = sv
                    end
                end
                if not best then
                    notify("No other server with room", 3)
                    return
                end
                notify(("Hopping to a server with %d players"):format(best.playing), 3)
                game:GetService("TeleportService"):TeleportToPlaceInstance(game.PlaceId, best.id, LocalPlayer)
            end)
            if not ok then
                notify(tostring(err), 4)
            end
        end },
    })
    status(S, function()
        return Game.status .. (Frame.err and ("\nLast error: " .. Frame.err:sub(1, 120)) or "")
    end)
    S:AddButton({ Text = "Unload", Confirm = true, Callback = function()
        if Genv.__DeadRailsUnload then
            Genv.__DeadRailsUnload()
        end
    end })
end
Window:AddSettingsTab({ Title = "Settings", Icon = "settings" })
if Genv.DeadRailsFastFarm then
    Settings.FastFarm = true
    pcall(function()
        Library.Flags.FastFarm:SetValue(true)
    end)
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
    pcall(function()
        if Game.Sprint and Game.Sprint.setSpeedScale then
            Game.Sprint.setSpeedScale("__dr_walk", nil)
        end
    end)
    for i = #Cleanups, 1, -1 do
        pcall(Cleanups[i])
    end
end
Library:OnUnload(cleanup)
Genv.__DeadRailsUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Ready. Move tab: ride a horse and try the mount tests; the log shows every put-back.", 6)
