--// WALLS -----------------------------------------------------------------------------------------
-- world place 124605577845364 (game 10771328092), built against version 68. Built on Ui3.
-- The entry place (124550432477389) is only the intro; this runs in the world you are sent to.
--
-- How the game works (as the client shows it, from the dump):
--   Modules     The game's controllers run in the normal script VM, so require returns the tables the
--               game itself uses: ReplicatedStorage.Client.Controllers (CameraController,
--               InputController) and PlayerScripts.Client.Controllers (ItemController,
--               InteractController, WildlifeController), plus ReplicatedStorage.Shared.Logic and Config.
--   Looking     CameraController keeps a yaw and pitch (angles() in radians, setAngles(yaw, pitch) in
--               degrees) and builds the eye as CFrame.new(pos) * CFrame.fromOrientation(pitch, yaw, 0).
--   Shooting    A bow's release, a spear's throw and a gun's fire each take eye() and its LookVector
--               (plus a spread cone from Projectile.spread for bows and guns) and send Shoot with that
--               origin and direction. The same direction flies the local arrow, whose hits are sent as
--               ProjectileHit claims; the server re-simulates the arc from the registered shot
--               (Logic/Projectile: origin + dir * speed * t - gravity / 2 * t^2) and checks the claim.
--               ItemController.aimShot(eye) gives the live shot's speed and gravity (draw charge and
--               ammo included) while a bow is drawn, a spear raised or a crossbow aimed.
--   Pressing    InputController.screenButton(name) is how on-screen buttons press an action: it runs
--               the same Primary or Interact action as a click, a key, a trigger or a touch, without
--               switching the game to touch mode. The trigger and the auto features use it.
--   World       Workspace.Nodes (NodeKind, State, UnitsPct), Loot (Kind, State), Safes (Tier, State),
--               GroundItems (items and REMAINS bags), WildlifeViews (AnimalId, Species), Vehicles,
--               Structures (pieces with HpPct and Tier), Charges, Farm. Players are R6 characters with
--               Held, Stance and Worn* on the character, FactionId and ProtectedUntil on the Player,
--               and a Protected tag while spawn protected.
--   Server      Movement, reach, timing, origin and lag rewind are all checked on the server. This
--               script never calls the game's remotes, never moves you and never changes reach; it only
--               listens to HitConfirm and FishingEvent. Aiming and pressing for you can still be
--               detected and acted on.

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
if Genv.__WallsUnload then
    pcall(Genv.__WallsUnload)
end
Genv.__WallsRun = (Genv.__WallsRun or 0) + 1
local RUN = Genv.__WallsRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__WallsRun == RUN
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
    -- aimbot (turns your view)
    Aimbot = false, AimWhen = "While aiming", AimPart = "Head", AimFOV = 150, ShowFOV = true, AimSmooth = 4,
    AimMaxDist = 400, AimPlayers = true, AimWildlife = false, AimAllies = false, AimProtected = false,
    AimVisible = true, AimPredict = true, StickyTarget = true,
    -- silent aim (the shot goes to the target, your view stays)
    SilentAim = false, SilentFOV = 200, SilentPart = "Head", SilentMaxDist = 500, SilentPlayers = true,
    SilentWildlife = true, SilentVisible = true, ShowSilentFOV = false,
    NoSpread = false,
    -- trigger
    Trigger = false, TriggerMelee = true, TriggerGuns = true, TriggerDelay = 0, TriggerPlayers = true,
    TriggerWildlife = true, TriggerMargin = 0.3,
    -- automation
    AutoGather = false, GatherTrees = true, GatherRocks = true, AutoPickup = false, PickupGround = true,
    PickupNodes = true, AutoHook = false, HookDelay = 150, BiteAlert = true,
    -- players esp
    Esp = false, EspBox = true, EspName = true, EspHealth = true, EspHeld = true, EspDist = true,
    EspFaction = true, EspFlags = true, EspTracer = false, EspAllies = true, EspMax = 600,
    EnemyColor = Color3.fromRGB(255, 80, 80), AllyColor = Color3.fromRGB(90, 200, 255),
    SafeColor = Color3.fromRGB(200, 200, 200),
    EspArrows = true, ArrowMax = 600, ArrowRadius = 0.42, ArrowSize = 16,
    -- wildlife esp
    WildEsp = false, WildPredators = true, WildZombies = true, WildPrey = true, WildMax = 300,
    -- world esp
    LootEsp = false, LootEmpty = false, LootMax = 300, SafeEsp = true, GroundEsp = true, BagEsp = true,
    NodeEsp = false, NodeTrees = true, NodeRocks = true, NodeOres = true, NodePickups = false, NodeMax = 150,
    NodeCount = 40, BaseEsp = false, BaseWeakBelow = 50, BaseMax = 200, BaseCount = 30, VehicleEsp = false,
    ChargeEsp = true, StationEsp = false, WorldMax = 60,
    -- hud
    HudArc = true, HudTarget = true, HitMarkers = true, KillMarkers = true, HitNumbers = true, HitSize = 9,
    HitTime = 0.35, HitSoundId = "", KillSoundId = "", HitVolume = 0.6, HudWalls = true, HudVitals = false,
    -- visuals
    Fullbright = false, NoFog = false, FovBoost = 0,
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
    pcall(Library.Notify, Library, { Title = "WALLS", Description = text, Time = seconds or 3 })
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
local function serverNow()
    local ok, t = pcall(function()
        return Workspace:GetServerTimeNow()
    end)
    return ok and t or os.time()
end

