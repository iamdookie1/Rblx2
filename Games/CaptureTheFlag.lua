--// CAPTURE THE FLAG ----------------------------------------------------------------------------
-- [UPD] Capture the Flag! (game 10774343912) by Capture the Flag INC. Built on Vanta (Ui3 repo).
--
-- How the game works (from its own client code, CTF_Client and ReplicatedStorage.CTF):
--   Field     X < 0 is Blue's half, X > 0 Red's (CTF_Shared.HalfOf). The field is 360 x 150 studs; each team's
--             zone is the last 14 studs of its own half, where its flags stand (CTF_Flags, attributes Team and
--             Zone). You can only be caught on the other team's half and never inside their zone.
--   Scoring   Touch a flag standing in the enemy zone (4 studs) and the game grabs it for you (grabChecks ->
--             Action "Grab"). Carry it back over the middle line to score.
--   Catching  Touching an enemy on your half freezes them for 8 s (predictCatches -> Action "Hit"). Touching
--             a frozen teammate frees them (selfChecks -> Action "Rescue"). Space/click is the game's action:
--             a lunge (slide) on your half, a backdash on theirs (tryAction), or your loadout ability.
--   Moving    CTF_Move reads Humanoid.MoveDirection every frame and does the rest itself: speed, turning,
--             sprint (Shift), stamina, animations, the grab/catch/rescue checks. So everything here moves you
--             by giving the game input (the PlayerModule's move), never by setting your position, and uses the
--             game's own action/sprint/stamina functions. It looks and plays exactly like a person.
--   Server    Positions are sent from your client (CTF_Sync). The game's anti-cheat logs an average speed over
--             48 studs/s (sprint is 32), so the speed boost is capped well under that.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local Workspace = workspace
local LocalPlayer = Players.LocalPlayer

local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
if Genv.__CTFUnload then
    pcall(Genv.__CTFUnload)
end
Genv.__CTFRun = (Genv.__CTFRun or 0) + 1
local RUN = Genv.__CTFRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__CTFRun == RUN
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
    -- bot
    Bot = false, BotMode = "Auto", Caution = 0.35, ThreatReach = 12,
    -- helpers while you play yourself
    AutoLunge = true, AutoDodge = true, SteerAssist = true,
    -- movement
    InfStamina = true, AlwaysSprint = false, SpeedBoost = false, SpeedMult = 1.2,
    -- view
    ShowPath = true, EspPlayers = true, EspFlags = true, EspThreat = false,
    -- lobby
    AutoQueue = false, AutoVote = false, VoteMap = "", AutoRewards = true, RedeemCodes = true,
}

local Connections, Cleanups = {}, {}
local function connect(signal, fn)
    local c = signal:Connect(fn)
    Connections[#Connections + 1] = c
    return c
end
local function notify(text, seconds)
    pcall(Library.Notify, Library, { Title = "Capture the Flag", Content = text, Duration = seconds or 3 })
end
local V3 = Vector3.new
local function flat(v)
    return V3(v.X, 0, v.Z)
end

--// Game \\--
-- The game's own modules, and its client context (the table CTF_Client hands every module: doSlide, tryAction,
-- setSprint, addStamina, speedMul, cooldowns, canAct...). That one is found in memory.
local Game = { status = "Loading the game's modules" }
local CTF = ReplicatedStorage:WaitForChild("CTF", 20)
local Shared, Config, Remotes, State
if CTF then
    pcall(function()
        Shared = require(CTF:WaitForChild("CTF_Shared", 10))
        Config = Shared.Config
    end)
    Remotes = CTF:FindFirstChild("Remotes")
    State = CTF:FindFirstChild("State")
end
local HL = Shared and Shared.HalfLength or 180
local HW = Shared and Shared.HalfWidth or 75
local ZONE_IN = Shared and Shared.ZoneInner or 166
local SPRINT = Config and Config.Move.SprintSpeed or 32
local function clientModule(name)
    local ps = LocalPlayer:FindFirstChild("PlayerScripts")
    local cl = ps and ps:FindFirstChild("CTF_Client")
    local m = cl and cl:FindFirstChild(name)
    if not m then
        return nil
    end
    local ok, r = pcall(require, m)
    return ok and r or nil
end
local View = clientModule("View")
function Game.findCtx()
    if Game.ctx then
        return Game.ctx
    end
    if typeof(getgc) ~= "function" or os.clock() - (Game.ctxTry or -99) < 3 then
        return nil
    end
    Game.ctxTry = os.clock()
    local ok, list = pcall(getgc, true)
    if not ok or type(list) ~= "table" then
        return nil
    end
    for _, v in list do
        if type(v) == "table" and rawget(v, "doSlide") and rawget(v, "tryAction") and rawget(v, "setSprint") then
            Game.ctx = v
            return v
        end
    end
    return nil
end
function Game.remote(name)
    return Remotes and Remotes:FindFirstChild(name)
end
function Game.myTeam()
    return LocalPlayer:GetAttribute("Team") or LocalPlayer:GetAttribute("Tutorial")
end
function Game.enemyTeam()
    local t = Game.myTeam()
    return t and (t == "Blue" and "Red" or "Blue") or nil
end
function Game.phase()
    if LocalPlayer:GetAttribute("Tutorial") ~= nil then
        return "Playing"
    end
    return State and State:GetAttribute("Phase")
end
function Game.inLobby()
    return LocalPlayer:GetAttribute("Team") == nil and LocalPlayer:GetAttribute("Tutorial") == nil
end
function Game.char()
    local c = LocalPlayer.Character
    local hum = c and c:FindFirstChildOfClass("Humanoid")
    local root = c and c:FindFirstChild("HumanoidRootPart")
    if not (hum and root and hum.Health > 0) then
        return nil
    end
    return c, root, hum
end
function Game.halfOf(x)
    return x < 0 and "Blue" or "Red"
end
function Game.sign(team)
    return team == "Blue" and -1 or 1
