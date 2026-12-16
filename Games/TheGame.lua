--// THE GAME (Per Games) -----------------------------------------------------------------------
-- game 7009714292 (match place 122160128185618, built against version 8184). Built on Vanta (Ui3 repo).
-- Works with touch and mouse: every feature is a switch in the menu, keys are optional.
--
-- How the game works (as the client shows it, from the dump):
--   Zombies   Workspace.Enemies holds two models per zombie. The server one has Configuration
--             (Health, MaxHealth, WalkSpeed, Active), HumanoidRootPart, TargetPlayer and ClientModel
--             (ObjectValue). The client one is the body you see (Head, Torso, arms...) and has
--             ServerModel pointing back. Every hit is reported with the SERVER model as the target.
--   Tools     Core.ToolControls: on a click it requires ToolHandlers[config.toolType] of the tool in
--             Camera.VM, plays "use" through Utils.General.playAnimation, calls handler.onClick(model,
--             screenPos) and sends Network.Items.ToolAction:FireServer("click", <what onClick returned>).
--               Gun       returns { [barrel] = {success, raycastPos, target, stuff = {direction,
--                         originPosition}} }. The direction comes from Gun.deflection.getRandom, the
--                         only place spread is added: silent aim answers that call. Ammo is a table
--                         local to the Gun module (never sent).
--               Melee     returns the target (server model / enemy character), 20 studs max.
--               Extractor (rock, axes, pickaxes) returns (spawnedModel, false) for trees and ore,
--                         or (target, true) when it swings at an enemy.
--   Loot      Workspace.Spawned: CommonLoot / UncommonLoot / RareLoot / MedicalLoot / PresentLoot
--             crates (LootConfig, Inventory folder, Main.ProximityPrompt "Collect"). Triggering the
--             prompt makes the server send Items.OpenItemUI("Loot", crate); the game's Take All is
--             Items.TakeAll:FireServer(crate, crate.Inventory).
--   Spawned   Trees / ores (Config.handlerModule "Tree" / "Ore", Configuration.Health) and plants
--             ("Plant", prompt "Collect"). Dropped items are models in Workspace.Items, picked up with
--             Items.PickupItem:InvokeServer(model) (false = inventory full).
--   Airdrops  Tagged "AirdropMarker" (shop drops get the tag from Shop.HighlightShopdrop); their
--             prompt is "Claim".
--   You       LocalPlayer.Data.Character: Hunger, Thirst, Stamina (0-100), SpeedMultiplier.
--             Data.Knocked / Data.Dead, Data.Equipped (toolbar slot). Toolbar / Inventory folders hold
--             your items (Index, Count). Items.EquipItem(slot), Items.MoveItem(item, "Toolbar", slot),
--             Items.Consume(...) after ConsumableHandlers[x].onConsume, Character.TakeStamina(amount):
--             the client sends how much to drain (negative refills).
--   Fly       Workspace.<you>.PGCharacterUtils.FlyScript toggles on Network.CmdR.ToggleFly (a
--             BindableEvent, so the client can fire it) with the speed; Freecam on ToggleFreeCam.
--   Time      ReplicatedStorage.Modules.Time attributes: day, state ("day"/"night"),
--             nextStateTimestamp, event.
--
-- What the server checks (range, rates) is not in the dump. Every remote here is one the game itself
-- fires, with the same arguments its own scripts send.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local HttpService = game:GetService("HttpService")
local ProximityPromptService = game:GetService("ProximityPromptService")
local StarterPlayer = game:GetService("StarterPlayer")
local GuiService = game:GetService("GuiService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__TheGameUnload then
    pcall(Genv.__TheGameUnload)
end
Genv.__TheGameRun = (Genv.__TheGameRun or 0) + 1
local RUN = Genv.__TheGameRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__TheGameRun == RUN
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

local Settings = {
    -- aimbot (turns your camera; the game shoots from the middle of the screen)
    Aimbot = false, AimWhen = "Gun out", AimPart = "Head", AimFOV = 160, ShowAimFOV = true, AimSmooth = 3,
    AimDistance = 300, AimVisible = true, Sticky = true,
    -- silent aim (bullets go to the target, the camera stays)
    SilentAim = false, SilentFOV = 260, ShowSilentFOV = false, SilentChance = 100, SilentDistance = 500,
    SilentVisible = true, SilentMelee = true,
    -- triggerbot
    Triggerbot = false, TriggerDelay = 0,
    -- auras
    KillAura = false, AuraRange = 14, AuraAll = false, AuraEquip = true,
    GunAura = false, GunAuraRange = 200,
    -- targeting
    FovOnCrosshair = true, FovOffsetX = 0, FovOffsetY = 0,
    TargetZombies = true, TargetPlayers = true, TargetPriority = "Closest to crosshair",
    -- weapon mods
    NoRecoil = false, ReloadScale = 0.3, NoCameraShake = false, NoSpread = false, InfAmmo = false, FastReload = false,
    RapidFire = false, RapidScale = 1.5, FastMelee = false, MeleeScale = 1.5,
    -- farms
    -- hands-on: you move, these only act on what's in reach
    AutoTakeAll = true, LootClose = true, ReEquip = true,
    NearLoot = false, NearAirdrops = false, NearPlants = false, NearItems = false, PickupRange = 15,
    NearResources = false, NearSwitchTool = true, MineReach = 10, NearRevive = false,
    LootContents = true,
    -- inventory helpers
    FindItem = nil, FindEsp = true, FindAuto = false,
    AutoStack = false, AutoDropJunk = false, JunkItems = {}, AutoDrone = false,
    FarmLoot = false, LootKinds = { "Common", "Uncommon", "Rare", "Medical", "Present" },
    FarmAirdrops = false,
    FarmPlants = false, PlantKinds = { "Blueberry", "Strawberry", "Potato", "Arctic Fruit", "Crimson" },
    FarmItems = false,
    FarmResources = false, ResourceKinds = { "Trees", "Stone", "Coal", "Copper Ore", "Iron Ore" },
    FarmZombies = false, ZombieKinds = "All", HoverHeight = 9, FarmWeapon = "Best I have",
    ReviveTeammates = false,
    -- travel
    TravelMode = "Fly", FlySpeed = 70, CruiseHeight = 0, TeleportStep = 0, FarmRadius = 3000,
    SafetyHealth = 30, DayOnly = false,
    -- survival
    AutoEat = false, EatBelow = 45, AutoDrink = false, DrinkBelow = 45, AutoHeal = false, HealBelow = 40,
    InfStamina = false, AutoSkipKnocked = false, AutoReviveDeath = false, AutoNextNight = false,
    AutoCraft = false, CraftRecipe = nil, CraftDelay = 0.6,
    -- movement
    Speed = false, SpeedValue = 32, Fly = false, GameFlySpeed = 40, InfJump = false, Noclip = false,
    JumpBoost = false, JumpPowerValue = 70, LowGravity = false, GravityValue = 100, TapTeleport = false,
    CarSpeed = false, CarMaxSpeed = 150, CarAccel = 80, CarFly = false, CarFlySpeed = 120,
    AntiDeath = false, AntiDeathAt = 25, AntiDeathResume = 60, AntiDeathHeight = 70, AntiDeathReturn = true,
    ThirdPerson = false,
    -- visuals
    ZombieEsp = false, ZombieChams = true, Tracers = false, EspHealth = true, EspDistance = true,
    PlayerEsp = false,
    LootEsp = false, AirdropEsp = false, PlantEsp = false, ItemEsp = false,
    ResourceEsp = false, EspResourceKinds = { "Coal", "Copper Ore", "Iron Ore", "Charged Ore" },
    EspRange = 600, EspMax = 60, EspTextSize = 11, EspShrink = true, EspMinSize = 6, EspCompact = false,
    Fullbright = false, NoFog = false, NoBlur = false, InstantPrompts = false,
    -- misc
    AntiAfk = true,
}

local function notify(text, dur)
    pcall(function()
        Library:Notify({ Title = "The Game", Content = text, Duration = dur or 4 })
    end)
end

local Connections, Cleanups = {}, {}
local function bind(signal, fn)
    local c = signal:Connect(fn)
    table.insert(Connections, c)
    return c
end
local function onCleanup(fn)
    table.insert(Cleanups, fn)
end

--// Basics \\--
local function now()
    return os.clock()
end
local function cam()
    return Workspace.CurrentCamera
end
local function char()
    return LocalPlayer.Character
end
local function hum()
    local c = char()
    return c and c:FindFirstChildOfClass("Humanoid")
end
local function root()
    local c = char()
    return c and c:FindFirstChild("HumanoidRootPart")
end
local function data()
    return LocalPlayer:FindFirstChild("Data")
end
local function dataValue(name)
    local d = data()
    local v = d and d:FindFirstChild(name)
    return v and v.Value
end
local function charStat(name)
    local d = data()
    local c = d and d:FindFirstChild("Character")
    local v = c and c:FindFirstChild(name)
    return v and v.Value
end
local function knocked()
    return dataValue("Knocked") == true
end
local function aliveChar()
    local h = hum()
    return h ~= nil and h.Health > 0 and root() ~= nil and not knocked()
end
local function waitFor(fn, timeout)
    local t0 = now()
    while now() - t0 < timeout do
        if fn() then
            return true
        end
        task.wait(0.05)
    end
    return fn() and true or false
end
local function screenCenter()
    local c = cam()
    local vp = c and c.ViewportSize or Vector2.new(800, 600)
    return Vector2.new(vp.X / 2, vp.Y / 2)
end
local function gameConfig()
    return ReplicatedStorage:FindFirstChild("GameConfiguration")
end
local function timeObj()
    local m = ReplicatedStorage:FindFirstChild("Modules")
    return m and m:FindFirstChild("Time")
end
local function timeState()
    local t = timeObj()
    return t and t:GetAttribute("state")
end

--// Game modules and remotes \\--
local Net = ReplicatedStorage:WaitForChild("Network", 15)
local function remote(folder, name)
    local f = Net and Net:FindFirstChild(folder)
    return f and f:FindFirstChild(name)
end
local function fire(folder, name, ...)
    local r = remote(folder, name)
    if r then
        r:FireServer(...)
        return true
    end
    return false
end
local function invoke(folder, name, ...)
    local r = remote(folder, name)
    if not r then
        return nil
    end
    local args = table.pack(...)
    local ok, res = pcall(function()
        return r:InvokeServer(table.unpack(args, 1, args.n))
    end)
    if ok then
        return res
    end
    return nil
end

local function req(inst)
    if not inst then
        return nil
    end
    local ok, res = pcall(require, inst)
    if ok then
        return res
    end
    return nil
end

local ModPaths = {
    General = function()
        return ReplicatedStorage.Modules.ToolHandlers.Utils.General
    end,
    Deflection = function()
        return ReplicatedStorage.Modules.ToolHandlers.Gun.deflection
    end,
    Gun = function()
        return ReplicatedStorage.Modules.ToolHandlers.Gun
    end,
    Melee = function()
        return ReplicatedStorage.Modules.ToolHandlers.Melee
    end,
    InventoryHelper = function()
        return ReplicatedStorage.Modules.Items.InventoryHelper
    end,
    Recipes = function()
        return ReplicatedStorage.Modules.Items.CraftingRecipes
    end,
    MenuHandler = function()
        return LocalPlayer.PlayerGui.Menu.MenuHandler
    end,
    ShopConfig = function()
        return ReplicatedStorage.Modules.Shop.Config
    end,
}
local ModCache = {}
local function mod(key)
    local c = ModCache[key]
    if c and (c.value or now() - c.at < 5) then
        return c.value or nil
    end
    local ok, inst = pcall(ModPaths[key])
    local value = ok and inst and req(inst) or false
    ModCache[key] = { value = value, at = now() }
    return value or nil
end

-- the game's own animation helper ("use", "reload", "inspect")
local function playAnim(name)
    local g = mod("General")
    if g and g.playAnimation then
        pcall(g.playAnimation, name)
    end
end

-- item templates in ReplicatedStorage.Items (read only)
local ItemCache = {}
local function itemInfo(name)
    local c = ItemCache[name]
    if c then
        return c
    end
    local folder = ReplicatedStorage:FindFirstChild("Items")
    local it = folder and folder:FindFirstChild(name)
    c = {
        cfg = it and req(it:FindFirstChild("Config")),
        gun = it and req(it:FindFirstChild("GunConfig")),
        melee = it and req(it:FindFirstChild("MeleeConfig")),
        extract = it and req(it:FindFirstChild("ExtractConfig")),
        food = it and req(it:FindFirstChild("FoodConfig")),
        water = it and req(it:FindFirstChild("WaterConfig")),
    }
    if it then
        ItemCache[name] = c
    end
    return c
end

--// Your items, toolbar and the tool in your hand \\--
local Inv = { warned = {} }
function Inv.owned()
    local list = {}
    for _, folderName in ipairs({ "Toolbar", "Inventory" }) do
        local folder = LocalPlayer:FindFirstChild(folderName)
        if folder then
            for _, c in ipairs(folder:GetChildren()) do
                table.insert(list, c)
            end
        end
    end
    return list
end
function Inv.count(item)
    local c = item:FindFirstChild("Count")
    return c and c.Value or 1
end
function Inv.total(name)
    local n = 0
    for _, it in ipairs(Inv.owned()) do
        if it.Name == name then
            n += Inv.count(it)
        end
    end
    return n
end
function Inv.slot(item)
    local idx = item:FindFirstChild("Index")
    return idx and idx.Value
end
function Inv.freeSlot()
    local tb = LocalPlayer:FindFirstChild("Toolbar")
    if not tb then
        return nil
    end
    local used = {}
    for _, c in ipairs(tb:GetChildren()) do
        local s = Inv.slot(c)
        if s then
            used[s] = true
        end
    end
    local size = dataValue("ToolbarSize") or 9
    for i = 1, size do
        if not used[i] then
            return i
        end
    end
    return nil
end
-- puts an inventory item in a free toolbar slot (what dragging it there does) and gives the slot
function Inv.toToolbar(item)
    local tb = LocalPlayer:FindFirstChild("Toolbar")
    if not tb or not item or not item.Parent then
        return nil
    end
    if item.Parent == tb then
        return Inv.slot(item)
    end
    local slot = Inv.freeSlot()
    if not slot then
        if not Inv.warned.full or now() - Inv.warned.full > 30 then
            Inv.warned.full = now()
            notify("Your toolbar is full: free a slot so the script can hold " .. item.Name, 5)
        end
        return nil
    end
    local name = item.Name
    fire("Items", "MoveItem", item, "Toolbar", slot)
    local got = nil
    waitFor(function()
        for _, c in ipairs(tb:GetChildren()) do
            if c.Name == name and Inv.slot(c) == slot then
                got = c
                return true
            end
        end
        return false
    end, 2)
    return got and slot or nil
end
function Inv.equipped()
    return dataValue("Equipped") or 0
end

-- the tool model in your hand (Camera.VM), like the game's getInfo()
local function vmModel()
    local c = cam()
    local vm = c and c:FindFirstChild("VM")
    local tool = vm and vm:FindFirstChildWhichIsA("Tool")
    return tool and tool:FindFirstChildWhichIsA("Model")
end
local function toolInfo()
    local model = vmModel()
    if not model then
        return nil
    end
    local cfg = req(model:FindFirstChild("Config"))
    if type(cfg) ~= "table" then
        return nil
    end
    local handler
    if cfg.class == "tool" and cfg.toolType then
        handler = ReplicatedStorage.Modules.ToolHandlers:FindFirstChild(cfg.toolType)
    elseif cfg.class == "consumable" and cfg.consumableModule then
        handler = ReplicatedStorage.Modules.Items.ConsumableHandlers:FindFirstChild(cfg.consumableModule)
    end
    return cfg, model, handler
end

function Inv.equip(slot)
    if not slot then
        return false
    end
    if Inv.equipped() ~= slot then
        fire("Items", "EquipItem", slot)
        if not waitFor(function()
            return Inv.equipped() == slot
        end, 2) then
            return false
        end
    end
    if slot == 0 then
        return true
    end
    waitFor(function()
        return vmModel() ~= nil
    end, 1.5)
    task.wait(0.15)
    return vmModel() ~= nil
end
function Inv.hold(item)
    local slot = Inv.toToolbar(item)
    if not slot then
        return false
    end
    return Inv.equip(slot)
end
function Inv.holding(name)
    local tb = LocalPlayer:FindFirstChild("Toolbar")
    if not tb then
        return false
    end
    local e = Inv.equipped()
    for _, c in ipairs(tb:GetChildren()) do
        if Inv.slot(c) == e then
            return c.Name == name
        end
    end
    return false
end

-- best tool / weapon you own, by the game's own numbers
function Inv.bestExtractor(kind)
    local best, bestScore
    for _, it in ipairs(Inv.owned()) do
        local info = itemInfo(it.Name)
        local ex = info.extract
        if ex and type(ex.allowedTypes) == "table" and table.find(ex.allowedTypes, kind) then
            local rate = info.cfg and info.cfg.useRate or 1
            local score = (ex.damage or 1) / math.max(rate, 0.1)
            if not bestScore or score > bestScore then
                best, bestScore = it, score
            end
        end
    end
    return best
end
function Inv.bestWeapon()
    local best, bestScore
    for _, it in ipairs(Inv.owned()) do
        local info = itemInfo(it.Name)
        local cfg = info.cfg
        if cfg and cfg.class == "tool" then
            local dmg
            if cfg.toolType == "Gun" and info.gun then
                dmg = info.gun.damage
            elseif cfg.toolType == "Melee" and info.melee then
                dmg = info.melee.damage
            elseif cfg.toolType == "Extractor" and info.extract then
                dmg = info.extract.enemyDamage
            end
            if dmg then
                local score = dmg / math.max(cfg.useRate or 1, 0.1)
                if not bestScore or score > bestScore then
                    best, bestScore = it, score
                end
            end
        end
    end
    return best
end

--// Zombies and enemy players \\--
local Zombies = { list = {}, at = 0 }
function Zombies.refresh()
    if now() - Zombies.at < 0.12 then
        return Zombies.list
    end
    Zombies.at = now()
    local out = {}
    local folder = Workspace:FindFirstChild("Enemies")
    if folder then
        for _, m in ipairs(folder:GetChildren()) do
            local conf = m:FindFirstChild("Configuration")
            local cv = m:FindFirstChild("ClientModel")
            if conf and cv then
                local hp = conf:GetAttribute("Health") or 0
                if hp > 0 then
                    table.insert(out, {
                        kind = "zombie", server = m, client = cv.Value, hit = m, conf = conf, name = m.Name,
                        hp = hp, max = conf:GetAttribute("MaxHealth") or hp, boss = m.Name:find("Boss") ~= nil,
                    })
                end
            end
        end
    end
    Zombies.list = out
    return out
end

local Targets = { list = {}, at = 0 }
local function isEnemyPlayer(p)
    return p ~= LocalPlayer and p.Team ~= LocalPlayer.Team
end
function Targets.refresh()
    if now() - Targets.at < 0.12 then
        return Targets.list
    end
    Targets.at = now()
    local out = {}
    if Settings.TargetZombies then
        for _, e in ipairs(Zombies.refresh()) do
            table.insert(out, e)
        end
    end
    if Settings.TargetPlayers then
        for _, p in ipairs(Players:GetPlayers()) do
            if isEnemyPlayer(p) then
                local c = p.Character
                local h = c and c:FindFirstChildOfClass("Humanoid")
                if h and h.Health > 0 and c:FindFirstChild("HumanoidRootPart") then
                    table.insert(out, { kind = "player", server = c, client = c, hit = c, name = p.Name, hp = h.Health, max = h.MaxHealth, player = p })
                end
            end
        end
    end
    Targets.list = out
    return out
end
local PartOrder = {
    Head = { "Head", "UpperTorso", "Torso", "HumanoidRootPart" },
    Torso = { "UpperTorso", "Torso", "HumanoidRootPart", "Head" },
    Root = { "HumanoidRootPart", "LowerTorso", "Torso", "Head" },
}
local function firstPart(model, names)
    for _, n in ipairs(names) do
        local p = model:FindFirstChild(n)
        if p and p:IsA("BasePart") then
            return p
        end
    end
    return nil
end
function Targets.part(e, which)
    local c = e.client
    if c and c.Parent then
        local p = firstPart(c, PartOrder[which or "Head"] or PartOrder.Head)
        if p then
            return p
        end
    end
    return e.server and e.server.Parent and firstPart(e.server, PartOrder.Root) or nil
end
function Targets.rootPos(e)
    local s = e.server
    if s and s.Parent then
        local p = s:FindFirstChild("HumanoidRootPart")
        if p then
            return p.Position
        end
        local ok, cf = pcall(s.GetPivot, s)
        if ok then
            return cf.Position
        end
    end
    local p = Targets.part(e, "Root")
    return p and p.Position
end
function Targets.alive(e)
    if not e or not e.server or not e.server.Parent then
        return false
    end
    if e.kind == "zombie" then
        local hp = e.conf and e.conf.Parent and e.conf:GetAttribute("Health") or 0
        e.hp = hp
        return hp > 0
    end
    local h = e.server:FindFirstChildOfClass("Humanoid")
    return h ~= nil and h.Health > 0
end
function Targets.dist(e)
    local r = root()
    local p = Targets.rootPos(e)
    if not r or not p then
        return math.huge
    end
    return (p - r.Position).Magnitude
end
local VisParams = RaycastParams.new()
VisParams.FilterType = Enum.RaycastFilterType.Exclude
function Targets.visible(e, pos, origin)
    VisParams.FilterDescendantsInstances = { cam(), char(), Workspace:FindFirstChild("Temporal") }
    local r = Workspace:Raycast(origin, pos - origin, VisParams)
    if not r then
        return true
    end
    local inst = r.Instance
    return (e.client ~= nil and inst:IsDescendantOf(e.client)) or (e.server ~= nil and inst:IsDescendantOf(e.server))
end
-- best target: o = { fov = pixels or nil, maxDist, visible, part }
function Targets.best(o)
    local c, r = cam(), root()
    if not c or not r then
        return nil
    end
    local center = Targets.center and Targets.center() or screenCenter()
    local cands = {}
    for _, e in ipairs(Targets.refresh()) do
        local part = Targets.part(e, o.part)
        if part then
            local pos = part.Position
            local dist = (pos - r.Position).Magnitude
            if dist <= o.maxDist then
                local sp, on = c:WorldToViewportPoint(pos)
                local sd = on and (Vector2.new(sp.X, sp.Y) - center).Magnitude or 1e5
                if not o.fov or (on and sd <= o.fov) then
                    local key
                    local pr = Settings.TargetPriority
                    if pr == "Closest to you" then
                        key = dist
                    elseif pr == "Lowest health" then
                        key = e.hp * 10 + dist / 100
                    elseif pr == "Bosses first" then
                        key = (e.boss and 0 or 1e7) + dist
                    else
                        key = o.fov and sd or (sd + dist)
                    end
                    table.insert(cands, { e = e, key = key, pos = pos })
                end
            end
        end
    end
    table.sort(cands, function(a, b)
        return a.key < b.key
    end)
    local origin = c.CFrame.Position
    for i, cand in ipairs(cands) do
        if i > 8 then
            break
        end
        if not o.visible or Targets.visible(cand.e, cand.pos, origin) then
            return cand.e
        end
    end
    return nil
end
-- every target within range of you, nearest first
function Targets.near(range)
    local out = {}
    for _, e in ipairs(Targets.refresh()) do
        local d = Targets.dist(e)
        if d <= range then
            table.insert(out, { e = e, d = d })
        end
    end
    table.sort(out, function(a, b)
        return a.d < b.d
    end)
    local list = {}
    for i, v in ipairs(out) do
        list[i] = v.e
    end
    return list
end
-- is this part on a target (crosshair check)
function Targets.owner(inst)
    if not inst then
        return nil
    end
    for _, e in ipairs(Targets.refresh()) do
        if (e.client and inst:IsDescendantOf(e.client)) or (e.server and inst:IsDescendantOf(e.server)) then
            return e
        end
    end
    return nil
end

--// Shooting and swinging through the game's own handlers \\--
local Shoot = { busyUntil = 0 }
local ToolAction = function(...)
    fire("Items", "ToolAction", ...)
end
-- the same steps as Core.ToolControls onClick, for the tool in your hand
function Shoot.click(pos)
    local cfg, model, handler = toolInfo()
    if not (cfg and model and handler) or cfg.class ~= "tool" then
        return false
    end
    if now() < Shoot.busyUntil then
        return false
    end
    local rate = cfg.useRate or 0.2
    Shoot.busyUntil = now() + (rate > 0.4 and rate + 0.1 or rate)
    local h = req(handler)
    if type(h) ~= "table" or type(h.onClick) ~= "function" then
        return false
    end
    if h.autoplayUseAnimation then
        playAnim("use")
    end
    local res = table.pack(pcall(h.onClick, model, pos or screenCenter()))
    if not res[1] then
        return false
    end
    ToolAction("click", table.unpack(res, 2, res.n))
    return res[2]
end

-- silent aim: the gun's spread function hands back the direction to the target
local Silent = { forced = nil }
function Silent.target()
    if Silent.forced and Targets.alive(Silent.forced) then
        return Silent.forced
    end
    if not Settings.SilentAim then
        return nil
    end
    if Settings.SilentChance < 100 and math.random(1, 100) > Settings.SilentChance then
        return nil
    end
    return Targets.best({ fov = Settings.SilentFOV, maxDist = Settings.SilentDistance, visible = Settings.SilentVisible, part = Settings.AimPart })
end

local Orig = Genv.__TheGameOrig or {}
Genv.__TheGameOrig = Orig
local Hooked = {}
local function installHooks()
    local D = mod("Deflection")
    if D and type(D.getRandom) == "function" and D.getRandom ~= Hooked.getRandom then
        if not Orig.getRandom then
            Orig.getRandom = D.getRandom
        end
        local original = Orig.getRandom
        D.getRandom = function(origin, aim, dist, speed, defl)
            if alive() then
                local ok, t = true, Silent.shot
                if not t then
                    ok, t = pcall(Silent.target)
                end
                if ok and t then
                    local part = Targets.part(t, Settings.AimPart)
                    if part and typeof(origin) == "Vector3" then
                        return (part.Position - origin).Unit
                    end
                end
                if Settings.NoSpread and typeof(origin) == "Vector3" and typeof(aim) == "Vector3" and (aim - origin).Magnitude > 0 then
                    return (aim - origin).Unit
                end
            end
            return original(origin, aim, dist, speed, defl)
        end
        Hooked.getRandom = D.getRandom
    end
    -- The gun first casts a ray from the middle of the screen and cancels the shot when it hits
    -- nothing (sky) or lands over 500 studs out. With a silent aim target, the camera faces the
    -- target for just that call, then goes straight back (same frame, nothing visible), so the shot
    -- always goes and the spread function above sends it at the target.
    local G = mod("Gun")
    if G and type(G.onClick) == "function" and G.onClick ~= Hooked.gunClick then
        if not Orig.gunClick then
            Orig.gunClick = G.onClick
        end
        local original = Orig.gunClick
        G.onClick = function(p1, p2)
            if not alive() then
                return original(p1, p2)
            end
            local ok, t = pcall(Silent.target)
            local part = ok and t and Targets.part(t, Settings.AimPart)
            local c = Workspace.CurrentCamera
            if not part or not c then
                return original(p1, p2)
            end
            local saved = c.CFrame
            Silent.shot = t
            c.CFrame = CFrame.lookAt(saved.Position, part.Position)
            local res = table.pack(pcall(original, p1, p2))
            c.CFrame = saved
            Silent.shot = nil
            if not res[1] then
                error(res[2], 0)
            end
            return table.unpack(res, 2, res.n)
        end
        Hooked.gunClick = G.onClick
    end
    local Mel = mod("Melee")
    if Mel and type(Mel.onClick) == "function" and Mel.onClick ~= Hooked.meleeClick then
        if not Orig.meleeClick then
            Orig.meleeClick = Mel.onClick
        end
        local original = Orig.meleeClick
        -- your own swings: when the game finds nothing in front of you, hit the nearest target in reach
        Mel.onClick = function(p1, p2)
            local r = original(p1, p2)
            if r == nil and alive() and Settings.SilentMelee then
                local list = Targets.near(math.min(Settings.AuraRange, 19))
                if list[1] then
                    return list[1].hit
                end
            end
            return r
        end
        Hooked.meleeClick = Mel.onClick
    end
end
local function removeHooks()
    local D = ModCache.Deflection and ModCache.Deflection.value
    if D and Orig.getRandom then
        D.getRandom = Orig.getRandom
    end
    local Mel = ModCache.Melee and ModCache.Melee.value
    if Mel and Orig.meleeClick then
        Mel.onClick = Orig.meleeClick
    end
    local G = ModCache.Gun and ModCache.Gun.value
    if G and Orig.gunClick then
        G.onClick = Orig.gunClick
    end
end
onCleanup(removeHooks)

-- infinite ammo: the gun keeps its ammo in a table local to the Gun module
local Ammo = { tbl = nil, tried = 0 }
function Ammo.find()
    if Ammo.tbl or now() - Ammo.tried < 3 then
        return Ammo.tbl
    end
    Ammo.tried = now()
    local G = mod("Gun")
    local getups = (debug and debug.getupvalues) or getupvalues
    if not G or type(getups) ~= "function" then
        return nil
    end
    for _, fname in ipairs({ "onClick", "onEquip" }) do
        local fn = (fname == "onClick" and Orig.gunClick) or G[fname]
        if type(fn) == "function" then
            local ok, ups = pcall(getups, fn)
            if ok and type(ups) == "table" then
                for _, v in pairs(ups) do
                    if type(v) == "table" then
                        for _, st in pairs(v) do
                            if type(st) == "table" and st.currentAmmo ~= nil and st.magAmmo ~= nil then
                                Ammo.tbl = v
                                return v
                            end
                        end
                    end
                end
            end
        end
    end
    return nil
end
function Ammo.step()
    local t = Ammo.find()
    if not t then
        return
    end
    for _, st in pairs(t) do
        if type(st) == "table" and type(st.magAmmo) == "number" and type(st.currentAmmo) == "number" and st.currentAmmo < st.magAmmo then
            st.currentAmmo = st.magAmmo
        end
    end
end

-- weapon mods: the copies of Config / GunConfig inside the tool in your hand
local Patched = setmetatable({}, { __mode = "k" })
local function applyPatch(p)
    if p.gun then
        p.gun.recoilIntensity = Settings.NoRecoil and 0 or p.recoil
        if p.reload then
            p.gun.reloadTime = Settings.FastReload and p.reload * Settings.ReloadScale or p.reload
        end
    end
    if p.cfg and p.useRate then
        local scale = 1
        if p.isGun and Settings.RapidFire then
            scale = Settings.RapidScale
        elseif not p.isGun and Settings.FastMelee then
            scale = Settings.MeleeScale
        end
        p.cfg.useRate = p.useRate / math.max(scale, 0.1)
    end
end
local function patchHeld()
    local model = vmModel()
    if not model then
        return
    end
    local p = Patched[model]
    if not p then
        local cfg = req(model:FindFirstChild("Config"))
        if type(cfg) ~= "table" or cfg.class ~= "tool" then
            return
        end
        local gun = req(model:FindFirstChild("GunConfig"))
        p = { cfg = cfg, useRate = cfg.useRate, isGun = cfg.toolType == "Gun" }
        if type(gun) == "table" then
            p.gun, p.recoil, p.reload = gun, gun.recoilIntensity, gun.reloadTime
        end
        Patched[model] = p
    end
    applyPatch(p)
end
-- the game's camera shake (explosions, hits): switch off its listener
local function setNoShake(on)
    local r = remote("Utils", "CameraShake")
    if not r or typeof(getconnections) ~= "function" then
        if on then
            notify("Your executor can't switch off game listeners (no getconnections)", 3)
        end
        return
    end
    local ok, conns = pcall(getconnections, r.OnClientEvent)
    for _, c in ipairs(ok and conns or {}) do
        pcall(on and c.Disable or c.Enable, c)
    end
end
onCleanup(function()
    if Settings.NoCameraShake then
        setNoShake(false)
    end
end)
local function reapplyPatches()
    for _, p in pairs(Patched) do
        applyPatch(p)
    end
end
onCleanup(function()
    for _, p in pairs(Patched) do
        if p.gun then
            p.gun.recoilIntensity = p.recoil
            p.gun.reloadTime = p.reload
        end
        if p.cfg and p.useRate then
            p.cfg.useRate = p.useRate
        end
    end
end)

--// Travel: fly or teleport to a spot and hold there \\--
local Mover = { goal = nil, hold = nil, saved = nil, platform = nil }
local function setNoclip(on)
    local c = char()
    if not c then
        return
    end
    if on then
        Mover.saved = Mover.saved or {}
        for _, p in ipairs(c:GetDescendants()) do
            if p:IsA("BasePart") then
                if Mover.saved[p] == nil then
                    Mover.saved[p] = p.CanCollide
                end
                p.CanCollide = false
            end
        end
    elseif Mover.saved then
        for p, v in pairs(Mover.saved) do
            if p.Parent then
                p.CanCollide = v
            end
        end
        Mover.saved = nil
    end
end
function Mover.busy()
    return Mover.goal ~= nil or Mover.hold ~= nil
end
local function flatLook(r)
    local look = r.CFrame.LookVector
    local flat = Vector3.new(look.X, 0, look.Z)
    if flat.Magnitude < 0.01 then
        flat = Vector3.new(0, 0, -1)
    end
    return flat.Unit
end
bind(RunService.Heartbeat, function(dt)
    local r = root()
    if not r then
        return
    end
    local target = Mover.goal or Mover.hold
    if not target then
        return
    end
    local pos = r.Position
    local newPos = target
    if Mover.goal then
        if Settings.TravelMode == "Fly" then
            local diff = Mover.goal - pos
            local step = Settings.FlySpeed * dt
            if diff.Magnitude > step then
                newPos = pos + diff.Unit * step
            else
                Mover.reached = true
            end
        else
            local diff = Mover.goal - pos
            local stepLen = Settings.TeleportStep
            if stepLen > 0 and diff.Magnitude > stepLen then
                if now() >= (Mover.nextHop or 0) then
                    Mover.nextHop = now() + 0.08
                    newPos = pos + diff.Unit * stepLen
                else
                    newPos = pos
                end
            else
                Mover.reached = true
            end
        end
    end
    local look = Mover.face and Vector3.new(Mover.face.X - newPos.X, 0, Mover.face.Z - newPos.Z) or flatLook(r)
    if look.Magnitude < 0.01 then
        look = flatLook(r)
    end
    r.CFrame = CFrame.lookAt(newPos, newPos + look.Unit)
    r.AssemblyLinearVelocity = Vector3.zero
    r.AssemblyAngularVelocity = Vector3.zero
end)
bind(RunService.Stepped, function()
    if Mover.goal or Mover.hold or Settings.Noclip then
        setNoclip(true)
        local h = hum()
        if h and (Mover.goal or Mover.hold) and not h.PlatformStand then
            Mover.platform = true
            h.PlatformStand = true
        end
    elseif Mover.saved then
        setNoclip(false)
    end
end)
function Mover.release()
    local wasBusy = Mover.busy()
    Mover.goal, Mover.hold, Mover.face = nil, nil, nil
    if wasBusy then
        local r = root()
        if r then
            r.CFrame = r.CFrame + Vector3.new(0, 2, 0)
        end
    end
    if Mover.platform then
        Mover.platform = nil
        local h = hum()
        if h then
            h.PlatformStand = false
        end
    end
    if not Settings.Noclip then
        setNoclip(false)
    end
end
local function moveTo(goal, timeout)
    Mover.reached = false
    Mover.goal = goal
    local ok = waitFor(function()
        return Mover.reached or not alive() or not root()
    end, timeout)
    Mover.goal = nil
    return ok and Mover.reached
end
-- flies (or teleports) to goal and keeps you there until the next move or release()
function Mover.go(goal, cancel)
    local r = root()
    if not r or not goal then
        return false
    end
    Mover.hold = nil
    local start = r.Position
    local dist = (goal - start).Magnitude
    local function speedTime(d)
        return Settings.TravelMode == "Fly" and d / math.max(Settings.FlySpeed, 5) + 3 or (Settings.TeleportStep > 0 and d / Settings.TeleportStep * 0.1 + 2 or 1.5)
    end
    local points = { goal }
    if Settings.TravelMode == "Fly" and Settings.CruiseHeight > 0 and dist > 40 then
        local y = math.max(start.Y, goal.Y) + Settings.CruiseHeight
        points = { Vector3.new(start.X, y, start.Z), Vector3.new(goal.X, y, goal.Z), goal }
    end
    local last = start
    for _, p in ipairs(points) do
        if cancel and cancel() then
            Mover.hold = root() and root().Position
            return false
        end
        if not moveTo(p, speedTime((p - last).Magnitude)) then
            Mover.hold = root() and root().Position
            return false
        end
        last = p
    end
    Mover.hold = goal
    return true
end
-- a spot next to pos, on your side of it
local function besideSpot(pos, gap, up)
    local r = root()
    local from = r and r.Position or pos + Vector3.new(gap, 0, 0)
    local flat = Vector3.new(from.X - pos.X, 0, from.Z - pos.Z)
    if flat.Magnitude < 0.1 then
        flat = Vector3.new(1, 0, 0)
    end
    return pos + flat.Unit * gap + Vector3.new(0, up or 1.5, 0)
end

--// Prompts \\--
local function promptPos(prompt)
    local p = prompt and prompt.Parent
    if not p then
        return nil
    end
    if p:IsA("Attachment") then
        return p.WorldPosition
    elseif p:IsA("BasePart") then
        return p.Position
    end
    local m = p:FindFirstAncestorWhichIsA("Model")
    if m then
        local ok, cf = pcall(m.GetPivot, m)
        return ok and cf.Position or nil
    end
    return nil
end
local function findPrompt(model)
    local main = model:FindFirstChild("Main")
    local p = main and main:FindFirstChildOfClass("ProximityPrompt")
    return p or model:FindFirstChildWhichIsA("ProximityPrompt", true)
end
local function triggerPrompt(prompt)
    if not prompt or not prompt.Parent then
        return false
    end
    if typeof(fireproximityprompt) == "function" then
        if pcall(fireproximityprompt, prompt) then
            return true
        end
    end
    local hold = prompt.HoldDuration
    pcall(function()
        prompt:InputHoldBegin()
    end)
    task.wait(hold + 0.05)
    pcall(function()
        prompt:InputHoldEnd()
    end)
    return true
end

--// What's around: loot, ores, plants, items, airdrops \\--
local Index = { loot = {}, resources = {}, plants = {}, at = 0, byModel = {}, grid = {}, pending = {}, dirty = true, started = false }
local KindCache = setmetatable({}, { __mode = "k" })
local NameCfg = {}
local function title(s)
    return (tostring(s):gsub("(%a)([%w']*)", function(a, b)
        return a:upper() .. b
    end))
end
local PlantLabels = { ["Arctic Fruit Plant"] = "Arctic Fruit", ["Crimson Plant"] = "Crimson" }
local function spawnedKind(m)
    local k = KindCache[m]
    if k ~= nil then
        return k or nil
    end
    local res = nil
    if not m:FindFirstChild("LootConfig") and not m:FindFirstChild("Config") then
        return nil -- not loaded yet; looked at again later
    end
    if m:FindFirstChild("LootConfig") then
        local label = m.Name:gsub("Loot$", "")
        res = { kind = "loot", label = label ~= "" and label or "Loot" }
    else
        local cfg = NameCfg[m.Name]
        if cfg == nil then
            cfg = req(m:FindFirstChild("Config")) or false
            NameCfg[m.Name] = cfg
        end
        if type(cfg) == "table" then
            if cfg.handlerModule == "Tree" then
                res = { kind = "resource", label = "Trees", handler = "Tree", display = title(cfg.displayName or "tree") }
            elseif cfg.handlerModule == "Ore" then
                res = { kind = "resource", label = cfg.displayName or m.Name, handler = "Ore", display = cfg.displayName or m.Name }
            elseif cfg.handlerModule == "Plant" then
                local t = title(cfg.displayName or m.Name)
                res = { kind = "plant", label = PlantLabels[t] or t }
            elseif cfg.handlerModule == "Loot" then
                res = { kind = "loot", label = "Medical" }
            end
        end
    end
    KindCache[m] = res or false
    return res
end
local function modelPos(m)
    local main = m:FindFirstChild("Main")
    if main and main:IsA("BasePart") then
        return main.Position
    end
    local ok, cf = pcall(m.GetPivot, m)
    return ok and cf.Position or nil
end
-- The map's crates, ores and plants are kept in a live index: one scan at the start (spread over
-- frames), then only what spawns or goes away. Entries sit in a 64-stud grid so "what's in reach"
-- looks at a few squares instead of the whole map.
local CELL = 64
local function cellOf(pos)
    return math.floor(pos.X / CELL) * 65536 + math.floor(pos.Z / CELL)
