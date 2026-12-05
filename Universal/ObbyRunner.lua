--// Obby Runner ---------------------------------------------------------------------------------
-- Runs your character through an obby to a spot you pick, on its own. It runs on its own, outside the hub:
--
--   loadstring(game:HttpGet('https://raw.githubusercontent.com/iamdookie1/Rblx2/main/Universal/ObbyRunner.lua'))()
--
-- How it works:
--   1. Measure   your walk speed, jump, gravity, hip height and size. A copy of your avatar jumps and runs once
--                to check them on the game's real physics.
--   2. Watch     the parts around you: anything that moves, turns or blinks is tracked and its loop timed, so
--                moving platforms can be ridden and moving hazards dodged. Conveyors are read from the part's
--                velocity.
--   3. Scan      the parts on the way and sort them: standable, hazard (kill/lava names, red neon touch parts,
--                parts that killed you before), moving, or just in the way.
--   4. Simulate  a model of a Roblox character: walking with acceleration, steering in the air, sliding along
--                walls, stepping up, the floor sensor (five rays under the turned body), catching ledges, truss
--                climbing, being carried by conveyors and platforms. Glitches come out of the same rules: turning
--                the body into a wall in mid-air counts as floor for a frame (wall hops), standing on one corner
--                (ledge walking), catching tops with the legs.
--   5. Search    for the fastest way with its own search (A*, where every move is simulated only when it could
--                still beat the best so far). Each jump is tried straight with three ways of steering, then
--                curving around whatever was in the way (around the end of a wall, past a hazard), plus walk-offs,
--                wall hops, truss climbs and rides on moving platforms timed to their loop.
--   6. Copies    of your avatar (local only, invisible, they can't touch anything) try every risky move on the
--                real physics before you do; moves that fail are dropped and it plans again. With exploring on,
--                they also try lots of free runs, jumps and turns from where you are, and any landing that gets
--                closer becomes a move the search can use, even ones the model can't explain (launch pads etc).
--   7. Pace      to the time you asked for, then drive your humanoid with the same move programs the model and
--                the copies used. If it lands somewhere else, gets stuck, or dies, it learns and plans again.
--
-- Everything here is LOCAL PLAYER ONLY.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer
local V3 = Vector3.new
local ZERO = Vector3.zero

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
-- kept across reloads of the script
Genv.__ObbyLearned = Genv.__ObbyLearned or setmetatable({}, { __mode = "k" })
local Learned = Genv.__ObbyLearned
Genv.__ObbyCalib = Genv.__ObbyCalib or {}
local Calib = Genv.__ObbyCalib
Genv.__ObbyGhostEdges = Genv.__ObbyGhostEdges or {}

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
    ShowHazards = false,
    ShowPath = true,
    -- moving parts
    Movers = true,           -- ride moving platforms (off: keep away from anything that moves)
    WatchRadius = 200,
    -- glitches
    Glitches = false,
    FlickHops = true,
    MaxHops = 8,
    Ledges = true,
    LedgeOver = 0.7,
    -- copies of your avatar
    Ghosts = true,
    GhostVerify = true,
    GhostExplore = true,
    GhostRounds = 2,
    MaxGhosts = 10,
    ShowGhosts = false,
    -- search
    SearchRadius = 160,
    SearchHeight = 120,
    NodeSpacing = 3,
    MaxDrop = 40,
    Budget = 4,              -- ms of planning per frame
    MaxNodes = 6000,
    Thorough = 2,            -- 1..3: how many curved jumps to try around what's in the way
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
local function unitOr(v, fallback)
    local m = v.Magnitude
    if m < 1e-6 then
        return fallback or ZERO
    end
    return v / m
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
local GhostFolder
-- What queries should never hit: characters, the camera, and the copies.
local function ignoreList()
    local list = { Workspace.CurrentCamera }
    for _, p in Players:GetPlayers() do
        if p.Character then
            list[#list + 1] = p.Character
        end
    end
    if GhostFolder and GhostFolder.Parent then
        list[#list + 1] = GhostFolder
    end
    return list
end
local function solidParams(extra)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local list = ignoreList()
    for _, x in extra or {} do
        list[#list + 1] = x
    end
    params.FilterDescendantsInstances = list
    pcall(function()
        params.RespectCanCollide = true
    end)
    return params
end

-- Margins from the Safety slider.
local function margins()
    local k = math.clamp(Settings.Safety, 0, 100) / 100
    return {
        edge = 0.35 + 0.9 * k,       -- studs kept from a platform's edge
        jump = 0.04 + 0.16 * k,      -- share of the jump's reach kept spare
        peak = 0.25 + 0.6 * k,       -- studs kept below the top of the jump
        hazard = 0.4 + 1.6 * k,      -- studs kept from hazards
    }
end

-- yaw: the turn of a character that faces direction d (Roblox's own convention)
local function yawOf(d)
    return math.atan2(-d.X, -d.Z)
end
local function yawLook(y)
    return V3(-math.sin(y), 0, -math.cos(y))
end
local function yawRight(y)
    return V3(math.cos(y), 0, -math.sin(y))
end
local function angDiff(a, b)
    local d = (a - b) % (2 * math.pi)
    if d > math.pi then
        d = 2 * math.pi - d
    end
    return d
end

--// Body \\--
-- Your character as the model sees it.
local Body = {}
function Body.key(hum, g)
    return ("%.2f|%s|%.2f|%.2f|%.1f|%.2f"):format(hum.WalkSpeed, tostring(hum.UseJumpPower), hum.JumpPower or 0,
        hum.JumpHeight or 0, g, hum.HipHeight or 0)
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
    local hx = math.clamp(root.Size.X / 2, 0.4, 1.5)
    local hz = math.clamp(root.Size.Z / 2, 0.25, 1.5)
    local B = {
        s = math.max(hum.WalkSpeed, 1), v = v, g = g, rootOff = rootOff, H = H, hx = hx, hz = hz, r = math.max(hx, hz),
        colBot = math.clamp(rootOff - root.Size.Y / 2, 0.3, rootOff), accel = 200, snap = 0.6, key = Body.key(hum, g),
    }
    -- what a copy measured on the real physics
    local cal = Calib[B.key]
    if cal then
        B.v = cal.v or B.v
        B.accel = cal.accel or B.accel
        B.calibrated = true
    end
    B.peak = B.v * B.v / (2 * g)
    B.climb = B.s * 0.7
    return B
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
    if not part then
        return "safe"
    end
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
function Hazards.add(part, cf, half)
    cf, half = cf or part.CFrame, half or part.Size / 2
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

--// Frames \\--
-- A part's pose as plain vectors (cheaper than CFrame math in the hot loops). Local Z points back, like Roblox.
local function frameOf(cf)
    return { P = cf.Position, R = cf.RightVector, U = cf.UpVector, L = cf.LookVector }
end
local function toLocal(F, p)
    local d = p - F.P
    return V3(d:Dot(F.R), d:Dot(F.U), -d:Dot(F.L))
end
local function dirLocal(F, d)
    return V3(d:Dot(F.R), d:Dot(F.U), -d:Dot(F.L))
end
local function toWorld(F, l)
    return F.P + F.R * l.X + F.U * l.Y - F.L * l.Z
end
local function dirWorld(F, l)
    return F.R * l.X + F.U * l.Y - F.L * l.Z
end
-- Half sizes of the world box around a box with half sizes e posed by F.
local function worldHalf(F, e)
    local R, U, L = F.R, F.U, F.L
    return V3(math.abs(R.X) * e.X + math.abs(U.X) * e.Y + math.abs(L.X) * e.Z,
        math.abs(R.Y) * e.X + math.abs(U.Y) * e.Y + math.abs(L.Y) * e.Z,
        math.abs(R.Z) * e.X + math.abs(U.Z) * e.Y + math.abs(L.Z) * e.Z)
end
-- A ray (o + d*t, t from 0 to 1) against a box centered on 0 with half sizes e, all in the box's space.
-- Returns t and the normal of the face it goes in through. Like the engine, a ray that starts inside misses.
local function slab(o, d, e)
    local tmin, tmax = 0, 1
    local nx, ny, nz = 0, 0, 0
    local entered = false
    if d.X == 0 then
        if o.X < -e.X or o.X > e.X then
            return nil
        end
    else
        local t1, t2, sg = (-e.X - o.X) / d.X, (e.X - o.X) / d.X, -1
        if t1 > t2 then
            t1, t2, sg = t2, t1, 1
        end
        if t1 > tmin then
            tmin, nx, ny, nz, entered = t1, sg, 0, 0, true
        end
        if t2 < tmax then
            tmax = t2
        end
        if tmin > tmax then
            return nil
        end
    end
    if d.Y == 0 then
        if o.Y < -e.Y or o.Y > e.Y then
            return nil
        end
    else
        local t1, t2, sg = (-e.Y - o.Y) / d.Y, (e.Y - o.Y) / d.Y, -1
        if t1 > t2 then
            t1, t2, sg = t2, t1, 1
        end
        if t1 > tmin then
            tmin, nx, ny, nz, entered = t1, 0, sg, 0, true
        end
        if t2 < tmax then
            tmax = t2
        end
        if tmin > tmax then
            return nil
        end
    end
    if d.Z == 0 then
        if o.Z < -e.Z or o.Z > e.Z then
            return nil
        end
    else
        local t1, t2, sg = (-e.Z - o.Z) / d.Z, (e.Z - o.Z) / d.Z, -1
        if t1 > t2 then
            t1, t2, sg = t2, t1, 1
        end
        if t1 > tmin then
            tmin, nx, ny, nz, entered = t1, 0, 0, sg, true
        end
        if t2 < tmax then
            tmax = t2
        end
        if tmin > tmax then
            return nil
        end
    end
    if not entered then
        return nil
    end
    return tmin, V3(nx, ny, nz)
end
-- Does the box lo..hi overlap the box around the segment o..o+d grown by pad?
local function segNearBox(o, d, pad, lo, hi)
    local e = o + d
    return math.min(o.X, e.X) - pad <= hi.X and math.max(o.X, e.X) + pad >= lo.X
        and math.min(o.Y, e.Y) - pad <= hi.Y and math.max(o.Y, e.Y) + pad >= lo.Y
        and math.min(o.Z, e.Z) - pad <= hi.Z and math.max(o.Z, e.Z) + pad >= lo.Z
end

--// Moving parts \\--
-- Watches the parts around you. Anything that moves, turns or turns its collision on and off is tracked: its pose
-- is sampled 30 times a second and the length of its loop is found by matching the motion against itself, so
-- where it will be at any later time can be looked up.
local Movers = { list = {}, byPart = {}, seen = setmetatable({}, { __mode = "k" }), co = nil, nextScan = 0, fitI = 0 }
local HIST_MAX = 450
function Movers.track(part, now)
    local m = Movers.byPart[part]
    if m then
        return m
    end
    m = { part = part, half = part.Size / 2, hist = {}, since = now, carries = false, maxSpeed = 0, lastFit = 0,
        solid = part.CanCollide, yMin = math.huge, yMax = -math.huge }
    Movers.byPart[part] = m
    Movers.list[#Movers.list + 1] = m
    return m
end
local function speedOf(part)
    local ok, sp = pcall(function()
        return part.AssemblyLinearVelocity.Magnitude
    end)
    return ok and sp or 0
end
function Movers.sample(now)
    for i = #Movers.list, 1, -1 do
        local m = Movers.list[i]
        local part = m.part
        if not part.Parent then
            Movers.byPart[part] = nil
            table.remove(Movers.list, i)
        else
            local h = m.hist
            local last = h[#h]
            if not last or now - last.t >= 1 / 31 then
                local F = frameOf(part.CFrame)
                local cc = part.CanCollide
                if last and now > last.t then
                    local sp = (F.P - last.F.P).Magnitude / (now - last.t)
                    if sp > m.maxSpeed and sp < 400 then
                        m.maxSpeed = sp
                    end
                end
                h[#h + 1] = { t = now, F = F, cc = cc }
                if #h > HIST_MAX then
                    table.remove(h, 1)
                end
                if cc then
                    m.solid = true
                end
                if not part.Anchored or speedOf(part) > 0.05 then
                    m.carries = true
                end
                local wh = worldHalf(F, m.half)
                local lo, hi = F.P - wh, F.P + wh
                m.lo = m.lo and V3(math.min(m.lo.X, lo.X), math.min(m.lo.Y, lo.Y), math.min(m.lo.Z, lo.Z)) or lo
                m.hi = m.hi and V3(math.max(m.hi.X, hi.X), math.max(m.hi.Y, hi.Y), math.max(m.hi.Z, hi.Z)) or hi
            end
        end
    end
    -- fit one loop per frame
    local n = #Movers.list
    if n > 0 then
        Movers.fitI = Movers.fitI % n + 1
        local m = Movers.list[Movers.fitI]
        if now - m.lastFit > 1 then
            m.lastFit = now
            Movers.fit(m)
        end
    end
end
-- Length of the loop: the shortest shift in time after which the motion repeats.
function Movers.fit(m)
    local h = m.hist
    local n = #h
    if n < 15 or h[n].t - h[1].t < 1.2 then
        return
    end
    local step = 0.05
    local px, py, pz, lx, ly, lz, ux, uy, uz, cc = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
    local j, t = 1, h[1].t
    while t <= h[n].t do
        while j < n and h[j + 1].t <= t do
            j += 1
        end
        local F = h[j].F
        local k = #px + 1
        px[k], py[k], pz[k] = F.P.X, F.P.Y, F.P.Z
        lx[k], ly[k], lz[k] = F.L.X * 2, F.L.Y * 2, F.L.Z * 2
        ux[k], uy[k], uz[k] = F.U.X * 2, F.U.Y * 2, F.U.Z * 2
        cc[k] = h[j].cc and 2 or 0
        t += step
    end
    local N = #px
    local function d2(a, b)
        local x, y, z = px[a] - px[b], py[a] - py[b], pz[a] - pz[b]
        local s = x * x + y * y + z * z
        x, y, z = lx[a] - lx[b], ly[a] - ly[b], lz[a] - lz[b]
        s += x * x + y * y + z * z
        x, y, z = ux[a] - ux[b], uy[a] - uy[b], uz[a] - uz[b]
        s += x * x + y * y + z * z
        local c = cc[a] - cc[b]
        return s + c * c
    end
    local maxD = 0
    for k = 2, N do
        local d = d2(k, 1)
        if d > maxD then
            maxD = d
        end
    end
    local vMin, vMax2 = math.huge, -math.huge
    for k = 1, N do
        vMin, vMax2 = math.min(vMin, py[k]), math.max(vMax2, py[k])
    end
    m.yMin, m.yMax = vMin, vMax2
    local a, b = h[math.max(1, n - 5)], h[n]
    m.vel = b.t > a.t and (b.F.P - a.F.P) / (b.t - a.t) or ZERO
    if maxD < 1e-3 then
        m.still, m.period = true, nil
        return
    end
    m.still = false
    local kMax = math.floor(N / 1.1)
    local errs = {}
    local stride = N > 160 and 2 or 1
    for k = 6, kMax + 1 do
        local sum, cnt = 0, 0
        for i = k + 1, N, stride do
            sum += d2(i, i - k)
            cnt += 1
        end
        errs[k] = cnt > 0 and sum / cnt or math.huge
    end
    local thresh = maxD * 0.01 + 2e-3
    local k0
    for k = 7, kMax do
        local e = errs[k]
        if e < thresh and e <= errs[k - 1] and e <= (errs[k + 1] or math.huge) then
            k0 = k
            break
        end
    end
    if not k0 then
        m.period = nil
        return
    end
    -- refine over as many loops as were seen
    local P = k0 * step
    local loops = math.floor((N - 1) * step / P)
    if loops >= 2 then
        local best, bestE = loops * k0, math.huge
        for k = math.max(1, loops * k0 - 4), math.min(N - 2, loops * k0 + 4) do
            local sum, cnt = 0, 0
            for i = k + 1, N do
                sum += d2(i, i - k)
                cnt += 1
            end
            local e = cnt > 0 and sum / cnt or math.huge
            if e < bestE then
                best, bestE = k, e
            end
        end
        P = best * step / loops
    end
    m.period = P
end
-- Pose (and collision on/off) of a moving part at time t.
function Movers.at(m, t)
    local h = m.hist
    local n = #h
    if n == 0 then
        return frameOf(m.part.CFrame), m.part.CanCollide
    end
    local last = h[n]
    if t >= last.t then
        if m.period and last.t - h[1].t >= m.period then
            t -= math.ceil((t - last.t) / m.period) * m.period
        elseif m.vel and not m.still and t - last.t < 2 then
            local F = last.F
            return { P = F.P + m.vel * (t - last.t), R = F.R, U = F.U, L = F.L }, last.cc
        else
            return last.F, last.cc
        end
    end
    if t <= h[1].t then
        return h[1].F, h[1].cc
    end
    local lo, hi = 1, n
    while hi - lo > 1 do
        local mid = (lo + hi) // 2
        if h[mid].t <= t then
            lo = mid
        else
            hi = mid
        end
    end
    local a, b = h[lo], h[hi]
    local k = (t - a.t) / math.max(b.t - a.t, 1e-6)
    local near = k < 0.5 and a or b
    return { P = a.F.P:Lerp(b.F.P, k), R = near.F.R, U = near.F.U, L = near.F.L }, near.cc
end
function Movers.pointVel(m, p, t)
    local F1 = Movers.at(m, t)
    local F2 = Movers.at(m, t + 0.05)
    return (toWorld(F2, toLocal(F1, p)) - p) / 0.05
end
-- Can its future be told? (a loop was found, or it doesn't move and only blinks)
function Movers.known(m)
    return m.period ~= nil or m.still == true
end
-- Can you stay on it, riding (carried) or walking along (when it slides under you)?
function Movers.canStay(m, B)
    return m.carries or m.maxSpeed <= B.s * 0.85
end
function Movers.scan(center)
    local R = Settings.WatchRadius
    local params = OverlapParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = ignoreList()
    local TILE = 100
    local count = 0
    for x = -R, R - 1, TILE do
        for z = -R, R - 1, TILE do
            local ok, found = pcall(Workspace.GetPartBoundsInBox, Workspace,
                CFrame.new(center + V3(x + TILE / 2, 0, z + TILE / 2)), V3(TILE, 200, TILE), params)
            if ok then
                local now = os.clock()
                for _, p in found do
                    if not Movers.byPart[p] then
                        local cf = p.CFrame
                        local pos, look, cc = cf.Position, cf.LookVector, p.CanCollide
                        local snap = Movers.seen[p]
                        if snap then
                            if (pos - snap.pos).Magnitude > 0.02 or (look - snap.look).Magnitude > 0.005 or cc ~= snap.cc
                                or (not p.Anchored and speedOf(p) > 0.3) then
                                Movers.track(p, now)
                            end
                            snap.pos, snap.look, snap.cc = pos, look, cc
                        else
                            Movers.seen[p] = { pos = pos, look = look, cc = cc }
                        end
                    end
                    count += 1
                    if count % 150 == 0 and os.clock() - Movers.sliceStart > 0.0015 then
                        coroutine.yield()
                    end
                end
            end
        end
    end
end
function Movers.tick()
    local now = os.clock()
    Movers.sample(now)
    if not Settings.Movers then
        return
    end
    if not Movers.co then
        if now < Movers.nextScan then
            return
        end
        Movers.nextScan = now + 1.2
        local _, root = char()
        if not root then
            return
        end
        local center = root.Position
        Movers.co = coroutine.create(function()
            Movers.scan(center)
        end)
    end
    Movers.sliceStart = os.clock()
    local ok, err = coroutine.resume(Movers.co)
    if not ok then
        Movers.co = nil
        Movers.err = tostring(err)
    elseif coroutine.status(Movers.co) == "dead" then
        Movers.co = nil
    end
end

--// Physics model \\--
-- A Roblox character, stepped 30 times a second. ctx holds the body (B), query params, the moving parts nearby,
-- hazard padding and how low counts as falling out.
local Phys = { dt = 1 / 30 }

-- Ray through the static world and the moving parts at time t: position, normal, part, mover.
-- Unseen walls: places where a copy ran into something raycasts can't see (CanQuery off, invisible
-- barriers). Kept as thin boxes that the model collides with from then on.
local Unseen = { list = Genv.__ObbyUnseen or {} }
Genv.__ObbyUnseen = Unseen.list
Unseen.part = Instance.new("Part")
Unseen.part.Name = "Unseen wall"
Unseen.part.Anchored = true
function Unseen.add(p, dir, B, floorY)
    dir = V3(dir.X, 0, dir.Z)
    if dir.Magnitude < 1e-3 then
        return nil
    end
    dir = dir.Unit
    -- from the floor under the bump (it may have been mid-jump) to well above it
    local y0 = math.max(floorY or p.Y - 8, p.Y - 8) + 0.05
    local y1 = p.Y + B.H + 25
    local c = V3(p.X, (y0 + y1) / 2, p.Z) + dir * (B.r + 0.3)
    local hy = (y1 - y0) / 2
    for _, w in Unseen.list do
        -- same face hit again: grow it instead of stacking boxes
        local l = toLocal(w.F, c)
        if math.abs(l.Z) < 0.8 and math.abs(l.X) < w.half.X + B.r + 3 and math.abs(dirLocal(w.F, dir).Z) > 0.7 then
            local x0, x1 = math.min(-w.half.X, l.X - B.r - 0.5), math.max(w.half.X, l.X + B.r + 0.5)
            local wy0, wy1 = math.min(-w.half.Y, l.Y - hy), math.max(w.half.Y, l.Y + hy)
            w.F = { P = toWorld(w.F, V3((x0 + x1) / 2, (wy0 + wy1) / 2, 0)), R = w.F.R, U = w.F.U, L = w.F.L }
            w.half = V3((x1 - x0) / 2, (wy1 - wy0) / 2, w.half.Z)
            w.lo, w.hi = Unseen.bounds(w)
            return w
        end
    end
    local w = { F = frameOf(CFrame.lookAt(c, c + dir)), half = V3(B.r + 1.5, hy, 0.25) }
    w.lo, w.hi = Unseen.bounds(w)
    Unseen.list[#Unseen.list + 1] = w
    return w
end
function Unseen.bounds(w)
    local e = worldHalf(w.F, w.half)
    return w.F.P - e, w.F.P + e
end
function Phys.ray(ctx, o, d, t)
    local bt, bn, bp, bm
    local hit = Workspace:Raycast(o, d, ctx.solid)
    local len = d.Magnitude
    if hit then
        bt, bn, bp = (hit.Position - o).Magnitude / len, hit.Normal, hit.Instance
    end
    for _, m in ctx.movers do
        if m.solid and m.lo and segNearBox(o, d, 0.1, m.lo, m.hi) then
            local F, cc = Movers.at(m, t)
            if cc then
                local tt, nl = slab(toLocal(F, o), dirLocal(F, d), m.half)
                if tt and (not bt or tt < bt) then
                    bt, bn, bp, bm = tt, dirWorld(F, nl), m.part, m
                end
            end
        end
    end
    for _, w in ctx.walls or {} do
        if segNearBox(o, d, 0.1, w.lo, w.hi) then
            local tt, nl = slab(toLocal(w.F, o), dirLocal(w.F, d), w.half)
            if tt and (not bt or tt < bt) then
                bt, bn, bp, bm = tt, dirWorld(w.F, nl), Unseen.part, nil
            end
        end
    end
    if bt then
        return o + d * bt, bn, bp, bm
    end
    return nil
end
-- Sweep a box (center, half sizes) by d: share of d travelled, normal, part, mover.
function Phys.sweep(ctx, center, half, d, t)
    local len = d.Magnitude
    if len < 1e-5 then
        return nil
    end
    local bt, bn, bp, bm
    local ok, hit = pcall(Workspace.Blockcast, Workspace, CFrame.new(center), half * 2, d, ctx.solid)
    if ok and hit then
        bt, bn, bp = hit.Distance / len, hit.Normal, hit.Instance
    end
    local pad = math.max(half.X, half.Y, half.Z) + 0.1
    for _, m in ctx.movers do
        if m.solid and m.lo and segNearBox(center, d, pad, m.lo, m.hi) then
            local F, cc = Movers.at(m, t)
            if cc then
                local R, U, L = F.R, F.U, F.L
                local e = m.half + V3(math.abs(R.X) * half.X + math.abs(R.Y) * half.Y + math.abs(R.Z) * half.Z,
                    math.abs(U.X) * half.X + math.abs(U.Y) * half.Y + math.abs(U.Z) * half.Z,
                    math.abs(L.X) * half.X + math.abs(L.Y) * half.Y + math.abs(L.Z) * half.Z)
                local tt, nl = slab(toLocal(F, center), dirLocal(F, d), e)
                if tt and (not bt or tt < bt) then
                    bt, bn, bp, bm = tt, dirWorld(F, nl), m.part, m
                end
            end
        end
    end
    for _, w in ctx.walls or {} do
        if segNearBox(center, d, pad, w.lo, w.hi) then
            local F = w.F
            local R, U, L = F.R, F.U, F.L
            local e = w.half + V3(math.abs(R.X) * half.X + math.abs(R.Y) * half.Y + math.abs(R.Z) * half.Z,
                math.abs(U.X) * half.X + math.abs(U.Y) * half.Y + math.abs(U.Z) * half.Z,
                math.abs(L.X) * half.X + math.abs(L.Y) * half.Y + math.abs(L.Z) * half.Z)
            local tt, nl = slab(toLocal(F, center), dirLocal(F, d), e)
            if tt and (not bt or tt < bt) then
                bt, bn, bp, bm = tt, dirWorld(F, nl), Unseen.part, nil
            end
        end
    end
    return bt, bn, bp, bm
end
-- The floor sensor: five rays down under the (turned) body, the highest floor wins.
function Phys.floor(ctx, p, yaw, fromY, toY, t)
    local B = ctx.B
    local r, l = yawRight(yaw) * (B.hx * 0.9), yawLook(yaw) * (B.hz * 0.9)
    local d = V3(0, toY - fromY, 0)
    local by, bp, bm
    for k = 0, 4 do
        local q = (k == 0 and ZERO) or (k == 1 and r + l) or (k == 2 and r - l) or (k == 3 and l - r) or (-r - l)
        local hp, hn, hpart, hm = Phys.ray(ctx, V3(p.X + q.X, fromY, p.Z + q.Z), d, t)
        if hp and hn.Y > 0.6 and (not by or hp.Y > by) then
            by, bp, bm = hp.Y, hpart, hm
        end
    end
    return by, bp, bm
end
-- Turning in mid-air: does a corner of the turned body push into a wall? The humanoid takes that push as a floor
-- for a moment, which is what lets you jump again (a wall hop).
function Phys.cornerIn(ctx, p, yaw, t)
    local B = ctx.B
    local r, l = yawRight(yaw) * B.hx, yawLook(yaw) * B.hz
    for _, y in { B.colBot + 0.2, (B.colBot + B.H) / 2, B.H - 0.2 } do
        local c = p + V3(0, y, 0)
        for _, q in { r + l, r - l, l - r, -r - l } do
            local hp, hn = Phys.ray(ctx, c, q, t)
            if hp and math.abs(hn.Y) < 0.3 then
                return true
            end
        end
    end
    return false
end
-- How fast the floor under you carries you (conveyors, spinning parts, platforms).
function Phys.groundVel(ctx, st, t)
    if st.gm then
        if st.gm.carries then
            return Movers.pointVel(st.gm, st.p, t)
        end
        return ZERO
    end
    local part = st.gpart
    if not part then
        return ZERO
    end
    local c = ctx.carry[part]
    if c == nil then
        c = false
        local ok, lin, ang = pcall(function()
            return part.AssemblyLinearVelocity, part.AssemblyAngularVelocity
        end)
        if ok and lin and (lin.Magnitude > 0.05 or (ang and ang.Magnitude > 0.01)) then
            c = { lin = lin, ang = ang or ZERO, at = part.Position }
        end
        ctx.carry[part] = c
    end
    if not c then
        return ZERO
    end
    if c.ang.Magnitude > 0.01 then
        return c.lin + c.ang:Cross(st.p - c.at)
    end
    return c.lin
end
-- Is a body with its feet at p touching a hazard at time t? Returns the part.
function Phys.hazard(ctx, p, t)
    local B = ctx.B
    local h = Hazards.body(p, B.H, ctx.hpad, ctx.hypad)
    if h then
        return h.part
    end
    for _, m in ctx.movers do
        if (m.hazard or ctx.avoidMovers) and m.lo and p.X >= m.lo.X - ctx.hpad - 1 and p.X <= m.hi.X + ctx.hpad + 1
            and p.Z >= m.lo.Z - ctx.hpad - 1 and p.Z <= m.hi.Z + ctx.hpad + 1 and p.Y <= m.hi.Y + 1 and p.Y + B.H >= m.lo.Y - 1 then
            local F, cc = Movers.at(m, t)
            if cc or m.hazard then
                for _, dy in { 0.3, B.H * 0.5, B.H - 0.3 } do
                    local l = toLocal(F, p + V3(0, dy, 0))
                    if math.abs(l.X) <= m.half.X + ctx.hpad and math.abs(l.Y) <= m.half.Y + ctx.hypad and math.abs(l.Z) <= m.half.Z + ctx.hpad then
                        return m.part
                    end
                end
            end
        end
    end
    return nil
end
function Phys.new(p, yaw, t)
    return { p = p, v = ZERO, grounded = true, yaw = yaw or 0, t = t or 0, jumps = 0, flicks = 0, climbing = false }
end
function Phys.step(ctx, st, move, jump, yaw, dt)
    local B = ctx.B
    local t = st.t
    local prevYaw = st.yaw
    if yaw then
        st.yaw = yaw
    elseif move.Magnitude > 0.05 then
        st.yaw = yawOf(move)
    end
    local canJump = st.grounded or st.climbing
    if not canJump and jump and st.v.Y <= 1 and angDiff(st.yaw, prevYaw) > 0.35 and Phys.cornerIn(ctx, st.p, st.yaw, t) then
        canJump = true
        st.flicks += 1
    end
    -- the humanoid pushes toward the wanted walk velocity, plus the motion of the floor under it
    local gv = st.grounded and Phys.groundVel(ctx, st, t) or ZERO
    local hv = V3(st.v.X, 0, st.v.Z)
    local want = move * B.s + V3(gv.X, 0, gv.Z)
    local dv = want - hv
    local maxDv = B.accel * dt
    if dv.Magnitude > maxDv then
        dv = dv.Unit * maxDv
    end
    hv += dv
    local vy = st.v.Y
    if jump and canJump then
        vy = B.v + (st.grounded and math.max(gv.Y, 0) or 0)
        st.grounded, st.climbing, st.gpart, st.gm = false, false, nil, nil
        st.jumps += 1
    end
    if st.climbing then
        vy = B.climb
        hv = ZERO
    elseif not st.grounded then
        vy -= B.g * dt
    end
    -- sideways, sliding along what it hits
    local p = st.p
    local half = V3(B.r, (B.H - B.colBot) / 2 - 0.05, B.r)
    local lift = B.colBot + 0.05 + half.Y
    local d = hv * dt
    local truss
    for _ = 1, 3 do
        local len = d.Magnitude
        if len < 1e-4 then
            break
        end
        local ft, fn, fpart = Phys.sweep(ctx, p + V3(0, lift, 0), half, d, t)
        if not ft then
            p += d
            break
        end
        local travel = math.max(ft * len - 0.02, 0)
        p += d * (travel / len)
        local n = V3(fn.X, 0, fn.Z)
        if n.Magnitude < 0.2 then
            break
        end
        n = n.Unit
        st.lastHit = fpart
        if fpart and fpart:IsA("TrussPart") and move:Dot(-n) > 0.3 then
            truss = fpart
        end
        local rest = d * (1 - travel / len)
        d = rest - n * rest:Dot(n)
        hv -= n * math.min(hv:Dot(n), 0)
    end
    -- trusses: pressing into one climbs it
    if truss then
        st.climbing, st.grounded, st.gpart, st.gm = true, false, nil, nil
    end
    if st.climbing then
        local fwd = unitOr(move, yawLook(st.yaw))
        local _, _, hpart = Phys.ray(ctx, p + V3(0, B.colBot + 0.3, 0), fwd * (B.r + 0.6), t)
        if move.Magnitude < 0.05 or not (hpart and hpart:IsA("TrussPart")) then
            st.climbing = false
        else
            vy = B.climb
        end
    end
    -- up and down
    if st.grounded then
        local y, part, m = Phys.floor(ctx, p, st.yaw, p.Y + B.colBot, p.Y - B.snap, t)
        if y then
            p = V3(p.X, y, p.Z)
            vy = 0
            st.gpart, st.gm = part, m
        else
            st.grounded, st.gpart, st.gm = false, nil, nil
        end
    elseif vy <= 0 then
        local ny = p.Y + vy * dt
        local y, part, m = Phys.floor(ctx, p, st.yaw, p.Y + B.colBot, ny - 0.05, t)
        if y and y >= ny then
            p = V3(p.X, y, p.Z)
            vy = 0
            st.grounded, st.gpart, st.gm = true, part, m
        else
            p = V3(p.X, ny, p.Z)
        end
    else
        local up = vy * dt
        local ft = Phys.sweep(ctx, p + V3(0, lift, 0), half, V3(0, up, 0), t)
        if ft then
            p = V3(p.X, p.Y + math.max(ft * up - 0.02, 0), p.Z)
            if not st.climbing then
                vy = 0
            end
        else
            p = V3(p.X, p.Y + up, p.Z)
        end
    end
    st.p = p
    st.v = V3(hv.X, vy, hv.Z)
    st.t = t + dt
    if not st.grounded then
        st.air = (st.air or 0) + dt
    end
    local hz = Phys.hazard(ctx, p, st.t)
    if hz then
        st.dead, st.why, st.hit = true, "hazard", hz
    elseif p.Y < ctx.minY then
        st.dead, st.why = true, "fell"
    end
end

--// Move programs \\--
-- One program drives the model, the copies and you the same way: given the state (feet p, velocity v, grounded,
-- absolute time t) and the time since the move started, it says which way to move, whether to jump, an optional
-- turn, and when it's done or failed.
local Prog = {}
-- where a point is at time t: a node/point is either fixed (p) or on a moving part (m, l)
function Prog.at(pt, t)
    if pt.m then
        return toWorld(Movers.at(pt.m, t), pt.l)
    end
    return pt.p
end
local function landTime(vy, h, g)
    -- time until feet that are h above a height come down to it
    local disc = vy * vy + 2 * g * h
    if disc < 0 then
        return nil
    end
    return (vy + math.sqrt(disc)) / g
end
local function apexFlick(pr, S, tau, mem, face)
    -- at the top of each jump, turn 45 degrees for a moment (alternating sides)
    local yaw = face
    if not S.grounded and S.v.Y <= 1 then
        if not mem.flickAt then
            mem.flickAt = tau
            mem.side = -(mem.side or 1)
            mem.hops = (mem.hops or 0) + 1
        end
        if tau - mem.flickAt < 0.07 then
            yaw = face + mem.side * math.rad(45)
        end
    else
        mem.flickAt = nil
    end
    return yaw
end
function Prog.ctrl(pr, S, tau, mem, env)
    local B = env.B
    local kind = pr.kind
    if kind == "walk" then
        local target = Prog.at(pr.to, S.t)
        local d = flat(target - S.p)
        local dist = d.Magnitude
        if S.grounded then
            mem.airAt = nil
        elseif not mem.airAt then
            mem.airAt = tau
        end
        if mem.airAt and tau - mem.airAt > 0.35 then
            return ZERO, false, nil, "fail", "fell off"
        end
        if dist < (pr.tol or 0.45) and S.grounded then
            return ZERO, false, nil, "done"
        end
        local scale = (env.scale or 1) * math.clamp(dist / (B.s * 0.08), 0.2, 1)
        return d / math.max(dist, 1e-6) * scale, false, nil
    elseif kind == "wait" then
        if tau >= pr.dur then
            return ZERO, false, nil, "done"
        end
        if pr.at then
            local d = flat(Prog.at(pr.at, S.t) - S.p)
            if d.Magnitude > 0.2 then
                return d.Unit * math.clamp(d.Magnitude / (B.s * 0.1), 0, 1), false, nil
            end
        end
        return ZERO, false, nil
    elseif kind == "jump" then
        if not S.grounded then
            mem.left = true
        end
        if mem.left and S.grounded and tau > 0.08 then
            return ZERO, false, nil, "done"
        end
        if not mem.left and tau > (pr.nojump and (pr.leave or 1) or 0.45) then
            return ZERO, false, nil, "fail", "didn't leave the ground"
        end
        mem.vi = mem.vi or 1
        local vy = mem.left and S.v.Y or (pr.nojump and 0 or B.v)
        local goalY = Prog.at(pr.to, S.t).Y
        local tl = landTime(vy, S.p.Y - goalY, B.g)
        local target = Prog.at(pr.to, S.t + (tl or 0))
        local aim = target
        local vias = pr.via
        while vias and vias[mem.vi] do
            local vp = vias[mem.vi]
            local dv = flat(vp - S.p)
            if dv.Magnitude < 0.9 or flat(target - vp):Dot(flat(S.p - vp)) > 0 then
                mem.vi += 1
            else
                aim = vp
                break
            end
        end
        local d = flat(aim - S.p)
        local dist = d.Magnitude
        local dir = dist > 1e-6 and d / dist or ZERO
        local move
        if aim ~= target or (pr.nojump and not mem.left) then
            move = dir
        elseif pr.style == "early" or not tl then
            move = dist > 0.25 and dir or ZERO
        elseif pr.style == "late" then
            move = (dist >= B.s * tl - 0.35) and dir or ZERO
        else
            move = dir * math.clamp(dist / math.max(tl - 0.03, 0.05) / B.s, 0, 1)
        end
        local jump = not pr.nojump and not mem.left and S.grounded
        return move, jump, nil
    elseif kind == "flick" then
        if S.p.Y >= pr.topY + 0.25 then
            mem.top = true
        end
        if mem.top then
            local d = flat(Prog.at(pr.to, S.t) - S.p)
            if S.grounded and S.p.Y >= pr.topY - 0.6 then
                return ZERO, false, nil, "done"
            end
            return d.Magnitude > 0.2 and d.Unit or ZERO, false, nil
        end
        local yaw = apexFlick(pr, S, tau, mem, pr.yaw)
        if (mem.hops or 0) > pr.maxHops + 2 then
            return ZERO, false, nil, "fail", "too many hops"
        end
        if S.grounded and (mem.hops or 0) > 0 and S.p.Y < pr.y0 + 0.5 and tau > 0.4 then
            return ZERO, false, nil, "fail", "fell back down"
        end
        return -pr.n * 0.4, true, yaw
    elseif kind == "truss" then
        if S.p.Y < pr.topY - 0.2 and not mem.over then
            return pr.face, false, nil
        end
        mem.over = true
        local d = flat(Prog.at(pr.to, S.t) - S.p)
        if S.grounded and d.Magnitude < 1 then
            return ZERO, false, nil, "done"
        end
        return d.Magnitude > 0.2 and d.Unit or ZERO, false, nil
    elseif kind == "free" then
        local moving = not pr.stop or tau < pr.stop
        local move = moving and pr.dir or ZERO
        local jump, yaw = false, nil
        local mode = pr.jump
        if mode == "now" then
            jump = S.grounded and tau < 0.1
        elseif mode == "edge" then
            jump = S.grounded and moving and env.probe ~= nil and not env.probe(S.p, pr.dir)
        elseif mode == "hold" then
            jump = true
        elseif mode == "flick" then
            jump = true
            yaw = apexFlick(pr, S, tau, mem, pr.yaw)
        end
        if S.grounded then
            mem.gAt = mem.gAt or tau
        else
            mem.gAt = nil
        end
        if pr.endAt then
            if tau >= pr.endAt and S.grounded then
                return ZERO, false, nil, "done"
            end
        elseif not moving and mem.gAt and tau - mem.gAt > 0.15 then
            return ZERO, false, nil, "done"
        end
        return move, jump, yaw
    elseif kind == "calib" then
        if not mem.left then
            if not S.grounded then
                mem.left = true
            elseif tau > 0.6 then
                return ZERO, false, nil, "fail", "didn't jump"
            end
            return ZERO, tau < 0.15, nil
        end
        if not mem.walkAt then
            if S.grounded and tau > 0.2 then
                mem.walkAt = tau
            else
                return ZERO, false, nil
            end
        end
        if tau - mem.walkAt > 0.6 then
            return ZERO, false, nil, "done"
        end
        return pr.dir, false, nil
    end
    return ZERO, false, nil, "fail", "unknown move"
end
-- Run a program on the model. Returns ok, time, why, what it hit.
function Phys.run(ctx, st, pr, maxT)
    local mem, tau, dt = {}, 0, Phys.dt
    while tau <= maxT do
        local move, jump, yaw, status, why = Prog.ctrl(pr, st, tau, mem, ctx.env)
        if status == "done" then
            return true, tau
        elseif status == "fail" then
            return false, tau, why
        end
        Phys.step(ctx, st, move, jump, yaw, dt)
        tau += dt
        if st.dead then
            return false, tau, st.why, st.hit
        end
    end
    return false, tau, "timeout"
end

--// Driving a real humanoid (you or a copy) \\--
local Drive = {}
function Drive.state(root, hum, rootOff)
    return { p = root.Position - V3(0, rootOff, 0), v = root.AssemblyLinearVelocity,
        grounded = hum.FloorMaterial ~= Enum.Material.Air, t = os.clock(), yaw = yawOf(root.CFrame.LookVector) }
end
function Drive.apply(root, hum, move, jump, yaw)
    hum:Move(move, false)
    hum.Jump = jump and true or false
    if yaw then
        hum.AutoRotate = false
        root.CFrame = CFrame.new(root.Position) * CFrame.fromEulerAnglesYXZ(0, yaw, 0)
    elseif not hum.AutoRotate then
        hum.AutoRotate = true
    end
end

--// Planner \\--
local Planner = { status = "Idle", busy = false, sliceStart = 0 }
Planner.bad = Genv.__ObbyBadEdges or {}
Genv.__ObbyBadEdges = Planner.bad
Planner.ghost = Genv.__ObbyGhostEdges
local CELL = 4

local function yieldIfSlow()
    if os.clock() - Planner.sliceStart > Settings.Budget / 1000 then
        coroutine.yield()
    end
end
local function nodeKey(n)
    if n.m then
        return ("m%s:%d,%d,%d"):format(n.m.part.Name, n.l.X * 2 // 1, n.l.Y * 2 // 1, n.l.Z * 2 // 1)
    end
    local p = n.p
    return ("%d,%d,%d"):format(p.X * 2 // 1, p.Y * 2 // 1, p.Z * 2 // 1)
end
function Planner.edgeKey(a, b, kind)
    return nodeKey(a) .. ">" .. nodeKey(b) .. ":" .. (kind or "")
end
-- Moves between the same two parts that failed twice: something the model can't see is in the way (an invisible
-- wall, a part that doesn't show up in raycasts), so stop trying that kind of move between them.
local partIds = setmetatable({}, { __mode = "k" })
local nextPartId = 0
local function partId(part)
    if not part then
        return "-"
    end
    local id = partIds[part]
    if not id then
        nextPartId += 1
        id = nextPartId
        partIds[part] = id
    end
    return id
end
Planner.badPairs = Genv.__ObbyBadPairs or {}
Genv.__ObbyBadPairs = Planner.badPairs
local function pairKey(a, b, kind)
    return ("%s>%s:%s"):format(partId(a.m and a.m.part or a.part), partId(b.m and b.m.part or b.part), kind or "")
end
function Planner.markBad(a, b, kind)
    Planner.bad[Planner.edgeKey(a, b, kind)] = true
    local k = pairKey(a, b, kind)
    Planner.badPairs[k] = (Planner.badPairs[k] or 0) + 1
end
function Planner.isBad(a, b, kind)
    return Planner.bad[Planner.edgeKey(a, b, kind)] or (Planner.badPairs[pairKey(a, b, kind)] or 0) >= 2
end
-- Feet at p standing on top of moving part m (at time t), at least inset from its edges?
function Planner.onMover(p, m, t, inset)
    local F = Movers.at(m, t)
    local l = toLocal(F, p)
    local h = m.half
    return math.abs(l.X) <= h.X - (inset or 0) and math.abs(l.Z) <= h.Z - (inset or 0) and l.Y >= h.Y - 0.6 and l.Y <= h.Y + 1
end
-- Did a body end up standing on node n (at time t)?
function Planner.arrived(S, n, t, tolH, tolV)
    local bp = Prog.at(n, t)
    return S.grounded and flat(S.p - bp).Magnitude <= (tolH or 1.2) and math.abs(S.p.Y - bp.Y) <= (tolV or 0.8)
end

-- Everything the model needs for one area: the body, queries that skip characters, copies and moving parts (those
-- are handled by the model itself, at the right time), and the moving parts in the area.
function Planner.context(B, lo, hi)
    local m = margins()
    local ctx = { B = B, m = m, carry = {}, movers = {}, minY = lo.Y - 10, hpad = B.r + m.hazard * 0.5,
        hypad = 0.2 + m.hazard * 0.2, avoidMovers = not Settings.Movers }
    local extra = {}
    for _, mv in Movers.list do
        if mv.lo and mv.hi.X >= lo.X and mv.lo.X <= hi.X and mv.hi.Y >= lo.Y and mv.lo.Y <= hi.Y and mv.hi.Z >= lo.Z and mv.lo.Z <= hi.Z then
            extra[#extra + 1] = mv.part
            mv.hazard = Safety.of(mv.part) == "hazard"
            ctx.movers[#ctx.movers + 1] = mv
        end
    end
    ctx.solid = solidParams(extra)
    ctx.walls = {}
    for _, w in Unseen.list do
        if w.hi.X >= lo.X and w.lo.X <= hi.X and w.hi.Y >= lo.Y and w.lo.Y <= hi.Y and w.hi.Z >= lo.Z and w.lo.Z <= hi.Z then
            ctx.walls[#ctx.walls + 1] = w
        end
    end
    ctx.env = {
        B = B,
        probe = function(p, dir)
            return Workspace:Raycast(p + dir * (B.r + 0.8) + V3(0, 1, 0), V3(0, -4, 0), ctx.solid) ~= nil
        end,
    }
    return ctx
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

-- Points to steer through to get around the parts that were in the way: just past each corner, and plain bends
-- to either side. Shortest detour first.
function Planner.vias(a, b, blockers, r)
    local out = {}
    local function add(p)
        out[#out + 1] = { p = V3(p.X, a.Y, p.Z), len = flat(p - a).Magnitude + flat(b - p).Magnitude }
    end
    for part in blockers do
        local ok, cf, size = pcall(function()
            return part.CFrame, part.Size
        end)
        if ok then
            local hs = size / 2
            local R, L = flat(cf.RightVector), flat(cf.LookVector)
            if R.Magnitude > 0.3 and L.Magnitude > 0.3 then
                R, L = R.Unit, L.Unit
                for sx = -1, 1, 2 do
                    for sz = -1, 1, 2 do
                        add(cf.Position + R * (sx * (hs.X + r + 0.45)) + L * (sz * (hs.Z + r + 0.45)))
                    end
                end
            end
        end
    end
    local dir = flat(b - a)
    if dir.Magnitude > 0.5 then
        local mid = (a + b) / 2
        local perp = V3(-dir.Z, 0, dir.X).Unit
        for _, k in { 2.5, -2.5, 5, -5 } do
            add(mid + perp * k)
        end
    end
    table.sort(out, function(x, y)
        return x.len < y.len
    end)
    return out
end

function Planner.plan(startPos, goalPos, t0, B)
    local m = margins()
    B = B or Body.measure()
    if not B then
        return nil, "No character"
    end
    local s, v, g, peak, H = B.s, B.v, B.g, B.peak, B.H
    local glitchOn = Settings.Glitches

    --// 1. scan the region in tiles
    Planner.status = "Scanning the map"
    local lo = V3(math.min(startPos.X, goalPos.X) - Settings.SearchRadius, math.min(startPos.Y, goalPos.Y) - Settings.MaxDrop - 10,
        math.min(startPos.Z, goalPos.Z) - Settings.SearchRadius)
    local hi = V3(math.max(startPos.X, goalPos.X) + Settings.SearchRadius, math.max(startPos.Y, goalPos.Y) + Settings.SearchHeight,
        math.max(startPos.Z, goalPos.Z) + Settings.SearchRadius)
    local ctx = Planner.context(B, lo, hi)
    local solid = ctx.solid
    local overlap = OverlapParams.new()
    overlap.FilterType = Enum.RaycastFilterType.Exclude
    overlap.FilterDescendantsInstances = ignoreList()
    local overlapSolid = OverlapParams.new()
    overlapSolid.FilterType = Enum.RaycastFilterType.Exclude
    do
        local list = ignoreList()
        for _, mv in ctx.movers do
            list[#list + 1] = mv.part
        end
        overlapSolid.FilterDescendantsInstances = list
    end
    pcall(function()
        overlapSolid.RespectCanCollide = true
    end)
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
    local ground, trusses = {}, {}
    local carryMax = 0
    for i, p in parts do
        if not Movers.byPart[p] then
            local kind = Safety.of(p)
            if kind == "hazard" then
                Hazards.add(p)
            elseif p.CanCollide then
                if not p.Anchored and speedOf(p) > 0.5 then
                    -- loose and moving, not watched long enough to know where it goes: keep away
                    Hazards.add(p)
                else
                    if p:IsA("TrussPart") then
                        trusses[#trusses + 1] = p
                    end
                    ground[#ground + 1] = p
                    local sp = speedOf(p)
                    if sp > carryMax and sp < 200 then
                        carryMax = sp
                    end
                end
            end
        end
        if i % 200 == 0 then
            yieldIfSlow()
        end
    end
    for _, mv in ctx.movers do
        if Settings.Movers and not mv.hazard and mv.carries and mv.maxSpeed > carryMax then
            carryMax = math.min(mv.maxSpeed, 200)
        end
    end
    for _, e in Planner.ghost do
        local sp = flat(e.b - e.a).Magnitude / math.max(e.cost, 0.05)
        if sp - s > carryMax then
            carryMax = sp - s
        end
    end
    local vMax = s + carryMax

    --// 3. standing spots
    Planner.status = ("Finding standing spots on %d parts"):format(#ground)
    local nodes, grid, moverNodes = {}, {}, {}
    local partSp = {}
    local function addNode(pos, part, glitch, area, sp, mv, l)
        if #nodes >= Settings.MaxNodes then
            return nil
        end
        local n = { p = pos, part = part, glitch = glitch, area = area or 0, id = #nodes + 1,
            sp = sp or (part and partSp[part]) or Settings.NodeSpacing, m = mv, l = l }
        nodes[n.id] = n
        if mv then
            moverNodes[#moverNodes + 1] = n
            return n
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
    local function nodeNear(p, r)
        local best, bestD
        near(p, r, function(n)
            local d = (n.p - p).Magnitude
            if d <= r and (not bestD or d < bestD) then
                best, bestD = n, d
            end
        end)
        return best
    end
    local hpad, hypad = ctx.hpad, ctx.hypad
    -- A spot where a body fits: ground below p (on `part` if given), headroom, no hazard.
    local function standAt(p, part)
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
        local okO, inBox = pcall(Workspace.GetPartBoundsInBox, Workspace, CFrame.new(boxCenter), V3(B.r * 1.8, H - 0.5, B.r * 1.8), overlapSolid)
        if okO and #inBox > 0 then
            return nil
        end
        return gp, hit.Instance
    end
    local function axisPoints(half, inset, sp)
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
    for gi, part in ground do
        local c, n, ua, hu, va, hv = topFace(part)
        if n.Y >= 0.7 or not part:IsA("Part") or part.Shape ~= Enum.PartType.Block then
            local area = hu * hv * 4
            local sp = math.max(Settings.NodeSpacing, math.sqrt(area / 300))
            partSp[part] = sp
            for _, a in axisPoints(hu, m.edge, sp) do
                for _, b in axisPoints(hv, m.edge, sp) do
                    local p = c + ua * a + va * b
                    local gp, gpart, hz = standAt(p, part)
                    if not gp and not hz then
                        -- something solid right next to the spot (a wall): nudge it away until the body fits
                        for _, k in { 0.5, 1 } do
                            for _, off in { ua * k, -ua * k, va * k, -va * k } do
                                if not gp then
                                    gp, gpart = standAt(p + off, part)
                                end
                            end
                        end
                    end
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
            -- ledge spots: standing half off an edge, held up by one corner of the floor sensor (glitch)
            if glitchOn and Settings.Ledges and n.Y >= 0.9 then
                local over = math.min(Settings.LedgeOver, B.hx * 0.85)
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
                                        V3(B.r * 1.8, H - 0.5, B.r * 1.8), overlapSolid)
                                    if okO and #inBox == 0 and not Hazards.body(lp, H, hpad, hypad) then
                                        addNode(lp, part, true, 0)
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
    -- spots on moving platforms, kept in the platform's own space
    local function moverBounds(n)
        local mv = n.m
        local span = math.min(mv.period or 4, 12)
        local xlo, xhi, zlo, zhi, ylo, yhi = math.huge, -math.huge, math.huge, -math.huge, math.huge, -math.huge
        for k = 0, 40 do
            local p = toWorld(Movers.at(mv, t0 + span * k / 40), n.l)
            xlo, xhi, zlo, zhi = math.min(xlo, p.X), math.max(xhi, p.X), math.min(zlo, p.Z), math.max(zhi, p.Z)
            ylo, yhi = math.min(ylo, p.Y), math.max(yhi, p.Y)
        end
        n.xlo, n.xhi, n.zlo, n.zhi, n.ylo, n.yhi = xlo, xhi, zlo, zhi, ylo, yhi
    end
    if Settings.Movers then
        for _, mv in ctx.movers do
            if not mv.hazard and mv.solid and Movers.known(mv) and Movers.canStay(mv, B) then
                local F = Movers.at(mv, t0)
                local half = mv.half
                local best
                for _, ax in { { V3(1, 0, 0), half.X, V3(0, 1, 0), half.Y, V3(0, 0, 1), half.Z },
                    { V3(0, 1, 0), half.Y, V3(1, 0, 0), half.X, V3(0, 0, 1), half.Z },
                    { V3(0, 0, 1), half.Z, V3(1, 0, 0), half.X, V3(0, 1, 0), half.Y } } do
                    for _, sg in { 1, -1 } do
                        local up = dirWorld(F, ax[1] * sg).Y
                        if not best or up > best.up then
                            best = { up = up, n = ax[1] * sg, hn = ax[2], u = ax[3], hu = ax[4], v = ax[5], hv = ax[6] }
                        end
                    end
                end
                if best.up >= 0.7 then
                    local sp = math.max(Settings.NodeSpacing, 2.5)
                    local count = 0
                    for _, a in axisPoints(best.hu, math.min(m.edge, best.hu * 0.5), sp) do
                        for _, b in axisPoints(best.hv, math.min(m.edge, best.hv * 0.5), sp) do
                            if count < 30 then
                                local l = best.n * best.hn + best.u * a + best.v * b
                                local nn = addNode(toWorld(F, l), mv.part, false, best.hu * best.hv * 4, sp, mv, l)
                                if nn then
                                    moverBounds(nn)
                                    count += 1
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- start and goal
    local function nodeAt(p, down)
        local hp, _, hpart, hm = Phys.ray(ctx, p + V3(0, 1, 0), V3(0, -(down or 6), 0), t0)
        if hm and Settings.Movers then
            local F = Movers.at(hm, t0)
            local n = addNode(hp, hpart, false, 0, nil, hm, toLocal(F, hp))
            if n then
                moverBounds(n)
            end
            return n
        end
        return addNode(hp or p, hpart, false, 0)
    end
    local startNode = nodeAt(startPos, 6)
    if not startNode then
        return nil, "Too many standing spots: raise Max nodes or lower the search area"
    end
    startNode.isStart = true
    local goalNode = nodeAt(goalPos + V3(0, 2, 0), 14)
    if not goalNode then
        return nil, "Too many standing spots: raise Max nodes or lower the search area"
    end
    goalNode.isGoal = true

    -- truss climbs: from the ground at a truss's side to spots near its top
    for _, t in trusses do
        local cf, sz = t.CFrame, t.Size
        local topY = cf.Position.Y + (math.abs(cf.UpVector.Y) * sz.Y + math.abs(cf.RightVector.Y) * sz.X + math.abs(cf.LookVector.Y) * sz.Z) / 2
        local botY = cf.Position.Y * 2 - topY
        for _, dir in { cf.RightVector, -cf.RightVector, cf.LookVector, -cf.LookVector } do
            local d = flat(dir)
            if d.Magnitude > 0.5 then
                d = d.Unit
                local half = math.abs(dir:Dot(cf.RightVector)) > 0.5 and sz.X / 2 or sz.Z / 2
                local face = flat(cf.Position) + d * (half + B.r + 0.2)
                local hit = Workspace:Raycast(V3(face.X, botY + 3, face.Z), V3(0, -8, 0), solid)
                if hit and hit.Normal.Y > 0.7 and Safety.of(hit.Instance) ~= "hazard" then
                    local base = addNode(hit.Position, hit.Instance, false, 0)
                    if base then
                        base.extra = base.extra or {}
                        near(V3(cf.Position.X, 0, cf.Position.Z), 6, function(n)
                            if n ~= base and n.p.Y >= topY - 1 and n.p.Y <= topY + 2.5 then
                                local rise = n.p.Y - base.p.Y
                                base.extra[#base.extra + 1] = { kind = "truss", to = n,
                                    prog = { kind = "truss", face = -d, topY = topY, to = n },
                                    opt = rise / (B.climb + 1e-3), maxT = rise / B.climb + 3 }
                            end
                        end)
                    end
                end
            end
        end
    end

    -- moves the copies found by trying things on the real physics
    local ghostCount = 0
    for _, e in Planner.ghost do
        local from = flat(e.a - startNode.p).Magnitude < 0.8 and math.abs(e.a.Y - startNode.p.Y) < 1 and startNode or nodeNear(e.a, 0.8)
        if from and not from.m then
            local to = nodeNear(e.b, 1.2)
            if not to or math.abs(to.p.Y - e.b.Y) > 0.8 then
                local hit = Workspace:Raycast(e.b + V3(0, 1, 0), V3(0, -3, 0), solid)
                to = addNode(e.b, hit and hit.Instance, false, 0)
            end
            if to then
                from.extra = from.extra or {}
                from.extra[#from.extra + 1] = { kind = "ghost", to = to, prog = e.prog, opt = e.cost, cost = e.cost, glitch = true }
                ghostCount += 1
            end
        end
    end

    --// 4. moves and search
    local walkR = math.max(Settings.NodeSpacing * 1.8, 4.5)
    local function tland(y)
        return (v + math.sqrt(math.max(v * v - 2 * g * y, 0))) / g
    end
    local jumpR = vMax * tland(-Settings.MaxDrop) + 2
    local reachTop = peak + B.colBot * 0.5 - m.peak
    local sims = 0

    local function nodeY(n)
        return n.m and n.ylo or n.p.Y
    end
    local function h(n)
        if n.m then
            local dx = math.max(n.xlo - goalNode.p.X, goalNode.p.X - n.xhi, 0)
            local dz = math.max(n.zlo - goalNode.p.Z, goalNode.p.Z - n.zhi, 0)
            return math.sqrt(dx * dx + dz * dz) / vMax
        end
        return flat(goalNode.p - n.p).Magnitude / vMax
    end
    -- Moving parts whose path crosses the way from a to b.
    local function moverOnWay(a, b)
        local lo2 = V3(math.min(a.X, b.X), math.min(a.Y, b.Y), math.min(a.Z, b.Z)) - V3(B.r + 1, 1, B.r + 1)
        local hi2 = V3(math.max(a.X, b.X), math.max(a.Y, b.Y) + peak + H, math.max(a.Z, b.Z)) + V3(B.r + 1, 1, B.r + 1)
        for _, mv in ctx.movers do
            if mv.lo and mv.hi.X >= lo2.X and mv.lo.X <= hi2.X and mv.hi.Y >= lo2.Y and mv.lo.Y <= hi2.Y and mv.hi.Z >= lo2.Z and mv.lo.Z <= hi2.Z then
                if mv.hazard or ctx.avoidMovers then
                    return mv
                end
                -- a platform only matters for a move between fixed spots when its path cuts right across the way
                local plo = V3(math.min(a.X, b.X) - B.r, math.min(a.Y, b.Y), math.min(a.Z, b.Z) - B.r)
                local phi = V3(math.max(a.X, b.X) + B.r, math.max(a.Y, b.Y) + peak + H, math.max(a.Z, b.Z) + B.r)
                if mv.hi.X > plo.X and mv.lo.X < phi.X and mv.hi.Y > plo.Y + 0.1 and mv.lo.Y < phi.Y and mv.hi.Z > plo.Z and mv.lo.Z < phi.Z then
                    return mv
                end
            end
        end
        return nil
    end
    local function arrivedSim(st, n)
        if n.m then
            -- anywhere on a moving platform will do: riding (or walking along) gets you to the spot
            return st.grounded and st.gm == n.m and Planner.onMover(st.p, n.m, st.t, B.r * 0.5)
        end
        return st.gm == nil and Planner.arrived(st, n, st.t, 1.2, 0.8)
    end
    -- Try one way of making a move, starting at time t. Returns the edge or nil.
    local function tryMove(A, Bn, fam, t, data, quick)
        local Ap, Bp = Prog.at(A, t), Prog.at(Bn, t)
        local yaw0 = yawOf(unitOr(flat(Bp - Ap), V3(0, 0, -1)))
        local function sim(pr, maxT)
            sims += 1
            local st = Phys.new(Ap, yaw0, t)
            if A.m then
                st.gm, st.gpart = A.m, A.m.part
                if A.m.carries then
                    st.v = Movers.pointVel(A.m, Ap, t)
                end
            else
                st.gpart = A.part
                st.v = Phys.groundVel(ctx, st, t)
            end
            local ok, tau, why, hit = Phys.run(ctx, st, pr, maxT)
            if Planner.onSim then
                Planner.onSim(pr, A, Bn, ok and arrivedSim(st, Bn), why, st, tau)
            end
            if ok and arrivedSim(st, Bn) then
                return tau, st
            end
            return nil, st, why, hit
        end
        if fam == "walk" then
            local pr = { kind = "walk", to = Bn }
            local tau, st = sim(pr, flat(Bp - Ap).Magnitude / s * 1.6 + 0.8)
            if tau then
                -- left the ground on the way (a small gap or step down): only works at full speed
                return { kind = "walk", prog = pr, cost = tau, yaw0 = yaw0, fullSpeed = (st.air or 0) > 0.02 or nil }
            end
            return nil
        elseif fam == "jump" or fam == "drop" then
            local nojump = fam == "drop"
            local dy = Bp.Y - Ap.Y
            local tl = nojump and math.sqrt(2 * math.max(-dy, 0.1) / g) or tland(math.min(dy, peak))
            local d = flat(Bp - Ap).Magnitude
            local tmax = tl + d / s + 1.2
            local leave = nojump and (d / s + 0.6) or nil
            local blockers = {}
            for _, style in (quick and { "uniform", "early" } or { "uniform", "early", "late" }) do
                local pr = { kind = "jump", to = Bn, style = style, nojump = nojump, leave = leave }
                local tau, st, _, hit = sim(pr, tmax)
                if tau then
                    if Bn.m then
                        tau += flat(st.p - Prog.at(Bn, st.t)).Magnitude / s
                    end
                    return { kind = fam, prog = pr, cost = tau, yaw0 = yaw0 }
                end
                local blocker = hit or (st and st.lastHit)
                if blocker then
                    blockers[blocker] = true
                end
            end
            if quick or next(blockers) == nil and d < 2 then
                return nil
            end
            -- around what was in the way: steer through a point past one of its corners first
            local tries = 0
            for _, via in Planner.vias(Ap, Bp, blockers, B.r) do
                if via.len > vMax * (tl + 0.2) then
                    break
                end
                tries += 1
                if tries > 3 * Settings.Thorough then
                    break
                end
                for _, style in { "uniform", "early" } do
                    local pr = { kind = "jump", to = Bn, style = style, nojump = nojump, leave = leave, via = { via.p } }
                    local tau = sim(pr, tmax + 0.4)
                    if tau then
                        return { kind = fam, prog = pr, cost = tau, curved = true, yaw0 = yaw0 }
                    end
                end
                yieldIfSlow()
            end
            return nil
        elseif fam == "flick" or fam == "truss" then
            local tau = sim(data.prog, data.maxT or 6)
            if tau then
                return { kind = fam, prog = data.prog, cost = tau, glitch = fam == "flick", yaw0 = yaw0 }
            end
            return nil
        end
        return nil
    end
    -- A move from A (reached at time gA) to Bn: when it involves a moving part, wait for the right moment.
    local function evalEdge(A, Bn, fam, gA, data)
        if fam == "ghost" then
            return { kind = "ghost", prog = data.prog, cost = data.cost, glitch = true, ghost = true, wait = 0, depart = gA }
        end
        if Planner.isBad(A, Bn, fam) then
            return nil
        end
        local mover = A.m or Bn.m or moverOnWay(Prog.at(A, gA), Prog.at(Bn, gA))
        local maxW = 0
        if mover then
            if not Movers.known(mover) then
                return nil
            end
            maxW = math.min(mover.period or 2, 6)
            if A.m and not Movers.canStay(A.m, B) then
                maxW = math.min(maxW, 0.15)
            end
        end
        local w = 0
        while w <= maxW + 1e-6 do
            local e = tryMove(A, Bn, fam, gA + w, data, mover ~= nil and w > 0)
            if e then
                e.wait, e.depart = w, gA + w
                if mover then
                    e.timed, e.mover = true, mover
                end
                return e
            end
            w += 0.1
            yieldIfSlow()
        end
        return nil
    end
    -- Wall hops from a spot: a wall next to it with a standable top too high for one jump.
    local function flickHops(a)
        if a.walls ~= nil then
            return a.walls
        end
        a.walls = {}
        local seenWall = {}
        for i = 0, 7 do
            local ang = i * math.pi / 4
            local dir = V3(math.cos(ang), 0, math.sin(ang))
            local hit = Workspace:Raycast(a.p + V3(0, B.colBot + 0.5, 0), dir * (B.r + 2), solid)
            if hit and not seenWall[hit.Instance] and math.abs(hit.Normal.Y) < 0.2 and Safety.of(hit.Instance) ~= "hazard" then
                seenWall[hit.Instance] = true
                local nrm = flat(hit.Normal).Unit
                local reach = Settings.MaxHops * peak * 0.9
                local top = Workspace:Raycast(flat(hit.Position) - nrm * 0.6 + V3(0, a.p.Y + reach + 2, 0), V3(0, -(reach + 1.5), 0), solid)
                if top and top.Normal.Y > 0.7 and Safety.of(top.Instance) ~= "hazard" then
                    local rise = top.Position.Y - a.p.Y
                    if rise > reachTop and rise <= reach then
                        local landing = flat(hit.Position) - nrm * (B.r + 0.8) + V3(0, top.Position.Y, 0)
                        local gp, gpart = standAt(landing, nil)
                        if gp then
                            local to = nodeNear(gp, 0.8) or addNode(gp, gpart, false, 0)
                            if to then
                                a.walls[#a.walls + 1] = { kind = "flick", to = to, opt = rise / (peak / (v / g)) * 0.5, maxT = rise / peak * 1.2 + 3,
                                    prog = { kind = "flick", n = nrm, topY = top.Position.Y, to = to, yaw = yawOf(-nrm), y0 = a.p.Y, maxHops = Settings.MaxHops } }
                            end
                        end
                    end
                end
            end
        end
        return a.walls
    end
    -- Is the straight line between two spots on one part blocked (a hazard or a wall across it)?
    local function lineBlocked(a, b)
        for k = 1, 4 do
            if Hazards.body(a:Lerp(b, k / 5), H, hpad, hypad) then
                return true
            end
        end
        return Workspace:Raycast(a + V3(0, B.colBot + 0.5, 0), b - a, solid) ~= nil
    end

    local function search(allowGlitch)
        Planner.status = allowGlitch and "Searching (with glitches)" or "Searching"
        local gs, came, closed = { [startNode] = t0 }, {}, {}
        local heap = {}
        local function push(e)
            local hp = heap
            hp[#hp + 1] = e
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
        local function pushEdge(A, Bn, fam, gA, opt, data)
            if Bn.glitch and not allowGlitch then
                return
            end
            local ng = gA + opt
            if gs[Bn] and gs[Bn] <= ng + 1e-6 then
                return
            end
            push({ f = ng + h(Bn), n = Bn, from = A, g = gA, opt = opt, fam = fam, data = data })
        end
        local function expand(A, gA)
            local Ap = Prog.at(A, gA)
            for _, x in A.extra or {} do
                if allowGlitch or x.kind ~= "ghost" then
                    pushEdge(A, x.to, x.kind, gA, x.opt or 0, x)
                end
            end
            if allowGlitch and Settings.FlickHops and not A.m then
                for _, x in flickHops(A) do
                    pushEdge(A, x.to, "flick", gA, x.opt, x)
                end
            end
            local byPart = {}
            local function consider(Bn)
                if Bn == A or closed[Bn] or (Bn.glitch and not allowGlitch) then
                    return
                end
                local d, dyLo, dyHi
                if A.m and not Bn.m then
                    -- riding: the jump can start anywhere along the platform's path
                    local dx = math.max(A.xlo - Bn.p.X, Bn.p.X - A.xhi, 0)
                    local dz = math.max(A.zlo - Bn.p.Z, Bn.p.Z - A.zhi, 0)
                    d = math.sqrt(dx * dx + dz * dz)
                    dyLo, dyHi = Bn.p.Y - A.yhi, Bn.p.Y - A.ylo
                elseif Bn.m then
                    local dx = math.max(Bn.xlo - Ap.X, Ap.X - Bn.xhi, 0)
                    local dz = math.max(Bn.zlo - Ap.Z, Ap.Z - Bn.zhi, 0)
                    d = math.sqrt(dx * dx + dz * dz)
                    dyLo, dyHi = Bn.ylo - Ap.Y, Bn.yhi - Ap.Y
                else
                    d = flat(Bn.p - Ap).Magnitude
                    dyLo = Bn.p.Y - Ap.Y
                    dyHi = dyLo
                end
                if d > jumpR or dyLo > reachTop + B.colBot * 0.5 or dyHi < -Settings.MaxDrop then
                    return
                end
                local walkable = d <= math.max(walkR, (Bn.sp or 0) * 1.6) and dyLo <= B.colBot - 0.3 and dyHi >= -B.colBot
                if walkable then
                    pushEdge(A, Bn, "walk", gA, d / vMax)
                end
                local samePart = not A.m and not Bn.m and Bn.part ~= nil and Bn.part == A.part and math.abs(dyLo) < 0.5
                if samePart and (walkable or not lineBlocked(Ap, Bn.p)) then
                    return
                end
                if dyLo > reachTop then
                    return
                end
                if d > vMax * tland(dyLo - B.colBot * 0.5) * (1 - m.jump) + 0.3 then
                    return
                end
                local key = Bn.part or Bn
                local list = byPart[key]
                if not list then
                    list = {}
                    byPart[key] = list
                end
                list[#list + 1] = { n = Bn, d = d, dyLo = dyLo, dyHi = dyHi, h = h(Bn) }
            end
            if A.m then
                local cx, cz = (A.xlo + A.xhi) / 2, (A.zlo + A.zhi) / 2
                near(V3(cx, 0, cz), jumpR + math.max(A.xhi - A.xlo, A.zhi - A.zlo) / 2, consider)
            else
                near(Ap, jumpR, consider)
            end
            for _, Bn in moverNodes do
                consider(Bn)
            end
            -- per part: the nearest few spots and the few closest to the goal
            for _, list in byPart do
                table.sort(list, function(a, b)
                    return a.d < b.d
                end)
                local pick = {}
                for k = 1, math.min(3, #list) do
                    pick[list[k]] = true
                end
                table.sort(list, function(a, b)
                    return a.h < b.h
                end)
                for k = 1, math.min(3, #list) do
                    pick[list[k]] = true
                end
                for c in pick do
                    local opt = math.max(c.d / vMax, tland(math.min(c.dyHi - B.colBot, peak)))
                    pushEdge(A, c.n, "jump", gA, opt)
                    if c.dyHi < -0.6 then
                        pushEdge(A, c.n, "drop", gA, math.max(c.d / vMax, math.sqrt(2 * math.max(-c.dyHi - B.colBot, 0) / g)))
                    end
                end
            end
        end
        push({ f = t0 + h(startNode), n = startNode })
        local expanded = 0
        while #heap > 0 do
            local e = pop()
            if e.from then
                local A, Bn = e.from, e.n
                if not closed[Bn] and (not gs[Bn] or gs[Bn] > e.g + e.opt + 1e-6) then
                    local found = evalEdge(A, Bn, e.fam, e.g, e.data)
                    if found then
                        local arr = e.g + found.wait + found.cost
                        if not gs[Bn] or arr < gs[Bn] - 1e-6 then
                            gs[Bn] = arr
                            came[Bn] = { from = A, edge = found }
                            push({ f = arr + h(Bn), n = Bn })
                        end
                    end
                end
            else
                local cur = e.n
                if not closed[cur] then
                    closed[cur] = true
                    expanded += 1
                    local cp = Prog.at(cur, gs[cur])
                    if cur == goalNode or (not cur.m and flat(cur.p - goalNode.p).Magnitude < 2 and math.abs(cur.p.Y - goalNode.p.Y) < 1.5) then
                        local steps, n = {}, cur
                        while came[n] do
                            table.insert(steps, 1, { edge = came[n].edge, from = came[n].from, to = n })
                            n = came[n].from
                        end
                        return steps, gs[cur] - t0, expanded, closed
                    end
                    local _ = cp
                    expand(cur, gs[cur])
                end
            end
            yieldIfSlow()
        end
        return nil, nil, expanded, closed
    end

    local plain, plainT, ex1, closed1 = search(false)
    local glitchy, glitchT, ex2, closed2
    if glitchOn or ghostCount > 0 then
        glitchy, glitchT, ex2, closed2 = search(true)
    end

    -- the spots that got closest, for the copies to explore from when there's no way
    local frontier = {}
    for n in closed2 or closed1 or {} do
        if not n.m then
            frontier[#frontier + 1] = n
        end
    end
    table.sort(frontier, function(a, b)
        return h(a) < h(b)
    end)
    for k = #frontier, 4, -1 do
        frontier[k] = nil
    end

    local info = {
        body = B, ctx = ctx, nodes = #nodes, hazards = #Hazards.list, movers = #ctx.movers, expanded = (ex1 or 0) + (ex2 or 0),
        sims = sims, plainT = plainT, glitchT = glitchT, goal = goalNode.p, startNode = startNode, frontier = frontier, t0 = t0,
        ghostEdges = ghostCount, nodeList = nodes,
    }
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
--// Destination \\--
local Dest = { pos = nil, label = "none", picking = false }
local function rayFromCamera(x, y, screen)
    local cam = Workspace.CurrentCamera
    local ray = screen and cam:ScreenPointToRay(x, y) or cam:ViewportPointToRay(x, y)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = ignoreList()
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

--// Copies of your avatar \\--
-- Local copies of your character that the game's real physics moves, driven by the same move programs. They can't
-- touch anything (no touch events, invisible to queries) and don't bump into you or each other.
local Ghosts = { list = {}, queue = {}, active = {}, broken = nil, groupOk = nil, status = "" }
local GHOST_GROUP = "ObbyRunnerGhost"
function Ghosts.folder()
    if not (GhostFolder and GhostFolder.Parent) then
        GhostFolder = Instance.new("Folder")
        GhostFolder.Name = "ObbyRunnerGhosts"
        GhostFolder.Parent = Workspace
    end
    return GhostFolder
end
function Ghosts.can()
    return Settings.Ghosts and not Ghosts.broken and char() ~= nil
end
local function bodyParts(model)
    local out = {}
    for _, d in model:GetDescendants() do
        if d:IsA("BasePart") and (d.CanCollide or d.Name == "HumanoidRootPart" or d.Name == "Head" or d.Name:find("Torso")) then
            out[#out + 1] = d
        end
    end
    return out
end
local function noCollide(a, b)
    local n = Instance.new("NoCollisionConstraint")
    n.Part0, n.Part1 = a, b
    n.Parent = a
end
function Ghosts.make()
    local c = char()
    if not c then
        return nil
    end
    if Ghosts.groupOk == nil then
        Ghosts.groupOk = pcall(function()
            local PS = game:GetService("PhysicsService")
            if not PS:IsCollisionGroupRegistered(GHOST_GROUP) then
                PS:RegisterCollisionGroup(GHOST_GROUP)
            end
            PS:CollisionGroupSetCollidable(GHOST_GROUP, GHOST_GROUP, false)
        end)
    end
    local old = c.Archivable
    local ok, g = pcall(function()
        c.Archivable = true
        return c:Clone()
    end)
    pcall(function()
        c.Archivable = old
    end)
    if not ok or not g then
        Ghosts.broken = "Your character can't be copied here"
        return nil
    end
    for _, d in g:GetDescendants() do
        if d:IsA("LuaSourceContainer") or d:IsA("Tool") or d:IsA("Sound") or d:IsA("ForceField") or d:IsA("BillboardGui")
            or d:IsA("Accessory") then
            pcall(d.Destroy, d)
        end
    end
    local parts = {}
    for _, d in g:GetDescendants() do
        if d:IsA("BasePart") then
            parts[#parts + 1] = d
            pcall(function()
                d.CanTouch = false
                d.CanQuery = false
                d.CastShadow = false
                d.Transparency = Settings.ShowGhosts and 0.7 or 1
            end)
        elseif d:IsA("Decal") then
            pcall(function()
                d.Transparency = 1
            end)
        end
    end
    local hum = g:FindFirstChildOfClass("Humanoid")
    local root = g:FindFirstChild("HumanoidRootPart")
    if not hum or not root then
        pcall(g.Destroy, g)
        Ghosts.broken = "Your character can't be copied here"
        return nil
    end
    pcall(function()
        hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
        hum.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
        hum.BreakJointsOnDeath = false
        hum.RequiresNeck = false
    end)
    g.Name = "ObbyGhost"
    local core = bodyParts(g)
    for _, a in core do
        for _, b in bodyParts(c) do
            pcall(noCollide, a, b)
        end
    end
    if Ghosts.groupOk then
        for _, p in parts do
            pcall(function()
                p.CollisionGroup = GHOST_GROUP
            end)
        end
    else
        for _, o in Ghosts.list do
            for _, a in core do
                for _, b in o.core do
                    pcall(noCollide, a, b)
                end
            end
        end
    end
    root.Anchored = true
    g.Parent = Ghosts.folder()
    local gh = { model = g, root = root, hum = hum, core = core, parts = parts }
    Ghosts.list[#Ghosts.list + 1] = gh
    Ghosts.park(gh)
    return gh
end
function Ghosts.park(gh)
    local _, root = char()
    pcall(function()
        gh.root.Anchored = true
        gh.hum:Move(ZERO, false)
        gh.hum.Jump = false
        gh.root.CFrame = CFrame.new((root and root.Position or ZERO) + V3(0, 500 + #Ghosts.list * 12, 0))
    end)
end
function Ghosts.drop(gh)
    for i, x in Ghosts.list do
        if x == gh then
            table.remove(Ghosts.list, i)
            break
        end
    end
    Ghosts.active[gh] = nil
    pcall(gh.model.Destroy, gh.model)
end
function Ghosts.clear()
    for _, gh in Ghosts.active do
        local job = gh.job
        if job and not job.done then
            job.done, job.ok, job.why = true, false, "cancelled"
        end
    end
    for _, gh in table.clone(Ghosts.list) do
        Ghosts.drop(gh)
    end
    for _, job in Ghosts.queue do
        job.done, job.ok, job.why = true, false, "cancelled"
    end
    Ghosts.queue, Ghosts.active = {}, {}
end
Cleanups[#Cleanups + 1] = function()
    Ghosts.clear()
    if GhostFolder then
        pcall(GhostFolder.Destroy, GhostFolder)
    end
end
-- job: prog, p (feet), yaw, startAt, maxT, ctx, cb(ok, S, tau, why, hit), onFrame(S, tau)
function Ghosts.run(job)
    job.startAt = math.max(job.startAt or 0, os.clock() + 0.1)
    Ghosts.queue[#Ghosts.queue + 1] = job
    return job
end
local function finishGhost(gh, ok, why, S, tau, hit)
    local job = gh.job
    gh.job = nil
    Ghosts.active[gh] = nil
    if gh.model.Parent then
        Ghosts.park(gh)
    end
    if job and not job.done then
        job.done, job.ok, job.why, job.S, job.tau = true, ok, why, S, tau
        if job.cb then
            local okC, err = pcall(job.cb, ok, S, tau, why, hit)
            if not okC then
                Ghosts.status = "callback: " .. tostring(err)
            end
        end
    end
end
function Ghosts.drive(gh, now)
    local job = gh.job
    local B = job.ctx.B
    local root, hum = gh.root, gh.hum
    if not root.Parent or hum.Health <= 0 then
        finishGhost(gh, false, "the copy died")
        Ghosts.drop(gh)
        return
    end
    if job.phase == "wait" then
        if now >= job.startAt - 0.3 then
            root.Anchored = false
            root.CFrame = CFrame.new(job.p + V3(0, B.rootOff + 0.05, 0)) * CFrame.fromEulerAnglesYXZ(0, job.yaw or 0, 0)
            root.AssemblyLinearVelocity = ZERO
            hum:Move(ZERO, false)
            hum.Jump = false
            hum.AutoRotate = true
            job.phase, job.placedAt = "settle", now
        end
    elseif job.phase == "settle" then
        hum:Move(ZERO, false)
        local grounded = hum.FloorMaterial ~= Enum.Material.Air
        if grounded and now >= job.startAt then
            job.phase, job.t0, job.mem = "run", now, {}
        elseif now - job.placedAt > 1.5 then
            finishGhost(gh, false, "couldn't stand there")
        end
    else
        local S = Drive.state(root, hum, B.rootOff)
        local tau = now - job.t0
        if job.onFrame then
            job.onFrame(S, tau)
        end
        local hz = Phys.hazard(job.ctx, S.p, now)
        if hz then
            finishGhost(gh, false, "touched " .. hz.Name, S, tau, hz)
            return
        end
        if S.p.Y < job.ctx.minY then
            finishGhost(gh, false, "fell", S, tau)
            return
        end
        -- stopped dead while pushing on, with nothing the model can see in the way: an unseen wall
        -- (judged by how far it actually moved; the reported speed can stay up while pressed on a wall)
        local hv = V3(S.v.X, 0, S.v.Z)
        local pv = job.lastH
        local moved = job.lastP and V3(S.p.X - job.lastP.X, 0, S.p.Z - job.lastP.Z).Magnitude
        local dtF = job.lastNow and now - job.lastNow or 0
        if pv and moved and dtF > 0.005 and not job.stop and job.lastMove and pv.Magnitude > 5
            and moved < pv.Magnitude * dtF * 0.3 then
            local d = pv.Unit
            local hh = (B.H - B.colBot) / 2
            local hit = Phys.sweep(job.ctx, S.p + V3(0, B.colBot + hh, 0), V3(B.hx, hh - 0.05, B.hz), d * 1.2, now)
            if not hit then
                job.stop = { p = S.p, d = d }
            end
        end
        job.lastH, job.lastP, job.lastNow = hv, S.p, now
        local move, jump, yaw, status, why = Prog.ctrl(job.prog, S, tau, job.mem, job.ctx.env)
        job.lastMove = move and move.Magnitude > 0.1
        if status then
            finishGhost(gh, status == "done", why, S, tau)
            return
        end
        if tau > job.maxT then
            finishGhost(gh, false, "took too long", S, tau)
            return
        end
        Drive.apply(root, hum, move, jump, yaw)
    end
end
function Ghosts.tick()
    if #Ghosts.queue == 0 and next(Ghosts.active) == nil then
        return
    end
    local now = os.clock()
    while #Ghosts.queue > 0 do
        local gh
        for _, x in Ghosts.list do
            if not x.job then
                gh = x
                break
            end
        end
        if not gh and #Ghosts.list < Settings.MaxGhosts then
            gh = Ghosts.make()
        end
        if not gh then
            if Ghosts.broken then
                for _, job in Ghosts.queue do
                    job.done, job.ok, job.why = true, false, Ghosts.broken
                end
                Ghosts.queue = {}
            end
            break
        end
        local job = table.remove(Ghosts.queue, 1)
        if not job.done then
            gh.job, job.phase = job, "wait"
            Ghosts.active[gh] = true
        end
    end
    for gh in table.clone(Ghosts.active) do
        if gh.job then
            local ok, err = pcall(Ghosts.drive, gh, now)
            if not ok then
                Ghosts.status = "copy: " .. tostring(err)
                finishGhost(gh, false, "error")
            end
        end
    end
end
-- Inside the planning coroutine: wait until all jobs are done.
function Ghosts.waitAll(jobs, timeout, label)
    local t0 = os.clock()
    while true do
        local left = 0
        for _, j in jobs do
            if not j.done then
                left += 1
            end
        end
        if left == 0 then
            return true
        end
        if os.clock() - t0 > timeout then
            for _, j in jobs do
                if not j.done then
                    j.done, j.ok, j.why = true, false, "timed out"
                end
            end
            return false
        end
        Planner.status = ("%s (%d left)"):format(label or "Copies working", left)
        coroutine.yield()
    end
end
function Ghosts.setShown()
    for _, gh in Ghosts.list do
        for _, p in gh.parts do
            pcall(function()
                p.Transparency = Settings.ShowGhosts and 0.7 or 1
            end)
        end
    end
end

--// Flow \\--
-- One run of planning: measure, wait for moving parts' timing, plan, let the copies explore and check, plan again.
local Flow = { co = nil }
local function feetNow(B)
    local _, root = char()
    return root and root.Position - V3(0, B.rootOff, 0)
end
-- A copy jumps in place and runs a bit, to measure your jump and how fast you speed up on the real physics.
function Flow.calibrate(B)
    local _, root = char()
    local p = feetNow(B)
    local ctx = Planner.context(B, p - V3(60, 60, 60), p + V3(60, 60, 60))
    -- run where there's the most room
    local bestDir, bestLen = V3(0, 0, -1), -1
    for i = 0, 7 do
        local dir = V3(math.cos(i * math.pi / 4), 0, math.sin(i * math.pi / 4))
        local len = 0
        for k = 1, 6 do
            local q = p + dir * k * 2
            if Workspace:Raycast(q + V3(0, 1, 0), V3(0, -3, 0), ctx.solid) and not Workspace:Raycast(p + V3(0, B.colBot + 0.5, 0), dir * k * 2, ctx.solid)
                and not Hazards.body(q, B.H, ctx.hpad, ctx.hypad) then
                len = k
            else
                break
            end
        end
        if len > bestLen then
            bestDir, bestLen = dir, len
        end
    end
    local rec = { peak = 0 }
    local job = Ghosts.run({ prog = { kind = "calib", dir = bestDir }, p = p, yaw = yawOf(root.CFrame.LookVector), ctx = ctx, maxT = 3,
        onFrame = function(S, tau)
            rec.y0 = rec.y0 or S.p.Y
            if S.p.Y - rec.y0 > rec.peak then
                rec.peak = S.p.Y - rec.y0
            end
            if rec.walk == nil and S.grounded and rec.peak > 0.3 and tau > 0.2 then
                rec.walk = tau
            end
            if rec.walk and not rec.fast and flat(S.v).Magnitude >= B.s * 0.9 then
                rec.fast = tau - rec.walk
            end
        end })
    Ghosts.waitAll({ job }, 6, "Measuring your jump with a copy")
    if rec.peak > 0.5 then
        local cal = { v = math.sqrt(2 * B.g * rec.peak) }
        if bestLen >= 2 and rec.fast then
            cal.accel = math.clamp(B.s * 0.9 / math.max(rec.fast, 1 / 60), 20, 400)
        end
        Calib[B.key] = cal
        return true
    end
    return false
end
-- Copies try lots of free runs, jumps and turns; every landing that gets closer becomes a move.
function Flow.explore(info, steps)
    local B, ctx = info.body, info.ctx
    local froms = { info.startNode }
    if not steps then
        for _, n in info.frontier do
            if n ~= info.startNode and #froms < 3 then
                froms[#froms + 1] = n
            end
        end
    end
    local goalP = info.goal
    local modes = { { "none" }, { "now" }, { "none", 0.5 }, { "none", 0.9 }, { "now", 0.5 }, { "edge" }, { "hold" }, { "now", 0.9 } }
    if Settings.Glitches then
        modes[#modes + 1] = { "flick" }
    end
    local offs = { 0, 30, -30, 60, -60, 90, -90, 135, -135, 180 }
    local limit = math.max(Settings.MaxGhosts * 4, 12)
    local jobs = {}
    for _, off in offs do
        for _, mode in modes do
            for _, A in froms do
                if #jobs < limit then
                    local ap = A.p
                    local yaw = yawOf(unitOr(flat(goalP - ap), V3(0, 0, -1))) + math.rad(off)
                    local dir = yawLook(yaw)
                    local pr = { kind = "free", dir = dir, jump = mode[1], stop = mode[2], yaw = yaw }
                    local landings = {}
                    local job
                    job = Ghosts.run({ prog = pr, p = ap, yaw = yaw, ctx = ctx, maxT = 3,
                        onFrame = function(S, tau)
                            if S.grounded then
                                job.gAt = job.gAt or tau
                                if tau - job.gAt >= 0.12 and not job.noted then
                                    job.noted = true
                                    local last = landings[#landings]
                                    if (S.p - ap).Magnitude > 2.5 and (not last or (S.p - last.p).Magnitude > 2) then
                                        landings[#landings + 1] = { p = S.p, t = tau }
                                    end
                                end
                            else
                                job.gAt, job.noted = nil, false
                            end
                        end })
                    job.from, job.ap, job.pr, job.landings = A, ap, pr, landings
                    jobs[#jobs + 1] = job
                end
            end
        end
    end
    Ghosts.waitAll(jobs, 40, "Copies trying things")
    local added = 0
    local store = Planner.ghost
    for _, job in jobs do
        for _, L in job.landings do
            -- landings on moving parts depend on timing: those are the planner's job
            local fixed = Workspace:Raycast(L.p + V3(0, 1, 0), V3(0, -2, 0), ctx.solid) ~= nil
            if fixed and (L.p - goalP).Magnitude < (job.ap - goalP).Magnitude - 1.5 then
                local dup
                for _, e in store do
                    if (e.a - job.ap).Magnitude < 0.5 and (e.b - L.p).Magnitude < 2 then
                        dup = e
                        break
                    end
                end
                local prog = table.clone(job.pr)
                prog.endAt = L.t
                if dup then
                    if L.t < dup.cost then
                        dup.b, dup.cost, dup.prog = L.p, L.t, prog
                    end
                else
                    store[#store + 1] = { a = job.ap, b = L.p, prog = prog, cost = L.t }
                    added += 1
                end
            end
        end
    end
    while #store > 300 do
        table.remove(store, 1)
    end
    return added
end
-- Copies make every risky move first. Returns how many failed (those are left out from then on).
function Flow.verify(steps, info)
    local jobs = {}
    for _, st in steps do
        local e = st.edge
        if e.kind ~= "walk" and not e.ghost and not e.verified then
            local startAt = os.clock() + 0.2
            local skip = false
            if e.timed then
                local P = e.mover and e.mover.period
                if P then
                    startAt = e.depart
                    local now = os.clock() + 0.4
                    if startAt < now then
                        startAt += math.ceil((now - startAt) / P) * P
                    end
                elseif not (e.mover and e.mover.still) then
                    skip = true
                end
            end
            if not skip then
                local job = Ghosts.run({ prog = e.prog, p = Prog.at(st.from, startAt), yaw = e.yaw0, startAt = startAt, ctx = info.ctx,
                    maxT = e.cost + 1.5 })
                job.step = st
                jobs[#jobs + 1] = job
            end
        end
    end
    if #jobs == 0 then
        return 0
    end
    Ghosts.waitAll(jobs, 30, ("Copies checking %d moves"):format(#jobs))
    local bad = 0
    for _, job in jobs do
        local st = job.step
        local ok = job.ok and job.S and (Planner.arrived(job.S, st.to, job.S.t, 1.6, 1.0)
            or (st.to.m and job.S.grounded and Planner.onMover(job.S.p, st.to.m, job.S.t, 0)))
        if ok then
            st.edge.verified = true
        elseif job.why ~= "cancelled" and not (Ghosts.broken and job.why == Ghosts.broken) then
            bad += 1
            Planner.markBad(st.from, st.to, st.edge.kind)
            if job.stop then
                local sp = job.stop.p
                local fl = Workspace:Raycast(sp + V3(0, 0.5, 0), V3(0, -12, 0), info.ctx.solid)
                Unseen.add(sp, job.stop.d, info.ctx.B, fl and fl.Position.Y)
            end
            Flow.lastBad = ("%s %s"):format(st.edge.kind, job.why or "ended off")
        end
    end
    return bad
end
function Flow.body(mode, goal)
    local B = Body.measure()
    if not B then
        return nil, "No character"
    end
    if mode ~= "replan" and Settings.Ghosts and not B.calibrated and Ghosts.can() then
        if Flow.calibrate(B) then
            B = Body.measure()
        end
    end
    -- give moving parts near the way time to show their loop
    if Settings.Movers then
        local t0w = os.clock()
        while os.clock() - t0w < 12 do
            local p = feetNow(B)
            if not p then
                return nil, "No character"
            end
            local waiting = 0
            local lo = V3(math.min(p.X, goal.X), math.min(p.Y, goal.Y), math.min(p.Z, goal.Z)) - V3(40, 40, 40)
            local hi = V3(math.max(p.X, goal.X), math.max(p.Y, goal.Y), math.max(p.Z, goal.Z)) + V3(40, 40, 40)
            for _, mv in Movers.list do
                if mv.lo and mv.hi.X >= lo.X and mv.lo.X <= hi.X and mv.hi.Y >= lo.Y and mv.lo.Y <= hi.Y and mv.hi.Z >= lo.Z
                    and mv.lo.Z <= hi.Z and not Movers.known(mv) and os.clock() - mv.since < 14 then
                    waiting += 1
                end
            end
            if waiting == 0 then
                break
            end
            Planner.status = ("Watching %d moving part%s to learn its timing"):format(waiting, waiting == 1 and "" or "s")
            coroutine.yield()
        end
    end
    local verifyRounds, exploreRounds = 0, 0
    while true do
        local startPos = feetNow(B)
        if not startPos then
            return nil, "No character"
        end
        local steps, err, info = Planner.plan(startPos, goal, os.clock(), B)
        if info and Settings.Ghosts and Settings.GhostExplore and Ghosts.can() and exploreRounds < Settings.GhostRounds
            and (not steps or (Settings.Glitches and mode ~= "replan")) then
            exploreRounds += 1
            if Flow.explore(info, steps) > 0 then
                continue
            end
        end
        if not steps then
            return nil, err, info
        end
        if Settings.Ghosts and Settings.GhostVerify and Ghosts.can() and verifyRounds < 4 then
            local bad = Flow.verify(steps, info)
            if bad > 0 then
                verifyRounds += 1
                continue
            end
        end
        return steps, nil, info
    end
end
function Flow.start(mode, goal, done)
    Planner.busy = true
    Planner.status = "Planning"
    Flow.co = coroutine.create(function()
        local ok, steps, err, info = pcall(Flow.body, mode, goal)
        Flow.co = nil
        Planner.busy = false
        if not ok then
            done(nil, "Planner error: " .. tostring(steps))
        else
            done(steps, err, info)
        end
    end)
end
function Flow.cancel()
    Flow.co = nil
    Planner.busy = false
    Ghosts.clear()
end
function Flow.tick()
    local co = Flow.co
    if not co then
        return
    end
    Planner.sliceStart = os.clock()
    local ok, err = coroutine.resume(co)
    if not ok then
        Flow.co, Planner.busy = nil, false
        Planner.status = "Planner error: " .. tostring(err)
    end
end

-- Remaining time from step i on: the planned time, scaled by how the moves so far actually went.
local function stepTime(st)
    return st.edge.cost + (st.edge.wait or 0)
end
local function remaining(i)
    local t, done = 0, 0
    for k = 1, #(Run.steps or {}) do
        if k < i then
            done += stepTime(Run.steps[k])
        else
            t += stepTime(Run.steps[k])
        end
    end
    local moving = (os.clock() - (Run.loadAt or os.clock())) - (Run.waited or 0)
    local ratio = done > 0.8 and math.clamp(moving / done, 0.5, 1.5) or 0.9
    return t * ratio
end
local function restSpot(step)
    local e = step.edge
    return step.from and not step.from.m and not step.from.glitch and step.from.area >= 12 and not e.timed
        and e.kind ~= "flick" and e.kind ~= "ghost"
end
local function timedAhead(i)
    for k = i, #(Run.steps or {}) do
        if Run.steps[k].edge.timed then
            return true
        end
    end
    return false
end

function Run.stop(why)
    Run.token = (Run.token or 0) + 1
    if Planner.busy then
        Flow.cancel()
    end
    if Run.active then
        Run.active = false
        local _, _, hum = char()
        if hum then
            hum:Move(ZERO, false)
            hum.Jump = false
            hum.AutoRotate = true
        end
        controlsOff(false)
    end
    Run.status = why or "Stopped"
end
Cleanups[#Cleanups + 1] = function()
    Run.stop("Unloaded")
end

local function describe(steps, info)
    local kinds = {}
    for _, st in steps do
        local e = st.edge
        if e.glitch then
            kinds[e.kind == "flick" and "wall hops" or (e.kind == "ghost" and "moves the copies found" or "ledges")] = true
        end
        if e.curved then
            kinds["curved jumps"] = true
        end
        if e.timed then
            kinds["moving parts"] = true
        end
    end
    local list = {}
    for k in kinds do
        list[#list + 1] = k
    end
    table.sort(list)
    local text = ("Fastest: %.1f s, %d moves%s%s | %d spots, %d sims"):format(info.total, #steps,
        #list > 0 and (" using " .. table.concat(list, ", ")) or "",
        info.glitchT and info.plainT and info.usedGlitch and (" (%.1f s without)"):format(info.plainT) or "",
        info.nodes, info.sims or 0)
    if Settings.TargetTime > 0 and info.total > Settings.TargetTime + 0.05 then
        text ..= ("\nCan't make %.1f s%s"):format(Settings.TargetTime, Settings.Glitches and "" or ", try glitches")
    end
    return text
end

function Run.load(steps, info)
    Run.steps, Run.i, Run.info = steps, 1, info
    Run.body = info.body
    Run.rootOff = info.body.rootOff
    Run.env = { B = info.body, probe = info.ctx.env.probe, scale = 1 }
    Run.phase = "begin"
    Run.loadAt, Run.waited = os.clock(), 0
    Run.shift = {}
    Run.progressAt, Run.progressD = os.clock(), math.huge
end

function Run.replan(why)
    if not Dest.pos then
        return
    end
    Run.steps, Run.phase = nil, "planning"
    Run.status = why .. ", planning again"
    local token = Run.token
    Flow.start("replan", Dest.pos, function(steps, err, info)
        if not Run.active or token ~= Run.token then
            return
        end
        if not steps then
            Run.stop(err or "No way found")
            return
        end
        Run.planText = describe(steps, info)
        Run.load(steps, info)
    end)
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
    Flow.start(preview and "preview" or "start", Dest.pos, function(steps, err, info)
        if token ~= Run.token then
            return
        end
        if not steps then
            Run.status = err or "No way found"
            notify(Run.status, 4)
            return
        end
        Run.preview = steps
        Run.info = info
        Run.planText = describe(steps, info)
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

local function grounded(hum)
    return hum.FloorMaterial ~= Enum.Material.Air
end

function Run.fail(step, why)
    Planner.markBad(step.from, step.to, step.edge.kind)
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
        hum:Move(ZERO, false)
        return
    end
    local B = Run.body
    local now = os.clock()
    local st = Run.steps[Run.i]
    if not st then
        local took = now - Run.startedAt
        hum:Move(ZERO, false)
        hum.AutoRotate = true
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
    local S = Drive.state(root, hum, B.rootOff)
    local f = S.p

    -- fell well below this move: it failed
    local lowY = math.min(Prog.at(st.from, now).Y, Prog.at(st.to, now).Y)
    if f.Y < lowY - 10 then
        Run.fail(st, "Fell")
        return
    end

    if Run.phase == "begin" then
        Run.phase, Run.waitUntil = "approach", nil
        Run.progressAt, Run.progressD = now, math.huge
        Run.walkScale = 1
        if e.timed then
            -- moves with moving parts go at the right moment of the part's loop. Running late (planning took a
            -- while) moves the whole schedule for that loop length on by whole loops, once.
            local P = e.mover and e.mover.period
            local key = P and ("%.2f"):format(P) or "-"
            Run.shift = Run.shift or {}
            local tD = e.depart + (Run.shift[key] or 0)
            if now > tD + 0.05 then
                if P then
                    local k = math.ceil((now - tD) / P)
                    Run.shift[key] = (Run.shift[key] or 0) + k * P
                    tD += k * P
                elseif not (e.mover and e.mover.still) and now > tD + 0.3 then
                    Run.replan("Missed the timing of a moving part")
                    return
                end
            end
            Run.waitUntil = tD
        elseif Settings.TargetTime > 0 and not timedAhead(Run.i) then
            -- pacing toward the wanted time
            local slack = Settings.TargetTime - (now - Run.startedAt) - remaining(Run.i)
            if slack > 0.03 then
                local rests, isRest = 0, restSpot
                for k = Run.i, #Run.steps do
                    if restSpot(Run.steps[k]) then
                        rests += 1
                    end
                end
                if rests == 0 then
                    isRest = function(step)
                        return step.edge.kind == "walk" and not step.edge.glitch and not step.from.m and not step.edge.fullSpeed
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
                    local ek = Run.steps[k].edge
                    if ek.kind == "walk" and not ek.fullSpeed then
                        walkLeft += ek.cost
                    end
                end
                -- walking can only slow to 30%; whatever it can't absorb is waited out instead
                local walkExtra = math.min(slack * walkShare, walkLeft * (1 / 0.3 - 1))
                local waitExtra = slack - walkExtra
                if e.kind == "walk" and not e.fullSpeed and walkExtra > 0 and walkLeft > 0 then
                    Run.walkScale = math.clamp(walkLeft / (walkLeft + walkExtra), 0.3, 1)
                end
                if isRest(st) and waitExtra > 0.03 and grounded(hum) then
                    Run.waitUntil = now + waitExtra / math.max(rests, 1)
                    Run.waited += waitExtra / math.max(rests, 1)
                end
            end
        end
    end

    if Run.phase == "approach" then
        local Ap = Prog.at(st.from, now)
        local d = flat(Ap - f)
        if e.kind ~= "walk" and d.Magnitude > 0.7 then
            -- get onto the start of the move first
            if d.Magnitude < Run.progressD - 0.3 then
                Run.progressD, Run.progressAt = d.Magnitude, now
            elseif now - Run.progressAt > 2 then
                Run.fail(st, "Couldn't get to the start of a move")
                return
            end
            Drive.apply(root, hum, d.Unit * math.clamp(d.Magnitude / (B.s * 0.08), 0.3, 1), false, nil)
            Run.status = ("Move %d/%d: getting into place"):format(Run.i, #Run.steps)
            return
        end
        if Run.waitUntil and now < Run.waitUntil then
            -- wait here (walking along if it's on something that moves)
            local move = ZERO
            if st.from.m and d.Magnitude > 0.2 then
                move = d.Unit * math.clamp(d.Magnitude / (B.s * 0.1), 0, 1)
            end
            Drive.apply(root, hum, move, false, nil)
            Run.status = e.timed and ("Waiting %.1f s for the moving part"):format(Run.waitUntil - now)
                or ("Waiting %.1f s to make the time"):format(Run.waitUntil - now)
            return
        end
        Run.phase, Run.t0, Run.mem = "run", now, {}
        Run.progressAt, Run.progressD = now, math.huge
    end

    local tau = now - Run.t0
    Run.env.scale = Run.walkScale or 1
    local move, jump, yaw, status, why = Prog.ctrl(e.prog, S, tau, Run.mem, Run.env)
    if status == "done" then
        if Planner.arrived(S, st.to, now, 2.0, 1.5) or (st.to.m and S.grounded and Planner.onMover(S.p, st.to.m, now, 0)) then
            Run.i += 1
            Run.phase = "begin"
            hum:Move(ZERO, false)
        else
            Run.fail(st, ("Ended %.1f studs off"):format(flat(S.p - Prog.at(st.to, now)).Magnitude))
        end
        return
    elseif status == "fail" then
        Run.fail(st, why or "A move failed")
        return
    end
    if tau > e.cost * 2 + 2 / math.max(Run.walkScale or 1, 0.3) then
        Run.fail(st, "Took too long")
        return
    end
    if e.kind == "walk" then
        local dist = flat(Prog.at(st.to, now) - f).Magnitude
        if dist < Run.progressD - 0.4 then
            Run.progressD, Run.progressAt = dist, now
        elseif now - Run.progressAt > 2 then
            Run.fail(st, "Stuck")
            return
        end
    end
    Drive.apply(root, hum, move, jump, yaw)
    Run.status = ("Move %d/%d: %s  (%.1f s in)"):format(Run.i, #Run.steps, e.kind, now - Run.startedAt)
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
    -- the copies' no-bump links were to the old body
    if not Planner.busy then
        Ghosts.clear()
    end
    if Run.active and Run.waitRespawn then
        Run.waitRespawn = false
        task.wait(1)
        if Run.active then
            controlsOff(true)
            Ghosts.clear()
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
    truss = Color3.fromRGB(160, 255, 140), flick = Color3.fromRGB(255, 90, 200), ghost = Color3.fromRGB(190, 120, 255),
    timed = Color3.fromRGB(255, 130, 40),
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
    local function line(a, b, color)
        local sa, onA = screen(a)
        local sb, onB = screen(b)
        if onA and onB then
            local l = take("Line")
            if l then
                l.From, l.To, l.Color = sa, sb, color
            end
        end
    end
    local now = os.clock()
    local steps = Run.active and Run.steps or Run.preview
    if Settings.ShowPath and steps then
        local from = Run.active and Run.i or 1
        for k = from, #steps do
            local st = steps[k]
            local e = st.edge
            local color = e.timed and KIND_COLOR.timed or (e.glitch and KIND_COLOR[e.kind] or KIND_COLOR[e.kind]) or KIND_COLOR.walk
            local a = Prog.at(st.from, now) + V3(0, 0.3, 0)
            local b = Prog.at(st.to, now) + V3(0, 0.3, 0)
            local via = e.prog and e.prog.via and e.prog.via[1]
            if via then
                local vp = V3(via.X, math.max(a.Y, b.Y) + 1, via.Z)
                line(a, vp, color)
                line(vp, b, color)
            else
                line(a, b, color)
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
        for _, mv in Movers.list do
            if shown >= 60 then
                break
            end
            if mv.part.Parent and (mv.part.Position - here).Magnitude < 150 then
                local p, on = screen(mv.part.Position)
                if on then
                    local t = take("Text")
                    if t then
                        t.Position = p
                        t.Text = mv.period and ("moves, loop %.1f s"):format(mv.period) or (mv.still and "blinks" or "moves (timing...)")
                        t.Color = KIND_COLOR.timed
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
connect(RunService.Stepped, function()
    if not alive() then
        return
    end
    local ok, err = pcall(Ghosts.tick)
    if not ok then
        Frame.err = "copies: " .. tostring(err)
    end
end)
connect(RunService.Heartbeat, function()
    if not alive() then
        return
    end
    local ok, err = pcall(Movers.tick)
    if not ok then
        Frame.err = "watch: " .. tostring(err)
    end
    Flow.tick()
    ok, err = pcall(Draw.frame)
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
local function toggle(box, key, text, tip, after)
    return box:AddToggle(key, { Text = text, Default = Settings[key], Tooltip = tip, Callback = function(v)
        Settings[key] = v
        if after then
            after(v)
        end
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
    toggle(S, "ShowHazards", "Show hazards and moving parts")
    toggle(S, "ShowPath", "Show the path")
    local M = Tab:AddLeftGroupbox("Moving parts", "move")
    toggle(M, "Movers", "Ride moving platforms", "Times jumps onto and off moving parts and dodges moving hazards. Off: keeps away from anything that moves")
    slider(M, "WatchRadius", "Watch around me", 50, 600, 0, " studs")
    status(M, function()
        local timed, waiting = 0, 0
        for _, mv in Movers.list do
            if Movers.known(mv) then
                timed += 1
            else
                waiting += 1
            end
        end
        return ("%d moving parts timed, %d still being watched"):format(timed, waiting)
    end)
    local L = Tab:AddRightGroupbox("Deaths", "skull")
    toggle(L, "LearnDeaths", "Learn from deaths", "The part you touched right before dying is avoided from then on")
    toggle(L, "RetryOnDeath", "Try again after dying")
    button(L, "Forget what it learned", function()
        for k in Learned do
            Learned[k] = nil
        end
        table.clear(Planner.bad)
        table.clear(Planner.badPairs)
        table.clear(Planner.ghost)
        table.clear(Unseen.list)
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
        return ("%d parts learned as deadly, %d moves that failed, %d moves found by copies"):format(n, b, #Planner.ghost)
    end)
end

do
    local Tab = Window:AddTab("Glitches", "zap", "Faster ways, found by simulating")
    local G = Tab:AddLeftGroupbox("Glitches", "zap")
    toggle(G, "Glitches", "Use glitches", "Plans with glitches too and uses them when that's faster or needed for your time")
    toggle(G, "FlickHops", "Wall hops", "Turns into a wall at the top of each jump so it counts as floor and you jump again")
    slider(G, "MaxHops", "Most hops in a row", 1, 15, 0, "")
    toggle(G, "Ledges", "Ledge walking", "Stands with one corner on an edge to get around walls")
    slider(G, "LedgeOver", "How far off the edge", 0.2, 1.2, 1, " studs")
    status(G, function()
        local info = Run.info
        if not info then
            return "Plan something to see what glitches save"
        end
        return ("Without glitches: %s\nWith glitches: %s"):format(info.plainT and ("%.2f s"):format(info.plainT) or "no way",
            info.glitchT and ("%.2f s"):format(info.glitchT) or (Settings.Glitches and "no way" or "off"))
    end)
    local C = Tab:AddRightGroupbox("Copies of you", "users")
    toggle(C, "Ghosts", "Use copies of my avatar", "Local, invisible copies run on the game's real physics")
    toggle(C, "GhostVerify", "Check risky moves first", "A copy makes every jump, hop and ride before you do")
    toggle(C, "GhostExplore", "Let copies try everything", "When there's no way (or with glitches on), copies try runs, jumps and turns in every direction from where you are")
    slider(C, "GhostRounds", "Exploring rounds", 0, 5, 0, "")
    slider(C, "MaxGhosts", "Copies at once", 1, 24, 0, "")
    toggle(C, "ShowGhosts", "Show the copies", nil, Ghosts.setShown)
    button(C, "Measure my jump again", function()
        local _, _, hum = char()
        if hum then
            Calib[Body.key(hum, Workspace.Gravity)] = nil
        end
        notify("Measured again on the next plan", 2)
    end)
    status(C, function()
        local B = Body.measure()
        local busy = 0
        for _ in Ghosts.active do
            busy += 1
        end
        return ("%d copies (%d busy, %d waiting)%s%s%s"):format(#Ghosts.list, busy, #Ghosts.queue,
            B and B.calibrated and ("\nMeasured jump: %.1f studs/s"):format(B.v) or "",
            Ghosts.broken and ("\n" .. Ghosts.broken) or "", Flow.lastBad and ("\nLast move a copy failed: " .. Flow.lastBad) or "")
    end)
end

do
    local Tab = Window:AddTab("Search", "search", "How far and how fine")
    local S = Tab:AddLeftGroupbox("Search", "search")
    slider(S, "SearchRadius", "Search width", 40, 800, 0, " studs", "How far to the sides of the way it looks")
    slider(S, "SearchHeight", "Search height", 20, 500, 0, " studs")
    slider(S, "NodeSpacing", "Spot spacing", 1.5, 8, 1, " studs", "Smaller is more precise but slower to plan")
    slider(S, "MaxDrop", "Longest drop", 5, 200, 0, " studs")
    slider(S, "Thorough", "Curved jumps to try", 1, 3, 0, "", "How many ways around something in the way each jump tries")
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
