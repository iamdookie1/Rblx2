--// Shaders ----------------------------------------------------------------------------
-- A client-side shader pack for any game. It runs on its own, outside the hub:
--
--   loadstring(game:HttpGet('https://raw.githubusercontent.com/iamdookie1/Rblx2/main/Universal/Shaders.lua'))()
--
-- Everything is LOCAL: only you see it, and every property it touches is put back when you unload.
-- The menu is Ui3. Bloom, ColorCorrection and SunRays are Roblox's (they can't be rebuilt in Lua); the rest is made here:
--
--   Sky        A time-of-day model with its own keyframes (dawn, day, golden evening, dusk, night) driving ambient,
--              fog, sun tint, brightness and exposure. Modes (Day, Evening, Night, Dawn, Overcast, Rain, Storm,
--              Fog) set time, clouds, fog, rain and wind, and ease in over a few seconds.
--   Lighting   No Future lighting needed: the lighting is worked out here, live.
--                Sky light       rays up from your camera measure how much sky you can see. Under a roof the
--                                outdoor light drops and your "eyes" adapt slowly, like walking indoors.
--                Cloud shadows   passing clouds dim the sun in drifting patches.
--                Glowing parts   Neon parts near you get a real light that is stronger at night.
--                Lantern, flashlight, and lightning that lights the whole scene.
--   Rain       Drops are a pure function of time on a world-anchored grid, so the rain is already there wherever you
--              look, and only what is in front of you is drawn. A height map of what the sky sees (raycast around
--              you) decides where a drop lands: roofs, trees, the ground and you all stop it, and under cover
--              nothing is drawn. Drops are drawn in three bands (near, middle, far) that thin out with distance.
--              Landing drops make real ripple rings, splashes and a crown of droplets.
--   Puddles    Rain fills a grid of water depths on whatever is open to the sky. Water flows downhill, soaks into
--              grass and sand but not concrete, collects in dips, runs off edges, drains down holes and dries when
--              the rain stops. Each wet cell is drawn as a dark glossy disc, the colour of the ground under it, that
--              grows with depth, so puddles are organic blobs with no seams, always sitting on the ground. Walking
--              through water pushes it and splashes. What is left behind when you walk away is remembered and
--              comes back as it was.
--   Wet        Parts the rain hits darken and turn shiny, then dry.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Lighting = game:GetService("Lighting")
local HttpService = game:GetService("HttpService")
local Workspace = workspace
local Terrain = Workspace.Terrain
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if type(Genv.__ShadersStop) == "function" then
    pcall(Genv.__ShadersStop)
end
local Alive = true

--// Ui3 \\--
local Library
do
    local ref = "main"
    local ok, sha = pcall(function()
        return HttpService:JSONDecode(game:HttpGet("https://api.github.com/repos/iamdookie1/Ui3/commits/main")).sha
    end)
    if ok and sha then ref = sha end
    Library = loadstring(game:HttpGet(("https://raw.githubusercontent.com/iamdookie1/Ui3/%s/Ui.lua"):format(ref)))()
end
if not Alive then return end