end
function Index.add(m)
    if Index.byModel[m] or not m:IsA("Model") then
        return
    end
    local k = spawnedKind(m)
    local pos = k and modelPos(m)
    if not k or not pos then
        if KindCache[m] == nil or (k and not pos) then
            Index.pending[m] = true -- streamed in without its parts yet
        end
        return
    end
    Index.pending[m] = nil
    local e = { model = m, kind = k.kind, label = k.label, pos = pos, handler = k.handler, display = k.display, cell = cellOf(pos) }
    Index.byModel[m] = e
    local g = Index.grid[e.cell]
    if not g then
        g = {}
        Index.grid[e.cell] = g
    end
    g[m] = e
    Index.dirty = true
end
function Index.remove(m)
    Index.pending[m] = nil
    local e = Index.byModel[m]
    if not e then
        return
    end
    Index.byModel[m] = nil
    local g = Index.grid[e.cell]
    if g then
        g[m] = nil
    end
    Index.dirty = true
end
function Index.start()
    if Index.started then
        return
    end
    local sp = Workspace:FindFirstChild("Spawned")
    if not sp then
        return
    end
    Index.started = true
    bind(sp.ChildAdded, function(m)
        task.delay(0.3, function()
            if m.Parent == sp then
                Index.add(m)
            end
        end)
    end)
    bind(sp.ChildRemoved, Index.remove)
    task.spawn(function()
        for i, m in ipairs(sp:GetChildren()) do
            if not alive() then
                return
            end
            Index.add(m)
            if i % 300 == 0 then
                task.wait()
            end
        end
        -- things that streamed in without their config or parts: try again now and then
        while alive() do
            task.wait(2)
            for m in pairs(Index.pending) do
                if m.Parent == sp then
                    Index.add(m)
                else
                    Index.pending[m] = nil
                end
            end
        end
    end)
