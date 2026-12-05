--// Obby Runner ---------------------------------------------------------------------------------
-- Walks and jumps your character through an obby to a spot you pick, on its own. It runs on its own,
-- outside the hub:
--
--   loadstring(game:HttpGet('https://raw.githubusercontent.com/iamdookie1/Rblx2/main/Universal/ObbyRunner.lua'))()
--
-- How it works:
--   1. Measure  your walk speed, jump speed, gravity, hip height and size, from your own character.
--   2. Scan     the parts around the way to the destination (in tiles, a few each frame) and sort them:
--               standable, hazard (kill/lava/damage names, red neon touch parts, parts that killed you before),
--               moving (left out), or just in the way.
--   3. Sample   standing spots on the tops of standable parts. Every spot is checked with real raycasts and
--               a body-sized box, so meshes, wedges and slopes work.
--   4. Simulate a stand-in of your character (a point and a body box) many times a frame: walks, jumps and
--               drops between spots, with your real jump arc and three ways to steer in the air, swept through
--               the map with Blockcasts. Only moves that clear everything and land on the spot are kept.
--   5. Search   for the fastest chain of moves (A*). With glitches on, it also tries wall hops (climbing a wall
--               by jumping again at the top of each jump) and ledge walking (standing half off an edge to get
--               around a wall), each found the same way: by simulating it.
--   6. Pace     to the time you asked for: waits on safe, wide platforms and/or walks slower, adjusting as it
--               goes so it finishes as close to that time as it can.
--   7. Drive    your humanoid through the plan with Move and Jump, steering each jump along the simulated arc.
--               If it lands somewhere else, gets stuck, or dies, it learns from it and plans again.
--
-- Everything here is LOCAL PLAYER ONLY.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer
local V3 = Vector3.new

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__ObbyUnload then
    pcall(Genv.__ObbyUnload)
end
Genv.__ObbyRun = (Genv.__ObbyRun or 0) + 1
local RUN = Genv.__ObbyRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__ObbyRun == RUN
end
-- parts that killed you, kept across reloads of the script
Genv.__ObbyLearned = Genv.__ObbyLearned or setmetatable({}, { __mode = "k" })
local Learned = Genv.__ObbyLearned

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
    TargetTime = 0,          -- seconds, 0 = as fast as it can
    Pace = "Wait on safe spots", -- Wait on safe spots / Walk slower / Both
    Chain = false,           -- keep going to the next checkpoint
    TakeOver = true,         -- pressing a move key stops it
    -- safety
    Safety = 50,             -- 0..100: margins from edges and on jumps
    StrictTouch = false,     -- any touch part that isn't a checkpoint counts as a hazard
    LearnDeaths = true,
    RetryOnDeath = true,
    AvoidMoving = true,
    ShowHazards = false,
    ShowPath = true,
    -- glitches
    Glitches = false,
    WallHops = true,
    MaxHops = 6,
    Ledges = true,
    LedgeOver = 0.7,
    -- search
    SearchRadius = 160,
    SearchHeight = 120,
    NodeSpacing = 3,
    MaxDrop = 40,
    Budget = 4,              -- ms of planning per frame
    MaxNodes = 6000,
}

local Connections, Cleanups = {}, {}
local function connect(signal, fn)
    local c = signal:Connect(fn)
    Connections[#Connections + 1] = c
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "OBBY RUNNER", Description = text, Time = seconds or 3 })
end
local function flat(v)
    return V3(v.X, 0, v.Z)
end

local function char()
    local c = LocalPlayer.Character
    local hum = c and c:FindFirstChildOfClass("Humanoid")
    local root = c and c:FindFirstChild("HumanoidRootPart")
    if hum and root and hum.Health > 0 then
        return c, root, hum
    end
    return nil
