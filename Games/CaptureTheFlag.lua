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
--             game's own action/sprint/stamina functions. It looks and plays exactly like a person. The one
--             exception is Force tag, which steps you the last few studs onto a runner just out of touch.
--   Events    The server tells every client the moment anyone lunges ("Catch"), backdashes ("Dash"), jumps or uses an
--             ability ("Ability", name). With the game's cooldown rules that says exactly when each enemy's dodge and
--             lunge are back (Intel): the auto lunge goes the moment a dodge is spent, the auto dodge ignores
--             defenders whose lunge is spent and answers a lunge the instant it's announced.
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
    Bot = false, BotMode = "Auto", Caution = 0.35, ThreatReach = 2,
    -- helpers while you play yourself
    AutoLunge = true, LungeAim = true, LungeSure = 70, LungeHome = 220, WalkCatch = 0.25, AutoDodge = true, DodgeEarly = true, DodgeSteer = true, AntiBait = true, ReactGuess = 0.3,
    SteerAssist = true, LeadLag = true, SendTags = true, ForceTag = true, ForceReach = 5, RewindReach = true, GrabReach = true, GrabDist = 7, RescueReach = true, RescueDist = 6, NoSelfReport = true, TagReach = 4.5, ClaimMe = 5, ClaimThem = 3, ClaimLearn = true, ShowLag = true, ShowServerPos = false, ShowCooldowns = true,
    -- movement
    InfStamina = true, AlwaysSprint = false, SpeedBoost = false, SpeedMult = 1.2, DashButton = IsTouch,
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
-- their zone keeps you safe for ZoneTime seconds (the StripMeter fills), the game's bots leave BotLeaveBefore early
local ZONE_TIME, ZONE_LEAVE = 10, 0.8
pcall(function()
    ZONE_TIME = Config.Flags.ZoneTime or ZONE_TIME
    ZONE_LEAVE = Config.Flags.BotLeaveBefore or ZONE_LEAVE
end)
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
local function isCtx(v)
    return type(v) == "table" and rawget(v, "doSlide") ~= nil and rawget(v, "tryAction") ~= nil and rawget(v, "setSprint") ~= nil