--// The game's own modules \\--
-- Found by path; if an executor won't let require reach them, one pass over the live tables finds them
-- by the names of their functions instead.
local Game = { mods = {}, at = {}, fails = 0, scanAt = -100 }
do
    local PATHS = {
        Camera = { "RS", "Client", "Controllers", "CameraController" },
        Input = { "RS", "Client", "Controllers", "InputController" },
        Item = { "PS", "Client", "Controllers", "ItemController" },
        Interact = { "PS", "Client", "Controllers", "InteractController" },
        Wildlife = { "PS", "Client", "Controllers", "WildlifeController" },
        Projectile = { "RS", "Shared", "Logic", "Projectile" },
        Loading = { "RS", "Shared", "Logic", "Loading" },
        Weapons = { "RS", "Shared", "Config", "Weapons" },
        WildConfig = { "RS", "Shared", "Config", "World", "Wildlife" },
    }
    local SIGNATURES = {
        Camera = { "eye", "angles", "setAngles", "pushOverride" },
        Input = { "screenButton", "touchButton", "isDown", "Began" },
        Item = { "aimShot", "busy", "current", "Shot" },
        Interact = { "target", "aimed", "register", "TargetChanged" },
        Wildlife = { "positionOf", "speciesOf", "nearest", "animalOf" },
        Projectile = { "pitchFor", "position", "spread", "bowCone" },
        Loading = { "of", "speed", "cone" },
        Weapons = { "bows", "melee", "firearms", "thrown", "ammo" },
        WildConfig = { "byId", "species", "biomes", "ambush" },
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
    -- The original eye (before silent aim wraps it), as a CFrame.
    function Game.eye()
        local cam = Game.mod("Camera")
        local fn = Game.origEye or (cam and cam.eye)
        if fn then
            local ok, cf = pcall(fn)
            if ok and typeof(cf) == "CFrame" then
                return cf
            end
        end
        return camera().CFrame
    end
    -- The held item's id ("" or nil for bare hands).
    function Game.held()
        local item = Game.mod("Item")
        if item and type(item.current) == "function" then
            local ok, id = pcall(item.current)
            if ok then
                return id
            end
        end
        local char = LocalPlayer.Character
        return char and char:GetAttribute("Held")
    end
    function Game.busy()
        local item = Game.mod("Item")
        if item and type(item.busy) == "function" then
            local ok, kind = pcall(item.busy)
            return ok and kind or nil
        end
        return nil
    end
    -- Press an action's on-screen button (a tap): "PRIMARY" or "INTERACT".
    function Game.press(button)
        local input = Game.mod("Input")
        if input and type(input.screenButton) == "function" then
            return pcall(input.screenButton, button)
        end
        return false
    end
    function Game.alive()
        local char = LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        return hum ~= nil and hum.Health > 0
    end
    function Game.ready()
        for _, key in { "Camera", "Input", "Item" } do
            if not Game.mod(key) then
                return nil, key
            end
        end
        return true
    end
end

--// Steering maths \\--
-- The eye's look is fromOrientation(pitch, yaw, 0).LookVector = (-cos p sin y, sin p, -cos p cos y).
local Look = {}
do
    local pi = math.pi
    function Look.angles(d)
        local u = d.Unit
        return math.atan2(-u.X, -u.Z), math.asin(math.clamp(u.Y, -1, 1))
    end
    function Look.vector(pitch, yaw)
        local cp = math.cos(pitch)
        return Vector3.new(-cp * math.sin(yaw), math.sin(pitch), -cp * math.cos(yaw))
    end
    function Look.wrap(a)
        while a > pi do
            a -= 2 * pi
        end
        while a < -pi do
            a += 2 * pi
        end
        return a
    end
end

--// The shot you would fire now \\--
-- Speed and gravity of the held weapon's projectile, the way the game works them out. While a bow is
-- drawn (or a spear raised, a crossbow aimed) ItemController.aimShot has the exact numbers; otherwise
-- they come from the weapon configs (a bow is assumed fully drawn).
local Shot = { cache = nil }
do
    local function weapons()
        return Game.mod("Weapons")
    end
    -- My own copy of the game's Projectile.pitchFor, in case the module is missing: the lower of the two
    -- launch angles that land on (horizontal, height) at this speed and gravity, or nil when out of reach.
    local function pitchFor(h, y, speed, g)
        local proj = Game.mod("Projectile")
        if proj and type(proj.pitchFor) == "function" then
            local ok, p = pcall(proj.pitchFor, h, y, speed, g)
            if ok then
                return p
            end
        end
        if h <= 1e-9 then
            return y >= 0 and math.pi / 2 or -math.pi / 2
        end
        if g <= 1e-9 then
            return math.atan2(y, h)
        end
        local s2 = speed * speed
        local disc = s2 * s2 - g * (g * h * h + 2 * y * s2)
        if disc < 0 then
            return nil
        end
        return math.atan((s2 - math.sqrt(disc)) / (g * h))
    end
    Shot.pitchFor = pitchFor
    -- What is held, as a kind: "bow", "spear", "gun", "melee" or nil.
    function Shot.kindOf(id)
        local w = weapons()
        if not (w and id and id ~= "") then
            return "melee"
        end
        if w.bows and w.bows[id] then
            return "bow"
        elseif w.thrown and w.thrown[id] then
            return "spear"
        end
        local loading = Game.mod("Loading")
        if loading and type(loading.of) == "function" then
            local ok, def = pcall(loading.of, id)
            if ok and def then
                return "gun", def
            end
        end
        if w.firearms and w.firearms[id] then
            return "gun", w.firearms[id]
        end
        if w.melee and w.melee[id] then
            return "melee"
        end
        return nil
    end
    -- {speed, gravity, kind} for the held weapon, or nil for melee and things that aren't weapons.
    function Shot.params(eye)
        local item = Game.mod("Item")
        if item and type(item.aimShot) == "function" then
            local ok, s = pcall(item.aimShot, eye)
            if ok and type(s) == "table" and type(s.speed) == "number" and s.speed > 0 then
                return { speed = s.speed, gravity = s.gravity or 0, kind = s.kind, live = true }
            end
        end
        local id = Game.held()
        local kind, def = Shot.kindOf(id)
        local w = weapons()
        if kind == "bow" then
            local bow = w.bows[id]
            local arrow = w.arrow or { speedFloor = 0.5, speedSlope = 0.5 }
            return { speed = (bow.speed or 120) * ((arrow.speedFloor or 0.5) + (arrow.speedSlope or 0.5)), gravity = bow.gravity or 0, kind = "arrow" }
        elseif kind == "spear" then
            local t = w.thrown[id]
            return { speed = t.speed or 80, gravity = t.gravity or 0, kind = "spear" }
        elseif kind == "gun" and def then
            local loading = Game.mod("Loading")
            local speed
            if loading and type(loading.speed) == "function" and item and type(item.loaded) == "function" then
                local okA, ammo = pcall(item.loaded)
                local okS, s = pcall(loading.speed, def, okA and ammo or nil)
                speed = okS and s or nil
            end
            local bullet = w.bullet or {}
            return { speed = speed or def.speed or bullet.speed or 800, gravity = def.gravity or bullet.gravity or 40, kind = "bullet" }
        end
        return nil
    end
    -- Melee reach of the held item (studs).
    function Shot.reach()
        local w = weapons()
        local id = Game.held()
        local def = w and w.melee and (w.melee[id ~= "" and id or "fists"] or w.melee.fists)
        return def and def.reach or 4.5
    end
    -- The direction to fire so the projectile meets `point` (moving at `vel`) from `origin`, and the
    -- flight time; nil if it can't reach.
    function Shot.solve(origin, point, vel, params)
        if not params then
            local d = point - origin
            return d.Magnitude > 0 and d.Unit or nil, 0
        end
        local aim = point
        local dir, t
        for _ = 1, 4 do
            local d = aim - origin
            local flat = Vector3.new(d.X, 0, d.Z)
            local h = flat.Magnitude
            local pitch = pitchFor(h, d.Y, params.speed, params.gravity)
            if not pitch then
                return nil
            end
            local fu = h > 1e-6 and flat / h or Vector3.new(0, 0, -1)
            local cp = math.cos(pitch)
            dir = Vector3.new(fu.X * cp, math.sin(pitch), fu.Z * cp)
            t = h / math.max(params.speed * cp, 1e-6)
            if not (Settings.AimPredict and vel) then
                break
            end
            aim = point + vel * math.min(t, 2)
        end
        return dir, t
    end
    -- Where a shot along `dir` is after t seconds (the game's own formula).
    function Shot.at(origin, dir, params, t)
        return origin + dir * params.speed * t - Vector3.new(0, params.gravity * 0.5 * t * t, 0)
    end
    function Shot.update()
        local eye = Game.eye()
        local p = Shot.params(eye)
        if p then
            p.at = os.clock()
        end
        Shot.cache = p
        return p
    end
end

--// Who can be aimed at \\--
local Targets = {}
do
    local vel = {} -- model -> {pos, at, v}
    local function myFaction()
        local f = LocalPlayer:GetAttribute("FactionId")
        return type(f) == "string" and f ~= "" and f or nil
    end
    function Targets.isAlly(plr)
        local mine = myFaction()
        return mine ~= nil and plr:GetAttribute("FactionId") == mine
    end
    function Targets.isProtected(plr, char)
        if char and CollectionService:HasTag(char, "Protected") then
            return true
        end
        local untilAt = plr:GetAttribute("ProtectedUntil")
        if type(untilAt) == "number" and untilAt > serverNow() then
            return true
        end
        return plr:GetAttribute("PvpOff") == true
    end
    local function wildDef(species)
        local cfg = Game.mod("WildConfig")
        return cfg and cfg.byId and cfg.byId[species] or nil
    end
    Targets.wildDef = wildDef
    -- "predator", "zombie" or "prey".
    function Targets.wildClass(species, def)
        if type(species) == "string" and species:find("zombie", 1, true) then
            return "zombie"
        end
        if def and (def.zombie or def.temperament == "zombie") then
            return "zombie"
        end
        if def and (def.temperament == "predator" or def.temperament == "hostile" or def.temperament == "aggressive") then
            return "predator"
        end
        return "prey"
    end
    -- Smoothed velocity from where a model has been, for bodies the engine doesn't move (wildlife rigs).
    local function trackVelocity(model, pos)
        local now = os.clock()
        local v = vel[model]
        if not v then
            vel[model] = { pos = pos, at = now, v = Vector3.new(0, 0, 0) }
            return Vector3.new(0, 0, 0)
        end
        local dt = now - v.at
        if dt > 0.02 then
            local inst = (pos - v.pos) / dt
            if inst.Magnitude > 200 then
                inst = Vector3.new(0, 0, 0)
            end
            v.v = v.v:Lerp(inst, math.clamp(dt * 8, 0, 1))
            v.pos, v.at = pos, now
        end
        return v.v
    end
    -- Every body worth showing or aiming at: players (not you) and wildlife, as plain tables.
    function Targets.all()
        local out = {}
        for _, plr in Players:GetPlayers() do
            if plr ~= LocalPlayer then
                local char = plr.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                local root = char and (char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart)
                if hum and root and hum.Health > 0 then
                    local head = char:FindFirstChild("Head")
                    local torso = char:FindFirstChild("Torso") or char:FindFirstChild("UpperTorso") or root
                    table.insert(out, {
                        kind = "player", model = char, player = plr, name = plr.DisplayName ~= "" and plr.DisplayName or plr.Name,
                        root = root, head = head and head.Position or root.Position + Vector3.new(0, 1.5, 0),
                        body = torso.Position, vel = root.AssemblyLinearVelocity, health = hum.Health, maxHealth = hum.MaxHealth,
                        ally = Targets.isAlly(plr), protected = Targets.isProtected(plr, char),
                        held = char:GetAttribute("Held"), faction = plr:GetAttribute("FactionId"),
                    })
                end
            end
        end
        local views = Workspace:FindFirstChild("WildlifeViews")
        for _, model in views and views:GetChildren() or {} do
            if model:IsA("Model") then
                local species = model:GetAttribute("Species")
                local def = wildDef(species)
                local ok, pivot = pcall(model.GetPivot, model)
                if ok and pivot then
                    local body = pivot.Position + Vector3.new(0, 1, 0)
                    local okB, cf, size = pcall(model.GetBoundingBox, model)
                    if okB and cf then
                        body = cf.Position
                    end
                    local head = body
                    if def and type(def.head) == "table" then
                        head = (pivot * CFrame.new(def.head.x or 0, def.head.y or 0, def.head.z or 0)).Position
                    elseif okB and size then
                        head = cf.Position + Vector3.new(0, size.Y * 0.3, 0)
                    end
                    table.insert(out, {
                        kind = "wild", model = model, name = def and def.label or tostring(species or "ANIMAL"),
                        species = species, def = def, class = Targets.wildClass(species, def), root = model.PrimaryPart,
                        head = head, body = body, vel = trackVelocity(model, body), size = okB and size or nil,
                        hp = model:GetAttribute("Hp"), maxHp = model:GetAttribute("MaxHp") or (def and def.hp),
                    })
                end
            end
        end
        for model in vel do
            if not model.Parent then
                vel[model] = nil
            end
        end
        return out
    end
    function Targets.point(t, part)
        if part == "Body" then
            return t.body
        end
        return t.head
    end
    -- Nothing solid between two points (your own body, the camera and the target itself aside).
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    function Targets.clear(from, to, model)
        local ignore = { camera() }
        if LocalPlayer.Character then
            table.insert(ignore, LocalPlayer.Character)
        end
        if model then
            table.insert(ignore, model)
        end
        for _, name in { "ThirdPersonItems", "CharacterHolds", "Effects", "AmbientLife" } do
            local f = Workspace:FindFirstChild(name)
            if f then
                table.insert(ignore, f)
            end
        end
        params.FilterDescendantsInstances = ignore
        local d = to - from
        if d.Magnitude < 0.05 then
            return true
        end
        return Workspace:Raycast(from, d, params) == nil
    end
    function Targets.screen(pos)
        local sp, on = camera():WorldToViewportPoint(pos)
        return Vector2.new(sp.X, sp.Y), on and sp.Z > 0, sp.Z
    end
    -- The best target near the crosshair inside a circle of `fov` pixels, for these rules.
    function Targets.pick(rules, keep)
        local eye = Game.eye().Position
        local cam = camera()
        local centre = cam.ViewportSize / 2
        local best, bestScore
        for _, t in Targets.all() do
            local allowed
            if t.kind == "player" then
                allowed = rules.players and (rules.allies or not t.ally) and (rules.protected or not t.protected)
            else
                allowed = rules.wildlife
            end
            if allowed then
                local point = Targets.point(t, rules.part)
                local dist = (point - eye).Magnitude
                if dist <= rules.maxDist then
                    local sp, on = Targets.screen(point)
                    local off = (sp - centre).Magnitude
                    if on and off <= rules.fov and not (rules.visible and not Targets.clear(eye, point, t.model)) then
                        local score = off + (keep and t.model == keep and -1e6 or 0)
                        if not bestScore or score < bestScore then
                            best, bestScore = t, score
                        end
                    end
                end
            end
        end
        if best then
            best.point = Targets.point(best, rules.part)
        end
        return best
    end
end

--// Aimbot \\--
local Aim = { status = "Off", target = nil }
do
    local function wanted()
        local when = Settings.AimWhen
        if when == "Always" then
            return true
        end
        local input = Game.mod("Input")
        if not (input and type(input.isDown) == "function") then
            return false
        end
        local action = when == "While shooting" and "Primary" or "Secondary"
        local ok, down = pcall(input.isDown, action)
        if ok and down then
            return true
        end
        -- a drawn bow or a raised spear counts as aiming too
        return when == "While aiming" and (Game.busy() == "draw" or Game.busy() == "raise")
    end
    function Aim.step(dt)
        if not Settings.Aimbot then
            Aim.status, Aim.target = "Off", nil
            return
        end
        local cam = Game.mod("Camera")
        if not (cam and type(cam.setAngles) == "function" and type(cam.angles) == "function") then
            Aim.status = "Waiting for the game's camera"
            return
        end
        if not Game.alive() then
            Aim.status, Aim.target = "Not alive", nil
            return
        end
        if not wanted() then
            Aim.status = "Waiting for: " .. Settings.AimWhen
            if not Settings.StickyTarget then
                Aim.target = nil
            end
            return
        end
        local t = Targets.pick({
            players = Settings.AimPlayers, wildlife = Settings.AimWildlife, allies = Settings.AimAllies,
            protected = Settings.AimProtected, part = Settings.AimPart, maxDist = Settings.AimMaxDist,
            fov = Settings.AimFOV, visible = Settings.AimVisible,
        }, Settings.StickyTarget and Aim.target and Aim.target.model or nil)
        Aim.target = t
        if not t then
            Aim.status = "No one inside the circle"
            return
        end
        local eye = Game.eye().Position
        local dir, flight = Shot.solve(eye, t.point, t.vel, Shot.cache)
        if not dir then
            Aim.status = t.name .. " is out of this weapon's range"
            return
        end
        local okA, yaw, pitch = pcall(cam.angles)
        if not okA then
            return
        end
        local ty, tp = Look.angles(dir)
        local k = math.max(Settings.AimSmooth, 1)
        local alpha = 1 - (1 - 1 / k) ^ (math.clamp(dt, 0, 0.1) * 60)
        local ny = yaw + Look.wrap(ty - yaw) * alpha
        local np = pitch + (tp - pitch) * alpha
        pcall(cam.setAngles, math.deg(ny), math.deg(np))
        Aim.status = ("On %s, %d studs%s"):format(t.name, math.floor((t.point - eye).Magnitude + 0.5),
            flight and flight > 0 and (", %.2fs flight"):format(flight) or "")
    end
end

--// Silent aim and no spread \\--
-- The game reads eye() when a shot leaves: in ItemController's release (bow), throw (spear) and fire
-- (gun). While silent aim is on, eye() keeps its position but, for those three callers only, looks
-- along the direction that lands on the target; everything else (the camera, the HUD, interaction,
-- melee) sees the real eye. No spread works the same way on Projectile.spread.
local Silent = { status = "Off", target = nil, hooked = false, lastRedirect = nil }
do
    local SHOOTERS = { release = true, throw = true, fire = true }
    -- Called from inside a wrapper: level 1 is this function, 2 the wrapper, 3 whoever called eye() or
    -- spread(). The first frame from ItemController decides (an executor may add a frame of its own).
    local function fromShooter()
        if typeof(debug) ~= "table" or type(debug.info) ~= "function" then
            return false
        end
        for level = 3, 6 do
            local src = debug.info(level, "s")
            if src == nil then
                return false
            end
            if type(src) == "string" and src:find("ItemController", 1, true) then
                return SHOOTERS[debug.info(level, "n")] == true
            end
        end
        return false
    end
    Silent.fromShooter = fromShooter
    local function redirect(cf)
        local t = Silent.target
        if not (t and t.point) then
            return cf
        end
        local dir = Shot.solve(cf.Position, t.point, t.vel, Shot.cache)
        if not dir then
            return cf
        end
        Silent.lastRedirect = { at = os.clock(), dir = dir, target = t.name }
        return CFrame.lookAt(cf.Position, cf.Position + dir)
    end
    function Silent.hook()
        if Silent.hooked then
            return true
        end
        local cam, proj = Game.mod("Camera"), Game.mod("Projectile")
        if not (cam and type(cam.eye) == "function") then
            return false
        end
        local origEye = cam.eye
        local ok = pcall(function()
            cam.eye = function(...)
                local cf = origEye(...)
                if alive() and Settings.SilentAim and typeof(cf) == "CFrame" and fromShooter() then
                    return redirect(cf)
                end
                return cf
            end
        end)
        if not ok then
            return false
        end
        Game.origEye = origEye
        Silent.cam, Silent.origEye = cam, origEye
        if proj and type(proj.spread) == "function" then
            local origSpread = proj.spread
            local okP = pcall(function()
                proj.spread = function(x, y, z, cone, a, b)
                    if alive() and Settings.NoSpread and fromShooter() then
                        return x, y, z
                    end
                    return origSpread(x, y, z, cone, a, b)
                end
            end)
            if okP then
                Silent.proj, Silent.origSpread = proj, origSpread
            end
        end
        Silent.hooked = true
        return true
    end
    function Silent.unhook()
        if Silent.cam and Silent.origEye then
            pcall(function()
                Silent.cam.eye = Silent.origEye
            end)
        end
        if Silent.proj and Silent.origSpread then
            pcall(function()
                Silent.proj.spread = Silent.origSpread
            end)
        end
        Game.origEye = nil
        Silent.hooked = false
    end
    function Silent.step()
        if not (Settings.SilentAim or Settings.NoSpread) then
            Silent.status, Silent.target = "Off", nil
            return
        end
        if typeof(debug) ~= "table" or type(debug.info) ~= "function" then
            Silent.status = "This executor has no debug.info, so silent aim can't tell a shot from the camera"
            return
        end
        if not Silent.hook() then
            Silent.status = "Waiting for the game's camera"
            return
        end
        if not Settings.SilentAim then
            Silent.status, Silent.target = "No spread only", nil
            return
        end
        Silent.target = Targets.pick({
            players = Settings.SilentPlayers, wildlife = Settings.SilentWildlife, allies = false,
            protected = false, part = Settings.SilentPart, maxDist = Settings.SilentMaxDist,
            fov = Settings.SilentFOV, visible = Settings.SilentVisible,
        })
        Silent.status = Silent.target and ("Shots go to " .. Silent.target.name) or "No one inside the circle"
    end
    Cleanups[#Cleanups + 1] = Silent.unhook
end

--// Trigger, auto gather, auto pickup \\--
-- Taps the game's own Primary (or Interact) button for one moment, the same action a click, a trigger
-- or a touch makes, and only when what is under your crosshair is a target in reach. It never holds a
-- button, never moves your view or your character.
local Trigger = { status = "Off", lastPress = -10, since = nil, sinceKey = nil }
local Auto = { status = "Off", lastPickup = -10, lastGather = -10 }
do
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local function ray(origin, dir)
        local ignore = { camera() }
        if LocalPlayer.Character then
            table.insert(ignore, LocalPlayer.Character)
        end
        for _, name in { "ThirdPersonItems", "CharacterHolds", "Effects", "AmbientLife" } do
            local f = Workspace:FindFirstChild(name)
            if f then
                table.insert(ignore, f)
            end
        end
        params.FilterDescendantsInstances = ignore
        return Workspace:Raycast(origin, dir, params)
    end
    Trigger.ray = ray
    -- What the crosshair is on: a player, a wildlife body or a resource node, and how far.
    local function under(range)
        local eye = Game.eye()
        local hit = ray(eye.Position, eye.LookVector * range)
        if not hit then
            return nil
        end
        local inst = hit.Instance
        local views = Workspace:FindFirstChild("WildlifeViews")
        local nodes = Workspace:FindFirstChild("Nodes")
        local deposits = Workspace:FindFirstChild("Deposits")
        local model = inst:FindFirstAncestorOfClass("Model")
        while model do
            local plr = Players:GetPlayerFromCharacter(model)
            if plr then
                return { kind = "player", player = plr, model = model, dist = hit.Distance }
            end
            if views and model.Parent == views then
                return { kind = "wild", model = model, dist = hit.Distance }
            end
            model = model.Parent and model.Parent:FindFirstAncestorOfClass("Model")
        end
        if (nodes and inst:IsDescendantOf(nodes)) or (deposits and inst:IsDescendantOf(deposits)) then
            local node = inst
            while node.Parent and node.Parent ~= nodes and node.Parent ~= deposits do
                node = node.Parent
            end
            return { kind = "node", node = node, dist = hit.Distance }
        end
        return nil
    end
    Trigger.under = under
    local function canPress()
        if not Game.alive() then
            return false, "Not alive"
        end
        if Game.busy() ~= nil then
            return false, "Busy: " .. tostring(Game.busy())
        end
        if os.clock() - Trigger.lastPress < 0.3 then
            return false, nil
        end
        local input = Game.mod("Input")
        if input and type(input.isDown) == "function" then
            local ok, down = pcall(input.isDown, "Primary")
            if ok and down then
                return false, "You are pressing"
            end
        end
        return true
    end
    local function isTarget(hit)
        if hit.kind == "player" then
            if not Settings.TriggerPlayers or Targets.isAlly(hit.player) then
                return false
            end
            return not Targets.isProtected(hit.player, hit.model)
        elseif hit.kind == "wild" then
            return Settings.TriggerWildlife
        end
        return false
    end
    function Trigger.step()
        if not Settings.Trigger then
            Trigger.status, Trigger.since = "Off", nil
            return
        end
        if not Game.ready() then
            Trigger.status = "Waiting for the game's modules"
            return
        end
        local kind = Shot.kindOf(Game.held())
        local range
        if kind == "melee" and Settings.TriggerMelee then
            range = math.max(1, Shot.reach() - Settings.TriggerMargin)
        elseif kind == "gun" and Settings.TriggerGuns then
            range = 600
        else
            Trigger.status, Trigger.since = kind == "bow" and "Bows need a hold: the trigger leaves them to you" or "Not holding a weapon it uses", nil
            return
        end
        local hit = under(range)
        if not (hit and isTarget(hit)) then
            Trigger.status, Trigger.since = "Nothing under the crosshair", nil
            return
        end
        local key = hit.model
        local now = os.clock()
        if Trigger.sinceKey ~= key or not Trigger.since then
            Trigger.sinceKey, Trigger.since = key, now
        end
        if now - Trigger.since < Settings.TriggerDelay / 1000 then
            Trigger.status = "On target"
            return
        end
        local ok, why = canPress()
        if not ok then
            if why then
                Trigger.status = why
            end
            return
        end
        Trigger.lastPress = now
        if Game.press("PRIMARY") then
            Trigger.status = ("Hit at %.1f studs"):format(hit.dist)
        end
    end
    local TREE, ROCK = { tree = true }, { boulder = true, node = true, deposit = true, rock = true }
    local function gatherable(node)
        local kindName = tostring(node:GetAttribute("NodeKind") or "")
        local state = node:GetAttribute("State")
        if state == "depleted" or state == "empty" then
            return false
        end
        if node:GetAttribute("InteractKind") == "node" then
            return false -- a pickup: that is the Interact button's job
        end
        if kindName:sub(1, 5) == "tree_" then
            return Settings.GatherTrees
        end
        for word in ROCK do
            if kindName:find(word, 1, true) then
                return Settings.GatherRocks
            end
        end
        return TREE[kindName] == true and Settings.GatherTrees
    end
    Auto.gatherable = gatherable
    function Auto.step()
        local parts = {}
        if Settings.AutoGather then
            local kind = Shot.kindOf(Game.held())
            if kind ~= "melee" then
                parts[#parts + 1] = "gather: hold a tool"
            else
                local hit = under(Shot.reach() - 0.2)
                if hit and hit.kind == "node" and gatherable(hit.node) then
                    local ok = canPress()
                    if ok and os.clock() - Auto.lastGather >= 0.3 then
                        Auto.lastGather = os.clock()
                        Trigger.lastPress = os.clock()
                        Game.press("PRIMARY")
                        parts[#parts + 1] = "gathering " .. tostring(hit.node:GetAttribute("NodeKind"))
                    end
                else
                    parts[#parts + 1] = "gather: look at a tree or rock"
                end
            end
        end
        if Settings.AutoPickup and Game.alive() then
            local interact = Game.mod("Interact")
            local ok, target = false, nil
            if interact and type(interact.target) == "function" then
                ok, target = pcall(interact.target)
            end
            local kind = ok and type(target) == "table" and target.kind or nil
            if (kind == "ground" and Settings.PickupGround) or (kind == "node" and Settings.PickupNodes) then
                if os.clock() - Auto.lastPickup >= 0.4 then
                    Auto.lastPickup = os.clock()
                    Game.press("INTERACT")
                    parts[#parts + 1] = "picked up " .. tostring(target.id or kind)
                end
            else
                parts[#parts + 1] = "pickup: nothing in reach"
            end
        end
        Auto.status = #parts > 0 and table.concat(parts, ", ") or "Off"
    end
end

--// Auto hook (fishing) \\--
-- When the game says a fish bit, tap Primary to hook it, as you would. The reel itself is yours: when
-- to hold depends on the fish's pulls, which the game keeps inside its fishing controller.
local Fish = { status = "Off", bites = 0 }
do
    local function onEvent(payload)
        if not alive() or type(payload) ~= "table" or payload.k ~= "bite" then
            return
        end
        Fish.bites += 1
        if Settings.BiteAlert then
            notify("A fish bit!", 2)
        end
        if Settings.AutoHook then
            task.delay(math.max(0, Settings.HookDelay) / 1000, function()
                if alive() and Settings.AutoHook then
                    Game.press("PRIMARY")
                    Fish.status = "Hooked bite #" .. Fish.bites
                end
            end)
        end
    end
    task.spawn(function()
        local remotes = ReplicatedStorage:WaitForChild("Remotes", 30)
        local ev = remotes and remotes:WaitForChild("FishingEvent", 30)
        if ev and alive() then
            bind(ev.OnClientEvent, onEvent)
        end
    end)
    Fish.onEvent = onEvent
end

--// ESP: players and wildlife \\--
local Esp = { pool = {}, arrows = {} }
do
    local OUTLINE = Color3.new(0, 0, 0)
    local WILD = { predator = Color3.fromRGB(255, 120, 40), zombie = Color3.fromRGB(150, 255, 90), prey = Color3.fromRGB(230, 230, 230) }
    local function entry(model)
        local d = Esp.pool[model]
        if not d then
            d = {
                box = mk("Square", { Thickness = 1, Filled = false, Visible = false }),
                outline = mk("Square", { Thickness = 3, Filled = false, Color = OUTLINE, Visible = false }),
                name = mk("Text", { Size = 13, Center = true, Outline = true, Visible = false }),
                info = mk("Text", { Size = 12, Center = true, Outline = true, Visible = false }),
                tracer = mk("Line", { Thickness = 1, Visible = false }),
                hpBack = mk("Line", { Thickness = 4, Color = OUTLINE, Visible = false }),
                hp = mk("Line", { Thickness = 2, Visible = false }),
            }
            Esp.pool[model] = d
        end
        return d
    end
    local function kill(d)
        for _, x in d do
            pcall(x.Remove, x)
        end
    end
    local function hide(d)
        for _, x in d do
            x.Visible = false
        end
    end
    local function colorOf(t)
        if t.kind == "wild" then
            return WILD[t.class] or WILD.prey
        end
        if t.ally then
            return Settings.AllyColor
        end
        return t.protected and Settings.SafeColor or Settings.EnemyColor
    end
    Esp.colorOf = colorOf
    local function shown(t)
        if t.kind == "player" then
            return Settings.Esp and (Settings.EspAllies or not t.ally)
        end
        if not Settings.WildEsp then
            return false
        end
        return (t.class == "predator" and Settings.WildPredators) or (t.class == "zombie" and Settings.WildZombies)
            or (t.class == "prey" and Settings.WildPrey)
    end
    -- A box from the body's size: R6 is about 4 wide and 5.5 tall; wildlife uses its bounding box.
    local function box(cam, t)
        local top, bottom
        if t.kind == "player" then
            top, bottom = t.root.Position + Vector3.new(0, 3, 0), t.root.Position - Vector3.new(0, 3, 0)
        else
            local h = t.size and t.size.Y or 3
            top, bottom = t.body + Vector3.new(0, h / 2, 0), t.body - Vector3.new(0, h / 2, 0)
        end
        local a, b = cam:WorldToViewportPoint(top), cam:WorldToViewportPoint(bottom)
        if a.Z <= 0 or b.Z <= 0 then
            return nil
        end
        local h = math.abs(b.Y - a.Y)
        local w = t.kind == "player" and h * 0.6 or math.max(h * 1.1, 8)
        local cx = (a.X + b.X) / 2
        return cx - w / 2, math.min(a.Y, b.Y), cx + w / 2, math.max(a.Y, b.Y)
    end
    function Esp.step(cam, list)
        local seen = {}
        local eye = cam.CFrame.Position
        local vp = cam.ViewportSize
        for _, t in list do
            local max = t.kind == "player" and Settings.EspMax or Settings.WildMax
            local dist = (t.body - eye).Magnitude
            if shown(t) and dist <= max then
                seen[t.model] = true
                local d = entry(t.model)
                local x1, y1, x2, y2 = box(cam, t)
                if not x1 then
                    hide(d)
                else
                    local color = colorOf(t)
                    local w, h, mid = x2 - x1, y2 - y1, (x1 + x2) / 2
                    if Settings.EspBox and d.box then
                        d.outline.Position, d.outline.Size, d.outline.Visible = Vector2.new(x1, y1), Vector2.new(w, h), true
                        d.box.Position, d.box.Size, d.box.Color, d.box.Visible = Vector2.new(x1, y1), Vector2.new(w, h), color, true
                    elseif d.box then
                        d.box.Visible, d.outline.Visible = false, false
                    end
                    local label = t.name
                    if t.kind == "player" and Settings.EspFaction and t.ally then
                        label ..= "  [ALLY]"
                    end
                    if d.name then
                        d.name.Text, d.name.Position, d.name.Color, d.name.Visible = label, Vector2.new(mid, y1 - 16), color, Settings.EspName or t.kind == "wild"
                    end
                    local bits = {}
                    if Settings.EspDist then
                        bits[#bits + 1] = ("%dm"):format(math.floor(dist + 0.5))
                    end
                    if t.kind == "player" then
                        if Settings.EspHeld and type(t.held) == "string" and t.held ~= "" then
                            bits[#bits + 1] = t.held:gsub("_", " ")
                        end
                        if Settings.EspFlags and t.protected then
                            bits[#bits + 1] = "PROTECTED"
                        end
                    else
                        bits[#bits + 1] = t.class:upper()
                    end
                    if d.info then
                        d.info.Text, d.info.Position, d.info.Color, d.info.Visible = table.concat(bits, "  "), Vector2.new(mid, y2 + 2), Color3.new(1, 1, 1), #bits > 0
                    end
                    local frac
                    if t.kind == "player" and t.maxHealth and t.maxHealth > 0 then
                        frac = t.health / t.maxHealth
                    elseif type(t.hp) == "number" and type(t.maxHp) == "number" and t.maxHp > 0 then
                        frac = t.hp / t.maxHp
                    end
                    if Settings.EspHealth and frac and d.hp then
                        frac = math.clamp(frac, 0, 1)
                        d.hpBack.From, d.hpBack.To, d.hpBack.Visible = Vector2.new(x1 - 5, y2), Vector2.new(x1 - 5, y1), true
                        d.hp.From, d.hp.To = Vector2.new(x1 - 5, y2), Vector2.new(x1 - 5, y2 - h * frac)
                        d.hp.Color, d.hp.Visible = Color3.fromRGB(255, 70, 70):Lerp(Color3.fromRGB(80, 255, 110), frac), true
                    elseif d.hp then
                        d.hp.Visible, d.hpBack.Visible = false, false
                    end
                    if Settings.EspTracer and t.kind == "player" and d.tracer then
                        d.tracer.From, d.tracer.To, d.tracer.Color, d.tracer.Visible = Vector2.new(vp.X / 2, vp.Y), Vector2.new(mid, y2), color, true
                    elseif d.tracer then
                        d.tracer.Visible = false
                    end
                end
            end
        end
        for model, d in Esp.pool do
            if not seen[model] then
                kill(d)
                Esp.pool[model] = nil
            end
        end
    end
    function Esp.arrowStep(cam, list)
        local seen = {}
        if Settings.Esp and Settings.EspArrows then
            local vp = cam.ViewportSize
            local centre = vp / 2
            local rx, ry = vp.X * Settings.ArrowRadius, vp.Y * Settings.ArrowRadius
            local eye = cam.CFrame.Position
            for _, t in list do
                if t.kind == "player" and (Settings.EspAllies or not t.ally) and (t.body - eye).Magnitude <= Settings.ArrowMax then
                    local sp, on = Targets.screen(t.body)
                    local inside = on and sp.X >= 0 and sp.X <= vp.X and sp.Y >= 0 and sp.Y <= vp.Y
                    if not inside then
                        seen[t.model] = true
                        local a = Esp.arrows[t.model]
                        if not a then
                            a = { tri = mk("Triangle", { Filled = true, Visible = false, Thickness = 1 }) }
                            Esp.arrows[t.model] = a
                        end
                        local rel = cam.CFrame:PointToObjectSpace(t.body)
                        local dir = Vector2.new(rel.X, rel.Z)
                        dir = dir.Magnitude > 1e-3 and dir.Unit or Vector2.new(0, -1)
                        local p = centre + Vector2.new(dir.X * rx, dir.Y * ry)
                        local size = Settings.ArrowSize
                        local perp = Vector2.new(-dir.Y, dir.X)
                        local base = p - dir * size * 0.5
                        if a.tri then
                            a.tri.PointA, a.tri.PointB, a.tri.PointC = p + dir * size, base + perp * size * 0.6, base - perp * size * 0.6
                            a.tri.Color, a.tri.Visible = colorOf(t), true
                        end
                    end
                end
            end
        end
        for model, a in Esp.arrows do
            if not seen[model] then
                if a.tri then
                    pcall(a.tri.Remove, a.tri)
                end
                Esp.arrows[model] = nil
            end
        end
    end
    function Esp.clear()
        for _, d in Esp.pool do
            kill(d)
        end
        for _, a in Esp.arrows do
            if a.tri then
                pcall(a.tri.Remove, a.tri)
            end
        end
        Esp.pool, Esp.arrows = {}, {}
    end
    Cleanups[#Cleanups + 1] = Esp.clear
end

--// ESP: the world (loot, nodes, bases, vehicles, charges...) \\--
-- One text label per thing, from the folders the game keeps them in. The lists are gathered a few
-- times a second (there are thousands of nodes) and only the nearest are drawn.
local WorldEsp = { labels = {}, list = {}, at = -10, status = "" }
do
    local COLORS = {
        loot = Color3.fromRGB(255, 220, 90), safe = Color3.fromRGB(255, 160, 40), ground = Color3.fromRGB(220, 220, 220),
        bag = Color3.fromRGB(255, 110, 110), tree = Color3.fromRGB(110, 200, 90), rock = Color3.fromRGB(170, 170, 190),
        ore = Color3.fromRGB(120, 210, 255), pickup = Color3.fromRGB(200, 255, 170), base = Color3.fromRGB(255, 90, 90),
        vehicle = Color3.fromRGB(160, 140, 255), charge = Color3.fromRGB(255, 40, 40), station = Color3.fromRGB(200, 170, 120),
    }
    WorldEsp.COLORS = COLORS
    local function posOf(inst)
        if inst:IsA("BasePart") then
            return inst.Position
        end
        local base = inst:GetAttribute("Base")
        if typeof(base) == "CFrame" then
            return base.Position
        elseif typeof(base) == "Vector3" then
            return base
        end
        local ok, cf = pcall(inst.GetPivot, inst)
        return ok and cf and cf.Position or nil
    end
    WorldEsp.posOf = posOf
    local function nice(s)
        return (tostring(s or ""):gsub("_", " "):upper())
    end
    -- What kind of node this is: tree, rock, ore or pickup.
    local function nodeClass(node)
        local k = tostring(node:GetAttribute("NodeKind") or "")
        if node:GetAttribute("InteractKind") == "node" then
            return "pickup"
        elseif k:sub(1, 5) == "tree_" then
            return "tree"
        elseif k == "deposit" or k:find("_node", 1, true) and k ~= "stone_node" then
            return "ore"
        end
        return "rock"
    end
    WorldEsp.nodeClass = nodeClass
    local function folder(name)
        return Workspace:FindFirstChild(name)
    end
    local function gather(eye)
        local out = {}
        local added = {}
        local function add(inst, cat, text, max)
            if added[inst] then
                return
            end
            added[inst] = true
            local p = posOf(inst)
            if p then
                local d = (p - eye).Magnitude
                if d <= max then
                    out[#out + 1] = { inst = inst, cat = cat, text = text, pos = p, dist = d }
                end
            end
        end
        if Settings.LootEsp then
            for _, m in (folder("Loot") and folder("Loot"):GetChildren() or {}) do
                local state = m:GetAttribute("State")
                if Settings.LootEmpty or state ~= "empty" then
                    local text = nice(m:GetAttribute("Kind") or "loot")
                    if state == "empty" then
                        local at = m:GetAttribute("RespawnAt")
                        text ..= type(at) == "number" and at > 0 and (" (back in %ds)"):format(math.max(0, math.floor(at - serverNow()))) or " (empty)"
                    end
                    add(m, "loot", text, Settings.LootMax)
                end
            end
            if Settings.SafeEsp then
                for _, s in (folder("Safes") and folder("Safes"):GetChildren() or {}) do
                    add(s, "safe", nice(s:GetAttribute("ContainerName") or s:GetAttribute("Tier") or "safe") .. " · " .. nice(s:GetAttribute("State")), Settings.LootMax)
                end
            end
            for _, g in (folder("GroundItems") and folder("GroundItems"):GetChildren() or {}) do
                if g:GetAttribute("InteractKind") == "bag" then
                    if Settings.BagEsp then
                        local exp = g:GetAttribute("ExpiresAt")
                        local left = type(exp) == "number" and math.max(0, math.floor(exp - serverNow())) or nil
                        add(g, "bag", nice(g:GetAttribute("Label") or "bag") .. (left and (" (gone in %d:%02d)"):format(left // 60, left % 60) or ""), Settings.LootMax)
                    end
                elseif Settings.GroundEsp then
                    add(g, "ground", nice(g:GetAttribute("ItemId")) .. " x" .. tostring(g:GetAttribute("Count") or 1), Settings.LootMax)
                end
            end
        end
        if Settings.NodeEsp then
            local nodes = {}
            for _, f in { folder("Nodes"), folder("Deposits") } do
                for _, n in f and f:GetChildren() or {} do
                    if n:GetAttribute("State") ~= "depleted" then
                        local cls = nodeClass(n)
                        if (cls == "tree" and Settings.NodeTrees) or (cls == "rock" and Settings.NodeRocks)
                            or (cls == "ore" and Settings.NodeOres) or (cls == "pickup" and Settings.NodePickups) then
                            local pct = n:GetAttribute("UnitsPct")
                            local text = nice(n:GetAttribute("Label") or n:GetAttribute("NodeKind"))
                            if type(pct) == "number" and pct < 100 then
                                text ..= (" %d%%"):format(pct)
                            end
                            local p = posOf(n)
                            if p and (p - eye).Magnitude <= Settings.NodeMax then
                                nodes[#nodes + 1] = { inst = n, cat = cls, text = text, pos = p, dist = (p - eye).Magnitude }
                            end
                        end
                    end
                end
            end
            table.sort(nodes, function(a, b)
                return a.dist < b.dist
            end)
            for i = 1, math.min(#nodes, Settings.NodeCount) do
                out[#out + 1] = nodes[i]
            end
        end
        if Settings.BaseEsp then
            local pieces = {}
            local s = folder("Structures")
            for _, b in s and s:GetChildren() or {} do
                for _, piece in b:GetChildren() do
                    local hp = piece:GetAttribute("HpPct")
                    if type(hp) == "number" and hp < Settings.BaseWeakBelow then
                        local p = posOf(piece)
                        if p and (p - eye).Magnitude <= Settings.BaseMax then
                            local name = tostring(piece.Name):match("^(%a+)") or "piece"
                            pieces[#pieces + 1] = { inst = piece, cat = "base", text = ("%s %d%% T%s"):format(nice(name), math.floor(hp), tostring(piece:GetAttribute("Tier") or "?")), pos = p, dist = (p - eye).Magnitude }
                        end
                    end
                end
            end
            table.sort(pieces, function(a, b)
                return a.dist < b.dist
            end)
            for i = 1, math.min(#pieces, Settings.BaseCount) do
                out[#out + 1] = pieces[i]
            end
        end
        if Settings.VehicleEsp then
            for _, v in (folder("Vehicles") and folder("Vehicles"):GetChildren() or {}) do
                local hp = v:GetAttribute("HpPct")
                local fuel = v:GetAttribute("Fuel")
                local mine = LocalPlayer:GetAttribute("FactionId")
                local own = mine and mine ~= "" and v:GetAttribute("FactionId") == mine
                add(v, "vehicle", ("%s%s%s%s"):format(nice(v:GetAttribute("Kind") or "vehicle"), own and " (YOURS)" or "",
                    type(hp) == "number" and (" %d%%"):format(math.floor(hp * 100)) or "", type(fuel) == "number" and (" fuel %d"):format(math.floor(fuel)) or ""), 1000)
            end
        end
        if Settings.ChargeEsp then
            for _, c in (folder("Charges") and folder("Charges"):GetChildren() or {}) do
                add(c, "charge", "CHARGE", 400)
            end
            for _, c in CollectionService:GetTagged("Charge") do
                if c:IsDescendantOf(Workspace) then
                    add(c, "charge", "CHARGE", 400)
                end
            end
        end
        if Settings.StationEsp then
            for _, tag in { "Station", "MarketTerminal" } do
                for _, st in CollectionService:GetTagged(tag) do
                    if st:IsDescendantOf(Workspace) then
                        add(st, "station", tag == "MarketTerminal" and "MARKET" or nice(st:GetAttribute("Kind") or st.Name), 300)
                    end
                end
            end
        end
        table.sort(out, function(a, b)
            return a.dist < b.dist
        end)
        return out
    end
    WorldEsp.gather = gather
    function WorldEsp.step(cam)
        local now = os.clock()
        local eye = cam.CFrame.Position
        if now - WorldEsp.at >= 0.4 then
            WorldEsp.at = now
            WorldEsp.list = gather(eye)
        end
        local used = 0
        for _, item in WorldEsp.list do
            if used >= Settings.WorldMax + Settings.NodeCount + Settings.BaseCount then
                break
            end
            if item.inst.Parent then
                local sp, on = Targets.screen(item.pos)
                if on then
                    used += 1
                    local t = WorldEsp.labels[used]
                    if t == nil then
                        t = mk("Text", { Size = 12, Center = true, Outline = true, Visible = false }) or false
                        WorldEsp.labels[used] = t
                    end
                    if t then
                        t.Text = ("%s  %dm"):format(item.text, math.floor((item.pos - eye).Magnitude + 0.5))
                        t.Position, t.Color, t.Visible = sp, COLORS[item.cat] or Color3.new(1, 1, 1), true
                    end
                end
            end
        end
        hideAll(WorldEsp.labels, used + 1)
        WorldEsp.status = ("%d things in range, %d drawn"):format(#WorldEsp.list, used)
    end
    function WorldEsp.clear()
        for _, t in WorldEsp.labels do
            if t then
                pcall(t.Remove, t)
            end
        end
        WorldEsp.labels, WorldEsp.list = {}, {}
    end
    Cleanups[#Cleanups + 1] = WorldEsp.clear
end

--// HUD: FOV circles, shot arc, target line, wall alert, vitals \\--
local Hud = { lines = {}, texts = {}, circles = {} }
do
    local function line(i)
        local l = Hud.lines[i]
        if l == nil then
            l = mk("Line", { Visible = false, Thickness = 2 }) or false
            Hud.lines[i] = l
        end
        return l
    end
    local function text(i)
        local t = Hud.texts[i]
        if t == nil then
            t = mk("Text", { Visible = false, Size = 14, Center = true, Outline = true }) or false
            Hud.texts[i] = t
        end
        return t
    end
    local function circle(i)
        local c = Hud.circles[i]
        if c == nil then
            c = mk("Circle", { Visible = false, Thickness = 1, NumSides = 48, Filled = false, Transparency = 0.6 }) or false
            Hud.circles[i] = c
        end
        return c
    end
    local function fmtTime(s)
        s = math.max(0, math.floor(s))
        return ("%d:%02d"):format(s // 60, s % 60)
    end
    function Hud.step(cam)
        local vp = cam.ViewportSize
        local centre = vp / 2
        local li, ti = 0, 0
        -- circles
        local c1, c2 = circle(1), circle(2)
        if c1 then
            c1.Position, c1.Radius, c1.Color, c1.Visible = centre, Settings.AimFOV, Color3.new(1, 1, 1), Settings.Aimbot and Settings.ShowFOV
        end
        if c2 then
            c2.Position, c2.Radius, c2.Color, c2.Visible = centre, Settings.SilentFOV, Color3.fromRGB(255, 120, 120), Settings.SilentAim and Settings.ShowSilentFOV
        end
        -- where your shot would land
        local params = Shot.cache
        if Settings.HudArc and params and Game.alive() then
            local eye = Game.eye()
            local dir = eye.LookVector
            local ignore = { cam }
            if LocalPlayer.Character then
                table.insert(ignore, LocalPlayer.Character)
            end
            local rayParams = Hud.rayParams or RaycastParams.new()
            Hud.rayParams = rayParams
            rayParams.FilterType = Enum.RaycastFilterType.Exclude
            rayParams.FilterDescendantsInstances = ignore
            local prev = Shot.at(eye.Position, dir, params, 0.05)
            local landed
            for i = 1, 40 do
                local t = 0.05 + i * 0.06
                local p = Shot.at(eye.Position, dir, params, t)
                local hit = Workspace:Raycast(prev, p - prev, rayParams)
                local a, aOn = Targets.screen(prev)
                local b, bOn = Targets.screen(hit and hit.Position or p)
                if aOn and bOn and li < 40 then
                    li += 1
                    local l = line(li)
                    if l then
                        l.From, l.To, l.Color, l.Thickness, l.Transparency, l.Visible = a, b, Color3.fromRGB(255, 230, 120), 1, 0.7, true
                    end
                end
                if hit then
                    landed = hit.Position
                    break
                end
                prev = p
            end
            if landed then
                local sp, on = Targets.screen(landed)
                if on then
                    ti += 1
                    local t = text(ti)
                    if t then
                        t.Text, t.Position, t.Color, t.Visible = ("x  %dm"):format(math.floor((landed - eye.Position).Magnitude + 0.5)), sp, Color3.fromRGB(255, 230, 120), true
                    end
                end
            end
        end
        -- the aimbot's or silent aim's target
        local target = (Settings.SilentAim and Silent.target) or (Settings.Aimbot and Aim.target) or nil
        if Settings.HudTarget and target and target.point then
            local sp, on = Targets.screen(target.point)
            if on then
                li += 1
                local l = line(li)
                if l then
                    l.From, l.To, l.Color, l.Thickness, l.Transparency, l.Visible = centre, sp, Esp.colorOf(target), 1, 0.5, true
                end
                local eye = Game.eye().Position
                local _, flight = Shot.solve(eye, target.point, target.vel, params)
                ti += 1
                local t = text(ti)
                if t then
                    t.Text = ("%s  %dm%s"):format(target.name, math.floor((target.point - eye).Magnitude + 0.5), flight and flight > 0 and ("  %.2fs"):format(flight) or "")
                    t.Position, t.Color, t.Visible = Vector2.new(centre.X, centre.Y + 30), Esp.colorOf(target), true
                end
            end
        end
        -- the walls
        if Settings.HudWalls then
            local alert = Workspace:GetAttribute("WallAlert")
            local walls = Workspace:FindFirstChild("Walls")
            local at = Workspace:GetAttribute("WallsAt") or (walls and walls:GetAttribute("WallsAt"))
            if alert or at then
                local msg = "WALLS: " .. tostring(alert or "?"):upper()
                if type(at) == "number" and at > serverNow() then
                    msg ..= "  " .. fmtTime(at - serverNow())
                end
                ti += 1
                local t = text(ti)
                if t then
                    t.Text, t.Position, t.Color, t.Visible = msg, Vector2.new(centre.X, 70), Color3.fromRGB(255, 210, 90), true
                end
            end
        end
        -- vitals
        if Settings.HudVitals then
            local bits = {}
            for _, k in { "Hunger", "Oxygen", "BodyTemp", "Bleed" } do
                local v = LocalPlayer:GetAttribute(k)
                if type(v) == "number" then
                    bits[#bits + 1] = ("%s %d"):format(k:upper(), math.floor(v + 0.5))
                end
            end
            if #bits > 0 then
                ti += 1
                local t = text(ti)
                if t then
                    t.Text, t.Position, t.Color, t.Visible = table.concat(bits, "  "), Vector2.new(centre.X, vp.Y - 120), Color3.new(1, 1, 1), true
                end
            end
        end
        hideAll(Hud.lines, li + 1)
        hideAll(Hud.texts, ti + 1)
    end
    function Hud.clear()
        for _, list in { Hud.lines, Hud.texts, Hud.circles } do
            for _, d in list do
                if d then
                    pcall(d.Remove, d)
                end
            end
        end
        Hud.lines, Hud.texts, Hud.circles = {}, {}, {}
    end
    Cleanups[#Cleanups + 1] = Hud.clear
end

--// Hit and kill feedback \\--
-- From the game's own HitConfirm: what the server applied for your strike or shot (amount, killed).
local Hits = { marks = {}, lines = {}, texts = {}, hits = 0, kills = 0 }
do
    local function play(kill)
        local id = kill and Settings.KillSoundId or Settings.HitSoundId
        if id == "" then
            return
        end
        local snd = Instance.new("Sound")
        snd.SoundId = id:match("^%d+$") and ("rbxassetid://" .. id) or id
        snd.Volume = math.clamp(Settings.HitVolume, 0, 10)
        snd.Parent = game:GetService("SoundService")
        snd:Play()
        game:GetService("Debris"):AddItem(snd, 4)
    end
    function Hits.onConfirm(payload)
        if not alive() or type(payload) ~= "table" or payload.refused == true then
            return
        end
        local amount = type(payload.amount) == "number" and payload.amount or 0
        if amount <= 0 and not payload.killed then
            return
        end
        Hits.hits += 1
        local kill = payload.killed == true
        if kill then
            Hits.kills += 1
        end
        if (kill and Settings.KillMarkers) or (not kill and Settings.HitMarkers) then
            table.insert(Hits.marks, { at = os.clock(), kill = kill, amount = amount, class = payload.targetClass })
            play(kill)
        end
    end
    task.spawn(function()
        local remotes = ReplicatedStorage:WaitForChild("Remotes", 30)
        local ev = remotes and remotes:WaitForChild("HitConfirm", 30)
        if ev and alive() then
            bind(ev.OnClientEvent, Hits.onConfirm)
        end
    end)
    function Hits.step(cam)
        local centre = cam.ViewportSize / 2
        local li, ti = 0, 0
        local i = 1
        while i <= #Hits.marks do
            local m = Hits.marks[i]
            local age = os.clock() - m.at
            if age > Settings.HitTime then
                table.remove(Hits.marks, i)
            else
                i += 1
                local fade = 1 - age / Settings.HitTime
                local gap, len = (m.kill and 7 or 5) + age * 8, Settings.HitSize * (m.kill and 1.6 or 1)
                local color = m.kill and Color3.fromRGB(255, 70, 70) or Color3.new(1, 1, 1)
                for _, d in { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } } do
                    li += 1
                    local l = Hits.lines[li]
                    if l == nil then
                        l = mk("Line", { Visible = false, Thickness = 2 }) or false
                        Hits.lines[li] = l
                    end
                    if l then
                        local dir = Vector2.new(d[1], d[2]).Unit
                        l.From, l.To, l.Color, l.Transparency, l.Visible = centre + dir * gap, centre + dir * (gap + len), color, fade, true
                    end
                end
                if (Settings.HitNumbers or m.kill) and ti < 4 then
                    ti += 1
                    local t = Hits.texts[ti]
                    if t == nil then
                        t = mk("Text", { Visible = false, Size = 15, Center = true, Outline = true }) or false
                        Hits.texts[ti] = t
                    end
                    if t then
                        local label = m.kill and "KILL" or ("%d"):format(math.floor(m.amount + 0.5))
                        t.Text, t.Position, t.Color, t.Transparency, t.Visible = label, centre + Vector2.new(18, -22 - age * 50 - (ti - 1) * 14), color, fade, true
                    end
                end
            end
        end
        hideAll(Hits.lines, li + 1)
        hideAll(Hits.texts, ti + 1)
    end
    function Hits.clear()
        for _, list in { Hits.lines, Hits.texts } do
            for _, d in list do
                if d then
                    pcall(d.Remove, d)
                end
            end
        end
        Hits.lines, Hits.texts, Hits.marks = {}, {}, {}
    end
    Cleanups[#Cleanups + 1] = Hits.clear
end

--// Visuals \\--
local Visuals = {}
do
    local saved = {}
    function Visuals.step()
        if Settings.Fullbright then
            saved.light = saved.light or { b = Lighting.Brightness, a = Lighting.Ambient, o = Lighting.OutdoorAmbient, s = Lighting.GlobalShadows }
            Lighting.Brightness, Lighting.GlobalShadows = 2, false
            Lighting.Ambient, Lighting.OutdoorAmbient = Color3.fromRGB(190, 190, 190), Color3.fromRGB(190, 190, 190)
        elseif saved.light then
            local s = saved.light
            Lighting.Brightness, Lighting.Ambient, Lighting.OutdoorAmbient, Lighting.GlobalShadows = s.b, s.a, s.o, s.s
            saved.light = nil
        end
        local atmo = Lighting:FindFirstChildOfClass("Atmosphere")
        if Settings.NoFog then
            saved.fog = saved.fog or { e = Lighting.FogEnd, d = atmo and atmo.Density, h = atmo and atmo.Haze }
            Lighting.FogEnd = 1e6
            if atmo then
                atmo.Density, atmo.Haze = 0, 0
            end
        elseif saved.fog then
            Lighting.FogEnd = saved.fog.e
            if atmo and saved.fog.d then
                atmo.Density, atmo.Haze = saved.fog.d, saved.fog.h
            end
            saved.fog = nil
        end
        local cam = Game.mod("Camera")
        if cam and type(cam.setFovOffset) == "function" then
            if Settings.FovBoost ~= 0 then
                saved.fov = true
                pcall(cam.setFovOffset, "DookieHub", Settings.FovBoost)
            elseif saved.fov then
                pcall(cam.setFovOffset, "DookieHub", 0)
                saved.fov = nil
            end
        end
    end
    Cleanups[#Cleanups + 1] = function()
        Settings.Fullbright, Settings.NoFog, Settings.FovBoost = false, false, 0
        pcall(Visuals.step)
    end
end

--// Anti-AFK \\--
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
        warn(("[Walls] %s: %s"):format(name, tostring(err)))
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
    guard("shot", Shot.update)
    guard("silent aim", Silent.step)
    guard("aimbot", Aim.step, dt)
    local list = {}
    if Settings.Esp or Settings.WildEsp then
        local ok, res = pcall(Targets.all)
        list = ok and res or {}
    end
    guard("esp", Esp.step, cam, list)
    guard("arrows", Esp.arrowStep, cam, list)
    guard("world esp", WorldEsp.step, cam)
    guard("hud", Hud.step, cam)
    guard("hits", Hits.step, cam)
    guard("visuals", Visuals.step)
end)
bind(RunService.Heartbeat, function()
    if alive() then
        guard("trigger", Trigger.step)
        guard("auto", Auto.step)
    end
end)

--// Inspect \\--
local function inspect()
    local out = {}
    local function attrs(label, inst)
        out[#out + 1] = "== " .. label
        for k, v in inst:GetAttributes() do
            out[#out + 1] = ("  %s = %s"):format(k, tostring(v))
        end
    end
    local found = {}
    for key in Game.PATHS do
        found[#found + 1] = key .. "=" .. (Game.mod(key) and "yes" or "NO")
    end
    table.sort(found)
    out[#out + 1] = "== Modules: " .. table.concat(found, " ")
    attrs("Player", LocalPlayer)
    if LocalPlayer.Character then
        attrs("My body", LocalPlayer.Character)
    end
    local shot = Shot.cache
    out[#out + 1] = ("== Held %s (%s): %s"):format(tostring(Game.held()), tostring(Shot.kindOf(Game.held())),
        shot and ("speed %.1f gravity %.1f %s"):format(shot.speed, shot.gravity, shot.live and "(live)" or "(config)") or "no projectile")
    local eye = Game.eye().Position
    local nearest, bd
    for _, t in Targets.all() do
        local d = (t.body - eye).Magnitude
        if not bd or d < bd then
            nearest, bd = t, d
        end
    end
    if nearest then
        attrs(("Nearest %s: %s (%dm)"):format(nearest.kind, nearest.name, math.floor(bd)), nearest.model)
        if nearest.player then
            attrs("Its player", nearest.player)
        end
    end
    return table.concat(out, "\n")
end

--// UI \\--
local Window = Library:CreateWindow({
    Title = "WALLS",
    Footer = "dookie hub · Ui3",
    Icon = "castle",
    Size = IsTouch and UDim2.fromOffset(520, 340) or UDim2.fromOffset(640, 520),
    ConfigFolder = "Ui3/Walls",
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
local function input(box, key, text, placeholder, tip)
    return box:AddInput(key, {
        Text = text, Placeholder = placeholder or "", Default = Settings[key] or "", Finished = true, Tooltip = tip,
        Callback = function(v)
            Settings[key] = v
        end,
    })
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

do
    local Tab = Window:AddTab("Combat", "crosshair", "Aimbot, silent aim, trigger")
    local A = Tab:AddLeftGroupbox("Aimbot", "crosshair")
    toggle(A, "Aimbot", "Aimbot", "Turns your view onto the target through the game's own camera angles, aiming above it for arrow drop and ahead of it when it moves. No mouse is moved, so it works on touch and gamepad too")
    dropdown(A, "AimWhen", "Aim when", { "While aiming", "While shooting", "Always" }, "While aiming: holding aim (right click, L2 or the aim button), or drawing a bow")
    dropdown(A, "AimPart", "Aim at", { "Head", "Body" }, "Heads take 2x from arrows")
    slider(A, "AimFOV", "Circle", 20, 600, 0, " px")
    toggle(A, "ShowFOV", "Show the circle")
    slider(A, "AimSmooth", "Smoothness", 1, 20, 0, "", "1 snaps")
    slider(A, "AimMaxDist", "Max distance", 20, 1000, 0, " studs")
    toggle(A, "AimPredict", "Lead moving targets", "Aims where they will be when the shot arrives, using the projectile's real speed")
    toggle(A, "AimVisible", "Skip targets behind walls")
    toggle(A, "StickyTarget", "Stay on one target")
    toggle(A, "AimPlayers", "Players")
    toggle(A, "AimWildlife", "Wildlife and zombies")
    toggle(A, "AimAllies", "Your faction too")
    toggle(A, "AimProtected", "Spawn-protected players too")
    status(A, function()
        return Aim.status
    end)

    local S = Tab:AddRightGroupbox("Silent aim", "target")
    toggle(S, "SilentAim", "Silent aim", "Your bow, spear or gun shot leaves toward the target (with drop and lead worked out) while your view stays where it is. The server re-flies the shot from where it left, so it counts")
    slider(S, "SilentFOV", "Circle", 20, 800, 0, " px")
    toggle(S, "ShowSilentFOV", "Show the circle")
    dropdown(S, "SilentPart", "Aim at", { "Head", "Body" })
    slider(S, "SilentMaxDist", "Max distance", 20, 1000, 0, " studs")
    toggle(S, "SilentVisible", "Skip targets behind walls")
    toggle(S, "SilentPlayers", "Players")
    toggle(S, "SilentWildlife", "Wildlife and zombies")
    toggle(S, "NoSpread", "No spread", "Bows and guns fire dead straight: the spread roll happens on your side")
    status(S, function()
        return Silent.status
    end)

    local T = Tab:AddLeftGroupbox("Trigger", "zap")
    toggle(T, "Trigger", "Triggerbot", "Taps the game's own attack button when an enemy is under your crosshair: within your weapon's reach for melee, any distance for guns. Never holds, never moves you")
    toggle(T, "TriggerMelee", "Melee")
    toggle(T, "TriggerGuns", "Guns")
    slider(T, "TriggerDelay", "Wait first", 0, 500, 0, " ms")
    slider(T, "TriggerMargin", "Stay inside reach by", 0, 2, 1, " studs")
    toggle(T, "TriggerPlayers", "Players (not your faction)")
    toggle(T, "TriggerWildlife", "Wildlife and zombies")
    status(T, function()
        return Trigger.status
    end)

    local H = Tab:AddRightGroupbox("On screen", "gauge")
    toggle(H, "HudArc", "Shot arc", "Where an arrow, spear or bullet you fire now would go, and where it lands")
    toggle(H, "HudTarget", "Target line", "Who the aimbot or silent aim is on, how far, and the shot's flight time")
    toggle(H, "HitMarkers", "Hit markers", "From the game's own hit confirm: only hits the server applied")
    toggle(H, "HitNumbers", "Damage numbers")
    toggle(H, "KillMarkers", "Kill markers")
    slider(H, "HitTime", "Marker time", 0.1, 1, 2, " s")
    input(H, "HitSoundId", "Hit sound id", "asset id (blank: silent)")
    input(H, "KillSoundId", "Kill sound id", "asset id (blank: silent)")
    status(H, function()
        return ("Hits %d, kills %d this session"):format(Hits.hits, Hits.kills)
    end)
end

do
    local Tab = Window:AddTab("ESP", "eye", "Players and wildlife")
    local E = Tab:AddLeftGroupbox("Players", "user")
    toggle(E, "Esp", "Player ESP")
    toggle(E, "EspBox", "Boxes")
    toggle(E, "EspName", "Names")
    toggle(E, "EspHealth", "Health bars")
    toggle(E, "EspHeld", "What they hold")
    toggle(E, "EspDist", "Distance")
    toggle(E, "EspFaction", "Mark your faction")
    toggle(E, "EspFlags", "Spawn protection")
    toggle(E, "EspTracer", "Tracers")
    toggle(E, "EspAllies", "Show your faction")
    slider(E, "EspMax", "Max distance", 50, 2000, 0, " studs")
    toggle(E, "EspArrows", "Off-screen arrows")
    color(E, "EnemyColor", "Enemies")
    color(E, "AllyColor", "Your faction")
    color(E, "SafeColor", "Spawn protected")

    local W = Tab:AddRightGroupbox("Wildlife", "paw-print")
    toggle(W, "WildEsp", "Wildlife ESP", "Animals, zombies and elites, by the game's own names")
    toggle(W, "WildPredators", "Predators")
    toggle(W, "WildZombies", "Zombies")
    toggle(W, "WildPrey", "Prey")
    slider(W, "WildMax", "Max distance", 30, 1000, 0, " studs")
end

do
    local Tab = Window:AddTab("World", "map", "Loot, nodes, bases")
    local L = Tab:AddLeftGroupbox("Loot", "package")
    toggle(L, "LootEsp", "Loot ESP", "Barrels, supply crates and other containers")
    toggle(L, "LootEmpty", "Empty ones too", "With when they come back")
    toggle(L, "SafeEsp", "Safes")
    toggle(L, "GroundEsp", "Items on the ground")
    toggle(L, "BagEsp", "Remains bags")
    slider(L, "LootMax", "Max distance", 30, 1500, 0, " studs")
    local N = Tab:AddRightGroupbox("Resources", "trees")
    toggle(N, "NodeEsp", "Resource ESP")
    toggle(N, "NodeTrees", "Trees")
    toggle(N, "NodeRocks", "Stone")
    toggle(N, "NodeOres", "Ores and deposits")
    toggle(N, "NodePickups", "Pickups (plants, sticks, stones)")
    slider(N, "NodeMax", "Max distance", 30, 600, 0, " studs")
    slider(N, "NodeCount", "Show the nearest", 5, 150, 0, "")
    local B = Tab:AddLeftGroupbox("Bases", "castle")
    toggle(B, "BaseEsp", "Weak base pieces", "Walls, doors and floors below the health you choose, with their tier")
    slider(B, "BaseWeakBelow", "Below", 5, 100, 0, " %")
    slider(B, "BaseMax", "Max distance", 30, 800, 0, " studs")
    slider(B, "BaseCount", "Show the nearest", 5, 100, 0, "")
    local O = Tab:AddRightGroupbox("Other", "car")
    toggle(O, "VehicleEsp", "Vehicles")
    toggle(O, "ChargeEsp", "Explosive charges")
    toggle(O, "StationEsp", "Stations and markets")
    slider(O, "WorldMax", "Most labels", 10, 200, 0, "")
    status(O, function()
        return WorldEsp.status
    end)
end

do
    local Tab = Window:AddTab("Auto", "bot", "Gather, pick up, fish")
    local G = Tab:AddLeftGroupbox("Gathering", "axe")
    toggle(G, "AutoGather", "Auto gather", "Swings your tool when you look at a tree or rock in reach, through the game's own attack button")
    toggle(G, "GatherTrees", "Trees")
    toggle(G, "GatherRocks", "Rocks and ores")
    toggle(G, "AutoPickup", "Auto pick up", "Presses the game's own interact button for what the game is already offering you to pick up")
    toggle(G, "PickupGround", "Items on the ground")
    toggle(G, "PickupNodes", "Plants, sticks and stones")
    status(G, function()
        return Auto.status
    end)
    local F = Tab:AddRightGroupbox("Fishing", "fish")
    toggle(F, "AutoHook", "Auto hook", "Hooks the fish the moment the game says it bit. The reel is still yours")
    slider(F, "HookDelay", "Hook after", 0, 600, 0, " ms")
    toggle(F, "BiteAlert", "Tell me when one bites")
    status(F, function()
        return Fish.status .. (" · bites %d"):format(Fish.bites)
    end)
end

do
    local Tab = Window:AddTab("Misc", "settings", "World and script")
    local V = Tab:AddLeftGroupbox("Visuals", "sun")
    toggle(V, "Fullbright", "Fullbright")
    toggle(V, "NoFog", "No fog")
    slider(V, "FovBoost", "Wider view", 0, 30, 0, " deg", "Added to the game's own FOV through its camera")
    toggle(V, "HudWalls", "Wall alert", "The game's wall alert and, when it says, how long until the walls")
    toggle(V, "HudVitals", "Hunger, oxygen, temperature")
    local M = Tab:AddRightGroupbox("Script", "settings")
    toggle(M, "AntiAfk", "Anti-AFK", "Stops the 20 minute idle kick")
    status(M, function()
        local ready, missing = Game.ready()
        return ready and "Game modules: found" or ("Game modules: missing " .. tostring(missing))
    end)
    M:AddButton({ Text = "Copy inspect report", Func = function()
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
    end, Tooltip = "Which game modules were found, your held weapon's shot speed, and the nearest player's attributes" })
    M:AddButton({ Text = "Unload", Func = function()
        if Genv.__WallsUnload then
            Genv.__WallsUnload()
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
end
Library:OnUnload(cleanup)
Genv.__WallsUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Loaded. Combat has aimbot, silent aim and a trigger; World and Auto have the rest", 5)