end
local function characters()
    local list = { Workspace.CurrentCamera }
    for _, p in Players:GetPlayers() do
        if p.Character then
            list[#list + 1] = p.Character
        end
    end
    return list
end

-- Margins from the Safety slider.
local function margins()
    local k = math.clamp(Settings.Safety, 0, 100) / 100
    return {
        edge = 0.35 + 0.9 * k,       -- studs kept from a platform's edge
        jump = 0.05 + 0.2 * k,       -- share of the jump's reach kept spare
        peak = 0.25 + 0.6 * k,       -- studs kept below the top of the jump
        hazard = 0.4 + 1.6 * k,      -- studs kept from hazards
    }
end

--// Body \\--
-- Your character as the planner sees it.
local Body = {}
local function solidParams()
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = characters()
    pcall(function()
        params.RespectCanCollide = true
    end)
    return params
end
function Body.measure(params)
    local c, root, hum = char()
    if not c then
        return nil
    end
    params = params or solidParams()
    local g = Workspace.Gravity
    local v
    if hum.UseJumpPower then
        v = hum.JumpPower
    else
        v = math.sqrt(2 * g * hum.JumpHeight)
    end
    local rootOff
    if hum.RigType == Enum.HumanoidRigType.R6 then
        rootOff = 2 + root.Size.Y / 2
    else
        rootOff = hum.HipHeight + root.Size.Y / 2
    end
    local hit = Workspace:Raycast(root.Position, V3(0, -(rootOff + 3), 0), params)
    if hit and hum.FloorMaterial ~= Enum.Material.Air then
        rootOff = root.Position.Y - hit.Position.Y
    end
    local okB, bcf, bsize = pcall(c.GetBoundingBox, c)
    local H = 5
    if okB then
        H = math.clamp((bcf.Position.Y + bsize.Y / 2) - (root.Position.Y - rootOff), 3, 12)
    end
    local w = math.clamp(math.max(root.Size.X, root.Size.Z) / 2, 0.5, 1.5)
    return {
        s = math.max(hum.WalkSpeed, 1), v = v, g = g, peak = v * v / (2 * g), rootOff = rootOff, H = H, w = w,
    }
end

--// Safety \\--
local Safety = { cache = {} }
local BAD = { "kill", "lava", "death", "dead", "spike", "damage", "hurt", "acid", "toxic", "laser", "void", "reset",
    "poison", "burn", "harm", "deadly", "zap", "electric", "saw", "blade", "die" }
local GOOD = { "checkpoint", "spawn", "stage", "win", "finish", "safe", "goal" }
local function hasWord(name, words)
    for _, w in words do
        if name:find(w, 1, true) then
            return true
        end
    end
    return false
end
-- "safe", "hazard"
function Safety.of(part)
    if Learned[part] then
        return "hazard"
    end
    local cached = Safety.cache[part]
    if cached then
        return cached
    end
    local own = part.Name:lower()
    local parent = part.Parent and part.Parent.Name:lower() or ""
    local out = "safe"
    local touch = part.CanTouch and part:FindFirstChildOfClass("TouchTransmitter") ~= nil
    if hasWord(own, BAD) then
        out = "hazard"
    elseif hasWord(own, GOOD) or part:IsA("SpawnLocation") then
        out = "safe"
    elseif hasWord(parent, BAD) and not hasWord(parent, GOOD) then
        out = "hazard"
    elseif touch then
        local c = part.Color
        local reddish = c.R > 0.65 and c.G < 0.4 and c.B < 0.35
        if Settings.StrictTouch or (reddish and part.Material == Enum.Material.Neon) then
            out = "hazard"
        end
    end
    Safety.cache[part] = out
    return out
end

-- Hazards in a grid of 16 stud cells, so a check only looks at the ones nearby.
local Hazards = { cells = {}, list = {} }
local HCELL = 16
function Hazards.reset()
    Hazards.cells, Hazards.list = {}, {}
end
function Hazards.add(part)
    local cf, half = part.CFrame, part.Size / 2
    local h = { part = part, cf = cf, half = half }
    Hazards.list[#Hazards.list + 1] = h
    local r, u, l = cf.RightVector, cf.UpVector, cf.LookVector
    local ex = math.abs(r.X) * half.X + math.abs(u.X) * half.Y + math.abs(l.X) * half.Z
    local ez = math.abs(r.Z) * half.X + math.abs(u.Z) * half.Y + math.abs(l.Z) * half.Z
    local p = cf.Position
    for cx = math.floor((p.X - ex - 4) / HCELL), math.floor((p.X + ex + 4) / HCELL) do
        for cz = math.floor((p.Z - ez - 4) / HCELL), math.floor((p.Z + ez + 4) / HCELL) do
            local key = cx * 100003 + cz
            local cell = Hazards.cells[key]
            if not cell then
                cell = {}
                Hazards.cells[key] = cell
            end
            cell[#cell + 1] = h
        end
    end
end
-- Is a body standing with its feet at p touching (or within pad of) a hazard?
function Hazards.body(p, H, pad, ypad)
    local cell = Hazards.cells[math.floor(p.X / HCELL) * 100003 + math.floor(p.Z / HCELL)]
    if not cell then
        return false
    end
    for _, h in cell do
        for _, dy in { 0.2, H * 0.5, H - 0.2 } do
            local o = h.cf:PointToObjectSpace(p + V3(0, dy, 0))
            if math.abs(o.X) <= h.half.X + pad and math.abs(o.Y) <= h.half.Y + (ypad or 0.3) and math.abs(o.Z) <= h.half.Z + pad then
                return h
            end
        end
    end
    return false
end

--// Planner \\--
local Planner = { status = "Idle", busy = false, co = nil, sliceStart = 0, result = nil }
local CELL = 4

local function yieldIfSlow()
    if os.clock() - Planner.sliceStart > Settings.Budget / 1000 then
        coroutine.yield()
    end
end

-- The face of a part that points most up: center, normal, and its two in-plane axes with half sizes.
local function topFace(part)
    local cf, s = part.CFrame, part.Size
    local axes = {
        { cf.RightVector, s.X / 2, cf.UpVector, s.Y / 2, cf.LookVector, s.Z / 2 },
        { cf.UpVector, s.Y / 2, cf.RightVector, s.X / 2, cf.LookVector, s.Z / 2 },
        { cf.LookVector, s.Z / 2, cf.RightVector, s.X / 2, cf.UpVector, s.Y / 2 },
    }
    local best, bestY, sign
    for _, a in axes do
        for _, sg in { 1, -1 } do
            local ny = a[1].Y * sg
            if not bestY or ny > bestY then
                best, bestY, sign = a, ny, sg
            end
        end
    end
    local n = best[1] * sign
    return cf.Position + n * best[2], n, best[3], best[4], best[5], best[6]
end

function Planner.plan(startPos, goalPos)
    local m = margins()
    local solid = RaycastParams.new()
    solid.FilterType = Enum.RaycastFilterType.Exclude
    solid.FilterDescendantsInstances = characters()
    pcall(function()
        solid.RespectCanCollide = true
    end)
    local overlap = OverlapParams.new()
    overlap.FilterType = Enum.RaycastFilterType.Exclude
    overlap.FilterDescendantsInstances = characters()
    local overlapSolid = OverlapParams.new()
    overlapSolid.FilterType = Enum.RaycastFilterType.Exclude
    overlapSolid.FilterDescendantsInstances = characters()
    pcall(function()
        overlapSolid.RespectCanCollide = true
    end)

    local B = Body.measure(solid)
    if not B then
        return nil, "No character"
    end
    local s, v, g, peak, H, w = B.s, B.v, B.g, B.peak, B.H, B.w
    local hpad, hypad = w + m.hazard * 0.5, 0.2 + m.hazard * 0.2
    local glitchOn = Settings.Glitches

    --// 1. scan the region in tiles
    Planner.status = "Scanning the map"
    local lo = V3(math.min(startPos.X, goalPos.X) - Settings.SearchRadius, math.min(startPos.Y, goalPos.Y) - Settings.MaxDrop - 10,
        math.min(startPos.Z, goalPos.Z) - Settings.SearchRadius)
    local hi = V3(math.max(startPos.X, goalPos.X) + Settings.SearchRadius, math.max(startPos.Y, goalPos.Y) + Settings.SearchHeight,
        math.max(startPos.Z, goalPos.Z) + Settings.SearchRadius)
    local parts, seen = {}, {}
    local TILE = 160
    for x = lo.X, hi.X, TILE do
        for z = lo.Z, hi.Z, TILE do
            local x2, z2 = math.min(x + TILE, hi.X), math.min(z + TILE, hi.Z)
            local size = V3(math.max(x2 - x, 1), hi.Y - lo.Y, math.max(z2 - z, 1))
            local center = V3((x + x2) / 2, (lo.Y + hi.Y) / 2, (z + z2) / 2)
            local ok, found = pcall(Workspace.GetPartBoundsInBox, Workspace, CFrame.new(center), size, overlap)
            if ok then
                for _, p in found do
                    if not seen[p] then
                        seen[p] = true
                        parts[#parts + 1] = p
                    end
                end
            end
            yieldIfSlow()
        end
    end

    --// 2. sort them
    Planner.status = ("Sorting %d parts"):format(#parts)
    Hazards.reset()
    local ground, trusses, startCF = {}, {}, {}
    for i, p in parts do
        local kind = Safety.of(p)
        local moving = not p.Anchored
        if kind == "hazard" then
            Hazards.add(p)
        elseif moving then
            if Settings.AvoidMoving and p.CanCollide then
                Hazards.add(p)
            end
        elseif p.CanCollide then
            if p:IsA("TrussPart") then
                trusses[#trusses + 1] = p
            end
            ground[#ground + 1] = p
            startCF[p] = p.CFrame
        end
        if i % 200 == 0 then
            yieldIfSlow()
        end
    end

    --// 3. standing spots
    Planner.status = ("Finding standing spots on %d parts"):format(#ground)
    local nodes, grid = {}, {}
    local partSp = {}
    local function addNode(pos, part, glitch, area, sp)
        if #nodes >= Settings.MaxNodes then
            return nil
        end
        local n = { p = pos, part = part, glitch = glitch, area = area or 0, id = #nodes + 1,
            sp = sp or (part and partSp[part]) or Settings.NodeSpacing }
        nodes[n.id] = n
        if Planner.trace then
            Planner.trace("node", pos, nil, part and part.Name, glitch)
        end
        local key = math.floor(pos.X / CELL) * 100003 + math.floor(pos.Z / CELL)
        local cell = grid[key]
        if not cell then
            cell = {}
            grid[key] = cell
        end
        cell[#cell + 1] = n
        return n
    end
    -- A spot where a body fits: ground below p (on `part` if given), headroom, no hazard.
    local function standAt(p, part)
        -- hazards first, so a spot too close to one can be moved out to its edge (see the sampling below)
        local hz = Hazards.body(p, H, hpad, hypad)
        if hz then
            return nil, nil, hz
        end
        local hit = Workspace:Raycast(p + V3(0, 1.5, 0), V3(0, -4, 0), solid)
        if not hit or hit.Normal.Y < 0.7 or (part and hit.Instance ~= part) then
            return nil
        end
        if Safety.of(hit.Instance) == "hazard" then
            return nil
        end
        local gp = hit.Position
        hz = Hazards.body(gp, H, hpad, hypad)
        if hz then
            return nil, nil, hz
        end
        local boxCenter = gp + V3(0, 0.45 + (H - 0.5) / 2, 0)
        local okO, inBox = pcall(Workspace.GetPartBoundsInBox, Workspace, CFrame.new(boxCenter), V3(w * 1.8, H - 0.5, w * 1.8), overlapSolid)
        if okO and #inBox > 0 then
            return nil
        end
        return gp, hit.Instance
    end
    for gi, part in ground do
        local c, n, ua, hu, va, hv = topFace(part)
        if n.Y >= 0.7 or not part:IsA("Part") or part.Shape ~= Enum.PartType.Block then
            local area = hu * hv * 4
            local sp = math.max(Settings.NodeSpacing, math.sqrt(area / 300))
            partSp[part] = sp
            local inset = m.edge
            local function axis(half)
                if half - inset <= 0.05 then
                    return half >= 0.3 and { 0 } or {}
                end
                local count = math.max(1, math.floor((half - inset) * 2 / sp) + 1)
                local out = {}
                for k = 0, count - 1 do
                    out[#out + 1] = count == 1 and 0 or (-(half - inset) + (2 * (half - inset)) * k / (count - 1))
                end
                return out
            end
            for _, a in axis(hu) do
                for _, b in axis(hv) do
                    local p = c + ua * a + va * b
                    local gp, gpart, hz = standAt(p, part)
                    if gp then
                        addNode(gp, gpart, false, area, sp)
                    elseif hz then
                        -- too close to a hazard: move the spot out to the hazard's safe boundary, so there is
                        -- always a spot right at the edge to jump from
                        local o = hz.cf:PointToObjectSpace(p)
                        local hx, hzz = hz.half.X + hpad + 0.15, hz.half.Z + hpad + 0.15
                        local sx, sz = o.X >= 0 and 1 or -1, o.Z >= 0 and 1 or -1
                        local options = {
                            { hx - o.X * sx, V3(sx * hx, o.Y, o.Z) }, { hx + o.X * sx, V3(-sx * hx, o.Y, o.Z) },
                            { hzz - o.Z * sz, V3(o.X, o.Y, sz * hzz) }, { hzz + o.Z * sz, V3(o.X, o.Y, -sz * hzz) },
                        }
                        table.sort(options, function(x, y)
                            return x[1] < y[1]
                        end)
                        for _, opt in options do
                            if opt[1] <= sp then
                                local p2 = hz.cf * opt[2]
                                local gp2, gpart2 = standAt(V3(p2.X, p.Y, p2.Z), part)
                                if gp2 then
                                    addNode(gp2, gpart2, false, area, sp)
                                    break
                                end
                            end
                        end
                    end
                end
            end
            -- ledge spots: standing half off an edge (glitch)
            if glitchOn and Settings.Ledges and n.Y >= 0.9 then
                local over = math.min(Settings.LedgeOver, w * 0.9)
                for _, side in { { ua, hu, va, hv }, { va, hv, ua, hu } } do
                    local out1, h1, along, h2 = side[1], side[2], side[3], side[4]
                    for _, sg in { 1, -1 } do
                        local count = math.max(1, math.floor(h2 * 2 / sp))
                        for k = 0, count - 1 do
                            local t = count == 1 and 0 or (-h2 + 2 * h2 * (k + 0.5) / count)
                            local edgeIn = c + out1 * (sg * (h1 - 0.15)) + along * t
                            local hit = Workspace:Raycast(edgeIn + V3(0, 1.5, 0), V3(0, -4, 0), solid)
                            if hit and hit.Instance == part then
                                local outward = flat(out1 * sg)
                                if outward.Magnitude > 0.5 then
                                    local lp = hit.Position + outward.Unit * (over + 0.15)
                                    local boxCenter = lp + V3(0, 0.45 + (H - 0.5) / 2, 0)
                                    local okO, inBox = pcall(Workspace.GetPartBoundsInBox, Workspace, CFrame.new(boxCenter),
                                        V3(w * 1.8, H - 0.5, w * 1.8), overlapSolid)
                                    if okO and #inBox == 0 and not Hazards.body(lp, H, hpad, hypad) then
                                        local ln = addNode(lp, part, true, 0)
                                        if ln then
                                            ln.support = hit.Position
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
        if gi % 4 == 0 then
            yieldIfSlow()
        end
    end

    -- start and goal
    local startNode
    do
        local hit = Workspace:Raycast(startPos + V3(0, 1, 0), V3(0, -6, 0), solid)
        startNode = addNode(hit and hit.Position or startPos, hit and hit.Instance, false, 0)
        if not startNode then
            return nil, "Too many standing spots: raise Max nodes or lower the search area"
        end
        startNode.isStart = true
    end
    local goalNode
    do
        local hit = Workspace:Raycast(goalPos + V3(0, 3, 0), V3(0, -12, 0), solid)
        local gp = hit and hit.Position or goalPos
        goalNode = addNode(gp, hit and hit.Instance, false, 0)
        if not goalNode then
            return nil, "Too many standing spots: raise Max nodes or lower the search area"
        end
        goalNode.isGoal = true
    end

    -- truss climbs: from the ground at a truss's side to spots near its top
    local function near(p, r, f)
        local cx, cz = math.floor(p.X / CELL), math.floor(p.Z / CELL)
        local k = math.ceil(r / CELL)
        for x = cx - k, cx + k do
            for z = cz - k, cz + k do
                local cell = grid[x * 100003 + z]
                if cell then
                    for _, n in cell do
                        f(n)
                    end
                end
            end
        end
    end
    for _, t in trusses do
        local cf, sz = t.CFrame, t.Size
        local topY = cf.Position.Y + (math.abs(cf.UpVector.Y) * sz.Y + math.abs(cf.RightVector.Y) * sz.X + math.abs(cf.LookVector.Y) * sz.Z) / 2
        local botY = cf.Position.Y * 2 - topY
        for _, dir in { cf.RightVector, -cf.RightVector, cf.LookVector, -cf.LookVector } do
            local d = flat(dir)
            if d.Magnitude > 0.5 then
                d = d.Unit
                local half = math.abs(dir:Dot(cf.RightVector)) > 0.5 and sz.X / 2 or sz.Z / 2
                local face = flat(cf.Position) + d * (half + w + 0.2)
                local hit = Workspace:Raycast(V3(face.X, botY + 3, face.Z), V3(0, -8, 0), solid)
                if hit and hit.Normal.Y > 0.7 and Safety.of(hit.Instance) ~= "hazard" then
                    local base = addNode(hit.Position, hit.Instance, false, 0)
                    if base then
                        base.extra = base.extra or {}
                        near(V3(cf.Position.X, 0, cf.Position.Z), 6, function(n)
                            if n ~= base and n.p.Y >= topY - 1 and n.p.Y <= topY + 2.5 then
                                local rise = n.p.Y - base.p.Y
                                base.extra[#base.extra + 1] = { kind = "truss", to = n, truss = t, topY = topY, face = -d,
                                    cost = rise / (s * 0.7) + (flat(n.p) - flat(cf.Position)).Magnitude / s + 0.6 }
                            end
                        end)
                    end
                end
            end
        end
    end

    --// 4. moves, simulated
    local margin = m.jump
    local walkR = math.max(Settings.NodeSpacing * 1.8, 4.5)
    local tMax = (v + math.sqrt(v * v + 2 * g * Settings.MaxDrop)) / g
    local jumpR = s * tMax
    local boxSize = V3(w * 1.8, H - 0.3, w * 1.8)
    local walkBox = V3(w * 1.8, H - 0.75, w * 1.8)

    local function blockcast(from, to, size, bottom)
        local dir = to - from
        if dir.Magnitude < 0.02 then
            return nil
        end
        local center = from + V3(0, bottom + size.Y / 2, 0)
        local ok, hit = pcall(Workspace.Blockcast, Workspace, CFrame.new(center), size, dir, solid)
        return ok and hit or nil
    end
    local function supported(p, expectY, footprint)
        local pts = { p }
        if footprint then
            pts = { p, p + V3(w * 0.85, 0, 0), p - V3(w * 0.85, 0, 0), p + V3(0, 0, w * 0.85), p - V3(0, 0, w * 0.85) }
        end
        for _, q in pts do
            local hit = Workspace:Raycast(q + V3(0, 1.6, 0), V3(0, -3.4, 0), solid)
            if hit and hit.Normal.Y > 0.7 and math.abs(hit.Position.Y - expectY) <= 1.1 and Safety.of(hit.Instance) ~= "hazard" then
                return true
            end
        end
        return false
    end
    local function walkOk(a, b, allowGlitch)
        local d = (flat(b.p) - flat(a.p)).Magnitude
        local steps = math.max(1, math.ceil(d))
        local footprint = allowGlitch and (a.glitch or b.glitch)
        for k = 1, steps do
            local t = k / steps
            local p = a.p:Lerp(b.p, t)
            if not supported(p, p.Y, footprint) then
                if allowGlitch and not footprint and supported(p, p.Y, true) then
                    footprint = true
                else
                    return false
                end
            end
            if Hazards.body(p, H, hpad, hypad) then
                return false
            end
        end
        if blockcast(a.p, b.p, walkBox, 0.6) then
            return false
        end
        return true, footprint
    end
    local PROFILES = { "early", "uniform", "late" }
    local function prog(profile, tau, t, d)
        if d < 0.01 then
            return 1
        end
        if profile == "uniform" then
            return tau / t
        elseif profile == "early" then
            return math.min(1, tau * s / d)
        end
        return math.max(0, 1 - (t - tau) * s / d)
    end
    local function jumpSim(a, b, jump)
        local dy = b.p.Y - a.p.Y
        local d = (flat(b.p) - flat(a.p)).Magnitude
        local vy0 = jump and v or 0
        if jump and dy > peak - m.peak then
            return nil
        end
        if not jump and dy > -0.6 then
            return nil
        end
        local disc = vy0 * vy0 - 2 * g * dy
        if disc < 0 then
            return nil
        end
        local t = (vy0 + math.sqrt(disc)) / g
        if d > s * t * (1 - margin) then
            return nil
        end
        local delta = flat(b.p) - flat(a.p)
        local steps = math.clamp(math.ceil(t / 0.06), 4, 16)
        for _, profile in PROFILES do
            local okP, failWhy = true, nil
            local prev = a.p
            for k = 1, steps do
                local tau = t * k / steps
                local p = a.p + delta * prog(profile, tau, t, d) + V3(0, vy0 * tau - g * tau * tau / 2, 0)
                local hitB = k < steps and blockcast(prev, p, boxSize, 0.2)
                if hitB then
                    okP, failWhy = false, hitB.Instance
                    break
                end
                local hz = Hazards.body(p, H, hpad, hypad)
                if hz then
                    okP, failWhy = false, hz
                    break
                end
                prev = p
            end
            if Planner.trace then
                Planner.trace("jump", a.p, b.p, profile, okP, failWhy)
            end
            if okP then
                return { kind = jump and "jump" or "drop", jump = jump, profile = profile, t = t, cost = t + (jump and 0.12 or 0.08) }
            end
            yieldIfSlow()
        end
        return nil
    end
    -- Wall hops from a spot: a wall right next to it, with a standable top too high for one jump.
    local function wallHops(a)
        if a.walls ~= nil then
            return a.walls
        end
        a.walls = {}
        local gain = peak * 0.85
        for i = 0, 7 do
            local ang = i * math.pi / 4
            local dir = V3(math.cos(ang), 0, math.sin(ang))
            local hit = Workspace:Raycast(a.p + V3(0, 1, 0), dir * (w + 2), solid)
            if hit and math.abs(hit.Normal.Y) < 0.2 and Safety.of(hit.Instance) ~= "hazard" then
                local nrm = flat(hit.Normal).Unit
                local col = flat(hit.Position) + nrm * (w + 0.15) + V3(0, a.p.Y, 0)
                local reach = Settings.MaxHops * gain
                local top = Workspace:Raycast(flat(hit.Position) - nrm * 0.6 + V3(0, a.p.Y + reach + 2, 0), V3(0, -(reach + 1.5), 0), solid)
                if top and top.Normal.Y > 0.7 and Safety.of(top.Instance) ~= "hazard" then
                    local rise = top.Position.Y - a.p.Y
                    if rise > peak - m.peak and rise <= reach then
                        -- the wall has to run the whole way up, and the column in front of it has to be clear
                        local wallOk = true
                        for y = 1, rise - 0.5, 1.5 do
                            local wh = Workspace:Raycast(col + V3(0, y, 0), -nrm * (w + 1), solid)
                            if not wh or Safety.of(wh.Instance) == "hazard" then
                                wallOk = false
                                break
                            end
                        end
                        local colClear = wallOk and not blockcast(col + V3(0, 0.3, 0), col + V3(0, rise + 0.6, 0), boxSize, 0.2)
                            and not Hazards.body(col + V3(0, rise / 2, 0), H, hpad, hypad)
                        if colClear then
                            local landing = flat(hit.Position) - nrm * (w + 0.6) + V3(0, top.Position.Y, 0)
                            local gp, gpart = standAt(landing, nil)
                            if gp then
                                local to = addNode(gp, gpart, false, 0)
                                if to then
                                    local hops = math.ceil(rise / gain)
                                    a.walls[#a.walls + 1] = { kind = "wallhop", to = to, col = col, n = nrm, topY = top.Position.Y,
                                        hops = hops, glitch = true,
                                        cost = (flat(col) - flat(a.p)).Magnitude / s + hops * (v / g + 0.15) + 0.5 }
                                end
                            end
                        end
                    end
                end
            end
        end
        return a.walls
    end

    --// 5. search
    local function search(allowGlitch)
        Planner.status = allowGlitch and "Searching (with glitches)" or "Searching"
        local gScore, came, closed = { [startNode] = 0 }, {}, {}
        local heap = { { f = 0, n = startNode } }
        local function push(f, n)
            local hp = heap
            hp[#hp + 1] = { f = f, n = n }
            local i = #hp
            while i > 1 do
                local par = i // 2
                if hp[par].f <= hp[i].f then
                    break
                end
                hp[par], hp[i] = hp[i], hp[par]
                i = par
            end
        end
        local function pop()
            local hp = heap
            local top = hp[1]
            local last = table.remove(hp)
            if #hp > 0 then
                hp[1] = last
                local i = 1
                while true do
                    local l, r, sm = i * 2, i * 2 + 1, i
                    if l <= #hp and hp[l].f < hp[sm].f then
                        sm = l
                    end
                    if r <= #hp and hp[r].f < hp[sm].f then
                        sm = r
                    end
                    if sm == i then
                        break
                    end
                    hp[sm], hp[i] = hp[i], hp[sm]
                    i = sm
                end
            end
            return top
        end
        local function h(n)
            return (flat(goalNode.p) - flat(n.p)).Magnitude / s
        end
        local expanded = 0
        while #heap > 0 do
            local cur = pop().n
            if not closed[cur] then
                closed[cur] = true
                expanded += 1
                if cur == goalNode or ((flat(cur.p) - flat(goalNode.p)).Magnitude < 2 and math.abs(cur.p.Y - goalNode.p.Y) < 1.5) then
                    local steps, n = {}, cur
                    while came[n] do
                        table.insert(steps, 1, { edge = came[n].edge, from = came[n].from, to = n })
                        n = came[n].from
                    end
                    return steps, gScore[cur], expanded
                end
                local function relax(to, edge)
                    if closed[to] or (to.glitch and not allowGlitch) then
                        return
                    end
                    if Planner.bad[Planner.edgeKey(cur.p, to.p)] then
                        return
                    end
                    local ng = gScore[cur] + edge.cost
                    if not gScore[to] or ng < gScore[to] - 1e-6 then
                        gScore[to] = ng
                        came[to] = { from = cur, edge = edge }
                        push(ng + h(to) * 1.3, to)
                    end
                end
                for _, e in cur.extra or {} do
                    relax(e.to, e)
                end
                if allowGlitch and Settings.WallHops then
                    for _, e in wallHops(cur) do
                        relax(e.to, e)
                    end
                end
                local wR = math.max(walkR, (cur.sp or 0) * 1.6)
                local byPart = {}
                near(cur.p, math.max(jumpR, wR), function(n)
                    if n == cur or closed[n] or (n.glitch and not allowGlitch) then
                        return
                    end
                    local dy = n.p.Y - cur.p.Y
                    if dy > peak or dy < -Settings.MaxDrop then
                        return
                    end
                    local d = (flat(n.p) - flat(cur.p)).Magnitude
                    if gScore[n] and gScore[n] <= gScore[cur] + d / s then
                        return -- can't get there faster this way
                    end
                    local samePart = n.part and n.part == cur.part and math.abs(dy) <= 1
                    local walkTried, walkable = false, false
                    if d <= math.max(wR, (n.sp or 0) * 1.6) and math.abs(dy) <= 1 then
                        local ok, footprint = walkOk(cur, n, allowGlitch)
                        walkTried, walkable = true, ok
                        if ok then
                            relax(n, { kind = "walk", cost = d / s + 0.02, glitch = footprint })
                            return
                        end
                    end
                    if d > jumpR then
                        return
                    end
                    -- on the same part, only jump where walking straight there doesn't work (a hazard or a
                    -- wall across it); otherwise the walk spots in between already cover it
                    if samePart then
                        if not walkTried then
                            walkable = walkOk(cur, n, allowGlitch)
                        end
                        if walkable then
                            return
                        end
                    end
                    -- can the jump reach at all? (cheap, before any simulating)
                    if dy > peak - m.peak then
                        return
                    end
                    local t = (v + math.sqrt(v * v - 2 * g * dy)) / g
                    if d > s * t * (1 - margin) then
                        return
                    end
                    local key = n.part or n
                    local list = byPart[key]
                    if not list then
                        list = {}
                        byPart[key] = list
                    end
                    list[#list + 1] = { n = n, d = d }
                end)
                for _, list in byPart do
                    table.sort(list, function(a, b)
                        return a.d < b.d
                    end)
                    for k = 1, math.min(3, #list) do
                        local c = list[k]
                        local e = jumpSim(cur, c.n, true)
                        if e then
                            e.glitch = cur.glitch or c.n.glitch
                            relax(c.n, e)
                            break
                        end
                    end
                end
                yieldIfSlow()
            end
        end
        return nil, nil, expanded
    end

    local plain, plainT, ex1 = search(false)
    local glitchy, glitchT, ex2
    if glitchOn then
        glitchy, glitchT, ex2 = search(true)
    end

    -- leave out spots on parts that moved while planning
    local movedOn = false
    for _, steps in { plain, glitchy } do
        for _, st in steps or {} do
            local p = st.to.part
            if p and startCF[p] and p.CFrame ~= startCF[p] then
                movedOn = true
            end
        end
    end

    local info = {
        body = B, nodes = #nodes, hazards = #Hazards.list, expanded = (ex1 or 0) + (ex2 or 0),
        plainT = plainT, glitchT = glitchT, movedOn = movedOn, goal = goalNode.p,
    }
    -- Pick: fastest if no time was asked; otherwise the plan without glitches when it can make the time,
    -- else the faster one.
    local steps, total, usedGlitch = plain, plainT, false
    if glitchy and (not plain or (Settings.TargetTime <= 0 and glitchT < plainT - 0.05)
        or (Settings.TargetTime > 0 and plainT > Settings.TargetTime and glitchT < plainT - 0.05)) then
        steps, total, usedGlitch = glitchy, glitchT, true
    end
    if not steps then
        return nil, ("No way found (%d spots, %d hazards)%s"):format(#nodes, #Hazards.list,
            glitchOn and "" or ". Try glitches or a bigger search"), info
    end
    info.total, info.usedGlitch = total, usedGlitch
    return steps, nil, info
end
Planner.bad = Genv.__ObbyBadEdges or {}
Genv.__ObbyBadEdges = Planner.bad
function Planner.edgeKey(a, b)
    return ("%d,%d,%d>%d,%d,%d"):format(a.X * 2 // 1, a.Y * 2 // 1, a.Z * 2 // 1, b.X * 2 // 1, b.Y * 2 // 1, b.Z * 2 // 1)
end
function Planner.start(startPos, goalPos, onDone)
    Planner.busy = true
    Planner.status = "Planning"
    Planner.co = coroutine.create(function()
        local ok, steps, err, info = pcall(Planner.plan, startPos, goalPos)
        Planner.busy = false
        if not ok then
            onDone(nil, tostring(steps))
        else
            onDone(steps, err, info)
        end
    end)
end
function Planner.tick()
    local co = Planner.co
    if not co then
        return
    end
    Planner.sliceStart = os.clock()
    local ok, err = coroutine.resume(co)
    if not ok then
        Planner.co, Planner.busy = nil, false
        Planner.status = "Planner error: " .. tostring(err)
    elseif coroutine.status(co) == "dead" then
        Planner.co = nil
    end
end

--// Destination \\--
local Dest = { pos = nil, label = "none", picking = false }
local function rayFromCamera(x, y, screen)
    local cam = Workspace.CurrentCamera
    local ray = screen and cam:ScreenPointToRay(x, y) or cam:ViewportPointToRay(x, y)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = characters()
    return Workspace:Raycast(ray.Origin, ray.Direction * 2000, params)
end
function Dest.set(pos, label)
    Dest.pos, Dest.label = pos, label
    notify("Destination: " .. label, 2)
end
function Dest.looking()
    local cam = Workspace.CurrentCamera
    local hit = rayFromCamera(cam.ViewportSize.X / 2, cam.ViewportSize.Y / 2)
    if not hit then
        notify("Nothing there to stand on", 3)
        return
    end
    Dest.set(hit.Position, ("where you looked (%d studs)"):format(math.floor((hit.Position - cam.CFrame.Position).Magnitude)))
end
connect(UserInputService.InputBegan, function(input, processed)
    if not alive() then
        return
    end
    if Dest.picking and not processed and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
        Dest.picking = false
        local hit
        if input.UserInputType == Enum.UserInputType.Touch then
            hit = rayFromCamera(input.Position.X, input.Position.Y, true)
        else
            local m = UserInputService:GetMouseLocation()
            hit = rayFromCamera(m.X, m.Y)
        end
        if hit then
            Dest.set(hit.Position, "the spot you clicked")
        else
            notify("Nothing there to stand on", 3)
        end
    end
end)

-- Checkpoints: numbered parts named checkpoint / stage / cp / level / spawn, and finish / win parts.
local Checkpoints = {}
local function cpNumber(inst)
    local name = inst.Name:lower()
    local parentName = inst.Parent and inst.Parent.Name:lower() or ""
    local isCp = name:find("checkpoint") or name:find("stage") or name:find("^cp") or name:find("level") or inst:IsA("SpawnLocation")
    local isEnd = name:find("finish") or name:find("win") or name:find("victory") or name:find("^end")
    local num = tonumber(name:match("(%d+)%s*$")) or tonumber(name:match("^(%d+)$"))
    if not num and (parentName:find("checkpoint") or parentName:find("stage")) then
        num = tonumber(name:match("(%d+)"))
    end
    if isEnd and not num then
        return math.huge
    end
    if isCp or (num and (parentName:find("checkpoint") or parentName:find("stage"))) then
        return num
    end
    return nil
end
function Checkpoints.current()
    local ls = LocalPlayer:FindFirstChild("leaderstats")
    if ls then
        for _, v in ls:GetChildren() do
            local n = v.Name:lower()
            if (v:IsA("IntValue") or v:IsA("NumberValue")) and (n:find("stage") or n:find("level") or n:find("checkpoint") or n == "cp") then
                return v.Value
            end
        end
    end
    return nil
end
function Checkpoints.next(done)
    task.spawn(function()
        local all = Workspace:GetDescendants()
        local list = {}
        local t0 = os.clock()
        for i, inst in all do
            if inst:IsA("BasePart") then
                local num = cpNumber(inst)
                if num then
                    list[#list + 1] = { part = inst, num = num }
                end
            end
            if i % 2000 == 0 and os.clock() - t0 > 0.004 then
                task.wait()
                t0 = os.clock()
            end
        end
        local _, root = char()
        local cur = Checkpoints.current()
        if not cur and root then
            local best, bestD
            for _, c in list do
                if c.num ~= math.huge then
                    local d = (c.part.Position - root.Position).Magnitude
                    if not bestD or d < bestD then
                        best, bestD = c, d
                    end
                end
            end
            cur = best and best.num or 0
        end
        local target
        for _, c in list do
            if c.num > (cur or 0) and (not target or c.num < target.num) then
                target = c
            end
        end
        if not target then
            done(nil, nil)
            return
        end
        local p = target.part
        done(p.Position + V3(0, p.Size.Y / 2, 0), target.num == math.huge and "the finish" or ("checkpoint " .. target.num))
    end)
end

--// Run \\--
local Run = { active = false, steps = nil, i = 0, phase = nil, status = "Idle", touched = {}, startedAt = 0 }
local Controls
pcall(function()
    local pm = LocalPlayer:FindFirstChild("PlayerScripts") and LocalPlayer.PlayerScripts:FindFirstChild("PlayerModule")
    if pm then
        Controls = require(pm):GetControls()
    end
end)
local function controlsOff(off)
    if Controls then
        pcall(off and Controls.Disable or Controls.Enable, Controls)
    end
end

-- Remaining time from step i on: the planned time, scaled by how the moves so far actually went.
local function remaining(i)
    local t, done = 0, 0
    for k = 1, #(Run.steps or {}) do
        if k < i then
            done += Run.steps[k].edge.cost
        else
            t += Run.steps[k].edge.cost
        end
    end
    local moving = (os.clock() - (Run.loadAt or os.clock())) - (Run.waited or 0)
    local ratio = done > 0.8 and math.clamp(moving / done, 0.5, 1.5) or 0.9
    return t * ratio
end
local function restSpot(step)
    return step.from and not step.from.glitch and step.from.area >= 12 and step.edge.kind ~= "wallhop"
end

function Run.stop(why)
    Run.token = (Run.token or 0) + 1
    if Run.active then
        Run.active = false
        local _, _, hum = char()
        if hum then
            hum:Move(Vector3.zero, false)
            hum.AutoRotate = true
        end
        controlsOff(false)
    end
    Run.status = why or "Stopped"
end
Cleanups[#Cleanups + 1] = function()
    Run.stop("Unloaded")
end

function Run.replan(why)
    local _, root = char()
    if not root or not Dest.pos then
        return
    end
    Run.steps, Run.phase = nil, "planning"
    Run.status = why .. ", planning again"
    Planner.start(root.Position - V3(0, Run.rootOff or 3, 0), Dest.pos, function(steps, err, info)
        if not Run.active then
            return
        end
        if not steps then
            Run.stop(err or "No way found")
            return
        end
        Run.load(steps, info)
    end)
end

function Run.load(steps, info)
    Run.steps, Run.i, Run.info = steps, 1, info
    Run.rootOff = info.body.rootOff
    Run.body = info.body
    Run.phase = "begin"
    Run.loadAt, Run.waited = os.clock(), 0
    Run.stepStart = os.clock()
    Run.progressAt, Run.progressD = os.clock(), math.huge
end

function Run.begin(preview)
    if Planner.busy then
        notify("Still planning", 2)
        return
    end
    if not Dest.pos then
        notify("Pick a destination first", 3)
        return
    end
    local _, root, hum = char()
    if not root then
        return
    end
    if hum.FloorMaterial == Enum.Material.Air then
        notify("Stand on something first", 3)
        return
    end
    Run.preview = nil
    Run.status = "Planning..."
    local token = Run.token
    local body = Body.measure()
    Planner.start(root.Position - V3(0, body and body.rootOff or 3, 0), Dest.pos, function(steps, err, info)
        if token ~= Run.token then
            return
        end
        if not steps then
            Run.status = err or "No way found"
            notify(Run.status, 4)
            return
        end
        Run.preview = steps
        local glitches = {}
        for _, st in steps do
            if st.edge.glitch then
                glitches[st.edge.kind == "wallhop" and "wall hops" or "ledge walking"] = true
            end
        end
        local gl = {}
        for k in glitches do
            gl[#gl + 1] = k
        end
        Run.planText = ("Fastest: %.1f s, %d moves%s%s | %d spots, %d hazards"):format(info.total, #steps,
            #gl > 0 and (" using " .. table.concat(gl, ", ")) or "",
            info.glitchT and info.plainT and info.usedGlitch and (" (%.1f s without)"):format(info.plainT) or "",
            info.nodes, info.hazards)
        if info.movedOn then
            Run.planText ..= " | a platform on the way moves"
        end
        if Settings.TargetTime > 0 and info.total > Settings.TargetTime + 0.05 then
            Run.planText ..= ("\nCan't make %.1f s%s"):format(Settings.TargetTime, Settings.Glitches and "" or ", try glitches")
        end
        if preview then
            Run.status = "Preview ready"
            return
        end
        Run.active = true
        Run.startedAt = os.clock()
        Run.deaths = 0
        controlsOff(true)
        Run.load(steps, info)
        Run.status = "Running"
    end)
end

-- Steering
local function moveTo(hum, root, target, scale)
    local d = flat(target - root.Position)
    if d.Magnitude < 0.05 then
        hum:Move(Vector3.zero, false)
        return 0
    end
    hum:Move(d.Unit * math.clamp(scale or 1, 0.05, 1), false)
    return d.Magnitude
end
local function grounded(hum)
    return hum.FloorMaterial ~= Enum.Material.Air
end
local function feet(root)
    return root.Position - V3(0, Run.rootOff or 3, 0)
end

function Run.fail(step, why)
    Planner.bad[Planner.edgeKey(step.from.p, step.to.p)] = true
    Run.replan(why)
end

function Run.step(dt)
    if not Run.active then
        return
    end
    local c, root, hum = char()
    if not c then
        return
    end
    if not Run.steps then
        hum:Move(Vector3.zero, false)
        return
    end
    local B = Run.body
    local now = os.clock()
    local st = Run.steps[Run.i]
    if not st then
        local took = now - Run.startedAt
        hum:Move(Vector3.zero, false)
        if Settings.Chain then
            Run.status = ("Reached %s in %.1f s, finding the next one"):format(Dest.label, took)
            Run.steps = nil
            Checkpoints.next(function(pos, label)
                if pos and Run.active then
                    Dest.set(pos, label)
                    Run.startedAt = os.clock()
                    Run.replan("Next checkpoint")
                else
                    Run.stop("No more checkpoints")
                end
            end)
            return
        end
        Run.stop(("Arrived in %.2f s%s"):format(took, Settings.TargetTime > 0 and (" (wanted %.2f)"):format(Settings.TargetTime) or ""))
        notify(Run.status, 5)
        return
    end
    local e = st.edge
    local f = feet(root)

    -- fell well below this move: it failed
    local lowY = math.min(st.from.p.Y, st.to.p.Y)
    if f.Y < lowY - 10 then
        Run.fail(st, "Fell")
        return
    end

    if Run.phase == "begin" then
        Run.phase, Run.stepStart, Run.waitUntil = "approach", now, nil
        Run.progressAt, Run.progressD = now, math.huge
        Run.walkScale = 1
        -- pacing toward the wanted time
        if Settings.TargetTime > 0 then
            local slack = Settings.TargetTime - (now - Run.startedAt) - remaining(Run.i)
            if slack > 0.03 then
                local rests, isRest = 0, restSpot
                for k = Run.i, #Run.steps do
                    if restSpot(Run.steps[k]) then
                        rests += 1
                    end
                end
                if rests == 0 then
                    -- no wide platform left: wait before any walk instead
                    isRest = function(step)
                        return step.edge.kind == "walk" and not step.edge.glitch
                    end
                    for k = Run.i, #Run.steps do
                        if isRest(Run.steps[k]) then
                            rests += 1
                        end
                    end
                end
                local walkShare = Settings.Pace == "Walk slower" and 1 or (Settings.Pace == "Both" and 0.5 or 0)
                local walkLeft = 0
                for k = Run.i, #Run.steps do
                    if Run.steps[k].edge.kind == "walk" then
                        walkLeft += Run.steps[k].edge.cost
                    end
                end
                -- walking can only slow to 30%; whatever it can't absorb is waited out instead
                local walkExtra = math.min(slack * walkShare, walkLeft * (1 / 0.3 - 1))
                local waitExtra = slack - walkExtra
                if e.kind == "walk" and walkExtra > 0 and walkLeft > 0 then
                    Run.walkScale = math.clamp(walkLeft / (walkLeft + walkExtra), 0.3, 1)
                end
                if isRest(st) and waitExtra > 0.03 and grounded(hum) then
                    Run.waitUntil = now + waitExtra / math.max(rests, 1)
                    Run.waited += waitExtra / math.max(rests, 1)
                end
            end
        end
    end

    if Run.waitUntil and now < Run.waitUntil then
        hum:Move(Vector3.zero, false)
        Run.status = ("Waiting %.1f s to make the time"):format(Run.waitUntil - now)
        Run.progressAt = now
        return
    end

    local function advance()
        Run.i += 1
        Run.phase = "begin"
    end
    local function stuck(dist)
        if dist < Run.progressD - 0.4 then
            Run.progressD, Run.progressAt = dist, now
        elseif now - Run.progressAt > 2 then
            Run.fail(st, "Stuck")
            return true
        end
        return false
    end

    Run.status = ("Move %d/%d: %s  (%.1f s in)"):format(Run.i, #Run.steps, e.kind, now - Run.startedAt)
    if e.kind == "walk" then
        local d = moveTo(hum, root, st.to.p, Run.walkScale)
        if d < 0.6 then
            advance()
        else
            stuck(d)
        end
    elseif e.kind == "jump" or e.kind == "drop" then
        if Run.phase == "approach" then
            local d = moveTo(hum, root, st.from.p, 1)
            if d < 0.9 and grounded(hum) then
                Run.phase, Run.airStart, Run.leftGround = "air", now, false
                if e.jump then
                    hum.Jump = true
                end
            elseif d >= 0.9 then
                stuck(d)
            end
        else
            local tau = now - Run.airStart
            local look = 0.08
            local delta = flat(st.to.p) - flat(st.from.p)
            local d = delta.Magnitude
            local s = B.s
            local function progress(t)
                if d < 0.01 then
                    return 1
                end
                if e.profile == "uniform" then
                    return math.min(1, t / e.t)
                elseif e.profile == "early" then
                    return math.min(1, t * s / d)
                end
                return math.clamp(1 - (e.t - t) * s / d, 0, 1)
            end
            local want = flat(st.from.p) + delta * progress(tau + look)
            local vel = (want - flat(root.Position)) / look
            if vel.Magnitude > 0.05 then
                hum:Move(vel.Unit * math.clamp(vel.Magnitude / s, 0, 1), false)
            else
                hum:Move(Vector3.zero, false)
            end
            if not grounded(hum) then
                Run.leftGround = true
            end
            if Run.leftGround and grounded(hum) and tau > 0.1 then
                local off = (flat(root.Position) - flat(st.to.p)).Magnitude
                if off < 2.5 and math.abs(f.Y - st.to.p.Y) < 1.6 then
                    advance()
                else
                    Run.fail(st, ("Landed %.1f studs off"):format(off))
                end
            elseif not Run.leftGround and tau > 0.6 then
                Run.fail(st, "Didn't leave the ground")
            end
        end
    elseif e.kind == "truss" then
        if Run.phase == "approach" then
            local d = moveTo(hum, root, st.from.p, 1)
            if d < 0.8 then
                Run.phase, Run.climbStart = "climb", now
            else
                stuck(d)
            end
        else
            if f.Y < e.topY - 0.5 then
                hum:Move(flat(e.face).Unit, false)
                if now - Run.climbStart > 1 and root.AssemblyLinearVelocity.Y < 0.5 and hum:GetState() ~= Enum.HumanoidStateType.Climbing then
                    Run.fail(st, "Couldn't climb")
                end
            else
                local d = moveTo(hum, root, st.to.p, 1)
                if hum:GetState() == Enum.HumanoidStateType.Climbing and now - Run.climbStart > 0.3 then
                    hum.Jump = true
                end
                if d < 0.9 and grounded(hum) then
                    advance()
                end
            end
        end
    elseif e.kind == "wallhop" then
        if Run.phase == "approach" then
            local d = moveTo(hum, root, e.col, 1)
            if d < 0.5 and grounded(hum) then
                Run.phase, Run.hops, Run.flick = "climb", 0, nil
                hum.AutoRotate = false
                root.CFrame = CFrame.lookAt(root.Position, root.Position - e.n)
                hum.Jump = true
            elseif d >= 0.5 then
                stuck(d)
            end
        else
            hum.Jump = true
            if f.Y >= e.topY + 0.3 then
                if Run.flick then
                    root.CFrame = Run.flick.restore
                    Run.flick = nil
                end
                hum.AutoRotate = true
                local d = moveTo(hum, root, st.to.p, 1)
                if d < 0.9 and grounded(hum) then
                    advance()
                end
            else
                hum:Move(-e.n * 0.35, false)
                local vy = root.AssemblyLinearVelocity.Y
                if Run.flick then
                    Run.flick.frames -= 1
                    if Run.flick.frames <= 0 then
                        root.CFrame = CFrame.new(root.Position) * (Run.flick.restore - Run.flick.restore.Position)
                        Run.flick = nil
                    end
                elseif vy <= 1 and not grounded(hum) then
                    -- flick: turn 45 degrees so a corner touches the wall, the humanoid counts it as ground and
                    -- the held jump goes off again
                    Run.hops += 1
                    local restore = root.CFrame
                    Run.flick = { frames = 2, restore = restore }
                    root.CFrame = restore * CFrame.fromEulerAnglesYXZ(0, math.rad(45) * (Run.hops % 2 == 0 and 1 or -1), 0)
                end
                if Run.hops > e.hops + 3 or (grounded(hum) and Run.hops > 0 and f.Y < st.from.p.Y + 0.5) then
                    hum.AutoRotate = true
                    Run.fail(st, "Wall hop didn't catch")
                end
            end
        end
    end
end

-- Watch what you touch, so a death can be put on the part that did it.
local function watchTouches(c)
    for _, p in c:GetDescendants() do
        if p:IsA("BasePart") then
            connect(p.Touched, function(other)
                if other:IsDescendantOf(c) then
                    return
                end
                local now = os.clock()
                local rec = Run.touched[other]
                if not rec or now - rec.last > 0.5 then
                    rec = { first = now, last = now }
                    Run.touched[other] = rec
                else
                    rec.last = now
                end
            end)
        end
    end
    local hum = c:FindFirstChildOfClass("Humanoid")
    if hum then
        connect(hum.Died, function()
            if not alive() then
                return
            end
            local now = os.clock()
            local blamed = {}
            if Settings.LearnDeaths then
                -- a kill part kills on first contact: blame what you started touching just before dying, never
                -- checkpoints or spawns
                for part, rec in Run.touched do
                    if now - rec.first < 0.5 and Safety.of(part) ~= "hazard" and not hasWord(part.Name:lower(), GOOD)
                        and not part:IsA("SpawnLocation") then
                        Learned[part] = true
                        Safety.cache[part] = nil
                        blamed[#blamed + 1] = part.Name
                    end
                end
            end
            Run.touched = {}
            if #blamed > 0 then
                notify("Died. Now avoiding: " .. table.concat(blamed, ", "), 4)
            end
            if Run.active then
                Run.deaths = (Run.deaths or 0) + 1
                if Settings.RetryOnDeath and Run.deaths <= 5 then
                    Run.steps = nil
                    Run.status = "Died, waiting to respawn"
                    Run.waitRespawn = true
                else
                    Run.stop("Died")
                end
            end
        end)
    end
end
if LocalPlayer.Character then
    watchTouches(LocalPlayer.Character)
end
connect(LocalPlayer.CharacterAdded, function(c)
    if not alive() then
        return
    end
    c:WaitForChild("HumanoidRootPart", 10)
    watchTouches(c)
    if Run.active and Run.waitRespawn then
        Run.waitRespawn = false
        task.wait(1)
        if Run.active then
            controlsOff(true)
            Run.replan("Respawned")
        end
    end
end)
connect(UserInputService.InputBegan, function(input, processed)
    if Run.active and Settings.TakeOver and not processed then
        local k = input.KeyCode
        if k == Enum.KeyCode.W or k == Enum.KeyCode.A or k == Enum.KeyCode.S or k == Enum.KeyCode.D or k == Enum.KeyCode.Space then
            Run.stop("You took over")
        end
    end
end)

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
            o.Filled, o.NumSides, o.Thickness = false, 24, 2
        elseif class == "Line" then
            o.Thickness = 2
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
local KIND_COLOR = {
    walk = Color3.fromRGB(120, 220, 255), jump = Color3.fromRGB(255, 220, 90), drop = Color3.fromRGB(255, 160, 80),
    truss = Color3.fromRGB(160, 255, 140), wallhop = Color3.fromRGB(255, 90, 200),
}
function Draw.frame()
    for _, p in Pools do
        p.used = 0
    end
    local cam = Workspace.CurrentCamera
    local function screen(p)
        local s, on = cam:WorldToViewportPoint(p)
        return Vector2.new(s.X, s.Y), on and s.Z > 0
    end
    local steps = Run.active and Run.steps or Run.preview
    if Settings.ShowPath and steps then
        local from = Run.active and Run.i or 1
        for k = from, #steps do
            local st = steps[k]
            local a, onA = screen(st.from.p + V3(0, 0.3, 0))
            local b, onB = screen(st.to.p + V3(0, 0.3, 0))
            if onA and onB then
                local l = take("Line")
                if l then
                    l.From, l.To, l.Color = a, b, st.edge.glitch and KIND_COLOR.wallhop or (KIND_COLOR[st.edge.kind] or KIND_COLOR.walk)
                end
            end
        end
    end
    if Dest.pos then
        local p, on = screen(Dest.pos)
        if on then
            local cc = take("Circle")
            if cc then
                cc.Position, cc.Radius, cc.Color = p, 10, Color3.fromRGB(90, 255, 120)
            end
            local t = take("Text")
            if t then
                t.Position, t.Text, t.Color = p - Vector2.new(0, 22), "Destination", Color3.fromRGB(90, 255, 120)
            end
        end
    end
    if Settings.ShowHazards then
        local _, root = char()
        local here = root and root.Position or cam.CFrame.Position
        local shown = 0
        for _, h in Hazards.list do
            if shown >= 40 then
                break
            end
            if (h.cf.Position - here).Magnitude < 120 then
                local p, on = screen(h.cf.Position)
                if on then
                    local t = take("Text")
                    if t then
                        t.Position, t.Text, t.Color = p, "X " .. h.part.Name, Color3.fromRGB(255, 70, 60)
                        shown += 1
                    end
                end
            end
        end
    end
    for _, p in Pools do
        for i = p.used + 1, #p.list do
            p.list[i].Visible = false
        end
    end
end

--// Frame \\--
local Frame = { err = nil }
pcall(function()
    RunService:BindToRenderStep("ObbyRunnerDrive", Enum.RenderPriority.Character.Value + 1, function(dt)
        if not alive() then
            return
        end
        local ok, err = pcall(Run.step, dt)
        if not ok then
            Frame.err = "run: " .. tostring(err)
        end
    end)
end)
Cleanups[#Cleanups + 1] = function()
    pcall(RunService.UnbindFromRenderStep, RunService, "ObbyRunnerDrive")
end
connect(RunService.Heartbeat, function()
    if not alive() then
        return
    end
    Planner.tick()
    local ok, err = pcall(Draw.frame)
    if not ok then
        Frame.err = "draw: " .. tostring(err)
    end
end)

--// Menu \\--
local Window = Library:CreateWindow({
    Title = "OBBY RUNNER",
    Footer = "dookie hub · Ui3",
    Icon = "flag",
    Size = IsTouch and UDim2.fromOffset(520, 340) or UDim2.fromOffset(620, 480),
    ConfigFolder = "Ui3/ObbyRunner",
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
            task.wait(0.25)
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
    local Tab = Window:AddTab("Run", "flag", "Where to go and go")
    local D = Tab:AddLeftGroupbox("Where to go", "map-pin")
    button(D, "Where I'm looking", Dest.looking, "The spot in the middle of your screen")
    button(D, "Click a spot", function()
        Dest.picking = true
        notify("Click or tap where to go", 3)
    end)
    button(D, "Next checkpoint", function()
        Checkpoints.next(function(pos, label)
            if pos then
                Dest.set(pos, label)
            else
                notify("No next checkpoint found", 3)
            end
        end)
    end, "Finds numbered checkpoint/stage parts (and finish/win parts) and picks the next one")
    button(D, "Clear", function()
        Dest.pos, Dest.label, Run.preview = nil, "none", nil
    end)
    status(D, function()
        return "Destination: " .. Dest.label .. (Dest.picking and " (click a spot...)" or "")
    end)
    local G = Tab:AddRightGroupbox("Go", "play")
    button(G, "Start", function()
        Run.begin(false)
    end)
    button(G, "Stop", function()
        Run.stop("Stopped")
    end)
    button(G, "Preview path", function()
        Run.begin(true)
    end, "Plans and draws the path without moving")
    slider(G, "TargetTime", "Wanted time", 0, 600, 1, " s", "How long it should take. 0 = as fast as it can")
    dropdown(G, "Pace", "Slow down by", { "Wait on safe spots", "Walk slower", "Both" })
    toggle(G, "Chain", "Keep going to the next checkpoint")
    toggle(G, "TakeOver", "Stop when I press a move key")
    status(G, function()
        local s = Planner.busy and Planner.status or Run.status
        return s .. (Run.planText and ("\n" .. Run.planText) or "") .. (Frame.err and ("\nError: " .. Frame.err:sub(1, 100)) or "")
    end)
end

do
    local Tab = Window:AddTab("Safety", "shield", "What's safe to touch")
    local S = Tab:AddLeftGroupbox("Margins", "shield")
    slider(S, "Safety", "Safety", 0, 100, 0, "%", "Higher keeps further from edges and hazards and makes shorter jumps")
    toggle(S, "StrictTouch", "Treat unknown touch parts as hazards", "Any part with a touch script that isn't a checkpoint")
    toggle(S, "AvoidMoving", "Avoid moving parts")
    toggle(S, "ShowHazards", "Show hazards")
    toggle(S, "ShowPath", "Show the path")
    local L = Tab:AddRightGroupbox("Deaths", "skull")
    toggle(L, "LearnDeaths", "Learn from deaths", "The part you touched right before dying is avoided from then on")
    toggle(L, "RetryOnDeath", "Try again after dying")
    button(L, "Forget what it learned", function()
        for k in Learned do
            Learned[k] = nil
        end
        for k in Planner.bad do
            Planner.bad[k] = nil
        end
        Safety.cache = {}
        notify("Forgotten", 2)
    end)
    status(L, function()
        local n = 0
        for _ in Learned do
            n += 1
        end
        local b = 0
        for _ in Planner.bad do
            b += 1
        end
        return ("%d parts learned as deadly, %d moves that failed"):format(n, b)
    end)
end

do
    local Tab = Window:AddTab("Glitches", "zap", "Faster ways, found by simulating")
    local G = Tab:AddLeftGroupbox("Glitches", "zap")
    toggle(G, "Glitches", "Use glitches", "Also plans with glitches and uses them when that's faster or needed for your time")
    toggle(G, "WallHops", "Wall hops", "Climbs walls by jumping again at the top of each jump")
    slider(G, "MaxHops", "Most hops in a row", 1, 15, 0, "")
    toggle(G, "Ledges", "Ledge walking", "Stands half off edges to get around walls")
    slider(G, "LedgeOver", "How far off the edge", 0.2, 1.2, 1, " studs")
    status(G, function()
        local info = Run.info
        if not info then
            return "Plan something to see what glitches save"
        end
        return ("Without glitches: %s\nWith glitches: %s"):format(info.plainT and ("%.2f s"):format(info.plainT) or "no way",
            info.glitchT and ("%.2f s"):format(info.glitchT) or (Settings.Glitches and "no way" or "off"))
    end)
end

do
    local Tab = Window:AddTab("Search", "search", "How far and how fine")
    local S = Tab:AddLeftGroupbox("Search", "search")
    slider(S, "SearchRadius", "Search width", 40, 800, 0, " studs", "How far to the sides of the way it looks")
    slider(S, "SearchHeight", "Search height", 20, 500, 0, " studs")
    slider(S, "NodeSpacing", "Spot spacing", 1.5, 8, 1, " studs", "Smaller is more precise but slower to plan")
    slider(S, "MaxDrop", "Longest drop", 5, 200, 0, " studs")
    slider(S, "Budget", "Planning per frame", 1, 12, 0, " ms", "Higher plans faster but can lower your FPS while planning")
    slider(S, "MaxNodes", "Most spots", 500, 20000, 0, "")
    local I = Tab:AddRightGroupbox("Your character", "user")
    status(I, function()
        local B = Body.measure()
        if not B then
            return "No character"
        end
        return ("Walk %.1f studs/s, jump %.1f up (%.1f studs/s), gravity %.0f\nGap it can clear on flat: %.1f studs"):format(
            B.s, B.peak, B.v, B.g, B.s * 2 * B.v / B.g)
    end)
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
Genv.__ObbyUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Ready. Pick where to go, then Start.", 4)