end
function Index.scan(_force)
    Index.start()
    if not Index.dirty then
        return
    end
    Index.dirty = false
    local loot, res, plants = {}, {}, {}
    for m, e in pairs(Index.byModel) do
        if m.Parent then
            if e.kind == "loot" then
                table.insert(loot, e)
            elseif e.kind == "resource" then
                table.insert(res, e)
            elseif e.kind == "plant" then
                table.insert(plants, e)
            end
        end
    end
    Index.loot, Index.resources, Index.plants = loot, res, plants
end
-- entries of one kind within radius of pos
function Index.near(kind, pos, radius)
    Index.start()
    local out = {}
    local x0, x1 = math.floor((pos.X - radius) / CELL), math.floor((pos.X + radius) / CELL)
    local z0, z1 = math.floor((pos.Z - radius) / CELL), math.floor((pos.Z + radius) / CELL)
    for cx = x0, x1 do
        for cz = z0, z1 do
            local g = Index.grid[cx * 65536 + cz]
            if g then
                for m, e in pairs(g) do
                    if e.kind == kind and m.Parent and (e.pos - pos).Magnitude <= radius then
                        table.insert(out, e)
                    end
                end
            end
        end
    end
    return out
end
function Index.lootReady(e)
    local m = e.model
    if not m.Parent then
        return false
    end
    local inv = m:FindFirstChild("Inventory")
    if inv and #inv:GetChildren() == 0 then
        return false
    end
    local p = findPrompt(m)
    return p ~= nil and p.Enabled
end
function Index.resourceHealth(e)
    local m = e.model
    if not m.Parent then
        return 0
    end
    local conf = e.conf
    if not conf or conf.Parent ~= m then
        conf = m:FindFirstChildWhichIsA("Configuration")
        e.conf = conf
    end
    return conf and conf:GetAttribute("Health") or 0
end
function Index.plantReady(e)
    if not e.model.Parent then
        return false
    end
    local p = findPrompt(e.model)
    return p ~= nil and p.Enabled
end
function Index.airdrops()
    local out, seen = {}, {}
    for _, inst in ipairs(CollectionService:GetTagged("AirdropMarker")) do
        if inst:IsDescendantOf(Workspace) then
            local m = inst:FindFirstAncestorWhichIsA("Model")
            if m and not seen[m] then
                seen[m] = true
                local prompt = m:FindFirstChildWhichIsA("ProximityPrompt", true)
                local pos = prompt and promptPos(prompt) or modelPos(m)
                if pos then
                    table.insert(out, { model = m, prompt = prompt, pos = pos, label = (inst.Name == "Your airdrop") and "Your drop" or "Airdrop" })
                end
            end
        end
    end
    return out
end
function Index.items()
    if Index.itemsCache and now() - Index.itemsAt < 0.3 then
        return Index.itemsCache
    end
    local out = {}
    local folder = Workspace:FindFirstChild("Items")
    if folder then
        for _, m in ipairs(folder:GetChildren()) do
            local ok, cf = pcall(m.GetPivot, m)
            if ok then
                table.insert(out, { model = m, pos = cf.Position, label = m.Name })
            end
        end
    end
    Index.itemsCache, Index.itemsAt = out, now()
    return out
end
function Index.revivePrompts()
    if Index.reviveCache and now() - Index.reviveAt < 0.5 then
        return Index.reviveCache
    end
    local out = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= LocalPlayer and p.Character then
            for _, d in ipairs(p.Character:GetDescendants()) do
                if d:IsA("ProximityPrompt") and d.Enabled and (d.ActionText:lower():find("revive") or d.ObjectText:lower():find("revive")) then
                    local pos = promptPos(d)
                    if pos then
                        table.insert(out, { prompt = d, pos = pos, label = p.Name, model = p.Character })
                    end
                end
            end
        end
    end
    Index.reviveCache, Index.reviveAt = out, now()
    return out
end

--// Loot window \\--
-- The game opens a crate with OpenItemUI("Loot", crate); opening its menu unequips your tool.
local Loot = { opened = nil, page = nil, byScript = nil, lastSlot = 0, fullUntil = 0 }
local function menu()
    return mod("MenuHandler")
end
local function menuOpen()
    local mh = menu()
    return mh ~= nil and mh.enabled == true
end
-- close the page like the game's own back button (close, then disable so touch controls come back);
-- with a page name it only closes when that page is the one showing
local function closeMenu(page)
    local mh = menu()
    if not mh then
        return
    end
    if page and mh.curPage ~= page then
        return
    end
    if mh.close and mh.curPage ~= "" then
        pcall(mh.close)
    end
    if mh.disable and mh.enabled and mh.curPage == "" then
        pcall(mh.disable)
    end
end
-- the game's Take All for one crate; false when nothing moved (full inventory)
function Loot.take(m)
    local inv = m and m.Parent and m:FindFirstChild("Inventory")
    if not inv or #inv:GetChildren() == 0 then
        return true
    end
    local before = #inv:GetChildren()
    fire("Items", "TakeAll", m, inv)
    waitFor(function()
        return not inv.Parent or #inv:GetChildren() < before
    end, 1.5)
    local moved = not inv.Parent or #inv:GetChildren() < before
    if not moved then
        Loot.fullUntil = now() + 15
    end
    return moved
end
-- put back what you were holding before a crate's menu took it away
function Loot.reEquip(slot)
    if Settings.ReEquip and slot and slot > 0 then
        Loot.pending = slot
        task.delay(0.25, function()
            if Loot.pending == slot then
                Loot.pending = nil
            end
            if alive() and not menuOpen() and Inv.equipped() == 0 then
                fire("Items", "EquipItem", slot)
            end
        end)
    end
end
do
    local r = remote("Items", "OpenItemUI")
    if r then
        bind(r.OnClientEvent, function(page, obj)
            Loot.page, Loot.opened = page, obj
            -- a crate you opened yourself: take everything
            if page == "Loot" and Settings.AutoTakeAll and obj and Loot.byScript ~= obj then
                local slot = Loot.lastSlot
                task.spawn(function()
                    task.wait(0.1)
                    if not Loot.take(obj) then
                        notify("Inventory full: the crate kept its items", 3)
                        return
                    end
                    if Settings.LootClose then
                        task.wait(0.1)
                        closeMenu("Loot")
                        Loot.reEquip(slot)
                    end
                end)
            end
        end)
    end
end
-- remember the slot in your hand while no menu is open
task.spawn(function()
    while alive() do
        if not menuOpen() then
            local e = Inv.equipped()
            if e and e > 0 then
                Loot.lastSlot = e
            end
        end
        task.wait(0.2)
    end
end)
local function isJunk(name)
    return Settings.JunkItems and table.find(Settings.JunkItems, name) ~= nil
end

--// Survival: eat, drink, heal \\--
local Survival = { next = {}, warned = {} }
local function consumable(info)
    return info.cfg and info.cfg.class == "consumable" and info.cfg.consumableModule
end
local Scores = {
    hunger = function(info)
        return consumable(info) and info.food and info.food.hunger
    end,
    thirst = function(info)
        if not consumable(info) then
            return nil
        end
        return (info.water and info.water.thirst) or (info.food and info.food.thirst)
    end,
    health = function(info)
        return consumable(info) and info.food and info.food.health
    end,
}
function Survival.best(stat)
    local best, bs
    for _, it in ipairs(Inv.owned()) do
        local s = Scores[stat](itemInfo(it.Name))
        if type(s) == "number" and s > 0 and (not bs or s > bs) then
            best, bs = it, s
        end
    end
    return best
end
-- the same steps as Core.ConsumableControls onClick, for the item in your hand
function Survival.consumeHeld()
    local cfg, model, handler = toolInfo()
    if not cfg or cfg.class ~= "consumable" then
        return false
    end
    local h = handler and req(handler)
    local args = { n = 0 }
    if type(h) == "table" then
        if h.autoplayUseAnimation then
            playAnim("use")
        end
        if type(h.onConsume) == "function" then
            local res = table.pack(pcall(h.onConsume, model, screenCenter()))
            if res[1] then
                args = table.pack(table.unpack(res, 2, res.n))
            end
        end
        local anims = model:FindFirstChild("Animations")
        local use = anims and anims:FindFirstChild("use")
        if h.autoplayUseAnimation and use then
            local hm = hum()
            local ok, track = pcall(function()
                return hm:LoadAnimation(use)
            end)
            task.wait(0.1)
            task.wait(ok and track and math.min(track.Length, 3) or 0.5)
        end
    end
    fire("Items", "Consume", table.unpack(args, 1, args.n))
    return true, cfg.consumeRate
end
function Survival.use(item)
    local prev = Inv.equipped()
    if not Inv.hold(item) then
        return false
    end
    local ok, rate = Survival.consumeHeld()
    task.wait(math.clamp((rate or 1) * 0.5, 0.3, 2))
    if prev ~= Inv.equipped() then
        Inv.equip(prev)
    end
    return ok
end
-- every stat that is low right now, most urgent first
function Survival.needs()
    local out = {}
    if not aliveChar() then
        return out
    end
    local h = hum()
    if Settings.AutoHeal and h and h.MaxHealth > 0 and h.Health / h.MaxHealth * 100 < Settings.HealBelow then
        table.insert(out, "health")
    end
    local hunger = charStat("Hunger")
    if Settings.AutoEat and hunger and hunger < Settings.EatBelow then
        table.insert(out, "hunger")
    end
    local thirst = charStat("Thirst")
    if Settings.AutoDrink and thirst and thirst < Settings.DrinkBelow then
        table.insert(out, "thirst")
    end
    return out
end
-- a low stat you have something for, so a farm job should stop and let you eat
function Survival.due()
    for _, stat in ipairs(Survival.needs()) do
        if now() >= (Survival.next[stat] or 0) and Survival.best(stat) then
            return true
        end
    end
    return false
end
function Survival.step()
    for _, stat in ipairs(Survival.needs()) do
        if now() >= (Survival.next[stat] or 0) then
            Survival.next[stat] = now() + 1.5
            local item = Survival.best(stat)
            if item then
                Survival.use(item)
                return true
            end
            -- nothing for this one: look again in a few seconds, and try the next need now
            Survival.next[stat] = now() + 5
            if not Survival.warned[stat] or now() - Survival.warned[stat] > 90 then
                Survival.warned[stat] = now()
                local what = stat == "health" and "medicine" or stat == "hunger" and "food" or "drinks"
                notify("No " .. what .. " in your inventory", 4)
            end
        end
    end
    return false
end

--// Find an item: which crates (their contents are on your side), drops and airdrops have it \\--
local Finder = { results = {}, at = 0, status = "Pick an item" }
local function countIn(inv, want)
    local n = 0
    for _, it in ipairs(inv:GetChildren()) do
        if it.Name == want then
            local c = it:FindFirstChild("Count")
            n += c and c.Value or 1
        end
    end
    return n
