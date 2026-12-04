--// Shaders ----------------------------------------------------------------------------
-- A client-side shader pack for any game. It runs on its own, outside the hub:
--
--   loadstring(game:HttpGet('https://raw.githubusercontent.com/iamdookie1/Rblx2/main/Universal/Shaders.lua'))()
--
-- Everything is LOCAL: only you see it, and every property it touches is put back when you unload.
-- Besides Bloom, ColorCorrection and SunRays (which can't be rebuilt in Lua) it is all made here:
--
--   Sky       A time-of-day model with its own keyframes (dawn, day, golden evening, dusk, night) that drives
--             ambient, fog, sun tint, brightness and exposure. Modes (Day, Evening, Night, Dawn, Overcast,
--             Rain, Storm, Fog) set the time, clouds, fog, rain and wind and blend in over a few seconds.
--   Rain      Drops are a pure function of time and a world-anchored grid, so rain is "already there" wherever
--             you look, and only what is in front of you is drawn. A height map of what the sky sees
--             (raycast around you, a few cells a frame) decides where each drop lands: roofs, trees, the ground
--             and you all stop it, and under cover nothing is drawn. Drops that land make rings and splashes.
--   Puddles   Rain fills a grid of water depths on whatever is open to the sky. Water flows downhill between
--             cells, soaks into grass and dirt but not concrete, collects in dips, runs off edges, drains down
--             holes and dries when the rain stops. Walking through it pushes the water and splashes. Cells
--             are created as you move and start out already wet to the amount it has been raining, so
--             nothing looks like it started when it came into view. Puddles sit on top of the ground.
--   Wet       Surfaces the rain hits darken and turn shiny, then dry again.
--   Lighting  Future lighting and shadow softness (when the executor allows it), a flashlight with real
--             shadows, lightning that lights the scene up, a vignette.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")
local Workspace = workspace
local Terrain = Workspace.Terrain
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if type(Genv.__ShadersStop) == "function" then
    pcall(Genv.__ShadersStop)
end
local Alive = true

--// Settings \\--
local S = {
    Mode = "Day", Time = 13, Cycle = false, DayLength = 8,
    Cloud = 0.05, Fog = 0.1,
    Rain = false, RainAmount = 0.6, Wind = 0.15, Puddles = true, Wet = true, Lightning = false,
    Bloom = true, BloomAmount = 0.5, Contrast = 0.08, Saturation = 0.06, SunRays = true, Vignette = 0.25,
    Future = false, Shadows = 0.35, Flashlight = false, Quality = "Med",
}
local MODES = {
    { "Day", { time = 13, cloud = 0.05, fog = 0.10, rain = 0, wind = 0.10 } },
    { "Evening", { time = 18.1, cloud = 0.20, fog = 0.18, rain = 0, wind = 0.15 } },
    { "Night", { time = 23.5, cloud = 0.10, fog = 0.20, rain = 0, wind = 0.10 } },
    { "Dawn", { time = 6.0, cloud = 0.25, fog = 0.35, rain = 0, wind = 0.05 } },
    { "Overcast", { time = 14, cloud = 0.75, fog = 0.30, rain = 0, wind = 0.25 } },
    { "Rain", { time = 15, cloud = 0.85, fog = 0.40, rain = 0.6, wind = 0.30 } },
    { "Storm", { time = 17, cloud = 1.00, fog = 0.50, rain = 1.0, wind = 0.80, light = true } },
    { "Fog", { time = 8, cloud = 0.55, fog = 0.85, rain = 0, wind = 0.05 } },
}
-- per quality: rain radius and column size, drops per column, drop parts, puddle tiles and range, map cells a frame, rings
local QUAL = {
    Low = { R = 22, cell = 3.6, K = 1, drops = 200, tiles = 110, pud = 16, budget = 40, rings = 40 },
    Med = { R = 30, cell = 3.0, K = 2, drops = 480, tiles = 240, pud = 22, budget = 70, rings = 70 },
    High = { R = 38, cell = 2.8, K = 2, drops = 800, tiles = 420, pud = 28, budget = 110, rings = 100 },
}

--// Small helpers \\--
local floor, ceil, sqrt, sin, cos, min, max, pi = math.floor, math.ceil, math.sqrt, math.sin, math.cos, math.min, math.max, math.pi
local function clamp(x, a, b) return x < a and a or (x > b and b or x) end
local function lerp(a, b, t) return a + (b - a) * t end
local function C(r, g, b) return Color3.fromRGB(r, g, b) end
local function grey(c, k)
    local l = c.R * 0.3 + c.G * 0.59 + c.B * 0.11
    return c:Lerp(Color3.new(l, l, l), clamp(k, 0, 1))
end
local function hash(x, y) -- the same numbers every time for the same cell: this is what makes rain "always there"
    local n = sin(x * 127.1 + y * 311.7) * 43758.5453
    return n - floor(n)
end
local function mk(class, props, parent)
    local o = Instance.new(class)
    for k, v in props do o[k] = v end
    o.Parent = parent
    return o
end

local Connections, Cleanups = {}, {}
local folder = mk("Folder", { Name = "Shaders" }, Workspace)
Cleanups[#Cleanups + 1] = function() folder:Destroy() end
local function part(props)
    local p = Instance.new("Part")
    p.Anchored, p.CanCollide, p.CanQuery, p.CanTouch, p.CastShadow = true, false, false, false, false
    p.TopSurface, p.BottomSurface = Enum.SurfaceType.Smooth, Enum.SurfaceType.Smooth
    for k, v in props do p[k] = v end
    p.Parent = folder
    return p
end

--// Lighting: what it was, so unload puts it back \\--
local LIGHT_PROPS = { "Ambient", "OutdoorAmbient", "Brightness", "ClockTime", "ColorShift_Top", "ColorShift_Bottom", "ExposureCompensation",
    "FogColor", "FogEnd", "FogStart", "GlobalShadows", "ShadowSoftness", "EnvironmentSpecularScale", "EnvironmentDiffuseScale" }
local origLight = {}
for _, p in LIGHT_PROPS do
    pcall(function() origLight[p] = Lighting[p] end)
end
local origTech
pcall(function() origTech = (typeof(gethiddenproperty) == "function" and gethiddenproperty(Lighting, "Technology")) or Lighting.Technology end)
local function setTech(tech)
    if not tech then return end
    if not pcall(function() Lighting.Technology = tech end) then
        pcall(function() sethiddenproperty(Lighting, "Technology", tech) end)
    end
end
Cleanups[#Cleanups + 1] = function()
    for p, v in origLight do pcall(function() Lighting[p] = v end) end
    setTech(origTech)
end

local function effect(class, props)
    local o = mk(class, props, Lighting)
    Cleanups[#Cleanups + 1] = function() o:Destroy() end
    return o
end
local Bloom = effect("BloomEffect", { Name = "ShadersBloom", Size = 24 })
local Color = effect("ColorCorrectionEffect", { Name = "ShadersColor" })
local Rays = effect("SunRaysEffect", { Name = "ShadersRays", Spread = 0.8 })

-- an Atmosphere and clouds: reuse the game's, put them back after
local Atmos = Lighting:FindFirstChildOfClass("Atmosphere")
do
    if Atmos then
        local o = { Atmos.Density, Atmos.Offset, Atmos.Color, Atmos.Decay, Atmos.Glare, Atmos.Haze }
        Cleanups[#Cleanups + 1] = function()
            Atmos.Density, Atmos.Offset, Atmos.Color, Atmos.Decay, Atmos.Glare, Atmos.Haze = table.unpack(o)
        end
    else
        Atmos = effect("Atmosphere", { Name = "ShadersAtmosphere" })
    end
end
local Clouds = Terrain:FindFirstChildOfClass("Clouds")
do
    if Clouds then
        local o = { Clouds.Cover, Clouds.Density, Clouds.Color, Clouds.Enabled }
        Cleanups[#Cleanups + 1] = function()
            Clouds.Cover, Clouds.Density, Clouds.Color, Clouds.Enabled = table.unpack(o)
        end
    else
        Clouds = mk("Clouds", { Name = "ShadersClouds" }, Terrain)
        Cleanups[#Cleanups + 1] = function() Clouds:Destroy() end
    end
end

--// Sky model: the colour of the day by hour \\--
local function K(h, amb, out, fog, tint, br, ex) return { h = h, amb = amb, out = out, fog = fog, tint = tint, br = br, ex = ex } end
local KEYS = {
    K(0, C(14, 18, 34), C(28, 36, 68), C(10, 14, 30), C(70, 80, 130), 0.5, 0.25),
    K(4.5, C(18, 22, 40), C(36, 44, 80), C(18, 24, 46), C(80, 90, 140), 0.6, 0.25),
    K(5.8, C(70, 70, 100), C(110, 100, 130), C(190, 140, 150), C(255, 160, 130), 1.0, 0.1),
    K(6.8, C(115, 100, 100), C(160, 130, 120), C(235, 175, 130), C(255, 190, 130), 1.8, 0),
    K(9, C(125, 130, 140), C(150, 160, 175), C(195, 210, 230), C(255, 244, 230), 2.5, 0),
    K(12.5, C(135, 140, 150), C(165, 175, 190), C(205, 220, 240), C(255, 255, 252), 3.0, 0),
    K(16.5, C(130, 130, 140), C(165, 170, 185), C(210, 215, 230), C(255, 245, 225), 2.6, 0),
    K(18.2, C(130, 100, 95), C(185, 135, 110), C(245, 170, 115), C(255, 150, 85), 1.9, 0.05),
    K(19.6, C(70, 56, 90), C(100, 75, 120), C(120, 80, 115), C(210, 110, 135), 1.0, 0.15),
    K(21, C(22, 26, 48), C(36, 44, 80), C(16, 20, 40), C(80, 90, 140), 0.55, 0.25),
    K(24, C(14, 18, 34), C(28, 36, 68), C(10, 14, 30), C(70, 80, 130), 0.5, 0.25),
}
local function skyAt(h)
    h = h % 24
    local a, b = KEYS[1], KEYS[2]
    for i = 1, #KEYS - 1 do
        if h >= KEYS[i].h and h <= KEYS[i + 1].h then
            a, b = KEYS[i], KEYS[i + 1]
            break
        end
    end
    local f = (h - a.h) / (b.h - a.h)
    f = f * f * (3 - 2 * f)
    return { amb = a.amb:Lerp(b.amb, f), out = a.out:Lerp(b.out, f), fog = a.fog:Lerp(b.fog, f), tint = a.tint:Lerp(b.tint, f),
        br = lerp(a.br, b.br, f), ex = lerp(a.ex, b.ex, f) }
end

-- what is shown right now: it eases toward the settings so a mode change is a slow turn, not a cut
local St = { time = S.Time, cloud = S.Cloud, fog = S.Fog, rain = 0, wind = S.Wind, flash = 0, light = 1 }
local Ctl = {} -- the menu's controls, so a mode can move their sliders

--// The world under the rain: what the sky sees, one cell per 2 studs \\--
local MC = 2
local function mkey(gx, gz) return (gx + 4096) * 8192 + (gz + 4096) end
local MapY, MapN, MapM, MapI, MapV, W = {}, {}, {}, {}, {}, {} -- ground height, normal, material, part, void (1 hole, 2 open water), water depth
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.FilterDescendantsInstances = { folder }
pcall(function() rayParams.RespectCanCollide = true end)
local DOWN = Vector3.new(0, -300, 0)
local Q = QUAL[S.Quality]
-- how much of the rain each surface soaks up instead of keeping on top
local ABSORB = {
    [Enum.Material.Grass] = 0.75, [Enum.Material.LeafyGrass] = 0.75, [Enum.Material.Ground] = 0.6, [Enum.Material.Sand] = 0.85,
    [Enum.Material.Mud] = 0.25, [Enum.Material.Slate] = 0.1, [Enum.Material.Concrete] = 0.04, [Enum.Material.Asphalt] = 0.02,
    [Enum.Material.Pavement] = 0.03, [Enum.Material.Cobblestone] = 0.1, [Enum.Material.Metal] = 0.01, [Enum.Material.DiamondPlate] = 0.01,
    [Enum.Material.Plastic] = 0.01, [Enum.Material.SmoothPlastic] = 0.01, [Enum.Material.Glass] = 0.0, [Enum.Material.Wood] = 0.1,
    [Enum.Material.WoodPlanks] = 0.08, [Enum.Material.Brick] = 0.05, [Enum.Material.Rock] = 0.1, [Enum.Material.Snow] = 0.4,
}
local Wet -- wet surfaces, defined below
local mapCursor = 0
local mapDirty = true

local function probe(gx, gz, topY)
    local x, z = gx * MC + MC / 2, gz * MC + MC / 2
    local origin = Vector3.new(x, topY, z)
    local res
    for _ = 1, 3 do
        res = Workspace:Raycast(origin, DOWN, rayParams)
        if res and res.Instance ~= Terrain and res.Instance.Transparency > 0.8 then
            origin = Vector3.new(x, res.Position.Y - 0.05, z)
            res = nil
        else
            break
        end
    end
    local k = mkey(gx, gz)
    local isNew = MapY[k] == nil
    if res then
        MapY[k], MapN[k], MapM[k], MapI[k] = res.Position.Y, res.Normal.Y, res.Material, res.Instance
        MapV[k] = res.Material == Enum.Material.Water and 2 or nil
        if St.rain > 0.1 and S.Wet and Wet then Wet.touch(res.Instance, St.rain) end
    else
        MapY[k], MapN[k], MapM[k], MapI[k], MapV[k] = topY - 300, 1, nil, nil, 1
    end
    if isNew then mapDirty = true end
    return k, isNew
end

-- How long it has been raining, so cells made now start out as wet as the rest of the world.
local Mem = 0

--// Pools \\--
local drops, tiles, rings, beads = {}, {}, {}, {}
local dropCF, tileCF, tileBucket = {}, {}, {}
local ringAge, ringMax, ringD, ringPos, ringNext = {}, {}, {}, {}, 0
local bPos, bVel, bLife = {}, {}, {}
local beadNext = 0
local HIDE = CFrame.new(0, -5e4, 0)

local function clearPools()
    for _, list in { drops, tiles, rings, beads } do
        for _, p in list do p:Destroy() end
        table.clear(list)
    end
    table.clear(dropCF) table.clear(tileCF) table.clear(tileBucket)
    table.clear(ringAge) table.clear(ringMax) table.clear(ringD) table.clear(ringPos)
    table.clear(bPos) table.clear(bVel) table.clear(bLife)
end
local function buildPools()
    clearPools()
    Q = QUAL[S.Quality]
    for i = 1, Q.drops do
        drops[i] = part({ Shape = Enum.PartType.Cylinder, Size = Vector3.new(2.4, 0.06, 0.06), Transparency = 0.55, Material = Enum.Material.SmoothPlastic,
            Color = C(205, 218, 238), CFrame = HIDE })
        dropCF[i] = HIDE
    end
    for i = 1, Q.tiles do
        tiles[i] = part({ Size = Vector3.new(MC, 0.05, MC), Material = Enum.Material.SmoothPlastic, Transparency = 1, CFrame = HIDE })
        tileCF[i], tileBucket[i] = HIDE, 0
    end
    for i = 1, Q.rings do
        rings[i] = part({ Shape = Enum.PartType.Cylinder, Size = Vector3.new(0.03, 0.3, 0.3), Transparency = 1, Material = Enum.Material.SmoothPlastic,
            Color = C(230, 240, 255), CFrame = HIDE })
        ringAge[i], ringMax[i], ringD[i], ringPos[i] = 1, 0, 1, Vector3.zero
    end
    for i = 1, 60 do
        beads[i] = part({ Shape = Enum.PartType.Ball, Size = Vector3.new(0.13, 0.13, 0.13), Transparency = 1, Material = Enum.Material.SmoothPlastic,
            Color = C(220, 235, 255), CFrame = HIDE })
        bPos[i], bVel[i], bLife[i] = Vector3.zero, Vector3.zero, 0
    end
    ringNext, beadNext = 0, 0
end
Cleanups[#Cleanups + 1] = clearPools

local function addRing(pos, maxD, life)
    ringNext = ringNext % #rings + 1
    ringAge[ringNext], ringMax[ringNext], ringD[ringNext], ringPos[ringNext] = 0, life or 0.45, maxD, pos
end
local function addBeads(pos, n, speed)
    for _ = 1, n do
        beadNext = beadNext % #beads + 1
        bPos[beadNext] = pos
        bVel[beadNext] = Vector3.new((math.random() - 0.5) * speed, speed * (0.7 + math.random() * 0.8), (math.random() - 0.5) * speed)
        bLife[beadNext] = 0.35 + math.random() * 0.2
    end
end

local function updateEffects(dt)
    for i = 1, #rings do
        local a = ringAge[i]
        if a < ringMax[i] then
            a += dt
            ringAge[i] = a
            local p = rings[i]
            if a >= ringMax[i] then
                p.Transparency = 1
            else
                local k = a / ringMax[i]
                local d = 0.25 + ringD[i] * k
                p.Size = Vector3.new(0.03, d, d)
                p.Transparency = 0.45 + 0.55 * k
                p.CFrame = CFrame.new(ringPos[i]) * CFrame.Angles(0, 0, pi / 2)
            end
        end
    end
    for i = 1, #beads do
        if bLife[i] > 0 then
            bLife[i] -= dt
            local p = beads[i]
            if bLife[i] <= 0 then
                p.Transparency = 1
            else
                bVel[i] += Vector3.new(0, -55 * dt, 0)
                bPos[i] += bVel[i] * dt
                p.Transparency = 0.2
                p.Position = bPos[i]
            end
        end
    end
end

--// Wet surfaces \\--
Wet = { list = {}, count = 0 }
function Wet.touch(inst, rain)
    local e = Wet.list[inst]
    if not e then
        if Wet.count >= 140 or not inst:IsA("BasePart") or inst:IsA("Terrain") or inst.Transparency > 0.3 or inst.Material == Enum.Material.Neon
            or inst.Material == Enum.Material.Glass or inst.Material == Enum.Material.ForceField then
            return
        end
        e = { amt = 0, color = inst.Color, refl = inst.Reflectance, shown = -1 }
        Wet.list[inst] = e
        Wet.count += 1
    end
    e.amt = min(1, e.amt + rain * 0.12)
end
local function restoreWet(inst, e)
    pcall(function()
        inst.Color = e.color
        inst.Reflectance = e.refl
    end)
end
function Wet.update(dt)
    for inst, e in Wet.list do
        if not inst.Parent then
            Wet.list[inst] = nil
            Wet.count -= 1
        else
            if St.rain < 0.05 or not S.Wet then e.amt -= dt * (S.Wet and 0.012 or 0.2) end
            if e.amt <= 0 then
                restoreWet(inst, e)
                Wet.list[inst] = nil
                Wet.count -= 1
            elseif math.abs(e.amt - e.shown) > 0.03 then
                e.shown = e.amt
                inst.Color = e.color:Lerp(Color3.new(0, 0, 0), 0.3 * e.amt)
                inst.Reflectance = max(e.refl, min(0.4, 0.4 * e.amt))
            end
        end
    end
end
Cleanups[#Cleanups + 1] = function()
    for inst, e in Wet.list do restoreWet(inst, e) end
    Wet.list = {}
end

--// Rain \\--
local Keys, keyCx, keyCz = {}, 0, 0
local lastDropN = 0
local colorStamp = -1

local function hitAt(x, z)
    local y = MapY[mkey(floor(x / MC), floor(z / MC))]
    return y == nil and 1e9 or y -- not known yet: nothing is drawn there
end

local function updateMap(camPos, root)
    local cx, cz = floor(camPos.X / MC), floor(camPos.Z / MC)
    keyCx, keyCz = cx, cz
    local half = ceil((max(Q.R, Q.pud) + 6) / MC)
    local side = half * 2 + 1
    local total = side * side
    local topY = camPos.Y + 60
    for _ = 1, Q.budget do
        mapCursor = (mapCursor + 1) % total
        local gx, gz = cx - half + mapCursor % side, cz - half + floor(mapCursor / side)
        if (gx - cx) ^ 2 + (gz - cz) ^ 2 <= half * half then
            local k, isNew = probe(gx, gz, topY)
            if isNew and not MapV[k] then
                -- a cell made now starts as wet as it has been raining: a film that the flow turns into puddles
                local ab = ABSORB[MapM[k]] or 0.15
                if MapN[k] > 0.85 then
                    W[k] = clamp(Mem * 0.00035, 0, 0.08) * (0.4 + 0.6 * hash(gx, gz)) * (1 - ab)
                end
            end
        end
    end
    -- the cells around you every frame: you and what you stand on move
    if root then
        local rx, rz = floor(root.Position.X / MC), floor(root.Position.Z / MC)
        for dx = -1, 1 do
            for dz = -1, 1 do
                probe(rx + dx, rz + dz, root.Position.Y + 60)
            end
        end
    end
end

local function rebuildKeys(camPos)
    -- forget what is far away, and sort what is left by distance from the camera
    local half = ceil((max(Q.R, Q.pud) + 6) / MC) + 3
    table.clear(Keys)
    for k in MapY do
        local gx, gz = floor(k / 8192) - 4096, k % 8192 - 4096
        if (gx - keyCx) ^ 2 + (gz - keyCz) ^ 2 > half * half then
            MapY[k], MapN[k], MapM[k], MapI[k], MapV[k], W[k] = nil, nil, nil, nil, nil, nil
        else
            Keys[#Keys + 1] = k
        end
    end
    local cx, cz = camPos.X, camPos.Z
    local function d2(k)
        local x, z = (floor(k / 8192) - 4096) * MC + MC / 2 - cx, (k % 8192 - 4096) * MC + MC / 2 - cz
        return x * x + z * z
    end
    local dist = {}
    for _, k in Keys do dist[k] = d2(k) end
    table.sort(Keys, function(a, b) return dist[a] < dist[b] end)
    mapDirty = false
end

local function updateRain(dt, t, cam)
    local camPos, look = cam.CFrame.Position, cam.CFrame.LookVector
    local I = St.rain
    local R, cs = Q.R, Q.cell
    local n = 0
    if I > 0.02 then
        local span = ceil(R / cs)
        local gx0, gz0 = floor(camPos.X / cs), floor(camPos.Z / cs)
        local gust = 0.75 + 0.25 * sin(t * 0.45) + 0.1 * sin(t * 1.9)
        local wspd = St.wind * 16 * gust
        local wx, wz = cos(0.7) * wspd, sin(0.7) * wspd
        local topY = ceil((camPos.Y + 26) / 8) * 8
        local H = 44
        local ori = CFrame.lookAt(Vector3.zero, Vector3.new(wx, -58, wz)) * CFrame.Angles(0, pi / 2, 0)
        local dirV = Vector3.new(wx, -58, wz).Unit
        local lx, lz = look.X, look.Z
        local lenH = sqrt(lx * lx + lz * lz)
        local R2 = R * R
        local cap = #drops
        for ix = -span, span do
            for iz = -span, span do
                local gx, gz = gx0 + ix, gz0 + iz
                local ccx, ccz = (gx + 0.5) * cs - camPos.X, (gz + 0.5) * cs - camPos.Z
                local d2 = ccx * ccx + ccz * ccz
                if d2 <= R2 then
                    local visible = true
                    if lenH > 0.35 and d2 > 49 then
                        visible = (ccx * lx + ccz * lz) / (sqrt(d2) * lenH) > -0.2 -- behind you: not drawn
                    end
                    if visible then
                        for kk = 1, Q.K do
                            local seed = gx * 7.13 + gz * 3.77 + kk * 19.1
                            if hash(seed, 4) < I then
                                local r1, r2, r3 = hash(seed, 1), hash(seed, 2), hash(seed, 3)
                                local v = 52 + r3 * 14
                                local ph = r3 * 7.3 + r1
                                local u = (t * v / H + ph) % 1
                                local age = u * H / v
                                local x = (gx + r1) * cs + wx * age
                                local z = (gz + r2) * cs + wz * age
                                local y = topY - u * H
                                local hy = hitAt(x, z)
                                if y > hy then
                                    if n < cap then
                                        n += 1
                                        dropCF[n] = CFrame.new(x - dirV.X * 1.2, y - dirV.Y * 1.2, z - dirV.Z * 1.2) * ori
                                    end
                                elseif hy < 1e8 then
                                    -- the drop reached what the sky sees this frame: it lands
                                    local uHit = (topY - hy) / H
                                    local u0 = ((t - dt) * v / H + ph) % 1
                                    if u0 < uHit and u >= uHit and uHit < 1 and d2 < 256 and math.random() < 0.4 then
                                        local pos = Vector3.new(x, hy + 0.04, z)
                                        local k = mkey(floor(x / MC), floor(z / MC))
                                        local wet = (W[k] or 0) > 0.02
                                        addRing(pos, wet and 0.9 or 0.45, wet and 0.5 or 0.3)
                                        if math.random() < 0.25 and d2 < 100 then addBeads(pos, 2, wet and 2.2 or 3.4) end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    for i = n + 1, lastDropN do dropCF[i] = HIDE end
    lastDropN = n
    Workspace:BulkMoveTo(drops, dropCF, Enum.BulkMoveMode.FireCFrameChanged)
    -- drops are bright in the day and dim at night
    local stamp = floor(St.light * 8) + (I > 0.5 and 100 or 0)
    if stamp ~= colorStamp then
        colorStamp = stamp
        local c = C(205, 218, 238):Lerp(C(30, 36, 50), 1 - St.light)
        for _, p in drops do p.Color = c end
    end
end

--// Puddles \\--
local FLOW, RAIN_RATE, SOAK, EVAP = 0.2, 0.010, 0.002, 0.0004
local anyWater = false
local tilesShown = false
local function simStep(dt)
    local rainI = St.rain
    Mem = rainI > 0.05 and min(Mem + dt * rainI, 400) or max(Mem - dt * 0.3, 0)
    local dW = {}
    local any = false
    for i = 1, #Keys do
        local k = Keys[i]
        local void = MapV[k]
        local w = W[k] or 0
        if not void then
            local ab = ABSORB[MapM[k]] or 0.15
            if rainI > 0 and S.Puddles then w += rainI * RAIN_RATE * dt * (1 - ab) end
            if w > 0 then w = max(0, w - (ab * SOAK + (1 - rainI) * EVAP) * dt) end
            if w > 1.6 then w = 1.6 end
        else
            w = 0
        end
        W[k] = w
        if w > 0.004 then any = true end
        if w > 0.0004 then
            local y = MapY[k]
            local s = y + w
            local n1, n2, n3, n4 = k + 1, k - 1, k + 8192, k - 8192
            local f1, f2, f3, f4 = 0, 0, 0, 0
            local y1, y2, y3, y4 = MapY[n1], MapY[n2], MapY[n3], MapY[n4]
            if y1 then local d = s - (y1 + (W[n1] or 0)) if d > 0.003 then f1 = d * FLOW end end
            if y2 then local d = s - (y2 + (W[n2] or 0)) if d > 0.003 then f2 = d * FLOW end end
            if y3 then local d = s - (y3 + (W[n3] or 0)) if d > 0.003 then f3 = d * FLOW end end
            if y4 then local d = s - (y4 + (W[n4] or 0)) if d > 0.003 then f4 = d * FLOW end end
            local tot = f1 + f2 + f3 + f4
            if tot > 0 then
                if tot > w * 0.95 then
                    local sc = w * 0.95 / tot
                    f1, f2, f3, f4, tot = f1 * sc, f2 * sc, f3 * sc, f4 * sc, w * 0.95
                end
                dW[k] = (dW[k] or 0) - tot
                if f1 > 0 then dW[n1] = (dW[n1] or 0) + f1 end
                if f2 > 0 then dW[n2] = (dW[n2] or 0) + f2 end
                if f3 > 0 then dW[n3] = (dW[n3] or 0) + f3 end
                if f4 > 0 then dW[n4] = (dW[n4] or 0) + f4 end
            end
        end
    end
    for k, d in dW do
        local nw = (W[k] or 0) + d
        if nw < 0 or MapV[k] then nw = 0 end
        W[k] = nw
        if nw > 0.004 then any = true end
    end
    anyWater = any
end

local stepT = 0
local function wade(dt)
    local ch = LocalPlayer.Character
    local root = ch and ch:FindFirstChild("HumanoidRootPart")
    local hum = ch and ch:FindFirstChildOfClass("Humanoid")
    if not (root and hum) then return end
    local v = root.AssemblyLinearVelocity
    local sp = sqrt(v.X * v.X + v.Z * v.Z)
    local feetY = root.Position.Y - (hum.HipHeight + root.Size.Y / 2)
    local gx, gz = floor(root.Position.X / MC), floor(root.Position.Z / MC)
    local k = mkey(gx, gz)
    local w = W[k]
    if w and w > 0.02 and sp > 2 and hum.FloorMaterial ~= Enum.Material.Air then
        -- you push the water ahead of you
        local ax, az = floor((root.Position.X + v.X / sp * MC) / MC), floor((root.Position.Z + v.Z / sp * MC) / MC)
        local ak = mkey(ax, az)
        if MapY[ak] and ak ~= k and not MapV[ak] then
            local moved = w * min(0.5, 0.03 * sp * dt * 6)
            W[k] -= moved
            W[ak] = (W[ak] or 0) + moved
        end
        stepT += dt
        if stepT > 0.16 then
            stepT = 0
            local pos = Vector3.new(root.Position.X, MapY[k] + w + 0.05, root.Position.Z)
            addRing(pos, 1 + sp * 0.07, 0.55)
            addBeads(pos, 3, 2 + sp * 0.12)
        end
    end
    return feetY
end

local function renderPuddles(camPos, look)
    local used = 0
    local r2 = Q.pud * Q.pud
    local cx, cy, cz = camPos.X, camPos.Y, camPos.Z
    local lb = floor(St.light * 4)
    local base = C(70, 92, 115):Lerp(C(8, 12, 20), 1 - St.light)
    local lx, ly, lz = look.X, look.Y, look.Z
    local cap = #tiles
    for i = 1, #Keys do
        if used >= cap then break end
        local k = Keys[i]
        local w = W[k]
        if w and w > 0.012 and not MapV[k] and MapN[k] > 0.85 then
            local gx, gz = floor(k / 8192) - 4096, k % 8192 - 4096
            local x, z = gx * MC + MC / 2, gz * MC + MC / 2
            local dx, dy, dz = x - cx, MapY[k] - cy, z - cz
            local d2 = dx * dx + dz * dz
            if d2 > r2 then break end -- sorted by distance: the rest are farther
            local dist = sqrt(d2 + dy * dy)
            if dist < 6 or (dx * lx + dy * ly + dz * lz) > 0.2 * dist then
                used += 1
                -- always on top of the ground: tiles never go below what the ray found
                tileCF[used] = CFrame.new(x, MapY[k] + min(w, 1.6) + 0.04 + ((gx + gz) % 2) * 0.003, z)
                local b = (w < 0.04 and 1 or (w < 0.12 and 2 or (w < 0.35 and 3 or 4))) * 10 + lb
                if tileBucket[used] ~= b then
                    tileBucket[used] = b
                    local depth = floor(b / 10)
                    local p = tiles[used]
                    p.Transparency = ({ 0.8, 0.62, 0.42, 0.28 })[depth]
                    p.Reflectance = ({ 0.3, 0.45, 0.6, 0.7 })[depth]
                    p.Color = base
                end
            end
        end
    end
    for i = used + 1, cap do
        if tileBucket[i] ~= 0 then
            tileBucket[i] = 0
            tileCF[i] = HIDE
            tiles[i].Transparency = 1
        end
    end
    Workspace:BulkMoveTo(tiles, tileCF, Enum.BulkMoveMode.FireCFrameChanged)
    tilesShown = used > 0
end

--// Lightning \\--
local nextStrike = 0
local function strike(camPos)
    St.flash = 1
    local a = math.random() * pi * 2
    local top = camPos + Vector3.new(cos(a) * (150 + math.random() * 150), 160, sin(a) * (150 + math.random() * 150))
    local ground = Vector3.new(top.X + (math.random() - 0.5) * 60, camPos.Y - 20, top.Z + (math.random() - 0.5) * 60)
    local made = {}
    local function bolt(p1, p2, disp, w, depth)
        local d = (p2 - p1).Magnitude
        if d < 6 or #made > 120 then
            made[#made + 1] = part({ Size = Vector3.new(w, w, d), CFrame = CFrame.lookAt(p1, p2) * CFrame.new(0, 0, -d / 2),
                Material = Enum.Material.Neon, Color = C(205, 220, 255) })
            return
        end
        local m = (p1 + p2) / 2 + Vector3.new((math.random() - 0.5) * 2, (math.random() - 0.5) * 0.6, (math.random() - 0.5) * 2) * disp
        bolt(p1, m, disp / 2, w, depth)
        bolt(m, p2, disp / 2, w, depth)
        if depth < 2 and math.random() < 0.18 then
            bolt(m, m + Vector3.new((math.random() - 0.5) * d, -d * 0.7, (math.random() - 0.5) * d), disp / 2, w * 0.5, depth + 1)
        end
    end
    bolt(top, ground, 40, 1.2, 0)
    task.delay(0.14, function()
        for _, p in made do p:Destroy() end
    end)
end

--// Applying the sky \\--
local light, lightPart
local function applyLighting(dt, t)
    -- ease toward the settings
    local a = 1 - math.exp(-dt * 1.2)
    St.cloud += (S.Cloud - St.cloud) * a
    St.fog += (S.Fog - St.fog) * a
    St.wind += (S.Wind - St.wind) * a
    St.rain += ((S.Rain and S.RainAmount or 0) - St.rain) * (1 - math.exp(-dt * 0.6))
    if S.Cycle then
        S.Time = (S.Time + dt * 24 / (S.DayLength * 60)) % 24
        St.time = S.Time
    else
        St.time = (St.time + (((S.Time - St.time + 12) % 24) - 12) * a) % 24
    end
    St.flash = max(0, St.flash - dt * 4.5)
    local k = skyAt(St.time)
    local cl, fl = St.cloud, St.flash
    St.light = clamp(k.br * (1 - 0.55 * cl) / 3, 0.1, 1)
    Lighting.ClockTime = St.time
    Lighting.Ambient = grey(k.amb, cl * 0.7):Lerp(Color3.new(1, 1, 1), fl * 0.5)
    Lighting.OutdoorAmbient = grey(k.out, cl * 0.7):Lerp(Color3.new(1, 1, 1), fl * 0.5)
    Lighting.Brightness = k.br * (1 - 0.55 * cl) + fl * 4
    Lighting.ColorShift_Top = grey(k.tint, cl * 0.8)
    Lighting.ExposureCompensation = k.ex + fl * 0.4
    Lighting.GlobalShadows = true
    Lighting.ShadowSoftness = S.Shadows
    Lighting.EnvironmentSpecularScale = 1
    Lighting.EnvironmentDiffuseScale = 1
    local fogEnd = lerp(5000, 120, St.fog ^ 0.55)
    Lighting.FogColor = grey(k.fog, cl * 0.6):Lerp(Color3.new(1, 1, 1), fl * 0.3)
    Lighting.FogEnd = fogEnd
    Lighting.FogStart = fogEnd * 0.1
    -- haze and clouds
    Atmos.Density = 0.12 + 0.3 * St.fog + 0.08 * cl
    Atmos.Haze = 0.4 + 3 * cl
    Atmos.Glare = 0.25 * (1 - cl)
    Atmos.Offset = 0.2
    Atmos.Color = grey(k.fog, cl * 0.6)
    Atmos.Decay = k.out:Lerp(Color3.new(0, 0, 0), 0.3)
    Clouds.Enabled = cl > 0.12
    Clouds.Cover = 0.25 + 0.65 * cl
    Clouds.Density = 0.4 + 0.5 * cl
    Clouds.Color = grey(k.out, 0.4):Lerp(Color3.new(1, 1, 1), 0.35 * (1 - cl))
    -- post effects
    Bloom.Enabled = S.Bloom
    Bloom.Intensity = S.BloomAmount * (1 + (1 - St.light) * 0.6)
    Bloom.Threshold = lerp(1.0, 0.8, 1 - St.light)
    Color.Brightness = fl * 0.12
    Color.Contrast = S.Contrast + 0.05 * cl
    Color.Saturation = S.Saturation - 0.18 * cl - 0.1 * (1 - St.light)
    Color.TintColor = Color3.new(1, 1, 1):Lerp(k.tint, 0.22 * (1 - cl))
    Rays.Enabled = S.SunRays
    Rays.Intensity = 0.25 * (1 - cl) * clamp(k.br / 2.5, 0, 1)
    -- lightning
    if S.Lightning and St.rain > 0.5 and t > nextStrike then
        nextStrike = t + 5 + math.random() * 12
        local cam = Workspace.CurrentCamera
        if cam then strike(cam.CFrame.Position) end
    end
end

local function setTechnology()
    if S.Future then
        setTech(Enum.Technology.Future)
    else
        setTech(origTech)
    end
end

--// Flashlight: a spot light that casts shadows \\--
local function updateFlashlight(cam)
    if S.Flashlight then
        if not lightPart then
            lightPart = part({ Size = Vector3.new(0.2, 0.2, 0.2), Transparency = 1 })
            light = mk("SpotLight", { Range = 70, Angle = 55, Brightness = 5, Shadows = true, Face = Enum.NormalId.Front,
                Color = C(255, 244, 225) }, lightPart)
        end
        lightPart.CFrame = cam.CFrame * CFrame.new(0.5, -0.4, -0.6)
    elseif lightPart then
        lightPart:Destroy()
        lightPart, light = nil, nil
    end
end

--// Vignette \\--
local ScreenGuiParent = (typeof(gethui) == "function" and gethui()) or game:GetService("CoreGui")
if not pcall(function() local f = Instance.new("Folder") f.Parent = ScreenGuiParent f:Destroy() end) then
    ScreenGuiParent = LocalPlayer:WaitForChild("PlayerGui")
end
local overlay = mk("ScreenGui", { Name = "ShadersOverlay", ResetOnSpawn = false, IgnoreGuiInset = true, DisplayOrder = 50 }, ScreenGuiParent)
Cleanups[#Cleanups + 1] = function() overlay:Destroy() end
local vignette = {}
for _, sp in { { UDim2.new(1, 0, 0.3, 0), UDim2.new(), 90 }, { UDim2.new(1, 0, 0.3, 0), UDim2.new(0, 0, 0.7, 0), 270 },
    { UDim2.new(0.24, 0, 1, 0), UDim2.new(), 0 }, { UDim2.new(0.24, 0, 1, 0), UDim2.new(0.76, 0, 0, 0), 180 } } do
    local f = mk("Frame", { Size = sp[1], Position = sp[2], BackgroundColor3 = Color3.new(0, 0, 0), BorderSizePixel = 0 }, overlay)
    vignette[#vignette + 1] = mk("UIGradient", { Rotation = sp[3] }, f)
end
local function setVignette()
    local edge = 1 - 0.85 * S.Vignette
    for _, g in vignette do
        g.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, edge), NumberSequenceKeypoint.new(1, 1) })
    end
end

--// Modes \\--
local MODEDATA = {}
for _, m in MODES do MODEDATA[m[1]] = m[2] end
local pills = {}
local function paintPills() end
local function applyMode(name)
    local m = MODEDATA[name]
    if not m then return end
    S.Mode = name
    local function set(key, v)
        S[key] = v
        if Ctl[key] then Ctl[key].set(v) end
    end
    set("Time", m.time)
    set("Cloud", m.cloud)
    set("Fog", m.fog)
    set("Wind", m.wind)
    set("Rain", m.rain > 0)
    if m.rain > 0 then set("RainAmount", m.rain) end
    set("Lightning", m.light == true)
    paintPills()
end

--// Menu \\--
local gui = mk("ScreenGui", { Name = "ShadersMenu", ResetOnSpawn = false, IgnoreGuiInset = true, DisplayOrder = 999 }, ScreenGuiParent)
Cleanups[#Cleanups + 1] = function() gui:Destroy() end
local BG, PANEL, STROKE, TRACK = C(15, 17, 24), C(24, 27, 38), C(60, 66, 90), C(44, 49, 68)
local TEXT, DIM = C(238, 241, 252), C(140, 148, 176)
local ACCENT, ACCENT2 = C(96, 165, 255), C(160, 120, 255)
local FONT, BOLD = Enum.Font.GothamMedium, Enum.Font.GothamBold
local function round(o, r) mk("UICorner", { CornerRadius = UDim.new(0, r or 8) }, o) end
local function label(parent, text, props)
    props = props or {}
    props.Text, props.Font, props.TextColor3 = text, props.Font or FONT, props.TextColor3 or TEXT
    props.TextSize, props.BackgroundTransparency = props.TextSize or 13, 1
    props.TextXAlignment = props.TextXAlignment or Enum.TextXAlignment.Left
    return mk("TextLabel", props, parent)
end

local main = mk("Frame", { Size = UDim2.fromOffset(330, 468), AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0.02, 0, 0.5, 0), BackgroundColor3 = BG,
    BorderSizePixel = 0, ClipsDescendants = true }, gui)
round(main, 14)
mk("UIStroke", { Color = STROKE, Transparency = 0.5, Thickness = 1 }, main)
local scale = mk("UIScale", {}, main)
local function fit()
    local cam = Workspace.CurrentCamera
    if cam then
        local vp = cam.ViewportSize
        scale.Scale = clamp(min(vp.X / 380, vp.Y / 500), 0.7, 1.1)
    end
end
fit()
if Workspace.CurrentCamera then
    Connections[#Connections + 1] = Workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(fit)
end

-- header
local head = mk("Frame", { Size = UDim2.new(1, 0, 0, 46), BackgroundColor3 = PANEL, BorderSizePixel = 0 }, main)
mk("UIGradient", { Color = ColorSequence.new(C(34, 40, 62), C(24, 27, 38)), Rotation = 0 }, head)
local dot = mk("Frame", { Size = UDim2.fromOffset(8, 8), Position = UDim2.fromOffset(14, 19), BackgroundColor3 = ACCENT, BorderSizePixel = 0 }, head)
round(dot, 4)
mk("UIGradient", { Color = ColorSequence.new(ACCENT, ACCENT2), Rotation = 45 }, dot)
label(head, "SHADERS", { Size = UDim2.new(0, 120, 1, 0), Position = UDim2.fromOffset(30, 0), Font = BOLD, TextSize = 14 })
local modeLabel = label(head, S.Mode, { Size = UDim2.new(0, 120, 1, 0), Position = UDim2.fromOffset(104, 0), TextColor3 = DIM, TextSize = 12 })
local function headBtn(text, x, col)
    local b = mk("TextButton", { Size = UDim2.fromOffset(30, 26), Position = UDim2.new(1, x, 0, 10), BackgroundColor3 = col or TRACK, BorderSizePixel = 0,
        Text = text, Font = BOLD, TextSize = 15, TextColor3 = TEXT, AutoButtonColor = true }, head)
    round(b, 8)
    return b
end
local minBtn = headBtn("–", -72)
local closeBtn = headBtn("×", -38, C(150, 55, 70))

local body = mk("Frame", { Size = UDim2.new(1, 0, 1, -46), Position = UDim2.fromOffset(0, 46), BackgroundTransparency = 1 }, main)

-- mode pills
local pillRow = mk("ScrollingFrame", { Size = UDim2.new(1, -16, 0, 34), Position = UDim2.fromOffset(8, 8), BackgroundTransparency = 1, BorderSizePixel = 0,
    ScrollBarThickness = 0, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.X, ScrollingDirection = Enum.ScrollingDirection.X }, body)
mk("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), VerticalAlignment = Enum.VerticalAlignment.Center }, pillRow)
for _, m in MODES do
    local b = mk("TextButton", { Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, BackgroundColor3 = PANEL, BorderSizePixel = 0,
        Text = m[1], Font = FONT, TextSize = 12, TextColor3 = DIM, AutoButtonColor = false }, pillRow)
    mk("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) }, b)
    round(b, 14)
    pills[m[1]] = b
    b.MouseButton1Click:Connect(function() applyMode(m[1]) end)
end
paintPills = function()
    modeLabel.Text = S.Mode
    for name, b in pills do
        local on = name == S.Mode
        TweenService:Create(b, TweenInfo.new(0.15), { BackgroundColor3 = on and ACCENT or PANEL, TextColor3 = on and C(10, 14, 28) or DIM }):Play()
    end
end

-- tabs
local tabRow = mk("Frame", { Size = UDim2.new(1, -16, 0, 30), Position = UDim2.fromOffset(8, 48), BackgroundTransparency = 1 }, body)
mk("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4) }, tabRow)
local pages, tabs, current = {}, {}, nil
local function showTab(name)
    current = name
    for n, pg in pages do pg.Visible = n == name end
    for n, tb in tabs do
        local on = n == name
        tb.TextColor3 = on and TEXT or DIM
        tb.Underline.BackgroundTransparency = on and 0 or 1
    end
end
local function newTab(name)
    local tb = mk("TextButton", { Size = UDim2.new(0.25, -3, 1, 0), BackgroundTransparency = 1, Text = name, Font = BOLD, TextSize = 13, TextColor3 = DIM,
        AutoButtonColor = false }, tabRow)
    mk("Frame", { Name = "Underline", Size = UDim2.new(1, -12, 0, 2), Position = UDim2.new(0, 6, 1, -2), BackgroundColor3 = ACCENT, BorderSizePixel = 0,
        BackgroundTransparency = 1 }, tb)
    tabs[name] = tb
    tb.MouseButton1Click:Connect(function() showTab(name) end)
    local pg = mk("ScrollingFrame", { Size = UDim2.new(1, -16, 1, -88), Position = UDim2.fromOffset(8, 82), BackgroundTransparency = 1, BorderSizePixel = 0,
        ScrollBarThickness = 3, ScrollBarImageColor3 = STROKE, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Visible = false }, body)
    mk("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, pg)
    mk("UIPadding", { PaddingRight = UDim.new(0, 6) }, pg)
    pages[name] = pg
    return pg
end

local function section(pg, text)
    label(pg, text:upper(), { Size = UDim2.new(1, 0, 0, 22), TextColor3 = DIM, TextSize = 11, Font = BOLD })
end
local function toggle(pg, text, key, cb)
    local f = mk("Frame", { Size = UDim2.new(1, 0, 0, 34), BackgroundTransparency = 1 }, pg)
    label(f, text, { Size = UDim2.new(1, -60, 1, 0) })
    local sw = mk("TextButton", { Size = UDim2.fromOffset(42, 22), Position = UDim2.new(1, -42, 0.5, -11), BackgroundColor3 = TRACK, BorderSizePixel = 0, Text = "",
        AutoButtonColor = false }, f)
    round(sw, 11)
    local knob = mk("Frame", { Size = UDim2.fromOffset(16, 16), Position = UDim2.fromOffset(3, 3), BackgroundColor3 = TEXT, BorderSizePixel = 0 }, sw)
    round(knob, 8)
    local function paint(on)
        TweenService:Create(sw, TweenInfo.new(0.15), { BackgroundColor3 = on and ACCENT or TRACK }):Play()
        TweenService:Create(knob, TweenInfo.new(0.15), { Position = UDim2.fromOffset(on and 23 or 3, 3) }):Play()
    end
    paint(S[key])
    sw.MouseButton1Click:Connect(function()
        S[key] = not S[key]
        paint(S[key])
        if cb then cb(S[key]) end
    end)
    Ctl[key] = { set = function(v) S[key] = v paint(v) end }
end
local dragging = nil
local function slider(pg, text, key, lo, hi, step, fmt, cb)
    local f = mk("Frame", { Size = UDim2.new(1, 0, 0, 44), BackgroundTransparency = 1 }, pg)
    label(f, text, { Size = UDim2.new(1, -70, 0, 20) })
    local val = label(f, "", { Size = UDim2.new(0, 64, 0, 20), Position = UDim2.new(1, -64, 0, 0), TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = DIM })
    local track = mk("Frame", { Size = UDim2.new(1, 0, 0, 5), Position = UDim2.fromOffset(0, 29), BackgroundColor3 = TRACK, BorderSizePixel = 0 }, f)
    round(track, 3)
    local fill = mk("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = ACCENT, BorderSizePixel = 0 }, track)
    round(fill, 3)
    mk("UIGradient", { Color = ColorSequence.new(ACCENT, ACCENT2) }, fill)
    local knob = mk("Frame", { Size = UDim2.fromOffset(14, 14), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, 0, 0.5, 0), BackgroundColor3 = TEXT,
        BorderSizePixel = 0 }, track)
    round(knob, 7)
    local hit = mk("TextButton", { Size = UDim2.new(1, 0, 0, 26), Position = UDim2.fromOffset(0, 18), BackgroundTransparency = 1, Text = "" }, f)
    local function setv(v, fire)
        v = clamp(floor(v / step + 0.5) * step, lo, hi)
        S[key] = v
        local a = (v - lo) / (hi - lo)
        fill.Size = UDim2.fromScale(a, 1)
        knob.Position = UDim2.new(a, 0, 0.5, 0)
        val.Text = string.format(fmt, v)
        if fire and cb then cb(v) end
    end
    local function fromX(x)
        setv(lo + (hi - lo) * clamp((x - track.AbsolutePosition.X) / track.AbsoluteSize.X, 0, 1), true)
    end
    hit.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging = { fromX = fromX, page = pg }
            pg.ScrollingEnabled = false
            fromX(i.Position.X)
        end
    end)
    setv(S[key], false)
    Ctl[key] = { set = function(v) setv(v, false) end }
end
Connections[#Connections + 1] = UserInputService.InputChanged:Connect(function(i)
    if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
        dragging.fromX(i.Position.X)
    end
end)
Connections[#Connections + 1] = UserInputService.InputEnded:Connect(function(i)
    if dragging and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
        dragging.page.ScrollingEnabled = true
        dragging = nil
    end
end)
local function choice(pg, text, key, options, cb)
    local f = mk("Frame", { Size = UDim2.new(1, 0, 0, 52), BackgroundTransparency = 1 }, pg)
    label(f, text, { Size = UDim2.new(1, 0, 0, 20) })
    local row = mk("Frame", { Size = UDim2.new(1, 0, 0, 26), Position = UDim2.fromOffset(0, 22), BackgroundColor3 = TRACK, BorderSizePixel = 0 }, f)
    round(row, 8)
    mk("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal }, row)
    local btns = {}
    local function paint()
        for o, b in btns do
            b.BackgroundTransparency = o == S[key] and 0 or 1
            b.TextColor3 = o == S[key] and C(10, 14, 28) or DIM
        end
    end
    for _, o in options do
        local b = mk("TextButton", { Size = UDim2.new(1 / #options, 0, 1, 0), BackgroundColor3 = ACCENT, BorderSizePixel = 0, Text = o, Font = FONT, TextSize = 12,
            AutoButtonColor = false }, row)
        round(b, 8)
        btns[o] = b
        b.MouseButton1Click:Connect(function()
            S[key] = o
            paint()
            if cb then cb(o) end
        end)
    end
    paint()
end

do
    local pg = newTab("Sky")
    section(pg, "Time")
    slider(pg, "Time of day", "Time", 0, 24, 0.1, "%.1f h")
    toggle(pg, "Day cycle", "Cycle")
    slider(pg, "Day length", "DayLength", 1, 30, 1, "%d min")
    section(pg, "Air")
    slider(pg, "Clouds", "Cloud", 0, 1, 0.01, "%.2f")
    slider(pg, "Fog", "Fog", 0, 1, 0.01, "%.2f")
end
do
    local pg = newTab("Weather")
    section(pg, "Rain")
    toggle(pg, "Rain", "Rain")
    slider(pg, "Amount", "RainAmount", 0.05, 1, 0.01, "%.2f")
    slider(pg, "Wind", "Wind", 0, 1, 0.01, "%.2f")
    section(pg, "On the ground")
    toggle(pg, "Puddles", "Puddles")
    toggle(pg, "Wet surfaces", "Wet")
    toggle(pg, "Lightning", "Lightning")
    choice(pg, "Quality", "Quality", { "Low", "Med", "High" }, function() buildPools() mapDirty = true end)
end
do
    local pg = newTab("Light")
    section(pg, "Real-time")
    toggle(pg, "Future lighting", "Future", setTechnology)
    slider(pg, "Shadow softness", "Shadows", 0, 1, 0.01, "%.2f")
    toggle(pg, "Flashlight", "Flashlight")
    section(pg, "Screen")
    slider(pg, "Vignette", "Vignette", 0, 1, 0.01, "%.2f", setVignette)
end
do
    local pg = newTab("Look")
    section(pg, "Bloom")
    toggle(pg, "Bloom", "Bloom")
    slider(pg, "Amount", "BloomAmount", 0, 2, 0.01, "%.2f")
    section(pg, "Colour")
    slider(pg, "Contrast", "Contrast", -0.3, 0.5, 0.01, "%.2f")
    slider(pg, "Saturation", "Saturation", -0.5, 0.6, 0.01, "%.2f")
    toggle(pg, "Sun rays", "SunRays")
end
showTab("Sky")

-- minimise, close, drag, hide key
local minimized = false
minBtn.MouseButton1Click:Connect(function()
    minimized = not minimized
    body.Visible = not minimized
    main.Size = minimized and UDim2.fromOffset(330, 46) or UDim2.fromOffset(330, 468)
    minBtn.Text = minimized and "+" or "–"
end)
local dragState
head.InputBegan:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
        dragState = { start = i.Position, pos = main.Position }
    end
end)
Connections[#Connections + 1] = UserInputService.InputChanged:Connect(function(i)
    if dragState and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
        local d = (i.Position - dragState.start) / scale.Scale
        main.Position = UDim2.new(dragState.pos.X.Scale, dragState.pos.X.Offset + d.X, dragState.pos.Y.Scale, dragState.pos.Y.Offset + d.Y)
    end
end)
Connections[#Connections + 1] = UserInputService.InputEnded:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then dragState = nil end
end)
Connections[#Connections + 1] = UserInputService.InputBegan:Connect(function(i, gpe)
    if not gpe and i.KeyCode == Enum.KeyCode.RightControl then gui.Enabled = not gui.Enabled end
end)

--// Main loop \\--
local function stop()
    if not Alive then return end
    Alive = false
    pcall(function() RunService:UnbindFromRenderStep("ShadersLoop") end)
    for _, c in Connections do pcall(c.Disconnect, c) end
    for i = #Cleanups, 1, -1 do pcall(Cleanups[i]) end
    Genv.__ShadersStop = nil
end
Genv.__ShadersStop = stop
closeBtn.MouseButton1Click:Connect(stop)

buildPools()
setVignette()
applyMode(S.Mode)
St.time = S.Time

local frame, simClock, wetClock, mapClock, cycleUi = 0, 0, 0, 0, 0
local function loop(dt)
    if not Alive then return end
    dt = min(dt, 0.1)
    local t = os.clock()
    frame += 1
    applyLighting(dt, t)
    local cam = Workspace.CurrentCamera
    if not cam then return end
    local ch = LocalPlayer.Character
    local root = ch and ch:FindFirstChild("HumanoidRootPart")
    local camPos = cam.CFrame.Position
    if St.rain > 0.02 or Mem > 1 or anyWater then
        updateMap(camPos, root)
        mapClock += dt
        if mapDirty and mapClock > 0.5 then
            mapClock = 0
            rebuildKeys(camPos)
        end
    end
    if St.rain > 0.02 or lastDropN > 0 then updateRain(dt, t, cam) end
    simClock += dt
    if simClock >= 1 / 15 then
        if S.Puddles or Mem > 0 then simStep(simClock) end
        simClock = 0
    end
    if S.Puddles then
        if anyWater then wade(dt) end
        if frame % 2 == 0 and (anyWater or tilesShown) then renderPuddles(camPos, cam.CFrame.LookVector) end
    elseif frame % 30 == 0 then
        for i = 1, #tiles do tileBucket[i] = 0 tiles[i].Transparency = 1 tileCF[i] = HIDE end
    end
    updateEffects(dt)
    wetClock += dt
    if wetClock >= 0.25 then
        Wet.update(wetClock)
        wetClock = 0
    end
    updateFlashlight(cam)
    if S.Cycle then
        cycleUi += dt
        if cycleUi > 0.5 and Ctl.Time then
            cycleUi = 0
            Ctl.Time.set(S.Time)
        end
    end
end
local ok = pcall(function()
    RunService:BindToRenderStep("ShadersLoop", Enum.RenderPriority.Camera.Value + 2, loop)
end)
if not ok then
    Connections[#Connections + 1] = RunService.RenderStepped:Connect(loop)
end