--// Settings \\--
local S = {
    Mode = "Day", Time = 13, Cycle = false, DayLength = 8,
    Cloud = 0.05, Fog = 0.1,
    Rain = false, RainAmount = 0.6, Wind = 0.15, Puddles = true, PuddleRate = 1, Wet = true, Lightning = false,
    Adapt = true, CloudShadows = true, Lamps = true, Lantern = false, Flashlight = false, FlashRange = 70, Shadows = 0.35,
    Bloom = true, BloomAmount = 0.5, Contrast = 0.08, Saturation = 0.06, Exposure = 0, SunRays = true, Vignette = 0.25,
    Tint = Color3.new(1, 1, 1), FlashColor = Color3.fromRGB(255, 244, 225),
    Quality = "Med",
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
-- per quality: rain radius, column size, drops per column, drop parts, puddle tiles, puddle range, map cells made a frame,
-- ripple rings, glowing-part lights
local QUAL = {
    Low = { R = 22, cell = 3.6, K = 1, drops = 180, tiles = 100, pud = 14, budget = 30, rings = 30, lamps = 8 },
    Med = { R = 30, cell = 3.0, K = 2, drops = 420, tiles = 220, pud = 20, budget = 60, rings = 50, lamps = 14 },
    High = { R = 36, cell = 2.8, K = 2, drops = 700, tiles = 380, pud = 26, budget = 90, rings = 70, lamps = 22 },
}

--// Helpers \\--
local floor, ceil, sqrt, sin, cos, min, max, pi, exp = math.floor, math.ceil, math.sqrt, math.sin, math.cos, math.min, math.max, math.pi, math.exp
local function clamp(x, a, b) return x < a and a or (x > b and b or x) end
local function lerp(a, b, t) return a + (b - a) * t end
local function C(r, g, b) return Color3.fromRGB(r, g, b) end
local BLACK, WHITE = Color3.new(0, 0, 0), Color3.new(1, 1, 1)
local function grey(c, k)
    local l = c.R * 0.3 + c.G * 0.59 + c.B * 0.11
    return c:Lerp(Color3.new(l, l, l), clamp(k, 0, 1))
end
local function hash(x, y) -- the same number every time for the same cell: this is what makes the rain "always there"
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
local LogFn = function() end -- the menu's console, set once it exists

--// Lighting: what it was, so unload puts it back \\--
local LIGHT_PROPS = { "Ambient", "OutdoorAmbient", "Brightness", "ClockTime", "ColorShift_Top", "ColorShift_Bottom", "ExposureCompensation",
    "FogColor", "FogEnd", "FogStart", "GlobalShadows", "ShadowSoftness", "EnvironmentSpecularScale", "EnvironmentDiffuseScale" }
local origLight = {}
for _, p in LIGHT_PROPS do
    pcall(function() origLight[p] = Lighting[p] end)
end
Cleanups[#Cleanups + 1] = function()
    for p, v in origLight do pcall(function() Lighting[p] = v end) end
end
local function effect(class, props)
    local o = mk(class, props, Lighting)
    Cleanups[#Cleanups + 1] = function() o:Destroy() end
    return o
end
local Bloom = effect("BloomEffect", { Name = "ShadersBloom", Size = 24 })
local Color = effect("ColorCorrectionEffect", { Name = "ShadersColor" })
local Rays = effect("SunRaysEffect", { Name = "ShadersRays", Spread = 0.8 })

local Atmos = Lighting:FindFirstChildOfClass("Atmosphere")
if Atmos then
    local o = { Atmos.Density, Atmos.Offset, Atmos.Color, Atmos.Decay, Atmos.Glare, Atmos.Haze }
    Cleanups[#Cleanups + 1] = function()
        Atmos.Density, Atmos.Offset, Atmos.Color, Atmos.Decay, Atmos.Glare, Atmos.Haze = table.unpack(o)
    end
else
    Atmos = effect("Atmosphere", { Name = "ShadersAtmosphere" })
end
local Clouds = Terrain:FindFirstChildOfClass("Clouds")
if Clouds then
    local o = { Clouds.Cover, Clouds.Density, Clouds.Color, Clouds.Enabled }
    Cleanups[#Cleanups + 1] = function()
        Clouds.Cover, Clouds.Density, Clouds.Color, Clouds.Enabled = table.unpack(o)
    end
else
    Clouds = mk("Clouds", { Name = "ShadersClouds" }, Terrain)
    Cleanups[#Cleanups + 1] = function() Clouds:Destroy() end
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

-- what is shown right now: it eases toward the settings, so a mode change is a slow turn and not a cut
local St = { time = S.Time, cloud = S.Cloud, fog = S.Fog, rain = 0, wind = S.Wind, flash = 0, light = 1, vis = 1, adapt = 0 }
local Q = QUAL[S.Quality]
local Stats = { drops = 0, tiles = 0, cells = 0, lamps = 0, fps = 60 }

--// The world under the rain: what the sky sees, one cell per 2 studs \\--
local MC = 2
local function mkey(gx, gz) return (gx + 4096) * 8192 + (gz + 4096) end
-- ground height, normal, material, colour, void (1 hole, 2 open water), water depth
local MapY, MapN, MapM, MapC, MapV, W = {}, {}, {}, {}, {}, {}
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.FilterDescendantsInstances = { folder }
pcall(function() rayParams.RespectCanCollide = true end)
local DOWN = Vector3.new(0, -300, 0)
-- how much of the rain each surface soaks up instead of keeping on top
local ABSORB = {
    [Enum.Material.Grass] = 0.75, [Enum.Material.LeafyGrass] = 0.75, [Enum.Material.Ground] = 0.6, [Enum.Material.Sand] = 0.85,
    [Enum.Material.Mud] = 0.25, [Enum.Material.Slate] = 0.1, [Enum.Material.Concrete] = 0.04, [Enum.Material.Asphalt] = 0.02,
    [Enum.Material.Pavement] = 0.03, [Enum.Material.Cobblestone] = 0.1, [Enum.Material.Metal] = 0.01, [Enum.Material.DiamondPlate] = 0.01,
    [Enum.Material.Plastic] = 0.01, [Enum.Material.SmoothPlastic] = 0.01, [Enum.Material.Glass] = 0.0, [Enum.Material.Wood] = 0.1,
    [Enum.Material.WoodPlanks] = 0.08, [Enum.Material.Brick] = 0.05, [Enum.Material.Rock] = 0.1, [Enum.Material.Snow] = 0.4,
}
local Wet -- wet surfaces, below
local Mem = 0 -- how long it has been raining, so new cells start as wet as the rest of the world
local BM = {} -- what was left in blocks of cells that were forgotten
local function bkey(gx, gz) return (floor(gx / 8) + 512) * 1024 + (floor(gz / 8) + 512) end

-- every cell around the camera, nearest first
local OX, OZ, OD = {}, {}, {}
local function buildOffsets()
    local half = ceil((max(Q.R, Q.pud) + 6) / MC)
    local list = {}
    for dx = -half, half do
        for dz = -half, half do
            local d = dx * dx + dz * dz
            if d <= half * half then list[#list + 1] = { dx, dz, d } end
        end
    end
    table.sort(list, function(a, b) return a[3] < b[3] end)
    table.clear(OX) table.clear(OZ) table.clear(OD)
    for i, e in list do OX[i], OZ[i], OD[i] = e[1], e[2], e[3] end
    return half
end
local mapHalf = buildOffsets()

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
        MapY[k], MapN[k], MapM[k] = res.Position.Y, res.Normal.Y, res.Material
        MapV[k] = res.Material == Enum.Material.Water and 2 or nil
        local col
        if res.Instance == Terrain then
            local ok, c = pcall(Terrain.GetMaterialColor, Terrain, res.Material)
            col = ok and c or C(100, 95, 85)
        else
            col = res.Instance.Color
        end
        MapC[k] = col
        if St.rain > 0.1 and S.Wet and Wet then Wet.touch(res.Instance, St.rain) end
    else
        MapY[k], MapN[k], MapM[k], MapC[k], MapV[k] = topY - 300, 1, nil, nil, 1
    end
    return k, isNew
end

--// Pools \\--
local BANDS = {
    { frac = 0.2, len = 1.5, w = 0.075, tr = 0.42 }, -- near
    { frac = 0.35, len = 2.0, w = 0.06, tr = 0.58 }, -- middle
    { frac = 0.45, len = 2.6, w = 0.05, tr = 0.72 }, -- far
}
local tiles, rings, beads = {}, {}, {}
local tileCF, tileKey, tileSeen, tileB, tileY, tileOf, freeTiles = {}, {}, {}, {}, {}, {}, {}
local ringAge, ringMax, ringD, ringPos, ringNext, ringStroke = {}, {}, {}, {}, 0, {}
local bPos, bVel, bLife, beadNext = {}, {}, {}, 0
local HIDE = CFrame.new(0, -5e4, 0)

local function clearPools()
    for _, b in BANDS do
        if b.parts then for _, p in b.parts do p:Destroy() end end
        b.parts, b.cfs, b.n, b.last = {}, {}, 0, 0
    end
    for _, list in { tiles, rings, beads } do
        for _, p in list do p:Destroy() end
        table.clear(list)
    end
    for _, t in { tileCF, tileKey, tileSeen, tileB, tileY, tileOf, freeTiles, ringAge, ringMax, ringD, ringPos, ringStroke, bPos, bVel, bLife } do
        table.clear(t)
    end
end
local function buildPools()
    clearPools()
    Q = QUAL[S.Quality]
    for _, b in BANDS do
        for i = 1, floor(Q.drops * b.frac) do
            b.parts[i] = part({ Shape = Enum.PartType.Cylinder, Size = Vector3.new(b.len, b.w, b.w), Transparency = b.tr,
                Material = Enum.Material.SmoothPlastic, Color = C(205, 218, 238), CFrame = HIDE })
            b.cfs[i] = HIDE
        end
    end
    for i = 1, Q.tiles do
        tiles[i] = part({ Shape = Enum.PartType.Cylinder, Size = Vector3.new(0.04, 2, 2), Material = Enum.Material.SmoothPlastic, Reflectance = 0.5, CFrame = HIDE })
        tileCF[i], tileB[i], tileY[i] = HIDE, 0, 0
        freeTiles[#freeTiles + 1] = i
    end
    for i = 1, Q.rings do
        -- a ripple is a ring: an invisible pane with a circle outline drawn on its top
        local p = part({ Size = Vector3.new(1, 0.05, 1), Transparency = 1, CFrame = HIDE })
        local g = mk("SurfaceGui", { Face = Enum.NormalId.Top, CanvasSize = Vector2.new(128, 128), LightInfluence = 0.85, AlwaysOnTop = false }, p)
        local f = mk("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1 }, g)
        mk("UICorner", { CornerRadius = UDim.new(0.5, 0) }, f)
        ringStroke[i] = mk("UIStroke", { Color = C(235, 242, 255), Thickness = 4, Transparency = 1 }, f)
        rings[i] = p
        ringAge[i], ringMax[i], ringD[i], ringPos[i] = 1, 0, 1, Vector3.zero
    end
    for i = 1, 50 do
        beads[i] = part({ Shape = Enum.PartType.Ball, Size = Vector3.new(0.13, 0.13, 0.13), Transparency = 1, Material = Enum.Material.SmoothPlastic,
            Color = C(220, 235, 255), CFrame = HIDE })
        bPos[i], bVel[i], bLife[i] = Vector3.zero, Vector3.zero, 0
    end
    ringNext, beadNext = 0, 0
end
Cleanups[#Cleanups + 1] = clearPools

local function addRing(pos, maxD, life)
    ringNext = ringNext % #rings + 1
    ringAge[ringNext], ringMax[ringNext], ringD[ringNext], ringPos[ringNext] = 0, life or 0.5, maxD, pos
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
            if a >= ringMax[i] then
                ringStroke[i].Transparency = 1
                rings[i].CFrame = HIDE
            else
                local k = a / ringMax[i]
                local d = 0.2 + ringD[i] * (1 - (1 - k) ^ 2)
                rings[i].Size = Vector3.new(d, 0.05, d)
                rings[i].CFrame = CFrame.new(ringPos[i])
                ringStroke[i].Transparency = 0.25 + 0.75 * k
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
                p.Transparency = 0.25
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
        if Wet.count >= 140 or not inst:IsA("BasePart") or inst.Transparency > 0.3 or inst.Material == Enum.Material.Neon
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
                inst.Color = e.color:Lerp(BLACK, 0.3 * e.amt)
                inst.Reflectance = max(e.refl, min(0.4, 0.4 * e.amt))
            end
        end
    end
end
Cleanups[#Cleanups + 1] = function()
    for inst, e in Wet.list do restoreWet(inst, e) end
    Wet.list = {}
end

--// The map: new cells nearest first, a few old ones re-checked, far ones forgotten (but remembered) \\--
local Keys, keyCx, keyCz = {}, 0, 0
local scanDone, refreshCursor = false, 0
local function updateMap(camPos, root)
    local cx, cz = floor(camPos.X / MC), floor(camPos.Z / MC)
    if cx ~= keyCx or cz ~= keyCz then
        keyCx, keyCz = cx, cz
        scanDone = false
    end
    local topY = camPos.Y + 60
    if not scanDone then
        local made = 0
        for i = 1, #OX do
            local gx, gz = cx + OX[i], cz + OZ[i]
            if MapY[mkey(gx, gz)] == nil then
                local k = probe(gx, gz, topY)
                made += 1
                if not MapV[k] and MapN[k] > 0.85 then
                    -- a cell made now starts as wet as it has been raining, or as it was when it was forgotten
                    local ab = ABSORB[MapM[k]] or 0.15
                    local seed = clamp(Mem * 0.00035, 0, 0.08)
                    local mem = BM[bkey(gx, gz)]
                    if mem and mem.n > 0 then
                        seed = max(seed, mem.s / mem.n * exp(-(os.clock() - mem.t) * 0.004))
                    end
                    W[k] = seed * (0.4 + 0.6 * hash(gx, gz)) * (1 - ab)
                end
                if made >= Q.budget then break end
            end
        end
        if made < Q.budget then scanDone = true end
    end
    for _ = 1, 6 do -- ground changes now and then: look again at a few known cells
        if #Keys > 0 then
            refreshCursor = refreshCursor % #Keys + 1
            local k = Keys[refreshCursor]
            probe(floor(k / 8192) - 4096, k % 8192 - 4096, topY)
        end
    end
    if root and St.rain > 0.02 then -- the cells around you every frame: you and what you stand on move
        local rx, rz = floor(root.Position.X / MC), floor(root.Position.Z / MC)
        for dx = -1, 1 do
            for dz = -1, 1 do
                probe(rx + dx, rz + dz, root.Position.Y + 60)
            end
        end
    end
end
local function rebuildKeys()
    local half = mapHalf + 3
    local now = os.clock()
    table.clear(Keys)
    for k in MapY do
        local gx, gz = floor(k / 8192) - 4096, k % 8192 - 4096
        if (gx - keyCx) ^ 2 + (gz - keyCz) ^ 2 > half * half then
            local b = bkey(gx, gz)
            local e = BM[b]
            if not e then
                e = { s = 0, n = 0, t = now }
                BM[b] = e
            end
            e.s += W[k] or 0
            e.n += 1
            e.t = now
            MapY[k], MapN[k], MapM[k], MapC[k], MapV[k], W[k] = nil, nil, nil, nil, nil, nil
        else
            Keys[#Keys + 1] = k
        end
    end
end

--// Rain \\--
local function hitAt(x, z)
    local y = MapY[mkey(floor(x / MC), floor(z / MC))]
    return y == nil and 1e9 or y -- not known yet: nothing is drawn there
end
local colorStamp = -1
local function updateRain(dt, t, cam)
    local camPos, look = cam.CFrame.Position, cam.CFrame.LookVector
    local I = St.rain
    local R, cs = Q.R, Q.cell
    local counts = { 0, 0, 0 }
    if I > 0.02 then
        local span = ceil(R / cs)
        local gx0, gz0 = floor(camPos.X / cs), floor(camPos.Z / cs)
        local gust = 0.75 + 0.25 * sin(t * 0.45) + 0.1 * sin(t * 1.9)
        local wspd = St.wind * 16 * gust
        local wx, wz = cos(0.7) * wspd, sin(0.7) * wspd
        local topY = ceil((camPos.Y + 26) / 8) * 8
        local H = 44
        local fall = Vector3.new(wx, -58, wz)
        local dirV = fall.Unit
        local ori = CFrame.lookAt(Vector3.zero, fall) * CFrame.Angles(0, pi / 2, 0)
        local lx, lz = look.X, look.Z
        local lenH = sqrt(lx * lx + lz * lz)
        local R2 = R * R
        local caps = { #BANDS[1].parts, #BANDS[2].parts, #BANDS[3].parts }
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
                        local band = d2 < 100 and 1 or (d2 < 484 and 2 or 3)
                        local half = BANDS[band].len * 0.5
                        for kk = 1, Q.K do
                            local seed = gx * 7.13 + gz * 3.77 + kk * 19.1
                            local g = sin(seed * 269.5 + 11.3) * 43758.5453
                            if g - floor(g) < I then
                                local n = sin(seed * 127.1 + gz * 311.7) * 43758.5453
                                local r1 = n - floor(n)
                                local m = r1 * 37.719
                                local r2 = m - floor(m)
                                m = r2 * 91.337
                                local r3 = m - floor(m)
                                local v = 52 + r3 * 14
                                local ph = r3 * 7.3 + r1
                                local u = (t * v / H + ph) % 1
                                local age = u * H / v
                                local x = (gx + r1) * cs + wx * age
                                local z = (gz + r2) * cs + wz * age
                                local y = topY - u * H
                                local hy = hitAt(x, z)
                                if y > hy then
                                    local c = counts[band]
                                    if c < caps[band] then
                                        c += 1
                                        counts[band] = c
                                        BANDS[band].cfs[c] = CFrame.new(x - dirV.X * half, y - dirV.Y * half, z - dirV.Z * half) * ori
                                    end
                                elseif hy < 1e8 then
                                    -- the drop reached what the sky sees this frame: it lands
                                    local uHit = (topY - hy) / H
                                    local u0 = ((t - dt) * v / H + ph) % 1
                                    if u0 < uHit and u >= uHit and uHit < 1 and d2 < 256 and math.random() < 0.4 then
                                        local pos = Vector3.new(x, hy + 0.04, z)
                                        local wet = (W[mkey(floor(x / MC), floor(z / MC))] or 0) > 0.02
                                        addRing(pos, wet and 1.2 or 0.55, wet and 0.7 or 0.4)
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
    local total = 0
    for b = 1, 3 do
        local band = BANDS[b]
        local n = counts[b]
        for i = n + 1, band.last do band.cfs[i] = HIDE end
        if n > 0 or band.last > 0 then
            Workspace:BulkMoveTo(band.parts, band.cfs, Enum.BulkMoveMode.FireCFrameChanged)
        end
        band.last = n
        total += n
    end
    Stats.drops = total
    -- drops are bright in the day and dim at night
    local stamp = floor(St.light * 8)
    if stamp ~= colorStamp then
        colorStamp = stamp
        local c = C(205, 218, 238):Lerp(C(30, 36, 50), 1 - St.light)
        for _, band in BANDS do
            for _, p in band.parts do p.Color = c end
        end
    end
end

--// Puddles \\--
local FLOW, RAIN_RATE, SOAK, EVAP = 0.2, 0.010, 0.002, 0.0004
local anyWater, tilesShown = false, false
local function simStep(dt)
    local rainI = St.rain
    Mem = rainI > 0.05 and min(Mem + dt * rainI, 400) or max(Mem - dt * 0.3, 0)
    local rate = RAIN_RATE * S.PuddleRate
    local dW = {}
    local any = false
    for i = 1, #Keys do
        local k = Keys[i]
        local void = MapV[k]
        local w = W[k] or 0
        if not void then
            local ab = ABSORB[MapM[k]] or 0.15
            if rainI > 0 and S.Puddles then w += rainI * rate * dt * (1 - ab) end
            if w > 0 then w = max(0, w - (ab * SOAK + (1 - rainI) * EVAP) * dt) end
            if w > 1.6 then w = 1.6 end
        else
            w = 0
        end
        W[k] = w
        if w > 0.004 then any = true end
        if w > 0.0004 then
            local s = MapY[k] + w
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
    local k = mkey(floor(root.Position.X / MC), floor(root.Position.Z / MC))
    local w = W[k]
    if w and w > 0.02 and sp > 2 and hum.FloorMaterial ~= Enum.Material.Air then
        -- you push the water ahead of you
        local ak = mkey(floor((root.Position.X + v.X / sp * MC) / MC), floor((root.Position.Z + v.Z / sp * MC) / MC))
        if MapY[ak] and ak ~= k and not MapV[ak] then
            local moved = w * min(0.5, 0.03 * sp * dt * 6)
            W[k] -= moved
            W[ak] = (W[ak] or 0) + moved
        end
        stepT += dt
        if stepT > 0.16 then
            stepT = 0
            local pos = Vector3.new(root.Position.X, MapY[k] + w + 0.05, root.Position.Z)
            addRing(pos, 1.5 + sp * 0.09, 0.7)
            addBeads(pos, 3, 2 + sp * 0.12)
        end
    end
end

-- each wet cell is a dark glossy disc the colour of the ground, as wide as the water is deep: they join into blobs
local function renderPuddles(camPos, look)
    local cap = #tiles
    local maxR2 = (Q.pud / MC) ^ 2
    local lb = floor(St.light * 5)
    local cx, cy, cz = camPos.X, camPos.Y, camPos.Z
    local lx, ly, lz = look.X, look.Y, look.Z
    local stamp = os.clock()
    local moved = false
    local used = 0
    for i = 1, #OX do
        if OD[i] > maxR2 then break end
        local gx, gz = keyCx + OX[i], keyCz + OZ[i]
        local k = mkey(gx, gz)
        local w = W[k]
        if w and w > 0.012 and not MapV[k] and MapN[k] > 0.9 then
            local x, z = gx * MC + MC / 2, gz * MC + MC / 2
            local dx, dy, dz = x - cx, MapY[k] - cy, z - cz
            local dist = sqrt(dx * dx + dy * dy + dz * dz)
            if dist < 7 or (dx * lx + dy * ly + dz * lz) > -0.25 * dist then
                local idx = tileOf[k]
                if not idx and #freeTiles > 0 then
                    idx = table.remove(freeTiles)
                    tileOf[k], tileKey[idx], tileB[idx] = idx, k, -1
                end
                if idx then
                    used += 1
                    tileSeen[idx] = stamp
                    local y = MapY[k] + min(w, 1.6) + 0.03 + ((gx * 3 + gz * 5) % 3) * 0.012
                    if math.abs(y - tileY[idx]) > 0.004 then
                        tileY[idx] = y
                        tileCF[idx] = CFrame.new(x, y, z) * CFrame.Angles(0, 0, pi / 2)
                        moved = true
                    end
                    local fw = floor(clamp(w / 0.12, 0, 1) * 4)
                    local b = (fw * 2 + (w > 0.35 and 1 or 0)) * 10 + lb
                    if tileB[idx] ~= b then
                        tileB[idx] = b
                        local d = MC * (0.8 + 0.75 * fw / 4)
                        local p = tiles[idx]
                        p.Size = Vector3.new(0.04, d, d)
                        local lit = 0.25 + 0.5 * lb / 5
                        local deep = w > 0.35
                        p.Color = (MapC[k] or C(95, 92, 88)):Lerp(deep and C(10, 30, 50) or BLACK, deep and 0.75 or 0.62):Lerp(C(120, 140, 160), 0.1 * lit)
                        p.Reflectance = deep and 0.7 or (0.35 + 0.1 * fw)
                    end
                end
            end
        end
    end
    -- tiles for cells that are gone, dry or out of sight go back to the pool
    for idx = 1, cap do
        local k = tileKey[idx]
        if k and tileSeen[idx] ~= stamp then
            tileOf[k], tileKey[idx], tileSeen[idx] = nil, nil, nil
            tileCF[idx], tileY[idx] = HIDE, 0
            freeTiles[#freeTiles + 1] = idx
            moved = true
        end
    end
    if moved then Workspace:BulkMoveTo(tiles, tileCF, Enum.BulkMoveMode.FireCFrameChanged) end
    tilesShown = used > 0
    Stats.tiles = used
end
local function hideTiles()
    for idx = 1, #tiles do
        local k = tileKey[idx]
        if k then tileOf[k], tileKey[idx], tileSeen[idx] = nil, nil, nil end
        tileCF[idx], tileY[idx] = HIDE, 0
        if not table.find(freeTiles, idx) then freeTiles[#freeTiles + 1] = idx end
    end
    if #tiles > 0 then Workspace:BulkMoveTo(tiles, tileCF, Enum.BulkMoveMode.FireCFrameChanged) end
    tilesShown = false
    Stats.tiles = 0
end

--// Lightning \\--
local nextStrike = 0
local function strike(camPos)
    St.flash = 1
    local a = math.random() * pi * 2
    local dist = 150 + math.random() * 150
    local top = camPos + Vector3.new(cos(a) * dist, 160, sin(a) * dist)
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
    local lamp = part({ Size = Vector3.new(1, 1, 1), Transparency = 1, Position = ground + Vector3.new(0, 15, 0) })
    mk("PointLight", { Color = C(190, 210, 255), Range = 60, Brightness = 8, Shadows = false }, lamp)
    task.delay(0.14, function()
        for _, p in made do p:Destroy() end
        lamp:Destroy()
    end)
    LogFn(("Lightning %d studs away"):format(dist))
end

--// Real-time lighting: worked out here, live \\--
-- Sky light: rays up from the camera. Under a roof the outdoor light drops, and your eyes adapt slowly.
local visParams = RaycastParams.new()
visParams.FilterType = Enum.RaycastFilterType.Exclude
pcall(function() visParams.RespectCanCollide = true end)
local VIS_DIRS = { Vector3.new(0, 1, 0) * 120, Vector3.new(0.5, 1, 0).Unit * 120, Vector3.new(-0.5, 1, 0).Unit * 120,
    Vector3.new(0, 1, 0.5).Unit * 120, Vector3.new(0, 1, -0.5).Unit * 120 }
local function measureVis(origin)
    visParams.FilterDescendantsInstances = { folder, LocalPlayer.Character }
    local open = 0
    for _, d in VIS_DIRS do
        local r = Workspace:Raycast(origin, d, visParams)
        if not r or (r.Instance ~= Terrain and r.Instance.Transparency > 0.7) then open += 1 end
    end
    return open / #VIS_DIRS
end

-- Glowing parts: Neon parts near you get a real light, stronger at night.
local Lamps = { map = {}, count = 0 }
local lampParams = OverlapParams.new()
lampParams.FilterType = Enum.RaycastFilterType.Exclude
lampParams.MaxParts = 400
function Lamps.clear()
    for _, l in Lamps.map do l:Destroy() end
    Lamps.map, Lamps.count = {}, 0
end
function Lamps.scan(camPos)
    if not S.Lamps then
        if Lamps.count > 0 then Lamps.clear() end
        return
    end
    lampParams.FilterDescendantsInstances = { folder, LocalPlayer.Character }
    local found = {}
    for _, p in Workspace:GetPartBoundsInRadius(camPos, 90, lampParams) do
        if p.Material == Enum.Material.Neon and p.Transparency < 0.6 and p.Size.Magnitude < 40 then
            if Lamps.map[p] or not p:FindFirstChildWhichIsA("Light") then
                found[#found + 1] = { p, (p.Position - camPos).Magnitude }
            end
        end
    end
    table.sort(found, function(a, b) return a[2] < b[2] end)
    local keep = {}
    for i = 1, min(#found, Q.lamps) do keep[found[i][1]] = true end
    for p, l in Lamps.map do
        if not keep[p] or not p.Parent then
            l:Destroy()
            Lamps.map[p] = nil
            Lamps.count -= 1
        end
    end
    for p in keep do
        if not Lamps.map[p] then
            Lamps.map[p] = mk("PointLight", { Shadows = false }, p)
            Lamps.count += 1
        end
    end
end
function Lamps.update()
    local night = 1 - St.light
    for p, l in Lamps.map do
        l.Color = p.Color
        l.Range = clamp(max(p.Size.X, p.Size.Y, p.Size.Z) * 3, 8, 26)
        l.Brightness = 0.5 + 2.5 * night
    end
end
Cleanups[#Cleanups + 1] = Lamps.clear

-- Lantern (a warm light on you) and flashlight (a spot light from the camera)
local lantern, flashPart, flash
local function updatePlayerLights(cam, t)
    local root = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
    if S.Lantern and root then
        if not lantern or lantern.Parent ~= root then
            if lantern then lantern:Destroy() end
            lantern = mk("PointLight", { Color = C(255, 190, 120), Range = 26, Shadows = false }, root)
        end
        lantern.Brightness = (0.4 + 1.6 * (1 - St.light)) * (0.9 + 0.2 * math.noise(t * 6, 1.3))
    elseif lantern then
        lantern:Destroy()
        lantern = nil
    end
    if S.Flashlight then
        if not flashPart then
            flashPart = part({ Size = Vector3.new(0.2, 0.2, 0.2), Transparency = 1 })
            flash = mk("SpotLight", { Angle = 55, Brightness = 5, Face = Enum.NormalId.Front, Shadows = false }, flashPart)
        end
        flash.Range, flash.Color = S.FlashRange, S.FlashColor
        flashPart.CFrame = cam.CFrame * CFrame.new(0.5, -0.4, -0.6)
    elseif flashPart then
        flashPart:Destroy()
        flashPart, flash = nil, nil
    end
end
Cleanups[#Cleanups + 1] = function()
    if lantern then lantern:Destroy() end
end

--// Applying the sky \\--
local function applyLighting(dt, t)
    local a = 1 - exp(-dt * 1.2)
    St.cloud += (S.Cloud - St.cloud) * a
    St.fog += (S.Fog - St.fog) * a
    St.wind += (S.Wind - St.wind) * a
    St.rain += ((S.Rain and S.RainAmount or 0) - St.rain) * (1 - exp(-dt * 0.6))
    if S.Cycle then
        S.Time = (S.Time + dt * 24 / (S.DayLength * 60)) % 24
        St.time = S.Time
    else
        St.time = (St.time + (((S.Time - St.time + 12) % 24) - 12) * a) % 24
    end
    St.flash = max(0, St.flash - dt * 4.5)
    local k = skyAt(St.time)
    local cl, fl = St.cloud, St.flash
    local vis = S.Adapt and St.vis or 1
    local indoor = 1 - vis
    -- drifting cloud shadows: the sun dims in patches
    local cs = (S.CloudShadows and cl > 0.15) and (0.5 + 0.5 * math.noise(t * 0.05, 3.7)) or 0
    local sun = (1 - 0.55 * cl) * (1 - 0.22 * cl * cs)
    St.light = clamp(k.br * sun / 3, 0.1, 1)
    St.adapt += ((indoor * 0.3) - St.adapt) * (1 - exp(-dt * 0.5)) -- your eyes take a moment
    Lighting.ClockTime = St.time
    Lighting.Ambient = grey(k.amb, cl * 0.7):Lerp(BLACK, indoor * 0.25):Lerp(WHITE, fl * 0.5)
    Lighting.OutdoorAmbient = grey(k.out, cl * 0.7):Lerp(BLACK, indoor * 0.55):Lerp(WHITE, fl * 0.5)
    Lighting.Brightness = k.br * sun * lerp(1, 0.55, indoor) + fl * 4
    Lighting.ColorShift_Top = grey(k.tint, cl * 0.8)
    Lighting.ExposureCompensation = k.ex + St.adapt + S.Exposure + fl * 0.4
    Lighting.GlobalShadows = true
    Lighting.ShadowSoftness = S.Shadows
    Lighting.EnvironmentSpecularScale = 1
    Lighting.EnvironmentDiffuseScale = 1
    local fogK = clamp(St.fog + St.rain * 0.2, 0, 1)
    local fogEnd = lerp(5000, 120, fogK ^ 0.55)
    Lighting.FogColor = grey(k.fog, cl * 0.6):Lerp(WHITE, fl * 0.3)
    Lighting.FogEnd = fogEnd
    Lighting.FogStart = fogEnd * 0.1
    Atmos.Density = 0.12 + 0.3 * fogK + 0.08 * cl
    Atmos.Haze = 0.4 + 3 * cl + 1.5 * St.rain
    Atmos.Glare = 0.25 * (1 - cl)
    Atmos.Offset = 0.2
    Atmos.Color = grey(k.fog, cl * 0.6)
    Atmos.Decay = k.out:Lerp(BLACK, 0.3)
    Clouds.Enabled = cl > 0.12
    Clouds.Cover = 0.25 + 0.65 * cl
    Clouds.Density = 0.4 + 0.5 * cl
    Clouds.Color = grey(k.out, 0.4):Lerp(WHITE, 0.35 * (1 - cl))
    Bloom.Enabled = S.Bloom
    Bloom.Intensity = S.BloomAmount * (1 + (1 - St.light) * 0.6)
    Bloom.Threshold = lerp(1.0, 0.8, 1 - St.light)
    Color.Brightness = fl * 0.12
    Color.Contrast = S.Contrast + 0.05 * cl
    Color.Saturation = S.Saturation - 0.18 * cl - 0.1 * (1 - St.light)
    Color.TintColor = S.Tint:Lerp(k.tint, 0.22 * (1 - cl))
    Rays.Enabled = S.SunRays
    Rays.Intensity = 0.25 * (1 - cl) * clamp(k.br / 2.5, 0, 1) * vis
    if S.Lightning and St.rain > 0.5 and t > nextStrike then
        nextStrike = t + 5 + math.random() * 12
        local cam = Workspace.CurrentCamera
        if cam then strike(cam.CFrame.Position) end
    end
end

--// Vignette \\--
local OverlayParent = (typeof(gethui) == "function" and gethui()) or game:GetService("CoreGui")
if not pcall(function() local f = Instance.new("Folder") f.Parent = OverlayParent f:Destroy() end) then
    OverlayParent = LocalPlayer:WaitForChild("PlayerGui")
end
local overlay = mk("ScreenGui", { Name = "ShadersOverlay", ResetOnSpawn = false, IgnoreGuiInset = true, DisplayOrder = 50 }, OverlayParent)
Cleanups[#Cleanups + 1] = function() overlay:Destroy() end
local vignette = {}
for _, sp in { { UDim2.new(1, 0, 0.3, 0), UDim2.new(), 90 }, { UDim2.new(1, 0, 0.3, 0), UDim2.new(0, 0, 0.7, 0), 270 },
    { UDim2.new(0.24, 0, 1, 0), UDim2.new(), 0 }, { UDim2.new(0.24, 0, 1, 0), UDim2.new(0.76, 0, 0, 0), 180 } } do
    local f = mk("Frame", { Size = sp[1], Position = sp[2], BackgroundColor3 = BLACK, BorderSizePixel = 0 }, overlay)
    vignette[#vignette + 1] = mk("UIGradient", { Rotation = sp[3] }, f)
end
local function setVignette()
    local edge = 1 - 0.85 * S.Vignette
    for _, g in vignette do
        g.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, edge), NumberSequenceKeypoint.new(1, 1) })
    end
end

--// Menu (Ui3) \\--
local Options, Toggles = Library.Options, Library.Toggles
local Window = Library:CreateWindow({
    Title = "Shaders",
    Footer = "custom sky, rain, puddles and lighting",
    Icon = "cloud-rain",
    Theme = "Ocean",
    ToggleKeybind = Enum.KeyCode.RightControl,
    ConfigFolder = "Ui3/Shaders",
    AutoLoad = false, -- a saved config would only move the sliders; the modes below set them
})

local function setOpt(key, value)
    local o = Options[key] or Toggles[key]
    if o then pcall(o.SetValue, o, value) end
    S[key] = value
end

local function toggle(box, key, text, tip, cb)
    return box:AddToggle(key, { Text = text, Default = S[key], Tooltip = tip, Callback = function(v)
        S[key] = v
        if cb then cb(v) end
    end })
end
local uiSync = false -- true while the script moves a slider itself (the day cycle), so the rounded value doesn't overwrite the exact one
local function slider(box, key, text, lo, hi, rounding, suffix, tip, cb)
    return box:AddSlider(key, { Text = text, Default = S[key], Min = lo, Max = hi, Rounding = rounding, Suffix = suffix or "", Tooltip = tip,
        Callback = function(v)
            if uiSync then return end
            S[key] = v
            if cb then cb(v) end
        end })
end

local applyMode
local Tabs = {
    Sky = Window:AddTab("Sky", "sun-moon", "Modes and time of day"),
    Weather = Window:AddTab("Weather", "cloud-rain", "Rain, puddles and wind"),
    Light = Window:AddTab("Light", "lightbulb", "Real-time lighting"),
    Look = Window:AddTab("Look", "palette", "Bloom, colour and the screen"),
    Stats = Window:AddTab("Stats", "activity", "What is running"),
}

do -- Sky
    local Mode = Tabs.Sky:AddLeftGroupbox("Mode", "wand-sparkles")
    local names = {}
    for _, m in MODES do names[#names + 1] = m[1] end
    Mode:AddDropdown("Mode", { Text = "Mode", Values = names, Default = S.Mode, Style = "Chips", Columns = 4,
        Tooltip = "Sets the time, clouds, fog, rain and wind. It blends in over a few seconds",
        Callback = function(v) if applyMode then applyMode(v) end end })
    toggle(Mode, "Cycle", "Day cycle", "Time moves by itself")
    slider(Mode, "DayLength", "Day length", 1, 30, 0, " min")
    local Sky = Tabs.Sky:AddRightGroupbox("Sky", "cloud-sun")
    slider(Sky, "Time", "Time of day", 0, 24, 1, " h")
    slider(Sky, "Cloud", "Clouds", 0, 1, 2)
    slider(Sky, "Fog", "Fog", 0, 1, 2)
end
do -- Weather
    local Rain = Tabs.Weather:AddLeftGroupbox("Rain", "cloud-drizzle")
    toggle(Rain, "Rain", "Rain", "Drops land on roofs, trees, the ground and you. Under cover none are drawn")
    slider(Rain, "RainAmount", "Amount", 0.05, 1, 2)
    slider(Rain, "Wind", "Wind", 0, 1, 2, "", "Slants the rain and gusts")
    toggle(Rain, "Lightning", "Lightning", "Needs heavy rain. Lights the whole scene")
    local Ground = Tabs.Weather:AddRightGroupbox("Ground", "droplets")
    toggle(Ground, "Puddles", "Puddles", "Water flows downhill, soaks into grass and sand, collects in dips and drains down holes")
    slider(Ground, "PuddleRate", "Fill speed", 0.2, 3, 1, "x")
    toggle(Ground, "Wet", "Wet surfaces", "Parts the rain hits darken and turn shiny, then dry")
    Ground:AddDropdown("Quality", { Text = "Quality", Values = { "Low", "Med", "High" }, Default = S.Quality,
        Tooltip = "How far the rain and puddles reach and how many drops and tiles are drawn",
        Callback = function(v)
            S.Quality = v
            Q = QUAL[v]
            mapHalf = buildOffsets()
            buildPools()
            scanDone = false
            LogFn("Quality " .. v)
        end })
end
do -- Light
    local Live = Tabs.Light:AddLeftGroupbox("Real-time", "sun")
    toggle(Live, "Adapt", "Sky light and eyes", "Rays up from you measure how much sky you can see. Under a roof the outdoor light drops and your eyes adapt")
    toggle(Live, "CloudShadows", "Cloud shadows", "Passing clouds dim the sun in drifting patches")
    toggle(Live, "Lamps", "Glowing parts light up", "Neon parts near you get a real light, stronger at night")
    toggle(Live, "Lantern", "Lantern", "A warm light on you")
    slider(Live, "Shadows", "Shadow softness", 0, 1, 2)
    local Torch = Tabs.Light:AddRightGroupbox("Flashlight", "flashlight")
    Torch:AddToggle("Flashlight", { Text = "Flashlight", Default = false, Callback = function(v) S.Flashlight = v end })
        :AddKeyPicker("FlashKey", { Default = "F", Mode = "Toggle", SyncToggleState = true, Text = "Flashlight", NoMode = false })
    slider(Torch, "FlashRange", "Range", 20, 140, 0, " studs")
    Torch:AddLabel("Colour"):AddColorPicker("FlashColor", { Default = S.FlashColor, Title = "Flashlight colour", Callback = function(c) S.FlashColor = c end })
end
do -- Look
    local Bl = Tabs.Look:AddLeftGroupbox("Bloom", "sparkles")
    toggle(Bl, "Bloom", "Bloom")
    slider(Bl, "BloomAmount", "Amount", 0, 2, 2)
    toggle(Bl, "SunRays", "Sun rays")
    local Co = Tabs.Look:AddRightGroupbox("Colour", "palette")
    slider(Co, "Contrast", "Contrast", -0.3, 0.5, 2)
    slider(Co, "Saturation", "Saturation", -0.5, 0.6, 2)
    slider(Co, "Exposure", "Exposure", -1, 1, 2)
    slider(Co, "Vignette", "Vignette", 0, 1, 2, "", nil, setVignette)
    Co:AddLabel("Tint"):AddColorPicker("Tint", { Default = S.Tint, Title = "Colour tint", Callback = function(c) S.Tint = c end })
end

local StatCards, RainBar, VisBar, Log
do -- Stats
    local Big = Tabs.Stats:AddBigGroupbox("Live", "activity")
    StatCards = Big:AddStatCards("Stats", { Cards = {
        { Title = "FPS", Value = 60, Icon = "gauge" },
        { Title = "Drops", Value = 0, Icon = "cloud-rain" },
        { Title = "Puddles", Value = 0, Icon = "droplets" },
        { Title = "Lights", Value = 0, Icon = "lightbulb" },
    } })
    RainBar = Big:AddProgressBar("RainMemory", { Text = "Rain so far", Default = 0, Max = 100, Percent = true })
    VisBar = Big:AddProgressBar("SkyOpen", { Text = "Sky you can see", Default = 100, Max = 100, Percent = true })
    local Console = Tabs.Stats:AddBigGroupbox("Console", "terminal")
    Log = Console:AddLog("Log", { Height = 120, MaxLines = 100, Timestamps = true })
end
LogFn = function(text) if Log then pcall(Log.Log, Log, text) end end

applyMode = function(name)
    local m
    for _, e in MODES do if e[1] == name then m = e[2] end end
    if not m then return end
    S.Mode = name
    setOpt("Time", m.time)
    setOpt("Cloud", m.cloud)
    setOpt("Fog", m.fog)
    setOpt("Wind", m.wind)
    setOpt("Rain", m.rain > 0)
    if m.rain > 0 then setOpt("RainAmount", m.rain) end
    setOpt("Lightning", m.light == true)
    LogFn("Mode: " .. name)
end

--// Main loop \\--
local function stop()
    if not Alive then return end
    Alive = false
    pcall(function() RunService:UnbindFromRenderStep("ShadersLoop") end)
    for _, c in Connections do pcall(c.Disconnect, c) end
    for i = #Cleanups, 1, -1 do pcall(Cleanups[i]) end
    Genv.__ShadersStop = nil
    if not Library.Unloaded then pcall(Library.Unload, Library) end
end
Genv.__ShadersStop = stop
Library:OnUnload(stop)

buildPools()
setVignette()
applyMode(S.Mode)
St.time = S.Time
Library:Notify({ Title = "Shaders", Description = "Pick a mode on the Sky tab. RightCtrl hides the menu.", Time = 5 })

local frame, simClock, renderClock, wetClock, mapClock, visClock, lampClock, uiClock = 0, 0, 0, 0, 0, 0, 0, 0
local function loop(dt)
    if not Alive then return end
    dt = min(dt, 0.1)
    local t = os.clock()
    frame += 1
    Stats.fps += (1 / max(dt, 1e-3) - Stats.fps) * 0.05
    local cam = Workspace.CurrentCamera
    if not cam then return end
    local camPos = cam.CFrame.Position
    visClock += dt
    if visClock > 0.15 then
        visClock = 0
        St.vis += (measureVis(camPos) - St.vis) * 0.5
    end
    applyLighting(dt, t)
    local ch = LocalPlayer.Character
    local root = ch and ch:FindFirstChild("HumanoidRootPart")
    if St.rain > 0.02 or Mem > 1 or anyWater then
        updateMap(camPos, root)
        mapClock += dt
        if mapClock > 1 then
            mapClock = 0
            rebuildKeys()
        end
    end
    Stats.cells = #Keys
    if St.rain > 0.02 or Stats.drops > 0 then updateRain(dt, t, cam) end
    simClock += dt
    if simClock >= 1 / 15 then
        if S.Puddles or Mem > 0 then simStep(simClock) end
        simClock = 0
    end
    if S.Puddles then
        if anyWater then wade(dt) end
        renderClock += dt
        if renderClock >= 0.1 and (anyWater or tilesShown) then
            renderClock = 0
            renderPuddles(camPos, cam.CFrame.LookVector)
        end
    elseif tilesShown then
        hideTiles()
    end
    updateEffects(dt)
    wetClock += dt
    if wetClock >= 0.25 then
        Wet.update(wetClock)
        wetClock = 0
        Lamps.update()
    end
    lampClock += dt
    if lampClock > 1 then
        lampClock = 0
        Lamps.scan(camPos)
        Stats.lamps = Lamps.count
    end
    updatePlayerLights(cam, t)
    uiClock += dt
    if uiClock > 0.25 then
        uiClock = 0
        pcall(function()
            StatCards:SetValue("FPS", floor(Stats.fps))
            StatCards:SetValue("Drops", Stats.drops)
            StatCards:SetValue("Puddles", Stats.tiles)
            StatCards:SetValue("Lights", Stats.lamps)
            RainBar:SetValue(floor(Mem / 4))
            VisBar:SetValue(floor(St.vis * 100))
            if S.Cycle and Options.Time then
                uiSync = true
                Options.Time:SetValue(S.Time)
                uiSync = false
            end
        end)
    end
end
local ok = pcall(function()
    RunService:BindToRenderStep("ShadersLoop", Enum.RenderPriority.Camera.Value + 2, loop)
end)
if not ok then
    Connections[#Connections + 1] = RunService.RenderStepped:Connect(loop)
end