end
function Finder.scan(force)
    if not force and now() - Finder.at < 1 then
        return Finder.results
    end
    Finder.at = now()
    local want = Settings.FindItem
    local out = {}
    local r = root()
    if not want or want == "" or not r then
        Finder.results, Finder.status = out, want and "Waiting for your character" or "Pick an item"
        return out
    end
    local my = r.Position
    Index.scan(false)
    for _, e in ipairs(Index.loot) do
        local inv = e.model.Parent and e.model:FindFirstChild("Inventory")
        local n = inv and countIn(inv, want) or 0
        if n > 0 then
            table.insert(out, { kind = "loot", e = e, pos = e.pos, count = n, where = e.label .. " crate", d = (e.pos - my).Magnitude })
        end
    end
    for _, e in ipairs(Index.airdrops()) do
        local inv = e.model:FindFirstChild("Inventory", true)
        local n = inv and countIn(inv, want) or 0
        if n > 0 then
            table.insert(out, { kind = "airdrop", e = e, pos = e.pos, count = n, where = e.label, d = (e.pos - my).Magnitude })
        end
    end
    for _, e in ipairs(Index.items()) do
        if e.label == want then
            table.insert(out, { kind = "item", e = e, pos = e.pos, count = 1, where = "on the ground", d = (e.pos - my).Magnitude })
        end
    end
    table.sort(out, function(a, b)
        return a.d < b.d
    end)
    Finder.results = out
    if #out == 0 then
        Finder.status = ("No %s anywhere loaded right now"):format(want)
    else
        local total = 0
        for _, f in ipairs(out) do
            total += f.count
        end
        Finder.status = ("%d %s in %d place%s; nearest: %s, %dm"):format(total, want, #out, #out == 1 and "" or "s", out[1].where, math.floor(out[1].d))
    end
    return out
end

--// Farms \\--
local Farm = { status = "Idle", skip = setmetatable({}, { __mode = "k" }), forceAura = nil, camTarget = nil, manual = false, pausedUntil = {} }
local function farmsOn()
    return Settings.FarmLoot or Settings.FarmAirdrops or Settings.FarmPlants or Settings.FarmItems or Settings.FarmResources or Settings.FarmZombies or Settings.ReviveTeammates or Settings.FindAuto
end
local function skipped(obj)
    local t = obj and Farm.skip[obj]
    return t ~= nil and now() < t
end
local function skipFor(obj, secs)
    if obj then
        Farm.skip[obj] = now() + secs
    end
end
local function paused(cat)
    return now() < (Farm.pausedUntil[cat] or 0)
end
function Farm.pick()
    local r = root()
    if not r then
        return nil
    end
    local my = r.Position
    local radius = Settings.FarmRadius
    local best, bestKey
    local function consider(job, key)
        if key <= radius and (not bestKey or key < bestKey) then
            best, bestKey = job, key
        end
    end
    local function d(pos)
        return (pos - my).Magnitude
    end
    if Settings.FarmAirdrops or Settings.ReviveTeammates or Settings.FarmLoot or Settings.FarmResources or Settings.FarmPlants then
        Index.scan(false)
    end
    -- the item you're hunting for comes right after airdrops and revives
    if Settings.FindAuto then
        for _, f in ipairs(Finder.scan(false)) do
            local obj = f.e.model
            if obj and not skipped(obj) then
                consider({ kind = f.kind, e = f.e, find = true }, f.d - 5e5)
            end
        end
    end
    -- airdrops and knocked teammates come first
    if Settings.FarmAirdrops then
        for _, e in ipairs(Index.airdrops()) do
            if e.prompt and not skipped(e.model) then
                consider({ kind = "airdrop", e = e }, d(e.pos) - 1e6)
            end
        end
    end
    if Settings.ReviveTeammates then
        for _, e in ipairs(Index.revivePrompts()) do
            if not skipped(e.prompt) then
                consider({ kind = "revive", e = e }, d(e.pos) - 1e6)
            end
        end
    end
    if Settings.FarmLoot and not paused("loot") then
        for _, e in ipairs(Index.loot) do
            if table.find(Settings.LootKinds, e.label) and not skipped(e.model) and Index.lootReady(e) then
                consider({ kind = "loot", e = e }, d(e.pos))
            end
        end
    end
    if Settings.FarmPlants then
        for _, e in ipairs(Index.plants) do
            if table.find(Settings.PlantKinds, e.label) and not skipped(e.model) and Index.plantReady(e) then
                consider({ kind = "plant", e = e }, d(e.pos))
            end
        end
    end
    if Settings.FarmItems and not paused("items") then
        for _, e in ipairs(Index.items()) do
            if not skipped(e.model) and not isJunk(e.label) then
                consider({ kind = "item", e = e }, d(e.pos))
            end
        end
    end
    if Settings.FarmResources and not paused("resources") then
        for _, e in ipairs(Index.resources) do
            if table.find(Settings.ResourceKinds, e.label) and not skipped(e.model) and not paused("tool:" .. e.handler) and Index.resourceHealth(e) > 0 then
                consider({ kind = "resource", e = e }, d(e.pos))
            end
        end
    end
    if Settings.FarmZombies then
        for _, z in ipairs(Zombies.refresh()) do
            local ok = Settings.ZombieKinds == "All" or (Settings.ZombieKinds == "Bosses only" and z.boss) or (Settings.ZombieKinds == "Normal only" and not z.boss)
            local pos = ok and Targets.rootPos(z)
            if pos and not skipped(z.server) then
                consider({ kind = "zombie", e = z }, d(pos))
            end
        end
    end
    return best
end

local function stillOn(kind)
    if not alive() or not aliveChar() or Farm.manual then
        return false
    end
    if Survival.due() then
        return false
    end
    if kind == "zombie" then
        return Settings.FarmZombies
    elseif kind == "resource" then
        return Settings.FarmResources
    end
    return true
end

local Jobs = {}
function Jobs.airdrop(job)
    local e = job.e
    Farm.status = "Going to the " .. e.label:lower()
    if not Mover.go(besideSpot(e.pos, 3, 1.5)) then
        skipFor(e.model, 4)
        return
    end
    Loot.opened, Loot.byScript = nil, e.model
    triggerPrompt(e.prompt)
    waitFor(function()
        return not e.model.Parent or Loot.opened == e.model
    end, 1.5)
    Loot.byScript = nil
    local inv = e.model.Parent and e.model:FindFirstChild("Inventory")
    if inv and #inv:GetChildren() > 0 then
        fire("Items", "TakeAll", e.model, inv)
        waitFor(function()
            return not inv.Parent or #inv:GetChildren() == 0
        end, 1.5)
        closeMenu("Loot")
    elseif Loot.opened == e.model then
        closeMenu("Loot")
    end
    skipFor(e.model, 3)
end
function Jobs.revive(job)
    local e = job.e
    Farm.status = "Reviving " .. e.label
    if Mover.go(besideSpot(e.pos, 2.5, 1)) then
        triggerPrompt(e.prompt)
        task.wait(0.3)
    end
    skipFor(e.prompt, 5)
end
function Jobs.loot(job)
    local e = job.e
    local m = e.model
    local prompt = findPrompt(m)
    local pos = prompt and promptPos(prompt) or e.pos
    Farm.status = "Looting " .. e.label:lower() .. " crate"
    if not Mover.go(besideSpot(pos, 3, 1.5), function()
        return not Settings.FarmLoot and not (job.find and (Settings.FindAuto or job.once))
    end) then
        skipFor(m, 5)
        return
    end
    Loot.opened, Loot.byScript = nil, m
    triggerPrompt(prompt)
    waitFor(function()
        return Loot.opened == m or not m.Parent
    end, 1.5)
    Loot.byScript = nil
    local inv = m:FindFirstChild("Inventory")
    if inv and m.Parent then
        local before = #inv:GetChildren()
        fire("Items", "TakeAll", m, inv)
        waitFor(function()
            return not inv.Parent or #inv:GetChildren() < before or #inv:GetChildren() == 0
        end, 1.5)
        task.wait(0.15)
        if inv.Parent and #inv:GetChildren() >= before and before > 0 then
            Farm.pausedUntil.loot = now() + 30
            notify("Loot didn't move into your inventory (full?): loot farm waits 30 s", 5)
        end
    end
    if Loot.opened == m then
        closeMenu("Loot")
    end
    skipFor(m, 4)
end
function Jobs.plant(job)
    local e = job.e
    local prompt = findPrompt(e.model)
    Farm.status = "Picking " .. e.label:lower()
    if prompt and Mover.go(besideSpot(promptPos(prompt) or e.pos, 3, 1.5), function()
        return not Settings.FarmPlants
    end) then
        triggerPrompt(prompt)
        task.wait(0.25)
        if Loot.opened == e.model then
            closeMenu("Loot")
        end
    end
    skipFor(e.model, 8)
end
function Jobs.item(job)
    local e = job.e
    Farm.status = "Picking up " .. e.label
    if not Mover.go(e.pos + Vector3.new(0, 3, 0), function()
        return not Settings.FarmItems and not (job.find and (Settings.FindAuto or job.once))
    end) then
        skipFor(e.model, 5)
        return
    end
    local res = invoke("Items", "PickupItem", e.model)
    if res == false then
        Farm.pausedUntil.items = now() + 20
        notify("Inventory full: item pickup waits 20 s", 4)
    end
    skipFor(e.model, 3)
end
function Jobs.resource(job)
    local e = job.e
    local m = e.model
    local tool = Inv.bestExtractor(e.handler)
    if not tool then
        Farm.pausedUntil["tool:" .. e.handler] = now() + 30
        notify(("No tool for %s (rock, %s)"):format(e.handler == "Tree" and "trees" or "ore", e.handler == "Tree" and "axe" or "pickaxe"), 4)
        return
    end
    if not Inv.holding(tool.Name) and not Inv.hold(tool) then
        skipFor(m, 5)
        return
    end
    Farm.status = ("Mining %s"):format(e.display or e.label)
    if not Mover.go(besideSpot(e.pos, 3.5, 1), function()
        return not Settings.FarmResources
    end) then
        skipFor(m, 5)
        return
    end
    Mover.face = e.pos
    local t0 = now()
    while stillOn("resource") and m.Parent and Index.resourceHealth(e) > 0 and now() - t0 < 25 do
        local cfg = toolInfo()
        if not cfg or cfg.toolType ~= "Extractor" then
            if not Inv.hold(tool) then
                break
            end
            cfg = toolInfo()
        end
        playAnim("use")
        ToolAction("click", m, false)
        task.wait(math.max(cfg and cfg.useRate or 0.85, 0.1) + 0.03)
    end
    Mover.face = nil
    skipFor(m, Index.resourceHealth(e) > 0 and 6 or 2)
end
function Jobs.zombie(job)
    local z = job.e
    if Settings.FarmWeapon == "Best I have" then
        local w = Inv.bestWeapon()
        if w and not Inv.holding(w.Name) then
            Inv.hold(w)
        end
    end
    local pos = Targets.rootPos(z)
    if not pos then
        return
    end
    Farm.status = "Fighting " .. z.name
    local above = Vector3.new(0, Settings.HoverHeight, 0)
    if not Mover.go(pos + above, function()
        return not Settings.FarmZombies
    end) then
        skipFor(z.server, 3)
        return
    end
    Farm.forceAura = z
    local t0 = now()
    while stillOn("zombie") and Targets.alive(z) and now() - t0 < 30 do
        pos = Targets.rootPos(z)
        if not pos then
            break
        end
        Mover.hold = pos + above
        Mover.face = pos
        local cfg = toolInfo()
        Farm.camTarget = (cfg and cfg.toolType == "Gun") and z or nil
        task.wait(0.1)
    end
    Farm.forceAura, Farm.camTarget, Mover.face = nil, nil, nil
    if Targets.alive(z) then
        skipFor(z.server, 4)
    end
end

-- one worker does the moving and the equipping, so nothing fights over your hands
local Worker = {}
function Worker.step()
    if Farm.manual then
        task.wait(0.2)
        return
    end
    if not aliveChar() then
        Farm.status = knocked() and "Knocked" or "Waiting for your character"
        if Mover.busy() then
            Mover.release()
        end
        task.wait(0.5)
        return
    end
    if Survival.step() then
        return
    end
    if not farmsOn() then
        if Mover.busy() then
            Mover.release()
        end
        Farm.status = "Idle"
        task.wait(0.25)
        return
    end
    local h, r = hum(), root()
    local low = Settings.SafetyHealth > 0 and h.MaxHealth > 0 and h.Health / h.MaxHealth * 100 < Settings.SafetyHealth
    if low or Worker.resting then
        Worker.resting = h.Health / math.max(h.MaxHealth, 1) * 100 < math.min(Settings.SafetyHealth + 25, 95)
        if Worker.resting then
            Farm.status = "Low health: waiting up high"
            if not Mover.busy() or not Worker.restSpot then
                Worker.restSpot = r.Position + Vector3.new(0, 80, 0)
                Mover.go(Worker.restSpot)
            end
            task.wait(0.5)
            return
        end
        Worker.restSpot = nil
    end
    if Settings.DayOnly and timeState() == "night" then
        Farm.status = "Night: waiting up high"
        if not Worker.nightSpot then
            Worker.nightSpot = r.Position + Vector3.new(0, 80, 0)
            Mover.go(Worker.nightSpot)
        end
        task.wait(0.5)
        return
    end
    Worker.nightSpot = nil
    local job = Farm.pick()
    if not job then
        Farm.status = "Nothing to farm in range"
        if Mover.busy() then
            Mover.release()
        end
        task.wait(0.4)
        return
    end
    local fn = Jobs[job.kind]
    if fn then
        local ok, err = pcall(fn, job)
        if not ok then
            Farm.status = "Error: " .. tostring(err)
            task.wait(0.5)
        end
    end
end
task.spawn(function()
    while alive() do
        local ok = pcall(Worker.step)
        if not ok then
            task.wait(0.5)
        end
        task.wait(0.03)
    end
end)
onCleanup(function()
    Mover.release()
end)

--// Manual teleports \\--
local function travelTo(pos)
    if not pos then
        notify("Couldn't find that", 3)
        return
    end
    task.spawn(function()
        Farm.manual = true
        Mover.release()
        local ok = Mover.go(pos + Vector3.new(0, 3, 0))
        task.wait(0.2)
        Mover.release()
        Farm.manual = false
        if not ok then
            notify("Travel was cut short", 3)
        end
    end)
end
local function nearestOf(list, ok)
    local r = root()
    if not r then
        return nil
    end
    local best, bd
    for _, e in ipairs(list) do
        if not ok or ok(e) then
            local d = (e.pos - r.Position).Magnitude
            if not bd or d < bd then
                best, bd = e, d
            end
        end
    end
    return best
end
local function mapPos(path)
    local inst = Workspace
    for _, name in ipairs(path) do
        inst = inst and inst:FindFirstChild(name)
    end
    if not inst then
        return nil
    end
    if inst:IsA("BasePart") then
        return inst.Position
    end
    local ok, cf = pcall(inst.GetPivot, inst)
    return ok and cf.Position or nil
end

--// Combat loops \\--
local Aura = { next = 0, equipAt = 0 }
-- best thing to swing: a melee weapon or an axe/pickaxe, by the game's damage per second
function Aura.bestMelee()
    local best, bestScore
    for _, it in ipairs(Inv.owned()) do
        local info = itemInfo(it.Name)
        local cfg = info.cfg
        if cfg and cfg.class == "tool" then
            local dmg = (cfg.toolType == "Melee" and info.melee and info.melee.damage)
                or (cfg.toolType == "Extractor" and info.extract and info.extract.enemyDamage)
            if dmg then
                local score = dmg / math.max(cfg.useRate or 1, 0.1)
                if not bestScore or score > bestScore then
                    best, bestScore = it, score
                end
            end
        end
    end
    return best
end
-- empty hands with a zombie in reach: pull out the best melee (only while no farm owns your hands)
function Aura.autoEquip()
    if not Settings.AuraEquip or Aura.equipping or now() < Aura.equipAt or farmsOn() then
        return
    end
    if #Targets.near(Settings.AuraRange) == 0 then
        return
    end
    local best = Aura.bestMelee()
    if not best then
        return
    end
    Aura.equipping = true
    Aura.equipAt = now() + 2
    task.spawn(function()
        pcall(Inv.hold, best)
        Aura.equipping = false
    end)
end
function Aura.step()
    local forced = Farm.forceAura
    if not (Settings.KillAura or Settings.GunAura or forced) or not aliveChar() or now() < Aura.next then
        return
    end
    local cfg = toolInfo()
    if not cfg or cfg.class ~= "tool" then
        if Settings.KillAura and not forced then
            Aura.autoEquip()
        end
        return
    end
    local tt = cfg.toolType
    if tt == "Melee" or tt == "Extractor" then
        if not (Settings.KillAura or forced) then
            return
        end
        local list = Targets.near(forced and 19 or Settings.AuraRange)
        if forced and Targets.alive(forced) and Targets.dist(forced) <= 19 then
            table.insert(list, 1, forced)
        end
        if #list == 0 then
            return
        end
        Aura.next = now() + math.max(cfg.useRate or 1, 0.1)
        playAnim("use")
        local n = Settings.AuraAll and #list or 1
        for i = 1, n do
            if tt == "Extractor" then
                ToolAction("click", list[i].hit, true)
            else
                ToolAction("click", list[i].hit)
            end
        end
    elseif tt == "Gun" then
        if not (Settings.GunAura or forced) then
            return
        end
        local t = (forced and Targets.alive(forced) and forced)
            or Targets.best({ maxDist = Settings.GunAuraRange, visible = true, part = Settings.AimPart })
        if not t then
            return
        end
        Aura.next = now() + 0.05
        Silent.forced = t
        pcall(Shoot.click, screenCenter())
        Silent.forced = nil
    end
end

local Trigger = { since = nil }
local TriggerParams = RaycastParams.new()
TriggerParams.FilterType = Enum.RaycastFilterType.Exclude
function Trigger.step()
    if not Settings.Triggerbot or not aliveChar() then
        Trigger.since = nil
        return
    end
    local cfg = toolInfo()
    if not cfg or (cfg.toolType ~= "Gun" and cfg.toolType ~= "Melee") then
        return
    end
    local c = cam()
    local center = screenCenter()
    local ray = c:ViewportPointToRay(center.X, center.Y)
    TriggerParams.FilterDescendantsInstances = { c, char(), Workspace:FindFirstChild("Temporal") }
    local hit = Workspace:Raycast(ray.Origin, ray.Direction * 1000, TriggerParams)
    local e = hit and Targets.owner(hit.Instance)
    if e and cfg.toolType == "Melee" and Targets.dist(e) > 19 then
        e = nil
    end
    if not e then
        Trigger.since = nil
        return
    end
    Trigger.since = Trigger.since or now()
    if now() - Trigger.since >= Settings.TriggerDelay / 1000 then
        Shoot.click(center)
    end
end

--// Hands-on farming: you walk around yourself, these only act on what's in reach (never move you) \\--
local Near = { status = "Off", done = setmetatable({}, { __mode = "k" }), swingAt = 0, swapBack = nil, idleAt = 0, itemsUntil = 0, toolWarn = {} }
local function nearAny()
    return Settings.NearLoot or Settings.NearAirdrops or Settings.NearPlants or Settings.NearItems or Settings.NearResources or Settings.NearRevive
end
local function recently(obj)
    local t = obj and Near.done[obj]
    return t ~= nil and now() < t
end
local function inReach(prompt, my)
    local pos = promptPos(prompt)
    return pos ~= nil and (pos - my).Magnitude <= (prompt.MaxActivationDistance or 10) - 0.25
end
-- open a crate or airdrop in reach, take everything, close it and give your tool back
function Near.open(m, prompt, what)
    local slot = Inv.equipped()
    if not slot or slot == 0 then
        slot = Loot.lastSlot
    end
    Near.done[m] = now() + 4
    Near.status = "Opening " .. what
    Loot.opened, Loot.byScript = nil, m
    triggerPrompt(prompt)
    waitFor(function()
        return Loot.opened == m or not m.Parent
    end, 1.2)
    Loot.byScript = nil
    if m.Parent and Loot.opened == m then
        if not Loot.take(m) then
            notify("Inventory full: crates in reach wait 15 s", 3)
        end
        closeMenu("Loot")
    elseif menuOpen() then
        closeMenu("Loot")
    end
    Loot.reEquip(slot)
end
-- the extractor in your hand, if it can break this kind ("Tree" / "Ore")
local function heldExtractor(kind)
    local cfg, model = toolInfo()
    if not cfg or cfg.toolType ~= "Extractor" or not model then
        return nil
    end
    local ex = itemInfo(model.Name).extract
    if ex and type(ex.allowedTypes) == "table" and not table.find(ex.allowedTypes, kind) then
        return nil
    end
    return cfg
end
function Near.mine(my)
    local target, td
    for _, e in ipairs(Index.near("resource", my, Settings.MineReach)) do
        if table.find(Settings.ResourceKinds, e.label) then
            local d = (e.pos - my).Magnitude
            if (not td or d < td) and Index.resourceHealth(e) > 0 then
                target, td = e, d
            end
        end
    end
    if not target then
        -- nothing left in reach: give back what you held before
        if Near.swapBack ~= nil and now() - Near.idleAt > 1.5 then
            local back = Near.swapBack
            Near.swapBack = nil
            if Inv.equipped() ~= back and not menuOpen() then
                fire("Items", "EquipItem", back)
            end
        end
        return false
    end
    Near.idleAt = now()
    local cfg = heldExtractor(target.handler)
    if not cfg then
        if not Settings.NearSwitchTool or farmsOn() then
            Near.status = ("Hold an %s for that %s"):format(target.handler == "Tree" and "axe" or "pickaxe", target.display or target.label)
            return false
        end
        local tool = Inv.bestExtractor(target.handler)
        if not tool then
            if not Near.toolWarn[target.handler] or now() - Near.toolWarn[target.handler] > 60 then
                Near.toolWarn[target.handler] = now()
                notify(("No tool for %s in your inventory"):format(target.handler == "Tree" and "trees" or "ore"), 3)
            end
            return false
        end
        if Near.swapBack == nil then
            -- a crate's window may have just taken your tool; remember the one coming back
            Near.swapBack = Loot.pending or Inv.equipped() or 0
        end
        Near.status = "Taking out " .. tool.Name
        Inv.hold(tool)
        return true
    end
    if now() < Near.swingAt or now() < Aura.next then
        return true
    end
    local rate = math.max(cfg.useRate or 0.85, 0.1) + 0.03
    Near.swingAt = now() + rate
    Aura.next = Near.swingAt
    Near.status = ("Mining %s"):format(target.display or target.label)
    playAnim("use")
    ToolAction("click", target.model, false)
    return true
end
function Near.step()
    if not nearAny() then
        Near.status = "Off"
        return
    end
    if not aliveChar() or Farm.manual then
        return
    end
    local r = root()
    if not r then
        return
    end
    local my = r.Position
    Index.scan(false)
    Near.status = "Nothing in reach"
    local mine = menuOpen()
    -- airdrops and knocked teammates first
    if Settings.NearAirdrops and not mine then
        for _, e in ipairs(Index.airdrops()) do
            if e.prompt and e.prompt.Enabled and not recently(e.model) and inReach(e.prompt, my) then
                Near.open(e.model, e.prompt, e.label:lower())
                return
            end
        end
    end
    if Settings.NearRevive then
        for _, e in ipairs(Index.revivePrompts()) do
            if not recently(e.prompt) and inReach(e.prompt, my) then
                Near.done[e.prompt] = now() + 5
                Near.status = "Reviving " .. e.label
                triggerPrompt(e.prompt)
                return
            end
        end
    end
    if Settings.NearLoot and not mine and now() >= Loot.fullUntil then
        for _, e in ipairs(Index.near("loot", my, 30)) do
            if table.find(Settings.LootKinds, e.label) and not recently(e.model) and Index.lootReady(e) then
                local prompt = findPrompt(e.model)
                if prompt and inReach(prompt, my) then
                    Near.open(e.model, prompt, e.label:lower() .. " crate")
                    return
                end
            end
        end
    end
    if Settings.NearPlants then
        local n = 0
        for _, e in ipairs(Index.near("plant", my, 30)) do
            if table.find(Settings.PlantKinds, e.label) and not recently(e.model) and Index.plantReady(e) then
                local prompt = findPrompt(e.model)
                if prompt and inReach(prompt, my) then
                    Near.done[e.model] = now() + 3
                    Near.status = "Picking " .. e.label:lower()
                    triggerPrompt(prompt)
                    n += 1
                    if n >= 3 then
                        break
                    end
                end
            end
        end
    end
    if Settings.NearItems and now() >= Near.itemsUntil then
        local n = 0
        for _, e in ipairs(Index.items()) do
            if not recently(e.model) and not isJunk(e.label) and (e.pos - my).Magnitude <= Settings.PickupRange then
                Near.done[e.model] = now() + 2
                Near.status = "Picking up " .. e.label
                if invoke("Items", "PickupItem", e.model) == false then
                    Near.itemsUntil = now() + 10
                    notify("Inventory full: item pickup waits 10 s", 3)
                    break
                end
                n += 1
                if n >= 4 then
                    break
                end
            end
        end
    end
    if Settings.NearResources then
        Near.mine(my)
    elseif Near.swapBack ~= nil then
        Near.swapBack = nil
    end
end
task.spawn(function()
    while alive() do
        pcall(Near.step)
        task.wait(0.12)
    end
end)

--// Inventory helpers: stack, drop junk, call your drone \\--
local Bag = { status = "", droneAt = 0 }
-- merge two part-stacks of the same item, the way dragging one onto the other does
function Bag.stackOnce()
    local groups = {}
    for _, it in ipairs(Inv.owned()) do
        local cfg = itemInfo(it.Name).cfg
        local max = cfg and tonumber(cfg.maxStack)
        local c = it:FindFirstChild("Count")
        if max and max > 1 and c and c.Value < max then
            groups[it.Name] = groups[it.Name] or {}
            table.insert(groups[it.Name], it)
        end
    end
    for _, list in pairs(groups) do
        if #list >= 2 then
            table.sort(list, function(a, b)
                return a.Count.Value > b.Count.Value
            end)
            fire("Items", "MergeItems", list[#list], list[1])
            return true
        end
    end
    return false
end
function Bag.dropJunkOnce()
    for _, it in ipairs(Inv.owned()) do
        if isJunk(it.Name) then
            fire("Items", "DropItem", it)
            return it.Name
        end
    end
    return nil
end
-- the shop drone: once its timer is up and you have a kit equipped
function Bag.droneReady()
    local stats = LocalPlayer:FindFirstChild("Stats")
    local last = stats and stats:FindFirstChild("LastDroneCall")
    if not last then
        return false, "No drone data"
    end
    local cfg = mod("ShopConfig")
    local interval = (cfg and cfg.droneInterval) or 600
    local left = last.Value + interval - os.time()
    if left > 0 then
        return false, ("Drone in %d:%02d"):format(math.floor(left / 60), math.floor(left % 60))
    end
    local kit = false
    local shop = LocalPlayer:FindFirstChild("ShopItems")
    for _, c in ipairs(shop and shop:GetChildren() or {}) do
        local eq, ty = c:FindFirstChild("Equipped"), c:FindFirstChild("Type")
        if eq and ty and eq.Value and ty.Value == "Kit" then
            kit = true
            break
        end
    end
    if not kit then
        return false, "Equip a kit in the shop first"
    end
    return true, "Drone ready"
end
task.spawn(function()
    while alive() do
        pcall(function()
            if Settings.AutoDropJunk and not menuOpen() then
                local name = Bag.dropJunkOnce()
                if name then
                    Bag.status = "Dropped " .. name
                end
            end
            if Settings.AutoStack and not menuOpen() then
                Bag.stackOnce()
            end
            if Settings.AutoDrone and now() >= Bag.droneAt then
                local ok, why = Bag.droneReady()
                Bag.status = why
                if ok then
                    Bag.droneAt = now() + 30
                    fire("Shop", "CallDrone")
                    notify("Called your drone: the drop gets marked like an airdrop", 4)
                end
            end
        end)
        task.wait(0.6)
    end
end)

--// Aimbot (camera) and FOV circles \\--
-- Everything on screen (FOV circles, ESP labels, tracers) is drawn in our own ScreenGui that ignores
-- the top bar inset, so a point from WorldToViewportPoint lands exactly where it should and the
-- middle of the screen is the real middle (the executor's Drawing library is shifted on some phones).
local OverlayGui
pcall(function()
    OverlayGui = Instance.new("ScreenGui")
    OverlayGui.Name = HttpService:GenerateGUID(false)
    OverlayGui.IgnoreGuiInset = true
    OverlayGui.ResetOnSpawn = false
    OverlayGui.DisplayOrder = 999
    OverlayGui.Parent = (typeof(gethui) == "function" and gethui()) or game:GetService("CoreGui")
end)
onCleanup(function()
    if OverlayGui then
        OverlayGui:Destroy()
    end
end)
local HasDrawing = OverlayGui ~= nil
-- a small object that takes Drawing-style properties and moves a GUI element
local function overlayObject(kind)
    local inst, stroke
    local v = { Visible = false }
    if kind == "Text" then
        inst = Instance.new("TextLabel")
        inst.BackgroundTransparency = 1
        inst.AnchorPoint = Vector2.new(0.5, 1)
        inst.Font = Enum.Font.GothamBold
        inst.TextStrokeTransparency = 0.35
        inst.TextColor3 = Color3.fromRGB(255, 255, 255)
        inst.Size = UDim2.fromOffset(400, 16)
    elseif kind == "Line" then
        inst = Instance.new("Frame")
        inst.BorderSizePixel = 0
        inst.AnchorPoint = Vector2.new(0.5, 0.5)
        inst.BackgroundTransparency = 0.25
    else -- Circle
        inst = Instance.new("Frame")
        inst.BackgroundTransparency = 1
        inst.AnchorPoint = Vector2.new(0.5, 0.5)
        local corner = Instance.new("UICorner")
        corner.CornerRadius = UDim.new(1, 0)
        corner.Parent = inst
        stroke = Instance.new("UIStroke")
        stroke.Thickness = 1.5
        stroke.Transparency = 0.2
        stroke.Parent = inst
    end
    inst.Visible = false
    inst.Parent = OverlayGui
    local function placeLine()
        local a, b = v.From, v.To
        if not a or not b then
            return
        end
        local d = b - a
        inst.Position = UDim2.fromOffset((a.X + b.X) / 2, (a.Y + b.Y) / 2)
        inst.Size = UDim2.fromOffset(d.Magnitude, v.Thickness or 1)
        inst.Rotation = math.deg(math.atan2(d.Y, d.X))
    end
    local obj = {}
    function obj.Remove()
        pcall(inst.Destroy, inst)
    end
    return setmetatable(obj, {
        __index = v,
        __newindex = function(_, k, val)
            v[k] = val
            if k == "Visible" then
                inst.Visible = val
            elseif k == "Color" then
                if kind == "Text" then
                    inst.TextColor3 = val
                elseif stroke then
                    stroke.Color = val
                else
                    inst.BackgroundColor3 = val
                end
            elseif k == "Text" then
                inst.Text = val
            elseif k == "Size" then
                inst.TextSize = val
                inst.Size = UDim2.fromOffset(400, val + 4)
            elseif k == "Position" then
                inst.Position = UDim2.fromOffset(val.X, val.Y)
            elseif k == "Radius" then
                inst.Size = UDim2.fromOffset(val * 2, val * 2)
            elseif k == "Thickness" then
                if stroke then
                    stroke.Thickness = val
                else
                    placeLine()
                end
            elseif k == "From" or k == "To" then
                placeLine()
            end
        end,
    })
end
local function newDrawing(kind, props)
    if not OverlayGui then
        return nil
    end
    local ok, d = pcall(overlayObject, kind)
    if not ok then
        return nil
    end
    for k, val in pairs(props or {}) do
        pcall(function()
            d[k] = val
        end)
    end
    return d
end
-- where the FOV circles sit and targets are measured from: the game's own crosshair when it shows
-- (it's the real middle on phones), else the middle of the screen; plus your nudge
local function aimCenter()
    local c = cam()
    local vp = c and c.ViewportSize or Vector2.new(800, 600)
    local x, y = vp.X / 2, vp.Y / 2
    if Settings.FovOnCrosshair then
        local ok, pos = pcall(function()
            local mg = LocalPlayer.PlayerGui:FindFirstChild("MouseGui")
            local tm = mg and mg.Enabled and mg:FindFirstChild("TargetMouse")
            if tm and tm.Visible then
                local p = tm.AbsolutePosition + tm.AbsoluteSize / 2
                if not mg.IgnoreGuiInset then
                    p += GuiService:GetGuiInset()
                end
                return p
            end
            return nil
        end)
        if ok and pos then
            x, y = pos.X, pos.Y
        end
    end
    return Vector2.new(x + Settings.FovOffsetX, y + Settings.FovOffsetY)
end
Targets.center = aimCenter
local AimCircle = newDrawing("Circle", { Thickness = 1.5, Color = Color3.fromRGB(255, 255, 255), Visible = false })
local SilentCircle = newDrawing("Circle", { Thickness = 1.5, Color = Color3.fromRGB(255, 90, 90), Visible = false })
onCleanup(function()
    for _, d in ipairs({ AimCircle, SilentCircle }) do
        pcall(function()
            d:Remove()
        end)
    end
end)

local Aim = { lock = nil, touches = {} }
bind(UserInputService.TouchStarted, function(input, processed)
    if not processed then
        Aim.touches[input] = true
    end
end)
bind(UserInputService.TouchEnded, function(input)
    Aim.touches[input] = nil
end)
local function aimActive()
    local mode = Settings.AimWhen
    if mode == "Always" then
        return true
    end
    local cfg = toolInfo()
    local tt = cfg and cfg.toolType
    if mode == "Gun out" then
        return tt == "Gun"
    elseif mode == "Any weapon out" then
        return tt == "Gun" or tt == "Melee" or tt == "Extractor"
    elseif mode == "While shooting" then
        return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) or next(Aim.touches) ~= nil
    end
    return false
end
RunService:BindToRenderStep("TheGameAim", Enum.RenderPriority.Camera.Value + 1, function(dt)
    if not alive() then
        return
    end
    local c = cam()
    if not c then
        return
    end
    local center = aimCenter()
    if AimCircle then
        AimCircle.Position = center
        AimCircle.Radius = Settings.AimFOV
        AimCircle.Visible = Settings.Aimbot and Settings.ShowAimFOV
    end
    if SilentCircle then
        SilentCircle.Position = center
        SilentCircle.Radius = Settings.SilentFOV
        SilentCircle.Visible = Settings.SilentAim and Settings.ShowSilentFOV
    end
    local target = nil
    local smooth = Settings.AimSmooth
    if Farm.camTarget and Targets.alive(Farm.camTarget) then
        target, smooth = Farm.camTarget, 1
    elseif Settings.Aimbot and aliveChar() and aimActive() then
        local keep = Settings.Sticky and Aim.lock and Targets.alive(Aim.lock) and Targets.dist(Aim.lock) <= Settings.AimDistance
        if keep and Settings.AimVisible then
            -- behind a wall: let go after a moment (a short grace so it doesn't flicker at edges)
            local lp = Targets.part(Aim.lock, Settings.AimPart)
            if lp and Targets.visible(Aim.lock, lp.Position, c.CFrame.Position) then
                Aim.hiddenAt = nil
            else
                Aim.hiddenAt = Aim.hiddenAt or now()
                keep = now() - Aim.hiddenAt < 0.15
            end
        end
        if keep then
            target = Aim.lock
        else
            Aim.hiddenAt = nil
            target = Targets.best({ fov = Settings.AimFOV, maxDist = Settings.AimDistance, visible = Settings.AimVisible, part = Settings.AimPart })
        end
    end
    Aim.lock = target
    if not target then
        return
    end
    local part = Targets.part(target, Settings.AimPart)
    if not part then
        return
    end
    local cf = c.CFrame
    local goal = CFrame.lookAt(cf.Position, part.Position)
    if smooth <= 1 then
        c.CFrame = goal
    else
        c.CFrame = cf:Lerp(goal, math.clamp(dt * 60 / smooth, 0, 1))
    end
end)
onCleanup(function()
    pcall(RunService.UnbindFromRenderStep, RunService, "TheGameAim")
end)

local tick10 = 0
bind(RunService.Heartbeat, function(dt)
    pcall(Aura.step)
    tick10 += dt
    if tick10 >= 0.05 then
        tick10 = 0
        pcall(Trigger.step)
        if Settings.InfAmmo then
            pcall(Ammo.step)
        end
    end
end)

--// Stamina \\--
-- The game drains stamina by telling the server how much (Character.TakeStamina). With infinite stamina
-- on, the game's drain calls are dropped and the refill call (a negative amount, what the game sends
-- when you rest) keeps it full.
local HookState = Genv.__TheGameHook or {}
Genv.__TheGameHook = HookState
HookState.settings = Settings
if not HookState.installed and typeof(hookmetamethod) == "function" and typeof(getnamecallmethod) == "function" then
    local wrap = typeof(newcclosure) == "function" and newcclosure or function(f)
        return f
    end
    local ok = pcall(function()
        local old
        old = hookmetamethod(game, "__namecall", wrap(function(self, ...)
            local st = HookState.settings
            if st and st.InfStamina and typeof(self) == "Instance" and getnamecallmethod() == "FireServer" and self.Name == "TakeStamina" then
                local amount = ...
                if type(amount) == "number" and amount > 0 then
                    return nil
                end
            end
            return old(self, ...)
        end))
    end)
    HookState.installed = ok
end
onCleanup(function()
    if HookState.settings == Settings then
        HookState.settings = nil
    end
end)
task.spawn(function()
    while alive() do
        if Settings.InfStamina and aliveChar() then
            local st = charStat("Stamina")
            if st and st < 100 then
                fire("Character", "TakeStamina", -2.2)
            end
        end
        task.wait(0.1)
    end
end)

--// Knocked, death, nights, crafting \\--
local Auto = { skipped = false, revivedAt = 0, nightAt = 0, craftStatus = "", recipes = {}, recipeNames = {} }
function Auto.loadRecipes()
    local R = mod("Recipes")
    if type(R) ~= "table" then
        return
    end
    local names, map = {}, {}
    local cats = {}
    for cat in pairs(R) do
        table.insert(cats, cat)
    end
    table.sort(cats)
    for _, cat in ipairs(cats) do
        local list = R[cat]
        if type(list) == "table" then
            for i, rec in ipairs(list) do
                if type(rec) == "table" and rec.output and rec.output.item then
                    local label = ("%s (%s)"):format(rec.output.item, cat)
                    if map[label] then
                        label = ("%s (%s #%d)"):format(rec.output.item, cat, i)
                    end
                    map[label] = { cat = cat, index = i, rec = rec }
                    table.insert(names, label)
                end
            end
        end
    end
    Auto.recipes, Auto.recipeNames = map, names
end
function Auto.missing(rec)
    for _, input in ipairs(rec.input or {}) do
        local have = Inv.total(input.item)
        if have < (input.amount or 1) then
            return ("%s %d/%d"):format(input.item, have, input.amount or 1)
        end
    end
    return nil
end
function Auto.craftOnce()
    local entry = Settings.CraftRecipe and Auto.recipes[Settings.CraftRecipe]
    if not entry then
        Auto.craftStatus = "Pick a recipe"
        return false
    end
    local miss = Auto.missing(entry.rec)
    if miss then
        Auto.craftStatus = "Missing " .. miss
        return false
    end
    local ih = mod("InventoryHelper")
    if ih and ih.checkAdd then
        local ok, can = pcall(ih.checkAdd, LocalPlayer, entry.rec.output.item, entry.rec.output.amount)
        if ok and not can then
            Auto.craftStatus = "Inventory full"
            return false
        end
    end
    fire("Items", "CraftItem", entry.cat, entry.index)
    Auto.craftStatus = "Crafted " .. entry.rec.output.item
    return true
end
task.spawn(function()
    while alive() do
        pcall(function()
            local gc = gameConfig()
            if knocked() then
                if Settings.AutoSkipKnocked and not Auto.skipped and not (gc and gc:GetAttribute("AutoRevive")) then
                    Auto.skipped = true
                    task.wait(0.5)
                    fire("Character", "SkipReviveWaiting")
                end
            else
                Auto.skipped = false
            end
            if Settings.AutoReviveDeath and dataValue("Dead") and now() - Auto.revivedAt > 4 then
                local stats = LocalPlayer:FindFirstChild("Stats")
                local rv = stats and stats:FindFirstChild("Revives")
                if rv and rv.Value > 0 then
                    Auto.revivedAt = now()
                    fire("Character", "ReviveAfterDeath")
                end
            end
            if Settings.AutoNextNight and gc and gc:GetAttribute("ServerOwner") == LocalPlayer.Name and now() - Auto.nightAt > 8 then
                local t = timeObj()
                if t and t:GetAttribute("canContinue") ~= false then
                    Auto.nightAt = now()
                    fire("Server", "NextNight")
                end
            end
            if Settings.AutoCraft then
                Auto.craftOnce()
            end
        end)
        task.wait(Settings.AutoCraft and math.max(Settings.CraftDelay, 0.2) or 0.5)
    end
end)

--// Movement \\--
local Move = { flyOn = false }
local function defaultWalk()
    local mult = charStat("SpeedMultiplier") or 1
    return (StarterPlayer.CharacterWalkSpeed or 16) * mult
end
bind(RunService.Heartbeat, function()
    local h = hum()
    if h and Settings.Speed and not knocked() and h.Health > 0 then
        if h.WalkSpeed ~= Settings.SpeedValue then
            h.WalkSpeed = Settings.SpeedValue
        end
    end
end)
local function setSpeed(on)
    if not on then
        local h = hum()
        if h and not knocked() then
            h.WalkSpeed = defaultWalk()
        end
    end
end
bind(UserInputService.JumpRequest, function()
    if Settings.InfJump then
        local h = hum()
        if h and h.Health > 0 then
            h:ChangeState(Enum.HumanoidStateType.Jumping)
        end
    end
end)
-- the game's own fly (PGCharacterUtils.FlyScript), toggled the way its admin command does
local function flyScript()
    local c = char()
    local u = c and c:FindFirstChild("PGCharacterUtils")
    return u and u:FindFirstChild("FlyScript")
end
local function setFly(on)
    local ev = Net and Net:FindFirstChild("CmdR") and Net.CmdR:FindFirstChild("ToggleFly")
    if not ev or not flyScript() then
        if on then
            notify("The game's fly isn't in your character right now", 4)
        end
        return
    end
    if on ~= Move.flyOn then
        Move.flyOn = on
        ev:Fire(Settings.GameFlySpeed)
    end
end
local function setFlySpeed(v)
    local fs = flyScript()
    if fs and Move.flyOn then
        fs:SetAttribute("Flyspeed", v)
    end
end
bind(LocalPlayer.CharacterAdded, function()
    Move.flyOn = false
    Mover.saved = nil
    Mover.goal, Mover.hold = nil, nil
    if Settings.Fly then
        task.delay(2, function()
            if alive() and Settings.Fly then
                setFly(true)
            end
        end)
    end
end)
onCleanup(function()
    if Move.flyOn then
        setFly(false)
    end
    setSpeed(false)
end)
local Cam = { mode = LocalPlayer.CameraMode, zoom = LocalPlayer.CameraMaxZoomDistance }
local function setThirdPerson(on)
    if on then
        Cam.mode, Cam.zoom = LocalPlayer.CameraMode, LocalPlayer.CameraMaxZoomDistance
        LocalPlayer.CameraMode = Enum.CameraMode.Classic
        LocalPlayer.CameraMaxZoomDistance = 100
    else
        LocalPlayer.CameraMode = Cam.mode
        LocalPlayer.CameraMaxZoomDistance = Cam.zoom
    end
end
onCleanup(function()
    if Settings.ThirdPerson then
        setThirdPerson(false)
    end
end)

--// More player mods: jump power, gravity, tap to teleport \\--
local PMod = { savedJump = nil, savedGravity = nil }
bind(RunService.Heartbeat, function()
    local h = hum()
    if not h then
        return
    end
    if Settings.JumpBoost then
        if PMod.savedJump == nil then
            PMod.savedJump = { use = h.UseJumpPower, power = h.JumpPower, height = h.JumpHeight }
        end
        if not h.UseJumpPower then
            h.UseJumpPower = true
        end
        if h.JumpPower ~= Settings.JumpPowerValue then
            h.JumpPower = Settings.JumpPowerValue
        end
    elseif PMod.savedJump then
        local sv = PMod.savedJump
        PMod.savedJump = nil
        pcall(function()
            h.UseJumpPower = sv.use
            h.JumpPower = sv.power
            h.JumpHeight = sv.height
        end)
    end
    if Settings.LowGravity then
        if PMod.savedGravity == nil then
            PMod.savedGravity = Workspace.Gravity
        end
        if Workspace.Gravity ~= Settings.GravityValue then
            Workspace.Gravity = Settings.GravityValue
        end
    elseif PMod.savedGravity then
        Workspace.Gravity = PMod.savedGravity
        PMod.savedGravity = nil
    end
end)
onCleanup(function()
    if PMod.savedGravity then
        Workspace.Gravity = PMod.savedGravity
    end
end)
-- tap the world (phone) or ctrl+click (PC) to teleport there
local TapParams = RaycastParams.new()
TapParams.FilterType = Enum.RaycastFilterType.Exclude
local function tapTeleport(screenPos)
    local c, r = cam(), root()
    if not c or not r then
        return
    end
    TapParams.FilterDescendantsInstances = { char(), c, Workspace:FindFirstChild("Temporal") }
    local ray = c:ViewportPointToRay(screenPos.X, screenPos.Y)
    local hit = Workspace:Raycast(ray.Origin, ray.Direction * 2000, TapParams)
    if hit then
        local p = hit.Position + hit.Normal * 1.5 + Vector3.new(0, 3, 0)
        local lv = r.CFrame.LookVector
        local flat = Vector3.new(lv.X, 0, lv.Z)
        r.CFrame = flat.Magnitude > 1e-3 and CFrame.lookAt(p, p + flat.Unit) or CFrame.new(p)
        r.AssemblyLinearVelocity = Vector3.zero
    end
end
if UserInputService.TouchTapInWorld then
    bind(UserInputService.TouchTapInWorld, function(pos, processed)
        if Settings.TapTeleport and not processed then
            tapTeleport(pos)
        end
    end)
end
bind(UserInputService.InputBegan, function(input, processed)
    if Settings.TapTeleport and not processed and input.UserInputType == Enum.UserInputType.MouseButton1
        and (UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)) then
        tapTeleport(UserInputService:GetMouseLocation() - GuiService:GetGuiInset())
    end
end)

--// Vehicles: whatever car you're driving (you own its physics while you drive) \\--
local Car = {}
function Car.seat()
    local h = hum()
    local seat = h and h.SeatPart
    return seat
end
-- -1..1 from the seat (VehicleSeat) or your move input along the car
local function carThrottle(seat)
    if seat:IsA("VehicleSeat") then
        local t = seat.ThrottleFloat
        if t ~= 0 then
            return t
        end
    end
    local h = hum()
    local md = h and h.MoveDirection or Vector3.zero
    if md.Magnitude < 0.1 then
        return 0
    end
    local fwd = Vector3.new(seat.CFrame.LookVector.X, 0, seat.CFrame.LookVector.Z)
    if fwd.Magnitude < 1e-3 then
        return 0
    end
    return md:Dot(fwd.Unit) >= 0 and 1 or -1
end
bind(RunService.Heartbeat, function(dt)
    if not (Settings.CarSpeed or Settings.CarFly) then
        return
    end
    local seat = Car.seat()
    if not seat then
        return
    end
    local body = seat.AssemblyRootPart or seat
    local throttle = carThrottle(seat)
    if Settings.CarFly then
        -- flies where your camera looks while you hold forward / back, hovers otherwise
        local c = cam()
        if not c then
            return
        end
        local look = c.CFrame.LookVector
        body.AssemblyLinearVelocity = look * (Settings.CarFlySpeed * throttle)
        body.AssemblyAngularVelocity = Vector3.zero
        local flat = Vector3.new(look.X, 0, look.Z)
        if flat.Magnitude > 1e-3 then
            local pos = body.Position
            body.CFrame = CFrame.lookAt(pos, pos + flat.Unit)
        end
        return
    end
    if throttle ~= 0 then
        local lv = seat.CFrame.LookVector
        local fwd = Vector3.new(lv.X, 0, lv.Z)
        if fwd.Magnitude < 1e-3 then
            return
        end
        fwd = fwd.Unit
        local v = body.AssemblyLinearVelocity
        local along = v:Dot(fwd)
        local target = Settings.CarMaxSpeed * throttle
        if (throttle > 0 and along < target) or (throttle < 0 and along > target * 0.5) then
            body.AssemblyLinearVelocity = v + fwd * (Settings.CarAccel * dt * (throttle > 0 and 1 or -1))
        end
    end
end)
function Car.flip()
    local seat = Car.seat()
    if not seat then
        notify("Get in a car first", 3)
        return
    end
    local body = seat.AssemblyRootPart or seat
    local lv = body.CFrame.LookVector
    local flat = Vector3.new(lv.X, 0, lv.Z)
    if flat.Magnitude < 1e-3 then
        flat = Vector3.new(0, 0, -1)
    end
    local pos = body.Position + Vector3.new(0, 4, 0)
    body.CFrame = CFrame.lookAt(pos, pos + flat.Unit)
    body.AssemblyLinearVelocity = Vector3.zero
    body.AssemblyAngularVelocity = Vector3.zero
end

--// Anti-death: low health gets you out of reach, heals you, then brings you back \\--
-- (health is the server's, so nothing can make you unkillable; this gets you away in time)
local Guard = { active = false, healAt = 0 }
local function healthPct()
    local h = hum()
    if not h or h.MaxHealth <= 0 then
        return 100
    end
    return h.Health / h.MaxHealth * 100
end
function Guard.run()
    local r = root()
    if not r then
        return
    end
    Guard.active = true
    local back = r.Position
    Farm.manual = true
    Mover.release()
    notify("Low health: getting out of reach", 3)
    task.spawn(function()
        pcall(Mover.go, back + Vector3.new(0, Settings.AntiDeathHeight, 0))
        while alive() and aliveChar() and Settings.AntiDeath and healthPct() < Settings.AntiDeathResume do
            if now() - Guard.healAt > 2.5 then
                Guard.healAt = now()
                local med = Survival.best("health")
                if med then
                    pcall(Survival.use, med)
                end
            end
            task.wait(0.2)
        end
        if alive() and aliveChar() and Settings.AntiDeathReturn then
            pcall(Mover.go, back + Vector3.new(0, 3, 0))
        end
        Mover.release()
        Farm.manual = false
        Guard.active = false
    end)
end
task.spawn(function()
    while alive() do
        if Settings.AntiDeath and not Guard.active and aliveChar() and healthPct() < Settings.AntiDeathAt then
            pcall(Guard.run)
        end
        task.wait(0.1)
    end
end)

--// World \\--
local World = { saved = nil }
local function saveLighting()
    if World.saved then
        return
    end
    World.saved = {
        Ambient = Lighting.Ambient, OutdoorAmbient = Lighting.OutdoorAmbient, Brightness = Lighting.Brightness,
        GlobalShadows = Lighting.GlobalShadows, FogEnd = Lighting.FogEnd, FogStart = Lighting.FogStart, atmos = {},
    }
    for _, a in ipairs(Lighting:GetChildren()) do
        if a:IsA("Atmosphere") then
            World.saved.atmos[a] = a.Density
        end
    end
end
task.spawn(function()
    while alive() do
        pcall(function()
            if Settings.Fullbright or Settings.NoFog then
                saveLighting()
            end
            if Settings.Fullbright then
                Lighting.Ambient = Color3.fromRGB(200, 200, 200)
                Lighting.OutdoorAmbient = Color3.fromRGB(200, 200, 200)
                Lighting.Brightness = 2
                Lighting.GlobalShadows = false
            end
            if Settings.NoFog then
                Lighting.FogEnd = 1e6
                Lighting.FogStart = 1e6
                for _, a in ipairs(Lighting:GetChildren()) do
                    if a:IsA("Atmosphere") then
                        a.Density = 0
                    end
                end
            end
            if Settings.NoBlur then
                local b = Lighting:FindFirstChild("LowHealthBlur")
                if b then
                    b.Size = 0
                end
            end
        end)
        task.wait(0.5)
    end
end)
local function restoreLighting()
    local s = World.saved
    if not s then
        return
    end
    World.saved = nil
    pcall(function()
        Lighting.Ambient, Lighting.OutdoorAmbient, Lighting.Brightness = s.Ambient, s.OutdoorAmbient, s.Brightness
        Lighting.GlobalShadows, Lighting.FogEnd, Lighting.FogStart = s.GlobalShadows, s.FogEnd, s.FogStart
        for a, d in pairs(s.atmos) do
            if a.Parent then
                a.Density = d
            end
        end
    end)
end
onCleanup(restoreLighting)
local PromptHold = setmetatable({}, { __mode = "k" })
bind(ProximityPromptService.PromptShown, function(prompt)
    if Settings.InstantPrompts and prompt.HoldDuration > 0 then
        PromptHold[prompt] = PromptHold[prompt] or prompt.HoldDuration
        prompt.HoldDuration = 0
    end
end)
onCleanup(function()
    for p, v in pairs(PromptHold) do
        pcall(function()
            p.HoldDuration = v
        end)
    end
end)
bind(LocalPlayer.Idled, function()
    if Settings.AntiAfk then
        pcall(function()
            local vu = game:GetService("VirtualUser")
            vu:CaptureController()
            vu:ClickButton2(Vector2.new())
        end)
    end
end)

--// ESP \\--
local Esp = { texts = {}, lines = {}, highlights = {}, chamAt = 0 }
local Colors = {
    zombie = Color3.fromRGB(255, 70, 70), boss = Color3.fromRGB(255, 160, 0), player = Color3.fromRGB(255, 80, 220),
    loot = { Common = Color3.fromRGB(230, 230, 230), Uncommon = Color3.fromRGB(90, 220, 110), Rare = Color3.fromRGB(170, 110, 255), Medical = Color3.fromRGB(255, 120, 150), Present = Color3.fromRGB(255, 220, 90) },
    airdrop = Color3.fromRGB(255, 238, 0), plant = Color3.fromRGB(120, 230, 120), item = Color3.fromRGB(110, 200, 255),
    resource = Color3.fromRGB(200, 170, 130), find = Color3.fromRGB(0, 255, 200),
}
local function espText(i)
    local t = Esp.texts[i]
    if not t then
        t = newDrawing("Text", { Size = Settings.EspTextSize, Visible = false })
        Esp.texts[i] = t
    end
    return t
end
local function espLine(i)
    local l = Esp.lines[i]
    if not l then
        l = newDrawing("Line", { Thickness = 1, Visible = false })
        Esp.lines[i] = l
    end
    return l
end
local ChamFolder
pcall(function()
    ChamFolder = Instance.new("Folder")
    ChamFolder.Name = HttpService:GenerateGUID(false)
    ChamFolder.Parent = (typeof(gethui) == "function" and gethui()) or game:GetService("CoreGui")
end)
onCleanup(function()
    if ChamFolder then
        ChamFolder:Destroy()
    end
end)
function Esp.chams(list)
    if now() - Esp.chamAt < 0.25 then
        return
    end
    Esp.chamAt = now()
    local want = {}
    if Settings.ZombieEsp and Settings.ZombieChams and ChamFolder then
        for i, e in ipairs(list) do
            if i > 25 then
                break
            end
            if e.client and e.client.Parent then
                want[e.client] = e.boss and Colors.boss or Colors.zombie
            end
        end
    end
    for model, h in pairs(Esp.highlights) do
        if not want[model] then
            h:Destroy()
            Esp.highlights[model] = nil
        end
    end
    for model, color in pairs(want) do
        local h = Esp.highlights[model]
        if not h then
            h = Instance.new("Highlight")
            h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            h.FillTransparency = 0.65
            h.OutlineTransparency = 0.1
            h.Adornee = model
            h.Parent = ChamFolder
            Esp.highlights[model] = h
        end
        h.FillColor = color
        h.OutlineColor = color
    end
end
-- Drawing writes go through the executor, so only write what changed
local DrawCache = setmetatable({}, { __mode = "k" })
local function setd(d, k, v)
    local c = DrawCache[d]
    if not c then
        c = {}
        DrawCache[d] = c
    end
    if c[k] ~= v then
        c[k] = v
        d[k] = v
    end
end
local function hideFrom(pool, n)
    for i = n, #pool do
        local d = pool[i]
        if d then
            setd(d, "Visible", false)
        end
    end
end
-- what's inside a crate (its Inventory folder is on your side): "AK 47, Apple x2 +3"
local ContentCache = setmetatable({}, { __mode = "k" })
function Esp.contents(m)
    local c = ContentCache[m]
    if c and now() - c.at < 0.5 then
        return c.text
    end
    local text = Esp.readContents(m)
    ContentCache[m] = { at = now(), text = text }
    return text
end
function Esp.readContents(m)
    local inv = m:FindFirstChild("Inventory")
    if not inv then
        return nil
    end
    local kids = inv:GetChildren()
    if #kids == 0 then
        return nil
    end
    local bits = {}
    for i, it in ipairs(kids) do
        if i > 3 then
            table.insert(bits, ("+%d"):format(#kids - 3))
            break
        end
        local c = it:FindFirstChild("Count")
        table.insert(bits, (c and c.Value > 1) and ("%s x%d"):format(it.Name, c.Value) or it.Name)
    end
    return "(" .. table.concat(bits, ", ") .. ")"
end
-- text size: your setting up close, shrinking with distance down to the smallest size you allow
function Esp.sizeFor(d)
    local base = Settings.EspTextSize
    if not Settings.EspShrink then
        return base
    end
    local k = math.clamp(1.15 - d / 400, 0, 1)
    local size = math.max(base * k, math.min(Settings.EspMinSize, base))
    return math.floor(size * 2 + 0.5) / 2
end
Esp.worldList, Esp.worldAt = {}, 0
local function asSet(list)
    local set = {}
    for _, v in ipairs(list or {}) do
        set[v] = true
    end
    return set
end
function Esp.buildWorld(my, range, tag, compact)
    local list = {}
    local function put(pos, text, color, d, tracer)
        list[#list + 1] = { pos = pos, text = text, color = color, d = d, tracer = tracer }
    end
    if Settings.LootEsp then
        for _, e in ipairs(Index.near("loot", my, range)) do
            if Index.lootReady(e) then
                local d = (e.pos - my).Magnitude
                local inside = Settings.LootContents and d <= 300 and Esp.contents(e.model) or nil
                put(e.pos + Vector3.new(0, 2, 0), tag(compact and e.label or (e.label .. " loot"), d, inside), Colors.loot[e.label] or Colors.loot.Common, d)
            end
        end
    end
    if Settings.AirdropEsp then
        for _, e in ipairs(Index.airdrops()) do
            local d = (e.pos - my).Magnitude
            if d <= range then
                put(e.pos + Vector3.new(0, 3, 0), tag(e.label, d), Colors.airdrop, d, true)
            end
        end
    end
    if Settings.PlantEsp then
        for _, e in ipairs(Index.near("plant", my, range)) do
            if Index.plantReady(e) then
                local d = (e.pos - my).Magnitude
                put(e.pos + Vector3.new(0, 2, 0), tag(e.label, d), Colors.plant, d)
            end
        end
    end
    if Settings.ResourceEsp then
        local kinds = asSet(Settings.EspResourceKinds)
        for _, e in ipairs(Index.near("resource", my, range)) do
            if kinds[e.label] and Index.resourceHealth(e) > 0 then
                local d = (e.pos - my).Magnitude
                put(e.pos + Vector3.new(0, 2, 0), tag(e.display or e.label, d), Colors.resource, d)
            end
        end
    end
    if Settings.ItemEsp then
        for _, e in ipairs(Index.items()) do
            local d = (e.pos - my).Magnitude
            if d <= range then
                put(e.pos + Vector3.new(0, 1.5, 0), tag(e.label, d), Colors.item, d)
            end
        end
    end
    table.sort(list, function(a, b)
        return a.d < b.d
    end)
    for i = #list, Settings.EspMax + 1, -1 do
        list[i] = nil
    end
    -- the item you're looking for: always shown, any distance
    if Settings.FindEsp and Settings.FindItem then
        for i, f in ipairs(Finder.scan(false)) do
            if i > 10 then
                break
            end
            list[#list + 1] = { pos = f.pos + Vector3.new(0, 4, 0), text = tag(("FOUND %s x%d"):format(Settings.FindItem, f.count), f.d), color = Colors.find, d = f.d, tracer = true, pin = true }
        end
    end
    return list
end
function Esp.frame()
    local c, r = cam(), root()
    if not HasDrawing or not c or not r then
        hideFrom(Esp.texts, 1)
        hideFrom(Esp.lines, 1)
        return
    end
    local my = r.Position
    local range = Settings.EspRange
    local items = {}
    local function add(pos, text, color, tracer)
        local d = (pos - my).Magnitude
        if d <= range then
            items[#items + 1] = { pos = pos, text = text, color = color, d = d, tracer = tracer }
        end
    end
    local compact = Settings.EspCompact
    local function tag(name, d, extra)
        local s = name
        if compact then
            -- short: first word only, and only short extras (health), no crate contents
            s = tostring(name):match("^(%S+)") or name
            if #s > 10 then
                s = s:sub(1, 10)
            end
            if extra and #extra > 12 then
                extra = nil
            end
        end
        if extra then
            s ..= " " .. extra
        end
        if Settings.EspDistance then
            s ..= (" %dm"):format(math.floor(d))
        end
        return s
    end
    local zombies = {}
    if Settings.ZombieEsp then
        for _, z in ipairs(Zombies.refresh()) do
            local part = Targets.part(z, "Head")
            if part then
                local d = (part.Position - my).Magnitude
                table.insert(zombies, { z = z, d = d, part = part })
            end
        end
        table.sort(zombies, function(a, b)
            return a.d < b.d
        end)
        local sorted = {}
        for i, v in ipairs(zombies) do
            sorted[i] = v.z
            add(v.part.Position + Vector3.new(0, 2, 0), tag(v.z.name, v.d, Settings.EspHealth and (compact and ("%d"):format(math.floor(v.z.hp)) or ("[%d/%d]"):format(math.floor(v.z.hp), math.floor(v.z.max))) or nil), v.z.boss and Colors.boss or Colors.zombie, true)
        end
        Esp.chams(sorted)
    else
        Esp.chams({})
    end
    if Settings.PlayerEsp then
        for _, p in ipairs(Players:GetPlayers()) do
            if p ~= LocalPlayer and p.Character then
                local head = p.Character:FindFirstChild("Head")
                local h = p.Character:FindFirstChildOfClass("Humanoid")
                if head and h and h.Health > 0 then
                    local col = p.Team and p.Team.TeamColor.Color or Colors.player
                    add(head.Position + Vector3.new(0, 2, 0), tag(p.DisplayName, (head.Position - my).Magnitude, Settings.EspHealth and ("[%d]"):format(math.floor(h.Health)) or nil), col, isEnemyPlayer(p))
                end
            end
        end
    end
    -- crates, ores, plants, items, airdrops: rebuilt 4 times a second, already cut to the nearest few
    if now() - Esp.worldAt >= 0.25 then
        Esp.worldAt = now()
        Esp.worldList = Esp.buildWorld(my, range, tag, compact)
    end
    for _, w in ipairs(Esp.worldList) do
        items[#items + 1] = w
    end
    table.sort(items, function(a, b)
        if a.pin ~= b.pin then
            return a.pin == true
        end
        return a.d < b.d
    end)
    local vp = c.ViewportSize
    local bottom = Vector2.new(vp.X / 2, vp.Y)
    local ti, li = 1, 1
    for i, it in ipairs(items) do
        if i > Settings.EspMax then
            break
        end
        local sp, on = c:WorldToViewportPoint(it.pos)
        if on then
            local t = espText(ti)
            if t then
                ti += 1
                setd(t, "Text", it.text)
                setd(t, "Color", it.color)
                setd(t, "Size", Esp.sizeFor(it.d))
                t.Position = Vector2.new(sp.X, sp.Y)
                setd(t, "Visible", true)
            end
            if it.tracer and Settings.Tracers then
                local l = espLine(li)
                if l then
                    li += 1
                    setd(l, "From", bottom)
                    l.To = Vector2.new(sp.X, sp.Y)
                    setd(l, "Color", it.color)
                    setd(l, "Visible", true)
                end
            end
        end
    end
    hideFrom(Esp.texts, ti)
    hideFrom(Esp.lines, li)
end
bind(RunService.RenderStepped, function()
    local ok = pcall(Esp.frame)
    if not ok then
        hideFrom(Esp.texts, 1)
    end
end)
onCleanup(function()
    for _, pool in ipairs({ Esp.texts, Esp.lines }) do
        for _, d in pairs(pool) do
            pcall(function()
                d:Remove()
            end)
        end
    end
end)

-- weapon mods and hooks keep up with what you hold
task.spawn(function()
    while alive() do
        pcall(installHooks)
        pcall(patchHeld)
        task.wait(0.25)
    end
end)

--// Status text \\--
local function clock(secs)
    secs = math.max(0, math.floor(secs))
    return ("%d:%02d"):format(secs // 60, secs % 60)
end
local function survivalText()
    local t = timeObj()
    local parts = {}
    if t then
        local left = (t:GetAttribute("nextStateTimestamp") or 0) - Workspace:GetServerTimeNow()
        local ev = t:GetAttribute("event")
        table.insert(parts, ("Day %s, %s (%s left)%s"):format(tostring(t:GetAttribute("day") or "?"), tostring(t:GetAttribute("state") or "?"), clock(left), (ev and ev ~= "") and (", " .. ev) or ""))
    end
    local hunger, thirst, stamina = charStat("Hunger"), charStat("Thirst"), charStat("Stamina")
    table.insert(parts, ("Hunger %d  Thirst %d  Stamina %d"):format(math.floor(hunger or 0), math.floor(thirst or 0), math.floor(stamina or 0)))
    local stats = LocalPlayer:FindFirstChild("Stats")
    local credits = stats and stats:FindFirstChild("Credits")
    local revives = stats and stats:FindFirstChild("Revives")
    table.insert(parts, ("Credits %s  Revives %s"):format(credits and tostring(credits.Value) or "?", revives and tostring(revives.Value) or "?"))
    return table.concat(parts, "\n")
end

--// UI (Vanta) \\--
local Window = Library:CreateWindow({
    Title = "dookie hub",
    Subtitle = "The Game",
    Size = IsTouch and Vector2.new(620, 400) or Vector2.new(860, 580),
    Keybind = Enum.KeyCode.RightControl,
    Search = true,
})
local function toggle(box, key, text, tip, after)
    return box:AddToggle(key, {
        Text = text, Description = tip, Default = Settings[key],
        Callback = function(v)
            Settings[key] = v
            if after then
                after(v)
            end
        end,
    })
end
local function module(tab, key, title, tip, side, after)
    return tab:AddModule(key, {
        Title = title, Description = tip, Side = side, Default = Settings[key],
        Callback = function(v)
            Settings[key] = v
            if after then
                after(v)
            end
        end,
    })
end
local function hotkey(box, key, bound)
    return box:AddKeybind(key, { Text = "Key", Default = "None", Mode = "Toggle", Bind = bound })
end
-- every slider moves in tenths at least
local function slider(box, key, text, min, max, rounding, suffix, after)
    return box:AddSlider(key, {
        Text = text, Default = Settings[key], Min = min, Max = max, Increment = 1 / 10 ^ math.max(rounding or 0, 1), Suffix = suffix,
        Callback = function(v)
            Settings[key] = v
            if after then
                after(v)
            end
        end,
    })
end
local function dropdown(box, key, text, values, multi, after)
    return box:AddDropdown(key, {
        Text = text, Values = values, Default = Settings[key], Multi = multi == true, Searchable = #values > 8,
        Callback = function(v)
            Settings[key] = v
            if after then
                after(v)
            end
        end,
    })
end
local function button(box, text, fn, confirm)
    return box:AddButton({ Text = text, Callback = fn, Confirm = confirm })
end
local function status(box, fn)
    local label = box:AddLabel({ Text = "...", Color = "SubText" })
    task.spawn(function()
        while alive() do
            pcall(function()
                label:SetText(fn())
            end)
            task.wait(0.5)
        end
    end)
    return label
end

-- Combat
do
    local Tab = Window:AddTab("Combat", "crosshair")
    local A = module(Tab, "Aimbot", "Aimbot", "Turns your camera onto the target. The game shoots where the middle of the screen is, so your own shots hit", "Left")
    dropdown(A, "AimWhen", "Aim when", { "Gun out", "Any weapon out", "While shooting", "Always" })
    dropdown(A, "AimPart", "Aim at", { "Head", "Torso", "Root" })
    slider(A, "AimFOV", "FOV", 20, 600, 0, "px")
    toggle(A, "ShowAimFOV", "Show FOV circle")
    slider(A, "AimSmooth", "Smoothness", 1, 15, 1, "")
    slider(A, "AimDistance", "Max distance", 20, 1000, 0, " studs")
    toggle(A, "AimVisible", "Visible only", "Skips targets behind walls")
    toggle(A, "Sticky", "Stay on one target", "Keeps the same target until it dies or leaves range")
    hotkey(A, "AimbotKey", A)

    local S = module(Tab, "SilentAim", "Silent aim", "Your bullets go to the target through the gun's own spread function; the camera stays where it is", "Right")
    slider(S, "SilentFOV", "FOV", 20, 800, 0, "px")
    toggle(S, "ShowSilentFOV", "Show FOV circle")
    slider(S, "SilentChance", "Hit chance", 1, 100, 0, "%")
    slider(S, "SilentDistance", "Max distance", 20, 500, 0, " studs")
    toggle(S, "SilentVisible", "Visible only", "A bullet can't pass walls in this game, so this keeps shots useful")
    toggle(S, "SilentMelee", "Melee reach", "When your own swing hits nothing, it hits the nearest target in kill aura range instead")
    hotkey(S, "SilentKey", S)

    local T = module(Tab, "Triggerbot", "Triggerbot", "Fires the gun (or swings) the moment the middle of the screen is on a zombie or enemy", "Left")
    slider(T, "TriggerDelay", "Delay", 0, 500, 0, " ms")

    local K = module(Tab, "KillAura", "Kill aura", "Swings your melee weapon, axe or pickaxe at targets around you, at the weapon's own speed", "Right")
    slider(K, "AuraRange", "Range", 4, 20, 1, " studs")
    toggle(K, "AuraAll", "Hit everything in range", "One hit per target each swing instead of just the nearest")
    toggle(K, "AuraEquip", "Pull out best melee", "With empty hands and a zombie in range, equips your best melee weapon or axe (not while a farm is running)")
    hotkey(K, "KillAuraKey", K)

    local G = module(Tab, "GunAura", "Gun aura", "Shoots the nearest visible target while you hold a gun, through the game's own shot (ammo and reloads included)", "Left")
    slider(G, "GunAuraRange", "Range", 20, 500, 0, " studs")

    local Tg = Tab:AddSection({ Title = "Targets", Side = "Right" })
    toggle(Tg, "TargetZombies", "Zombies")
    toggle(Tg, "TargetPlayers", "Enemy players", "Players on another team (PVP)")
    dropdown(Tg, "TargetPriority", "Who first", { "Closest to crosshair", "Closest to you", "Lowest health", "Bosses first" })
    toggle(Tg, "FovOnCrosshair", "FOV on the game's crosshair", "Centers the FOV circles on the crosshair the game draws (off: the middle of the screen)")
    slider(Tg, "FovOffsetX", "Nudge FOV left / right", -100, 100, 1, "px")
    slider(Tg, "FovOffsetY", "Nudge FOV up / down", -100, 100, 1, "px")

    local W = Tab:AddSection({ Title = "Weapon mods", Description = "Changes the copy of the weapon in your hand", Side = "Left" })
    toggle(W, "NoRecoil", "No recoil", nil, reapplyPatches)
    toggle(W, "NoSpread", "No spread", "Bullets go exactly to the middle of the screen")
    toggle(W, "InfAmmo", "Infinite ammo", "Keeps the gun's magazine full, so it never reloads")
    toggle(W, "FastReload", "Fast reload", nil, reapplyPatches)
    slider(W, "ReloadScale", "Reload takes", 0.05, 1, 2, "x of normal", reapplyPatches)
    toggle(W, "RapidFire", "Rapid fire", nil, reapplyPatches)
    slider(W, "RapidScale", "Fire rate", 1, 10, 1, "x", reapplyPatches)
    toggle(W, "FastMelee", "Fast swings", "Melee, axes and pickaxes", reapplyPatches)
    slider(W, "MeleeScale", "Swing rate", 1, 10, 1, "x", reapplyPatches)
    toggle(W, "NoCameraShake", "No camera shake", "Turns off the game's shake from explosions and hits (needs getconnections)", setNoShake)
end

-- Farm
do
    local Tab = Window:AddTab("Farm", "pickaxe")
    local H = Tab:AddSection({ Title = "Hands-on", Description = "You walk around yourself. These only act on what's in reach and never move you", Side = "Left" })
    toggle(H, "AutoTakeAll", "Take all from crates I open", "Any crate you open yourself gets emptied with the game's Take All")
    toggle(H, "LootClose", "Close the crate after", "Shuts the loot window so you can keep moving")
    toggle(H, "ReEquip", "Give my tool back", "Opening a crate's window unequips you; this re-equips what you held")
    toggle(H, "NearLoot", "Open crates in reach", "Crate kinds come from Auto loot below")
    toggle(H, "NearAirdrops", "Claim airdrops in reach")
    toggle(H, "NearPlants", "Pick plants in reach", "Plant kinds come from Auto pick plants below")
    toggle(H, "NearItems", "Pick up items in reach", "Skips anything in your junk list")
    slider(H, "PickupRange", "Pick up within", 5, 60, 1, " studs")
    toggle(H, "NearResources", "Mine and chop in reach", "Swings at the nearest tree / ore of the kinds picked in Auto mine and chop")
    toggle(H, "NearSwitchTool", "Switch to the right tool", "Takes out your best axe or pickaxe, then gives back what you held")
    slider(H, "MineReach", "Mine within", 4, 20, 1, " studs")
    toggle(H, "NearRevive", "Revive teammates in reach")
    status(H, function()
        return "Hands-on: " .. Near.status
    end)

    local Gn = Tab:AddSection({ Title = "Go to nearest", Description = "One trip, then you're in control again (uses the travel settings)", Side = "Right" })
    local function goNearest(list, ok)
        local e = nearestOf(list, ok)
        travelTo(e and (e.prompt and promptPos(e.prompt) or e.pos))
    end
    button(Gn, "Full loot crate", function()
        Index.scan(true)
        goNearest(Index.loot, function(e)
            return table.find(Settings.LootKinds, e.label) ~= nil and Index.lootReady(e)
        end)
    end)
    button(Gn, "Airdrop", function()
        goNearest(Index.airdrops())
    end)
    button(Gn, "Ripe plant", function()
        Index.scan(true)
        goNearest(Index.plants, function(e)
            return table.find(Settings.PlantKinds, e.label) ~= nil and Index.plantReady(e)
        end)
    end)
    button(Gn, "Tree or ore", function()
        Index.scan(true)
        goNearest(Index.resources, function(e)
            return table.find(Settings.ResourceKinds, e.label) ~= nil and Index.resourceHealth(e) > 0
        end)
    end)
    button(Gn, "Dropped item", function()
        goNearest(Index.items(), function(e)
            return not isJunk(e.label)
        end)
    end)
    button(Gn, "Zombie", function()
        local list = {}
        for _, z in ipairs(Zombies.refresh()) do
            local pos = Targets.rootPos(z)
            if pos then
                table.insert(list, { pos = pos + Vector3.new(0, Settings.HoverHeight, 0) })
            end
        end
        goNearest(list)
    end)

    local Fi = Tab:AddSection({ Title = "Find an item", Description = "Looks inside every loaded crate, airdrop and drop on the ground", Side = "Left" })
    local allNames = {}
    for _, it in ipairs(ReplicatedStorage:FindFirstChild("Items") and ReplicatedStorage.Items:GetChildren() or {}) do
        table.insert(allNames, it.Name)
    end
    table.sort(allNames)
    dropdown(Fi, "FindItem", "Item", #allNames > 0 and allNames or { "(no items found)" }, false, function()
        Finder.scan(true)
    end)
    toggle(Fi, "FindEsp", "Show where it is", "Marks every place that has it, at any distance")
    toggle(Fi, "FindAuto", "Keep collecting it", "Goes to each crate / drop that has it and takes it (uses the travel settings)")
    button(Fi, "Go to the nearest", function()
        local f = Finder.scan(true)[1]
        if not f then
            notify(Finder.status, 3)
            return
        end
        travelTo(f.pos)
    end)
    button(Fi, "Go get the nearest", function()
        local f = Finder.scan(true)[1]
        if not f then
            notify(Finder.status, 3)
            return
        end
        local fn = Jobs[f.kind]
        if not fn then
            return
        end
        task.spawn(function()
            Farm.manual = true
            Mover.release()
            pcall(fn, { kind = f.kind, e = f.e, find = true, once = true })
            task.wait(0.2)
            Mover.release()
            Farm.manual = false
        end)
    end)
    status(Fi, function()
        return Finder.scan(false) and Finder.status
    end)

    local Bg = Tab:AddSection({ Title = "Inventory", Side = "Right" })
    toggle(Bg, "AutoStack", "Stack items", "Merges part-stacks of the same item, like dragging one onto the other")
    local names = {}
    for _, it in ipairs(ReplicatedStorage:FindFirstChild("Items") and ReplicatedStorage.Items:GetChildren() or {}) do
        table.insert(names, it.Name)
    end
    table.sort(names)
    dropdown(Bg, "JunkItems", "Junk", #names > 0 and names or { "(no items found)" }, true)
    toggle(Bg, "AutoDropJunk", "Drop junk", "Drops whatever is in the junk list; pick-ups skip it too")
    toggle(Bg, "AutoDrone", "Call my drone", "Calls the shop drone with your kit whenever its timer is up; the drop shows up as an airdrop")
    status(Bg, function()
        local _, why = Bag.droneReady()
        return (Bag.status ~= "" and Bag.status .. "\n" or "") .. why
    end)

    local Tr = Tab:AddSection({ Title = "Full auto: travel", Description = "The modules below move you on their own. Fly is smooth and walls don't stop it; teleport is instant (or in hops)", Side = "Left" })
    dropdown(Tr, "TravelMode", "Move by", { "Fly", "Teleport" })
    slider(Tr, "FlySpeed", "Fly speed", 10, 500, 0, " studs/s")
    slider(Tr, "CruiseHeight", "Fly this high above", 0, 150, 0, " studs")
    slider(Tr, "TeleportStep", "Teleport hops of", 0, 300, 0, " studs")
    slider(Tr, "FarmRadius", "Only farm within", 50, 5000, 0, " studs")
    slider(Tr, "SafetyHealth", "Back off below", 0, 90, 0, "% health")
    toggle(Tr, "DayOnly", "Only farm by day", "At night it waits high up where zombies can't reach")
    status(Tr, function()
        return "Farm: " .. Farm.status
    end)
    button(Tr, "Stop every farm", function()
        for _, k in ipairs({ "FarmLoot", "FarmAirdrops", "FarmPlants", "FarmItems", "FarmResources", "FarmZombies", "ReviveTeammates", "FindAuto" }) do
            Settings[k] = false
            local f = Library.Flags and Library.Flags[k]
            if f and f.SetValue then
                pcall(f.SetValue, f, false)
            end
        end
        Mover.release()
    end)

    local L = module(Tab, "FarmLoot", "Auto loot", "Flies to every crate that still has items, opens it and takes everything (the game's Take All)", "Right")
    dropdown(L, "LootKinds", "Crates", { "Common", "Uncommon", "Rare", "Medical", "Present", "Tutorial" }, true)
    hotkey(L, "FarmLootKey", L)

    local D = module(Tab, "FarmAirdrops", "Auto airdrops", "Claims airdrops and your shop drops as soon as they're down; they come before anything else", "Left")
    hotkey(D, "FarmAirdropsKey", D)

    local P = module(Tab, "FarmPlants", "Auto pick plants", "Berries, potatoes and fruit: picks every ripe one", "Right")
    dropdown(P, "PlantKinds", "Plants", { "Blueberry", "Strawberry", "Potato", "Arctic Fruit", "Crimson", "Leaves", "Dead Bush" }, true)

    local I = module(Tab, "FarmItems", "Auto pick up items", "Picks up everything dropped on the ground", "Left")

    local R = module(Tab, "FarmResources", "Auto mine and chop", "Takes your best axe / pickaxe (or the rock) and breaks trees and ore until they're gone", "Right")
    dropdown(R, "ResourceKinds", "Break", { "Trees", "Stone", "Sandstone", "Coal", "Copper Ore", "Iron Ore", "Charged Ore" }, true)
    hotkey(R, "FarmResourcesKey", R)

    local Z = module(Tab, "FarmZombies", "Auto kill zombies", "Hovers above a zombie (out of its reach) and kills it with kill aura or the gun", "Left")
    dropdown(Z, "ZombieKinds", "Which", { "All", "Bosses only", "Normal only" })
    slider(Z, "HoverHeight", "Hover above", 3, 18, 1, " studs")
    dropdown(Z, "FarmWeapon", "Weapon", { "Best I have", "Keep current" })
    hotkey(Z, "FarmZombiesKey", Z)

    module(Tab, "ReviveTeammates", "Auto revive teammates", "Goes to knocked teammates and uses their revive prompt", "Right")
end

-- Survival
do
    local Tab = Window:AddTab("Survival", "heart")
    local St = Tab:AddSection({ Title = "Status", Side = "Left" })
    status(St, survivalText)

    local E = module(Tab, "AutoEat", "Auto eat", "Eats the most filling food you carry (it goes to a free toolbar slot, then your old item comes back)", "Right")
    slider(E, "EatBelow", "Eat below", 5, 95, 0, " hunger")
    local Dr = module(Tab, "AutoDrink", "Auto drink", "Water bottles first, then the juiciest fruit", "Left")
    slider(Dr, "DrinkBelow", "Drink below", 5, 95, 0, " thirst")
    local H = module(Tab, "AutoHeal", "Auto heal", "Uses medicine when your health drops", "Right")
    slider(H, "HealBelow", "Heal below", 5, 95, 0, "% health")

    local AD = module(Tab, "AntiDeath", "Anti-death", "Health is the server's, so nothing makes you unkillable. This gets you out of reach when you're low, heals you with what you carry and brings you back", "Left")
    slider(AD, "AntiDeathAt", "Escape below", 5, 80, 0, "% health")
    slider(AD, "AntiDeathResume", "Come back at", 20, 100, 0, "% health")
    slider(AD, "AntiDeathHeight", "Go up", 20, 300, 0, " studs")
    toggle(AD, "AntiDeathReturn", "Go back where I was")

    local C = Tab:AddSection({ Title = "Character", Side = "Left" })
    toggle(C, "InfStamina", "Infinite stamina", "Sprint forever: the game's drain is dropped and it refills like resting")
    toggle(C, "AutoSkipKnocked", "Skip the knocked timer", "Presses the game's Skip as soon as you're knocked")
    toggle(C, "AutoReviveDeath", "Use revives on death", "Spends one of your saved revives when you die")
    toggle(C, "AutoNextNight", "Auto start next night", "Server owner only")

    local Cr = module(Tab, "AutoCraft", "Auto craft", "Crafts the recipe over and over while you have the materials", "Right")
    Auto.loadRecipes()
    local recipeDrop = dropdown(Cr, "CraftRecipe", "Recipe", #Auto.recipeNames > 0 and Auto.recipeNames or { "(none found)" })
    slider(Cr, "CraftDelay", "Every", 0.2, 3, 1, " s")
    button(Cr, "Craft once", function()
        Auto.craftOnce()
        notify(Auto.craftStatus, 3)
    end)
    button(Cr, "Reload recipes", function()
        Auto.loadRecipes()
        if recipeDrop and recipeDrop.SetValues then
            pcall(recipeDrop.SetValues, recipeDrop, Auto.recipeNames)
        end
    end)
    status(Cr, function()
        return Auto.craftStatus ~= "" and Auto.craftStatus or "Ready"
    end)
end

-- Movement
do
    local Tab = Window:AddTab("Movement", "footprints")
    local Sp = module(Tab, "Speed", "Speed", "Sets your walk speed (sprint included)", "Left", setSpeed)
    slider(Sp, "SpeedValue", "Walk speed", 16, 250, 0, "")
    hotkey(Sp, "SpeedKey", Sp)

    local F = module(Tab, "Fly", "Fly", "The game's own fly: steer with the joystick / WASD, it follows your camera", "Right", setFly)
    slider(F, "GameFlySpeed", "Speed", 5, 500, 0, "", setFlySpeed)
    hotkey(F, "FlyKey", F)

    local M = Tab:AddSection({ Title = "Movement", Side = "Left" })
    toggle(M, "InfJump", "Infinite jump")
    toggle(M, "JumpBoost", "Jump power")
    slider(M, "JumpPowerValue", "Jump power", 20, 300, 0, "")
    toggle(M, "LowGravity", "Change gravity", "Only you feel it (the game's normal is about 196)")
    slider(M, "GravityValue", "Gravity", 5, 196.2, 1, "")
    toggle(M, "TapTeleport", "Tap to teleport", "Tap the ground (phone) or ctrl+click (PC) to teleport there")
    toggle(M, "Noclip", "Noclip", nil, function(v)
        if not v and not Mover.busy() then
            setNoclip(false)
        end
    end)
    toggle(M, "ThirdPerson", "Third person", "The game's own third person switch", setThirdPerson)
    button(M, "Freecam", function()
        local ev = Net and Net:FindFirstChild("CmdR") and Net.CmdR:FindFirstChild("ToggleFreeCam")
        if ev then
            ev:Fire()
        end
    end)

    local V = Tab:AddSection({ Title = "Vehicle", Description = "Works on the car you're driving. Car code isn't in the game's files, so these are general physics boosts", Side = "Left" })
    toggle(V, "CarSpeed", "Faster car", "Pushes the car up to your top speed while you hold gas / reverse")
    slider(V, "CarMaxSpeed", "Top speed", 30, 500, 0, " studs/s")
    slider(V, "CarAccel", "Acceleration", 10, 400, 0, "")
    toggle(V, "CarFly", "Car fly", "Hold gas to fly where your camera looks, back to reverse, let go to hover")
    slider(V, "CarFlySpeed", "Fly speed", 20, 500, 0, " studs/s")
    button(V, "Flip car upright", Car.flip)

    local Tp = Tab:AddSection({ Title = "Go to", Description = "Uses the travel settings from Farm", Side = "Right" })
    button(Tp, "Nearest airdrop", function()
        local e = nearestOf(Index.airdrops())
        travelTo(e and e.pos)
    end)
    button(Tp, "Nearest full loot crate", function()
        Index.scan(true)
        local e = nearestOf(Index.loot, Index.lootReady)
        travelTo(e and e.pos)
    end)
    button(Tp, "Car spawner", function()
        travelTo(mapPos({ "Map", "CarSpawns", "CarSpawner" }))
    end)
    button(Tp, "Drone pad", function()
        travelTo(mapPos({ "Map", "KitShops", "DronePad" }))
    end)
    button(Tp, "Boss altar", function()
        local sp = Workspace:FindFirstChild("Map") and Workspace.Map:FindFirstChild("Enemies") and Workspace.Map.Enemies:FindFirstChild("Spawners")
        local list = {}
        if sp then
            for _, a in ipairs(sp:GetChildren()) do
                local ok, cf = pcall(a.GetPivot, a)
                if ok then
                    table.insert(list, { pos = cf.Position })
                end
            end
        end
        local e = nearestOf(list)
        travelTo(e and e.pos)
    end)
    button(Tp, "Your base flag", function()
        local list = {}
        for _, inst in ipairs(CollectionService:GetTagged("BaseMarker")) do
            if inst:IsDescendantOf(Workspace) then
                local ok, cf = pcall(function()
                    return inst:IsA("BasePart") and inst.CFrame or inst:GetPivot()
                end)
                if ok then
                    table.insert(list, { pos = cf.Position })
                end
            end
        end
        local e = nearestOf(list)
        travelTo(e and e.pos)
    end)
    Tp:AddDropdown("TpPlayer", { Text = "Player", SpecialType = "Player", ExcludeLocalPlayer = true })
    button(Tp, "Go to player", function()
        local f = Library.Flags and Library.Flags.TpPlayer
        local v = f and f.Value
        local p = typeof(v) == "Instance" and v or (type(v) == "string" and Players:FindFirstChild(v))
        local r = p and p.Character and p.Character:FindFirstChild("HumanoidRootPart")
        travelTo(r and r.Position)
    end)
    button(Tp, "Stop", function()
        Farm.manual = false
        Mover.release()
    end)
end

-- Visuals
do
    local Tab = Window:AddTab("Visuals", "eye")
    local Z = module(Tab, "ZombieEsp", "Zombie ESP", "Name, health and distance on every zombie; bosses in orange", "Left")
    toggle(Z, "ZombieChams", "Chams", "Highlights the 25 nearest through walls (Roblox shows 31 highlights at most)")
    toggle(Z, "Tracers", "Tracers")
    toggle(Z, "EspHealth", "Show health")
    toggle(Z, "EspDistance", "Show distance")
    module(Tab, "PlayerEsp", "Player ESP", "Everyone else, in their team colour", "Right")

    local O = Tab:AddSection({ Title = "World ESP", Side = "Right" })
    toggle(O, "LootEsp", "Loot crates", "Only crates that still have items")
    toggle(O, "LootContents", "Show what's inside", "Lists a crate's items on its label (crates within 300 studs)")
    toggle(O, "AirdropEsp", "Airdrops")
    toggle(O, "PlantEsp", "Ripe plants")
    toggle(O, "ItemEsp", "Dropped items")
    toggle(O, "ResourceEsp", "Ore and trees")
    dropdown(O, "EspResourceKinds", "Which", { "Trees", "Stone", "Sandstone", "Coal", "Copper Ore", "Iron Ore", "Charged Ore" }, true)

    local S = Tab:AddSection({ Title = "ESP settings", Side = "Left" })
    slider(S, "EspRange", "Range", 50, 3000, 0, " studs")
    slider(S, "EspMax", "Labels at most", 10, 150, 0, "")
    slider(S, "EspTextSize", "Text size", 4, 24, 1, "")
    toggle(S, "EspShrink", "Smaller when far", "Labels shrink with distance, down to the smallest size below")
    slider(S, "EspMinSize", "Smallest size", 4, 16, 1, "")
    toggle(S, "EspCompact", "Compact labels", "Short names and just the health number; drops crate contents")
    if not HasDrawing then
        S:AddLabel({ Text = "Couldn't make the overlay: labels can't show (chams still work)", Color = "SubText" })
    end

    local W = Tab:AddSection({ Title = "World", Side = "Right" })
    toggle(W, "Fullbright", "Fullbright", nil, function(v)
        if not v and not Settings.NoFog then
            restoreLighting()
        end
    end)
    toggle(W, "NoFog", "No fog", "Fog, smog and sandstorm haze", function(v)
        if not v and not Settings.Fullbright then
            restoreLighting()
        end
    end)
    toggle(W, "NoBlur", "No low-health blur")
    toggle(W, "InstantPrompts", "Instant prompts", "No holding on doors and other hold prompts")
end

-- Misc
do
    local Tab = Window:AddTab("Misc", "settings-2")
    local M = Tab:AddSection({ Title = "Script", Side = "Left" })
    toggle(M, "AntiAfk", "Anti-AFK")
    status(M, function()
        local bits = {}
        table.insert(bits, HasDrawing and "Overlay: yes" or "Overlay: no")
        table.insert(bits, typeof(fireproximityprompt) == "function" and "Prompts: direct" or "Prompts: hold")
        table.insert(bits, HookState.installed and "Stamina hook: yes" or "Stamina hook: no (refill only)")
        table.insert(bits, Ammo.tbl and "Ammo table: found" or "Ammo table: not yet (hold a gun)")
        return table.concat(bits, "\n")
    end)
    button(M, "Unload", function()
        if Genv.__TheGameUnload then
            Genv.__TheGameUnload()
        end
    end, true)
end
Window:AddSettingsTab({ Title = "Settings", Icon = "settings" })

--// Unload \\--
local function cleanup()
    if Unloaded then
        return
    end
    Unloaded = true
    for _, c in ipairs(Connections) do
        pcall(c.Disconnect, c)
    end
    for i = #Cleanups, 1, -1 do
        pcall(Cleanups[i])
    end
end
Library:OnUnload(cleanup)
Genv.__TheGameUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Loaded. Farms are under Farm, aimbot / silent aim / auras under Combat", 5)