end
-- Found in memory (getgc), or, on executors without it, as an upvalue of the client modules' functions (every
-- module is handed the context in init and keeps it).
function Game.findCtx()
    if Game.ctx then
        return Game.ctx
    end
    if os.clock() - (Game.ctxTry or -99) < 3 then
        return nil
    end
    Game.ctxTry = os.clock()
    if typeof(getgc) == "function" then
        local ok, list = pcall(getgc, true)
        if ok and type(list) == "table" then
            for _, v in list do
                if isCtx(v) then
                    Game.ctx, Game.ctxHow = v, "getgc"
                    return v
                end
            end
        end
    end
    local getup = (debug and debug.getupvalues) or (typeof(getupvalues) == "function" and getupvalues)
    local ps = LocalPlayer:FindFirstChild("PlayerScripts")
    local cl = ps and ps:FindFirstChild("CTF_Client")
    if getup and cl then
        for _, m in cl:GetChildren() do
            if m:IsA("ModuleScript") then
                local okM, mod = pcall(require, m)
                for _, f in type(mod) == "table" and mod or {} do
                    if type(f) == "function" then
                        local okU, ups = pcall(getup, f)
                        for _, u in okU and type(ups) == "table" and ups or {} do
                            if isCtx(u) then
                                Game.ctx, Game.ctxHow = u, "upvalues"
                                return u
                            end
                        end
                    end
                end
            end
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
-- How far you can go from `from` along dir before something solid (walls, barriers, props) stops you: two rays,
-- hip and knee high, through everyone's characters. nil: nothing within len.
local WallParams = RaycastParams.new()
WallParams.FilterType = Enum.RaycastFilterType.Exclude
pcall(function()
    WallParams.RespectCanCollide = true
end)
local wallListAt = -99
function Game.wallAt(from, dir, len)
    local now = os.clock()
    if now - wallListAt > 0.5 then
        wallListAt = now
        local list = {}
        for _, c in Game.characters() do
            list[#list + 1] = c
        end
        list[#list + 1] = Workspace.CurrentCamera
        WallParams.FilterDescendantsInstances = list
    end
    local best
    for _, dy in { 0, -1.6 } do
        local o = from + V3(0, dy, 0)
        local hit = Workspace:Raycast(o, dir * len, WallParams)
        if hit then
            local d = flat(hit.Position - o).Magnitude
            if not best or d < best then
                best = d
            end
        end
    end
    return best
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
-- someone in your zone is safe, unless their zone time ran out (StripFull): then they can be caught there too
function Game.safeIn(team, p, c)
    return Game.inZone(team, p) and not (c and c:GetAttribute("StripFull"))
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

-- The game's lunge: a burst that starts at full slide speed and slows down (CTF_Shared.PackSlideSpeed). DT[k]
-- is how far it has gone after k/40 of the burst. Catch moves reach this times their factor.
local CATCH_MUL = { slide = 1, lunge = 0.6, tackle = 1.5, powerslide = 2 }
local Lunge = { burst = 0.8, dist = 38.8, DT = {} }
do
    pcall(function()
        Lunge.burst = Config.Catch.Burst or Lunge.burst
    end)
    local speedAt = Shared and Shared.PackSlideSpeed
    local acc, steps = 0, 400
    local h = Lunge.burst / steps
    Lunge.DT[0] = 0
    for i = 1, steps do
        local s = (i - 0.5) * h
        local v = 80
        if speedAt then
            local ok, r = pcall(speedAt, s)
            v = ok and r or v
        else
            v = s < 0.1 and 80 or 80 - (80 - 80 / 3.65) * (1 - (1 - math.clamp((s - 0.1) / Lunge.burst, 0, 1)) ^ 2)
        end
        acc += v * h
        if i % 10 == 0 then
            Lunge.DT[i // 10] = acc
        end
    end
    Lunge.dist = acc
end
-- how far a plain lunge has gone after s seconds
function Lunge.distAt(s)
    if s <= 0 then
        return 0
    end
    local f = math.clamp(s / Lunge.burst, 0, 1) * 40
    local k = math.floor(f)
    if k >= 40 then
        return Lunge.dist
    end
    return Lunge.DT[k] + (Lunge.DT[k + 1] - Lunge.DT[k]) * (f - k)
end
-- how long a plain lunge takes to cover d studs: a table every quarter stud (looked up thousands of times a plan)
Lunge.TF = {}
function Lunge.fastTime(d)
    if d <= 0 then
        return 0
    end
    local f = d * 4
    local k = f // 1
    local TF = Lunge.TF
    local a = TF[k]
    if not a then
        return Lunge.burst
    end
    local b = TF[k + 1] or Lunge.burst
    return a + (b - a) * (f - k)
end
function Lunge.timeFor(d)
    if d >= Lunge.dist then
        return Lunge.burst
    end
    for k = 1, 40 do
        if Lunge.DT[k] >= d then
            local a, b = Lunge.DT[k - 1], Lunge.DT[k]
            return (k - 1 + (d - a) / math.max(1e-6, b - a)) / 40 * Lunge.burst
        end
    end
    return Lunge.burst
end
for k = 0, math.ceil(Lunge.dist * 4) do
    Lunge.TF[k] = Lunge.timeFor(k / 4)
end
-- seconds before a defender d studs away can catch you: run, then lunge (or just run, without a catch move)
-- The game's bots only start a lunge from LungeRange (13.5 studs) inside a 35 degree cone (CTF_Config.Bots),
-- whatever the slide could reach; people do about the same. That's the range that counts.
Lunge.range = 13.5
Lunge.angle = 35
pcall(function()
    Lunge.range = Config.Bots.LungeRange or Lunge.range
    Lunge.angle = Config.Bots.LungeAngle or Lunge.angle
end)
function Lunge.arrive(d, mul)
    d = math.max(0, d - 3 - Settings.ThreatReach)
    if not mul then
        return d / SPRINT
    end
    local R = Lunge.range * math.max(1, mul)
    if d <= R then
        return Lunge.timeFor(d / mul)
    end
    return (d - R) / SPRINT + Lunge.timeFor(R / mul)
end
-- how far behind the real thing other characters are drawn here (their position comes over the network)
function Lunge.lag()
    local ok, ping = pcall(LocalPlayer.GetNetworkPing, LocalPlayer)
    ping = ok and type(ping) == "number" and ping or 0.08
    return math.clamp(ping * 2 + 0.08, 0.08, 0.45)
end

-- Lag. Other characters are drawn from the game's Sync (CTF_Client.Sync): a history of each one's positions
-- (data[char].s), drawn about lag + a buffer in the past (data[char].rt, the "render time"). A tag sends that
-- render time, and the server rewinds them to it, but never more than Sync.MaxRewind (0.25 s). Drawn later
-- than that, the server checks your touch against where they were 0.25 s ago, not where you see them: "too
-- far". For everyone: how late they're drawn (delay), where they really are by now (real), and where the
-- server will check a tag against (checked), with how far that is from where they're drawn (behind).
local Lag = { rewind = 0.25 }
pcall(function()
    Lag.rewind = Config.Sync.MaxRewind or Lag.rewind
end)
function Lag.sync()
    if Lag.mod == nil or (Lag.mod == false and os.clock() - (Lag.tried or 0) > 5) then
        Lag.tried = os.clock()
        Lag.mod = clientModule("Sync") or false
    end
    return Lag.mod or nil
end
-- A lunge straight from the lunger's own reports (the Sync stream: flag SLIDE with its start t0 in server time,
-- direction dirYaw, distance scale and time scale): it arrives before the SlideUntil attribute, and it's the
-- exact line, not a guess from their velocity. at(T): where the slide is at server time T.
local SyncShared
pcall(function()
    SyncShared = require(CTF:WaitForChild("CTF_Sync", 5))
end)
function Lag.lungeOf(c, nowS)
    local sync = Lag.sync()
    local d = sync and type(sync.data) == "table" and sync.data[c]
    local s = d and type(d.s) == "table" and d.s[#d.s]
    if not (type(s) == "table" and type(s.flags) == "number" and s.flags % 2 == 1 and s.t0 and s.dirYaw and s.pos) then
        return nil
    end
    local tscale, scale = s.tscale or 1, s.scale or 1
    local len = Lunge.burst * tscale
    local endT = s.t0 + len
    if nowS >= endT + 0.05 then
        return nil
    end
    local dir = V3(-math.sin(s.dirYaw), 0, -math.cos(s.dirYaw))
    local function dist(T)
        local el = math.clamp(T - s.t0, 0, len)
        if SyncShared and SyncShared.slideDist then
            local ok, r = pcall(SyncShared.slideDist, el, scale, tscale)
            if ok and type(r) == "number" then
                return r
            end
        end
        return Lunge.distAt(el / tscale) * scale
    end
    local base = dist(s.t)
    return {
        dir = dir, endT = endT, t0 = s.t0,
        at = function(T)
            return s.pos + dir * (dist(T) - base)
        end,
    }
end
-- Lag abusers: someone whose game goes quiet (no position for over Sync.Stale, 0.3 s) isn't drawn by the Sync
-- any more, and the game's tags on them go out with no render time. The server still judges them by what it
-- last heard from them, or, quiet past Hitbox.ServerFallback (0.4 s), by their body's own position. So they're
-- still checked here, by whichever of the two the server is using (e.quiet, e.guess); a "too far" on one swaps
-- to the other for that person (Lag.swap).
local FALLBACK = 0.4
pcall(function()
    FALLBACK = Config.Hitbox.ServerFallback or FALLBACK
end)
Lag.swap = {}
function Lag.fill(e, nowS)
    local sync = Lag.sync()
    local d = sync and type(sync.data) == "table" and sync.data[e.char]
    if not (d and type(d.s) == "table" and #d.s > 0 and sync.at) then
        return
    end
    local lastS = d.s[#d.s]
    local quiet = type(lastS) == "table" and type(lastS.t) == "number" and math.max(0, nowS - lastS.t) or 0
    if not (d.drawing and d.rt) then
        -- quiet: not drawn by the Sync, so the part shows their body where Roblox last had it
        e.stale, e.quiet = true, quiet
        e.delay = quiet
        local checkAt = nowS - Lag.rewind + 0.02
        local useBody = quiet > FALLBACK + 0.05
        if Lag.swap[e.char] then
            useBody = not useBody
        end
        if useBody then
            e.checked, e.checkAt, e.guess = e.pos, checkAt, "body"
        else
            local ok, q = pcall(sync.at, d.s, checkAt)
            if ok and typeof(q) == "Vector3" then
                e.checked, e.checkAt, e.guess = q, checkAt, "heard"
            else
                e.checked, e.checkAt, e.guess = e.pos, checkAt, "body"
            end
        end
        e.real = e.checked
        e.behind = flat(e.checked - e.pos).Magnitude
        return
    end
    e.quiet = quiet
    e.delay = math.max(0, nowS - d.rt)
    e.rt = d.rt
    local ok1, real = pcall(sync.at, d.s, nowS)
    local checkAt = math.max(d.rt, nowS - Lag.rewind + 0.02)
    local ok2, checked = pcall(sync.at, d.s, checkAt)
    if ok1 and typeof(real) == "Vector3" then
        e.real = real
    end
    if ok2 and typeof(checked) == "Vector3" then
        e.checked, e.checkAt = checked, checkAt
        e.behind = flat(checked - e.pos).Magnitude
    end
end

-- Everyone on the field. Velocity is the part's own when it has one, else measured from how it moves (other
-- players are moved by the sync, so their parts' velocity isn't always set). A lunge starting on anyone fires
-- the dodge straight away, without waiting for the next frame.
local People = { list = {}, last = {}, watch = {} }
People.onSlide = nil
-- (what everyone has used and when it's back: filled in below, after the moves)
local Intel
function People.update(dt)
    local me = LocalPlayer.Character
    local my = Game.myTeam()
    local now = Game.now()
    local clock = os.clock()
    local list = {}
    local seen = {}
    for _, c in Game.characters() do
        local root = c ~= me and c:FindFirstChild("HumanoidRootPart")
        if root then
            local p = root.Position
            local prev = People.last[c]
            local rec = prev or { pos = p, at = clock, vel = Vector3.zero, raw = Vector3.zero, dodgeAt = -99 }
            if prev and (p - prev.pos).Magnitude > 0.01 then
                local gap = clock - prev.at
                if gap > 0 then
                    local inst = flat(p - prev.pos) / gap
                    if inst.Magnitude < 150 then
                        rec.raw = inst
                        rec.vel = rec.vel:Lerp(inst, math.min(1, gap * 12))
                    end
                end
                rec.pos, rec.at = p, clock
            elseif prev and clock - prev.at > 0.3 then
                rec.raw, rec.vel = Vector3.zero, Vector3.zero
            end
            local av = flat(root.AssemblyLinearVelocity)
            local raw = av.Magnitude > 1 and av or rec.raw
            local slideUntil = c:GetAttribute("SlideUntil") or 0
            local sliding = slideUntil > now
            -- a dash (backdash, sidestep...) is a burst faster than anyone runs, that isn't a lunge
            if raw.Magnitude > 45 and not sliding then
                if clock - rec.dodgeAt > 0.6 and Intel then
                    pcall(Intel.fromDash, c, root, raw, 0.1)
                end
                rec.dodgeAt = clock
            end
            -- a slide: seen once per slide (SlideUntil), with its start
            if sliding and rec.slideSeen ~= slideUntil and Intel then
                rec.slideSeen = slideUntil
                pcall(Intel.fromSlide, c, root)
            end
            People.last[c] = rec
            seen[c] = true
            if not People.watch[c] then
                People.watch[c] = c:GetAttributeChangedSignal("SlideUntil"):Connect(function()
                    if People.onSlide and alive() then
                        People.onSlide(c)
                    end
                end)
            end
            local team = Game.teamOf(c)
            local own = c:GetAttribute("Own")
            if own == nil then
                own = "slide"
            end
            list[#list + 1] = {
                char = c, root = root, pos = p, vel = raw.Magnitude > 0 and raw or rec.vel, smooth = rec.vel,
                team = team, ally = team ~= nil and team == my,
                frozen = c:GetAttribute("Frozen") == true, carrying = c:GetAttribute("Carrying") == true,
                stumble = math.max(0, (c:GetAttribute("StumbleUntil") or 0) - now),
                frozenLeft = math.max(0, (c:GetAttribute("FrozenUntil") or 0) - now),
                locked = (c:GetAttribute("LockedUntil") or 0) > now, isBot = c:GetAttribute("Bot") == true,
                slideLeft = slideUntil - now, look = flat(root.CFrame.LookVector),
                real = p, checked = p, delay = 0, behind = 0,
                sliding = sliding, lungeMul = CATCH_MUL[own], dodgeAt = rec.dodgeAt,
                -- their lunge is back 1.5 s after it started
                lungeReady = now >= slideUntil - Lunge.burst + 1.5,
            }
        end
    end
    for c in People.last do
        if not seen[c] then
            People.last[c] = nil
        end
    end
    for c, conn in People.watch do
        if not seen[c] then
            conn:Disconnect()
            People.watch[c] = nil
        end
    end
    local byChar = {}
    for _, e in list do
        Lag.fill(e, now)
        byChar[e.char] = e
    end
    People.list, People.byChar = list, byChar
end
function People.find(c)
    return People.byChar and People.byChar[c]
end
table.insert(Cleanups, function()
    for _, conn in People.watch do
        pcall(conn.Disconnect, conn)
    end
end)

-- Your flags standing in your zone (what attackers go for).
function Game.myFlags()
    local my = Game.myTeam()
    local out = {}
    local yard = LocalPlayer:GetAttribute("Tutorial") ~= nil and Workspace:FindFirstChild("CTF_YardFlags") or Workspace:FindFirstChild("CTF_Flags")
    for _, f in yard and yard:GetChildren() or {} do
        local pp = f:IsA("Model") and f.PrimaryPart
        if pp and pp.Anchored and f:GetAttribute("Zone") == my then
            local ok, piv = pcall(f.GetPivot, f)
            if ok then
                out[#out + 1] = { model = f, pos = piv.Position }
            end
        end
    end
    return out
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
    local d = flat(p - e.pos).Magnitude
    local t = Lunge.arrive(d, e.lungeMul)
    local L = e.lungeMul and Intel and Intel.lungeIn(e)
    if L and L > 0.1 then
        -- lunge spent: running only till it's back
        L = math.max(0, L - e.stumble)
        t = math.max(t, math.min(Lunge.arrive(d), L + Lunge.arrive(math.max(0, d - SPRINT * L), e.lungeMul)))
    end
    return t + 0.15 + e.stumble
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
    local sx, sz, add, mul, spent, RR, tail = {}, {}, {}, {}, {}, {}, {}
    for k, e in threats do
        local at = (Settings.LeadLag and e.real or e.pos) + flat(e.vel or Vector3.zero) * 0.15
        sx[k], sz[k], add[k], mul[k] = at.X, at.Z, 0.15 + e.stumble, e.lungeMul
        if e.lungeMul then
            local m = math.max(e.lungeMul, 0.05)
            RR[k] = Lunge.range * math.max(1, m)
            tail[k] = Lunge.fastTime(RR[k] / m)
        end
        -- their lunge spent for a while (exactly, from the game's events): till then they can only run
        local L = e.lungeMul and Intel and Intel.lungeIn(e)
        spent[k] = L and L > 0.1 and L - e.stumble or nil
    end
    -- Lunge.arrive, inlined with the table lookups (this runs for every cell and every defender)
    local pad = 3 + Settings.ThreatReach
    local fastTime = Lunge.fastTime
    local function arrive(d, k, noLunge)
        d -= pad
        if d < 0 then
            d = 0
        end
        local m = mul[k]
        if noLunge or not m then
            return d / SPRINT
        end
        local R = RR[k]
        if d <= R then
            return fastTime(d / m)
        end
        return (d - R) / SPRINT + tail[k]
    end
    local sign = Game.sign(enemy or "Red")
    local n = #threats
    for i = 1, Plan.n do
        local x, z = CX[i], CZ[i]
        if enemy and HALF[i] == enemy and x * sign < ZONE_IN and n > 0 then
            local best = math.huge
            for k = 1, n do
                local dx, dz = x - sx[k], z - sz[k]
                local d = math.sqrt(dx * dx + dz * dz)
                local t = arrive(d, k) + add[k]
                local L = spent[k]
                if L then
                    local run = arrive(d, k, true)
                    local later = L + arrive(math.max(0, d - SPRINT * L), k)
                    t = math.max(t, (run < later and run or later) + add[k])
                end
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
    return late > 0 and math.min(late, 8) * 6 or 0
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
    -- in the background planner: a couple of ms a frame, then the rest next frame (no hitch)
    local bg = Plan.bgThread ~= nil and coroutine.running() == Plan.bgThread
    local clock = Plan.clock or os.clock
    local sliceAt, pops = clock(), 0
    while size > 0 do
        if bg then
            pops += 1
            if pops >= 200 then
                pops = 0
                if clock() - sliceAt > 0.002 then
                    task.wait()
                    sliceAt = clock()
                end
            end
        end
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
                            c += (late < 8 and late or 8) * 6 * step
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
        return Plan.home(fromPos)
    end
    local flags = Game.flags()
    if #flags == 0 then
        return nil
    end
    local cost, time, parent = Plan.search(start, 0, speed)
    table.sort(flags, function(a, b)
        return cost[cellOf(a.pos)] < cost[cellOf(b.pos)]
    end)
    local best, kept
    local try = {}
    for k = 1, math.min(3, #flags) do
        try[#try + 1] = flags[k]
    end
    for k = 4, #flags do
        if flags[k].model == Plan.keep then
            try[#try + 1] = flags[k]
        end
    end
    for _, f in try do
        local fi = cellOf(f.pos)
        if cost[fi] < math.huge and (not best or cost[fi] < best.cost or f.model == Plan.keep) then
            local c2, t2, p2, last = Plan.search(fi, time[fi] + 0.2, speed, home)
            if last then
                local total = cost[fi] + c2[last]
                local r = { flag = f, cost = total, time = t2[last], there = trace(parent, fi, f.pos), back = trace(p2, last), tThere = time[fi] }
                if f.model == Plan.keep then
                    kept = r
                end
                if not best or total < best.cost then
                    best = r
                end
            end
        end
    end
    -- stick with the flag you're already going for unless another is clearly better (no zig-zagging between two)
    if kept and best and kept ~= best and kept.cost <= best.cost * 1.2 + 0.4 then
        best = kept
    end
    if best then
        local l1, t1 = Plan.lateness(best.there, 0, speed)
        local l2 = Plan.lateness(best.back, t1 + 0.2, speed)
        best.late = math.max(l1, l2)
    end
    return best
end
-- The safest way back over the middle line from where you are.
function Plan.home(fromPos)
    local my = Game.myTeam()
    if not my then
        return nil
    end
    Plan.field()
    local speed = runSpeed()
    local homeSide = Game.sign(my)
    local cost, time, parent, last = Plan.search(cellOf(fromPos), 0, speed, function(i)
        return CX[i] * homeSide > 2
    end)
    if not last then
        return nil
    end
    local back = trace(parent, last)
    return { back = back, cost = cost[last], time = time[last], late = (Plan.lateness(back, 0, speed)) }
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
        Steer.raw, Steer.rel = v, rel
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
-- Every frame, before the game moves you (its CTF_Move runs right after input): dodge and lunge checks on live
-- positions, so a dash lands this frame, not the next. Without the PlayerModule hook, the direction goes to
-- the humanoid here too.
Steer.base = nil
-- Where YOU are pushing your stick / keys, in the world (even while a helper is steering for you).
function Steer.wish()
    local v = Steer.raw
    if typeof(v) ~= "Vector3" then
        local _, _, hum = Game.char()
        local md = hum and hum.MoveDirection
        if typeof(md) == "Vector3" and not Steer.dir then
            local m = flat(md)
            return m.Magnitude > 0.1 and m.Unit or nil
        end
        return nil
    end
    if V3(v.X, 0, v.Z).Magnitude < 0.1 then
        return nil
    end
    if Steer.rel ~= false then
        local cf = Workspace.CurrentCamera and Workspace.CurrentCamera.CFrame
        if not cf then
            return nil
        end
        local look = flat(cf.LookVector)
        if look.Magnitude < 0.01 then
            look = flat(cf.UpVector)
        end
        look = look.Unit
        local right = V3(-look.Z, 0, look.X)
        local w = right * v.X - look * v.Z
        return w.Magnitude > 0.01 and w.Unit or nil
    end
    return flat(v).Unit
end
RunService:BindToRenderStep("__ctf_steer", Enum.RenderPriority.Input.Value, function()
    if not alive() or not Steer.react then
        return
    end
    local ok, err = pcall(Steer.react)
    if not ok then
        Steer.reactErr = tostring(err)
    end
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
    return Game.press()
end
-- Press Space the way a keyboard would (the game's InputBegan runs tryAction on it next frame).
local VIM
pcall(function()
    VIM = game:GetService("VirtualInputManager")
end)
function Game.press()
    if typeof(keypress) == "function" and typeof(keyrelease) == "function" then
        pcall(keypress, 0x20)
        task.delay(0.04, function()
            pcall(keyrelease, 0x20)
        end)
        return true
    end
    if VIM then
        local ok = pcall(VIM.SendKeyEvent, VIM, true, Enum.KeyCode.Space, false, game)
        task.delay(0.04, function()
            pcall(VIM.SendKeyEvent, VIM, false, Enum.KeyCode.Space, false, game)
        end)
        return ok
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
        if not e.ally and e.team and not e.frozen and Game.halfOf(e.pos.X) == my and not Game.safeIn(my, e.pos, e.char) then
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
            if r and r.time + 0.4 < e.frozenLeft and r.late < 0.3 then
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
        -- In their zone you can't be caught, but only for so long (the game's zone timer, StripMeter): with every
        -- way out covered, wait on the zone's edge opposite the best lane, and go once it opens or time's short.
        if r and r.late > 0.5 and Game.inZone(enemy, root.Position) then
            local meter = tonumber(LocalPlayer.Character:GetAttribute("StripMeter")) or 0
            local left = (1 - meter) * ZONE_TIME
            Bot.holdSince = Bot.holdSince or now
            if left > ZONE_LEAVE + 1.2 and now - Bot.holdSince < 8 then
                local lane = r.back and r.back[math.min(#r.back, 3)] or root.Position
                local spot = V3(Game.sign(enemy) * (ZONE_IN + 3), 0, math.clamp(lane.Z, -HW + 4, HW - 4))
                return { kind = "wait", spot = spot, label = ("Holding the flag in their zone for an opening (%.1f s left)"):format(left) }
            end
        end
        if not Game.inZone(enemy, root.Position) then
            Bot.holdSince = nil
        end
        return { kind = "home", path = r and r.back, label = "Bringing a flag home" }
    end
    Bot.holdSince = nil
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
        Plan.keep = r and r.flag and r.flag.model or nil
        if r then
            local onMine = Game.halfOf(root.Position.X) == my
            -- every way is covered: wait at the line opposite the best lane (they move, chase someone else, get
            -- frozen). The longer it's been, the more risk it takes, but never a run that's caught for sure.
            if onMine then
                Bot.waitSince = Bot.waitSince or now
                local waited = now - Bot.waitSince
                -- (someone camping their flags forever: after 20 s it goes anyway, on the dodge)
                local okLate = waited < 5 and 0.6 or waited < 12 and 1.2 or waited < 20 and 2 or math.huge
                if r.late > okLate then
                    local lane = r.there and r.there[math.min(#r.there, 8)] or root.Position
                    return { kind = "wait", spot = V3(Game.sign(my) * 6, 0, lane.Z),
                        label = ("Waiting at the line for an opening (%.0f s)"):format(waited) }
                end
            else
                Bot.waitSince = nil
                -- on their half without a flag and the way on got shut: back off if home is clearly safer
                if r.late > 1.5 and not Game.inZone(enemy, root.Position) then
                    local h = Plan.home(root.Position)
                    if h and h.late < r.late - 1 then
                        Plan.route = { back = h.back }
                        return { kind = "back", path = h.back, label = "Backing off: the way to the flags closed" }
                    end
                end
            end
            return { kind = "run", path = r.there, label = ("Going for a flag (%.1f s there and back)"):format(r.time) }
        end
    end
    -- Guard: on the way from the most dangerous attacker (a carrier first, then whoever is closest to your
    -- zone) to the flags they'd go for, a lunge's length in front of them, never over the line.
    local sign = Game.sign(my)
    local danger, dScore
    for _, e in People.list do
        if not e.ally and e.team and not e.frozen then
            local depth = e.pos.X * sign -- how far into your half (negative: still on theirs)
            local sc = depth + (e.carrying and 200 or 0)
            if not dScore or sc > dScore then
                danger, dScore = e, sc
            end
        end
    end
    if not danger then
        return { kind = "wait", spot = V3(sign * (HL * 0.45), 0, 0), label = "Guarding your half" }
    end
    local goal
    if danger.carrying then
        -- a carrier runs for their half: get between them and the middle line
        goal = V3(0, 0, danger.pos.Z)
    else
        local bestD
        for _, f in Game.myFlags() do
            local d = flat(f.pos - danger.pos).Magnitude
            if not bestD or d < bestD then
                goal, bestD = f.pos, d
            end
        end
        goal = goal or V3(sign * ZONE_IN, 0, danger.pos.Z)
    end
    local lane = flat(goal - danger.pos)
    local L = lane.Magnitude
    local spot = flat(danger.pos) + (L > 0.1 and lane.Unit or V3(sign, 0, 0)) * math.min(L * 0.5, Lunge.range + 4)
    local x = math.clamp(spot.X * sign, 6, ZONE_IN - 3) * sign
    spot = V3(x, 0, math.clamp(spot.Z, -HW + 4, HW - 4))
    return { kind = "wait", spot = spot, label = "Guarding the lane of " .. danger.char.Name }
end
-- When running at speed S from here meets someone at d (from you) running v: the smallest t with |d + v t| = S t.
function Bot.intercept(d, v, S)
    local a = v:Dot(v) - S * S
    local b = 2 * d:Dot(v)
    local c = d:Dot(d)
    if math.abs(a) < 1e-6 then
        return b < 0 and -c / b or nil
    end
    local disc = b * b - 4 * a * c
    if disc < 0 then
        return nil
    end
    local sq = math.sqrt(disc)
    local t1, t2 = (-b - sq) / (2 * a), (-b + sq) / (2 * a)
    local t = math.huge
    for _, x in { t1, t2 } do
        if x > 0 and x < t then
            t = x
        end
    end
    return t < math.huge and t or nil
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
        local from = e.root.Position
        local live = People.find(e.char)
        if Settings.LeadLag and live then
            from = live.checked
        end
        -- head them off: the point where running flat out meets them on their way (an intercept, not a chase)
        local v = People.last[e.char] and People.last[e.char].vel or Vector3.zero
        if e.carrying and v.Magnitude > 4 then
            v = (v.Unit * 0.75 + V3(Game.sign(e.team), 0, 0) * 0.25).Unit * v.Magnitude
        end
        local lead = Bot.intercept(flat(from - pos), flat(v), runSpeed()) or math.clamp(flat(from - pos).Magnitude / 45, 0, 0.6)
        target = from + v * math.clamp(lead, 0, 1.5)
        -- they're safe in your zone: wait on its edge instead of running in after them
        local my = Game.myTeam()
        if Game.inZone(my, target, 1) and not e.char:GetAttribute("StripFull") then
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
    Bot.aimDir = d.Magnitude > 0.05 and d.Unit or nil
    return Bot.aimDir
end

--// Your moves, aimed \\--
-- Whatever you have equipped, fired through the game's own action (tryAction -> your slot's ability, or the
-- plain lunge / backdash), with its own animation, sound and server call. Every ability takes its direction
-- from the game's moveDir / inputWish (and the lunge and backdash from your velocity), so for the one call
-- those answer with the direction picked here.
local Loadout
pcall(function()
    Loadout = require(CTF:WaitForChild("CTF_Loadout", 5))
end)
local Moves = { used = {} }
-- An ability's settings, as the game has them (CTF_Loadout.item / Config.Loadout.Items).
function Moves.item(name)
    local it
    if Loadout and Loadout.item then
        local ok, r = pcall(Loadout.item, name)
        it = ok and type(r) == "table" and r or nil
    end
    if not it then
        pcall(function()
            it = Config.Loadout.Items[name]
        end)
    end
    return it or {}
end
local WALK = 16
pcall(function()
    WALK = Config.Move.WalkSpeed or WALK
end)
-- The backdash: the game's own dash speed curve over its time.
local BACK_T, BACK_D = 0.425, 24
pcall(function()
    BACK_T = Config.Dash.BackDuration or BACK_T
    if Shared and Shared.PackDashSpeed then
        local acc, n = 0, 40
        for i = 1, n do
            acc += Shared.PackDashSpeed("Back", (i - 0.5) * BACK_T / n) * BACK_T / n
        end
        BACK_D = acc
    else
        BACK_D = (Config.Dash.BackSpeed or 60) * BACK_T * 0.95
    end
end)
-- the catch slides: how far each goes compared to the plain one (doSlide(dist, time) in the game)
pcall(function()
    CATCH_MUL.lunge = Moves.item("lunge").Reach or CATCH_MUL.lunge
    local tk = Moves.item("tackle")
    CATCH_MUL.tackle = (tk.Reach or 1.3) * (tk.TimeMul or 1.15)
    local ps = Moves.item("powerslide")
    CATCH_MUL.powerslide = (ps.DistMul or 1.35) * (ps.TimeMul or 1.55) or CATCH_MUL.powerslide
end)
-- What a move does, read from the game's code and settings:
--   kind  "dash" (moves you), "guard" (keeps you running, protects you), "util" (no use dodging or catching)
--   shape how it's aimed: "back" (opposite your run), "side" (sideways off moveDir, to inputWish's side),
--         "angled" (forward F + sideways S), "fwd" (along moveDir), "keep" (wherever you're running)
--   D studs over T seconds after `delay` (stopped till then); `safe` s nobody can catch you (Body Feint, Hurdle),
--   `small` s with the smaller box (BackdashBox 0.6), `big` a bigger box (a slide), `slow` s slowed after.
function Moves.spec(name, speed)
    local it = Moves.item(name)
    speed = math.max(speed or SPRINT, 0)
    if name == "backdash" then
        return { kind = "dash", shape = "back", D = BACK_D, T = BACK_T, small = BACK_T }
    elseif name == "sidestep" then
        local T = it.Time or 0.22
        return { kind = "dash", shape = "side", D = 25 * (it.DistFrac or 0.5), T = T, small = T + 0.05 }
    elseif name == "skidstop" then
        return { kind = "dash", shape = "side", D = it.Dist or 11, T = it.Time or 0.32, small = it.Small or 0.5 }
    elseif name == "roll" then
        local T = it.Time or 0.5
        return { kind = "dash", shape = "side", D = it.Dist or 15, T = T, small = T, slow = it.Down or 0.35 }
    elseif name == "spin" then
        local T = it.Time or 0.4
        return { kind = "dash", shape = "angled", F = math.max(speed, SPRINT) * (it.Fwd or 1) * T, S = it.Shift or 8, T = T, small = T }
    elseif name == "feint" then
        local T = it.Time or 0.45
        return { kind = "dash", shape = "angled", F = math.max(speed, WALK) * T, S = it.Shift or 6, T = T, safe = T, slow = it.Off or 0.5 }
    elseif name == "zigdash" then
        local d, t, gap = it.Dist or 11, it.Time or 0.17, it.Gap or 0.05
        local a1, a2 = math.rad(it.Angle or 45), math.rad(it.Angle2 or it.Angle or 45)
        local T = 2 * t + gap
        return { kind = "dash", shape = "angled", F = d * (math.cos(a1) + math.cos(a2)), S = d * (math.sin(a1) - math.sin(a2)),
            T = T, small = it.Small and T or 0,
            -- its first leg alone (to touch someone close): a1 off moveDir, d studs in t
            first = { kind = "dash", shape = "angled", F = math.cos(a1), S = math.sin(a1), D = d, T = t } }
    elseif name == "boost" then
        local T = it.Time or 0.5
        return { kind = "dash", shape = "fwd", D = SPRINT * (it.Mult or 2.8) * T, T = T }
    elseif name == "burst" then
        -- 1.75x fading to 1x over Ease (the game's quadOut): its first 0.6 s
        local m, e, T = it.Mult or 1.75, it.Ease or 1.4, 0.6
        local acc = 0
        for i = 1, 12 do
            local u = math.clamp((i - 0.5) * T / 12 / e, 0, 1)
            acc += SPRINT * (m - (m - 1) * (1 - (1 - u) * (1 - u))) * T / 12
        end
        return { kind = "dash", shape = "fwd", D = acc, T = T }
    elseif name == "stutter" then
        -- stop dead, then explode along your stick (read after the stop: it's held for it)
        local stop, T = it.Stop or 0.22, it.Time or 0.45
        return { kind = "dash", shape = "fwd", D = SPRINT * (it.Mult or 2.2) * T, T = T, delay = stop, hold = stop + 0.1 }
    elseif name == "highjump" then
        local air = it.Air or 0.45
        return { kind = "guard", shape = "keep", D = speed * air, T = air, safe = air }
    elseif name == "shadowstep" then
        local T = it.Time or 1.5
        return { kind = "guard", shape = "keep", D = speed * 0.4, T = 0.4, small = T }
    elseif CATCH_MUL[name] then
        -- a slide along your run: on their half it never catches and makes your box bigger
        local w = name == "powerslide" and (it.Windup or 0.3) or name == "lunge" and 0 or (it.Windup or 0)
        local tm = name == "lunge" and (it.Reach or 0.5) or (it.TimeMul or 1)
        return { kind = "dash", shape = "fwd", D = Lunge.dist * CATCH_MUL[name], T = Lunge.burst * tm, delay = w, big = true }
    end
    return { kind = "util", shape = "keep", D = 0, T = 0 }
end
-- where a move has taken you t s after it starts, along the way it's aimed (as a distance)
function Moves.along(spec, t)
    local d = spec.delay or 0
    if t <= d or spec.T <= 0 then
        return 0
    end
    local D = spec.D or math.sqrt((spec.F or 0) ^ 2 + (spec.S or 0) ^ 2)
    return D * math.min(1, (t - d) / spec.T)
end
function Moves.dist(spec)
    return spec.D or math.sqrt((spec.F or 0) ^ 2 + (spec.S or 0) ^ 2)
end
function Moves.equipped(slot)
    local c = LocalPlayer.Character
    local v = c and c:GetAttribute(slot)
    if v == nil then
        v = slot == "Own" and "slide" or "backdash"
        pcall(function()
            v = Config.Loadout.Defaults[slot] or v
        end)
    end
    -- (a slide in the Enemy slot really is a slide there: useSlot runs doSlide for it)
    return v
end
function Moves.ready(name, slot)
    local ctx = Game.ctx
    if not ctx or name == "" or name == nil then
        return false
    end
    local now = os.clock()
    if now < (ctx.slotUntil or 0) then
        return false
    end
    local cd = {}
    if ctx.cooldowns then
        local ok, r = pcall(ctx.cooldowns)
        cd = ok and type(r) == "table" and r or cd
    end
    if name == "backdash" then
        return (cd.Dash or 0) <= 0
    elseif name == "slide" then
        return (cd.Catch or 0) <= 0
    end
    local need = 2
    if Loadout and Loadout.cooldown then
        local ok, r = pcall(Loadout.cooldown, name)
        need = ok and type(r) == "number" and r or need
    end
    -- the game won't fire an ability below half its stamina cost
    local cost = Moves.item(name).Cost
    if cost and type(ctx.stamina) == "number" and ctx.stamina < cost * 0.5 then
        return false
    end
    return now - (Moves.used[name] or -99) >= need
end
-- Fire your action with moveDir = aim, inputWish = wish and (optionally) your velocity along vel. True if the
-- game took it. `hold`: keep answering inputWish with wish that long (Stutter Step reads it after its stop).
function Moves.fire(root, name, aim, wish, vel, hold)
    local ctx = Game.ctx
    if not ctx or not ctx.tryAction then
        return Game.action()
    end
    local oldMove, oldWish = rawget(ctx, "moveDir"), rawget(ctx, "inputWish")
    local before, evade = ctx.slotUntil or 0, ctx.lastEvade
    local oldVel = root.AssemblyLinearVelocity
    if aim then
        ctx.moveDir = function()
            return aim
        end
    end
    if wish then
        ctx.inputWish = function()
            return wish
        end
    end
    if vel then
        root.AssemblyLinearVelocity = V3(vel.X, oldVel.Y, vel.Z)
    end
    local ok = pcall(ctx.tryAction)
    ctx.moveDir, ctx.inputWish = oldMove, oldWish
    local fired = ok and ((ctx.slotUntil or 0) > before or ctx.lastEvade ~= evade)
    if fired then
        Moves.used[name] = os.clock()
        if hold and wish then
            local untilT = os.clock() + hold
            local held
            held = function(...)
                if os.clock() < untilT then
                    return wish
                end
                if oldWish then
                    return oldWish(...)
                end
                return Vector3.zero
            end
            ctx.inputWish = held
            task.delay(hold + 0.05, function()
                if rawget(ctx, "inputWish") == held then
                    ctx.inputWish = oldWish
                end
            end)
        end
    elseif vel then
        root.AssemblyLinearVelocity = oldVel
    end
    return fired
end
-- How to fire a move so it carries you along A: what moveDir, inputWish and your velocity should say.
local function perp(v)
    return V3(-v.Z, 0, v.X)
end
function Moves.aim(spec, A, speed)
    local shape = spec.shape
    if shape == "back" then
        -- dashes opposite your run: "run" the other way for the one call
        return -A, -A, -A * speed
    elseif shape == "side" then
        -- sideways off moveDir (perp), to the side inputWish points: moveDir with perp(moveDir) = A
        local m = V3(A.Z, 0, -A.X)
        return m, A, m * speed
    elseif shape == "angled" then
        -- moveDir * F + perp(moveDir) * S (to inputWish's side): moveDir turned back by that angle
        local th = math.atan2(spec.S or 0, math.max(spec.F or 0, 0.01))
        local m = (A * math.cos(th) - perp(A) * math.sin(th)).Unit
        return m, perp(m), m * speed
    elseif shape == "fwd" then
        return A, A, A * speed
    end
    return nil, nil, nil
end
function Moves.fireAt(root, name, spec, A, speed)
    local m, w, v = Moves.aim(spec, A, speed)
    return Moves.fire(root, name, m, w, v, spec.hold)
end

--// Intel \\--
-- Every client is told the moment anyone uses something (Remotes.Event): "Catch" (a lunge), "Dash" (a backdash),
-- "Jump", and "Ability" with the ability's name. The game's own rules then say exactly when each of theirs is back:
-- that item's cooldown (CTF_Loadout.cooldown), every action locked for min(that, SharedLockMax 1.5 s) (the plain
-- lunge and backdash lock it their whole cooldown: slotUntil), and nothing at all while they stumble after a lunge
-- (StumbleUntil) or are locked (LockedUntil). So for everyone: when their dodge is back, when their lunge is back,
-- and whether they're mid-dash right now (and where it ends). Times are on your clock. An event left them about a
-- round trip before it got here, so "down until" assumes the earliest start it could have had (never says a dodge
-- is down when it could be back), and "mid-dash" the likeliest.
-- It also learns how fast each person answers your lunge with a dodge: from your lunge to their dodge reaching you.
Intel = { by = setmetatable({}, { __mode = "k" }), count = 0, seen = 0, slides = 0, dashes = 0, status = "Listening for the game's events",
    mine = nil, caught = 0, juked = 0, missed = 0 }
local LOCK_MAX, JUMP_CD, JUMP_AIR = 1.5, 2.5, 0.45
pcall(function()
    LOCK_MAX = Config.Loadout.SharedLockMax or LOCK_MAX
end)
pcall(function()
    JUMP_CD = Config.Move.JumpCooldown or JUMP_CD
    JUMP_AIR = Config.Move.JumpAir or JUMP_AIR
end)
local CATCH_CD, DASH_CD = 1.5, 1.6
pcall(function()
    CATCH_CD = Config.Catch.Cooldown or CATCH_CD
end)
pcall(function()
    DASH_CD = Config.Dash.Cooldown or DASH_CD
end)
local EVENT_ITEM = { Catch = "slide", Dash = "backdash", Jump = "jump" }
function Intel.cooldown(name)
    if name == "jump" then
        return JUMP_CD
    end
    if Loadout and Loadout.cooldown then
        local ok, r = pcall(Loadout.cooldown, name)
        if ok and type(r) == "number" and r > 0 then
            return r
        end
    end
    if name == "backdash" then
        return DASH_CD
    elseif CATCH_MUL[name] then
        return CATCH_CD
    end
    return 2.5
end
-- how long every action is locked after this one (the game's slotUntil)
function Intel.lockFor(name)
    local cd = Intel.cooldown(name)
    if name == "slide" or name == "backdash" or name == "jump" then
        return cd
    end
    return math.min(cd, LOCK_MAX)
end
function Intel.rtt()
    local ctx = Game.ctx
    local r = ctx and rawget(ctx, "rtt")
    if type(r) == "number" and r > 0 then
        return math.clamp(r, 0.02, 0.6)
    end
    local ok, ping = pcall(LocalPlayer.GetNetworkPing, LocalPlayer)
    return math.clamp((ok and type(ping) == "number" and ping or 0.07) * 2, 0.02, 0.6)
end
function Intel.of(c)
    local r = Intel.by[c]
    if not r then
        r = { used = {}, lock = -99, uses = 0, react = nil, samples = 0, pre = 0, dodges = 0, juked = 0, caught = 0, missed = 0 }
        Intel.by[c] = r
    end
    return r
end
-- what's in their slot for this half: their Enemy slot on your half (their dodge), Own on theirs (their lunge)
function Intel.slot(c, slot)
    local v = c:GetAttribute(slot)
    if v == nil then
        v = slot == "Own" and "slide" or "backdash"
    end
    return v
end
-- A use of `name` by c that started at `start` (your clock), `early` at the soonest. The same use seen twice (the
-- game's event and their movement) is kept once, at the earliest. True if it's new.
function Intel.record(c, name, start, early, dir)
    if typeof(c) ~= "Instance" or type(name) ~= "string" or c == LocalPlayer.Character then
        return false
    end
    local r = Intel.of(c)
    local now = os.clock()
    local prev = r.used[name]
    if prev and math.abs(prev.start - start) < 0.6 then
        if start < prev.start then
            prev.start = start
            prev.startS = Game.now() - (now - start)
        end
        prev.early = math.min(prev.early, early)
        prev.dir = prev.dir or dir
        r.lock = math.max(r.lock, prev.early + Intel.lockFor(name))
        return false
    end
    r.used[name] = { at = now, early = early, start = start, startS = Game.now() - (now - start), dir = dir }
    r.lock = math.max(r.lock, early + Intel.lockFor(name))
    r.uses += 1
    return true
end
-- which of their slots they'd use where they are: Own on their half, Enemy on yours
function Intel.slotAt(c, pos)
    local team = Game.teamOf(c)
    return Intel.slot(c, team and Game.halfOf(pos.X) == team and "Own" or "Enemy")
end
-- seen from what's on every character: a slide (SlideUntil, or the SLIDE flag in their Sync stream, which has its
-- exact start). Whatever catch move is in the slot for that half (Lunge / Tackle / Power Slide: their own times).
function Intel.fromSlide(c, root)
    if not (c and root) or c == LocalPlayer.Character then
        return
    end
    local nowS, now = Game.now(), os.clock()
    local name = Intel.slotAt(c, root.Position)
    if not CATCH_MUL[name] then
        name = "slide"
    end
    local it = Moves.item(name)
    local tscale = name == "lunge" and (it.Reach or 0.5) or name == "slide" and 1 or (it.TimeMul or 1)
    local startS
    local L = Lag.lungeOf(c, nowS)
    if L and L.t0 then
        startS = L.t0
    else
        local untilS = c:GetAttribute("SlideUntil") or 0
        if untilS <= nowS then
            return
        end
        startS = untilS - Lunge.burst * tscale
    end
    local start = now - math.max(0, nowS - startS)
    if Intel.record(c, name, start, start - 0.05, nil) then
        Intel.seen += 1
        Intel.slides += 1
        if Intel.onUse then
            Intel.onUse(c, name)
        end
    end
end
-- seen from a burst faster than anyone runs (not a slide): the dash in the slot for that half
function Intel.fromDash(c, root, vel, lateBy)
    if not (c and root) or c == LocalPlayer.Character then
        return
    end
    local name = Intel.slotAt(c, root.Position)
    if CATCH_MUL[name] or name == "" then
        return
    end
    local spec = Moves.spec(name, 32)
    if spec.kind ~= "dash" then
        return
    end
    local start = os.clock() - (lateBy or 0.1) - 0.04
    if Intel.record(c, name, start, start - 0.1, vel.Magnitude > 1 and vel.Unit or nil) then
        Intel.seen += 1
        Intel.dashes += 1
        if Intel.onUse then
            Intel.onUse(c, name)
        end
    end
end
function Intel.heard(c, name, dir)
    if typeof(c) ~= "Instance" or type(name) ~= "string" or c == LocalPlayer.Character then
        return
    end
    local r = Intel.of(c)
    local now = os.clock()
    local rtt = Intel.rtt()
    local isNew = Intel.record(c, name, now - rtt * 0.6, now - rtt - 0.08, typeof(dir) == "Vector3" and flat(dir) or nil)
    Intel.count += 1
    if not isNew then
        return
    end
    -- answering your lunge: how long it took to get here
    local m = Intel.mine
    if m and m.who == c and not m.answered and name ~= "slide" then
        local took = now - m.at
        if took < 0.9 then
            m.answered = true
            r.dodges += 1
            if took < 0.1 then
                -- before they could have seen it: they guessed (went early)
                r.pre += 1
            else
                r.react = r.react and (r.react * 0.6 + took * 0.4) or took
                r.samples += 1
            end
        end
    end
    if Intel.onUse then
        Intel.onUse(c, name)
    end
end
-- your own catch move just went at `who`: watched to see if it caught, got dodged or missed
function Intel.lunged(who)
    Intel.settle(true)
    Intel.mine = { who = who, at = os.clock() }
end
function Intel.settle(force)
    local m = Intel.mine
    if not m then
        return
    end
    local age = os.clock() - m.at
    local r = Intel.of(m.who)
    if m.who:GetAttribute("Frozen") then
        Intel.caught += 1
        r.caught += 1
        Intel.mine = nil
    elseif age > 1.2 or force then
        if m.answered then
            Intel.juked += 1
            r.juked += 1
        else
            Intel.missed += 1
            r.missed += 1
        end
        Intel.mine = nil
    end
end
-- the use of `name` by c, if any
function Intel.use(c, name)
    local r = Intel.by[c]
    return r and r.used[name]
end
-- seconds (from now) until c can use `name` again. 0: they can. nil: never heard anything from anyone, so not known.
function Intel.readyIn(c, name)
    local now = os.clock()
    local nowS = Game.now()
    local r = Intel.by[c]
    local t = 0
    if r then
        local u = r.used[name]
        if u then
            t = math.max(t, u.early + Intel.cooldown(name) - now)
        end
        t = math.max(t, r.lock - now)
    end
    -- stumbling after a lunge, or locked: nothing works
    t = math.max(t, (c:GetAttribute("StumbleUntil") or 0) - nowS, (c:GetAttribute("LockedUntil") or 0) - nowS)
    if Intel.count == 0 and Intel.seen == 0 and t <= 0 then
        return nil
    end
    return math.max(0, t)
end
-- their dodge (Enemy slot) / lunge (Own slot): seconds until it's back. nil if it isn't known.
function Intel.dodgeIn(e)
    return Intel.readyIn(e.char, Intel.slot(e.char, "Enemy"))
end
function Intel.lungeIn(e)
    return Intel.readyIn(e.char, Intel.slot(e.char, "Own"))
end
-- a dash of theirs going right now: its spec, how long left (s, from now), direction if known
function Intel.dashing(e)
    local r = Intel.by[e.char]
    if not r then
        return nil
    end
    local now = os.clock()
    local best
    for name, u in r.used do
        if name ~= "slide" and now - u.at < 1.5 then
            local spec = name == "jump" and { kind = "guard", shape = "keep", D = 0, T = JUMP_AIR, safe = JUMP_AIR } or Moves.spec(name, math.max(e.vel.Magnitude, 16))
            if spec.kind ~= "util" then
                local left = u.start + (spec.delay or 0) + spec.T - now
                if left > -0.02 and (not best or left > best.left) then
                    best = { name = name, spec = spec, left = math.max(0, left), elapsed = now - u.start, dir = u.dir }
                end
            end
        end
    end
    return best
end
-- the reaction to use for someone: how soon (after your move starts) their answer starts moving them where the
-- server checks. Learnt per person; till then a guess (people: Settings.ReactGuess; the game's bots: their own
-- BackdashReactMin + a trip).
local BOT_REACT = 0.25
pcall(function()
    BOT_REACT = Config.Bots.BackdashReactMin or BOT_REACT
end)
function Intel.react(e)
    local rtt = Intel.rtt()
    local r = Intel.by[e.char]
    local base
    if r and r.samples >= 2 and r.react then
        -- it got here about a round trip after it started (their way up, yours down)
        base = r.react - rtt - 0.02
    elseif e.isBot then
        base = BOT_REACT + rtt * 0.5
    else
        base = Settings.ReactGuess
    end
    return math.clamp(base, 0.12, 0.7)
end
-- hooked up once the remotes are there
task.spawn(function()
    local remotes = CTF and CTF:WaitForChild("Remotes", 30)
    local ev = remotes and remotes:WaitForChild("Event", 30)
    if not (ev and alive() and ev.OnClientEvent) then
        Intel.status = "The game's events aren't there: guessing cooldowns from how people move"
        return
    end
    Intel.status = "Listening"
    connect(ev.OnClientEvent, function(kind, a, b, c2)
        if not alive() then
            return
        end
        Intel.raw = (Intel.raw or 0) + 1
        local name = EVENT_ITEM[kind]
        local ok, err = true, nil
        if name then
            ok, err = pcall(Intel.heard, a, name, b)
        elseif kind == "Ability" and type(b) == "string" then
            ok, err = pcall(Intel.heard, a, b, c2)
        end
        if not ok then
            Intel.status = "Error reading an event: " .. tostring(err):sub(1, 100)
        end
    end)
end)

--// Auto dodge \\--
-- Runs every frame before the game moves you, and the moment any defender's lunge starts. Over the network
-- a lunge is seen ~0.1-0.3 s late and takes ~0.2 s to land from lunge range, so waiting to see it is too late:
-- like the game's own bots, it dodges a defender lining up a lunge (in range, facing you, lunge not on
-- cooldown), and also any lunge already coming whose line reaches you. The way out is the direction that ends
-- furthest from every lunge line and defender, on the field, preferring safety (their zone, your half) and
-- where you're going; your equipped dodge is aimed that way. If it isn't ready and a lunge is coming, you're
-- steered out of its line instead.
local Dodge = { at = -99, steerUntil = 0, steerDir = nil, status = "Watching" }
function Dodge.goal(root, my, enemy)
    if Bot.active and Bot.aimDir then
        return Bot.aimDir
    end
    -- where you're pushing: that's where you want to go, whatever the last dodge did to your velocity
    local wish = Steer.wish()
    if wish then
        return wish
    end
    local c = LocalPlayer.Character
    if c and c:GetAttribute("Carrying") then
        return V3(Game.sign(my), 0, 0)
    end
    local v = flat(root.AssemblyLinearVelocity)
    return v.Magnitude > 2 and v.Unit or nil
end
-- The best way out, out of 72 directions. Each one is played forward: where the dash puts you at each moment
-- (and a little running after), against each defender at that moment. A lunge already going is committed, so
-- it's where its slide is then. Anyone else is committed too, for as long as it takes them to react to your dash
-- (about a quarter second): they keep running the way they were, and their lunge only goes inside the cone in
-- front of them (35 degrees, the game's LungeAngle). After that they can turn and run or lunge anywhere. So
-- straight back from someone running at you stays in their lane and gets caught; sideways leaves the cone and
-- they go past. The direction that keeps the most room the whole way wins; ending somewhere safe (their zone,
-- your half) and where you were going count a little. It never dashes past or into anyone.
local CONE_COS, CONE_SIN = math.cos(math.rad(Lunge.angle)), math.sin(math.rad(Lunge.angle))
local function dirAt(deg)
    local a = math.rad(deg)
    return V3(math.cos(a), 0, math.sin(a))
end
-- how far q is from being in reach of a defender th at time t (below 0: caught)
function Dodge.room(th, q, t, committedOnly)
    if th.slide then
        return flat(q - th.slide(t)).Magnitude - 5
    end
    local tr = committedOnly and math.huge or (th.tr or 0.25)
    local committed = math.min(t, tr)
    local loose = math.max(0, t - tr)
    -- running: along their velocity until they react, then anywhere
    local c = th.pos + (th.vel or Vector3.zero) * committed
    local r = flat(q - c).Magnitude - (th.reach + SPRINT * loose)
    if th.lunge then
        -- lunging now: only inside the cone ahead of them, as far as the slide has gone by t
        local rel = flat(q - th.pos)
        local d = rel.Magnitude
        local L = Lunge.distAt(t - 0.1) * th.lunge
        local gap = 0
        if d > 0.01 and th.head then
            -- outside the cone: how far off its edge (d * sin(angle - cone), without the trig)
            local cosA = rel:Dot(th.head) / d
            if cosA < CONE_COS then
                local sinA = math.sqrt(math.max(0, 1 - cosA * cosA))
                local sinOff = sinA * CONE_COS - cosA * CONE_SIN
                gap = sinOff >= 1 and d or (cosA * CONE_COS + sinA * CONE_SIN < 0 and d or d * sinOff)
            end
        end
        r = math.min(r, math.max(gap - th.reach, d - th.reach - L))
        -- or turning first, then lunging anywhere
        if loose > 0 then
            r = math.min(r, flat(q - c).Magnitude - (th.reach + Lunge.distAt(loose - 0.1) * th.lunge))
        end
    end
    return r
end
-- Scored on what a dodge can beat: their run and lunge while they're still going the way they were (until
-- the dash is over and a bit after), plus how far clear of them you end up, minus ending in their lane.
local TAN_CONE = math.tan(math.rad(Lunge.angle))
function Dodge.score(E, p, threats, spec, dur, goal, enemy, wall, carrying)
        if type(spec) ~= "table" then
            spec = { D = spec, T = dur }
        end
        local dist = Moves.dist(spec)
        local delay = spec.delay or 0
        local total = delay + spec.T
        local tanCone = TAN_CONE
        local room = 30
        local out = false
        -- a wall in the way stops the dash there (and you against it)
        local go = wall and math.max(0, wall - 2) or dist
        local endQ = p + E * go
        local carry = SPRINT * (spec.slow and 0.35 or 0.6)
        -- the move (stopped first for a stutter or a windup), then a moment of its carry: they've reacted by
        -- then and can turn and come anywhere, so that counts in full. While a move makes you uncatchable
        -- (Body Feint, Hurdle) nothing counts; with the smaller box (backdash, sidestep, roll...) a little less.
        for i = 1, 12 do
            local t, q
            if i <= 10 then
                t = total * i / 10
                q = p + E * math.min(Moves.along(spec, t), go)
            else
                t = total + (i - 10) * 0.1
                q = endQ + E * (carry * (i - 10) * 0.1)
            end
            if math.abs(q.Z) > HW - 2 or math.abs(q.X) > HL - 1 then
                out = true
            end
            if not (spec.safe and t <= spec.safe) then
                local bonus = (spec.small and t <= spec.small and 0.8 or 0) - (spec.big and 1.5 or 0)
                for _, th in threats do
                    local r = Dodge.room(th, q, t, false) + bonus
                    if r < room then
                        room = r
                    end
                end
            end
        end
        local score = room + (out and -30 or 0)
        if wall then
            -- pinned on a barrier with them coming: never worth it
            score -= 6 + 20 * (1 - go / math.max(dist, 1))
        end
        for _, th in threats do
            if th.pos then
                -- never toward anyone close: the one thing a dodge must not do
                local to = flat(th.pos - p)
                local dTo = to.Magnitude
                if dTo > 0.5 and dTo < 25 then
                    local toward = E:Dot(to / dTo)
                    if toward > 0.15 then
                        score -= 60 * (toward - 0.15) * (1 - dTo / 25) + 10
                    end
                end
                local c = th.pos + (th.vel or Vector3.zero) * (th.tr or 0.25)
                -- clear of them once they can turn
                score += 0.25 * math.min(flat(endQ - c).Magnitude - th.reach, 30)
                -- still in the lane of someone running at you: they're already going there
                if th.head then
                    local rel = flat(endQ - th.pos)
                    local along = rel:Dot(th.head)
                    if along > 0 then
                        local lateral = (rel - th.head * along).Magnitude
                        local lane = th.reach + along * tanCone
                        if lateral < lane then
                            score -= 8 * (1 - lateral / lane)
                        end
                    end
                end
            end
        end
        -- Ending safe: their zone is safe AND where the flags are; your half is safe but only where you want to be
        -- with a flag. Going for a flag, a dodge that throws you back home is a run wasted.
        if Game.inZone(enemy, endQ) then
            score += carrying and 3 or 7
        elseif Game.halfOf(endQ.X) ~= enemy then
            score += carrying and 7 or 1
        end
        if goal then
            score += 5 * E:Dot(goal)
        end
        return score
end
-- Every 10 degrees, then every 5 around the best three: 72 directions' worth for about half the work.
function Dodge.escape(p, threats, spec, dur, goal, enemy)
    if type(spec) ~= "table" then
        spec = { D = spec, T = dur }
    end
    local dist = Moves.dist(spec)
    local me = LocalPlayer.Character
    local carrying = me and me:GetAttribute("Carrying") == true
    local near = {}
    for _, th in threats do
        local at = th.pos or (th.slide and th.slide(0))
        if not at or flat(at - p).Magnitude < 70 then
            near[#near + 1] = th
        end
    end
    local scored = {}
    local function walls(E)
        return Game.wallAt(p, E, dist + 2.5)
    end
    for k = 0, 35 do
        local deg = k * 10
        local E = dirAt(deg)
        scored[#scored + 1] = { deg, Dodge.score(E, p, near, spec, nil, goal, enemy, walls(E), carrying) }
    end
    table.sort(scored, function(a, b)
        return a[2] > b[2]
    end)
    local bestDeg, bestScore = scored[1][1], scored[1][2]
    for i = 1, 3 do
        for _, off in { -5, 5 } do
            local deg = scored[i][1] + off
            local E = dirAt(deg)
            local sc = Dodge.score(E, p, near, spec, nil, goal, enemy, walls(E), carrying)
            if sc > bestScore then
                bestDeg, bestScore = deg, sc
            end
        end
    end
    return dirAt(bestDeg)
end
function Dodge.check(root, why)
    if not (Settings.AutoDodge or Bot.active) then
        return
    end
    local c = LocalPlayer.Character
    local my, enemy = Game.myTeam(), Game.enemyTeam()
    if not (c and my) or c:GetAttribute("Frozen") or Game.phase() ~= "Playing" then
        return
    end
    local p = root.Position
    -- you can only be caught on their half, outside their zone (or in it once your zone time ran out)
    if Game.halfOf(p.X) ~= enemy or Game.safeIn(enemy, p, c) then
        return
    end
    local now, nowS = os.clock(), Game.now()
    if now - Dodge.at < 0.15 then
        return
    end
    local lag = Lunge.lag()
    local myVel = flat(root.AssemblyLinearVelocity)
    local cosCone = math.cos(math.rad(Lunge.angle))
    local threats, hit, cause, lunging = {}, nil, nil, false
    for _, e in People.list do
        local er = e.root
        if not e.ally and e.team and not e.frozen and er.Parent and e.stumble <= 0 then
            local ep = er.Position
            if Game.halfOf(ep.X) == enemy then
                local mul = e.lungeMul or 1
                local look = flat(er.CFrame.LookVector)
                look = look.Magnitude > 0.01 and look.Unit or V3(1, 0, 0)
                local left = (e.char:GetAttribute("SlideUntil") or 0) - nowS
                -- a person's tag is judged on their screen with slack; a bot's by touch, right here
                local catchR = e.isBot and 4.5 or 6.5
                local L = Lag.lungeOf(e.char, nowS)
                if not L and not (left > 0 and left <= Lunge.burst + 0.3) then
                    -- the game's event for it ("Catch" / "Ability"): often here before anything else shows it
                    local own = Intel.slot(e.char, "Own")
                    local u = CATCH_MUL[own] and Intel.use(e.char, own)
                    if u and now - u.start < Lunge.burst then
                        left = Lunge.burst - (now - u.start)
                    end
                end
                -- their lunge: exactly when it's back (the game's events), else from their last slide
                local lIn = Intel.lungeIn(e)
                local lungeReady = (lIn == nil and e.lungeReady) or (lIn ~= nil and lIn <= 0.05)
                -- Against a person, a dodge before they go is what they want (bait it, lunge once it's spent). Their
                -- lunge is answered the moment it really starts, so before that only what couldn't be answered:
                -- a lunge from so close it lands inside about your round trip. The game's bots go by the book
                -- (LungeRange, in their cone), so those are read ahead.
                local early = e.isBot or not Settings.AntiBait
                local answerIn = Intel.rtt() + 0.05
                if L or (left > 0 and left <= Lunge.burst + 0.3) then
                    local slideAt, span, from, reachLeft
                    if L then
                        -- their own report of the lunge: exact start, line and length, in server time
                        slideAt = function(t)
                            return L.at(nowS + t)
                        end
                        from = slideAt(0)
                        span = math.clamp(L.endT - nowS + 0.05, 0, 0.6)
                        reachLeft = flat(L.at(L.endT) - from).Magnitude + catchR + SPRINT * 0.3
                    else
                        -- A lunge on its way, drawn ~lag behind: traced from here, further along than it looks.
                        local dir = e.vel.Magnitude > 40 and e.vel.Unit or look
                        local elapsed = math.max(0, Lunge.burst - left)
                        local drawnAt = math.max(0, elapsed - lag)
                        local base = Lunge.distAt(drawnAt) * mul
                        slideAt = function(t)
                            return ep + dir * (Lunge.distAt(drawnAt + t) * mul - base)
                        end
                        from = ep
                        span = math.min(left + (elapsed - drawnAt), 0.5)
                        reachLeft = Lunge.distAt(Lunge.burst) * mul - base + catchR + SPRINT * 0.3
                    end
                    threats[#threats + 1] = { slide = slideAt }
                    -- only a slide that can still get to you: close enough for what's left of it
                    if flat(from - p).Magnitude > reachLeft + myVel.Magnitude * span then
                        span = -1
                    end
                    for t = 0, span, 0.03 do
                        -- only if it gets to where you'll actually be
                        if flat(slideAt(t) - (p + myVel * t)).Magnitude < catchR then
                            if not hit or t < hit then
                                hit, cause, lunging = t, e.char.Name .. "'s lunge", true
                            end
                            break
                        end
                    end
                else
                    -- where they really are by now (their latest position), not where they're drawn
                    local from = Settings.LeadLag and e.real or ep
                    local ev = e.vel
                    -- Running: committed to that way until they react (a person faster than a bot). Standing or
                    -- slow: nothing to commit to, they can lunge any way right away.
                    local moving = e.vel.Magnitude > 10
                    threats[#threats + 1] = { pos = from, vel = flat(e.vel), head = moving and flat(e.vel).Unit or nil,
                        reach = catchR, lunge = lungeReady and e.lungeMul or nil,
                        tr = moving and (e.isBot and 0.35 or 0.2) or 0 }
                    if Settings.DodgeEarly then
                        local rel = flat(p - from)
                        local d = rel.Magnitude
                        local toMe = d > 0.01 and rel.Unit or look
                        local closing = (ev - myVel):Dot(toMe)
                        -- Coming at you: closest you two get in the next 0.4 s (both keep going as you are),
                        -- and only if they're actually closing in.
                        if closing > 3 then
                            local relV = ev - myVel
                            local relP = flat(from - p)
                            local vv = relV:Dot(relV)
                            local tc = vv > 0 and math.clamp(-relP:Dot(relV) / vv, 0, 0.4) or 0
                            local closest = flat(relP + relV * tc).Magnitude
                            if closest < catchR then
                                -- when they get within reach (not when they're closest)
                                local b2 = relP:Dot(relV)
                                local c2 = relP:Dot(relP) - catchR * catchR
                                local disc = b2 * b2 - vv * c2
                                tc = c2 <= 0 and 0 or (vv > 0 and disc >= 0 and math.max(0, (-b2 - math.sqrt(disc)) / vv) or tc)
                            end
                            if closest < catchR and (early or tc <= answerIn + 0.1) then
                                if not hit or tc < hit then
                                    hit, cause = tc, e.char.Name .. " coming to tag you"
                                end
                            end
                        end
                        -- Waiting for you: lunge ready, standing (or barely moving) right where you're running.
                        -- They go at the last moment, which you'd only see a lag late. Dodges just as you're
                        -- getting into their range, or now if you're already in it.
                        local myIn = myVel:Dot(-toMe)
                        if e.lungeMul and lungeReady and ev.Magnitude < 12 and myIn > 6 and myIn > 0.6 * myVel.Magnitude then
                            -- just as you get into their lunge range (seen a lag late): earlier and they re-aim
                            local range = Lunge.range * math.max(1, e.lungeMul) + 2
                            local facingMe = look:Dot(toMe) >= cosCone - 0.25
                            if (facingMe or not e.isBot) and d - myIn * 0.1 <= range then
                                -- (when the catch would land: you get in range, then their lunge covers the rest)
                                local t = math.max(0, d - range) / math.max(myIn, 1) + Lunge.timeFor(math.max(0, range - catchR) / math.max(mul, 0.3))
                                -- a person: only once a lunge right now would land before you could answer it
                                local now1 = Lunge.timeFor(math.max(0, d - myIn * 0.05 - catchR) / math.max(mul, 0.3))
                                if (early or now1 <= answerIn) and (not hit or t < hit) then
                                    hit, cause = t, e.char.Name .. " waiting to tag you"
                                end
                            end
                        end
                        -- About to lunge, the way the game's bots decide: lunge ready, in LungeRange, facing you
                        -- and running at you.
                        local runAt = ev:Dot(toMe)
                        local facing = (ev.Magnitude > 8 and ev.Unit or look):Dot(toMe) >= cosCone
                        if e.lungeMul and lungeReady and facing and runAt > 10 and closing > 6
                            and d - closing * 0.15 <= Lunge.range * math.max(1, mul) + 1.5 then
                            local t = math.max(0, d - catchR) / math.max(closing, 20)
                            local now1 = Lunge.timeFor(math.max(0, d - closing * 0.05 - catchR) / math.max(mul, 0.3))
                            if (early or now1 <= answerIn) and (not hit or t < hit) then
                                hit, cause = t, e.char.Name .. " lining up a lunge"
                            end
                        end
                    end
                end
            end
        end
    end
    if not hit then
        return
    end
    local name = Moves.equipped("Enemy")
    local speed = math.max(myVel.Magnitude, 16)
    local spec = Moves.spec(name, speed)
    -- plain running: what you get without a move (or with one that isn't ready)
    local run = { D = SPRINT * 0.3, T = 0.3 }
    local useMove = spec.kind ~= "util" and Moves.ready(name, "Enemy")
    local holding = false
    -- Protection that only lasts a moment (Body Feint / Hurdle: 0.45 s nobody can catch you) is wasted if it
    -- runs out before the lunge gets there: those go only once the catch is inside that window. A long smaller
    -- box (Shadow Step) goes when a lunge is coming or about to.
    if useMove and spec.safe and hit > spec.safe - 0.08 then
        useMove, holding = false, true
    elseif useMove and spec.kind == "guard" and not spec.safe and not lunging and hit > 0.5 then
        useMove, holding = false, true
    end
    local useSpec = (useMove and spec.kind == "dash") and spec or run
    local goal = Dodge.goal(root, my, enemy)
    local E = Dodge.escape(p, threats, useSpec, nil, goal, enemy)
    -- A juke already going keeps its way: re-picked every frame, two near-equal ways (left / right of the lunge)
    -- swap back and forth and you run straight down its line. Only a clearly better way replaces it.
    if not useMove and Dodge.steerDir and now < Dodge.steerUntil and Dodge.juking then
        local carrying = c:GetAttribute("Carrying") == true
        local old = Dodge.score(Dodge.steerDir, p, threats, useSpec, nil, goal, enemy, Game.wallAt(p, Dodge.steerDir, Moves.dist(useSpec) + 2.5), carrying)
        local new = Dodge.score(E, p, threats, useSpec, nil, goal, enemy, Game.wallAt(p, E, Moves.dist(useSpec) + 2.5), carrying)
        if new < old + 4 then
            E = Dodge.steerDir
        end
    end
    local fired = false
    if useMove then
        if spec.kind == "dash" then
            fired = Moves.fireAt(root, name, spec, E, speed)
        else
            fired = Moves.fire(root, name, nil, nil, nil)
        end
    end
    if holding then
        Dodge.status = ("Holding %s for %s (%.2f s out)"):format(name, cause, hit)
        if not (Bot.active or lunging) then
            return
        end
    end
    if fired then
        Dodge.at = now
        Dodge.status = ("Dodged %s with %s"):format(cause, name)
    elseif not holding and (Settings.DodgeSteer or Bot.active) then
        -- nothing ready: get away by running
        Dodge.status = ("Juked %s (%s)"):format(cause, name ~= "" and name .. " not ready" or "no dodge equipped")
    end
    -- Taking your stick: the bot always. While you play, only for a lunge really coming or to carry the dash
    -- you just did, briefly. A guess that someone might lunge doesn't take it.
    if Bot.active then
        Dodge.steerDir = E
        Dodge.steerUntil = now + (fired and 0.4 or 0.3)
    elseif Settings.DodgeSteer and (fired or lunging) then
        Dodge.steerDir = E
        -- a juke lasts till the lunge has gone by (when it would have got you, and a bit), not a fixed blip
        Dodge.steerUntil = now + (fired and 0.2 or math.clamp(hit + 0.2, 0.25, 0.6))
        Dodge.juking = not fired
    end
end
-- every Sync batch (30 a second, the lunger's own report of a lunge in it): checked as it lands
task.spawn(function()
    local remotes = CTF:WaitForChild("Remotes", 30)
    local out = remotes and remotes:WaitForChild("SyncOut", 30)
    if out and alive() then
        connect(out.OnClientEvent, function()
            -- after the game's own handler has put the new samples in
            task.defer(function()
                local _, root = Game.char()
                if root and alive() then
                    pcall(Dodge.check, root, "sync")
                end
            end)
        end)
    end
end)
People.onSlide = function()
    local _, root = Game.char()
    if root then
        pcall(Dodge.check, root, "lunge")
    end
end

--// Auto lunge \\--
-- Your equipped move on your half, aimed where it meets them. Catch moves (the lunge, Lunge, tackle, power
-- slide) reach along the game's slide curve; every other move works as a gap closer, since touching them on
-- your half catches them: backdash, sidestep, skid stop, roll, zig dash, feint, spin, short slide, burst,
-- boost (each modelled as its distance over its time), and grow / arms out right on top of them.
-- Someone mid-slide or mid-dash can't be caught until it ends, so for them it aims at where the slide ends
-- and times the move to land just as it does (going early would pass them by). Otherwise it goes when they
-- can't get away: close enough not to react, their dodge just used, a flag on them, side-on or running away
-- (the game's bots dodge 1 in 2 from the front, 1 in 5 from the side, never from behind), or now-or-never.
local Assist = { lungeAt = 0 }
Assist.lungeStatus = "Watching"
-- moves that make your catch box bigger (Huge: 2x size; Arms Out: 2.6x wide): fired as they come close
local GROW_BOX = { grow = 2, armsout = 3 }
local BOT_DODGE = { front = 0.5, side = 0.2, behind = 0 }
pcall(function()
    BOT_DODGE.front = Config.Bots.DodgeChanceFront or Config.Bots.DodgeChance or BOT_DODGE.front
    BOT_DODGE.side = Config.Bots.DodgeChanceSide or BOT_DODGE.side
    BOT_DODGE.behind = Config.Bots.DodgeChanceBehind or BOT_DODGE.behind
end)
-- How sure a catch is: their ways out once they see you go, each played forward against your move. Returns the
-- share covered (0..1) and the aim covering the most. at(s): their path if they keep going; run: their run;
-- reach(s): how far your move has taken you along the aim at s; box: touch distance.
Assist.coverCache = setmetatable({}, { __mode = "k" })
function Assist.cover(e, at, run, p, aim, reach, horizon, box, still, now, info)
    -- worked out at most ~12 times a second per person (it's the heaviest thing here)
    local cached = Assist.coverCache[e.char]
    -- they just used something (their dodge went): what was covered changes at once
    local ir = Intel.by[e.char]
    local stamp = (e.dodgeAt or 0) + (ir and ir.uses or 0) * 1000
    if cached and cached.stamp ~= stamp then
        cached = nil
    end
    if cached and now - cached.at < 0.08 and (cached.p - p).Magnitude < 1.5 then
        return cached.c, cached.aim
    end
    -- two fresh ones a frame at most: the rest wait a frame or two (no spikes with a crowd)
    if cached and now - cached.at < 0.3 and (Assist.coverBudget or 0) <= 0 then
        return cached.c, cached.aim
    end
    Assist.coverBudget = (Assist.coverBudget or 0) - 1
    local c, A = Assist.coverNow(e, at, run, p, aim, reach, horizon, box, still, now, info)
    Assist.coverCache[e.char] = { at = now, p = p, c = c, aim = A, stamp = stamp }
    return c, A
end
function Assist.coverNow(e, at, run, p, aim, reach, horizon, box, still, now, info)
    info = info or {}
    local spd = run.Magnitude
    local fwd = spd > 2 and run.Unit or (e.look.Magnitude > 0.01 and e.look.Unit or V3(1, 0, 0))
    local away = flat(e.pos - p)
    away = away.Magnitude > 0.01 and away.Unit or fwd
    -- what they dodge with (their Enemy slot: they're on your half) and whether it's back yet
    local theirs = e.char:GetAttribute("Enemy") or "backdash"
    local spec = Moves.spec(theirs, math.max(spd, 16))
    local cd = 1.6
    if Loadout and Loadout.cooldown then
        local ok, r = pcall(Loadout.cooldown, theirs)
        cd = ok and type(r) == "number" and r or cd
    end
    -- How soon they react to your move (learnt per person, Intel.react), and when their dodge can go: exactly,
    -- from the game's events (spent: not before it's back, even if they'd like to), else guessed from a burst.
    local r = info.react or (e.isBot and 0.28 or 0.16)
    local ready, dodgeFrom = false, r
    if info.dodgeIn ~= nil then
        dodgeFrom = math.max(r, info.dodgeIn)
        ready = spec.kind ~= "util" and dodgeFrom < horizon + 0.2
    else
        ready = spec.kind ~= "util" and now - (e.dodgeAt or -99) >= cd
    end
    local opts = {}
    local function add(dir, w, sp, kind)
        opts[#opts + 1] = { dir = dir, w = w, spec = sp, kind = kind, from = sp and dodgeFrom or r }
    end
    add(nil, 1, nil, "keep")
    add(nil, 0.25, nil, "stop")
    add(-fwd, 0.25, nil, "turn")
    if ready then
        local total = 1.6
        if e.isBot then
            -- the game's bots only dodge some of the time: from the front, the side, behind (Config.Bots)
            local B = BOT_DODGE
            local facing = fwd:Dot(-away)
            local chance = facing > 0.5 and B.front or facing > -0.5 and B.side or B.behind
            total = 3 * chance
        end
        if spec.kind == "guard" then
            add(nil, total, spec, "guard")
        elseif spec.shape == "back" then
            add(-fwd, total, spec, "dash")
        elseif spec.shape == "side" then
            local sd = V3(-fwd.Z, 0, fwd.X)
            add(sd, total / 2, spec, "dash")
            add(-sd, total / 2, spec, "dash")
        else
            -- aimable any way (a script picks the best): spread around "away from you"
            for _, deg in { -100, -55, 0, 55, 100 } do
                local a = math.rad(deg)
                local sd = V3(-away.Z, 0, away.X)
                add((away * math.cos(a) + sd * math.sin(a)).Unit, total / 5, spec, "dash")
            end
        end
    end
    local function pathOf(o, s)
        local r0 = o.from
        if s <= r0 or o.kind == "keep" or o.kind == "guard" then
            return at(s)
        end
        local base = at(r0)
        local u = s - r0
        if o.kind == "stop" then
            return base
        elseif o.kind == "turn" then
            return base + o.dir * (SPRINT * 0.8 * math.max(0, u - 0.1))
        end
        local d = Moves.along(o.spec, u)
        local tEnd = (o.spec.delay or 0) + o.spec.T
        if u > tEnd then
            d += SPRINT * 0.6 * (u - tEnd)
        end
        local q = base + o.dir * d
        return V3(math.clamp(q.X, -HL, HL), q.Y, math.clamp(q.Z, -HW + 1, HW - 1))
    end
    local function caught(o, A)
        local r0 = o.from
        for s = 0.04, horizon + 0.25, 0.04 do
            local q = pathOf(o, s)
            local b = box
            if o.kind == "guard" and s > r0 then
                if o.spec.safe and s <= r0 + o.spec.safe then
                    b = -1
                elseif o.spec.small and s <= r0 + o.spec.small then
                    b = box - 0.8
                end
            elseif o.kind == "dash" and s > r0 and o.spec.small and s <= r0 + o.spec.small then
                b = box - 0.8
            end
            if o.kind == "dash" and o.spec.safe and s > r0 and s <= r0 + o.spec.safe then
                b = -1
            end
            local mine = still and p or (p + A * reach(s))
            if b > 0 and flat(q - mine).Magnitude <= b then
                return true
            end
        end
        return false
    end
    local wsum = 0
    for _, o in opts do
        wsum += o.w
    end
    local bestC, bestA = -1, aim
    local aims = { aim }
    if not still then
        local sd = V3(-aim.Z, 0, aim.X)
        for _, deg in { -16, -8, 8, 16 } do
            local a = math.rad(deg)
            aims[#aims + 1] = (aim * math.cos(a) + sd * math.sin(a)).Unit
        end
        -- and right at where each way out would have them when your move gets there
        for _, o in opts do
            if o.kind ~= "keep" and #aims < 10 then
                for s = 0.06, horizon + 0.2, 0.06 do
                    local q = pathOf(o, s)
                    local to = flat(q - p)
                    if to.Magnitude - box <= reach(s) then
                        if to.Magnitude > 0.5 then
                            aims[#aims + 1] = to.Unit
                        end
                        break
                    end
                end
            end
        end
    end
    for _, A in aims do
        local c, left = 0, wsum
        for _, o in opts do
            left -= o.w
            if caught(o, A) then
                c += o.w
            end
            -- can't beat the best any more
            if (c + left) / wsum <= bestC + 0.01 then
                break
            end
        end
        c /= wsum
        if c > bestC + 0.01 then
            bestC, bestA = c, A
            if c >= 0.999 then
                break
            end
        end
    end
    return bestC, bestA
end
function Assist.lunge(root, my)
    local now = os.clock()
    if now - Assist.lungeAt < 0.25 or Game.halfOf(root.Position.X) ~= my then
        return
    end
    local name = Moves.equipped("Own")
    local mul = CATCH_MUL[name]
    local p = root.Position
    local myVel = flat(root.AssemblyLinearVelocity)
    local speed = myVel.Magnitude
    local spec = Moves.spec(name, math.max(speed, 18))
    local dash = not mul and spec.kind == "dash" and spec or nil
    local still = GROW_BOX[name] ~= nil
    if not (mul or dash or still) then
        return
    end
    local ctx = Game.findCtx()
    if ctx and not Moves.ready(name, "Own") then
        return
    elseif not ctx and Game.cooldown("Catch") > 0 then
        return
    end
    local kind = (mul or spec.shape == "fwd") and "fwd" or spec.shape
    -- moves that go sideways / backwards are aimed whatever way you run; with aiming off only straight ahead
    if not Settings.LungeAim and kind ~= "fwd" and not still then
        return
    end
    local item = Moves.item(name)
    local tscale, windup, horizon, box
    if mul then
        tscale = (name == "lunge" and (item.Reach or 0.5) or (item.TimeMul or 1))
        windup = name == "powerslide" and (item.Windup or 0.3) or 0
        horizon, box = Lunge.burst * tscale + windup, 3
    elseif dash then
        horizon, box = (dash.delay or 0) + dash.T + 0.2, 3.5
    else
        -- bigger for seconds: worth it when they'll be inside it soon
        horizon, box = 0.5, 3 + GROW_BOX[name]
    end
    local slideLen = mul and Lunge.dist * mul
    local function reach(s)
        if mul then
            -- the slide's own speed curve, over its (scaled) time
            local u = (s - windup) / tscale
            return Lunge.distAt(u) * slideLen / Lunge.dist
        elseif dash then
            local tEnd = (dash.delay or 0) + dash.T
            return Moves.along(dash, s) + math.max(0, s - tEnd) * SPRINT * 0.5
        end
        return 0
    end
    local lag = Lunge.lag()
    local nowS = Game.now()
    local best
    Assist.coverBudget = 2
    for _, e in People.list do
        local er = e.root
        if not e.ally and e.team and not e.frozen and not e.locked and er.Parent then
            local ep = er.Position
            -- Lead for lag: the server judges the tag against where they were at most 0.25 s ago, which is
            -- ahead of where they're drawn. Sending tags yourself, aim right there; else between the two, so
            -- you touch them on screen and still land inside the server's check.
            if Settings.LeadLag and e.behind > 0.5 then
                ep = Settings.SendTags and e.checked or ep:Lerp(e.checked, 0.5)
            end
            -- (stumbling after a slide of their own they can't do anything: open, not off limits)
            if Game.halfOf(ep.X) == my and not Game.safeIn(my, ep, e.char) then
                local ev = e.vel
                -- how far behind now the spot you aim at is (the server checks them that far back)
                local shift = 0
                if Settings.LeadLag and e.behind > 0.5 and e.checkAt then
                    shift = math.max(0, nowS - e.checkAt) * (Settings.SendTags and 1 or 0.5)
                end
                local dodgeIn = Intel.dodgeIn(e)
                local dash = Intel.dashing(e)
                local spd = ev.Magnitude
                -- mid-slide / mid-dash: where and when (as you see them) it ends
                local tEnd, endPos = 0, ep
                local vy = er.AssemblyLinearVelocity.Y
                local dashLeft
                if e.slideLeft > 0 and e.slideLeft < 1.2 then
                    tEnd = e.slideLeft + lag * 0.5
                elseif dash and dash.left + shift > 0.02 then
                    -- mid-dash (the game told us what and when): it ends exactly then, and their dodge is spent
                    tEnd = dash.left + shift
                    local back = math.min(dash.elapsed, shift)
                    dashLeft = math.max(0, Moves.dist(dash.spec) - Moves.along(dash.spec, math.max(0, dash.elapsed - back)))
                    if dash.spec.kind == "guard" then
                        dashLeft = spd * tEnd
                    end
                elseif vy > 6 then
                    -- in the air (a Hurdle): nobody can catch them till they land, and they're open right then
                    tEnd = math.min(1, 2 * vy / math.max(Workspace.Gravity, 1))
                elseif spd > 40 then
                    tEnd = 0.18
                end
                -- a flag carrier heads home: bend their run toward their half a little
                local run = ev
                if e.carrying and spd > 4 then
                    local home = V3(Game.sign(e.team), 0, 0)
                    run = (ev.Unit * 0.75 + home * 0.25).Unit * spd
                end
                -- they stop at walls and the field's edge, they don't run through them
                local travel = math.huge
                if spd > 1 then
                    local w = Game.wallAt(ep, run.Unit, spd * (horizon + 0.3) + 2)
                    if w then
                        travel = math.max(0, w - 1.5)
                    end
                end
                if tEnd > 0 then
                    local dir = (dash and dash.dir and dash.dir.Magnitude > 0.1 and dash.dir.Unit) or (spd > 4 and ev.Unit) or e.look
                    endPos = ep + dir * math.min(dashLeft or spd * tEnd * 0.5, travel)
                end
                local function at(s)
                    local q
                    if tEnd > 0 then
                        q = s >= tEnd and endPos or ep:Lerp(endPos, s / tEnd)
                    elseif spd > 1 then
                        q = ep + run.Unit * math.min(spd * s, travel)
                    else
                        q = ep
                    end
                    return V3(math.clamp(q.X, -HL, HL), q.Y, math.clamp(q.Z, -HW + 1, HW - 1))
                end
                local meet
                local from = tEnd > 0 and tEnd or 0.03
                for s = from, from + horizon, 0.03 do
                    if s - from > horizon then
                        break
                    end
                    if flat(at(s) - p).Magnitude - box <= reach(s) then
                        meet = s
                        break
                    end
                end
                -- for a slide: if your move would get to the end spot well before they do, wait
                if meet and tEnd > 0 and not still then
                    local need = flat(endPos - p).Magnitude - box
                    for s = 0.03, tEnd, 0.03 do
                        if reach(s) >= need then
                            if s < tEnd - 0.08 then
                                meet = nil
                            end
                            break
                        end
                    end
                end
                -- Close enough to just run into: running gets there inside Run into them (they keep going as they
                -- are; mid-slide, where it ends), so the lunge and the stumble after it are saved for when it's
                -- needed. Only for a lunge (a dash or grow leaves you free), not on someone charging at you (a
                -- lunge covers their dodge too), and not if they're about to be safe by then.
                if meet and mul and Settings.WalkCatch > 0 then
                    local mySp = math.max(speed, runSpeed())
                    local target = tEnd > 0 and endPos or ep
                    local tv = tEnd > 0 and Vector3.zero or flat(run)
                    local rel = flat(target - p)
                    local charging = rel.Magnitude > 0.01 and tv:Dot(-rel.Unit) > mySp * 0.5
                    local tw
                    if rel.Magnitude <= box then
                        tw = 0
                    elseif not charging then
                        tw = Bot.intercept(rel - rel.Unit * box, tv, mySp)
                    end
                    if tw then
                        tw = math.max(tw, tEnd)
                    end
                    if tw and tw <= Settings.WalkCatch then
                        local q = at(tw + 0.1)
                        if Game.halfOf(q.X) == my and not Game.safeIn(my, q, e.char) and math.abs(q.X) > 3 then
                            meet = nil
                            if not best then
                                Assist.lungeStatus = ("Running into %s (%.2f s away): saving the lunge"):format(e.char.Name, tw)
                            end
                        end
                    end
                end
                if meet then
                    local spot = at(meet)
                    local aim = flat(spot - p)
                    aim = aim.Magnitude > 0.01 and aim.Unit or (speed > 1 and myVel.Unit or V3(1, 0, 0))
                    local ok = Game.halfOf(spot.X) == my and not Game.safeIn(my, spot, e.char)
                    -- nothing solid between you and where you'd meet (your slide would stop on it)
                    if ok then
                        local dd = flat(spot - p).Magnitude
                        local w = Game.wallAt(p, aim, dd)
                        if w and w < dd - box then
                            ok = false
                        end
                    end
                    -- while you play: a forward lunge only bends so far from where you're running
                    if ok and kind == "fwd" and not Bot.active and speed > 4 then
                        local limit = Settings.LungeAim and math.cos(math.rad(70)) or math.cos(math.rad(12))
                        ok = myVel.Unit:Dot(aim) >= limit
                    end
                    if ok then
                        -- Mid-slide / in the air: they can't do anything till it ends, so it's a sure thing. Otherwise
                        -- every way out they have (keep running, stop, turn back, their own dodge fired any way it
                        -- goes, once they've seen you go) is played against your move, and the aim that covers the
                        -- most of them is used; it goes when that's nearly all of them.
                        local cover, bestAim = 1, aim
                        if tEnd <= 0 then
                            cover, bestAim = Assist.cover(e, at, run, p, aim, reach, horizon, box, still, now,
                                { react = Intel.react(e) + shift * 0.5, dodgeIn = dodgeIn and (dodgeIn + shift) or nil })
                        end
                        -- now or never: they're about to be safe (over the line, into your zone) or carry a flag
                        local leaving = math.abs(spot.X) < 12 or Game.inZone(my, at(meet + 0.4), 2)
                        local sure = math.clamp(Settings.LungeSure / 100, 0.3, 1) - 0.001
                        local need = (e.carrying or leaving) and math.min(0.5, sure) or sure
                        if cover >= need then
                            local score = meet - (e.carrying and 0.3 or 0) - cover * 0.2
                            if not best or score < best.score then
                                best = { score = score, aim = bestAim, who = e.char.Name, char = e.char, meet = meet, slid = tEnd > 0, cover = cover,
                                    spent = dodgeIn and dodgeIn > meet and Intel.slot(e.char, "Enemy") or nil }
                            end
                        elseif not best then
                            Assist.lungeStatus = ("Waiting on %s: %d%% of their ways out covered%s"):format(e.char.Name, cover * 100,
                                dodgeIn == nil and "" or dodgeIn > 0 and (" (their dodge back in %.1fs)"):format(dodgeIn) or " (their dodge is ready)")
                        end
                    end
                end
            end
        end
    end
    if not best then
        return
    end
    local fired
    if still then
        fired = Moves.fire(root, name, nil, nil, nil)
    else
        local A = (kind == "fwd" and not Settings.LungeAim and speed > 1) and myVel.Unit or best.aim
        local sp = mul and { shape = "fwd" } or spec
        -- a two-leg move (Zig Dash) on someone inside its first leg: that leg goes at them
        if not mul and spec.first and best.meet <= spec.first.T + 0.05 then
            sp = spec.first
        end
        fired = Moves.fireAt(root, name, sp, A, math.max(speed, 18))
    end
    if fired then
        Assist.lungeAt = now
        if mul then
            Intel.lunged(best.char)
            Assist.homing = { char = best.char, untilT = now + Lunge.burst * tscale + windup + 0.1 }
        end
        Assist.lungeStatus = ("%s at %s (meets in %.2f s, %s)"):format(name, best.who, best.meet,
            best.slid and "end of their dash" or best.spent and ("their %s is spent"):format(best.spent)
            or ("%d%% of their ways out covered"):format((best.cover or 1) * 100))
    end
end
-- Homing lunge. The game's slide goes dead straight along the way it started (CTF_Move reads burst.dir every
-- frame and never turns it), so whatever they do after you go, you slide past where they were. This turns
-- that same burst.dir each frame toward where the server checks them (their lag spot, led by how long the
-- slide still needs to get there), at most Lunge homing degrees a second (a full-speed run turns 220). The
-- game faces you along it and reports it in its own position stream, so it's an ordinary slide that bends.
function Assist.home(root, my)
    local now = os.clock()
    local ctx = Game.ctx
    local burst = ctx and rawget(ctx, "burst")
    -- your own lunge (not the auto one): it homes on whoever's in front of it on your half
    if not Assist.homing and type(burst) == "table" and burst.profile == "Slide" and burst ~= Assist.seenBurst
        and typeof(burst.dir) == "Vector3" and Game.halfOf(root.Position.X) == my then
        Assist.seenBurst = burst
        local dir = flat(burst.dir)
        local bestE, bestD
        for _, e in People.list do
            if not e.ally and e.team and not e.frozen and e.root.Parent then
                local q = (Settings.LeadLag and e.checked) or e.root.Position
                local rel = flat(q - root.Position)
                local d = rel.Magnitude
                if d < 26 and d > 0.5 and dir.Magnitude > 0.01 and dir.Unit:Dot(rel / d) > 0.5 and Game.halfOf(q.X) == my
                    and not Game.safeIn(my, q, e.char) and (not bestD or d < bestD) then
                    bestE, bestD = e, d
                end
            end
        end
        if bestE then
            local left = type(burst.untilT) == "number" and math.max(0, burst.untilT - now) or Lunge.burst
            Assist.homing = { char = bestE.char, untilT = now + left + 0.05 }
        end
    end
    local h = Assist.homing
    if not h then
        return
    end
    if type(burst) == "table" then
        Assist.seenBurst = burst
    end
    if now > h.untilT or Settings.LungeHome <= 0 or not (type(burst) == "table" and burst.profile == "Slide" and typeof(burst.dir) == "Vector3") then
        if now > h.untilT then
            Assist.homing = nil
        end
        return
    end
    local e = People.byChar and People.byChar[h.char]
    if not e or e.frozen or not e.root.Parent then
        Assist.homing = nil
        return
    end
    local p = root.Position
    -- where the server checks them (as Lead for lag aims), else where they're drawn
    local q = (Settings.LeadLag and e.checked) or e.root.Position
    local rel = flat(q - p)
    local d = rel.Magnitude
    local dir = flat(burst.dir)
    if d < 0.5 or dir.Magnitude < 0.01 then
        return
    end
    dir = dir.Unit
    -- gone past them: leave the slide alone
    if dir:Dot(rel / d) < -0.2 then
        Assist.homing = nil
        return
    end
    -- led by how long the slide takes to get there at its speed now
    local sp = math.max(type(burst.speed) == "number" and burst.speed or 40, 20)
    local lead = math.clamp(d / sp, 0, 0.35)
    local T = q + flat(e.vel) * lead
    -- not over the middle or into your own zone after them (they're safe there; you'd be stuck there)
    if Game.halfOf(T.X) ~= my or Game.safeIn(my, T, e.char) then
        T = q
    end
    local want = flat(T - p)
    if want.Magnitude < 0.3 then
        return
    end
    want = want.Unit
    local ang = math.acos(math.clamp(dir:Dot(want), -1, 1))
    local maxTurn = math.rad(Settings.LungeHome) * math.clamp(now - (h.at or now - 1 / 60), 1 / 240, 0.05)
    h.at = now
    if ang > 0.002 then
        local k = math.min(1, maxTurn / ang)
        local nd = dir:Lerp(want, k)
        if nd.Magnitude > 0.001 then
            burst.dir = nd.Unit
            h.turned = (h.turned or 0) + math.deg(math.min(ang, maxTurn))
        end
    end
end
-- the moment anyone uses anything: check straight away (a dodge spent is the time to go; a lunge coming, to dodge)
Intel.onUse = function()
    task.defer(function()
        local c, root = Game.char()
        local my = Game.myTeam()
        if not (root and my and alive()) or Game.phase() ~= "Playing" or c:GetAttribute("Frozen") then
            return
        end
        if Settings.AutoDodge or Bot.active then
            pcall(Dodge.check, root, "event")
        end
        if Settings.AutoLunge or Bot.active then
            pcall(Assist.lunge, root, my)
        end
    end)
end
-- Your move on this half, aimed the way you're going (your stick / keys, else the camera): a backdash is fired
-- as if you ran the other way, so it throws you forward.
function Assist.dashForward()
    local c, root, hum = Game.char()
    local my = Game.myTeam()
    if not (c and my) then
        return
    end
    local slot = Game.halfOf(root.Position.X) == my and "Own" or "Enemy"
    local name = Moves.equipped(slot)
    local spec = Moves.spec(name, flat(root.AssemblyLinearVelocity).Magnitude)
    if spec.kind ~= "dash" then
        notify(tostring(name) .. " doesn't move you", 2)
        return
    end
    if Game.ctx and not Moves.ready(name, slot) then
        return
    end
    local dir = flat(hum.MoveDirection)
    if dir.Magnitude < 0.1 then
        dir = flat(Workspace.CurrentCamera.CFrame.LookVector)
    end
    if dir.Magnitude < 0.01 then
        return
    end
    dir = dir.Unit
    local speed = math.max(flat(root.AssemblyLinearVelocity).Magnitude, 16)
    if Moves.fireAt(root, name, spec, dir, speed) then
        Dodge.at = os.clock()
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
        local to = flat(best - p).Unit
        -- only when you're already heading that way (or not pushing at all): never yanks you off your line
        local wish = Steer.wish()
        if wish and wish:Dot(to) < 0.5 then
            return nil
        end
        return to
    end
    return nil
end

--// Sending tags yourself \\--
-- The game only sends a tag when you touch them where they're drawn, with that drawing's time; drawn more than
-- 0.25 s late, the server checks it against where they were 0.25 s ago and says "too far". This sends the
-- same tag (Action "Hit": them, server time, your position, their position, its time) the moment you're
-- within reach of where the server will actually check them, stamped with a time inside its window and the
-- position the game's own Sync history has for that time. Same rules as the game's tags: you on your half,
-- them on your half outside your zone, nobody frozen, at most one per person per 0.3 s.
-- How the server judges a tag (CTF_Config.Tag / .Hitbox): the position you claim for yourself may be up to
-- ClaimMeSlack (14) studs off where it has you, theirs up to ClaimThemSlack (9) off where it had them at the
-- claimed time (rewound at most MaxRewind), and the two claimed hitboxes (4 wide, 1.6 deep, turned with each
-- body: CTF_Shared.BoxGap) may be ClaimSlack (2) apart. So a claim can put you and them closer together than you
-- are, inside those slacks: "Claim reach". How much it gets away with is learnt from the server's answers
-- (ClaimNo = too far, Frozen = caught) when Learn is on.
-- Rewind reach: the server checks them where they were at the time the tag is stamped with, as far back as its
-- rewind allows (Tag.MaxRewind 0.3, for the runner RunnerRewindMax 0.2 + RunnerRewindExtra 0.05). The game stamps
-- the moment it draws them; any moment in that window is just as valid. Someone running 2-3 studs ahead of you
-- was standing where you are a tenth of a second ago, so the stamp goes on the moment in the window when they
-- were closest to you. How deep into the window it goes is learnt too (a "too far" on a deep one backs it off).
local Tags = { at = {}, last = -math.huge, sent = 0, caught = 0, rejected = 0, status = "Off", scale = 0.6, pending = {}, depth = 0.9 }
local TAG_WINDOW = 0.25
pcall(function()
    TAG_WINDOW = math.min(Config.Tag.MaxRewind or 0.3, (Config.Tag.RunnerRewindMax or 0.2) + (Config.Tag.RunnerRewindExtra or 0.05))
end)
local TAG_SLACK, ME_SLACK, THEM_SLACK = 2, 14, 9
pcall(function()
    TAG_SLACK = Config.Tag.ClaimSlack or TAG_SLACK
    ME_SLACK = Config.Hitbox.ClaimMeSlack or ME_SLACK
    THEM_SLACK = Config.Hitbox.ClaimThemSlack or THEM_SLACK
end)
local BOX = Vector3.new(4, 5, 1.6)
pcall(function()
    BOX = Shared.HitboxSize or BOX
end)
local function boxOf(c)
    local h = c and c:FindFirstChild("CTF_Hitbox")
    return h and h:IsA("BasePart") and h.Size or BOX
end
-- the gap between two hitboxes the way the game measures it (centre line, each box turned with its body)
function Tags.gap(pA, cfA, sA, pB, cfB, sB)
    if Shared and Shared.BoxGap then
        local ok, g = pcall(Shared.BoxGap, pA, cfA, sA, pB, cfB, sB)
        if ok and type(g) == "number" then
            return g
        end
    end
    local d = flat(pB - pA)
    local m = d.Magnitude
    if m < 0.001 then
        return -1
    end
    local n = d / m
    local function half(cf, sz)
        return math.abs(n:Dot(cf.RightVector)) * sz.X / 2 + math.abs(n:Dot(cf.LookVector)) * sz.Z / 2
    end
    return m - half(cfA, sA) - half(cfB, sB)
end
-- the server's answers: ClaimNo (too far) or them getting frozen
function Tags.listen()
    if Tags.listening then
        return
    end
    local action = Game.remote("Action")
    if not action or not action:IsA("RemoteEvent") or not action.OnClientEvent then
        return
    end
    Tags.listening = true
    connect(action.OnClientEvent, function(kind, who)
        if kind ~= "ClaimNo" or typeof(who) ~= "Instance" then
            return
        end
        local pend = Tags.pending[who]
        if pend and os.clock() - pend.at < 0.8 then
            Tags.pending[who] = nil
            Tags.rejected += 1
            if pend.guess then
                Lag.swap[who] = not Lag.swap[who]
                Tags.status = ("Too far on quiet %s by %s: trying the other next"):format(who.Name, pend.guess == "body" and "their body" or "last heard")
                return
            end
            if (pend.rewound or 0) > 0.03 and Settings.ClaimLearn then
                -- a deep stamp: back off how far into the window it goes first
                Tags.depth = math.max(0.2, Tags.depth - 0.2)
                Tags.status = ("Too far on %s (stamped %.2fs back): rewinding less"):format(who.Name, pend.rewound)
                return
            end
            if pend.extra > 0.5 and Settings.ClaimLearn then
                Tags.scale = math.max(0, Tags.scale - 0.15)
            end
            Tags.status = ("Too far on %s (claimed %.1f studs closer)"):format(who.Name, pend.extra)
        end
    end)
end
function Tags.settle()
    local now = os.clock()
    for who, pend in Tags.pending do
        if who:GetAttribute("Frozen") then
            Tags.pending[who] = nil
            Tags.caught += 1
            if Settings.ClaimLearn then
                Tags.scale = math.min(1, Tags.scale + 0.05)
                if (pend.rewound or 0) > 0.03 then
                    Tags.depth = math.min(1, Tags.depth + 0.05)
                end
            end
            Tags.status = ("Caught %s (claimed %.1f studs closer%s)"):format(who.Name, pend.extra,
                (pend.rewound or 0) > 0.03 and (", stamped %.2fs back"):format(pend.rewound) or "")
        elseif now - pend.at > 0.8 then
            Tags.pending[who] = nil
        end
    end
end
function Tags.step(root, my)
    if not Settings.SendTags then
        Tags.status = "Off"
        return
    end
    Tags.listen()
    Tags.settle()
    local c = LocalPlayer.Character
    local action = Game.remote("Action")
    if not (c and action) or c:GetAttribute("Frozen") then
        return
    end
    local now, nowS = os.clock(), Game.now()
    if (c:GetAttribute("StumbleUntil") or 0) > nowS or now - Tags.last < 0.2 then
        return
    end
    local p = root.Position
    if Game.halfOf(p.X) ~= my then
        return
    end
    local myBox = boxOf(c)
    local scale = Settings.ClaimLearn and Tags.scale or 1
    local meMax = math.min(Settings.ClaimMe, ME_SLACK - 3) * scale
    local themMax = math.min(Settings.ClaimThem, THEM_SLACK - 3) * scale
    for _, e in People.list do
        if not e.ally and e.team and not e.frozen and not e.locked and e.root.Parent and e.checkAt then
            -- worked out fresh, with room inside the server's window for the trip there
            local sync = Lag.sync()
            local d = sync and sync.data[e.char]
            local q, checkAt, sendAt
            local rewound = 0
            if e.stale then
                -- quiet: what the server last heard (with its time) or their body (no time, like the game's own)
                q, checkAt = e.checked, nowS - Lag.rewind + 0.08
                sendAt = e.guess ~= "body" and checkAt or nil
            else
                checkAt = d and d.rt and math.max(d.rt, nowS - Lag.rewind + 0.08) or e.checkAt
                local okQ
                okQ, q = pcall(sync.at, d and d.s, checkAt)
                if not (okQ and typeof(q) == "Vector3") then
                    q, checkAt = e.checked, e.checkAt
                end
                sendAt = checkAt
                -- Rewind reach: the moment in the server's window when they were closest to you
                if Settings.RewindReach and d and type(d.s) == "table" and #d.s > 1 and flat(e.pos - p).Magnitude < 30 then
                    -- as deep as the plain stamp may go (the same 0.08 s for the trip), less while it's learning
                    local lo = math.max(nowS - math.min(Lag.rewind, TAG_WINDOW) + 0.08 + (1 - Tags.depth) * 0.15, d.s[1].t)
                    local hi = math.min(nowS, d.s[#d.s].t)
                    local baseD = flat(q - p).Magnitude
                    local bestD, bestT, bestQ = baseD, checkAt, q
                    local tau = lo
                    while tau <= hi do
                        local okT, qt = pcall(sync.at, d.s, tau)
                        if okT and typeof(qt) == "Vector3" then
                            local dd = flat(qt - p).Magnitude
                            -- (only for a real gain; ties stay on the drawn moment)
                            if dd < bestD - 0.3 then
                                bestD, bestT, bestQ = dd, tau, qt
                            end
                        end
                        tau += 0.01
                    end
                    if bestT ~= checkAt then
                        q, checkAt, sendAt = bestQ, bestT, bestT
                        rewound = math.max(0, (d.rt or bestT) - bestT)
                    end
                end
            end
            -- the server judges where it has them, not where they're drawn, so only that has to be on your half
            if Game.halfOf(q.X) == my and not Game.safeIn(my, q, e.char) and (e.stale or Game.halfOf(e.pos.X) == my or e.behind > 3)
                and now - (Tags.at[e.char] or -99) > 0.3 then
                local theirCF = e.root.CFrame
                local gap = Tags.gap(p, root.CFrame, myBox, q, theirCF, boxOf(e.char))
                -- how much closer the claim has to put you two (keeping half a stud of the slack spare)
                local need = gap - (TAG_SLACK - 0.5)
                local within = need <= 0 or (need <= meMax + themMax and flat(q - p).Magnitude <= Settings.TagReach + meMax + themMax + 4)
                if within then
                    local dir = flat(q - p)
                    dir = dir.Magnitude > 0.01 and dir.Unit or Vector3.zero
                    local meGo = math.clamp(need, 0, meMax)
                    local themGo = math.clamp(need - meGo, 0, themMax)
                    local claimMe = p + dir * meGo
                    local claimThem = q - dir * themGo
                    -- both claims stay where a tag counts
                    if Game.halfOf(claimMe.X) == my and Game.halfOf(claimThem.X) == my and not Game.safeIn(my, claimThem, e.char) then
                        Tags.at[e.char], Tags.last = now, now
                        Tags.sent += 1
                        Tags.pending[e.char] = { at = now, extra = meGo + themGo, guess = e.stale and e.guess or nil, rewound = rewound }
                        pcall(action.FireServer, action, "Hit", e.char, nowS, claimMe, claimThem, sendAt)
                        Tags.status = ("Sent a tag on %s (%.1f studs apart, claimed %.1f closer%s)"):format(e.char.Name, math.max(gap, 0), meGo + themGo,
                            e.stale and (", quiet %.1fs, by %s"):format(e.quiet or 0, e.guess == "body" and "their body" or "last heard") or "")
                        return
                    end
                end
            end
        end
    end
end

--// Force tag \\--
-- Claims alone don't catch someone running 2-3 studs ahead: the game only sends a tag when your hitbox overlaps
-- theirs, and the server checks a runner at most 0.25 s back and favours them by now (RunnerNowSlack), so a
-- touch that isn't real by the time it lands is "too far". Force makes it real: your body steps the last few
-- studs onto them in one frame (a few studs, far inside the anti-cheat's 25 stud margin, and spaced out so the
-- average stays under its 48 studs/s), lands where the server checks them leaning toward where they are by now,
-- the game's own position stream goes out with it, and the tag follows in the same frame with honest positions.
local Force = { last = -math.huge, at = {}, used = 0, status = "Ready", gap = 0.45, each = 0.6 }
-- Where you land: on the line from where the server checks them (q) to where they are by the time your tag
-- lands (n), as near the middle as keeps both within 2.4 studs centre to centre. Boxes 1.6 deep, so that's well
-- inside the server's 2 stud slack against either moment, whichever one it judges by.
local function forceSpot(p, q, n)
    local lean = flat(n - q)
    local L = lean.Magnitude
    local k = L > 0.05 and math.min(L / 2, 2.4) or 0
    local A = L > 0.05 and q + lean.Unit * k or q
    return V3(A.X, p.Y, A.Z)
end
function Force.sendOwn(root)
    -- the game's own position report, right away, so the server has you there before the tag arrives
    local sync = Lag.sync()
    local syncIn = Game.remote("SyncIn")
    if not (SyncShared and SyncShared.encodeOwn and syncIn and sync and sync.on) then
        return
    end
    local okOn, on = pcall(sync.on)
    if not (okOn and on) then
        return
    end
    pcall(function()
        local cf = root.CFrame
        syncIn:FireServer(SyncShared.encodeOwn(Game.now(), cf.Position, SyncShared.yawOf(cf), root.AssemblyLinearVelocity, 0, nil))
    end)
end
function Force.step(root, my)
    if not Settings.ForceTag then
        Force.status = "Off"
        return
    end
    local c = LocalPlayer.Character
    if not c or c:GetAttribute("Frozen") then
        return
    end
    local now, nowS = os.clock(), Game.now()
    if (c:GetAttribute("StumbleUntil") or 0) > nowS or (c:GetAttribute("LockedUntil") or 0) > nowS or now - Force.last < Force.gap then
        return
    end
    local p = root.Position
    if Game.halfOf(p.X) ~= my then
        return
    end
    local sync = Lag.sync()
    if not sync then
        return
    end
    local myBox = boxOf(c)
    local reach = Settings.ForceReach
    local best, bestM, bestE, bestQ
    for _, e in People.list do
        if not e.ally and e.team and not e.frozen and not e.locked and e.root.Parent and not e.stale
            and now - (Force.at[e.char] or -99) > Force.each and Game.halfOf(e.pos.X) == my then
            local d = sync.data and sync.data[e.char]
            if d and type(d.s) == "table" and #d.s > 0 and flat(e.pos - p).Magnitude < reach + 6 then
                -- where the server checks them (as deep as its runner rewind goes) and where they are by the time it does
                local checkAt = math.max(d.rt or 0, nowS - math.min(Lag.rewind, TAG_WINDOW) + 0.08)
                local okQ, q = pcall(sync.at, d.s, checkAt)
                local okN, n = pcall(sync.at, d.s, nowS)
                if okQ and typeof(q) == "Vector3" then
                    n = okN and typeof(n) == "Vector3" and n or q
                    local theirCF = e.root.CFrame
                    local gap = Tags.gap(p, root.CFrame, myBox, q, theirCF, boxOf(e.char))
                    if gap > 0.2 and Game.halfOf(q.X) == my and not Game.safeIn(my, q, e.char) then
                        -- (the server has them about as late as you do: their trip up is about yours)
                        local spot = forceSpot(p, q, n)
                        local move = spot and flat(spot - p)
                        local m = move and move.Magnitude or math.huge
                        if spot and m >= 0.3 and m <= reach and move:Dot(flat(n - p)) > 0 and Game.halfOf(spot.X) == my and (not bestM or m < bestM) then
                            local wall = Game.wallAt(p, move.Unit, m + 0.6)
                            if not wall then
                                best, bestM, bestE, bestQ = spot, m, e, q
                            end
                        end
                    end
                end
            end
        end
    end
    if not best then
        return
    end
    root.CFrame = root.CFrame + (best - p)
    Force.last, Force.at[bestE.char] = now, now
    Force.used += 1
    Force.sendOwn(root)
    -- the tag goes this frame, not after the usual spacing
    Tags.at[bestE.char], Tags.last = nil, -math.huge
    Force.status = ("Stepped %.1f studs onto %s"):format(bestM, bestE.char.Name)
end

--// Grab and rescue reach \\--
-- Grabs and rescues are claimed the same way as tags: the game sends Action "Grab" (flag, server time, your
-- position) when you're within PickupRadius (4) of a flag in their zone, and "Rescue" (teammate, server time,
-- your position) when your hitbox touches a frozen teammate's. The position is yours to claim, within the
-- slack the server allows you (ClaimMeSlack). So these send them early, with your position claimed a few studs
-- toward the flag or teammate. How far it gets away with is learnt: a grab counts when you start Carrying, a
-- rescue when they stop being Frozen.
local Reach = { grabScale = 0.7, rescueScale = 0.7, at = {}, last = -math.huge, pend = nil,
    grabs = 0, grabsOk = 0, rescues = 0, rescuesOk = 0, status = "Waiting" }
local PICKUP = 4
local RESCUE_R = 3.5
pcall(function()
    RESCUE_R = Shared.RescueReach or (Config.Tag.BodyRadius * 2 + Config.Freeze.RescueGap)
end)
pcall(function()
    PICKUP = Config.Flags.PickupRadius or PICKUP
end)
function Reach.settle(c)
    local pend = Reach.pend
    if not pend then
        return
    end
    local age = os.clock() - pend.at
    local ok
    if pend.kind == "grab" then
        ok = c:GetAttribute("Carrying") == true
    else
        ok = not pend.who:GetAttribute("Frozen")
    end
    local key = pend.kind == "grab" and "grabScale" or "rescueScale"
    if ok then
        Reach.pend = nil
        if pend.kind == "grab" then
            Reach.grabsOk += 1
        else
            Reach.rescuesOk += 1
        end
        if Settings.ClaimLearn then
            Reach[key] = math.min(1, Reach[key] + 0.05)
        end
        Reach.status = ("%s from %.1f studs out"):format(pend.kind == "grab" and "Grabbed" or "Freed " .. pend.who.Name, pend.extra)
    elseif age > 0.7 then
        Reach.pend = nil
        if Settings.ClaimLearn and pend.extra > 1 then
            Reach[key] = math.max(0.15, Reach[key] - 0.15)
        end
        Reach.status = ("%s from %.1f studs didn't count"):format(pend.kind == "grab" and "Grab" or "Rescue", pend.extra)
    end
end
function Reach.step(root, my, enemy)
    local c = LocalPlayer.Character
    local action = Game.remote("Action")
    if not (c and action) or c:GetAttribute("Frozen") then
        Reach.pend = nil
        return
    end
    Reach.settle(c)
    local now, nowS = os.clock(), Game.now()
    if Reach.pend or now - Reach.last < 0.25 then
        return
    end
    local p = root.Position
    -- Long Reach: flags and rescues from twice as far for 2 s (the game's reachMul). Fired when a flag or a frozen
    -- teammate is just out of normal reach and inside the long one.
    local ctx = Game.ctx
    local lr = Moves.item("longreach")
    local lrMul = lr.Mult or 2
    local mulR = ctx and now < (rawget(ctx, "reachUntil") or 0) and lrMul or 1
    local slot = Game.halfOf(p.X) == my and "Own" or "Enemy"
    if mulR == 1 and Moves.equipped(slot) == "longreach" and Moves.ready("longreach", slot) then
        local want
        if not c:GetAttribute("Carrying") then
            for _, f in Game.flags() do
                local d = flat(f.pos - p).Magnitude
                if d > PICKUP - 0.3 and d <= PICKUP * lrMul - 0.5 then
                    want = "a flag"
                end
            end
        end
        for _, e in People.list do
            local d = flat(e.pos - p).Magnitude
            if e.ally and e.frozen and d > RESCUE_R and d <= RESCUE_R * lrMul - 0.3 then
                want = want or e.char.Name
            end
        end
        if want and Moves.fire(root, "longreach", nil, nil, nil) then
            Reach.status = "Long Reach for " .. want
            mulR = lrMul
        end
    end
    local PK = PICKUP * mulR
    if Settings.GrabReach and not c:GetAttribute("Carrying") then
        local far = math.min(Settings.GrabDist, ME_SLACK - 3) * (Settings.ClaimLearn and Reach.grabScale or 1)
        local best, bd
        for _, f in Game.flags() do
            local d = flat(f.pos - p).Magnitude
            if d > PK - 0.5 and d <= PK - 1 + far and (not bd or d < bd) and now - (Reach.at[f.model] or -99) > 0.4 then
                best, bd = f, d
            end
        end
        if best then
            local dir = flat(best.pos - p).Unit
            local go = bd - (PK - 1)
            local claim = p + dir * go
            if Game.inZone(enemy, claim, 0) then
                Reach.at[best.model], Reach.last = now, now
                Reach.grabs += 1
                Reach.pend = { kind = "grab", at = now, extra = go }
                pcall(action.FireServer, action, "Grab", best.model, nowS, claim)
                return
            end
        end
    end
    if Settings.RescueReach then
        local far = math.min(Settings.RescueDist, ME_SLACK - 3) * (Settings.ClaimLearn and Reach.rescueScale or 1) + RESCUE_R * (mulR - 1)
        local myBox = boxOf(c)
        for _, e in People.list do
            if e.ally and e.frozen and e.root.Parent and e.char ~= c and now - (Reach.at[e.char] or -99) > 0.6 then
                local gap = Tags.gap(p, root.CFrame, myBox, e.pos, e.root.CFrame, boxOf(e.char))
                if gap > 0.2 and gap <= far then
                    local dir = flat(e.pos - p)
                    dir = dir.Magnitude > 0.01 and dir.Unit or Vector3.zero
                    local go = gap + 0.3
                    Reach.at[e.char], Reach.last = now, now
                    Reach.rescues += 1
                    Reach.pend = { kind = "rescue", who = e.char, at = now, extra = go }
                    pcall(action.FireServer, action, "Rescue", e.char, nowS, p + dir * go)
                    return
                end
            end
        end
    end
end

--// Not reporting your own catches \\--
-- When a defender's body sweeps through yours, your own game tells the server ("CaughtBy"), and after a catch
-- it sends the gap ("CaughtGap"). Neither is needed for anything on your side: with these held back, a catch
-- only counts when the defender's own game proves it.
local Report = { blocked = 0 }
do
    local function block(self, kind)
        if not (alive() and Settings.NoSelfReport) or (kind ~= "CaughtBy" and kind ~= "CaughtGap") then
            return false
        end
        if self ~= Game.remote("Action") then
            return false
        end
        Report.blocked += 1
        return true
    end
    Genv.__CTFBlock = block
    if not Genv.__CTFHooked and typeof(hookmetamethod) == "function" and typeof(getnamecallmethod) == "function" then
        local ok = pcall(function()
            local old
            local wrap = typeof(newcclosure) == "function" and newcclosure or function(f)
                return f
            end
            old = hookmetamethod(game, "__namecall", wrap(function(self, ...)
                local f = Genv.__CTFBlock
                if f and getnamecallmethod() == "FireServer" and not (typeof(checkcaller) == "function" and checkcaller()) then
                    if f(self, (...)) then
                        return nil
                    end
                end
                return old(self, ...)
            end))
        end)
        Genv.__CTFHooked = ok
    end
    Report.hooked = Genv.__CTFHooked == true
    Cleanups[#Cleanups + 1] = function()
        if Genv.__CTFBlock == block then
            Genv.__CTFBlock = nil
        end
    end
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
-- Parts in the world (route, rings, server balls) live under the camera. The game can swap the camera (dying,
-- respawning), which takes the folder with it: then it's made again, and every part is remade in it.
local World
local function worldFolder()
    local cam = Workspace.CurrentCamera
    if World and World.Parent and World.Parent == cam then
        return World
    end
    if World and World.Parent and cam then
        local ok = pcall(function()
            World.Parent = cam
        end)
        if ok and World.Parent == cam then
            return World
        end
    end
    if World then
        pcall(World.Destroy, World)
    end
    World = Instance.new("Folder")
    World.Name = "ctf_route"
    World.Parent = cam or Workspace
    return World
end
worldFolder()
table.insert(Cleanups, function()
    if World then
        World:Destroy()
    end
end)
local Esp = { tags = {}, flags = {}, rings = {}, ghosts = {} }
local ALLY, ENEMY, CARRY, FROZEN = Color3.fromRGB(90, 235, 125), Color3.fromRGB(255, 72, 64), Color3.fromRGB(255, 200, 40), Color3.fromRGB(175, 238, 255)
local function tag(c)
    local t = Esp.tags[c]
    if t and t.gui.Parent then
        return t
    end
    local bb = Instance.new("BillboardGui")
    bb.Name = "ctf_tag"
    bb.Size = UDim2.fromOffset(260, 46)
    bb.StudsOffset = V3(0, 3.6, 0)
    bb.AlwaysOnTop = true
    bb.MaxDistance = 600
    local l = Instance.new("TextLabel")
    l.Size = UDim2.fromScale(1, 1)
    l.BackgroundTransparency = 1
    l.TextStrokeTransparency = 0.4
    l.Font = Enum.Font.GothamBold
    l.TextSize = 13
    l.TextWrapped = true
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
            if e.team and not Esp.gone(e) then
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
                -- their dodge on your half, their lunge on theirs: green while it's spent (your moment)
                if Settings.ShowCooldowns and not e.ally and not e.frozen then
                    local onMine = Game.halfOf(e.pos.X) == Game.myTeam()
                    local t
                    if onMine then
                        t = Intel.dodgeIn(e)
                    else
                        t = Intel.lungeIn(e)
                    end
                    local what = onMine and "DODGE" or "LUNGE"
                    -- nothing seen from them yet: as far as anyone can tell it's ready
                    t = t or 0
                    bits[#bits + 1] = t > 0.05 and ('<font color="#60ff90">%s %.1fs</font>'):format(what, t) or ('<font color="#ff9040">%s ready</font>'):format(what)
                end
                -- how late they're drawn: green fine, orange near the server's 0.25 s limit, red past it (tags
                -- on them by touch get "too far"), with how far off they're drawn from where the server checks
                if Settings.ShowLag and e.stale then
                    bits[#bits + 1] = ('<font color="#ff40c0">QUIET %.1fs%s</font>'):format(e.quiet or 0, e.behind >= 1 and (" %.0f studs off"):format(e.behind) or "")
                elseif Settings.ShowLag and e.checkAt then
                    local col = e.delay > Lag.rewind and "ff5040" or e.delay > Lag.rewind * 0.8 and "ffb030" or "70e090"
                    local off = e.behind >= 1 and (" %.0f studs off"):format(e.behind) or ""
                    bits[#bits + 1] = ('<font color="#%s">%.2fs late%s</font>'):format(col, e.delay, off)
                end
                t.label.RichText = true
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
end
-- Gone from play: dead, their body removed, or sinking under the field (the game drops bots out of sight when
-- they leave). Their tag, ball and ring go with them.
function Esp.gone(e)
    local root = e.root
    if not (root and root.Parent and e.char.Parent) then
        return true
    end
    local hum = e.char:FindFirstChildOfClass("Humanoid")
    if hum and hum.Health <= 0 then
        return true
    end
    local _, mine = Game.char()
    if mine and root.Position.Y < mine.Position.Y - 4 then
        return true
    end
    return false
end
-- Every rendered frame, right after the game's Sync has drawn everyone (so it's this frame's positions, not the
-- last physics step's): the ball where the server will check a tag on each enemy (white; pink when they've gone
-- quiet and it's a guess), each defender's lunge ring (on the ground under them), and tags hidden the moment
-- someone's gone. The ball is worked out fresh from the Sync history at the time the server will rewind to.
local GHOST_SIZE = V3(1.6, 1.6, 1.6)
local function serverSpot(e, nowS)
    local sync = Lag.sync()
    local d = sync and type(sync.data) == "table" and sync.data[e.char]
    if d and d.drawing and d.rt and type(d.s) == "table" and #d.s > 0 and sync.at then
        local ok, q = pcall(sync.at, d.s, math.max(d.rt, nowS - Lag.rewind + 0.02))
        if ok and typeof(q) == "Vector3" then
            return q
        end
    end
    return e.checked
end
function Esp.fast()
    local folder = worldFolder()
    local inLobby = Game.inLobby()
    local nowS = Game.now()
    local enemy = Game.enemyTeam()
    local gseen, rseen = {}, {}
    for _, e in People.list do
        local gone = Esp.gone(e)
        local t = Esp.tags[e.char]
        if t and t.gui.Parent then
            t.gui.Enabled = not gone
        end
        if not gone and not e.ally and e.team and not e.frozen and not inLobby then
            local pos = e.root.Position
            if Settings.ShowServerPos then
                local q = serverSpot(e, nowS)
                if q then
                    if flat(q - pos).Magnitude > 40 then
                        q = pos
                    end
                    gseen[e.char] = true
                    local g = Esp.ghosts[e.char]
                    if not (g and g.Parent and g.Parent == folder) then
                        g = Instance.new("Part")
                        g.Name = "ctf_ghost"
                        g.Shape = Enum.PartType.Ball
                        g.Size = GHOST_SIZE
                        g.Anchored, g.CanCollide, g.CanQuery, g.CanTouch, g.CastShadow = true, false, false, false, false
                        g.Material = Enum.Material.Neon
                        g.Transparency = 0.3
                        g.Parent = folder
                        Esp.ghosts[e.char] = g
                    end
                    g.Color = e.stale and Color3.fromRGB(255, 64, 192) or Color3.new(1, 1, 1)
                    g.CFrame = CFrame.new(q.X, pos.Y, q.Z)
                end
            end
            -- how far each defender's lunge reaches (on their half), flat on the ground under them
            if Settings.EspThreat and Game.halfOf(pos.X) == enemy then
                rseen[e.char] = true
                local r = Esp.rings[e.char]
                if not (r and r.Parent and r.Parent == folder) then
                    r = Instance.new("Part")
                    r.Name = "ctf_ring"
                    r.Shape = Enum.PartType.Cylinder
                    r.Anchored, r.CanCollide, r.CanQuery, r.CanTouch, r.CastShadow = true, false, false, false, false
                    r.Material = Enum.Material.ForceField
                    r.Color = ENEMY
                    r.Transparency = 0.5
                    r.Parent = folder
                    Esp.rings[e.char] = r
                end
                local d = (Lunge.range * math.max(1, e.lungeMul or 0) + 3) * 2
                r.Size = V3(0.2, d, d)
                r.CFrame = CFrame.new(pos.X, pos.Y - 2.9, pos.Z) * CFrame.Angles(0, 0, math.rad(90))
            end
        end
    end
    for c, g in Esp.ghosts do
        if not gseen[c] then
            g:Destroy()
            Esp.ghosts[c] = nil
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
    if not (p and p.Parent and p.Parent == World) then
        p = Instance.new("Part")
        p.Anchored, p.CanCollide, p.CanQuery, p.CanTouch, p.CastShadow = true, false, false, false, false
        p.Material = Enum.Material.Neon
        p.Parent = worldFolder()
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
function Steer.react()
    local c, root = Game.char()
    local my, enemy = Game.myTeam(), Game.enemyTeam()
    if c and my and Game.phase() == "Playing" and not c:GetAttribute("Frozen") then
        Assist.home(root, my)
        if Settings.AutoDodge or Bot.active then
            Dodge.check(root, "close")
        end
        if Settings.AutoLunge or Bot.active then
            Assist.lunge(root, my)
        end
        Force.step(root, my)
        Tags.step(root, my)
        Reach.step(root, my, enemy)
    end
    Steer.dir = os.clock() < Dodge.steerUntil and Dodge.steerDir or Steer.base
end
-- Every part runs on its own: one failing never stops the rest (the ESP keeps drawing whatever else breaks). The
-- last error (and which part) and what the script costs per frame are shown on the Play tab.
local Frame = { err = nil, cost = 0, worst = 0, worstAt = 0 }
local espAt, routeAt = 0, 0
Frame.stages = {}
local function stage(name, fn, ...)
    local t0 = os.clock()
    local ok, err = pcall(fn, ...)
    local ms = (os.clock() - t0) * 1000
    local st = Frame.stages[name]
    if not st or ms > st or os.clock() - (Frame.stagesAt or 0) > 5 then
        Frame.stages[name] = math.max(ms, st or 0)
    end
    if not ok then
        Frame.err = name .. ": " .. tostring(err)
        Frame.errAt = os.clock()
    end
    return ok, err
end
local function heartbeat(dt)
    local t0 = os.clock()
    stage("players", People.update, dt)
    stage("intel", Intel.settle)
    stage("controls", Steer.hook)
    stage("movement", Move.step)
    local okB, dir = stage("bot", Bot.step, dt)
    if not okB then
        dir = nil
    end
    local c, root = Game.char()
    local my, enemy = Game.myTeam(), Game.enemyTeam()
    local playing = c and my and Game.phase() == "Playing" and not c:GetAttribute("Frozen")
    if playing and not dir and Settings.SteerAssist then
        local okS, d = stage("steer", Assist.steer, root, my, enemy)
        dir = okS and d or nil
    end
    Steer.base = dir
    Steer.dir = os.clock() < Dodge.steerUntil and Dodge.steerDir or dir
    local now = os.clock()
    -- the route view also works while you play yourself: planned in the background, a slice a frame
    if Settings.ShowPath and playing and not Bot.active and now - Plan.planAt2 > 0.25 and not Plan.bgBusy then
        Plan.planAt2 = now
        Plan.bgBusy = true
        local from = root.Position
        task.spawn(function()
            Plan.bgThread = coroutine.running()
            local okP, r = pcall(Plan.run, from)
            Plan.bgThread = nil
            Plan.bgBusy = false
            if not alive() then
                return
            end
            if okP then
                if Settings.ShowPath and not Bot.active then
                    Plan.route = r
                end
            else
                Frame.err, Frame.errAt = "route: " .. tostring(r), os.clock()
            end
        end)
    end
    if now - routeAt > 0.1 then
        routeAt = now
        stage("route view", Route.draw)
    end
    if now - espAt > 0.1 then
        espAt = now
        stage("esp", Esp.step)
    end
    stage("lobby", Lobby.step)
    local cost = (os.clock() - t0) * 1000
    Frame.cost = Frame.cost * 0.95 + cost * 0.05
    if cost > Frame.worst or now - Frame.worstAt > 5 then
        Frame.worst, Frame.worstAt = cost, now
    end
end
connect(RunService.Heartbeat, function(dt)
    if alive() then
        heartbeat(dt)
    end
end)
-- the drawing, every rendered frame after the game's own Sync has placed everyone
RunService:BindToRenderStep("ctf_view", Enum.RenderPriority.Camera.Value + 1, function()
    if alive() then
        stage("view", Esp.fast)
    end
end)
table.insert(Cleanups, function()
    pcall(RunService.UnbindFromRenderStep, RunService, "ctf_view")
end)

--// Dash button \\--
-- A round button you can drag anywhere; tap it to dash forward.
local DashUI = {}
function DashUI.set(on)
    if not on then
        if DashUI.gui then
            DashUI.gui:Destroy()
            DashUI.gui = nil
        end
        return
    end
    if DashUI.gui then
        return
    end
    local sg = Instance.new("ScreenGui")
    sg.Name = "ctf_dash"
    sg.ResetOnSpawn = false
    sg.IgnoreGuiInset = true
    local b = Instance.new("TextButton")
    b.Size = UDim2.fromOffset(78, 78)
    b.Position = DashUI.pos or UDim2.new(1, -230, 1, -170)
    b.AnchorPoint = Vector2.new(0.5, 0.5)
    b.BackgroundColor3 = Color3.fromRGB(25, 25, 30)
    b.BackgroundTransparency = 0.25
    b.Text = "DASH"
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.GothamBold
    b.TextSize = 16
    b.AutoButtonColor = true
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(1, 0)
    corner.Parent = b
    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.fromRGB(255, 255, 255)
    stroke.Transparency = 0.6
    stroke.Thickness = 2
    stroke.Parent = b
    -- drag to move, tap to dash
    local down, startPos, startIn, moved
    b.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
            down, moved, startPos, startIn = input, false, b.Position, input.Position
        end
    end)
    b.InputChanged:Connect(function(input)
        if down and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseMovement) then
            local d = input.Position - startIn
            if d.Magnitude > 12 then
                moved = true
            end
            if moved then
                b.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
                DashUI.pos = b.Position
            end
        end
    end)
    b.InputEnded:Connect(function(input)
        if down and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1) then
            if not moved then
                task.spawn(Assist.dashForward)
            end
            down = nil
        end
    end)
    b.Parent = sg
    pcall(function()
        sg.Parent = (typeof(gethui) == "function" and gethui()) or game:GetService("CoreGui")
    end)
    if not sg.Parent then
        sg.Parent = LocalPlayer:WaitForChild("PlayerGui")
    end
    DashUI.gui = sg
end
DashUI.set(Settings.DashButton)
table.insert(Cleanups, function()
    DashUI.set(false)
end)

--// Menu \\--
local Window = Library:CreateWindow({
    Title = "dookie hub",
    Subtitle = "Capture the Flag",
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
    slider(B, "ThreatReach", "Extra margin", 0, 10, 0, " studs", "Room it keeps from defenders on top of their real lunge reach")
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
    toggle(H, "AutoLunge", "Auto lunge", "Your equipped catch move, aimed where it meets them, when they can't get away")
    toggle(H, "LungeAim", "Aim lunges", "Bends your lunge (up to 70 degrees) toward where they'll be. Off: only straight ahead")
    slider(H, "LungeSure", "Lunge when this sure", 40, 100, 0, "%",
        "Share of their ways out (keep running, stop, turn, their dodge if it's back in time) your lunge still catches. A flag carrier or someone about to get away needs at most 50%")
    slider(H, "LungeHome", "Lunge homing", 0, 400, 0, " deg/s",
        "Your lunge (auto or your own) bends toward where the server checks them for the whole slide, instead of going dead straight. 0: off. A full-speed run turns 220")
    slider(H, "WalkCatch", "Run into them within", 0, 1, 2, " s",
        "No lunge when just running gets you to them this soon (it saves the lunge and the stumble after it). 0: always lunge")
    toggle(H, "AutoDodge", "Auto dodge", "Your equipped dodge, aimed away from every lunge and defender, the moment a lunge starts")
    toggle(H, "DodgeEarly", "Dodge before they go", "Also dodges a defender lining up a lunge or walking up to tag you, not only a lunge already coming")
    toggle(H, "DodgeSteer", "Juke when nothing's ready", "Steers you out of a lunge's line for a moment when your dodge is on cooldown")
    toggle(H, "AntiBait", "Don't get baited", "Against people, keeps your dodge till their lunge really starts (it's answered the instant the game says so). Only goes early when a lunge from that close couldn't be answered. Bots are still read ahead")
    slider(H, "ReactGuess", "Their reaction (until learnt)", 0.12, 0.6, 2, " s",
        "How soon a person answers your lunge with a dodge, until it has seen them do it twice. Lower: only lunges they can't react to")
    status(H, function()
        local bits = {}
        local _, root = Game.char()
        for _, e in People.list do
            if not e.ally and e.team and root and flat(e.pos - root.Position).Magnitude < 80 then
                local r = Intel.by[e.char]
                if r and (r.samples > 0 or r.pre > 0 or r.caught + r.juked + r.missed > 0) then
                    bits[#bits + 1] = ("%s: answers in %s, guessed early %d, caught %d / dodged %d / missed %d"):format(e.char.Name,
                        r.samples > 0 and ("%.2fs"):format(r.react) or "?", r.pre, r.caught, r.juked, r.missed)
                end
            end
        end
        return ("%s (%d events in)\nSeen: %d from the game's events, %d slides and %d dashes from movement\nYour lunges: caught %d, dodged %d, missed %d%s"):format(Intel.status, Intel.raw or 0, Intel.count, Intel.slides, Intel.dashes, Intel.caught, Intel.juked, Intel.missed,
            #bits > 0 and ("\n" .. table.concat(bits, "\n", 1, math.min(#bits, 4))) or "")
    end)
    local G = Tab:AddSection({ Title = "Lag", Description = "Beating \"too far\"", Side = "Left" })
    toggle(G, "LeadLag", "Lead for lag", "Aims lunges and chases (and judges walk-ups) at where they really are, not where they're drawn")
    toggle(G, "SendTags", "Send tags myself",
        "Sends the tag with the server's own timing the moment you're within reach of where it checks them. Gets past \"too far\"; it's the game's tag call sent by the script")
    toggle(G, "ForceTag", "Force tag",
        "Someone just out of touch (2-3 studs ahead): your body steps the last few studs onto where the server checks them and the tag goes the same frame, so the touch is real when it lands")
    slider(G, "ForceReach", "Force tag up to", 1, 7, 1, " studs", "The furthest it steps you. Spaced out so the game's anti-cheat (25 stud margin, 48 studs/s average) never sees it")
    toggle(G, "RewindReach", "Rewind reach",
        "Stamps the tag with the moment, inside the server's own rewind window, when they were closest to you. Catches people running just ahead (they were where you are a split second ago)")
    slider(G, "TagReach", "Tag reach", 2.5, 7, 1, " studs", "How close to where the server checks them before claim reach. The server allows its 2 stud slack between hitboxes")
    slider(G, "ClaimMe", "Claim reach: you", 0, 11, 1, " studs",
        "Claims you're up to this much closer than you are (the server accepts your position up to 14 studs off)")
    slider(G, "ClaimThem", "Claim reach: them", 0, 6, 1, " studs",
        "Claims they're up to this much closer (the server accepts theirs up to 9 off where it had them)")
    toggle(G, "ClaimLearn", "Learn what works",
        "Backs off the claim reach after a \"too far\" and creeps it back up after catches, so it settles where this server accepts")
    status(G, function()
        local sc = Settings.ClaimLearn and ("\nClaim reach at %d%%, rewind up to %.2fs"):format(math.floor(Tags.scale * 100 + 0.5), math.min(Lag.rewind, TAG_WINDOW) - 0.08 - (1 - Tags.depth) * 0.15) or ""
        return Tags.status .. (Tags.sent > 0 and ("\nSent %d, caught %d, too far %d"):format(Tags.sent, Tags.caught, Tags.rejected) or "") .. sc
            .. (Settings.ForceTag and ("\nForce: %s (%d steps)"):format(Force.status, Force.used) or "")
    end)
    local R = Tab:AddSection({ Title = "Reach", Description = "Grabs and rescues claimed early, like tags", Side = "Left" })
    toggle(R, "GrabReach", "Grab reach", "Grabs a flag before you reach it: claims your position up to the distance below closer (the server allows 14)")
    slider(R, "GrabDist", "Grab from up to", 1, 11, 1, " studs further")
    toggle(R, "RescueReach", "Rescue reach", "Frees a frozen teammate before your bodies touch")
    slider(R, "RescueDist", "Rescue from up to", 1, 11, 1, " studs away")
    toggle(R, "NoSelfReport", "Don't report my own catches",
        "Your game tells the server when a defender touches you (CaughtBy). Held back, a catch only counts when the defender's game proves it")
    status(R, function()
        local learn = Settings.ClaimLearn and ("\nGrab reach %d%%, rescue reach %d%%"):format(math.floor(Reach.grabScale * 100 + 0.5), math.floor(Reach.rescueScale * 100 + 0.5)) or ""
        return ("%s\nGrabs %d/%d, rescues %d/%d, catch reports held back %d%s%s"):format(Reach.status, Reach.grabsOk, Reach.grabs,
            Reach.rescuesOk, Reach.rescues, Report.blocked, Report.hooked and "" or " (no hook in this executor)", learn)
    end)
    status(H, function()
        local errAge = Frame.errAt and os.clock() - Frame.errAt
        return ("Dodge: %s\nLunge: %s\nEquipped: %s (your half), %s (their half)\nScript: %.1f ms a frame (worst %.1f)%s%s"):format(Dodge.status, Assist.lungeStatus,
            tostring(Moves.equipped("Own")), tostring(Moves.equipped("Enemy")), Frame.cost, Frame.worst,
            (Frame.err and errAge < 60) and ("\nError %ds ago in %s"):format(errAge, Frame.err:sub(1, 140)) or "",
            Steer.reactErr and ("\nError: " .. Steer.reactErr:sub(1, 120)) or (Game.ctx and "" or "\nGame controls not found yet"))
    end)
    toggle(H, "SteerAssist", "Steer to flags and teammates", "Takes the last few studs into a flag you can grab or a frozen teammate")

    local M = Tab:AddSection({ Title = "Movement", Description = "Through the game's own sprint and stamina", Side = "Right" })
    toggle(M, "InfStamina", "Infinite stamina", "Keeps your stamina full: sprint, lunge and dash whenever")
    toggle(M, "AlwaysSprint", "Always sprint", "As if Shift is held")
    toggle(M, "SpeedBoost", "Speed boost", "Multiplies the game's own run speed (capped under what its anti-cheat logs)")
    toggle(M, "DashButton", "Dash forward button", "A button on screen: your equipped move thrown the way you're going. A backdash goes forward (the game is told you run the other way)", function(v)
        DashUI.set(v)
    end)
    M:AddKeybind("DashKey", { Text = "Dash forward key", Default = "None", Mode = "Press", Callback = function()
        task.spawn(Assist.dashForward)
    end })
    slider(M, "SpeedMult", "Speed", 1, 1.45, 2, "x")
end
do
    local Tab = Window:AddTab("View", "eye")
    local V = Tab:AddSection({ Title = "Route", Description = "The best way to a flag and back", Side = "Left" })
    toggle(V, "ShowPath", "Show the best route", "Green to the flag, gold back over the middle, red where a defender can reach you")
    toggle(V, "EspThreat", "Defender reach", "A ring around each defender on their half: how far their lunge reaches")
    local E = Tab:AddSection({ Title = "ESP", Side = "Right" })
    toggle(E, "EspPlayers", "Players", "Name, flag, frozen time left, perk and distance, through walls")
    toggle(E, "ShowCooldowns", "Dodge and lunge cooldowns", "On each enemy: DODGE on your half (green when it's spent: go), LUNGE on theirs (green when it's spent: run past). Exact, from the game's own events")
    toggle(E, "ShowLag", "Lag", "How late each player is drawn for you. Red: past the server's 0.25 s, touch tags on them get \"too far\"")
    toggle(E, "ShowServerPos", "Where the server checks", "A white ball where the server will check a tag on each enemy")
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