end
-- inside team's zone (where its flags stand); nobody can be caught in there
function Game.inZone(team, p, pad)
    if Shared then
        return Shared.InZone(team, p, pad)
    end
    local x = p.X * Game.sign(team)
    pad = pad or 0
    return x >= ZONE_IN - pad and x <= HL + pad and math.abs(p.Z) <= HW + pad
end
function Game.characters()
    if View and View.characters then
        local ok, list = pcall(View.characters)
        if ok and type(list) == "table" then
            return list
        end
    end
    local out = {}
    for _, p in Players:GetPlayers() do
        if p.Character then
            out[#out + 1] = p.Character
        end
    end
    local bots = Workspace:FindFirstChild("CTF_Bots")
    for _, b in bots and bots:GetChildren() or {} do
        out[#out + 1] = b
    end
    return out
end
function Game.teamOf(c)
    if View and View.teamOf then
        local ok, t = pcall(View.teamOf, c)
        if ok then
            return t
        end
    end
    local p = Players:GetPlayerFromCharacter(c)
    return (p and p:GetAttribute("Team")) or c:GetAttribute("Team")
end
function Game.now()
    return Workspace:GetServerTimeNow()
end

-- Everyone on the field, with a velocity measured from how they move (their parts are moved by the sync, so
-- their own velocity isn't always set).
local People = { list = {}, last = {} }
function People.update(dt)
    local me = LocalPlayer.Character
    local my = Game.myTeam()
    local now = Game.now()
    local list = {}
    local seen = {}
    for _, c in Game.characters() do
        local root = c ~= me and c:FindFirstChild("HumanoidRootPart")
        if root then
            local p = root.Position
            local prev = People.last[c]
            local vel = prev and prev.vel or Vector3.zero
            if prev and dt > 0 then
                local inst = flat(p - prev.pos) / dt
                if inst.Magnitude < 150 then
                    vel = vel:Lerp(inst, math.min(1, dt * 12))
                end
            end
            People.last[c] = { pos = p, vel = vel }
            seen[c] = true
            local team = Game.teamOf(c)
            list[#list + 1] = {
                char = c, root = root, pos = p, vel = vel, team = team, ally = team ~= nil and team == my,
                frozen = c:GetAttribute("Frozen") == true, carrying = c:GetAttribute("Carrying") == true,
                stumble = math.max(0, (c:GetAttribute("StumbleUntil") or 0) - now),
                frozenLeft = math.max(0, (c:GetAttribute("FrozenUntil") or 0) - now),
                sliding = (c:GetAttribute("SlideUntil") or 0) > now,
            }
        end
    end
    for c in People.last do
        if not seen[c] then
            People.last[c] = nil
        end
    end
    People.list = list
end

-- Flags you can take: standing (anchored) in the enemy zone. Yours that they took stand there too.
function Game.flags()
    local enemy = Game.enemyTeam()
    local out = {}
    local yard = LocalPlayer:GetAttribute("Tutorial") ~= nil and Workspace:FindFirstChild("CTF_YardFlags") or Workspace:FindFirstChild("CTF_Flags")
    for _, f in yard and yard:GetChildren() or {} do
        local pp = f:IsA("Model") and f.PrimaryPart
        if pp and pp.Anchored and f:GetAttribute("Zone") == enemy then
            local ok, piv = pcall(f.GetPivot, f)
            if ok then
                out[#out + 1] = { model = f, pos = piv.Position, mine = f:GetAttribute("Team") ~= enemy }
            end
        end
    end
    return out
end

--// Planner \\--
-- A grid over the field. Every cell has a cost in seconds: the time to run there, plus a penalty wherever an
-- enemy could get to you before you're through (only where they can catch you: their half, outside their
-- zone). Dijkstra from you gives the safest way to every flag, and a second search from each of the best flags
-- the safest way back over the middle line. Each cell's "earliest defender" time is worked out once per plan,
-- so a search is a few thousand cheap steps.
local Plan = { cell = 6, status = "Idle", route = nil, planAt2 = 0, fieldAt = -1 }
local CX, CZ, HALF = {}, {}, {}
do
    local c = Plan.cell
    Plan.x0, Plan.z0 = -HL + 3, -HW + 3
    Plan.nx = math.floor((2 * HL - 6) / c) + 1
    Plan.nz = math.floor((2 * HW - 6) / c) + 1
    Plan.n = Plan.nx * Plan.nz
    for i = 1, Plan.n do
        local ix = (i - 1) % Plan.nx
        local iz = (i - 1 - ix) // Plan.nx
        CX[i], CZ[i] = Plan.x0 + ix * c, Plan.z0 + iz * c
        HALF[i] = CX[i] < 0 and "Blue" or "Red"
    end
end
local function cellOf(p)
    local ix = math.clamp(math.floor((p.X - Plan.x0) / Plan.cell + 0.5), 0, Plan.nx - 1)
    local iz = math.clamp(math.floor((p.Z - Plan.z0) / Plan.cell + 0.5), 0, Plan.nz - 1)
    return iz * Plan.nx + ix + 1
end
local function cellPos(i)
    return V3(CX[i], 0, CZ[i])
end
-- when enemy e could be on p (seconds from now): run there, minus how far a lunge reaches
local function threatTime(e, p)
    local d = flat(p - e.pos).Magnitude - Settings.ThreatReach
    return math.max(0, d) / SPRINT + 0.2 + e.stumble
end
function Plan.threats()
    local out = {}
    for _, e in People.list do
        if not e.ally and e.team ~= nil and not e.frozen then
            out[#out + 1] = e
        end
    end
    return out
end
-- ARR[i]: the earliest any defender can be on cell i (huge where you can't be caught). Rebuilt at most 10x/s.
local ARR = table.create(Plan.n, math.huge)
function Plan.field()
    local now = os.clock()
    local enemy = Game.enemyTeam()
    if now - Plan.fieldAt < 0.1 and Plan.fieldTeam == enemy then
        return ARR
    end
    Plan.fieldAt, Plan.fieldTeam = now, enemy
    local threats = Plan.threats()
    local reach, sx, sz, add = Settings.ThreatReach, {}, {}, {}
    for k, e in threats do
        sx[k], sz[k], add[k] = e.pos.X, e.pos.Z, 0.2 + e.stumble
    end
    local sign = Game.sign(enemy or "Red")
    local n = #threats
    for i = 1, Plan.n do
        local x, z = CX[i], CZ[i]
        if enemy and HALF[i] == enemy and x * sign < ZONE_IN and n > 0 then
            local best = math.huge
            for k = 1, n do
                local dx, dz = x - sx[k], z - sz[k]
                local t = math.max(0, math.sqrt(dx * dx + dz * dz) - reach) / SPRINT + add[k]
                if t < best then
                    best = t
                end
            end
            ARR[i] = best
        else
            ARR[i] = math.huge
        end
    end
    return ARR
end
-- seconds of danger for being on p at time t (0 where you can't be caught)
function Plan.dangerAt(p, t)
    local late = t + Settings.Caution - ARR[cellOf(p)]
    return late > 0 and math.min(late, 3) * 6 or 0
end
local DX = { 1, -1, 0, 0, 1, 1, -1, -1 }
local DZ = { 0, 0, 1, -1, 1, -1, 1, -1 }
local DW = { 1, 1, 1, 1, 1.4142, 1.4142, 1.4142, 1.4142 }
-- Dijkstra from start (at time t0). goal(i) ends it early. Returns cost, time and parent arrays.
function Plan.search(start, t0, speed, goal)
    local N, nx, nz = Plan.n, Plan.nx, Plan.nz
    local cost, time, parent, done = table.create(N, math.huge), table.create(N, 0), table.create(N, 0), table.create(N, false)
    local caution = Settings.Caution
    local hc, hi, size = {}, {}, 1
    hc[1], hi[1] = 0, start
    cost[start], time[start] = 0, t0
    local base = Plan.cell / speed
    while size > 0 do
        -- pop
        local i, ci = hi[1], hc[1]
        local lc, li = hc[size], hi[size]
        hc[size], hi[size] = nil, nil
        size -= 1
        if size > 0 then
            local n = 1
            while true do
                local l = n * 2
                if l > size then
                    break
                end
                if l + 1 <= size and hc[l + 1] < hc[l] then
                    l += 1
                end
                if hc[l] >= lc then
                    break
                end
                hc[n], hi[n] = hc[l], hi[l]
                n = l
            end
            hc[n], hi[n] = lc, li
        end
        if not done[i] and ci <= cost[i] then
            done[i] = true
            if goal and goal(i) then
                return cost, time, parent, i
            end
            local ix = (i - 1) % nx
            local iz = (i - 1 - ix) // nx
            local ti = time[i]
            for d = 1, 8 do
                local jx, jz = ix + DX[d], iz + DZ[d]
                if jx >= 0 and jx < nx and jz >= 0 and jz < nz then
                    local j = jz * nx + jx + 1
                    if not done[j] then
                        local step = base * DW[d]
                        local t = ti + step
                        local late = t + caution - ARR[j]
                        local c = ci + step
                        if late > 0 then
                            c += (late < 3 and late or 3) * 6 * step
                        end
                        if c < cost[j] then
                            cost[j], time[j], parent[j] = c, t, i
                            -- push
                            size += 1
                            local n = size
                            while n > 1 do
                                local p = n // 2
                                if hc[p] <= c then
                                    break
                                end
                                hc[n], hi[n] = hc[p], hi[p]
                                n = p
                            end
                            hc[n], hi[n] = c, j
                        end
                    end
                end
            end
        end
    end
    return cost, time, parent, nil
end
local function trace(parent, last, finalPos)
    local cells = {}
    local i = last
    while i and i ~= 0 do
        cells[#cells + 1] = i
        i = parent[i]
    end
    local pts = table.create(#cells + 1)
    for k = #cells, 1, -1 do
        pts[#pts + 1] = cellPos(cells[k])
    end
    if finalPos then
        pts[#pts + 1] = flat(finalPos)
    end
    return pts
end
-- How many seconds before you a defender could be on the worst spot of a path (below 0: you're always
-- through first).
function Plan.lateness(path, t0, speed)
    local worst, t = -math.huge, t0
    if not path then
        return worst, t
    end
    for i = 2, #path do
        local p = path[i]
        t += flat(p - path[i - 1]).Magnitude / speed
        local a = ARR[cellOf(p)]
        if a < math.huge then
            worst = math.max(worst, t - a)
        end
    end
    return worst, t
end
local function runSpeed()
    return SPRINT * (Settings.SpeedBoost and math.clamp(Settings.SpeedMult, 1, 1.45) or 1)
end
-- The best run: to a flag and back over the middle, or (carrying) straight back.
function Plan.run(fromPos)
    local my = Game.myTeam()
    if not my then
        return nil
    end
    Plan.field()
    local speed = runSpeed()
    local start = cellOf(fromPos)
    local homeSide = Game.sign(my)
    local function home(i)
        return CX[i] * homeSide > 2
    end
    local carrying = LocalPlayer.Character and LocalPlayer.Character:GetAttribute("Carrying")
    if carrying then
        local cost, time, parent, last = Plan.search(start, 0, speed, home)
        if not last then
            return nil
        end
        local back = trace(parent, last)
        return { back = back, cost = cost[last], time = time[last], late = (Plan.lateness(back, 0, speed)) }
    end
    local flags = Game.flags()
    if #flags == 0 then
        return nil
    end
    local cost, time, parent = Plan.search(start, 0, speed)
    table.sort(flags, function(a, b)
        return cost[cellOf(a.pos)] < cost[cellOf(b.pos)]
    end)
    local best
    for k = 1, math.min(3, #flags) do
        local f = flags[k]
        local fi = cellOf(f.pos)
        if cost[fi] < math.huge and (not best or cost[fi] < best.cost) then
            local c2, t2, p2, last = Plan.search(fi, time[fi] + 0.2, speed, home)
            if last then
                local total = cost[fi] + c2[last]
                if not best or total < best.cost then
                    best = { flag = f, cost = total, time = t2[last], there = trace(parent, fi, f.pos), back = trace(p2, last), tThere = time[fi] }
                end
            end
        end
    end
    if best then
        local l1, t1 = Plan.lateness(best.there, 0, speed)
        local l2 = Plan.lateness(best.back, t1 + 0.2, speed)
        best.late = math.max(l1, l2)
    end
    return best
end
-- The safest way to a spot (a frozen teammate) and how long and risky it is.
function Plan.to(fromPos, goalPos)
    Plan.field()
    local speed = runSpeed()
    local gi = cellOf(goalPos)
    local cost, time, parent, last = Plan.search(cellOf(fromPos), 0, speed, function(i)
        return i == gi
    end)
    if not last then
        return nil
    end
    local there = trace(parent, last, goalPos)
    return { there = there, cost = cost[last], time = time[last], late = (Plan.lateness(there, 0, speed)) }
end

--// Moving through the game's own controls \\--
-- The PlayerModule's move function is where your keys / thumbstick become Humanoid.MoveDirection, which the
-- game's CTF_Move reads. When the bot or a helper steers, that direction is swapped for its own.
local Steer = { dir = nil, controls = nil, orig = nil }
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
-- no PlayerModule hook: give the humanoid the direction right after the controls do
RunService:BindToRenderStep("__ctf_steer", Enum.RenderPriority.Input.Value, function()
    if Steer.dir and not Steer.controls then
        local _, _, hum = Game.char()
        if hum then
            hum:Move(Steer.dir, false)
        end
    end
end)
table.insert(Cleanups, function()
    pcall(RunService.UnbindFromRenderStep, RunService, "__ctf_steer")
end)
-- The game's action (Space): lunge on your half, backdash on theirs, or your loadout ability.
function Game.action()
    local ctx = Game.findCtx()
    if ctx then
        if ctx.canAct and not ctx.canAct(false) then
            return false
        end
        local ok = pcall(ctx.tryAction)
        return ok
    end
    if typeof(keypress) == "function" then
        pcall(keypress, 0x20)
        task.delay(0.05, function()
            pcall(keyrelease, 0x20)
        end)
        return true
    end
    return false
end
function Game.cooldown(kind)
    local ctx = Game.ctx
    if ctx and ctx.cooldowns then
        local ok, cd = pcall(ctx.cooldowns)
        if ok and type(cd) == "table" then
            return cd[kind] or 0
        end
    end
    return 0
end

--// Movement \\--
local Bot
local Move = { sprinting = false, speedHooked = false }
function Move.step()
    local ctx = Game.findCtx()
    if not ctx then
        return
    end
    if Settings.InfStamina and ctx.addStamina then
        pcall(ctx.addStamina, 1000)
    end
    local sprint = Settings.AlwaysSprint or (Settings.Bot and Bot and Bot.active)
    if sprint ~= Move.sprinting and ctx.setSprint then
        Move.sprinting = sprint
        pcall(ctx.setSprint, sprint, false)
    end
    -- the game multiplies its own walk / sprint speed by speedMul (perks use it): the boost goes in there
    if not Move.speedHooked then
        Move.speedHooked = true
        local orig = rawget(ctx, "speedMul")
        Move.origSpeedMul = orig
        ctx.speedMul = function(sprinting)
            local base = 1
            if orig then
                local ok, v = pcall(orig, sprinting)
                base = ok and type(v) == "number" and v or 1
            end
            if Settings.SpeedBoost and alive() then
                base *= math.clamp(Settings.SpeedMult, 1, 1.45)
            end
            return base
        end
        table.insert(Cleanups, function()
            ctx.speedMul = Move.origSpeedMul
            pcall(ctx.setSprint, false, false)
        end)
    end
end

--// Bot \\--
-- Auto: carrying -> home; an enemy you can catch on your half -> chase and lunge; a frozen teammate you can
-- get to safely -> rescue; otherwise the safest flag run, or wait at the line for an opening.
-- Attack only does flag runs (and rescues on the way), Defend only guards your half.
Bot = { active = false, status = "Off", path = nil, pathAt = 0, idx = 1, goal = nil, planAt = 0 }
local function aimAlong(path, pos)
    -- the point a little ahead on the path
    local best, bestD = 1, math.huge
    for i = math.max(1, Bot.idx - 2), math.min(#path, Bot.idx + 12) do
        local d = flat(path[i] - pos).Magnitude
        if d < bestD then
            best, bestD = i, d
        end
    end
    Bot.idx = best
    local target = path[math.min(#path, best + 2)]
    if #path - best <= 2 then
        target = path[#path]
    end
    return target
end
local function chaseTarget(root, my)
    local best, bestT
    for _, e in People.list do
        if not e.ally and e.team and not e.frozen and Game.halfOf(e.pos.X) == my and not Game.inZone(my, e.pos) then
            local t = flat(e.pos - root.Position).Magnitude / SPRINT - (e.carrying and 3 or 0)
            if not bestT or t < bestT then
                best, bestT = e, t
            end
        end
    end
    return best, bestT
end
local function rescueTarget(root)
    local best, bestScore
    for _, e in People.list do
        if e.ally and e.frozen then
            local r = Plan.to(root.Position, e.pos)
            if r and r.time + 0.4 < e.frozenLeft and r.late < -0.3 then
                local score = r.cost
                if not bestScore or score < bestScore then
                    best, bestScore = { who = e, route = r }, score
                end
            end
        end
    end
    return best
end
function Bot.decide(root, now)
    local my, enemy = Game.myTeam(), Game.enemyTeam()
    local carrying = LocalPlayer.Character:GetAttribute("Carrying")
    local mode = Settings.BotMode
    if carrying then
        local r = Plan.run(root.Position)
        Plan.route = r
        return { kind = "home", path = r and r.back, label = "Bringing a flag home" }
    end
    if mode ~= "Attack" then
        local e, t = chaseTarget(root, my)
        if e and (mode == "Defend" or e.carrying or t < 2.2) then
            return { kind = "chase", enemy = e, label = (e.carrying and "Stopping their flag carrier: " or "Chasing ") .. e.char.Name }
        end
    end
    if mode ~= "Defend" then
        local res = rescueTarget(root)
        if res then
            Plan.route = { there = res.route.there }
            return { kind = "rescue", path = res.route.there, label = "Freeing " .. res.who.char.Name }
        end
        local r = Plan.run(root.Position)
        Plan.route = r
        if r then
            -- every way is covered right now: wait at the line opposite the best lane for a few seconds (they
            -- move, chase someone else, get frozen), then go anyway and let the dodge handle it
            local onMine = Game.halfOf(root.Position.X) == my
            if r.late > 0.4 and onMine and Bot.waitSince and now - Bot.waitSince < 5 then
                local lane = r.there and r.there[math.min(#r.there, 8)] or root.Position
                return { kind = "wait", spot = V3(Game.sign(my) * 6, 0, lane.Z), label = "Waiting at the line for an opening" }
            end
            if r.late > 0.4 and onMine and not Bot.waitSince then
                Bot.waitSince = now
                return Bot.decide(root, now)
            end
            if r.late <= 0.4 or not onMine then
                Bot.waitSince = nil
            end
            return { kind = "run", path = r.there, label = ("Going for a flag (%.1f s there and back)"):format(r.time) }
        end
    end
    -- guard: between your zone and the closest enemy
    local close
    for _, e in People.list do
        if not e.ally and e.team and not e.frozen and (not close or math.abs(e.pos.X) < math.abs(close.pos.X)) then
            close = e
        end
    end
    local z = close and math.clamp(close.pos.Z, -HW + 5, HW - 5) or 0
    return { kind = "wait", spot = V3(Game.sign(my) * (HL * 0.45), 0, z), label = "Guarding your half" }
end
function Bot.step(dt)
    Bot.active = false
    if not Settings.Bot then
        Bot.status = "Off"
        return nil
    end
    local c, root, hum = Game.char()
    local phase = Game.phase()
    if not c or Game.inLobby() then
        Bot.status = Game.inLobby() and "In the lobby" or "Waiting for your character"
        return nil
    end
    if phase ~= "Playing" then
        Bot.status = "Waiting for the round (" .. tostring(phase) .. ")"
        return nil
    end
    if c:GetAttribute("Frozen") then
        Bot.status = "Frozen: waiting for a teammate"
        return nil
    end
    Bot.active = true
    local now = os.clock()
    if now - Bot.planAt > 0.2 or not Bot.goal then
        Bot.planAt = now
        local ok, g = pcall(Bot.decide, root, now)
        if ok and g then
            if not Bot.goal or g.kind ~= Bot.goal.kind or g.path ~= Bot.goal.path then
                Bot.idx = 1
            end
            Bot.goal = g
        elseif not ok then
            Bot.status = "Plan error: " .. tostring(g)
        end
    end
    local g = Bot.goal
    if not g then
        return nil
    end
    Bot.status = g.label or g.kind
    local pos = root.Position
    local target
    if g.kind == "chase" then
        local e = g.enemy
        if not e.root.Parent or e.char:GetAttribute("Frozen") then
            Bot.goal = nil
            return nil
        end
        local d = flat(e.root.Position - pos).Magnitude
        local lead = math.clamp(d / 45, 0, 0.6)
        target = e.root.Position + (People.last[e.char] and People.last[e.char].vel or Vector3.zero) * lead
        -- they're safe in your zone: wait on its edge instead of running in after them
        local my = Game.myTeam()
        if Game.inZone(my, target, 1) then
            target = V3(Game.sign(my) * (ZONE_IN - 3), 0, target.Z)
        end
    elseif g.path and #g.path > 0 then
        target = aimAlong(g.path, pos)
    elseif g.spot then
        target = g.spot
    end
    if not target then
        return nil
    end
    local d = flat(target - pos)
    if d.Magnitude < 1.5 and g.kind == "wait" then
        return Vector3.zero
    end
    return d.Magnitude > 0.05 and d.Unit or nil
end

--// Helpers while you play \\--
local Assist = { lungeAt = 0, dodgeAt = 0 }
-- lunge at an enemy you can catch who's right in front of where you're running
function Assist.lunge(root, my)
    if Game.cooldown("Catch") > 0 or os.clock() - Assist.lungeAt < 0.3 then
        return
    end
    if Game.halfOf(root.Position.X) ~= my then
        return
    end
    local vel = flat(root.AssemblyLinearVelocity)
    local speed = vel.Magnitude
    if speed < 6 then
        return
    end
    local reach = (Shared and Shared.SlideDistance and Shared.SlideDistance(speed) or 14) * 0.85 + 2
    for _, e in People.list do
        if not e.ally and e.team and not e.frozen and Game.halfOf(e.pos.X) == my and not Game.inZone(my, e.pos) then
            local to = flat(e.pos + e.vel * 0.15 - root.Position)
            if to.Magnitude <= reach and to.Magnitude > 2.5 and vel.Unit:Dot(to.Unit) > 0.95 then
                Assist.lungeAt = os.clock()
                Game.action()
                return
            end
        end
    end
end
-- backdash away from an enemy about to catch you on their half (they have to be in front: it dashes back)
function Assist.dodge(root, enemy)
    if Game.cooldown("Dash") > 0 or os.clock() - Assist.dodgeAt < 0.3 then
        return
    end
    local p = root.Position
    if Game.halfOf(p.X) ~= enemy or Game.inZone(enemy, p) then
        return
    end
    local vel = flat(root.AssemblyLinearVelocity)
    local facing = vel.Magnitude > 2 and vel.Unit or flat(root.CFrame.LookVector).Unit
    for _, e in People.list do
        if not e.ally and e.team and not e.frozen and e.stumble <= 0 then
            local rel = flat(e.pos - p)
            local dist = rel.Magnitude
            if dist < 13 and dist > 0.1 then
                local closing = -(e.vel - vel):Dot(rel.Unit)
                local ttc = closing > 0.5 and (dist - 4) / closing or math.huge
                if (ttc < 0.55 or e.sliding) and facing:Dot(rel.Unit) > math.cos(math.rad(100)) then
                    Assist.dodgeAt = os.clock()
                    Game.action()
                    return
                end
            end
        end
    end
end
-- steer the last few studs into a flag you can grab or a frozen teammate you can free
function Assist.steer(root, my, enemy)
    local p = root.Position
    local best, bestD
    if Game.inZone(enemy, p, 6) and not LocalPlayer.Character:GetAttribute("Carrying") then
        for _, f in Game.flags() do
            local d = flat(f.pos - p).Magnitude
            if d < 12 and (not bestD or d < bestD) then
                best, bestD = f.pos, d
            end
        end
    end
    for _, e in People.list do
        if e.ally and e.frozen then
            local d = flat(e.pos - p).Magnitude
            if d < 10 and Plan.dangerAt(e.pos, d / SPRINT) < 0.5 and (not bestD or d < bestD) then
                best, bestD = e.pos, d
            end
        end
    end
    if best and bestD > 1 then
        return flat(best - p).Unit
    end
    return nil
end

--// ESP + route view \\--
local Gui = Instance.new("Folder")
Gui.Name = "ctf_view"
pcall(function()
    Gui.Parent = (typeof(gethui) == "function" and gethui()) or game:GetService("CoreGui")
end)
if not Gui.Parent then
    Gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
end
table.insert(Cleanups, function()
    Gui:Destroy()
end)
local World = Instance.new("Folder")
World.Name = "ctf_route"
World.Parent = Workspace.CurrentCamera
table.insert(Cleanups, function()
    World:Destroy()
end)
local Esp = { tags = {}, flags = {}, rings = {} }
local ALLY, ENEMY, CARRY, FROZEN = Color3.fromRGB(90, 235, 125), Color3.fromRGB(255, 72, 64), Color3.fromRGB(255, 200, 40), Color3.fromRGB(175, 238, 255)
local function tag(c)
    local t = Esp.tags[c]
    if t and t.gui.Parent then
        return t
    end
    local bb = Instance.new("BillboardGui")
    bb.Name = "ctf_tag"
    bb.Size = UDim2.fromOffset(170, 34)
    bb.StudsOffset = V3(0, 3.6, 0)
    bb.AlwaysOnTop = true
    bb.MaxDistance = 600
    local l = Instance.new("TextLabel")
    l.Size = UDim2.fromScale(1, 1)
    l.BackgroundTransparency = 1
    l.TextStrokeTransparency = 0.4
    l.Font = Enum.Font.GothamBold
    l.TextSize = 13
    l.Parent = bb
    bb.Parent = Gui
    t = { gui = bb, label = l }
    Esp.tags[c] = t
    return t
end
function Esp.step()
    local seen = {}
    if Settings.EspPlayers and not Game.inLobby() then
        local _, root = Game.char()
        for _, e in People.list do
            if e.team then
                seen[e.char] = true
                local t = tag(e.char)
                t.gui.Adornee = e.root
                local bits = { e.char.Name }
                if e.carrying then
                    bits[#bits + 1] = "FLAG"
                end
                if e.frozen then
                    bits[#bits + 1] = ("frozen %.1fs"):format(e.frozenLeft)
                end
                local perk = e.char:GetAttribute("Perk")
                if type(perk) == "string" and perk ~= "" then
                    bits[#bits + 1] = perk
                end
                if root then
                    bits[#bits + 1] = math.floor(flat(e.pos - root.Position).Magnitude) .. "m"
                end
                t.label.Text = table.concat(bits, " · ")
                t.label.TextColor3 = e.carrying and CARRY or e.frozen and FROZEN or e.ally and ALLY or ENEMY
            end
        end
    end
    for c, t in Esp.tags do
        if not seen[c] then
            t.gui:Destroy()
            Esp.tags[c] = nil
        end
    end
    -- flags: gold = theirs to take, blue = yours to take back
    local fseen = {}
    if Settings.EspFlags and not Game.inLobby() then
        for _, f in Game.flags() do
            fseen[f.model] = true
            local h = Esp.flags[f.model]
            if not (h and h.Parent) then
                h = Instance.new("Highlight")
                h.FillTransparency = 0.45
                h.OutlineTransparency = 0
                h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
                h.Adornee = f.model
                h.Parent = Gui
                Esp.flags[f.model] = h
            end
            h.FillColor = f.mine and FROZEN or CARRY
            h.OutlineColor = h.FillColor
        end
    end
    for m, h in Esp.flags do
        if not fseen[m] then
            h:Destroy()
            Esp.flags[m] = nil
        end
    end
    -- how far each enemy can reach you before you're past (on their half)
    local rseen = {}
    if Settings.EspThreat and not Game.inLobby() then
        local enemy = Game.enemyTeam()
        for _, e in People.list do
            if not e.ally and e.team and not e.frozen and Game.halfOf(e.pos.X) == enemy then
                rseen[e.char] = true
                local r = Esp.rings[e.char]
                if not (r and r.Parent) then
                    r = Instance.new("Part")
                    r.Shape = Enum.PartType.Cylinder
                    r.Anchored, r.CanCollide, r.CanQuery, r.CanTouch, r.CastShadow = true, false, false, false, false
                    r.Material = Enum.Material.ForceField
                    r.Color = ENEMY
                    r.Transparency = 0.5
                    r.Parent = World
                    Esp.rings[e.char] = r
                end
                local d = Settings.ThreatReach * 2
                r.Size = V3(0.2, d, d)
                r.CFrame = CFrame.new(e.pos.X, 0.3, e.pos.Z) * CFrame.Angles(0, 0, math.rad(90))
            end
        end
    end
    for c, r in Esp.rings do
        if not rseen[c] then
            r:Destroy()
            Esp.rings[c] = nil
        end
    end
end
-- the route: green to the flag, gold back home, red where it's risky
local Route = { pool = {}, used = 0 }
local function seg(a, b, color)
    Route.used += 1
    local p = Route.pool[Route.used]
    if not p then
        p = Instance.new("Part")
        p.Anchored, p.CanCollide, p.CanQuery, p.CanTouch, p.CastShadow = true, false, false, false, false
        p.Material = Enum.Material.Neon
        p.Parent = World
        Route.pool[Route.used] = p
    end
    local len = (b - a).Magnitude
    p.Size = V3(0.5, 0.15, len + 0.5)
    p.CFrame = CFrame.lookAt((a + b) / 2, b)
    p.Color = color
    p.Transparency = 0.25
end
local function drawPath(path, color, t0)
    if not path or #path < 2 then
        return
    end
    local y = 0.4
    local t = t0 or 0
    local step = 3
    for i = 1, #path - 1, step do
        local a, b = path[i], path[math.min(#path, i + step)]
        t += flat(b - a).Magnitude / SPRINT
        local risky = Plan.dangerAt(b, t) > 0.5
        seg(V3(a.X, y, a.Z), V3(b.X, y, b.Z), risky and ENEMY or color)
    end
end
function Route.draw()
    Route.used = 0
    local r = Plan.route
    if Settings.ShowPath and r and not Game.inLobby() then
        Plan.field()
        drawPath(r.there, ALLY, 0)
        drawPath(r.back, CARRY, r.tThere or 0)
    end
    for i = Route.used + 1, #Route.pool do
        Route.pool[i].Transparency = 1
    end
end

--// Lobby \\--
local Lobby = { queueAt = -math.huge, voted = nil, rewardsAt = -math.huge, status = "" }
local function shop(...)
    local r = Game.remote("Shop")
    if not r then
        return nil
    end
    local ok, res = pcall(r.InvokeServer, r, ...)
    return ok and res or nil
end
function Lobby.step()
    local now = os.clock()
    local action = Game.remote("Action")
    if Settings.AutoQueue and action and Game.inLobby() and not LocalPlayer:GetAttribute("Queued") and now - Lobby.queueAt > 4 then
        Lobby.queueAt = now
        action:FireServer("Play")
    end
    if Settings.AutoVote and action and State and State:GetAttribute("VoteOpen") == true and Game.inLobby() then
        local map = Settings.VoteMap ~= "" and Settings.VoteMap or (Config and Config.Themes and Config.Themes.Order and Config.Themes.Order[1])
        if map and Lobby.voted ~= map then
            Lobby.voted = map
            action:FireServer("Vote", map)
        end
    elseif State and State:GetAttribute("VoteOpen") ~= true then
        Lobby.voted = nil
    end
    if Settings.AutoRewards and Game.inLobby() and now - Lobby.rewardsAt > 60 then
        Lobby.rewardsAt = now
        task.spawn(Lobby.rewards)
    end
end
function Lobby.rewards()
    local got = {}
    local menus = clientModule("Menus")
    local st = menus and menus.state or {}
    local daily = shop("ClaimDaily")
    if type(daily) == "table" and daily.Ok then
        got[#got + 1] = "daily reward"
    end
    -- only free spins (free, VIP and bonus): spins you bought stay yours to use
    local sp = type(st.Spin) == "table" and st.Spin or {}
    if sp.FreeReady or sp.VipSpin or (sp.Bonus or 0) > 0 then
        local r = shop("Spin")
        if type(r) == "table" and r.Ok then
            got[#got + 1] = "daily spin"
        end
    end
    local x = type(st.Xmas) == "table" and st.Xmas or {}
    if x.FreeSpin then
        local r = shop("XSpin")
        if type(r) == "table" and r.Ok then
            got[#got + 1] = "Christmas spin"
        end
    end
    local d = os.date("!*t")
    if d.month == 12 and d.day <= 25 and Lobby.advent ~= d.day then
        Lobby.advent = d.day
        local r = shop("AdventClaim", d.day)
        if type(r) == "table" and r.Ok then
            got[#got + 1] = "advent day " .. d.day
        end
    end
    if LocalPlayer:GetAttribute("FreeCrate") == true then
        local ctx = Game.ctx
        local crate = ctx and type(ctx.FreeCrate) == "table" and ctx.FreeCrate.Crate or "Basic"
        local r = shop("OpenCrate", crate)
        if type(r) == "table" and r.Ok then
            got[#got + 1] = "free " .. tostring(crate) .. " crate"
        end
    end
    if Settings.RedeemCodes and Config and type(Config.Codes) == "table" then
        Lobby.codes = Lobby.codes or {}
        for code, info in Config.Codes do
            if not Lobby.codes[code] and (type(info) ~= "table" or not info.Expires or info.Expires > os.time()) then
                Lobby.codes[code] = true
                local r = shop("Code", code)
                if type(r) == "table" and r.Ok then
                    got[#got + 1] = "code " .. code
                end
            end
        end
    end
    if #got > 0 then
        Lobby.status = "Claimed: " .. table.concat(got, ", ")
        notify(Lobby.status, 4)
    elseif Lobby.status == "" then
        Lobby.status = "Nothing to claim right now"
    end
end

--// Frame loop \\--
local Frame = { err = nil }
local espAt, routeAt = 0, 0
connect(RunService.Heartbeat, function(dt)
    if not alive() then
        return
    end
    local ok, err = pcall(function()
        People.update(dt)
        Steer.hook()
        Move.step()
        local dir = Bot.step(dt)
        local c, root = Game.char()
        local my, enemy = Game.myTeam(), Game.enemyTeam()
        local playing = c and my and Game.phase() == "Playing" and not c:GetAttribute("Frozen")
        if playing then
            if not dir and Settings.SteerAssist then
                dir = Assist.steer(root, my, enemy)
            end
            if Settings.AutoLunge or Bot.active then
                Assist.lunge(root, my)
            end
            if Settings.AutoDodge or Bot.active then
                Assist.dodge(root, enemy)
            end
        end
        Steer.dir = dir
        local now = os.clock()
        -- the route view also works while you play yourself
        if Settings.ShowPath and playing and not Bot.active and now - Plan.planAt2 > 0.25 then
            Plan.planAt2 = now
            Plan.route = Plan.run(root.Position)
        end
        if now - routeAt > 0.1 then
            routeAt = now
            Route.draw()
        end
        if now - espAt > 0.15 then
            espAt = now
            Esp.step()
        end
        Lobby.step()
    end)
    if not ok then
        Frame.err = tostring(err)
        Steer.dir = nil
    end
end)

--// Menu \\--
local Window = Library:CreateWindow({
    Title = "dookie hub",
    Subtitle = "Capture the Flag",
    Size = IsTouch and Vector2.new(620, 400) or Vector2.new(860, 580),
    Keybind = Enum.KeyCode.RightControl,
    Search = true,
})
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

do
    local Tab = Window:AddTab("Play", "flag")
    local B = module(Tab, "Bot", "Auto play", "plays for you with the game's own movement, sprint, lunges and dashes", "Left")
    dropdown(B, "BotMode", "Plays as", { "Auto", "Attack", "Defend" },
        "Auto: brings flags home, chases who it can catch, frees teammates, runs flags. Attack: flags and rescues. Defend: your half")
    slider(B, "Caution", "Caution", 0, 1.5, 2, " s", "How much spare time it wants between you and any defender")
    slider(B, "ThreatReach", "Defender reach", 4, 20, 0, " studs", "How far a defender's lunge is counted as reaching")
    status(B, function()
        local r = Plan.route
        local extra = ""
        if r and r.time then
            extra = ("\nBest run: %.1f s, %s"):format(r.time, (r.late or -1) <= 0 and "clear" or ("a defender can be there %.1f s before you"):format(r.late))
        end
        return Bot.status .. extra .. (Game.ctx and "" or "\nGame controls not found yet (lunges use Space)")
            .. (Frame.err and ("\nLast error: " .. Frame.err:sub(1, 120)) or "")
    end)

    local H = Tab:AddSection({ Title = "While you play", Description = "Helpers that use the game's own moves", Side = "Right" })
    toggle(H, "AutoLunge", "Auto lunge", "Lunges at an enemy you can catch right in front of you, on your half")
    toggle(H, "AutoDodge", "Auto dodge", "Backdashes when a defender is about to catch you on their half")
    toggle(H, "SteerAssist", "Steer to flags and teammates", "Takes the last few studs into a flag you can grab or a frozen teammate")

    local M = Tab:AddSection({ Title = "Movement", Description = "Through the game's own sprint and stamina", Side = "Right" })
    toggle(M, "InfStamina", "Infinite stamina", "Keeps your stamina full: sprint, lunge and dash whenever")
    toggle(M, "AlwaysSprint", "Always sprint", "As if Shift is held")
    toggle(M, "SpeedBoost", "Speed boost", "Multiplies the game's own run speed (capped under what its anti-cheat logs)")
    slider(M, "SpeedMult", "Speed", 1, 1.45, 2, "x")
end
do
    local Tab = Window:AddTab("View", "eye")
    local V = Tab:AddSection({ Title = "Route", Description = "The best way to a flag and back", Side = "Left" })
    toggle(V, "ShowPath", "Show the best route", "Green to the flag, gold back over the middle, red where a defender can reach you")
    toggle(V, "EspThreat", "Defender reach", "A ring around each defender on their half: how far their lunge reaches")
    local E = Tab:AddSection({ Title = "ESP", Side = "Right" })
    toggle(E, "EspPlayers", "Players", "Name, flag, frozen time left, perk and distance, through walls")
    toggle(E, "EspFlags", "Flags", "Gold: theirs to take. Blue: yours to take back")
end
do
    local Tab = Window:AddTab("Lobby", "gift")
    local L = Tab:AddSection({ Title = "Lobby", Side = "Left" })
    toggle(L, "AutoQueue", "Auto queue", "Presses Play whenever you're in the lobby and not queued")
    toggle(L, "AutoVote", "Auto vote", "Votes the map below when voting opens")
    local maps = { "" }
    for _, m in (Config and Config.Themes and Config.Themes.Order) or {} do
        maps[#maps + 1] = m
    end
    dropdown(L, "VoteMap", "Map", maps, "Empty: the first one")
    local R = Tab:AddSection({ Title = "Rewards", Side = "Right" })
    toggle(R, "AutoRewards", "Claim free rewards", "Daily reward, free spins, advent calendar and the free crate, in the lobby")
    toggle(R, "RedeemCodes", "Redeem codes", "Every code in the game's own list that hasn't expired")
    R:AddButton({ Text = "Claim now", Callback = function()
        task.spawn(Lobby.rewards)
    end })
    status(R, function()
        return Lobby.status ~= "" and Lobby.status or "Claims once a minute while you're in the lobby"
    end)
    R:AddButton({ Text = "Unload", Confirm = true, Callback = function()
        if Genv.__CTFUnload then
            Genv.__CTFUnload()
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
    for _, c in Connections do
        pcall(c.Disconnect, c)
    end
    for i = #Cleanups, 1, -1 do
        pcall(Cleanups[i])
    end
end
Library:OnUnload(cleanup)
Genv.__CTFUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify("Ready. Play tab: turn on Auto play, or keep the helpers on and play yourself.", 5)
