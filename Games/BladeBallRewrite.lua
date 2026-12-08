task.spawn(function()

local SCRIPT_VERSION = "rewrite-0.9.1"

local genv = (getgenv and getgenv()) or _G
if type(genv.__BladeBallShutdown) == 'function' then pcall(genv.__BladeBallShutdown) end
local INSTANCE = {}
genv.__BladeBallInstance = INSTANCE
local function isLive() return genv.__BladeBallInstance == INSTANCE end

local cloneref = cloneref or function(x) return x end
local Players, RunService = cloneref(game:GetService('Players')), cloneref(game:GetService('RunService'))
local UserInputService, ReplicatedStorage = cloneref(game:GetService('UserInputService')), cloneref(game:GetService('ReplicatedStorage'))
local Workspace, Stats = cloneref(game:GetService('Workspace')), cloneref(game:GetService('Stats'))
local CollectionService, HttpService = cloneref(game:GetService('CollectionService')), cloneref(game:GetService('HttpService'))
local CoreGui, LocalPlayer = cloneref(game:GetService('CoreGui')), Players.LocalPlayer
if getgenv().BBStop == 0 then return end
local clock_ = os.clock
local LOAD_T, isMobile = clock_(), UserInputService.TouchEnabled and not UserInputService.MouseEnabled
local touchUI = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

local function hui()
    local ok, h = pcall(function() return gethui and gethui() end)
    if ok and typeof(h) == 'Instance' then return h end
    return CoreGui
end
local function randName()
    local t = {}
    for i = 1, 12 do t[i] = string.char(math.random(97, 122)) end
    return table.concat(t)
end
local function hideGui(gui)
    pcall(function() if syn and syn.protect_gui then syn.protect_gui(gui) end end)
    pcall(function() if protectgui then protectgui(gui) end end)
    pcall(function() if protect_gui then protect_gui(gui) end end)
    pcall(function() gui.Parent = hui() end)
    return gui
end
local function getRoot()
    local char = LocalPlayer.Character
    return char and char.PrimaryPart
end

local Features, Gui, Mods, Util = {}, {}, {}, {}
local featureLog
local Stagger = { t0 = os.clock(), delay = tonumber(getgenv().BBStagger) or 0, gap = 6, queue = {}, running = false,
    round_check = nil }
function Stagger.active() return Stagger.delay > 0 and os.clock() - Stagger.t0 < Stagger.delay end
function Stagger.push(key, label, fn)
    for i, e in ipairs(Stagger.queue) do if e.key == key then table.remove(Stagger.queue, i); break end end
    Stagger.queue[#Stagger.queue + 1] = { key = key, label = label, fn = fn }
    if Stagger.running then return end
    Stagger.running = true
    task.spawn(function()
        task.wait(math.max(Stagger.delay - (os.clock() - Stagger.t0), 0))
        while #Stagger.queue > 0 do
            local e = table.remove(Stagger.queue, 1)
            if featureLog then pcall(featureLog, "staged start: " .. tostring(e.label)) end
            pcall(e.fn)
            if #Stagger.queue > 0 then task.wait(Stagger.gap) end
        end
        Stagger.running = false
    end)
end
local function Feature(name)
    local f = { name = name, on = false, want = false, round_only = false, _conns = {}, _insts = {}, _token = nil }
    function f:connect(signal, fn)
        local c = signal:Connect(function(...)
            if not isLive() then return end
            fn(...)
        end)
        self._conns[#self._conns + 1] = c
        return c
    end
    function f:own(inst) self._insts[#self._insts + 1] = inst; return inst end
    function f:loop(interval, fn)
        local token = self._token
        task.spawn(function()
            while self.on and self._token == token and isLive() do
                pcall(fn)
                task.wait(interval)
            end
        end)
    end
    function f:alive(token) return self.on and self._token == token and isLive() end
    function f:release()
        for _, c in ipairs(self._conns) do pcall(function() c:Disconnect() end) end
        for _, i in ipairs(self._insts) do pcall(function() i:Destroy() end) end
        self._conns, self._insts = {}, {}
    end
    function f:setEnabled(v)
        v = v and true or false
        self.want = v
        if v and not self.on and Stagger.active() then
            Stagger.push(self, name, function() self:setEnabled(self.want) end)
            return
        end
        if v and self.round_only and not (Stagger.round_check and Stagger.round_check()) then v = false end
        if v == self.on then return end
        self.on = v
        if featureLog then pcall(featureLog, ("%s %s"):format(name, v and "ON" or "OFF")) end
        if v then
            self._token = {}
            if self.start then pcall(self.start) end
        else
            self._token = nil
            if self.stop then pcall(self.stop) end
            self:release()
        end
    end
    Features[name] = f
    return f
end

local Parry = {}

local Anim = { enabled = true, spam = true, skin = nil }
do
    local BLOCK_COOLDOWN, SWING_SHOW = 1.3, 0.08
    local infoCache, ownTracks, r15Clones, ownSwing = {}, setmetatable({}, { __mode = 'k' }), {}, setmetatable({}, { __mode = 'k' })
    local gate = { last = -math.huge, landed = true, landed_at = -math.huge }
    local successAt, swingTracks = -math.huge, {}
    local function cooldown()
        local n2 = Parry.lockout and Parry.lockout()
        return (type(n2) == "number" and n2 > 0) and n2 or BLOCK_COOLDOWN
    end
    local function swordInfo(char)
        local name = (Anim.skin and Anim.skin()) or char:GetAttribute("CurrentlyEquippedSword") or ""
        local info = infoCache[name]
        if info then return info end
        info = { collection = "Default", sword_type = "Single" }
        if name ~= "" then
            local ok, data = pcall(function() return ReplicatedStorage.Shared.ReplicatedInstances.Swords.GetSword:Invoke(name) end)
            if ok and type(data) == "table" then
                if data.AnimationType then info.collection = data.AnimationType end
                if data.SwordType then info.sword_type = data.SwordType end
            end
        end
        infoCache[name] = info
        return info
    end
    local function resolveFolder(char, col, root)
        local sub = col:FindFirstChild(char:GetAttribute("HasAccessoryEquipped") and "Accessory" or "Base")
        if not sub then return col end
        local style = sub:FindFirstChild(char:GetAttribute("AnimationStyle") or "Default") or sub
        if style:IsA("StringValue") then return root:FindFirstChild(style.Value) end
        return style
    end
    local function findAnims(info, char)
        local list = {}
        pcall(function()
            local root = ReplicatedStorage.Shared.SwordAPI:FindFirstChild("Collection")
            if not root then return end
            local cols, seen = {}, {}
            for _, name in ipairs({ info.collection, info.sword_type, "Default" }) do
                local c = name and root:FindFirstChild(name)
                if c and not seen[c] then seen[c] = true; cols[#cols + 1] = c end
            end
            for _, tag in ipairs({ "Parry", "GrabParry" }) do
                for _, col in ipairs(cols) do
                    local folder = resolveFolder(char, col, root)
                    if folder then
                        for _, anim in ipairs(folder:GetChildren()) do
                            if anim:IsA("Animation") and anim:GetAttribute(tag) then list[#list + 1] = anim end
                        end
                        if #list > 0 then return end
                    end
                end
            end
        end)
        return list
    end
    local function loadTrack(animator, humanoid, anim)
        local per = ownTracks[animator]
        if not per then per = {}; ownTracks[animator] = per end
        local track = per[anim]
        if track then return track end
        local source, r15 = anim, anim:GetAttribute("R15Id")
        if r15 and humanoid.RigType == Enum.HumanoidRigType.R15 then
            source = r15Clones[anim]
            if not source then source = Instance.new("Animation"); source.AnimationId = r15; r15Clones[anim] = source end
        end
        track = animator:LoadAnimation(source)
        for k, v in pairs(anim:GetAttributes()) do pcall(track.SetAttribute, track, k, v) end
        per[anim] = track
        return track
    end
    local function playBlock()
        local char = LocalPlayer.Character
        if not char or char:GetAttribute("InOverdriveMech") then return end
        local humanoid = char:FindFirstChildOfClass("Humanoid")
        local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")
        if not animator then return end
        local now, cd = os.clock(), cooldown()
        if not gate.landed and now - gate.last < cd then return end
        if gate.landed and gate.landed_at > gate.last then
            if now - gate.landed_at < SWING_SHOW then return end
            if not Parry.ballOnMe() and now - gate.landed_at < cd then return end
        end
        gate.last, gate.landed = now, false
        for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
            if track:GetAttribute("SuccessParry") or track:GetAttribute("Parry") then track:Stop(track:GetAttribute("StopFadeTime")) end
        end
        local times = Parry.timesParried and Parry.timesParried()
        local noob, parryTime = type(times) == "number" and times < 5, char:GetAttribute("ParryTime") or 0
        swingTracks = {}
        for _, anim in ipairs(findAnims(swordInfo(char), char)) do
            local ok, track = pcall(loadTrack, animator, humanoid, anim)
            if ok and track then
                local speed = noob and (times / 5 + 1) or track:GetAttribute("PlaySpeed") or 1
                ownSwing[track] = os.clock()
                if noob then track:Play(0.05, 1, speed)
                else track:Play(track:GetAttribute("PlayFadeTime"), track:GetAttribute("PlayWeight"), speed) end
                swingTracks[#swingTracks + 1] = track
                local left = track.Length == 0 and 1 or (track.Length - track.TimePosition) * speed
                if left > parryTime then parryTime = left end
            end
        end
        pcall(char.SetAttribute, char, "ParryTime", parryTime)
    end
    function Anim.block() if Anim.enabled then pcall(playBlock) end end
    function Anim.spamBlock() if Anim.enabled and Anim.spam then pcall(playBlock) end end
    function Anim.onSuccess()
        local now = os.clock()
        successAt, gate.landed, gate.landed_at = now, true, now
        for _, t in ipairs(swingTracks) do pcall(function() t:Stop(t:GetAttribute("StopFadeTime")) end) end
        swingTracks = {}
    end
    function Anim.reset() gate.last, gate.landed, gate.landed_at, swingTracks = -math.huge, true, -math.huge, {} end
    function Anim.isGamePress(track)
        if track:GetAttribute("SuccessParry") then return false end
        if not (track:GetAttribute("Parry") or track:GetAttribute("GrabParry")) then return false end
        local now = os.clock()
        if now - successAt < 0.35 then return false end
        local at = ownSwing[track]
        if at and now - at < 0.25 then return false end
        return true
    end
end

do
    local me = LocalPlayer.Name
    local Core = { cap = nil, pending = nil, misses = 0, interp = 0.14, last_parry = nil,
        ctx = "match", gen = 0, last_send_at = -math.huge, sends = 0, verdict = nil,
        echo = { at = -math.huge, forged_ok = false, rtt = nil, seen = 0 }, await = nil,
        last_spam_at = -math.huge, cap_n = 0,
        diag = { fired = 0, landed = 0, early = 0, late = 0, ontime = 0, refused = 0, rescued = 0, bias = nil, spread = 0, n = 0 },
        feed = { n = 0, total = 0, since = 0, ahead = nil, urs = 0,
            pos = setmetatable({}, { __mode = "k" }), at = setmetatable({}, { __mode = "k" }) } }
    local G, frameDt, active = { until_t = 0, m1 = false, m1_at = 0 }, 1 / 60, false
    local Alive, Remotes

    Util.TARGET_NAMES = { 'Cursor', 'Camera', 'Closest', 'Farthest', 'Random' }
    Util.CURVE_NAMES = { 'Camera', 'Straight', 'Normal', 'Accelerated', 'High', 'Slow', 'Backwards', 'Random',
        'Speed', 'Down', 'Left', 'Right', 'Sky', 'Ground', 'Alternate', 'Random Side', 'Zigzag', 'Spiral',
        'Cursor', 'Flick', 'Diagonal', 'Reverse' }

    local S = {
        autoparry = false, triggerbot = false, parry_mode = "Remote",
        one_parry_capture = true, parry_source = "Game function", rescue_press = true, preparry = false, preparry_range = 30, hp_preparry = true, dot_protect = true,
        fast_follow = false,
        accuracy = 50, accuracy_base = 50, smart_timing = false,
        random_accuracy = false, random_accuracy_amount = 10,
        target_mode = 1, target_method = "Angle", curve_mode = 1, random_curve = false,
        auto_ability = false, cooldown_protection = false,
    }
    local SP = {
        manual = false, auto = false, mode = "Remote", max_rate = 1000, speed_mode = "700/s", method = "Fixed rate",
        per_frame = false, per_frame_count = 1, timing = "Per second", interval_ms = 2,
        hs_fix = false, hs_speed = 400, hs_per_tick = 2,
        smart = true, range_bonus = 0, hold = 0.15, sensitivity = 1.3, predictive = true,
        adapt = "Off",
    }
    local Det = { infinity = false, deathslash = false, timehole = false, slashes = false, phantom_until = 0,
        inf = setmetatable({}, { __mode = "k" }), death = setmetatable({}, { __mode = "k" }),
        th_hold = setmetatable({}, { __mode = "k" }), timehole_on = false,
        tor = setmetatable({}, { __mode = "k" }), tor_fid = -1, tor_list = {} }
    Parry.S, Parry.SP, Parry.Det, Parry.targetNames, Parry.curveNames = S, SP, Det, Util.TARGET_NAMES, Util.CURVE_NAMES

    local LOG, logNew = {}, 0
    local function logp(text)
        LOG[#LOG + 1] = text
        if #LOG > 60 then table.remove(LOG, 1) end
        logNew = math.min(logNew + 1, 60)
        if Parry.onLog then pcall(Parry.onLog, text) end
    end
    Parry.logp = logp
    local DBG = { on = false, list = {}, eval = {}, block = nil, block_at = 0,
        counts = { vel = 0, feed = 0, since = clock_() }, rates = { vel = 0, feed = 0 } }
    Parry.DBG = DBG
    function DBG.ev(text)
        if not DBG.on then return end
        local l = DBG.list
        l[#l + 1] = { t = clock_(), text = text }
        if #l > 40 then table.remove(l, 1) end
    end
    function DBG.held(why, now) if DBG.on then DBG.block, DBG.block_at = why, now end end
    function Parry.drainLog()
        local out = {}
        for i = #LOG - logNew + 1, #LOG do if LOG[i] then out[#out + 1] = LOG[i] end end
        logNew = 0
        return out
    end

    function Util.rollAcc()
        local acc = S.accuracy_base or 50
        if S.random_accuracy and S.random_accuracy_amount > 0 then
            acc = acc + math.random(-S.random_accuracy_amount, S.random_accuracy_amount)
        end
        S.accuracy = math.clamp(acc, 1, 100)
    end
    Parry.roll = Util.rollAcc
    function Util.indexOf(list, name)
        for i, n in ipairs(list) do if n == name then return i end end
    end
    function Parry.setTargetMode(name) S.target_mode = Util.indexOf(Util.TARGET_NAMES, name) or 1 end
    function Parry.setCurveMode(name) S.curve_mode = Util.indexOf(Util.CURVE_NAMES, name) or 1 end

    local pingCache = { at = -1, ms = 0 }
    local function pingMs()
        local now = clock_()
        if now - pingCache.at > 0.05 then
            local ok, ping = pcall(function() return Stats.Network.ServerStatsItem['Data Ping']:GetValue() end)
            ping = ok and tonumber(ping) or 0
            if ping <= 0 then
                local ok2, np = pcall(LocalPlayer.GetNetworkPing, LocalPlayer)
                if ok2 and type(np) == "number" and np > 0 then ping = np * 2000 end
            end
            pingCache.ms, pingCache.at = ping, now
        end
        return pingCache.ms
    end
    Parry.pingMs = pingMs
    local function pingS() return math.min(pingMs(), 400) / 1000 end
    local Lag = { avg = nil, jit = 0.005, at = -1, win = {}, dev = 0.005, echo = nil }
    local function sampleLag()
        local now = clock_()
        if now - Lag.at < 0.1 then return end
        Lag.at = now
        local p = pingS()
        if p <= 0 then return end
        local w = Lag.win
        w[#w + 1] = p
        if #w > 30 then table.remove(w, 1) end
        local sorted = table.clone(w)
        table.sort(sorted)
        local n = #sorted
        local med, p90 = sorted[math.ceil(n * 0.5)], sorted[math.max(math.ceil(n * 0.9), 1)]
        Lag.dev = Lag.dev + (math.abs(p - med) - Lag.dev) * 0.15
        Lag.avg = med
        Lag.jit = math.max(Lag.dev, (p90 - med) * 0.5)
    end
    local function jitter() return math.clamp(Lag.jit * 2, 0.005, 0.12) end
    local function reachT()
        if Core.rt_fid == Core.fid then return Core.rt end
        sampleLag()
        Core.rt = (Lag.avg or pingS()) * 0.5 + jitter() + Core.interp + frameDt * 0.5
        Core.rt_fid = Core.fid
        return Core.rt
    end

    local function charRoot(name)
        if type(name) ~= 'string' or name == '' or not Alive then return nil end
        local char = Alive:FindFirstChild(name)
        if not char then
            local dead = Workspace:FindFirstChild('Dead')
            char = dead and dead:FindFirstChild(name)
        end
        return char and (char:FindFirstChild('HumanoidRootPart') or char.PrimaryPart)
    end
    local function canParryNow()
        local char = LocalPlayer.Character
        if not char then return false end
        if char:GetAttribute("Stunned") or char:GetAttribute("DoNotParry") then return false end
        if char:GetAttribute("ChargingAdrenaline") then
            local ok, qi = pcall(function() return LocalPlayer.Upgrades["Qi-Charge"].Value end)
            if ok and type(qi) == "number" and qi < 2 then return false end
        end
        if char.Parent == Alive then return true end
        if LocalPlayer:GetAttribute("LobbyParry") then return not LocalPlayer:GetAttribute("InLobbyParryCooldown") end
        if LocalPlayer:GetAttribute("LobbyTraining") then
            local Dead = Workspace:FindFirstChild("Dead")
            if Dead and char.Parent == Dead then return true end
        end
        return false
    end
    function Util.inMatch()
        local char = LocalPlayer.Character
        return char ~= nil and char.Parent == Alive
    end
    function Util.inTrain()
        if LocalPlayer:GetAttribute("LobbyTraining") or LocalPlayer:GetAttribute("LobbyParry") then return true end
        local char, dead = LocalPlayer.Character, Workspace:FindFirstChild("Dead")
        return char ~= nil and dead ~= nil and char.Parent == dead
    end
    local function apRoot()
        local root = getRoot()
        if not root or root:FindFirstChild('SingularityCape') or not canParryNow() then return nil end
        return root
    end
    function Det.ball_detected(ball)
        if typeof(ball) ~= "Instance" or not ball.Parent then return nil end
        local now, u = clock_(), Det.inf[ball]
        if u and now < u then return "infinity" end
        u = Det.death[ball]
        if u and now < u then return "death slash" end
        if Det.timehole_on then
            if ball:GetAttribute("IsInTimeHoleAOE") then return "time hole" end
            u = Det.th_hold[ball]
            if u and now < u then return "time hole" end
        end
        return nil
    end
    function Det.isHoldName(name)
        return name == "ClosestSingularity" or string.find(name, "SingularityInOrbit", 1, true) ~= nil
            or string.find(name, "FuryCatch", 1, true) ~= nil
    end
    function Det.abilityHold(ball)
        local ok, attrs = pcall(ball.GetAttributes, ball)
        if not ok or type(attrs) ~= "table" then return nil end
        for name, v in pairs(attrs) do
            if v ~= nil and v ~= false and v ~= "" and Det.isHoldName(name) then return name end
        end
        return nil
    end
    local function blocked(ball)
        if Det.slashes or clock_() < Det.phantom_until then return true end
        if ball then return Det.ball_detected(ball) ~= nil end
        for _, name in ipairs({ "Balls", "TrainingBalls" }) do
            local folder = Workspace:FindFirstChild(name)
            for _, b in ipairs(folder and folder:GetChildren() or {}) do
                if b:GetAttribute("realBall") and b:GetAttribute("target") == LocalPlayer.Name and Det.ball_detected(b) then return true end
            end
        end
        return false
    end

    Core.noob_windows = { [1.5] = 0, [1.25] = 1, [1] = 2, [0.75] = 3, [0.625] = 4 }
    function Parry.timesParried()
        local w = Core.cap and Core.cap.win
        return w and Core.noob_windows[w] or nil
    end
    local function parryWin()
        local cw = Core.cap and Core.cap.win
        if cw and cw > 0 then return cw, cw == 1.5 and 1.5 or 1.3 * math.min(cw / 0.5, 1) end
        return 0.5, 1.3
    end
    function Parry.lockout() local _, n2 = parryWin(); return n2 end
    local function lockMargin() return math.clamp(jitter() + frameDt + 0.03, 0.06, 0.15) end
    local function gateStart()
        local now = clock_()
        if now < G.until_t then return end
        local n6, n2 = parryWin()
        G.until_t = now + math.max((n6 or 0.5) + 0.1, n2 or 1.3) + lockMargin()
    end
    local function gateOpen()
        if G.m1 and clock_() - G.m1_at < 3 then return false end
        return clock_() >= G.until_t
    end


    local function screenPts(cam)
        local points, others = {}, {}
        local char = LocalPlayer.Character
        local function add(name, pos)
            local screen = cam:WorldToScreenPoint(pos)
            points[name] = screen
            if not (char and name == char.Name) then others[#others + 1] = { name = name, pos = pos, screen = screen } end
        end
        local dead = Workspace:FindFirstChild('Dead')
        if dead and char and char.Parent == dead and LocalPlayer:GetAttribute('LobbyTraining') then
            for _, other in ipairs(dead:GetChildren()) do
                local plr, hrp = Players:GetPlayerFromCharacter(other), other:FindFirstChild('HumanoidRootPart')
                if plr and hrp and plr:GetAttribute('LobbyTraining') then add(other.Name, hrp.Position) end
            end
            for _, dummy in ipairs(CollectionService:GetTagged('LobbyTrainingTarget')) do
                if dummy:IsA('BasePart') then add(dummy.Name, dummy.Position) end
            end
        else
            local mode = Workspace:GetAttribute("CurrentlySelectedMode")
            if mode == "Hovergoal" or mode == "Soccer" then
                pcall(function()
                    local team = LocalPlayer:GetAttribute("Team") or (char and char:GetAttribute("Team"))
                    if team == nil and LocalPlayer.Team then team = tonumber(LocalPlayer.Team.Name:match("%d+")) end
                    team = tonumber(team)
                    local want, root = team and ("Goal%s"):format(tostring(team == 1 and 2 or 1)), char and char.PrimaryPart
                    local best, bestD
                    for _, goal in ipairs(CollectionService:GetTagged("HovergoalGoal")) do
                        local t = goal:FindFirstChild("Target")
                        if t then
                            if want then if goal.Name == want then best = goal; break end
                            elseif root then
                                local d = (t.Position - root.Position).Magnitude
                                if not bestD or d > bestD then best, bestD = goal, d end
                            end
                        end
                    end
                    if best then add(best.Name, best.Target.Position) end
                end)
                for _, entity in ipairs(Alive:GetChildren()) do
                    local hrp = entity:FindFirstChild('HumanoidRootPart')
                    if hrp and entity:GetAttribute("IsTheRisingZombie") then add(entity.Name, hrp.Position) end
                end
            else
                for _, entity in ipairs(Alive:GetChildren()) do
                    local hrp = entity:FindFirstChild('HumanoidRootPart')
                    if hrp then add(entity.Name, hrp.Position) end
                end
            end
        end
        return points, others
    end
    Util.PACKET_TTL = 1 / 240
    local packetCache = { at = -1, points = nil, aim = nil, others = nil }
    local function packetParts(cam)
        local now = clock_()
        if now - packetCache.at > Util.PACKET_TTL then
            packetCache.points, packetCache.others = screenPts(cam)
            local ok, mouse = pcall(UserInputService.GetMouseLocation, UserInputService)
            if ok and mouse then packetCache.aim = { mouse.X, mouse.Y }
            else local vp = cam.ViewportSize; packetCache.aim = { vp.X / 2, vp.Y / 2 } end
            packetCache.at = now
        end
        return packetCache.points, packetCache.aim, packetCache.others
    end
    local targetHold = { at = -1, mode = nil, name = nil, pos = nil }
    local function pickTarget(cam)
        local mode, now = Util.TARGET_NAMES[S.target_mode] or "Cursor", clock_()
        if targetHold.mode == mode and now - targetHold.at < 1 / 60 then return targetHold.name, targetHold.pos, mode end
        local _, _, others = packetParts(cam)
        local root = getRoot()
        local origin = root and root.Position or cam.CFrame.Position
        local name, pos
        if others and #others > 0 then
            if mode == "Random" then
                local t = others[math.random(1, #others)]; name, pos = t.name, t.pos
            elseif mode == "Closest" or mode == "Farthest" then
                local best = (mode == "Closest") and math.huge or -1
                for _, t in ipairs(others) do
                    local d = (t.pos - origin).Magnitude
                    if (mode == "Closest" and d < best) or (mode == "Farthest" and d > best) then best, name, pos = d, t.name, t.pos end
                end
            else
                local method, ccf = S.target_method or "Angle", cam.CFrame
                local o, look = ccf.Position, ccf.LookVector
                local vp = cam.ViewportSize
                local anchor = Vector2.new(vp.X / 2, vp.Y / 2)
                if mode == "Cursor" and not isMobile then
                    local ok, m = pcall(UserInputService.GetMouseLocation, UserInputService)
                    if ok and m then
                        anchor = m
                        local ray = cam:ScreenPointToRay(m.X, m.Y, 0)
                        o, look = ray.Origin, ray.Direction.Unit
                    end
                end
                local best = math.huge
                for _, t in ipairs(others) do
                    local m = Alive and Alive:FindFirstChild(t.name)
                    local hum = m and m:FindFirstChildOfClass("Humanoid")
                    if not (hum and hum.Health <= 0) then
                        local to = t.pos - o
                        local d = to.Magnitude
                        local score
                        if method == "Screen" then
                            local sc = t.screen
                            if sc.Z > 0 and sc.X >= 0 and sc.Y >= 0 and sc.X <= vp.X and sc.Y <= vp.Y then
                                score = (Vector2.new(sc.X, sc.Y) - anchor).Magnitude
                            end
                        elseif d > 1e-3 then
                            local along = look:Dot(to)
                            if along > 0 then
                                local ang = math.acos(math.clamp(along / d, -1, 1))
                                if method == "Ray distance" then score = (to - look * along).Magnitude
                                elseif method == "Weighted" then score = ang * (1 + d / 150)
                                else score = ang + d * 0.0004 end
                            end
                        end
                        if score and score < best then best, name, pos = score, t.name, t.pos end
                    end
                end
                if not name then
                    best = math.huge
                    for _, t in ipairs(others) do
                        local d = (t.pos - origin).Magnitude
                        if d < best then best, name, pos = d, t.name, t.pos end
                    end
                end
            end
        end
        targetHold.at, targetHold.mode, targetHold.name, targetHold.pos = now, mode, name, pos
        return name, pos, mode
    end

    local curveFlip = 1
    local function curveLook(cam)
        local mode = Util.CURVE_NAMES[S.curve_mode] or "Camera"
        if S.random_curve then mode = Util.CURVE_NAMES[math.random(1, #Util.CURVE_NAMES)] end
        if mode == "Camera" then return nil end
        local ccf, root = cam.CFrame, getRoot()
        local origin = root and root.Position or ccf.Position
        local _, tpos = pickTarget(cam)
        local to = tpos and (tpos - origin) or ccf.LookVector
        if to.Magnitude < 1e-3 then to = ccf.LookVector end
        local toT, up = to.Unit, Vector3.yAxis
        local right = toT:Cross(up)
        right = right.Magnitude > 1e-3 and right.Unit or ccf.RightVector
        local d
        if mode == "Straight" then d = toT
        elseif mode == "Normal" then d = root and root.CFrame.LookVector or ccf.LookVector
        elseif mode == "Accelerated" then d = tpos and (tpos + Vector3.new(0, 5, 0) - origin) or toT
        elseif mode == "High" then d = toT + up * 3
        elseif mode == "Slow" then d = toT - up * 3
        elseif mode == "Backwards" then d = -toT + up * 0.1
        elseif mode == "Random" then d = Vector3.new(math.random() - 0.5, math.random() - 0.5, math.random() - 0.5)
        elseif mode == "Speed" then d = ccf.UpVector
        elseif mode == "Down" then d = -up
        elseif mode == "Left" then d = -ccf.RightVector
        elseif mode == "Right" then d = ccf.RightVector
        elseif mode == "Sky" then d = up
        elseif mode == "Ground" then d = toT * 0.3 - up
        elseif mode == "Alternate" then curveFlip = -curveFlip; d = toT * 0.2 + right * curveFlip
        elseif mode == "Random Side" then d = toT * 0.2 + right * (math.random() < 0.5 and -1 or 1)
        elseif mode == "Zigzag" then curveFlip = -curveFlip; d = toT + up * (1.5 * curveFlip)
        elseif mode == "Spiral" then
            local a = clock_() * 8
            d = toT + (right * math.cos(a) + up * math.sin(a)) * 1.2
        elseif mode == "Cursor" then
            local ok, m = pcall(UserInputService.GetMouseLocation, UserInputService)
            d = (ok and m) and cam:ViewportPointToRay(m.X, m.Y).Direction or ccf.LookVector
        elseif mode == "Flick" then d = toT + right * 2
        elseif mode == "Diagonal" then d = toT + right + up
        elseif mode == "Reverse" then d = -ccf.LookVector
        else return nil end
        if d ~= d or d.Magnitude < 1e-3 then return nil end
        return d.Unit
    end
    local curveCache = { at = -1, mode = nil, look = nil }
    local function curveLookC(cam)
        local now = clock_()
        if now - curveCache.at > Util.PACKET_TTL or curveCache.mode ~= S.curve_mode then
            curveCache.look = curveLook(cam)
            curveCache.at, curveCache.mode = now, S.curve_mode
        end
        return curveCache.look
    end

    local pcall_, type_, typeof_, tostring_ = pcall, type, typeof, tostring
    local floor_, bxor_, byte_, select_ = math.floor, bit32.bxor, string.byte, select
    local hookfunction_, restore_, hookmetamethod_, getnamecallmethod_ = hookfunction, restorefunction, hookmetamethod, getnamecallmethod
    local getrawmetatable_, setreadonly_ = getrawmetatable, setreadonly or make_writeable
    local newcclosure_       = newcclosure or function(f) return f end
    local flight = logp
    local FIRE_FN
    local JOB_ID = game.JobId
    -- read once a frame: spam calls this for every packet
    local bacC = { fid = -1 }
    function Core.bac()
        local fid = Core.fid
        if fid and bacC.fid == fid then return bacC.real, bacC.f1, bacC.f2 end
        local ok, g = pcall(function() return getrenv and getrenv()._G end)
        if not ok or type(g) ~= "table" then return nil end
        local real, f1, f2 = rawget(g, "BAC_HASH"), rawget(g, "BAC_FAKE_1"), rawget(g, "BAC_FAKE_2")
        real = type(real) == "string" and #real == 36 and real or nil
        bacC.fid, bacC.real, bacC.f1, bacC.f2 = fid or -1, real, f1, f2
        return real, f1, f2
    end
    Core.known_real = "5455ef47-de02-4074-808c-8d82c2cd12ec"
    -- Signer hunt (0.8.9). The 6-arg parry packet's first string (counter, time, 32-hex signature, payload) is built
    -- inside the game's PRY VM and can't be forged, but it CAN be asked for: some function reachable from require(PRY)
    -- returns that string. This hooks every Lua function it can reach from PRY's upvalues (depth-limited, 30 calls
    -- logged each), waits for a real parry, keeps the function whose result looks like the signed string together with
    -- the arguments it was called with, and unhooks. From then on Parry.signedFire calls that function itself with
    -- our own payload (camera, targets, mouse), and fires the packet on the remote the replay hook caught.
    -- Everything is written to BladeBall/signer_hunt.txt.
    local SG = { fn = nil, args = nil, running = false, rows = {}, cnt = nil, fails = 0 }
    Parry.signer = SG
    local SIGP = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"
    local function looksSigned(v)
        return type_(v) == "string" and #v >= 54 and v:sub(1, 18):find("^%x+$") ~= nil and v:sub(19, 54):find(SIGP) ~= nil
    end
    local function brief(v)
        local t = typeof_(v)
        if t == "string" then return ("string(%d) \"%s%s\""):format(#v, v:sub(1, 70), #v > 70 and "..." or "") end
        if t == "number" or t == "boolean" then return t .. " " .. tostring_(v) end
        return t
    end
    function Parry.signerReady() return SG.fn ~= nil and RP.remote ~= nil and RP.remote.Parent ~= nil end
    function Parry.signerHunt(seconds, done)
        if SG.running then return false, "already running" end
        if not hookfunction_ then return false, "no hookfunction" end
        local getups = Util.rGetUps()
        local pry = Util.findPry()
        if type_(getups) ~= "function" or not pry then return false, "no getupvalues / PRY" end
        local okR, entry = pcall_(require, pry)
        if not okR or type_(entry) ~= "function" then return false, "require(PRY) gave " .. typeof_(entry) end
        SG.running, SG.rows, SG.fn, SG.args, SG.cnt, SG.fails = true, {}, nil, nil, nil, 0
        pcall_(Parry.replayArm) -- the same parry also teaches us the remote
        local fns, seen, queue, head = {}, {}, { { entry, 0 } }, 1
        while head <= #queue and #fns < 250 do
            local o, depth = queue[head][1], queue[head][2]
            head = head + 1
            if type_(o) == "function" and not seen[o] then
                seen[o] = true
                local isC = false
                if type_(iscclosure) == "function" then local okC, r = pcall_(iscclosure, o); isC = okC and r end
                if not isC then
                    fns[#fns + 1] = o
                    if depth < 5 then
                        pcall_(function()
                            for _, v in pairs(getups(o)) do
                                local tv = type_(v)
                                if tv == "function" then queue[#queue + 1] = { v, depth + 1 }
                                elseif tv == "table" and depth < 4 then
                                    local c = 0
                                    for _, x in next, v do
                                        c = c + 1
                                        if c > 40 then break end
                                        if type_(x) == "function" then queue[#queue + 1] = { x, depth + 1 } end
                                    end
                                end
                            end
                        end)
                    end
                end
            end
        end
        local hooks = {}
        for idx, fn in ipairs(fns) do
            local calls, old = 0, nil
            local ok
            ok, old = pcall_(hookfunction_, fn, function(...)
                if SG.running and calls < 30 then
                    calls = calls + 1
                    local args = table.pack(...)
                    local res = table.pack(old(...))
                    local signed, carried
                    for i = 1, res.n do if looksSigned(res[i]) then signed = i end end
                    for i = 1, args.n do if looksSigned(args[i]) then carried = i end end
                    if signed or carried then
                        local a, r = {}, {}
                        for i = 1, args.n do a[i] = brief(args[i]) end
                        for i = 1, res.n do r[i] = brief(res[i]) end
                        SG.rows[#SG.rows + 1] = ("fn#%d call %d  %s\n    args: %s\n    returns: %s"):format(idx, calls,
                            signed and "RETURNS the signed string" or "is GIVEN the signed string", table.concat(a, " | "), table.concat(r, " | "))
                        if signed and not SG.fn then SG.fn, SG.args = old, args end
                    end
                    return table.unpack(res, 1, res.n)
                end
                return old(...)
            end)
            if ok and type_(old) == "function" then hooks[#hooks + 1] = { fn = fn, old = old } end
        end
        logp(("signer hunt: hooked %d of %d functions reachable from PRY -- parry once (or let auto parry fire) within %ds"):format(#hooks, #fns, seconds or 20))
        task.delay(seconds or 20, function()
            SG.running = false
            for _, h in ipairs(hooks) do pcall_(hookfunction_, h.fn, h.old) end
            local text = ("==== signer hunt %s: %d functions read, %d hooked, signer %s, remote %s\n%s\n"):format(SCRIPT_VERSION, #fns, #hooks,
                SG.fn and "FOUND" or "not found", RP.remote and RP.remote.Name or "not caught", table.concat(SG.rows, "\n"))
            pcall_(function()
                if makefolder and isfolder and not isfolder("BladeBall") then makefolder("BladeBall") end
                if writefile then writefile("BladeBall/signer_hunt.txt", text) end
            end)
            pcall_(function() if setclipboard then setclipboard(text) end end)
            logp(("signer hunt: %s -> BladeBall/signer_hunt.txt"):format(SG.fn and "signer found" or "no function returned a signed string"))
            if done then pcall_(done, SG.fn ~= nil, RP.remote ~= nil) end
        end)
        return true
    end
    function Parry.signedFire(spam)
        local remote = RP.remote
        if not SG.fn or not remote or not remote.Parent then return "unarmed" end
        local cam = Workspace.CurrentCamera
        if not cam then return "blocked" end
        local cf, mouse = cam.CFrame, UserInputService:GetMouseLocation()
        local pos, look, up = cf.Position, cf.LookVector, cf.UpVector
        local tbl, parts = {}, {}
        local alive = Workspace:FindFirstChild("Alive")
        for _, ch in ipairs(alive and alive:GetChildren() or {}) do
            local root = ch:FindFirstChild("HumanoidRootPart")
            if root then
                local pt = cam:WorldToScreenPoint(root.Position)
                tbl[ch.Name] = pt
                parts[#parts + 1] = ("s%d:%s=v%.2f,%.2f,%.2f,"):format(#ch.Name, ch.Name, pt.X, pt.Y, pt.Z)
            end
        end
        local lit = UserInputService:GetLastInputType()
        if not (lit == Enum.UserInputType.MouseButton1 or lit == Enum.UserInputType.MouseButton2 or lit == Enum.UserInputType.Keyboard) then
            mouse = Vector2.new(cam.ViewportSize.X / 2, cam.ViewportSize.Y / 2)
        end
        local window = RP.window or 0.5
        local payload = ("d%.3f;c%.2f,%.2f,%.2f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f;{%s};{d1.000=d%.3f,d2.000=d%.3f,};F;"):format(
            window, pos.X, pos.Y, pos.Z, look.X, look.Y, look.Z, up.X, up.Y, up.Z, table.concat(parts), mouse.X, mouse.Y)
        local aim = { mouse.X, mouse.Y }
        local args = {}
        for i = 1, SG.args.n do
            local v, t = SG.args[i], typeof_(SG.args[i])
            if t == "string" and v:find(";F;", 1, true) then v = payload
            elseif t == "number" and v > 1e9 then v = floor_(Workspace:GetServerTimeNow() * 100)
            elseif t == "number" and v % 1 == 0 and v >= 0 then SG.cnt = (SG.cnt or v) + 1; v = SG.cnt
            elseif t == "CFrame" then v = cf
            elseif t == "table" then
                local k, x = next(v)
                if typeof_(x) == "Vector3" then v = tbl elseif type_(v[1]) == "number" and v[3] == nil then v = aim end
            end
            args[i] = v
        end
        local res = table.pack(pcall_(SG.fn, table.unpack(args, 1, SG.args.n)))
        local signed
        if res[1] then for i = 2, res.n do if looksSigned(res[i]) then signed = res[i]; break end end end
        if not signed then
            SG.fails = SG.fails + 1
            if SG.fails <= 3 then logp("signer: the function gave no signed string (" .. tostring_(res[2]) .. ")") end
            return "blocked"
        end
        Core.last_send_at, Core.sends = clock_(), (Core.sends or 0) + 1
        remote:FireServer(signed, window, cf, tbl, aim, false)
        return "sent"
    end
    Core.known_fakes = { ["90fa5062-066f-4376-b9e9-8adc47fbd983"] = true, ["2983784e-7f10-4278-a8d1-259db4906a2b"] = true }

    local H = { fire = nil, nc = nil, want = false, until_t = 0 }

    -- "Game function": nothing is captured or forged, the game's own PRY function is called with the same
    -- arguments its parry handler gives it (works whatever the packet looks like; the 6461 update rewrote PRY as a
    -- VM and changed what the hook sees). Falls back to the hook if PRY can't be required three times in a row.
    local function capMethod()
        if (S.parry_source == "Game function" or Core.signed_remote) and not Core.fn_failed then return "getgc" end
        return S.one_parry_capture and "Both" or "Namecall"
    end

    local function restoreNc(original)
        local ok = pcall_(function()
            local mt = getrawmetatable_(game)
            local wasRo = isreadonly and isreadonly(mt)
            setreadonly_(mt, false)
            rawset(mt, "__namecall", original)
            if wasRo ~= false then setreadonly_(mt, true) end
        end)
        if not ok then pcall_(hookmetamethod_, game, "__namecall", original) end
    end

    local function learn(remote, hash, uid, token, a4, t, exact)
        local text = tostring_(floor_(t * 100))
        if #token ~= #text then return end
        local key = {}
        for i = 1, #text do key[i] = bxor_(byte_(token, i), (byte_(text, i) + i) % 256) end
        local prev = Core.cap
        Core.cap_n = Core.cap_n + 1
        Core.cap = { remote = remote, hash = hash, uid = uid, key = key, len = #text, ball2 = typeof_(a4) == "CFrame",
            verified = Core.bac() == hash or hash == Core.known_real, id = Core.cap_n,
            win = type_(a4) == "number" and a4 or nil, exact = exact == true }
        local text2 = tostring_(floor_(t * 100) - 1)
        if not exact and #text2 == #token then
            local alt, differs = {}, false
            for i = 1, #text2 do
                alt[i] = bxor_(byte_(token, i), (byte_(text2, i) + i) % 256)
                if alt[i] ~= key[i] then differs = true end
            end
            if differs then Core.cap.alt_key = alt end
        end
        Core.misses, Core.pending = 0, nil
        if Parry.onCapture then task.defer(pcall, Parry.onCapture, Core.cap) end
        DBG.ev((Core.cap.verified and "CAPTURE: real parry hash confirmed" or "CAPTURE: taken (real hash not readable)")
            .. (exact and ", key from the sender's own clock read (exact)" or ", key from the hook's clock read (may be a tick off)"))
        logp(("capture #%d: %s, key %s"):format(Core.cap.id, Core.cap.verified and "real hash" or "hash not confirmed",
            exact and "exact (the sender's own clock read)" or "from the hook's clock read -- a second key is kept in case it was a tick off"))
    end

    -- 6461+ packet: 9 args, a 64-hex signature, a counter, server time x100, a text payload ("d0.500;c...;F;"), the
    -- window, a CFrame, a player -> position table, the aim {x, y} and false. The remote's name is a random hash that
    -- differs per session, so it is recognised by this shape. The signature covers the payload and counter, so it
    -- can't be replayed or forged from a capture: it is only noted here, and "Game function" makes the game sign it.
    -- The argument order has already changed between servers/builds (sig, counter, time, payload, ... then counter,
    -- token, payload, time, ...), so a parry packet is recognised by what its arguments ARE, not where they are:
    -- the payload text ("d0.500;c...;F;"), a CFrame, a table of Vector3, an {x, y} table, numbers and other strings.
    -- 0.8.9: the newest build sends 6 args: one string "<counter 8 hex><server time x100, 10 hex><signature, 32 hex as
    -- 8-4-4-4-12><payload>", then the window, a CFrame, the targets table, the aim table and false. Nothing in it can be
    -- derived from a capture (the signature is made inside the game's VM), so it is only recognised, never forged.
    local function parryRolesV2(a)
        local s = a[1]
        if type_(s) ~= "string" or #s < 60 or a[7] ~= nil then return nil end
        if not (s:sub(1, 18):find("^%x+$") and s:sub(19, 54):find("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$")) then return nil end
        if not (s:find(";c", 1, true) and s:find(";F;", 1, true)) then return nil end
        if typeof_(a[3]) ~= "CFrame" or type_(a[4]) ~= "table" or type_(a[5]) ~= "table" then return nil end
        return { v2 = true, tokens = { 1 }, payload = 1, counter = 1, time = 1, window = 2, cf = 3, targets = 4, aim = 5 }
    end
    local function parryRoles(a)
        local v2 = parryRolesV2(a)
        if v2 then return v2 end
        local r, others = { tokens = {} }, 0
        for i = 1, 12 do
            local v = a[i]
            if v == nil then break end
            local t = typeof_(v)
            if t == "string" then
                if v:find("^d[%d%.]+;c") and v:find(";F;", 1, true) then r.payload = i else r.tokens[#r.tokens + 1] = i end
            elseif t == "CFrame" then r.cf = i
            elseif t == "table" then
                if type_(v[1]) == "number" and type_(v[2]) == "number" and v[3] == nil then r.aim = i
                else
                    local _, x = next(v)
                    if typeof_(x) == "Vector3" then r.targets = i end
                end
            elseif t == "number" then
                if v > 1e9 then r.time = i
                elseif v <= 10 and v % 1 ~= 0 and not r.window then r.window = i
                else r.counter = i end
            end
        end
        if r.payload and r.cf and r.targets and r.aim and r.time and r.counter then return r end
        return nil
    end
    -- 0.9.1: a bait. On some servers the game itself fires a parry-shaped packet (9 args, 64-hex signature, 17 fake
    -- "Target<uuid>" players) from ReplicatedStorage.Shared.JumpModifiers right after a Touch/Button remote. The real
    -- parry comes from SwordsController. Learning that bait remote and firing on it is what got the account kicked.
    local function isBait(a)
        local okS, cs = pcall_(function() return getcallingscript and getcallingscript() end)
        if okS and cs then
            local okN, full = pcall_(function() return cs:GetFullName() end)
            if okN and type_(full) == "string" and not full:find("SwordsController", 1, true) then return true end
        end
        for i = 1, 12 do
            local v = a[i]
            if type_(v) == "table" then
                local k = next(v)
                if type_(k) == "string" and k:find("^Target<") then return true end
            elseif type_(v) == "string" and v:find("s%d+:Target<") then return true end
        end
        return false
    end
    local function isSignedParry(self, a)
        if typeof_(self) ~= 'Instance' then return false end
        if isBait(a) then return false end
        local okc, cls = pcall_(function() return self.ClassName end)
        if not okc or (cls ~= "RemoteEvent" and cls ~= "UnreliableRemoteEvent") then return false end
        return parryRoles(a) ~= nil
    end
    local function inspect(entry)
        local self, a = entry[1], entry[3]
        if isSignedParry(self, a) then
            if Core.signed_remote ~= self.Name then
                Core.signed_remote = self.Name
                logp(("signed parry packet seen on %s: it can't be replayed from a capture -- use the \"Game function\" parry source"):format(self.Name))
            end
            return false
        end
        local a1, a2, a3, a4, a5 = a[1], a[2], a[3], a[4], a[5]
        local real, f1, f2 = Core.bac()
        if a1 == f1 or a1 == f2 or Core.known_fakes[a1] then return false end
        if real and a1 ~= real then return false end
        if entry[5] == "fire" and not (a1 == (real or Core.known_real)) then return false end
        if typeof_(self) == 'Instance' and self.ClassName == 'RemoteEvent'
            and type_(a1) == 'string' and #a1 == 36 and a1 ~= JOB_ID and type_(a2) == 'string' and type_(a3) == 'string'
            and ((type_(a4) == 'number' and typeof_(a5) == 'CFrame') or (typeof_(a4) == 'CFrame' and typeof_(a5) == 'CFrame')) then
            local t, st, exact = entry[4], entry[6], false
            if type_(st) == "number" and st <= t + 1e-3 and t - st < 0.05 then t, exact = st, true end
            learn(self, a1, a2, a3, a4, t, exact)
            return true
        end
        return false
    end

    local box = { want = false, nc = nil, fire = nil, list = {}, ws = Workspace, now = Workspace.GetServerTimeNow, sv_t = nil }
    function box.stamp(t, ...)
        if type_(t) == "number" then box.sv_t = t end
        return t, ...
    end
    function box.take()
        local t = box.sv_t
        box.sv_t = nil
        return t
    end
    Util.HOOK_NAME = "=ReplicatedStorage.Packages._Index.sleitnick_net@0.1.0.net"

    do
        local ok, renv = pcall(function() return getrenv and getrenv() end)
        Util.CLEAN_ENV = (ok and type(renv) == 'table' and renv.writefile == nil) and setmetatable({}, { __index = renv }) or {}
    end
    function Util.mkBody(src, chunk, ...)
        local args = table.pack(...)
        local ok, fn = pcall(function()
            local factory = loadstring(src, chunk or Util.HOOK_NAME)
            if setfenv then setfenv(factory, Util.CLEAN_ENV) end
            return factory(table.unpack(args, 1, args.n))
        end)
        return ok and type(fn) == 'function' and fn or nil
    end
    local NC_BODY = function(self, ...)
        if box.want then
            local n = select_("#", ...)
            if n == 0 then
                if getnamecallmethod_() == "GetServerTimeNow" then return box.stamp(box.nc(self, ...)) end
            elseif n >= 6 and getnamecallmethod_() == "FireServer" then
                local l = box.list
                if #l < 4 then l[#l + 1] = { self, n, { ... }, box.now(box.ws), "nc", box.take() } end
            end
        end
        return box.nc(self, ...)
    end
    local FIRE_BODY = function(self, ...)
        if select_("#", ...) >= 6 and box.want then
            local l = box.list
            if #l < 4 then l[#l + 1] = { self, select_("#", ...), { ... }, box.now(box.ws), "fire", box.take() } end
        end
        return box.fire(self, ...)
    end

    local function unhook()
        local fire, nc = H.fire, H.nc
        H.fire, H.nc, H.want, box.want, box.sv_t = nil, nil, false, false, nil
        if fire and not (restore_ and pcall_(restore_, FIRE_FN)) then pcall_(hookfunction_, FIRE_FN, fire) end
        if nc then restoreNc(nc) end
        box.nc, box.fire = nil, nil
    end
    Core.unhook = unhook

    local function arm(hold)
        if Core.cap or not isLive() then return false end
        if capMethod() == "getgc" then return false end
        H.want, H.until_t = true, clock_() + (hold or 0.2)
        if H.fire or H.nc then return true end
        box.list = {}
        local method = capMethod()
        if method ~= "Namecall" and hookfunction_ and FIRE_FN then
            local ok, old = pcall(hookfunction_, FIRE_FN, newcclosure_(FIRE_BODY))
            if ok and type(old) == 'function' then H.fire, box.fire = old, old end
        end
        if method ~= "FireServer" and hookmetamethod_ and getnamecallmethod_ then
            local ok, old = pcall(hookmetamethod_, game, "__namecall", newcclosure_(NC_BODY))
            if ok and type(old) == 'function' then H.nc, box.nc = old, old end
        end
        if not (H.fire or H.nc) then H.want = false; return false end
        box.want = true
        local upAt, done = clock_(), false
        local function finish()
            if done then return end
            done = true
            unhook()
            box.list = {}
            pcall(flight, ("hook (%s) was up %.1fms -- %s"):format(capMethod(), (clock_() - upAt) * 1000,
                Core.cap and "caught the parry" or "nothing caught"))
        end
        H.check = function()
            if done then return true end
            local l = box.list
            for i = 1, #l do
                if pcall_(inspect, l[i]) and Core.cap then break end
            end
            if Core.cap then finish(); return true end
            if #l > 0 then box.list = {} end
            return false
        end
        task.spawn(function()
            while not done and (H.fire or H.nc) and clock_() < H.until_t do
                task.wait()
                if H.check() then return end
            end
            finish()
        end)
        return true
    end

    -- Parry spy: records every remote the game fires for a few seconds (class, name, argument count and each
    -- argument's type and value, strings also as hex) while you press Parry once yourself, and writes it to
    -- BladeBall/parry_spy.txt. It is how the layout of a new parry packet is read when the hook stops matching.
    local Spy = { on = false, rows = {} }
    local function spyVal(v, depth)
        local t = typeof_(v)
        if t == "string" then
            -- in full (parry packets carry a signature and a ~1300 character payload): raw text when printable,
            -- hex of every byte when not
            local full = v:sub(1, 4000)
            if full:find("[^%w%p ]") then
                local hex = {}
                for i = 1, math.min(#full, 256) do hex[#hex + 1] = ("%02x"):format(byte_(full, i)) end
                return ("string(%d) hex %s"):format(#v, table.concat(hex))
            end
            return ("string(%d) %s"):format(#v, full)
        elseif t == "number" then return ("number %.17g"):format(v)
        elseif t == "boolean" or t == "nil" then return t .. " " .. tostring_(v)
        elseif t == "CFrame" then
            return "CFrame " .. table.concat({ v:GetComponents() }, ",")
        elseif t == "Vector3" then return ("Vector3(%.1f,%.1f,%.1f)"):format(v.X, v.Y, v.Z)
        elseif t == "Vector2" then return ("Vector2(%.1f,%.1f)"):format(v.X, v.Y)
        elseif t == "Instance" then return ("Instance %s %s"):format(v.ClassName, v.Name)
        elseif t == "buffer" then
            local n = buffer.len(v)
            local hex = {}
            for i = 0, math.min(n, 48) - 1 do hex[#hex + 1] = ("%02x"):format(buffer.readu8(v, i)) end
            return ("buffer(%d) hex %s"):format(n, table.concat(hex))
        elseif t == "table" then
            if depth >= 2 then return "table" end
            local parts, n = {}, 0
            for k, x in pairs(v) do
                n = n + 1
                if n <= 40 then parts[#parts + 1] = ("[%s]=%s"):format(tostring_(k), spyVal(x, depth + 1)) end
            end
            return ("table(%d){%s}"):format(n, table.concat(parts, ", "))
        end
        return t .. " " .. tostring_(v)
    end
    local spyBox = { nc = nil, fires = {} }
    local function spyRecord(self, ...)
        if Spy.on and Parry.rpFeed then Parry.rpFeed(self, ...) end
        if not Spy.on or #Spy.rows >= 150 then return end
        local okc, cls = pcall_(function() return self.ClassName end)
        if not okc or (cls ~= "RemoteEvent" and cls ~= "UnreliableRemoteEvent") then return end
        local n = select_("#", ...)
        local args = { ... }
        -- the noise (analytics, ping, AFK) is skipped: a parry packet has 9 arguments and a camera frame
        if n < 3 and not (self.Name:find("Block") or self.Name:find("Parry")) then return end
        local row = { ("t+%.3f  server %.4f  %s  %s  %d args"):format(clock_() - Spy.t0, Workspace:GetServerTimeNow(), cls, self.Name, n) }
        for i = 1, math.min(n, 12) do
            local ok, txt = pcall_(spyVal, args[i], 0)
            row[#row + 1] = ("    #%d %s"):format(i, ok and txt or "?")
        end
        local okS, cs = pcall_(function() return getcallingscript and getcallingscript() end)
        if okS and cs then row[#row + 1] = "    from " .. tostring_(cs:GetFullName()) end
        Spy.rows[#Spy.rows + 1] = table.concat(row, "\n")
    end
    function Parry.spyStart(seconds)
        if Spy.on then return false end
        Spy.on, Spy.rows, Spy.t0 = true, {}, clock_()
        -- what the signature could be built from: ids, the old hash globals, the sword and match state
        local head = { ("JobId %s  PlaceId %s  UserId %s  Name %s"):format(tostring_(game.JobId), tostring_(game.PlaceId), tostring_(LocalPlayer.UserId), me) }
        pcall_(function()
            local g = getrenv and getrenv()._G
            if type_(g) == "table" then
                local ks = {}
                for k, v in pairs(g) do ks[#ks + 1] = tostring_(k) .. "=" .. (type_(v) == "string" and v:sub(1, 80) or type_(v)) end
                head[#head + 1] = "_G: " .. table.concat(ks, ", ")
            end
        end)
        pcall_(function()
            local ats = {}
            for k, v in pairs(LocalPlayer:GetAttributes()) do ats[#ats + 1] = tostring_(k) .. "=" .. tostring_(v) end
            head[#head + 1] = "player attributes: " .. table.concat(ats, ", ")
        end)
        Spy.head = table.concat(head, "\n")
        if hookmetamethod_ and getnamecallmethod_ then
            local ok, old = pcall_(hookmetamethod_, game, "__namecall", newcclosure_(function(self, ...)
                if Spy.on and getnamecallmethod_() == "FireServer" then spyRecord(self, ...) end
                return spyBox.nc(self, ...)
            end))
            if ok and type_(old) == "function" then spyBox.nc = old end
        end
        spyBox.fires = {}
        local seen = {}
        local function hookClass(cls)
            local inst
            pcall_(function()
                for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
                    if d.ClassName == cls then inst = d; break end
                end
            end)
            local fn = inst and inst.FireServer
            if type_(fn) ~= "function" or seen[fn] or not hookfunction_ then return end
            seen[fn] = true
            local ok, old = pcall_(hookfunction_, fn, newcclosure_(function(self, ...)
                if Spy.on then spyRecord(self, ...) end
                return spyBox.fires[fn](self, ...)
            end))
            if ok and type_(old) == "function" then spyBox.fires[fn] = old end
            spyBox.hooked = spyBox.hooked or {}
            spyBox.hooked[#spyBox.hooked + 1] = fn
        end
        hookClass("RemoteEvent")
        hookClass("UnreliableRemoteEvent")
        task.delay(seconds or 10, function() Parry.spyStop() end)
        return true
    end
    function Parry.spyStop()
        if not Spy.on then return end
        Spy.on = false
        if spyBox.nc then restoreNc(spyBox.nc); spyBox.nc = nil end
        for _, fn in ipairs(spyBox.hooked or {}) do
            local old = spyBox.fires[fn]
            if old then pcall_(hookfunction_, fn, old) end
        end
        spyBox.hooked, spyBox.fires = nil, {}
        local text = ("==== parry spy %s, %d remote calls\n%s\n%s\n"):format(SCRIPT_VERSION, #Spy.rows, Spy.head or "", table.concat(Spy.rows, "\n"))
        pcall_(function()
            if makefolder and isfolder and not isfolder("BladeBall") then makefolder("BladeBall") end
            if writefile then writefile("BladeBall/parry_spy.txt", text) end
        end)
        pcall_(function() if setclipboard then setclipboard(text) end end)
        logp(("parry spy: %d calls -> BladeBall/parry_spy.txt (and the clipboard)"):format(#Spy.rows))
        if Parry.onSpyDone then pcall_(Parry.onSpyDone, #Spy.rows) end
    end
    -- Key hunt (0.8.8, no getgc): the parry signature is a 64 character HMAC keyed by something the game holds. This
    -- starts at require(PRY) and follows its upvalues, constants and the tables/functions they hold (a few hundred
    -- objects, depth-limited) and writes every string of 8-128 printable characters, every buffer (hex) and every
    -- number to BladeBall/key_hunt.txt, to be tried offline as keys against the packets a parry spy recorded. It only
    -- reads: no hooks, no memory scan, nothing is sent anywhere.
    function Parry.keyHunt(done)
        if Parry.hunting then return false end
        local getups = Util.rGetUps()
        local pry = Util.findPry()
        if type_(getups) ~= "function" or not pry then return false end
        local okR, entry = pcall_(require, pry)
        if not okR or entry == nil then return false end
        Parry.hunting = true
        task.spawn(function()
            local seen, out, nodes = {}, {}, 0
            local gconst = (debug and debug.getconstants) or getconstants
            local function hex(b)
                local ok, s = pcall_(function() return buffer.tostring(b) end)
                if not ok or type_(s) ~= "string" then return "?" end
                return (s:sub(1, 256):gsub(".", function(c) return ("%02x"):format(byte_(c)) end)) .. (#s > 256 and ("...(" .. #s .. " bytes)") or "")
            end
            local function add(v, where)
                if #out >= 20000 then return end
                local t = typeof_(v)
                if t == "string" then
                    if #v >= 8 and #v <= 128 and not v:find("[^%w%p ]") and not seen[v] then
                        seen[v] = true
                        out[#out + 1] = where .. "\tstring\t" .. v
                    end
                elseif t == "buffer" then
                    if not seen[v] then seen[v] = true; out[#out + 1] = where .. "\tbuffer\t" .. hex(v) end
                elseif t == "number" then
                    if v % 1 ~= 0 or math.abs(v) > 1000 then
                        local key = "n" .. tostring_(v)
                        if not seen[key] then seen[key] = true; out[#out + 1] = where .. "\tnumber\t" .. tostring_(v) end
                    end
                end
            end
            local queue = { { entry, 0, "pry" } }
            local head = 1
            while head <= #queue and nodes < 600 do
                local item = queue[head]; head = head + 1
                local o, depth, path = item[1], item[2], item[3]
                local t = typeof_(o)
                if (t == "function" or t == "table") and not seen[o] then
                    seen[o] = true
                    nodes = nodes + 1
                    if t == "function" then
                        pcall_(function()
                            for i, v in pairs(getups(o)) do
                                add(v, path .. ".up" .. tostring_(i))
                                local tv = typeof_(v)
                                if (tv == "function" or tv == "table") and depth < 5 then queue[#queue + 1] = { v, depth + 1, path .. ".up" .. tostring_(i) } end
                            end
                        end)
                        if type_(gconst) == "function" then
                            pcall_(function() for i, v in pairs(gconst(o)) do add(v, path .. ".const" .. tostring_(i)) end end)
                        end
                    else
                        pcall_(function()
                            local c = 0
                            for k, v in next, o do
                                c = c + 1
                                if c > 300 then break end
                                add(v, path .. "[" .. tostring_(k) .. "]")
                                local tv = typeof_(v)
                                if (tv == "function" or tv == "table") and depth < 5 then queue[#queue + 1] = { v, depth + 1, path .. "[" .. tostring_(k) .. "]" } end
                            end
                        end)
                    end
                    if nodes % 40 == 0 then task.wait() end
                end
            end
            local text = ("==== key hunt %s, %d items from %d objects (no getgc)\n%s\n"):format(SCRIPT_VERSION, #out, nodes, table.concat(out, "\n"))
            pcall_(function()
                if makefolder and isfolder and not isfolder("BladeBall") then makefolder("BladeBall") end
                if writefile then writefile("BladeBall/key_hunt.txt", text) end
            end)
            Parry.hunting = false
            logp(("key hunt: %d items from %d objects -> BladeBall/key_hunt.txt"):format(#out, nodes))
            if done then pcall_(done, #out) end
        end)
        return true
    end
    -- Replay test: hooks once, keeps the signature (and the remote) of the game's own next parry, then unhooks.
    -- Parry.replayFire() sends that same 64-hex signature again with every other argument rebuilt (counter + 1,
    -- fresh server time x100, payload from the live camera, positions and mouse, the same window), to see what the
    -- server does with a repeated signature.
    local RP = { armed = false, remote = nil, sig = nil, counter = nil, names = nil, window = 0.5, sent = 0, nc = nil, fires = {} }
    local function rpFinish(remote, a, roles)
        RP.remote, RP.args, RP.roles, RP.armed, RP.caught_at = remote, a, roles, false, clock_()
        RP.counter = roles.v2 and tonumber(a[1]:sub(1, 8), 16) or a[roles.counter]
        RP.window = roles.window and a[roles.window] or 0.5
        RP.sig = a[roles.tokens[1] or 0]
        task.defer(function() Parry.spyStop() end)
        local kept = {}
        for _, i in ipairs(roles.tokens) do kept[#kept + 1] = ("arg %d (%d chars)"):format(i, #a[i]) end
        logp(("replay test: kept %s from %s; counter is arg %d, time arg %d, payload arg %d, cframe %d, targets %d, aim %d"):format(
            table.concat(kept, ", "), remote.Name, roles.counter, roles.time, roles.payload, roles.cf, roles.targets, roles.aim))
        if Parry.onReplayCaught then pcall_(Parry.onReplayCaught, table.concat(kept, ", ")) end
    end
    local function rpSee(self, ...)
        if not RP.armed then return end
        RP.total = (RP.total or 0) + 1
        local n = select_("#", ...)
        if n < 6 then return end
        local a = { ... }
        local roles = isSignedParry(self, a) and parryRoles(a)
        if roles then
            RP.armed = false
            local copy = {}
            for i = 1, n do copy[i] = a[i] end
            task.defer(rpFinish, self, copy, roles)
        elseif (RP.seen or 0) < 8 then
            RP.seen = (RP.seen or 0) + 1
            pcall_(function() logp(("replay test: saw %s with %d args, first is %s -- not the parry packet"):format(tostring_(self.Name), n, typeof_(a[1]))) end)
        end
    end
    -- uses the parry spy's own hooks (the ones that recorded the packet): the spy records for 20s and every call it
    -- sees is also offered to rpSee, which keeps the first signed parry packet.
    function Parry.replayArm()
        if RP.armed or Spy.on then return false end
        RP.armed, RP.seen, RP.total = true, 0, 0
        Parry.rpFeed = rpSee
        if not Parry.spyStart(20) then RP.armed = false; return false end
        task.delay(20.5, function()
            if RP.armed then
                RP.armed = false
                logp(("replay test: gave up after 20s, saw %d FireServer calls (%d rows in the spy), none was the parry packet"):format(RP.total or 0, #Spy.rows))
                if Parry.onReplayCaught then pcall_(Parry.onReplayCaught, nil, 0, RP.total or 0) end
            end
        end)
        return true
    end
    function Parry.replayFire()
        if not RP.args or not RP.remote then return false, "no signature kept yet" end
        local cam = Workspace.CurrentCamera
        if not cam then return false, "no camera" end
        local cf, mouse = cam.CFrame, UserInputService:GetMouseLocation()
        local pos, look, up = cf.Position, cf.LookVector, cf.UpVector
        -- the game builds this table from workspace.Alive: every character with a HumanoidRootPart, keyed by name,
        -- value = camera:WorldToScreenPoint(root.Position) (x, y on screen, z = depth), NOT a world position
        local tbl, parts = {}, {}
        local alive = Workspace:FindFirstChild("Alive")
        for _, ch in ipairs(alive and alive:GetChildren() or {}) do
            local root = ch:FindFirstChild("HumanoidRootPart")
            if root then
                local p = cam:WorldToScreenPoint(root.Position)
                tbl[ch.Name] = p
                parts[#parts + 1] = ("s%d:%s=v%.2f,%.2f,%.2f,"):format(#ch.Name, ch.Name, p.X, p.Y, p.Z)
            end
        end
        local lit = UserInputService:GetLastInputType()
        if not (lit == Enum.UserInputType.MouseButton1 or lit == Enum.UserInputType.MouseButton2 or lit == Enum.UserInputType.Keyboard) then
            mouse = Vector2.new(cam.ViewportSize.X / 2, cam.ViewportSize.Y / 2)
        end
        local payload = ("d%.3f;c%.2f,%.2f,%.2f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f;{%s};{d1.000=d%.3f,d2.000=d%.3f,};F;"):format(
            RP.window, pos.X, pos.Y, pos.Z, look.X, look.Y, look.Z, up.X, up.Y, up.Z, table.concat(parts), mouse.X, mouse.Y)
        if RP.roles.v2 then return false, "this build signs the whole packet inside the game: it can't be replayed, use the Game function parry source" end
        RP.counter = RP.counter + 1
        RP.sent = RP.sent + 1
        local R, args = RP.roles, {}
        for i, v in pairs(RP.args) do args[i] = v end
        args[R.counter] = RP.counter
        args[R.time] = floor_(Workspace:GetServerTimeNow() * 100)
        args[R.payload] = payload
        args[R.cf] = cf
        args[R.targets] = tbl
        args[R.aim] = { mouse.X, mouse.Y }
        RP.remote:FireServer(table.unpack(args, 1, #RP.args))
        logp(("replay test: sent #%d, counter %d, same token(s) %s..."):format(RP.sent, RP.counter, tostring_(RP.sig):sub(1, 8)))
        return true
    end
    -- Remote hunt (no press, no hook). The game's Net package hands out hashed remotes: Net:RemoteEvent("X") returns
    -- RE/<64 hex>, a per-server name, and the folder also holds a plain-named decoy RE/X for almost every X. The parry
    -- remote is asked for inside the obfuscated PRY, so its plain name has no decoy. So: resolve every plain name
    -- through the game's own Net, read Net's own cache through getgc (plain name -> remote, including what PRY asked
    -- for), and what is left over -- hashed RemoteEvents nobody else owns and nobody on the client listens to -- is
    -- the parry remote. Writes BladeBall/remote_hunt.txt.
    -- Net folder watcher, from script load: when each hashed remote showed up (the parry remote looks like it is only
    -- created by the server once you parry, together with one other remote).
    local NetWatch = { at_load = {}, added = {}, t0 = clock_() }
    task.spawn(function()
        local folder
        pcall_(function() folder = ReplicatedStorage.Packages._Index["sleitnick_net@0.1.0"].net end)
        if not folder then return end
        for _, ch in ipairs(folder:GetChildren()) do NetWatch.at_load[ch] = true end
        folder.ChildAdded:Connect(function(ch)
            NetWatch.added[ch] = { t = clock_() - NetWatch.t0, since_parry = RP and RP.caught_at and (clock_() - RP.caught_at) or nil }
        end)
    end)
    function Parry.findRemote(done)
        if Parry.remoteHunting then return false end
        Parry.remoteHunting = true
        task.spawn(function()
            local lines = {}
            local function out(l) lines[#lines + 1] = l end
            local folder
            pcall_(function() folder = ReplicatedStorage.Packages._Index["sleitnick_net@0.1.0"].net end)
            if not folder then
                Parry.remoteHunting = false
                logp("remote hunt: the Net folder isn't there")
                if done then pcall_(done, nil, 0) end
                return
            end
            local function isHash(n) return #n >= 60 and n:match("^U?R[EF]/%x+$") ~= nil end
            local owner, plainOf = {}, {}
            -- 1. the game's Net, asked for every plain name (local lookups, nothing is sent)
            local okN, Net = pcall_(require, ReplicatedStorage.Packages.Net)
            local asked, resolved = 0, 0
            if okN and type_(Net) == "table" then
                for _, ch in ipairs(folder:GetChildren()) do
                    local n = ch.Name
                    if not isHash(n) then
                        local kind, plain = n:match("^(U?R[EF])/(.+)$")
                        local method = (kind == "RE" and "RemoteEvent") or (kind == "RF" and "RemoteFunction") or (kind == "URE" and "UnreliableRemoteEvent")
                        local okM, fn = pcall_(function() return Net[method] end)
                        if method and okM and type_(fn) == "function" then
                            asked = asked + 1
                            local res
                            local th = task.spawn(function()
                                local ok, r = pcall_(fn, Net, plain)
                                if ok then res = r end
                            end)
                            if res == nil then pcall_(task.cancel, th) end
                            if typeof_(res) == "Instance" and res ~= ch then
                                resolved = resolved + 1
                                owner[res] = "Net:" .. method .. "(" .. plain .. ")"
                            end
                        end
                    end
                    if asked % 100 == 99 then task.wait() end
                end
            end
            out(("Net asked for %d plain names, %d came back as a hashed remote%s"):format(asked, resolved,
                okN and "" or (" (require(Net) failed: " .. tostring_(Net) .. ")")))
            -- every server has RE/<its JobId without dashes>, asked for by no readable script and heard by no one:
            -- checked against a caught parry (0.8.4): it is NOT the parry remote, kept only for the record
            local jid = tostring_(game.JobId):gsub("-", ""):lower()
            local jobRemote
            if okN and type_(Net) == "table" and #jid == 32 then
                local okM, fn = pcall_(function() return Net.RemoteEvent end)
                if okM and type_(fn) == "function" then
                    local th = task.spawn(function()
                        local ok, r = pcall_(fn, Net, jid)
                        if ok and typeof_(r) == "Instance" then jobRemote = r end
                    end)
                    if not jobRemote then pcall_(task.cancel, th) end
                end
            end
            if jobRemote then
                out(("JobId remote: Net:RemoteEvent(\"%s\") -> %s%s"):format(jid, jobRemote.Name,
                    RP.remote and (RP.remote == jobRemote and "   == the remote a parry was caught on" or ("   (a parry was caught on " .. RP.remote.Name .. ", not this one)")) or ""))
            else
                out("JobId remote: Net:RemoteEvent(\"" .. jid .. "\") gave nothing")
            end
            -- 2. Net's own cache (and any other table) through getgc: plain name -> hashed remote
            local cached = 0
            if type_(getgc) == "function" then
                local okG, list = pcall_(getgc, true)
                if okG and type_(list) == "table" then
                    for i = 1, #list do
                        local o = list[i]
                        if type_(o) == "table" and o ~= RP and o ~= NetWatch and o ~= NetWatch.added and o ~= NetWatch.at_load then
                            pcall_(function()
                                local c = 0
                                for k, v in next, o do
                                    c = c + 1
                                    if c > 3000 then break end
                                    if type_(k) == "string" and typeof_(v) == "Instance" and v.Parent == folder and isHash(v.Name) then
                                        if not plainOf[v] then cached = cached + 1 end
                                        plainOf[v] = k
                                    end
                                end
                            end)
                        end
                        if i % 2000 == 0 then task.wait() end
                    end
                end
            end
            out(("getgc: %d hashed remotes found in tables under a plain name"):format(cached))
            -- 3. what's left: hashed RemoteEvents no plain name owns, and who listens to each
            local cands = {}
            for idx, ch in ipairs(folder:GetChildren()) do
                if (ch.ClassName == "RemoteEvent" or ch.ClassName == "UnreliableRemoteEvent") and isHash(ch.Name) and not owner[ch] then
                    local nl = -1
                    if type_(getconnections) == "function" then
                        local okC, cs = pcall_(getconnections, ch.OnClientEvent)
                        if okC and type_(cs) == "table" then nl = #cs end
                    end
                    cands[#cands + 1] = { r = ch, listeners = nl, plain = plainOf[ch], idx = idx }
                end
            end
            table.sort(cands, function(x, y) return x.idx < y.idx end)
            local quiet = {}
            for _, c in ipairs(cands) do if c.listeners <= 0 then quiet[#quiet + 1] = c end end
            out(("%d hashed RemoteEvents left over, %d with no client listener:"):format(#cands, #quiet))
            for _, c in ipairs(cands) do
                local mark = (RP.remote and RP.remote == c.r) and "   <== the remote a parry was caught on" or ""
                local a = NetWatch.added[c.r]
                local when = NetWatch.at_load[c.r] and "there when the script loaded"
                    or (a and ("appeared %.1fs after load"):format(a.t)) or "appeared before the watcher started"
                out(("  #%d  %s  listeners=%s  plain name=%s  %s%s"):format(c.idx, c.r.Name, c.listeners < 0 and "?" or tostring_(c.listeners),
                    c.plain and ('"' .. c.plain .. '"') or "?", when, mark))
            end
            if RP.remote and not owner[RP.remote] then
                out("the caught parry remote IS in the leftovers" .. (plainOf[RP.remote] and (', its plain name is "' .. plainOf[RP.remote] .. '"') or ""))
            elseif RP.remote then
                out("the caught parry remote was claimed by " .. tostring_(owner[RP.remote]))
            end
            local newOnes = {}
            for ch, a in pairs(NetWatch.added) do
                if ch.Parent == folder then newOnes[#newOnes + 1] = ("  %s (%s)  +%.1fs after load, owned by %s"):format(ch.Name, ch.ClassName, a.t, owner[ch] or "no plain name") end
            end
            out(("%d remotes were added to the Net folder after the script loaded:"):format(#newOnes))
            for _, l in ipairs(newOnes) do out(l) end
            -- two servers so far: the parry remote was the later-created of the two leftovers (higher GetChildren index)
            Parry.foundRemote = quiet[#quiet] and quiet[#quiet].r or nil
            if Parry.foundRemote then
                out(("pick: %s (the later-created of %d)%s"):format(Parry.foundRemote.Name, #quiet,
                    RP.remote and (RP.remote == Parry.foundRemote and "   RIGHT: matches the caught parry" or "   WRONG: the parry was caught on " .. RP.remote.Name) or ""))
            end
            local text = ("==== remote hunt %s, JobId %s\n%s\n"):format(SCRIPT_VERSION, tostring_(game.JobId), table.concat(lines, "\n"))
            pcall_(function()
                if makefolder and isfolder and not isfolder("BladeBall") then makefolder("BladeBall") end
                if writefile then writefile("BladeBall/remote_hunt.txt", text) end
            end)
            pcall_(function() if setclipboard then setclipboard(text) end end)
            for _, l in ipairs(lines) do logp("remote hunt: " .. l) end
            Parry.remoteHunting = false
            if done then pcall_(done, Parry.foundRemote, #quiet) end
        end)
        return true
    end
    function Parry.hookState()
        if H.fire or H.nc then return "UP right now (capturing)" end
        return "down"
    end

    local Capture = { mode = "Your press", armed_at = 0, dry = 0, last_spam_key = -math.huge, lat = nil, last_press = -math.huge, since = nil }
    function Capture.auto() return Capture.mode == "Auto parry" or Capture.mode == "Spam" or Capture.mode == "Auto press" end
    Parry.Capture = Capture
    function Util.capWin() return 0.2 end
    local function pressBlockKey()
        if not isLive() then return false end
        Core.last_send_at, Core.sends = clock_(), (Core.sends or 0) + 1
        if type(keypress) == "function" and type(keyrelease) == "function" then
            if type(isrbxactive) == "function" then
                local okA, active = pcall(isrbxactive)
                if okA and active == false then return false end
            end
            local ok = pcall(function() keypress(0x46); keyrelease(0x46) end)
            if ok then return true end
        end
        local ok = pcall(function()
            local vim = cloneref(game:GetService('VirtualInputManager'))
            vim:SendKeyEvent(true, Enum.KeyCode.F, false, game)
            vim:SendKeyEvent(false, Enum.KeyCode.F, false, game)
        end)
        return ok
    end
    local function keyParry(capture)
        if capture then arm(Util.capWin()) end
        local r = pressBlockKey()
        if capture and H.check then H.check() end
        return r
    end
    function Util.inLobbyTrain()
        if not LocalPlayer:GetAttribute("LobbyTraining") then return false end
        local char, dead = LocalPlayer.Character, Workspace:FindFirstChild("Dead")
        return char ~= nil and dead ~= nil and char.Parent == dead
    end

    function Util.rGetUps()
        local g = (getgenv and getgenv()) or {}
        return rawget(g, "getupvalues") or getupvalues or (debug and debug.getupvalues)
    end
    function Util.findPry()
        local function clean(s) return (tostring(s):gsub("[^%w]", "")) end
        local p
        pcall(function()
            local c = ReplicatedStorage:FindFirstChild("Controllers")
            local sc = c and c:FindFirstChild("SwordsController")
            p = sc and sc:FindFirstChild("PRY")
        end)
        if not p then
            pcall(function()
                for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
                    if d:IsA("ModuleScript") and clean(d.Name):upper() == "PRY" then
                        local par = d.Parent
                        if par and clean(par.Name):find("[Ss]word") then p = d; break end
                        p = p or d
                    end
                end
            end)
        end
        return p
    end
    function Core.game_call(nowait, fn, ...)
        local args = table.pack(...)
        local env
        pcall(function() env = getrenv and getrenv() end)
        local setenv, box = setfenv, { done = false }
        local caller = function()
            if env and setenv then pcall(setenv, 0, env) end
            box.res = table.pack(pcall(fn, table.unpack(args, 1, args.n)))
            box.done = true
        end
        if env and setenv then pcall(setenv, caller, env) end
        task.spawn(caller)
        if not box.done and not nowait then
            local t0 = clock_()
            while not box.done and clock_() - t0 < 3 do task.wait() end
        end
        if not box.done or not box.res[1] then return nil end
        return table.unpack(box.res, 2, box.res.n)
    end
    function Core.holder_value(h)
        if type(h) ~= "table" then return nil end
        local k, inner = rawget(h, 1), rawget(h, 2)
        if k == nil or k ~= k or type(inner) ~= "table" then return nil end
        return rawget(inner, k)
    end
    function Core.key_for(token, uid, nowait)
        local k = Core.game_call(nowait, token, uid, "TIME")
        if type(k) ~= "string" or #k == 0 then return nil end
        local len, key = #tostring(math.floor(Workspace:GetServerTimeNow() * 100)), {}
        for i = 1, len do key[i] = string.byte(k, (i - 1) % #k + 1) end
        return key, len
    end
    function Core.find_sender()
        local getups = Util.rGetUps()
        if type(getups) ~= "function" then return nil, "getupvalues not available", 0 end
        local pry = Util.findPry()
        if not pry then return nil, "PRY not found", 0 end
        local ok, entry = pcall(require, pry)
        if not ok or type(entry) ~= "function" then return nil, "require(PRY) gave " .. typeof(entry), 0 end
        local function isNet(v) return type(v) == "table" and type(rawget(v, "RemoteEvent")) == "function" end
        local function isHolder(v)
            if isNet(v) then return false end
            local val = Core.holder_value(v)
            return val ~= nil and type(val) ~= "function"
        end
        local grm = getrawmetatable
        local seen, queue, found, nodes = {}, { { entry, 0 } }, nil, 0
        while #queue > 0 and not found and nodes < 400 do
            local item = table.remove(queue, 1)
            local fn, depth = item[1], item[2]
            if type(fn) == "function" and not seen[fn] then
                seen[fn] = true
                nodes = nodes + 1
                local okU, ups = pcall(getups, fn)
                if okU and type(ups) == "table" then
                    local hasRemote, token, netI, holder = false, nil, nil, nil
                    local n = 0
                    for i, v in pairs(ups) do if type(i) == "number" and i > n then n = i end end
                    for i = 1, n do
                        local v = ups[i]
                        local t = typeof(v)
                        if t == "Instance" then
                            local okR, r = pcall(function() return v.ClassName == "RemoteEvent" end)
                            if okR and r then hasRemote = true end
                        elseif t == "function" then
                            if not token then token = v end
                            if depth < 4 then queue[#queue + 1] = { v, depth + 1 } end
                        elseif t == "table" then
                            if not netI and isNet(v) then netI = i
                            elseif not holder and isHolder(v) then holder = v
                            elseif depth < 4 and not (grm and grm(v)) then
                                for j = 1, 32 do
                                    local f = rawget(v, j)
                                    if type(f) == "function" then queue[#queue + 1] = { f, depth + 1 } end
                                end
                            end
                        end
                    end
                    if hasRemote and token and netI and holder and type(ups[netI + 1]) == "string" then
                        found = { token = token, net = ups[netI], name = ups[netI + 1], first = ups[netI + 2], holder = holder }
                    end
                end
            end
        end
        if not found then return nil, "send function not found -- the layout changed", nodes end
        return found, nil, nodes
    end
    function Parry.hooklessCapture()
        local function say(t) logp("hookless capture: " .. t); DBG.ev("hookless: " .. t) end
        local found, why, nodes = Core.find_sender()
        if not found then
            say(("%s (%d functions read)"):format(why, nodes))
            return false, why
        end
        say(("send function found after reading %d function(s)"):format(nodes))
        local uid = Core.holder_value(found.holder)
        if type(uid) ~= "string" then say("uid holder is empty"); return false, "no uid" end
        local real = Core.bac()
        local hash = real or (type(found.first) == "string" and #found.first == 36 and found.first) or nil
        if not hash then say("no hash (no _G.BAC_HASH and no 36-char first argument)"); return false, "no hash" end
        local key, len = Core.key_for(found.token, uid, false)
        if not key then say("the token function gave no key"); return false, "no key" end
        local remote = Core.game_call(false, rawget(found.net, "RemoteEvent"), found.net, found.name)
        if typeof(remote) ~= "Instance" or not remote:IsA("RemoteEvent") then say("Net:RemoteEvent(name) found no remote"); return false, "no remote" end
        local cap = { remote = remote, hash = hash, uid = uid, key = key, len = len, ball2 = false,
            verified = real ~= nil and hash == real, hookless = true, holder = found.holder, token = found.token, key_uid = uid }
        if H.fire or H.nc then pcall(Core.unhook) end
        Core.cap, Core.misses, Core.pending = cap, 0, nil
        say(("ARMED with no parry: remote %s, hash %s, uid %d chars, key %d bytes"):format(remote.Name,
            cap.verified and "real (BAC_HASH)" or "from the sender", #uid, #key))
        return true
    end

    local GC = { last_msg = nil }
    function GC.clean(s) return (tostring(s):gsub("[^%w]", "")) end
    function GC.is_lua(f)
        if type(f) ~= "function" then return false end
        if type(iscclosure) == "function" then
            local ok, c = pcall(iscclosure, f)
            if ok then return not c end
        end
        local ok, src = pcall(debug.info, f, "s")
        return ok and src ~= "[C]"
    end
    function Util.fnConsts(f)
        local gc = (debug and debug.getconstants) or getconstants
        if type(gc) ~= "function" then return nil end
        local ok, cs = pcall(gc, f)
        return ok and type(cs) == "table" and cs or nil
    end
    function Util.isHandler(o)
        local cs = Util.fnConsts(o)
        if not cs then return false end
        local hasCS, hasBase, hasAC = false, false, false
        for _, c in pairs(cs) do
            if c == "CharacterSword" then hasCS = true
            elseif c == "Base Sword" then hasBase = true
            elseif c == "AnimationCollection" then hasAC = true end
        end
        return hasCS and hasBase and hasAC
    end
    -- The game binds its parry to UserInputService.InputBegan: that connection's function holds the handler (the
    -- same one a key press runs, sword/animation/ParryFuncTiming/BlockPressInput and all) as an upvalue.
    function Util.findHandlerConn()
        local getups = Util.rGetUps()
        if type(getconnections) ~= "function" or type(getups) ~= "function" then return nil end
        local ok, conns = pcall(getconnections, UserInputService.InputBegan)
        if not ok or type(conns) ~= "table" then return nil end
        for _, c in pairs(conns) do
            local okF, f = pcall(function() return c.Function end)
            if okF and type(f) == "function" and GC.is_lua(f) then
                local okU, ups = pcall(getups, f)
                if okU and type(ups) == "table" then
                    for _, v in pairs(ups) do
                        if type(v) == "function" and Util.isHandler(v) then return v end
                    end
                end
            end
        end
        return nil
    end
    function Util.callablePry()
        local pry = Util.findPry()
        if not pry then return nil end
        local ok, m = pcall(require, pry)
        if not ok then return nil end
        if type(m) == "function" then return m end
        if type(m) == "table" then
            local mt = getrawmetatable and getrawmetatable(m)
            if mt and type(rawget(mt, "__call")) == "function" then return function(...) return m(...) end end
        end
        return nil
    end
    Util.gcScan = { handler = nil, started = false, done = false }
    function Util.gcStart()
        if Util.gcScan.started then return end
        if type(getgc) ~= "function" then Util.gcScan.done = true; return end
        Util.gcScan.started = true
        task.spawn(function()
            local list
            pcall(function() list = getgc(false) end)
            if type(list) == "table" then
                for idx = 1, #list do
                    if not isLive() then break end
                    local o = list[idx]
                    if type(o) == "function" and GC.is_lua(o) then
                        local oks, src = pcall(debug.info, o, "s")
                        if oks and type(src) == "string" then
                            local c = GC.clean(src)
                            if c:find("SwordsController") and not c:find("PRY") and Util.isHandler(o) then
                                Util.gcScan.handler = o; break
                            end
                        end
                    end
                    if idx % 300 == 0 then task.wait() end
                end
            end
            list = nil
            Util.gcScan.done = true
            logp(Util.gcScan.handler and "getgc: parry handler (v186) found -- calling it directly"
                or "getgc: parry handler not found in scan")
        end)
    end

    Util.gcFailAt = -math.huge
    function GC.log(msg) if msg ~= GC.last_msg then GC.last_msg = msg; logp(msg) end end
    function Util.gcGet()
        if type(GC.dispatcher) == "function" then
            if not Core.cap then Core.cap = { gc = true } end
            return true
        end
        if clock_() - Util.gcFailAt < 1 then return false end
        local src = S.parry_source
        local mode = getgenv().GcSender or (src == "Game PRY only" and "pry") or "handler"
        local fn, kind
        if mode == "pry" then
            fn = Util.callablePry()
            if fn then kind = "pry" end
        else
            fn = (type(Util.gcScan.handler) == "function" and Util.gcScan.handler) or Util.findHandlerConn()
            if fn then Util.gcScan.handler, kind = fn, "handler"
            else
                Util.gcStart()
                if not Util.gcScan.done then return false end
                fn = Util.gcScan.handler
                if type(fn) == "function" then kind = "handler"
                elseif src ~= "Game handler only" then
                    fn = Util.callablePry()
                    if fn then kind = "pry" end
                end
            end
        end
        if type(fn) ~= "function" then
            Util.gcFailAt = clock_()
            Util.gcFails = (Util.gcFails or 0) + 1
            GC.log("game function: neither the parry handler nor PRY found (mode=" .. mode .. ")")
            if Util.gcFails >= 3 and src ~= "Hook (forge)" then
                Core.fn_failed = true
                logp("game function: not found 3 times -- using the capture hook instead")
            end
            return false
        end
        local chunk
        if getgenv().GcChunk ~= false then pcall(function() chunk = debug.info(fn, "s") end) end
        local job = { n = 0 }
        -- the game wraps its PRY call in ParryFuncTiming Begin/Finish (it reports how long the call took, and
        -- whether it stayed in one frame): do the same so the report looks like a normal press
        local tm
        pcall(function()
            local sc = ReplicatedStorage:FindFirstChild("Controllers")
            sc = sc and sc:FindFirstChild("SwordsController")
            local m = sc and sc:FindFirstChild("ParryFuncTiming")
            if m then tm = require(m) end
        end)
        -- the handler does its own Begin/Finish; only a bare PRY call needs wrapping
        if kind ~= "pry" or type(tm) ~= "table" or type(tm.Begin) ~= "function" or type(tm.Finish) ~= "function" then tm = nil end
        local disp = Util.mkBody([[
local job, fn, tm, pcall_, unpack_ = ...
return function()
    local a, b
    if tm then local ok, x, y = pcall_(tm.Begin, tm); if ok then a, b = x, y end end
    fn(unpack_(job, 1, job.n))
    if tm and a then pcall_(tm.Finish, tm, a, b) end
end]], chunk, job, fn, tm, pcall, table.unpack)
        if type(disp) ~= "function" then Util.gcFailAt = clock_(); GC.log("getgc: could not build a clean dispatcher (no loadstring?)"); return false end
        GC.fn, GC.kind, GC.job, GC.dispatcher = fn, kind, job, disp
        Core.cap = { gc = true }
        Core.misses, Core.pending = 0, nil
        GC.log("getgc: parry acquired (" .. kind .. ") -- calling the game's own parry function (no upvalues, no key, no forge)")
        return true
    end
    function Util.gcFire(spam)
        if Parry.signerReady() and isLive() then
            if not canParryNow() then return "blocked" end
            if not spam and not gateOpen() then return "blocked" end
            if not spam then gateStart() end
            return Parry.signedFire(spam)
        end
        if type(GC.dispatcher) ~= "function" then return "unarmed" end
        if not isLive() then return "blocked" end
        if not canParryNow() then return "blocked" end
        if not spam and not gateOpen() then return "blocked" end
        if not spam then gateStart() end
        Core.last_send_at, Core.sends = clock_(), (Core.sends or 0) + 1
        local job = GC.job
        if GC.kind == "handler" then
            job.n = 0
        else
            local cam = Workspace.CurrentCamera
            if not cam then return "blocked" end
            local window = parryWin()
            local points, aim = packetParts(cam)
            local name, _, mode = pickTarget(cam)
            if name and mode ~= "Cursor" then local sp = points[name]; if sp then aim = { sp.X, sp.Y } end end
            local cf, look = cam.CFrame, curveLookC(cam)
            if look then local o = cf.Position; cf = CFrame.lookAt(o, o + look) end
            local ball2 = getgenv().GcBall2
            if ball2 == nil then
                -- the game's own switch (Shared.UseBall2): the short (camera, aim ray, flag) call or the long one
                local now = clock_()
                if now - (GC.b2_at or -10) > 5 then
                    GC.b2_at = now
                    pcall(function()
                        local m = require(ReplicatedStorage.Shared.UseBall2)
                        GC.b2 = type(m) == "function" and m() == true or false
                    end)
                end
                ball2 = GC.b2
            end
            if ball2 then
                local ray = cam:ScreenPointToRay(aim[1], aim[2], 0)
                job[1], job[2], job[3], job[4], job[5] = cf, CFrame.lookAt(ray.Origin, ray.Origin + ray.Direction), false, nil, nil
                job.n = 3
            else
                job[1], job[2], job[3], job[4], job[5] = window, cf, points, aim, false
                job.n = 5
            end
        end
        local cam0, saved
        if GC.kind == "handler" then
            -- the handler reads the camera CFrame as it runs: the curve mode turns it for that instant
            local cam = Workspace.CurrentCamera
            local look = cam and curveLookC(cam)
            if look then saved = cam.CFrame; cam0 = cam; cam.CFrame = CFrame.lookAt(saved.Position, saved.Position + look) end
        end
        task.spawn(GC.dispatcher)
        if cam0 then cam0.CFrame = saved end
        if not spam then Core.pending = clock_() + (parryWin() or 0.5) + math.max(pingMs(), 1) / 1000 + 0.25 end
        return "sent"
    end

    local tokCache = { cap = nil, key = nil, text = nil, tok = nil }
    local function mkToken(cap)
        local text, c = tostring(math.floor(Workspace:GetServerTimeNow() * 100)), tokCache
        if c.cap == cap and c.key == cap.key and c.text == text then return c.tok end
        if #text ~= cap.len then return nil end
        local out = table.create(#text)
        for i = 1, #text do out[i] = string.char(bit32.bxor((string.byte(text, i) + i) % 256, cap.key[i])) end
        c.cap, c.key, c.text, c.tok = cap, cap.key, text, table.concat(out)
        return c.tok
    end
    local function send(spam)
        if not isLive() then return "blocked" end
        if Parry.signerReady() then
            if not canParryNow() then return "blocked" end
            if not spam and not gateOpen() then return "blocked" end
            if not spam then gateStart() end
            return Parry.signedFire(spam)
        end
        local cap = Core.cap
        if not cap then return "unarmed" end
        if cap.gc then return Util.gcFire(spam) end
        if not canParryNow() then return "blocked" end
        if not cap.remote.Parent then Core.cap = nil; return "unarmed" end
        local real = Core.bac()
        if real and cap.hash ~= real then
            cap.hash, cap.verified, cap.adopted, Core.misses = real, true, true, 0
            tokCache.cap = nil
            logp("capture: the game's real hash changed -- carried the capture onto it")
        end
        if not spam and not gateOpen() then return "blocked" end
        if cap.holder then
            local uid = Core.holder_value(cap.holder)
            if type(uid) == "string" and uid ~= cap.key_uid then
                local key, len = Core.key_for(cap.token, uid, true)
                if not key then return "blocked" end
                cap.uid, cap.key, cap.len, cap.key_uid = uid, key, len, uid
            end
        end
        local window, tok = parryWin(), mkToken(cap)
        if not tok then Core.cap = nil; return "unarmed" end
        local cam = Workspace.CurrentCamera
        local points, aim = packetParts(cam)
        local name, _, mode = pickTarget(cam)
        if name and mode ~= "Cursor" then
            local screen = points[name]
            if screen then aim = { screen.X, screen.Y } end
        end
        local cf, look = cam.CFrame, curveLookC(cam)
        if look then local o = cf.Position; cf = CFrame.lookAt(o, o + look) end
        if not spam then gateStart() end
        Core.last_send_at, Core.sends = clock_(), (Core.sends or 0) + 1
        local r = cap.remote
        if cap.ball2 then
            local ray = cam:ScreenPointToRay(aim[1], aim[2], 0)
            r:FireServer(cap.hash, cap.uid, tok, cf, CFrame.lookAt(ray.Origin, ray.Origin + ray.Direction), false)
        else
            r:FireServer(cap.hash, cap.uid, tok, window, cf, points, aim, false)
        end
        if not spam then Core.pending = clock_() + window + math.max(pingMs(), 1) / 1000 + 0.25; cap.sent = (cap.sent or 0) + 1
        else Core.last_spam_at = Core.last_send_at end
        return "sent"
    end

    Util.ABILITY_PARRY = { "Raging Deflection", "Rapture", "Calming Deflection", "Aerodynamic Slash", "Fracture", "Death Slash" }
    Util.ABILITY_PROTECT = { "Raging Deflection", "Rapture", "Calming Deflection" }
    function Util.abReady()
        local ok, ready = pcall(function() return LocalPlayer.PlayerGui.Hotbar.Ability.UIGradient.Offset.Y == 0.5 end)
        return ok and ready
    end
    function Util.hasAbility(list)
        local abilities = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("Abilities")
        if not abilities then return false end
        for _, name in ipairs(list) do
            local ability = abilities:FindFirstChild(name)
            if ability then
                local ok, enabled = pcall(function() return ability.Enabled end)
                if ok and enabled then return true end
            end
        end
        return false
    end
    function Util.abPress()
        local ok = pcall(function() Remotes.AbilityButtonPress:Fire() end)
        return ok
    end
    Parry.abilityPress = Util.abPress
    function Util.tryAbility()
        if not (S.auto_ability or S.cooldown_protection) or not Remotes or not Util.abReady() then return false end
        if S.auto_ability and Util.hasAbility(Util.ABILITY_PARRY) then
            if not Util.abPress() then return false end
            task.delay(2.432, function()
                local ds = Remotes and Remotes:FindFirstChild("DeathSlashShootActivation")
                if ds then pcall(function() ds:FireServer(true) end) end
            end)
            return true
        end
        if S.cooldown_protection and Util.hasAbility(Util.ABILITY_PROTECT) then return Util.abPress() end
        return false
    end

    local tracked, ballConns = setmetatable({}, { __mode = 'k' }), {}
    local function ballVel(ball)
        local z = ball:FindFirstChild('zoomies')
        return z and z.VectorVelocity or ball.AssemblyLinearVelocity
    end
    local function contactGap(ball)
        local ok, size = pcall(function() return ball.Size end)
        if not ok or not size then return 3 end
        return math.max(size.X, size.Y, size.Z) * 0.5 + 1.5
    end
    -- How far from you the ball is when it counts as reaching you. Recordings show slow balls killing at 8-9
    -- studs (and parries landing when pressed 9-17 studs out), well outside the ball's own size + 1.5: for slow
    -- balls it's at least 8 studs, raised by deaths to slow balls (AP.noteDeath).
    Core.gap_floor = 8
    function Core.ap_gap(ball, speed)
        local base = contactGap(ball) + 1.5
        local slow = math.max(base, Core.gap_floor)
        speed = speed or (ball and ballVel(ball).Magnitude) or 0
        -- the measured hit distance matters for slow balls (4 studs is 0.13s at 30 speed); at 300+ a few studs are
        -- a few ms and the timing correction covers them, so it fades back to the ball's own size by then
        local k = math.clamp((speed - 100) / 200, 0, 1)
        return slow + (base - slow) * k
    end
    local Pred, AP = { prior = {}, buf = 0.08, buf_n = 0, hist = setmetatable({}, { __mode = 'k' }) }, {}
    local Rec = { on = false }
    function Pred.priorK(speed)
        local p = Pred.prior
        if #p < 4 then return 6, 2.5, math.max(16, speed * 0.05) end
        local ks, rs = {}, {}
        for i, e in ipairs(p) do ks[i], rs[i] = e.k, e.k / e.sp end
        table.sort(ks)
        table.sort(rs)
        local n = #ks
        local i50, i15, i90 = math.ceil(n * 0.5), math.max(math.floor(n * 0.15), 1), math.min(math.ceil(n * 0.9), n)
        local med = math.sqrt(ks[i50] * rs[i50] * speed)
        return med, math.min(ks[i15], rs[i15] * speed), math.max(ks[i90], rs[i90] * speed) * 1.15
    end
    function Pred.addPrior(k, sp)
        if type(k) ~= "number" or k ~= k or k <= 0 or not sp or sp < 1 then return end
        local p = Pred.prior
        p[#p + 1] = { k = math.clamp(k, 0.5, 150), sp = sp }
        if #p > 32 then table.remove(p, 1) end
    end
    Pred.tick, Pred.gaps = 1 / 60, {}
    function Pred.noteZoom(ball, v, now)
        local h = Pred.hist[ball]
        if not h then h = {}; Pred.hist[ball] = h end
        local sp = v.Magnitude
        if sp < 1 then return end
        local last = h[#h]
        if last then
            local g = now - last.t
            if g > 0.004 and g < 0.05 then
                local G = Pred.gaps
                G[#G + 1] = g
                if #G > 40 then table.remove(G, 1) end
                if #G >= 8 and #G % 4 == 0 then
                    local o = table.clone(G)
                    table.sort(o)
                    Pred.tick = math.clamp(o[math.ceil(#o * 0.5)], 1 / 120, 1 / 20)
                end
            end
        end
        h[#h + 1] = { t = now, d = v / sp }
        if #h > 40 then table.remove(h, 1) end
        Pred.zat[ball] = now
    end
    Pred.zat = setmetatable({}, { __mode = 'k' })
    function Pred.measureBuf(ball, now)
        local h = Pred.hist[ball]
        if not h or #h < 6 then return end
        local st = Pred.rp[ball]
        local p = ball.Position
        if not st then Pred.rp[ball] = { p = p, t = now }; return end
        local dt = now - st.t
        if dt < 0.012 then return end
        local mv = p - st.p
        st.p, st.t = p, now
        local m = mv.Magnitude
        if m < 0.05 or dt > 0.1 then return end
        local rd = mv / m
        local first, last = h[1], h[#h]
        if math.acos(math.clamp(first.d:Dot(last.d), -1, 1)) < 0.25 or now - last.t > 0.3 then return end
        local best, bestT = math.huge, nil
        for i = 2, #h do
            local a, b = h[i - 1], h[i]
            for f = 0, 1, 0.25 do
                local d = a.d:Lerp(b.d, f)
                local e = 1 - rd:Dot(d.Unit)
                if e < best then best, bestT = e, a.t + (b.t - a.t) * f end
            end
        end
        if not bestT or best > 0.002 then return end
        local lag = now - dt * 0.5 - bestT
        if lag < 0 or lag > 0.35 then return end
        Pred.buf_n = Pred.buf_n + 1
        local L = Pred.lags
        L[#L + 1] = lag
        if #L > 41 then table.remove(L, 1) end
        if #L >= 5 then
            local o = table.clone(L)
            table.sort(o)
            Pred.buf = o[math.ceil(#o * 0.5)]
        end
    end
    Pred.lags = {}
    Pred.rp = setmetatable({}, { __mode = 'k' })
    function Pred.statePos(ball, v)
        local F, now = Core.feed, clock_()
        local fp, ft = F.pos[ball], F.at[ball]
        if fp and ft and now - ft < 0.1 then return fp + v * (now - ft), true end
        local r = ball.Position
        local ok, rv = pcall(function() return ball.AssemblyLinearVelocity end)
        if not ok or typeof(rv) ~= "Vector3" or rv.Magnitude < 1 then rv = v end
        local b = math.clamp(Pred.buf, 0, 0.3)
        return r + (rv + v) * (0.5 * b), false
    end
    function Pred.sample(ball, st, now)
        local v = ballVel(ball)
        local sp = v.Magnitude
        if sp < 1 then return end
        local T = st.trk
        if not T or T.pass ~= st.pass_n then
            if T and T.sp0 then AP.noteGrowth(sp / T.sp0) end
            if T and T.fit and T.fit.m == 1 and (T.fit.n or 0) >= 4 then Pred.addPrior(T.fit.a, T.fit.sp) end
            T = { pass = st.pass_n, t0 = now, s = {}, sp0 = sp }
            st.trk = T
        end
        local d = v / sp
        local s = T.s
        local last = s[#s]
        if last and last.d:Dot(d) > 0.9999999 and math.abs(last.sp - sp) < 0.01 then return end
        local tp = Pred.targetPos(st)
        if not tp then return end
        local p = Pred.statePos(ball, v)
        local to = tp - p
        local dist = to.Magnitude
        if dist < 0.5 then return end
        local th = math.acos(math.clamp(d:Dot(to / dist), -1, 1))
        if last then
            local turn = math.acos(math.clamp(last.d:Dot(d), -1, 1))
            local jump = last.sp > 1 and math.abs(sp - last.sp) > last.sp * 0.35
            if jump or (turn > 0.6 and now - last.t < 0.06 and (last.th - th) < turn * 0.6) then
                T.s, T.snap, T.fit = {}, now, nil
                s = T.s
                if DBG.on then
                    DBG.ev(jump and ("sudden speed %.0f -> %.0f: curve tracking restarted"):format(last.sp, sp)
                        or ("sudden turn %.0f deg: curve tracking restarted"):format(math.deg(turn)))
                end
            elseif th > last.th + 0.02 and turn > 0.01 then
                T.away_at = now
            end
        end
        s[#s + 1] = { t = now, d = d, th = th, sp = sp }
        if #s > 16 then table.remove(s, 1) end
        if Rec.on then Rec.sample(ball, st, now, sp, th, dist) end
        T.fit, T.ver = nil, (T.ver or 0) + 1
        local g = Pred.seg(s[#s - 1], s[#s], T.t0)
        if g and not st.hold then Pred.addSeg(g) end
    end
    function Pred.lerpA(phi, th)
        if th < 0.02 then return nil end
        local tp = math.tan(math.min(phi, 1.3))
        local den = math.sin(th) + tp * (1 - math.cos(th))
        if den < 1e-3 then return nil end
        return tp / den
    end
    function Pred.seg(a, b, t0)
        if not a or not b or a.th < 0.03 or b.th > a.th + 0.01 then return nil end
        if b.t - a.t > Pred.tick * 4.5 then return nil end
        local phi = math.acos(math.clamp(a.d:Dot(b.d), -1, 1))
        if phi > 1.2 then return nil end
        return { phi = phi, th = a.th, a = Pred.lerpA(phi, a.th), v = (a.sp + b.sp) * 0.5, tau = (a.t + b.t) * 0.5 - t0 }
    end
    function Pred.phiLerp(a, th)
        a = math.clamp(a, 0, 1)
        return math.atan2(a * math.sin(th), 1 - a * (1 - math.cos(th)))
    end
    function Pred.fitSegs(L, pows)
        local n = #L
        if n < 1 then return nil end
        local pm = 0
        for _, g in ipairs(L) do pm = pm + g.phi end
        pm = pm / n
        local all = {}
        for _, al in ipairs(pows) do
            local s11, s12, s22, t1, t2, szz, szp = 0, 0, 0, 0, 0, 0, 0
            for _, g in ipairs(L) do
                local z = (g.v / 150) ^ al
                if g.a then
                    local q = math.sin(math.min(g.th, 1.57)) ^ 2 + 0.05
                    local x2 = z * g.tau
                    s11, s12, s22 = s11 + q * z * z, s12 + q * z * x2, s22 + q * x2 * x2
                    t1, t2 = t1 + q * z * g.a, t2 + q * x2 * g.a
                end
                if g.th > g.phi * 1.5 then szz, szp = szz + z * z, szp + z * g.phi end
            end
            local c0 = t1 / math.max(s11, 1e-12)
            local det = s11 * s22 - s12 * s12
            local ca, cb
            if n >= 6 and math.abs(det) > 1e-14 then ca, cb = (t1 * s22 - t2 * s12) / det, (s11 * t2 - s12 * t1) / det end
            local om = szp / math.max(szz, 1e-12)
            local r0, rr, rt = 0, 0, 0
            for _, g in ipairs(L) do
                local z = (g.v / 150) ^ al
                r0 = r0 + (g.phi - Pred.phiLerp(c0 * z, g.th)) ^ 2
                if ca then rr = rr + (g.phi - Pred.phiLerp((ca + cb * g.tau) * z, g.th)) ^ 2 end
                rt = rt + (g.phi - math.min(om * z, g.th)) ^ 2
            end
            if c0 > 0 then all[#all + 1] = { m = 4, a = c0, b = 0, al = al, r = math.sqrt(r0 / n) } end
            if ca and cb > 0 and ca > -0.02 then all[#all + 1] = { m = 4, a = ca, b = cb, al = al, r = math.sqrt(rr / n) * 1.03 } end
            if om > 0 then all[#all + 1] = { m = 2, a = om, b = 0, al = al, r = math.sqrt(rt / n) * 1.01 } end
        end
        local best
        for _, c in ipairs(all) do if not best or c.r < best.r then best = c end end
        if not best then return nil end
        best.u = math.clamp(best.r / math.max(pm, 1e-3), 0.03, 0.8)
        best.n, best.all = n, all
        return best
    end
    Pred.G = { segs = {}, dirty = 0, fit = nil, at = -1 }
    function Pred.addSeg(g)
        local G = Pred.G
        local L = G.segs
        L[#L + 1] = g
        if #L > 400 then table.remove(L, 1) end
        G.dirty = G.dirty + 1
    end
    function Pred.globalFit(now)
        local G = Pred.G
        if G.fit ~= nil and (G.dirty < 30 or now - G.at < 1) then return G.fit or nil end
        G.at, G.dirty = now, 0
        if #G.segs < 40 then G.fit = false; return nil end
        local best = Pred.fitSegs(G.segs, { 0, 0.5, 1 })
        G.fit = best or false
        if best and DBG.on then
            DBG.ev(("server steering learned: %s %.3f%s, speed power %.1f, error %.0f%% (%d samples)"):format(
                best.m == 2 and "turn/tick" or "blend/tick", best.a, best.b > 0 and (" +%.3f/s"):format(best.b) or "", best.al, best.u * 100, best.n))
        end
        return best
    end
    function Pred.targetPos(st)
        local tg = st.target
        if tg == me then local r = getRoot(); return r and r.Position end
        local r = charRoot(tg)
        return r and r.Position
    end
    -- This ball's own curve, measured as turn rate per second (the session-wide law is Pred.globalFit).
    function Pred.fit(T)
        if T.fit ~= nil then return T.fit or nil end
        local s, segs = T.s, {}
        local n, j = #s, 1
        local tk = Pred.tick
        for i = 2, n do
            while j < i - 1 and s[i].t - s[j + 1].t >= 0.05 do j = j + 1 end
            local a, b = s[j], s[i]
            local span = math.max(math.floor((b.t - a.t) / tk + 0.5), 1) * tk
            if a.th > 0.03 then
                local turn = math.acos(math.clamp(a.d:Dot(b.d), -1, 1))
                local th = (a.th + b.th) * 0.5
                segs[#segs + 1] = { w = turn / span, s = math.max(math.sin(th), 0.02), tau = (a.t + b.t) * 0.5 - T.t0 }
            end
        end
        local m = #segs
        if m < 1 then T.fit = false; return nil end
        local sws, sss, sw, sw2 = 0, 0, 0, 0
        for _, g in ipairs(segs) do sws, sss, sw, sw2 = sws + g.w * g.s, sss + g.s * g.s, sw + g.w, sw2 + g.w * g.w end
        local k1 = sws / math.max(sss, 1e-6)
        local wb = sw / m
        local r1, r2 = 0, 0
        for _, g in ipairs(segs) do
            r1 = r1 + (g.w - k1 * g.s) ^ 2
            r2 = r2 + (g.w - wb) ^ 2
        end
        r1, r2 = math.sqrt(r1 / m), math.sqrt(r2 / m)
        local all = { { m = 1, a = k1, b = 0, r = r1 }, { m = 5, a = wb, b = 0, r = r2 } }
        local best = all[1]
        if r2 < r1 * 0.9 then best = all[2] end
        if m >= 5 then
            local a11, a12, a22, b1, b2 = 0, 0, 0, 0, 0
            for _, g in ipairs(segs) do
                local x1, x2 = g.s, g.s * g.tau
                a11, a12, a22 = a11 + x1 * x1, a12 + x1 * x2, a22 + x2 * x2
                b1, b2 = b1 + x1 * g.w, b2 + x2 * g.w
            end
            local det = a11 * a22 - a12 * a12
            if math.abs(det) > 1e-9 then
                local ka, kb = (b1 * a22 - b2 * a12) / det, (a11 * b2 - a12 * b1) / det
                if kb > 0 and ka > -2 then
                    local r3 = 0
                    for _, g in ipairs(segs) do r3 = r3 + (g.w - g.s * (ka + kb * g.tau)) ^ 2 end
                    r3 = math.sqrt(r3 / m)
                    all[3] = { m = 3, a = ka, b = kb, r = r3 }
                    if r3 < best.r * 0.8 then best = all[3] end
                end
            end
        end
        local scale = math.max(wb, 0.3)
        best.u = math.clamp(best.r / scale, 0.04, 0.45) + 0.35 / m
        best.n, best.sp = m, s[n].sp
        best.alt = {}
        for _, c in ipairs(all) do
            if c ~= best and c.a > 0 and c.r <= math.max(best.r * 2.5, scale * 0.25) then best.alt[#best.alt + 1] = c end
        end
        T.fit = best
        return best
    end
    function Pred.run(pos, dir, speed, accel, tp, tv, gap, horizon, mdl, a, b, tau0, cap, minH)
        if speed < 1 then return nil end
        local t, best, bestT, prev, start = 0, math.huge, nil, math.huge, nil
        local dt = (mdl == 4 or mdl == 2) and Pred.tick or math.clamp(6 / speed, 1 / 240, 1 / 60)
        local sin, cos, acos = math.sin, math.cos, math.acos
        while t < horizon do
            local tg = tv and (tp + tv * t) or tp
            local to = tg - pos
            local dist = to.Magnitude
            if dist <= gap then return t, gap end
            if cap then
                start = start or dist
                if dist < best then best, bestT = dist, t end
                if dist > prev and best <= gap + cap and bestT > 0 and start - best > math.min(cap, start * 0.3) then return bestT end
                prev = dist
            end
            local want = to / dist
            local c = math.clamp(dir:Dot(want), -1, 1)
            local move = speed * dt
            local th = acos(c)
            if th > 1e-4 then
                local r
                if mdl == 4 then r = Pred.phiLerp(a + b * (tau0 + t), th)
                elseif mdl == 2 then r = math.min(math.max(a, 0), th)
                elseif mdl == 5 then r = math.min(math.max(a, 0) * dt, th)
                else r = math.min(math.max((a + b * (tau0 + t)) * math.max(sin(th), 0.02), 0) * dt, th) end
                local perp = want - dir * c
                local pm = perp.Magnitude
                if pm < 1e-6 then
                    perp = dir:Cross(Vector3.yAxis)
                    if perp.Magnitude < 1e-6 then perp = dir:Cross(Vector3.xAxis) end
                    pm = perp.Magnitude
                end
                dir = dir * cos(r) + (perp / pm) * sin(r)
            end
            -- the server turns the ball, then moves it a step: it's a hit only if that step's segment
            -- really enters the hit sphere (a ball sliding past just outside it loops back instead)
            local proj = dir:Dot(to)
            if proj > 0 then
                local off2 = dist * dist - proj * proj
                if off2 <= gap * gap then
                    local tin = proj - math.sqrt(gap * gap - off2)
                    if tin <= move then return t + math.max(tin, 0) / speed, gap - math.sqrt(math.max(off2, 0)) end
                end
            end
            speed = speed + accel * dt
            pos = pos + dir * move
            if minH and pos.Y < minH then pos = Vector3.new(pos.X, minH, pos.Z) end
            t = t + dt
        end
        return nil
    end
    function Pred.arrival(ball, st, now, horizon)
        local v = ballVel(ball)
        local speed = v.Magnitude
        if speed < 1 then return nil end
        local tp = Pred.targetPos(st)
        if not tp then return nil end
        local p, fed = Pred.statePos(ball, v)
        local gap = Core.ap_gap(ball)
        local dir = v / speed
        local tv
        if st.target == me then
            local r = getRoot()
            local mv = r and r.AssemblyLinearVelocity
            if mv then
                mv = Vector3.new(mv.X, 0, mv.Z)
                if mv.Magnitude > 1 then tv = mv; tp = tp - mv * AP.rtt() end
            end
        end
        local to = tp - p
        local dist = to.Magnitude
        local straight = math.max(dist - gap, 0) / speed
        local heading = dist > 1e-3 and dir:Dot(to / dist) or 1
        local res = { dist = dist, speed = speed, heading = heading, straight = straight, fed = fed }
        if dist - gap <= 0.5 then res.lo, res.mid, res.hi = 0, 0, 0; return res end
        local T = st.trk
        local f = T and T.pass == st.pass_n and Pred.fit(T)
        local tau0 = T and (now - T.t0) or 0
        local accel = 0
        if T and #T.s >= 2 then
            local a, b = T.s[1], T.s[#T.s]
            if b.t - a.t > 0.08 then accel = math.max((b.sp - a.sp) / (b.t - a.t), 0) end
        end
        if heading >= 0.9995 then
            local e = straight
            res.lo, res.mid, res.hi = e * 0.97, e, e * 1.03 + 0.004
            if tv then
                local vu = math.min(tv.Magnitude, 16) * 0.5
                res.lo, res.hi = res.lo * speed / (speed + vu), res.hi * speed / math.max(speed - vu, speed * 0.5)
            end
            res.k, res.straight_in = f and f.a, true
            return res
        end
        local mdl, a, b, u, alo, ahi
        local gf = Pred.globalFit(now)
        if gf and gf.u < 0.6 then
            local z = (speed / 150) ^ gf.al
            mdl, a, b, u = gf.m, gf.a * z, gf.b * z, math.clamp(gf.u, 0.06, 0.5)
            res.alts = (f and (f.n or 0) >= 4) and { { m = f.m, a = f.a, b = f.b } } or {}
            res.global = true
        elseif f then
            mdl, a, b, u = f.m, f.a, f.b, f.u
        end
        if mdl then
            alo, ahi = a * (1 - u), a * (1 + u)
            if mdl == 4 then ahi = math.min(ahi, 1) end
            res.k, res.model, res.u = a, mdl, u
        else
            local km, klo, khi = Pred.priorK(speed)
            mdl, a, b, alo, ahi = 1, km, 0, klo, khi
            res.k, res.model, res.u = km, 0, 1
        end
        if T and T.away_at and now - T.away_at < 0.12 then alo = math.min(alo, a * 0.5) end
        local hz = horizon or 3
        local minH = ball:GetAttribute("minHeight")
        if type(minH) ~= "number" then minH = nil end
        local lo = Pred.run(p, dir, speed, accel * 1.5 + speed * 0.05, tp, tv, gap, hz, mdl, ahi, b * (ahi / math.max(a, 1e-3)), tau0,
            math.min(3 + speed * 0.02, 8), minH)
        local alts = res.alts or (f and f.alt)
        local alo_t, ahi_t = math.huge, 0
        if alts then
            for _, c in ipairs(alts) do
                local e = Pred.run(p, dir, speed, accel, tp, tv, gap, hz + 1, c.m, c.a, c.b, tau0, 1, minH)
                if e then alo_t, ahi_t = math.min(alo_t, e), math.max(ahi_t, e) else ahi_t = math.huge end
            end
        end
        res.lo = math.max(math.min(lo or math.huge, alo_t), straight * 0.97)
        if res.lo > hz then res.mid, res.hi = math.huge, math.huge; return res end
        local mid = Pred.run(p, dir, speed, accel, tp, tv, gap, hz + 1, mdl, a, b, tau0, 2, minH)
        local hi = Pred.run(p, dir, speed, 0, tp, tv, gap, hz + 1.5, mdl, alo, b * (alo / math.max(a, 1e-3)), tau0, nil, minH)
        res.mid = math.max(mid or (ahi_t > 0 and math.min(ahi_t, hz + 1)) or hz + 1, res.lo)
        res.hi = math.max(hi or math.huge, ahi_t, res.mid)
        if heading >= 0.985 and res.hi < math.huge then
            res.hi = math.min(res.hi, math.max(res.mid * 1.08 + 0.02, straight * 1.15 + 0.02))
        end
        if tv then
            local vu = math.min(tv.Magnitude, 16) * 0.5
            res.lo = res.lo * speed / (speed + vu)
            if res.hi < math.huge then res.hi = res.hi * speed / math.max(speed - vu, speed * 0.5) end
        end
        res.fresh = T and #T.s or 0
        return res
    end

    local liveCache = { at = -1, list = {} }
    local function liveBalls()
        local now = clock_()
        if now - liveCache.at < 1 / 240 then return liveCache.list end
        local list = {}
        for _, name in ipairs({ "Balls", "TrainingBalls" }) do
            local folder = Workspace:FindFirstChild(name)
            if folder then
                for _, ball in ipairs(folder:GetChildren()) do
                    if ball:GetAttribute('realBall') then list[#list + 1] = ball end
                end
            end
        end
        liveCache.list, liveCache.at = list, now
        return list
    end
    function Parry.ballOnMe()
        for _, b in ipairs(liveBalls()) do if b:GetAttribute('target') == me then return true end end
        return false
    end
    function Parry.mainBall()
        local balls = liveBalls()
        for _, b in ipairs(balls) do if b:GetAttribute('target') == me then return b end end
        return balls[1]
    end
    Parry.ballVelocity = ballVel

    local onRetarget, onVelocity
    function Util.openPass(st)
        st.pass_open, st.parried, st.landed, st.parry_until = true, false, false, 0
        st.dbg_seen, st.pc = nil, nil
        if st.preparried then
            st.parried, st.parry_until, st.preparried = true, st.preparry_until, false
        end
        if S.random_accuracy then Util.rollAcc() end
    end
    function Util.hookZoomies(ball, st, z)
        if st.zinst == z then return end
        st.zinst = z
        ballConns[#ballConns + 1] = z:GetPropertyChangedSignal('VectorVelocity'):Connect(function()
            if not active or not isLive() then return end
            local now = clock_()
            Pred.noteZoom(ball, z.VectorVelocity, now)
            if st.aim then AP.readAim(ball, st, now) end
            Pred.sample(ball, st, now)
            if st.target == me then onVelocity(ball, st) end
        end)
    end
    local function ballState(ball)
        local st = tracked[ball]
        if st then return st end
        st = { target = ball:GetAttribute('target'), swaps = {}, pass_open = false, parried = false,
            landed = false, parry_until = 0, preparried = false, preparry_until = 0, pass_n = 1 }
        tracked[ball] = st
        if st.target == me then Util.openPass(st) end
        ballConns[#ballConns + 1] = ball:GetAttributeChangedSignal('target'):Connect(function()
            if not active or not isLive() then return end
            local new, now, swaps = ball:GetAttribute('target'), clock_(), st.swaps
            swaps[#swaps + 1] = { t = now, from = st.target, to = new }
            if #swaps > 16 then table.remove(swaps, 1) end
            local wasMe = st.target == me
            if DBG.on then
                local r = getRoot()
                local d = r and (ball.Position - r.Position).Magnitude or 0
                DBG.ev(("retarget %s -> %s  (%.0f studs, spd %.0f)%s"):format(tostring(st.target), tostring(new), d,
                    ballVel(ball).Magnitude, new == me and "  << ON YOU" or (wasMe and "  (left you)" or "")))
            end
            if new == me and type(st.target) == 'string' and st.target ~= '' and st.target_at then
                local their, root = charRoot(st.target), getRoot()
                local spd = ballVel(ball).Magnitude
                if their and root and spd > 1 then
                    local r = math.clamp(now - st.target_at - (their.Position - root.Position).Magnitude / spd, 0, 0.3)
                    st.react = st.react and (st.react * 0.5 + r * 0.5) or r
                end
            end
            local from = st.target
            st.target_at, st.target, st.pass_n, st.pc = now, new, (st.pass_n or 1) + 1, nil
            if type(from) == 'string' and from ~= '' and type(new) == 'string' and new ~= '' and from ~= new then
                st.aim = { from = from, to = new, t = now, z = Pred.zat[ball] or -1 }
                AP.readAim(ball, st, now)
            else
                st.aim = nil
            end
            if type(new) == 'string' and new ~= '' and new ~= me then
                st.pass_open, st.parried, st.landed = false, false, false
                if wasMe then G.until_t = 0 end
            end
            if new == me and not st.pass_open then Util.openPass(st) end
            onRetarget(ball, st, new, now)
        end)
        local z = ball:FindFirstChild('zoomies')
        if z then Util.hookZoomies(ball, st, z) end
        ballConns[#ballConns + 1] = ball.ChildAdded:Connect(function(c)
            if c.Name == 'zoomies' then Util.hookZoomies(ball, st, c) end
        end)
        st.hold = Det.abilityHold(ball)
        if st.hold then AP.held(ball, st, clock_()) end
        ballConns[#ballConns + 1] = ball.AttributeChanged:Connect(function(name)
            if not active or not isLive() or type(name) ~= "string" or not Det.isHoldName(name) then return end
            local was = st.hold
            st.hold = Det.abilityHold(ball)
            if was and not st.hold then AP.released(ball, st, was)
            elseif st.hold and not was then AP.held(ball, st, clock_()) end
        end)
        return st
    end

    local AutoSpam = { active_until = 0, ball = nil, partner = nil, reason = nil, was_active = false,
        peak = 0, cool_ball = nil, cool_until = 0 }
    local parryAll = {}
    function Core.ball_now(ball)
        local F, now = Core.feed, clock_()
        local fp, ft = F.pos[ball], F.at[ball]
        if fp and ft and F.ahead and now - ft < 0.12 then
            return fp + ballVel(ball) * (now - ft), math.clamp(F.ahead, 0, Core.interp - 0.02)
        end
        return ball.Position, 0
    end
    -- how far apart two players can be and still be in a clash. For a fast ball (300+) it grows with the speed:
    -- while a flight between you is shorter than your reach (+60ms), it's a clash however far apart (a 1000-speed
    -- ball crosses 90 studs in 0.09s). Slow balls keep the old 18-50 range: spamming a slow ball from far away
    -- spends the parry before it gets there.
    function Util.clashRange(speed)
        local base = math.clamp(18 + speed * 0.08, 18, 50)
        if speed >= 300 then base = math.max(base, math.min(speed * (reachT() + 0.06) * 1.5, 400)) end
        return base + (SP.range_bonus or 0)
    end
    function Util.ballOwners(st)
        local owners = {}
        for i = #st.swaps, 1, -1 do
            local s = st.swaps[i]
            if type(s.to) == 'string' and s.to ~= '' then
                local last = owners[#owners]
                if last and last.name == s.to then last.t = s.t else owners[#owners + 1] = { name = s.to, t = s.t } end
            end
            if #owners >= 6 then break end
        end
        if #owners == 0 and type(st.target) == 'string' and st.target ~= '' then owners[1] = { name = st.target, t = 0 } end
        return owners
    end
    function Util.quickHandoffs(owners, partner, tempo)
        local n = 0
        for i = 1, #owners - 1 do
            local cur, prev = owners[i], owners[i + 1]
            local alt = (cur.name == me and prev.name == partner) or (cur.name == partner and prev.name == me)
            if not alt or cur.t - prev.t > tempo then break end
            n = n + 1
        end
        return n
    end
    function Util.tradingFast(now, partner)
        local mine, theirs, unknown = 0, 0, 0
        for i = #parryAll, 1, -1 do
            local e = parryAll[i]
            if now - e.t > 0.7 then break end
            if e.who == nil then unknown = unknown + 1
            elseif e.who == me then mine = mine + 1
            elseif e.who == partner then theirs = theirs + 1 end
        end
        return mine >= 1 and (theirs + unknown) >= 1
    end
    local function clashOn(ball, root, now, held)
        local st = ballState(ball)
        local target = st.target
        if type(target) ~= 'string' or target == '' then return nil end
        local owners = Util.ballOwners(st)
        local partner = (target == me) and (owners[2] and owners[2].name) or target
        if not partner or partner == me then return nil end
        if held and AutoSpam.partner and partner ~= AutoSpam.partner then return nil end
        if target ~= me and not held and not (owners[2] and owners[2].name == me) then return nil end
        local their = charRoot(partner)
        if not their then return nil end
        local speed = math.max(ballVel(ball).Magnitude, 1)
        local gap = (their.Position - root.Position).Magnitude
        if gap > Util.clashRange(speed) * (held and 1.4 or 1) then return nil end
        local bnow, adj = Core.ball_now(ball)
        local react = math.max(reachT() - adj, 0.02) * math.clamp(SP.sensitivity or 1.3, 0.6, 2.5) + 0.06
        local back = gap / speed
        if target == me then
            local eta = math.max((root.Position - bnow).Magnitude - Core.ap_gap(ball), 0) / speed
            if eta <= react + frameDt then return partner, ("on you in %.2fs, faster than you react"):format(eta), true end
            if back / 1.2 <= react then return partner, ("close exchange, next return in %.2fs"):format(back / 1.2), false end
        else
            local ret = (their.Position - bnow).Magnitude / speed + math.clamp(st.react or 0.05, 0, 0.3) + back / 1.1
            if SP.predictive and ret <= react + 0.05 then return partner, ("their return lands in %.2fs"):format(ret), true end
        end
        if held then
            local o = owners[1]
            if o and now - o.t <= math.max(back * 4 + react * 2, 0.5) then return partner, "exchange on", false end
        end
        if Util.quickHandoffs(owners, partner, math.clamp(back * 2 + react * 2 + 0.15, 0.3, 0.9)) >= 2 then
            return partner, "quick hand-offs", true
        end
        if Util.tradingFast(now, partner) and back <= react * 1.5 then return partner, "trading parries", false end
        return nil
    end
    local function clashStop(ball, root, now)
        if not ball.Parent or not ball:GetAttribute('realBall') then return "ball gone" end
        local partner, target = AutoSpam.partner, ball:GetAttribute('target')
        if type(target) == 'string' and target ~= '' and target ~= me and target ~= partner then
            return "ball went to " .. target
        end
        local their = charRoot(partner)
        if not their then return "partner gone" end
        local speed = math.max(ballVel(ball).Magnitude, 1)
        AutoSpam.peak = math.max(AutoSpam.peak, speed)
        local range, gap = Util.clashRange(speed), (their.Position - root.Position).Magnitude
        if gap > range * 1.4 then return "partner out of range" end
        local bpos = Core.ball_now(ball)
        if math.min((bpos - root.Position).Magnitude, (bpos - their.Position).Magnitude) > range * 1.5 + 10 then
            return "ball left the exchange"
        end
        if speed < 60 and speed < AutoSpam.peak * 0.35 then
            -- a dip right after a hit isn't the end: it has to stay slow for a moment
            AutoSpam.slow_since = AutoSpam.slow_since or now
            if now - AutoSpam.slow_since > 0.2 then return "ball slowed down" end
        else
            AutoSpam.slow_since = nil
        end
        local st = tracked[ball]
        if st then
            local o = Util.ballOwners(st)[1]
            if o and o.name == partner and o.t > 0 then
                local limit = math.max(math.clamp(gap / speed * 2 + reachT() * 2 + 0.15, 0.3, 0.9) * 2, 0.6)
                if now - o.t > limit then return "they stopped returning it" end
            end
        end
        return nil
    end
    local function canSpam(root)
        return SP.auto and root and not root:FindFirstChild('SingularityCape') and canParryNow()
            and not Util.inTrain() and not blocked()
    end
    function Util.markClash(ball, now, partner, why)
        if AutoSpam.ball ~= ball or AutoSpam.partner ~= partner then
            logp(("auto spam ON vs %s (%s)"):format(tostring(partner), why))
            if Rec.on then Rec.line(("C|%d|on|%s|%s|%.0f"):format(Rec.ms(), Rec.code(partner), why:gsub("|", "/"), ballVel(ball).Magnitude)) end
            AutoSpam.peak = 0
        end
        AutoSpam.ball, AutoSpam.partner = ball, partner
        AutoSpam.active_until = now + math.clamp(SP.hold or 0.15, 0, 0.5) + 0.02
        AutoSpam.reason = ("vs %s (%s)"):format(partner, why)
    end
    function Util.endClash(why, cool)
        AutoSpam.slow_since = nil
        if AutoSpam.ball then
            logp("auto spam OFF: " .. tostring(why))
            if Rec.on then Rec.line(("C|%d|off|%s|%s"):format(Rec.ms(), Rec.code(AutoSpam.partner), tostring(why):gsub("|", "/"))) end
            if cool then AutoSpam.cool_ball, AutoSpam.cool_until = AutoSpam.ball, clock_() + 0.25 end
        end
        AutoSpam.active_until, AutoSpam.reason, AutoSpam.ball, AutoSpam.partner = 0, nil, nil, nil
    end
    function Util.hasClash(ball, now) return AutoSpam.ball == ball and now < AutoSpam.active_until end
    local function cooling(ball, now) return ball == AutoSpam.cool_ball and now < AutoSpam.cool_until end
    local function clashCheck(ball, now)
        local root = getRoot()
        if not canSpam(root) then return false end
        local held = AutoSpam.ball == ball
        local partner, why, strong = clashOn(ball, root, now, held)
        if not partner or (not held and cooling(ball, now) and not strong) then return false end
        Util.markClash(ball, now, partner, why)
        return true
    end
    local function spamEval(now)
        if not SP.auto then if AutoSpam.ball then Util.endClash("auto spam off") end; return end
        local root = getRoot()
        if not canSpam(root) then if AutoSpam.ball then Util.endClash("can't spam here") end; return end
        local cur = AutoSpam.ball
        if cur then
            local why = clashStop(cur, root, now)
            if why then
                Util.endClash(why, true)
            else
                local partner, reason = clashOn(cur, root, now, true)
                if partner then Util.markClash(cur, now, partner, reason); return end
                if now < AutoSpam.active_until then return end
                Util.endClash("clash over", true)
            end
        end
        for _, ball in ipairs(liveBalls()) do
            local partner, why, strong = clashOn(ball, root, now, false)
            if partner and (strong or not cooling(ball, now)) then Util.markClash(ball, now, partner, why); return end
        end
    end

    function Util.spamUseful()
        local b, root, their = AutoSpam.ball, getRoot(), charRoot(AutoSpam.partner)
        if not (b and b.Parent and root and their) then return true end
        local st = tracked[b]
        if not st then return true end
        local speed = math.max(ballVel(b).Magnitude, 1)
        if st.target == me then
            -- not before a parry sent now would still be up when it gets here (a slow ball from far away)
            local eta = math.max((root.Position - Core.ball_now(b)).Magnitude - Core.ap_gap(b), 0) / speed
            return eta <= reachT() + math.min(parryWin() or 0.5, 0.6) * 0.8
        end
        local ret = ((their.Position - Core.ball_now(b)).Magnitude + (their.Position - root.Position).Magnitude) / (speed * 1.1)
        return ret <= reachT() + math.min(parryWin() or 0.5, 0.6) + 0.05
    end
    -- Outspam / Match: how fast the other player turns the ball around (the time from it turning to them to it
    -- turning back) against how fast you do, over the last 10s of the clash. Both cover the same flight, so the
    -- ratio is how much quicker their side is. Their button presses can't be seen from here; this is what the
    -- presses buy them.
    local Opp = { name = nil, their = {}, ours = {}, mult = 1, seen = -1, at = -1, best = {}, info = nil }
    function Opp.reset(name)
        if Opp.name == name then return end
        Opp.name, Opp.their, Opp.ours, Opp.seen, Opp.at = name, {}, {}, -1, -1
        Opp.mult = (SP.adapt == "Outspam" and name and Opp.best[name]) or 1
        Opp.info = nil
    end
    local function medianOf(L)
        local o = {}
        for i, e in ipairs(L) do o[i] = e.v end
        table.sort(o)
        return o[math.ceil(#o * 0.5)]
    end
    function Opp.update(ball, now)
        local P = AutoSpam.partner
        if SP.adapt == "Off" or not P then return end
        Opp.reset(P)
        local st, root, their = tracked[ball], getRoot(), charRoot(P)
        if not (st and root and their) then return end
        local sw, newest = st.swaps, Opp.seen
        for i = 2, #sw do
            local a, b = sw[i - 1], sw[i]
            if b.t > Opp.seen and a.to == b.from then
                local turn = b.t - a.t
                if turn > 0 and turn < 1.5 then
                    local e = { t = b.t, v = math.max(turn, 0.005) }
                    if a.to == P and b.to == me then Opp.their[#Opp.their + 1] = e
                    elseif a.to == me and b.to == P then Opp.ours[#Opp.ours + 1] = e end
                end
                newest = math.max(newest, b.t)
            end
        end
        Opp.seen = newest
        for _, L in ipairs({ Opp.their, Opp.ours }) do
            while L[1] and now - L[1].t > 10 do table.remove(L, 1) end
        end
        if now - Opp.at < 0.5 or #Opp.their < 3 or #Opp.ours < 3 then return end
        Opp.at = now
        local t, o = medianOf(Opp.their), medianOf(Opp.ours)
        local ratio = o / math.max(t, 0.002)
        if SP.adapt == "Outspam" then
            -- only up: step toward a rate that returns it faster than they do, at most x1.5 per half second
            local want = math.clamp(ratio * 1.15, 1, 6)
            Opp.mult = math.max(Opp.mult, math.min(want, Opp.mult * 1.5))
            Opp.best[P] = Opp.mult
        else
            Opp.mult = math.clamp(ratio, 0.25, 6)
        end
        Opp.info = ("%s turns it around in %dms, you in %dms -> your rate x%.2f"):format(P, math.floor(t * 1000), math.floor(o * 1000), Opp.mult)
    end
    Parry.Opp = Opp
    local Pump = { credit = 0, last = clock_(), on = false, frame = 0, frame_fires = 0, fired_frame = -1, waiting = false }
    local SpamMeter = { count = 0, since = clock_(), rate = 0 }
    local function curSource(now)
        if SP.manual then return "manual" end
        if SP.auto and now < AutoSpam.active_until then return "auto" end
        return nil
    end
    local function spamFocus()
        local root = getRoot()
        if not root then return false end
        local horizon = reachT() + 0.25
        for _, ball in ipairs(liveBalls()) do
            local st = ballState(ball)
            if st.target == me then return true end
            local vel = ballVel(ball)
            local speed, off = vel.Magnitude, root.Position - ball.Position
            local d = off.Magnitude
            if d <= 20 + speed * 0.05 then return true end
            if speed > 1 and d > 0.01 and (vel / speed):Dot(off / d) > 0.3 and d / speed <= horizon then return true end
        end
        return false
    end
    local function fireOne()
        if Pump.fired_frame ~= Pump.frame then Pump.fired_frame, Pump.frame_fires = Pump.frame, 0 end
        if SP.mode == "Keypress" and Pump.frame_fires >= 1 then return false end
        local ok, remote = false, false
        if SP.mode == "Keypress" then ok = pressBlockKey()
        elseif not Core.cap and capMethod() == "getgc" then
            if clock_() - Capture.last_spam_key < 0.3 then return false end
            Capture.last_spam_key = clock_()
            if Util.gcGet() then ok = send(true) == "sent"; remote = ok end
        elseif not Core.cap then
            if not Capture.auto() then return false end
            if clock_() - Capture.last_spam_key < 0.3 then return false end
            Capture.last_spam_key = clock_()
            ok = keyParry(true)
        else
            ok = send(true) == "sent"
            remote = ok
        end
        Pump.frame_fires = Pump.frame_fires + 1
        if ok then SpamMeter.count = SpamMeter.count + 1 end
        if capMethod() == "getgc" then remote = false end
        Pump.remote_sent = Pump.remote_sent or remote
        return ok
    end
    function SP.base_rate()
        if SP.timing == "Every X ms" then return 1000 / math.max(tonumber(SP.interval_ms) or 2, 0.5) end
        return tonumber(tostring(SP.speed_mode):match("%d+")) or 700
    end
    function SP.rate_now(now)
        local r = SP.base_rate()
        if SP.adapt ~= "Off" and AutoSpam.partner and Opp.name == AutoSpam.partner then r = r * Opp.mult end
        return r
    end
    function SP.ball_speed()
        local b = AutoSpam.ball
        if b and b.Parent then return ballVel(b).Magnitude end
        local best = 0
        for _, ball in ipairs(liveBalls()) do
            if ball:GetAttribute('target') == me then best = math.max(best, ballVel(ball).Magnitude) end
        end
        return best
    end
    function SP.high_speed() return SP.hs_fix and SP.ball_speed() >= (SP.hs_speed or 400) end
    function SP.per_frame_on() return (SP.per_frame or SP.method == "Per frame") and not SP.high_speed() end
    function SP.frame_burst()
        local n = math.clamp(math.floor(tonumber(SP.per_frame_count) or 1), 1, 20)
        if SP.adapt ~= "Off" and AutoSpam.partner and Opp.name == AutoSpam.partner then n = math.clamp(math.ceil(n * Opp.mult), 1, 60) end
        if SP.mode == "Keypress" then n = 1 end
        local sent = false
        while Pump.frame_fires < n do
            if not fireOne() then break end
            sent = true
        end
        return sent
    end
    function SP.on_ball_now()
        local root = getRoot()
        if not root then return false end
        for _, ball in ipairs(liveBalls()) do
            local st = ballState(ball)
            if st.target == me then return true end
            local bp = Core.ball_now(ball)
            if (bp - root.Position).Magnitude <= 12 then return true end
        end
        return false
    end
    function SP.method_rate(rate)
        if SP.method == "Ping adaptive" then
            rate = math.min(rate, math.max(60, 12 / math.max(pingS(), 0.02)))
        end
        if SP.high_speed() then
            rate = math.min(rate, 60 * math.clamp(math.floor(SP.hs_per_tick or 2), 1, 6))
        end
        return rate
    end
    local function spamTick(now, point)
        local elapsed = math.min(now - Pump.last, 0.25)
        Pump.last = now
        local span = now - SpamMeter.since
        if span >= 1 then
            SpamMeter.rate, SpamMeter.count, SpamMeter.since = SpamMeter.count / span, 0, now
            if Rec.on and SpamMeter.rate > 0 then
                Rec.line(("R|%d|%.0f|%.0f|%s"):format(Rec.ms(), SpamMeter.rate, SP.rate_now(now), AutoSpam.partner and Rec.code(AutoSpam.partner) or "-"))
            end
        end
        local source = curSource(now)
        if not source or not LocalPlayer.Character then Pump.on, Pump.waiting = false, false; return end
        if source == "auto" and SP.auto_rate ~= "Spam speed" and SP.adapt == "Off" then
            Pump.on, Pump.waiting = true, false
            if not Util.spamUseful() then Pump.remote_sent = false; return end
            if fireOne() and Pump.remote_sent then Anim.spamBlock() end
            Pump.remote_sent = false
            return
        end
        local focus = spamFocus()
        if source == "manual" and SP.smart and not focus then Pump.on, Pump.waiting = false, true; return end
        Pump.waiting = false
        if SP.method == "On ball" and not SP.on_ball_now() then Pump.on = false; return end
        if SP.per_frame_on() then
            if point == 1 then
                Pump.on, Pump.sent = true, nil
                if Pump.fired_frame ~= Pump.frame then Pump.fired_frame, Pump.frame_fires = Pump.frame, 0 end
                if SP.frame_burst() and Pump.remote_sent then Anim.spamBlock() end
                Pump.remote_sent = false
            end
            return
        end
        local rate = SP.method_rate(math.clamp(SP.rate_now(now), 1, 4000))
        if SP.mode == "Keypress" then rate = math.min(rate, 1 / frameDt) end
        rate = math.max(rate, 1)
        if not Pump.on or not Pump.sent then Pump.on, Pump.rate, Pump.t0, Pump.sent = true, rate, now, 0
        elseif Pump.rate ~= rate then Pump.rate, Pump.t0 = rate, now - Pump.sent / rate end
        local allowed, sent = math.floor((now - Pump.t0) * rate) + 1, false
        while Pump.sent < allowed do
            if not fireOne() then Pump.t0 = now - (Pump.sent - 1) / rate; break end
            Pump.sent = Pump.sent + 1
            sent = true
        end
        if sent and Pump.remote_sent then Anim.spamBlock() end
        Pump.remote_sent = false
    end
    local function spamInstant()
        local source = curSource(clock_())
        if not source or not LocalPlayer.Character then return end
        if source == "auto" and SP.auto_rate ~= "Spam speed" and SP.adapt == "Off" then
            if fireOne() and Pump.remote_sent then Anim.spamBlock() end
            Pump.remote_sent = false
            return
        end
        if source == "manual" and SP.smart and not spamFocus() then return end
        if SP.per_frame_on() then
            if Pump.fired_frame ~= Pump.frame then Pump.fired_frame, Pump.frame_fires = Pump.frame, 0 end
            local n = (SP.mode == "Keypress") and 1 or math.clamp(math.floor(tonumber(SP.per_frame_count) or 1), 1, 20)
            if Pump.frame_fires < n and fireOne() and Pump.remote_sent then Anim.spamBlock() end
            Pump.remote_sent = false
            return
        end
        if SP.method == "On ball" and not SP.on_ball_now() then return end
        local now = clock_()
        local rate = math.max(SP.method_rate(math.clamp(SP.rate_now(now), 1, 4000)), 1)
        if not Pump.on or not Pump.sent then Pump.on, Pump.rate, Pump.t0, Pump.sent = true, rate, now, 0
        elseif Pump.rate ~= rate then Pump.rate, Pump.t0 = rate, now - Pump.sent / rate end
        if Pump.sent > math.floor((now - Pump.t0) * rate) + 1 then return end
        if fireOne() then
            Pump.sent = Pump.sent + 1
            if Pump.remote_sent then Anim.spamBlock() end
        end
        Pump.remote_sent = false
    end
    function Parry.spamWaiting() return Pump.waiting end

    local function markParried(st, now)
        local _, n2 = parryWin()
        st.parried, st.parry_until = true, now + (n2 or 1.3) + 0.08
    end
    local function passBusy(st, now)
        if st.landed then return true end
        if st.parried then
            if now < st.parry_until then return true end
            st.parried = false
        end
        return false
    end
    local function fire(st, now, via, info, ball)
        local how
        local hookmode = S.parry_mode ~= "Keypress"
        local rescue = st.rescue and S.rescue_press and S.parry_mode ~= "Keypress"
        if hookmode and not Capture.auto() and not Core.cap and not rescue then
            DBG.held("no capture yet: parry once yourself", now)
            return false
        end
        local fresh = hookmode and Capture.auto() and (not Core.cap or Core.misses >= 1)
        if Util.tryAbility() then how = "ability"
        elseif S.parry_mode == "Keypress" or fresh or rescue then
            if not gateOpen() or not canParryNow() then return false end
            local capturing = fresh or (rescue and not Core.cap)
            keyParry(capturing); gateStart()
            how = rescue and "key, rescue" or (not fresh and "key" or (Core.cap and "key, refreshing capture" or "key, capturing"))
            if rescue then st.rescue = nil; Core.diag.rescued = Core.diag.rescued + 1 end
        else
            if send(false) ~= "sent" then return false end
            how = "remote"
            local tSend = clock_()
            Core.await = { t = tSend, ball = ball, st = st, cap = Core.cap, spam_at = Core.last_spam_at,
                gap = tSend - (Core.last_single_at or -math.huge) }
            Core.last_single_at = tSend
            if not (Core.cap and Core.cap.gc and GC.kind == "handler") then Anim.block() end
        end
        Core.last_parry = { t = now, via = via, info = info }
        if Rec.on then Rec.fire(ball, via, how, info) end
        Core.diag.fired = Core.diag.fired + 1
        if DBG.on then
            DBG.ev(info and ("FIRE %s [%s] d %.0f spd %.0f lands %.2f-%.2fs after it's up"):format(via, how, info.dist or 0,
                info.speed or 0, math.min(info.A_lo or 0, 9.99), math.min(info.A_hi or 0, 9.99)) or ("FIRE %s [%s]"):format(via, how))
        end
        if how ~= "remote" and how ~= "ability" then Core.pending = clock_() + (parryWin() or 0.5) + AP.rtt() + 0.3 end
        local root = getRoot()
        Core.watch = ball and root and { ball = ball, t = now, how = how, d0 = (ball.Position - root.Position).Magnitude,
            min_d = math.huge, min_t = now, ping = (info and info.reach or AP.rtt()) + Pred.buf, W = parryWin() or 0.5,
            lead = info and info.lead, eta = info and info.A_mid, spread = info and info.spread,
            cap = how == "remote" and Core.cap or nil } or nil
        markParried(st, now)
        if how ~= "ability" then AP.recordShot(info, how, now, ball) end
        if info then
            logp(("%s [%s] dist %.0f spd %.0f head %.2f lands %.2f/%.2f/%.2fs after it's up (fire at %.2f)%s"):format(via, how,
                info.dist or 0, info.speed or 0, info.heading or 0, math.min(info.A_lo or 0, 9.99), math.min(info.A_mid or 0, 9.99),
                math.min(info.A_hi or 0, 9.99), info.lead or 0, info.k and (" k %.1f"):format(info.k) or ""))
        else
            logp(("%s [%s]"):format(via, how))
        end
        return true
    end

    function Det.tornado(ball, now)
        if Det.tor_fid ~= Core.fid then
            Det.tor_fid = Core.fid
            local list = {}
            for _, t in ipairs(CollectionService:GetTagged("AerodynamicSlashTornado")) do
                local first = Det.tor[t]
                if not first then
                    first = now; Det.tor[t] = first
                    DBG.ev(("aerodynamic slash tornado on %s: holding %.1fs"):format(tostring(t:GetAttribute("Ball")),
                        tonumber(t:GetAttribute("TornadoTime")) or 1))
                    logp(("aerodynamic slash on %s: holding the parry %.1fs while it spins"):format(
                        tostring(t:GetAttribute("Ball")), tonumber(t:GetAttribute("TornadoTime")) or 1))
                end
                local name = t:GetAttribute("Ball")
                if name and now - first < (tonumber(t:GetAttribute("TornadoTime")) or 1) + 0.05 then list[name] = true end
            end
            Det.tor_list = list
        end
        return Det.tor_list[ball.Name] == true
    end

    AP.net = { win = {}, at = -1, echo_rem = {}, echo_key = {} }
    AP.cal = { res = {}, bias = 0, n = 0, uses = {} }
    AP.MARGIN_EARLY, AP.MARGIN_LATE, AP.CLOSE, AP.CLOSE_STUDS, AP.LEAN = 0.02, 0.03, 0.06, 3, 0.7
    -- Accuracy 1 = parry early in the window (most room for lag spikes), 100 = just before the ball lands
    -- (a margin never under 3 studs of travel or twice your ping jitter). Smart timing = always early.
    function AP.closeness()
        if S.smart_timing then return 0 end
        return math.clamp(((S.accuracy or 50) - 1) / 99, 0, 1)
    end
    function AP.closeMargin(speed, r_mid, r_hi)
        local jit = math.max(r_hi - r_mid, 0)
        return math.min(math.max(AP.CLOSE, jit * 2 + 0.03, AP.CLOSE_STUDS / math.max(speed or 100, 1)), 0.2)
    end
    function AP.netTick(now)
        local N = AP.net
        if now - N.at < 0.05 then return end
        N.at = now
        local p = pingMs() / 1000
        if p <= 0 or p > 2.5 then return end
        local w = N.win
        w[#w + 1] = p
        if #w > 60 then table.remove(w, 1) end
        local s = table.clone(w)
        table.sort(s)
        local n = #s
        N.med, N.lo, N.hi, N.last = s[math.ceil(n * 0.5)], s[math.max(math.floor(n * 0.1), 1)], s[math.min(math.ceil(n * 0.9), n)], p
    end
    function AP.rtt()
        local N = AP.net
        if not N.med then AP.netTick(clock_() + 1) end
        return math.max((N.med or 0.1) + (N.off_rem or 0), 0.005)
    end
    function AP.kind()
        if S.parry_mode == "Keypress" or (Capture.auto() and (not Core.cap or Core.misses >= 1)) then return "key" end
        return "remote"
    end
    function AP.reach(kind)
        local N = AP.net
        if not N.med then AP.netTick(clock_() + 1) end
        local med = N.med or 0.1
        local lo, hi = N.lo or med, math.max(N.hi or med, N.last or med)
        local off = (kind == "key") and N.off_key or N.off_rem
        local add = off or (((kind == "key") and frameDt * 1.5 or frameDt * 0.5) + 0.008)
        return math.max(lo + add, 0), math.max(med + add, 0), math.max(hi + add, 0)
    end
    function AP.plan(E, r_lo, r_mid, r_hi, W)
        local b = AP.cal.bias
        local A_lo, A_mid, A_hi = E.lo - r_hi + b, E.mid - r_mid + b, E.hi - r_lo + b
        local me_, ml = AP.MARGIN_EARLY, AP.MARGIN_LATE
        local step = frameDt * 0.5
        local slack = W - (A_hi - A_lo) - me_ - ml
        local e = me_
        if slack > 0 then
            local safe = slack * AP.LEAN
            local close = math.min(safe, AP.closeMargin(E.speed, r_mid, r_hi))
            e = me_ + close + (safe - close) * (1 - AP.closeness())
        end
        if A_lo <= me_ + step then return "must", A_lo, A_mid, A_hi, e end
        if slack > 0 and A_lo <= e + step then return slack < 0.1 and "tight" or "planned", A_lo, A_mid, A_hi, e end
        return nil, A_lo, A_mid, A_hi, e
    end
    function AP.predict(ball, st, now, hz)
        local v = ballVel(ball)
        local c = st.pc
        -- the same answer holds until the server sends something new (velocity, curve fit): reuse it inside one
        -- server tick instead of re-simulating every frame, but only while the ball is further off than your
        -- reach + a parry window (hz): anything near a decision is always worked out fresh
        local fresh = c and (c.fid == Core.fid or (now - c.now < 1 / 60 and c.E.lo - (now - c.now) > hz - 0.25))
        if c and fresh and c.pass == st.pass_n and c.ver == (st.trk and st.trk.ver) and c.v == v and c.hz >= hz then
            local dt = now - c.now
            if dt == 0 then return c.E end
            local E = table.clone(c.E)
            E.lo, E.mid, E.hi = E.lo - dt, E.mid - dt, E.hi - dt
            return E
        end
        local E = Pred.arrival(ball, st, now, hz)
        st.pc = E and { fid = Core.fid, pass = st.pass_n, ver = st.trk and st.trk.ver, v = v, hz = hz, now = now, E = E } or nil
        return E
    end
    function AP.info(E, A_lo, A_mid, A_hi, e, r_mid)
        return { speed = E.speed, dist = E.dist, heading = E.heading, eta = A_mid, lead = e, k = E.k,
            A_lo = A_lo, A_mid = A_mid, A_hi = A_hi, reach = r_mid, spread = A_hi - A_lo }
    end
    function AP.evaluate(ball, st, root, now, via)
        if passBusy(st, now) then DBG.held(st.landed and "this pass landed" or "already fired on this pass", now); return end
        if blocked(ball) then DBG.held("ability detection: " .. (Det.ball_detected(ball) or "you"), now); return end
        if Det.tornado(ball, now) then DBG.held("aerodynamic slash tornado", now); return end
        if st.hold then DBG.held("ball held by an ability (" .. tostring(st.hold) .. ")", now); return end
        if SP.auto and Util.hasClash(ball, now) then DBG.held("auto spam has this clash", now); return end
        if st.target_at and now - st.target_at < 0.06 and ball:FindFirstChild('zoomies') and (Pred.zat[ball] or -1) < st.target_at then
            DBG.held("waiting for the ball's new direction", now)
            return
        end
        local kind = AP.kind()
        local r_lo, r_mid, r_hi = AP.reach(kind)
        local W = parryWin() or 0.5
        local E = AP.predict(ball, st, now, r_hi + W + 0.3)
        if not E then return end
        local verdict, A_lo, A_mid, A_hi, e = AP.plan(E, r_lo, r_mid, r_hi, W)
        if verdict and A_hi < -0.1 then
            verdict = nil
            DBG.held("too late to matter: even the latest landing is before a parry could be up", now)
        end
        if verdict == "must" and not E.straight_in and A_mid > W - AP.MARGIN_LATE then
            local T = st.trk
            local f = T and T.pass == st.pass_n and Pred.fit(T)
            if A_lo < -0.01 and not f and T and now - T.t0 < 0.07 then verdict = nil; DBG.held("must, but no turn measured yet", now)
            elseif A_lo < 0 and A_mid > W * 0.85 then verdict = nil; DBG.held("fastest case already lost, aiming at the likely arrival", now)
            elseif f and (f.n or 0) >= 3 and (f.u or 1) < 0.35 and A_mid > W * 0.9 then
                verdict = nil; DBG.held("curve measured: the likely arrival is after this parry would end", now)
            end
        end
        if DBG.on then
            local d = DBG.eval
            d.t, d.via, d.speed, d.dist, d.heading, d.reach, d.lead, d.lo, d.mid, d.hi, d.k, d.model, d.feed =
                now, via or "frame", E.speed, E.dist, E.heading, r_mid, e, A_lo, A_mid, A_hi, E.k, E.model, E.fed
            if not st.dbg_seen then
                st.dbg_seen = true
                if A_lo < 0 then
                    DBG.ev(("LATE: first seen when it lands %.2fs before a parry could be up (%s) -- too close when the data arrived"):format(
                        -A_lo, via or "frame"))
                end
            end
        end
        if not verdict then return end
        local tag = (via and ("auto parry (" .. via .. ")") or "auto parry") .. " (" .. verdict .. ")"
        return fire(st, now, tag, AP.info(E, A_lo, A_mid, A_hi, e, r_mid), ball)
    end
    function AP.alive()
        local n = 0
        if Alive then for _, m in ipairs(Alive:GetChildren()) do if m:FindFirstChildOfClass("Humanoid") then n = n + 1 end end end
        return n
    end
    function AP.likelyNext(X, st, root, their)
        local mine, from = 0, 0
        for i = #st.swaps, 1, -1 do
            local s = st.swaps[i]
            if s.from == X then
                from = from + 1
                if s.to == me then mine = mine + 1 end
                if from >= 4 then break end
            end
        end
        if from >= 2 and mine * 2 >= from then return true end
        local to = root.Position - their.Position
        local d = to.Magnitude
        if d > 0.5 and their.CFrame.LookVector:Dot(to / d) > 0.9 then return true end
        if not Alive then return false end
        for _, m in ipairs(Alive:GetChildren()) do
            if m.Name ~= X and m.Name ~= me then
                local hrp = m:FindFirstChild('HumanoidRootPart')
                if hrp and (hrp.Position - their.Position).Magnitude < d then return false end
            end
        end
        return true
    end
    -- Every hit anyone makes is read the moment its new direction shows: the angle between where the
    -- ball leaves and the player it's sent at (0 = a dot, straight at them; big = a curve). Each
    -- player's recent angles are what their next return to you is simulated with.
    AP.ret, AP.GROWTH, AP.holders = {}, 1.08, {}
    AP.DOT_ANGLE, AP.DOT_RANGE = 0.35, 20
    function AP.noteGrowth(r)
        if r ~= r or r < 0.7 or r > 2.5 then return end
        AP.GROWTH = AP.GROWTH + (math.clamp(r, 0.95, 1.6) - AP.GROWTH) * 0.25
    end
    function AP.readAim(ball, st, now)
        local A = st.aim
        if not A then return end
        if now - A.t > 0.3 or st.target ~= A.to then st.aim = nil; return end
        local v = ballVel(ball)
        local sp = v.Magnitude
        if sp < 1 then return end
        local hitter, tp = charRoot(A.from), Pred.targetPos(st)
        if not (hitter and tp) then st.aim = nil; return end
        local p = Pred.statePos(ball, v)
        local d = v / sp
        local back = hitter.Position - p
        local fresh = (Pred.zat[ball] or -1) > A.z
        if not fresh and back.Magnitude > 1 and d:Dot(back.Unit) > 0.5 then return end
        local to = tp - p
        if to.Magnitude < 1 then st.aim = nil; return end
        st.aim = nil
        AP.noteAim(A.from, math.acos(math.clamp(d:Dot(to.Unit), -1, 1)), A.to == me)
    end
    function AP.noteAim(X, th, atMe)
        if Rec.on then Rec.line(("A|%d|%s|%.0f|%d"):format(Rec.ms(), Rec.code(X), math.deg(th), atMe and 1 or 0)) end
        local L = AP.ret[X] or {}
        AP.ret[X] = L
        L[#L + 1] = th
        if #L > 12 then table.remove(L, 1) end
        if DBG.on and atMe then
            DBG.ev(("%s sent it at you %s (%.0f deg off; %.0f%% of their recent hits were dots)"):format(X,
                th < AP.DOT_ANGLE and "STRAIGHT (dot)" or "curved", math.deg(th), AP.dotShare(X) * 100))
        end
    end
    function AP.dotShare(X)
        local L = AP.ret[X] or {}
        local n = 0
        for _, th in ipairs(L) do if th < AP.DOT_ANGLE then n = n + 1 end end
        return (n + 0.5) / (#L + 1)
    end
    -- What X's next hit could look like: their recent angles (newest weigh most), plus a prior of a dot,
    -- a soft curve and a hard curve that fades as their own hits come in. Point blank, dots are the
    -- usual play, so the prior leans to a dot there.
    AP.AIM_PRIOR = { { 0.05, 1 / 3, 0.6 }, { 0.7, 1 / 3, 0.25 }, { 1.5, 1 / 3, 0.15 } }
    function AP.aimSamples(X, close)
        local L, out = AP.ret[X] or {}, {}
        local n = #L
        for i, th in ipairs(L) do out[#out + 1] = { th = th, w = 0.85 ^ (n - i) } end
        local pw = 2 / (2 + n)
        for _, p in ipairs(AP.AIM_PRIOR) do out[#out + 1] = { th = p[1], w = pw * (close and p[3] or p[2]) } end
        return out
    end
    AP.AIM_GRID = { 0, 0.2, 0.4, 0.7, 1.0, 1.4, 1.9, 2.5, 3.1 }
    -- Return flight time from X to you for each launch angle on the grid, with the steering law learned
    -- from every ball this session (cached while the distance and speed barely change).
    function AP.returnTable(ball, st, their, root, speed, now)
        local c = st.retc
        local gap = (their.Position - root.Position).Magnitude
        local gf = Pred.globalFit(now)
        if c and c.pass == st.pass_n and ((math.abs(c.gap - gap) < 3 and math.abs(c.v - speed) < speed * 0.06
            and c.gf == gf and now - c.at < 0.5) or now - c.at < 0.05) then return c end
        local mdl, a, b = 4, 6 * Pred.tick, 0
        if gf and gf.u < 0.6 then
            local z = (speed / 150) ^ gf.al
            mdl, a, b = gf.m, gf.a * z, gf.b * z
        end
        local tp = root.Position
        local to = tp - their.Position
        local d = math.max(to.Magnitude, 0.5)
        local u = to / d
        local side = u:Cross(Vector3.yAxis)
        side = side.Magnitude > 1e-3 and side.Unit or Vector3.xAxis
        local cg = Core.ap_gap(ball)
        local start = their.Position + u * math.min(cg, d * 0.5)
        local minH = ball:GetAttribute("minHeight")
        if type(minH) ~= "number" then minH = nil end
        local fl = {}
        for i, th in ipairs(AP.AIM_GRID) do
            local dir = u * math.cos(th) + side * math.sin(th)
            fl[i] = Pred.run(start, dir, speed, 0, tp, nil, cg, 2, mdl, a, b, 0, nil, minH) or 2
        end
        c = { pass = st.pass_n, gap = gap, v = speed, gf = gf, at = now, fl = fl }
        st.retc = c
        return c
    end
    function AP.flightAt(c, th)
        local G, fl = AP.AIM_GRID, c.fl
        if th <= 0 then return fl[1] end
        for i = 2, #G do
            if th <= G[i] then
                local k = (th - G[i - 1]) / (G[i] - G[i - 1])
                return fl[i - 1] + (fl[i] - fl[i - 1]) * k
            end
        end
        return fl[#fl]
    end
    -- Pre-parry / dot protection. The ball is on X and X can send it back to you. For every way X's next
    -- hit could go (their own recent hits), it works out when that return would land and whether you could
    -- still react to it after seeing it. It parries ahead only when that catches clearly more returns than
    -- waiting and reacting would, at the moment that catches the most, and as late as that moment allows.
    function AP.anticipate(ball, st, root, now)
        local duel = AP.alive() == 2
        if not (S.preparry or S.dot_protect or (S.hp_preparry and duel)) then return end
        if st.preparried then
            if now < st.preparry_until then return end
            st.preparried = false
        end
        local X = st.target
        if type(X) ~= 'string' or X == '' or X == me or st.hold then return end
        if not Core.cap and S.parry_mode ~= "Keypress" then return end
        if blocked(ball) or Util.hasClash(ball, now) or not gateOpen() then return end
        local their = charRoot(X)
        if not their then return end
        local gap = (their.Position - root.Position).Magnitude
        local dot = S.dot_protect and gap <= AP.DOT_RANGE
        local pre = (S.preparry and (duel or gap <= (S.preparry_range or 30))) or (S.hp_preparry and duel)
        if not (dot or pre) then return end
        local p_me = 1
        if not duel then
            if not AP.likelyNext(X, st, root, their) then return end
            p_me = 0.8
        end
        local kind = AP.kind()
        local r_lo, r_mid, r_hi = AP.reach(kind)
        local W = parryWin() or 0.5
        local E = AP.predict(ball, st, now, r_hi + W + 1)
        if not E or E.lo == math.huge or E.hi == math.huge then return end
        local me_, ml, bias = AP.MARGIN_EARLY, AP.MARGIN_LATE, AP.cal.bias
        local step = frameDt * 0.5
        -- no return can need a parry yet while their hit is further off than your reach: skip the work
        if E.lo - r_hi - me_ > step + 0.03 then return end
        local v = E.speed * AP.GROWTH
        local c = AP.returnTable(ball, st, their, root, v, now)
        local detect = frameDt + 0.02
        local samples = AP.aimSamples(X, gap <= AP.DOT_RANGE)
        local wsum, react = 0, 0
        for _, sm in ipairs(samples) do
            local f = AP.flightAt(c, sm.th)
            sm.lo = E.lo + f / 1.1 - r_hi + bias
            sm.hi = E.hi + f / 0.93 - r_lo + bias + 0.01
            wsum = wsum + sm.w
            if f / 1.1 - detect - r_hi + bias >= me_ then react = react + sm.w end
        end
        if wsum <= 0 then return end
        -- someone who has caught the ball with an ability (Singularity, Slashes of Fury) may hold it
        -- again instead of hitting it: a parry ahead would be wasted, the hold guard handles the launch
        local held = AP.holders[X]
        if held then
            local hw = wsum * ((now - held < 60) and 0.3 or 0.15)
            wsum, react = wsum + hw, react + hw
        end
        local function score(dl)
            local a0, a1, sc = dl + me_, dl + W - ml, 0
            for _, sm in ipairs(samples) do
                local span = sm.hi - sm.lo
                if span <= 1e-3 then
                    if sm.lo >= a0 and sm.lo <= a1 then sc = sc + sm.w end
                else
                    local o = math.min(a1, sm.hi) - math.max(a0, sm.lo)
                    if o > 0 then sc = sc + sm.w * math.min(o / span, 1) end
                end
            end
            return sc / wsum
        end
        local last = math.max(E.lo - frameDt * 1.5, 0)
        local best, bestD = score(0), 0
        for _, sm in ipairs(samples) do
            for _, dl in ipairs({ sm.lo - me_, sm.hi - (W - ml) }) do
                if dl > 0 and dl <= last then
                    local sc = score(dl)
                    if sc > best + 0.02 or (sc >= best - 0.02 and dl > bestD) then best, bestD = math.max(sc, best), dl end
                end
            end
        end
        local now_sc = score(0) * p_me
        local wait_sc = react / wsum * AP.REACT
        if DBG.on then
            local msg = bestD > step and ("pre-parry on %s: waiting %.2fs for the best moment (%.0f%%)"):format(X, bestD, best * 100)
                or now_sc < wait_sc + 0.08 and ("pre-parry on %s: no, ahead %.0f%% vs reacting %.0f%%"):format(X, now_sc * 100, wait_sc * 100) or nil
            if msg and msg:sub(1, 30) ~= (st.ant_msg or ""):sub(1, 30) then st.ant_msg = msg; DBG.ev(msg) end
        end
        if bestD > step then return end
        if now_sc < wait_sc + 0.08 then return end
        local lo, hi, mid, mw = math.huge, -math.huge, 0, 0
        for _, sm in ipairs(samples) do
            if sm.lo <= W and sm.hi >= 0 then
                lo, hi = math.min(lo, sm.lo), math.max(hi, sm.hi)
                mid, mw = mid + (sm.lo + sm.hi) * 0.5 * sm.w, mw + sm.w
            end
        end
        mid = mw > 0 and mid / mw or W * 0.5
        if lo > hi then lo, hi = mid, mid end
        local info = { speed = v, dist = gap, eta = mid, lead = 0, A_lo = lo, A_mid = mid, A_hi = hi, reach = r_mid, spread = 0 }
        local why = ("%s: catches %.0f%% of their returns ahead vs %.0f%% by reacting"):format(X, now_sc * 100, wait_sc * 100)
        if fire(st, now, (dot and "dot protection (" or "pre-parry (") .. why .. ")", info, ball) then
            st.preparried, st.preparry_until = true, now + r_hi + W + 0.15
            Core.pending, Core.watch = nil, nil
            if AP.shot then AP.shot.pre = true end
        end
    end
    -- Close & fast follow-up (its own toggle, off by default). Your parry just landed, and the player you sent it
    -- to is so close at this speed that their return will land before your ping lets you even see it: press
    -- once more right away so a parry is up for it. One press per hit, not spam; skipped when auto spam already
    -- has the clash, during ability holds and detections, and in a crowd unless you're their likely target.
    function AP.followUp(ball)
        local st = tracked[ball]
        local root = apRoot()
        if not (st and root and ball.Parent) or st.hold or blocked(ball) then return end
        local now = clock_()
        if Util.hasClash(ball, now) then return end
        local X
        for i = #st.swaps, 1, -1 do
            local sw = st.swaps[i]
            if sw.to == me and type(sw.from) == 'string' and sw.from ~= '' and sw.from ~= me then X = sw.from; break end
        end
        local their = X and charRoot(X)
        if not their then return end
        if AP.alive() ~= 2 and not AP.likelyNext(X, st, root, their) then return end
        local r_lo, r_mid, r_hi = AP.reach(AP.kind())
        local speed = ballVel(ball).Magnitude * AP.GROWTH
        local gap = (their.Position - root.Position).Magnitude
        local flight = math.max(gap - Core.ap_gap(ball, speed), 0) / math.max(speed, 1)
        if speed < 250 or flight > r_hi + 0.06 then return end
        task.defer(function()
            if not active or not isLive() or not ball.Parent then return end
            local t = clock_()
            local W = parryWin() or 0.5
            local info = { speed = speed, dist = gap, eta = flight, lead = 0, A_lo = flight - r_hi, A_mid = flight - r_mid,
                A_hi = flight - r_lo, reach = r_mid, spread = 0 }
            if fire(st, t, ("follow-up (%s returns it in %.0fms)"):format(X, flight * 1000), info, ball) then
                st.preparried, st.preparry_until = true, t + r_hi + W + 0.15
                Core.pending, Core.watch = nil, nil
                if AP.shot then AP.shot.pre = true end
            end
        end)
    end
    function AP.recordShot(info, how, now, ball)
        AP.shot = { t = now, how = how, key = how ~= "remote", sends = Core.sends, ball = ball,
            raw = info and info.A_mid and (info.A_mid - AP.cal.bias), spread = info and info.spread }
    end
    function AP.onEcho(now)
        local s = AP.shot
        if not s or s.echo or s.void or now - s.t > 1.5 then return end
        if Core.sends ~= s.sends then s.void = true; return end
        s.echo = now
        local N = AP.net
        if not N.med then return end
        local list = s.key and N.echo_key or N.echo_rem
        list[#list + 1] = now - s.t - frameDt * 0.5 - N.med
        if #list > 12 then table.remove(list, 1) end
        local o = table.clone(list)
        table.sort(o)
        local lim = #o >= 3 and 0.4 or 0.1
        local off = math.clamp(o[math.ceil(#o * 0.5)], -lim, lim)
        if s.key then N.off_key = off else N.off_rem = off end
    end
    function AP.addRes(r)
        local C = AP.cal
        C.res[#C.res + 1] = math.clamp(r, -0.3, 0.3)
        if #C.res > 9 then table.remove(C.res, 1) end
        C.n = C.n + 1
        local o = table.clone(C.res)
        table.sort(o)
        C.bias = math.clamp(o[math.ceil(#o * 0.5)] * (#o >= 3 and 0.8 or 0.4), -0.25, 0.08)
    end
    -- killed by a slow ball that was still this far away: the hit distance is at least that
    function AP.noteDeath(dist, speed)
        if type(dist) ~= "number" or speed > 250 or dist > 14 then return end
        local was = Core.gap_floor
        Core.gap_floor = math.clamp(math.max(Core.gap_floor, dist * 0.95), 4, 10)
        if Core.gap_floor ~= was then logp(("hit distance raised to %.1f studs (killed by a %.0f-speed ball %.1f studs away)"):format(Core.gap_floor, speed, dist)) end
    end
    -- How often a normal (reacting) parry lands this session: what waiting instead of pre-parrying is worth.
    AP.REACT = 0.9
    function AP.noteReact(ok) AP.REACT = math.clamp(AP.REACT + ((ok and 1 or 0) - AP.REACT) * 0.08, 0.55, 0.97) end
    function AP.onLanded(now)
        local s = AP.shot
        if s and not s.rated and not s.pre and now - s.t < 2.5 then s.rated = true; AP.noteReact(true) end
        if not s or s.void or s.done or not s.echo or now - s.echo > 1.2 then return end
        s.done = true
        if Core.sends ~= s.sends then return end
        local u = now - s.echo
        local U = AP.cal.uses
        U[#U + 1] = u
        if #U > 20 then table.remove(U, 1) end
        if not s.raw or s.pre then return end
        local r = u - s.raw
        if u < 0.018 then r = math.min(r, -0.03) end
        AP.addRes(r)
    end
    function AP.onMiss(verdict)
        local s = AP.shot
        if s and not s.rated and not s.pre then s.rated = true; AP.noteReact(false) end
        if not s or s.done or s.pre then return end
        s.done = true
        if not verdict or not s.spread or s.spread > 0.12 then return end
        if verdict > 0 then AP.addRes(-math.min(verdict + 0.03, 0.15))
        else AP.addRes(math.min(-verdict * 0.5, 0.06)) end
    end

    local function trigger(ball, st, now)
        if passBusy(st, now) or st.hold or Util.hasClash(ball, now) or blocked(ball) then return end
        fire(st, now, "triggerbot", nil, ball)
    end
    local function decide(ball, st, root, now, via) return AP.evaluate(ball, st, root, now, via) end
    AP.holdDur = {}
    function AP.holdClass(name) return string.find(tostring(name), "Singularity", 1, true) and "singularity" or "fury" end
    function AP.held(ball, st, now)
        st.hold_at, st.hold_class, st.guard_n = now, AP.holdClass(st.hold), 0
        st.hold_speed = math.max(ballVel(ball).Magnitude, st.hold_speed or 0, 60)
        local by = ball:GetAttribute("ClosestSingularity")
        if type(by) ~= "string" or by == "" then
            local best, bd = nil, math.huge
            if Alive then
                for _, m in ipairs(Alive:GetChildren()) do
                    local hrp = m:FindFirstChild('HumanoidRootPart')
                    if hrp and m.Name ~= me then
                        local d = (hrp.Position - ball.Position).Magnitude
                        if d < bd then best, bd = m.Name, d end
                    end
                end
            end
            by = best
        end
        st.hold_by = by
        if type(by) == 'string' and by ~= '' and by ~= me then AP.holders[by] = now end
        DBG.ev(("ball held by an ability (%s, %s): auto parry waits for the release"):format(tostring(st.hold), tostring(by)))
    end
    function AP.holdGuard(ball, st, root, now)
        if not st.hold or not st.hold_at or S.triggerbot then return end
        if not Core.cap and S.parry_mode ~= "Keypress" then return end
        if passBusy(st, now) or (st.preparried and now < st.preparry_until) or not gateOpen() then return end
        local by = st.hold_by and charRoot(st.hold_by)
        if not by or st.hold_by == me then return end
        local onMe = st.target == me
        if not onMe and not (AP.alive() == 2 or AP.likelyNext(st.hold_by, st, root, by)) then return end
        local r_lo, r_mid, r_hi = AP.reach(AP.kind())
        local W = parryWin() or 0.5
        local v = math.max((st.hold_speed or 100) * 1.5, 200)
        local d = math.max((by.Position - root.Position).Magnitude - Core.ap_gap(ball), 0)
        local f = d / v
        if f >= r_hi + AP.MARGIN_EARLY + 0.05 then return end
        local L = AP.holdDur[st.hold_class]
        local due, how
        if L and #L >= 2 then
            local o = table.clone(L)
            table.sort(o)
            local rel = st.hold_at + o[math.ceil(#o * 0.5)]
            due, how = rel - r_mid + f - W * 0.4, "timed to the usual release"
            if now > rel + 0.4 then due, how = now, "release overdue" end
        else
            due, how = st.hold_at + 0.25, "release time not learned yet"
        end
        if now + frameDt * 0.5 < due then return end
        local info = { speed = v, dist = d, heading = 0, eta = f, lead = 0, A_lo = f - r_hi, A_mid = f - r_mid, A_hi = f - r_lo,
            reach = r_mid, spread = 0.5 }
        if fire(st, now, ("hold guard (%s, %s)"):format(st.hold_class, how), info, ball) then
            st.preparried, st.preparry_until = true, now + r_hi + W + 0.1
            st.parried = false
            Core.pending, Core.watch = nil, nil
            if AP.shot then AP.shot.pre = true end
            st.guard_n = (st.guard_n or 0) + 1
        end
    end
    function AP.released(ball, st, why)
        local now = clock_()
        if st.hold_at then
            local dur = now - st.hold_at
            if dur > 0.15 and dur < 10 then
                local L = AP.holdDur[st.hold_class or AP.holdClass(why)] or {}
                AP.holdDur[st.hold_class or AP.holdClass(why)] = L
                L[#L + 1] = dur
                if #L > 8 then table.remove(L, 1) end
            end
            st.hold_at = nil
        end
        DBG.ev(("ability let the ball go (%s): deciding now"):format(tostring(why)))
        logp(("ability let the ball go (%s): new pass, decided the same frame"):format(tostring(why)))
        st.pass_n, st.pc = (st.pass_n or 1) + 1, nil
        if st.target ~= me then return end
        Util.openPass(st)
        if not (S.autoparry or S.triggerbot) then return end
        local root = apRoot()
        if not root then return end
        if S.triggerbot then trigger(ball, st, now) else decide(ball, st, root, now, "released") end
        task.defer(function()
            if not active or not isLive() or st.target ~= me or st.hold then return end
            local r = apRoot()
            if r and not S.triggerbot then decide(ball, st, r, clock_(), "released") end
        end)
    end
    function Parry.evaluateNow(via)
        if not active or not (S.autoparry or S.triggerbot) then return end
        local root = apRoot()
        if not root then return end
        local now = clock_()
        for ball, st in pairs(tracked) do
            if ball.Parent and st.target == me then
                if S.triggerbot then trigger(ball, st, now) else decide(ball, st, root, now, via) end
            end
        end
    end


    -- Ball recorder: a compact log of every pass, the ball's speed and curve, your parries and how they ended,
    -- clashes and spam, deaths and your latency, for tuning auto parry and spam from real games. Text, one
    -- event per line, under 2MB (thins its samples as it fills up).
    Rec.CAP = 1950000
    Rec.ids, Rec.nid, Rec.codes, Rec.ncode = setmetatable({}, { __mode = 'k' }), 0, {}, 0
    function Rec.ms() return math.floor((clock_() - Rec.t0) * 1000) end
    function Rec.code(name)
        if name == nil or name == "" then return "-" end
        if name == me then return "me" end
        local c = Rec.codes[name]
        if not c then Rec.ncode = Rec.ncode + 1; c = "p" .. Rec.ncode; Rec.codes[name] = c end
        return c
    end
    function Rec.id(ball)
        local i = Rec.ids[ball]
        if not i then Rec.nid = Rec.nid + 1; i = Rec.nid; Rec.ids[ball] = i end
        return i
    end
    function Rec.line(text)
        if not Rec.on then return end
        local c = Rec.cur
        c[#c + 1] = text
        Rec.size = Rec.size + #text + 1
    end
    function Rec.sample(ball, st, now, sp, th, dist)
        local mine = st.target == me
        Rec.scount = Rec.scount + 1
        local every = (mine and 1 or 3) * Rec.thin
        if Rec.scount % every ~= 0 then return end
        Rec.line(("S|%d|%d|%d|%.0f|%.1f|%.1f"):format(Rec.ms(), Rec.id(ball), mine and 1 or 0, sp, math.deg(th), dist))
    end
    function Rec.fire(ball, via, how, info)
        local v = tostring(via):gsub("auto parry ", ""):gsub("[%s|]", "")
        local i = info or {}
        local f = function(x) return type(x) == "number" and x < 1e6 and ("%.3f"):format(x) or "-" end
        Rec.line(("F|%d|%s|%s|%s|%s|%s|%s|%s|%.1f|%.0f|%s"):format(Rec.ms(), ball and Rec.id(ball) or "-", v:sub(1, 40), tostring(how),
            f(i.A_lo), f(i.A_mid), f(i.A_hi), f(i.lead), i.dist or 0, i.speed or 0, f(i.reach)))
    end
    function Rec.pass(ball, st, new, now)
        local sw = st.swaps[#st.swaps]
        local from = sw and sw.from
        local a, b = charRoot(from), charRoot(new)
        local gap = (a and b) and (a.Position - b.Position).Magnitude or -1
        Rec.line(("P|%d|%d|%s|%s|%.0f|%.1f"):format(Rec.ms(), Rec.id(ball), Rec.code(from), Rec.code(new), ballVel(ball).Magnitude, gap))
    end
    function Rec.net(now)
        local r_lo, r_mid, r_hi = AP.reach(AP.kind())
        local g = Pred.globalFit(now)
        local N = AP.net
        Rec.line(("N|%d|%.0f|%.0f|%.0f|%.0f|%.0f|%.0f|%.0f|%s|%.2f|%.2f|%s"):format(Rec.ms(), (N.med or 0) * 1000, r_lo * 1000, r_mid * 1000,
            r_hi * 1000, Pred.buf * 1000, AP.cal.bias * 1000, 1 / math.max(frameDt, 1e-3),
            g and ("%d/%.4f/%.4f/%.1f/%.2f"):format(g.m, g.a, g.b or 0, g.al or 0, g.u or 0) or "-", AP.REACT or 0, AP.GROWTH or 0,
            (Parry.Opp and Parry.Opp.info) and Parry.Opp.info:gsub("|", "/") or "-") .. ("|hit %.1f"):format(Core.gap_floor))
    end
    function Rec.flush()
        local c = Rec.cur
        if #c == 0 then return end
        Rec.cur = {}
        local text = table.concat(c, "\n") .. "\n"
        Rec.chunks[#Rec.chunks + 1] = text
        if appendfile then pcall(appendfile, Rec.path, text) end
    end
    function Rec.start(minutes)
        if Rec.on then Rec.stop("restarted") end
        Rec.on, Rec.t0, Rec.size, Rec.cur, Rec.chunks, Rec.scount, Rec.thin = true, clock_(), 0, {}, {}, 0, 1
        Rec.until_t, Rec.flush_at, Rec.net_at, Rec.alive, Rec.size_at = clock_() + minutes * 60, clock_() + 2, 0, true, nil
        Rec.codes, Rec.ncode, Rec.nid, Rec.ids = {}, 0, 0, setmetatable({}, { __mode = 'k' })
        Rec.path = ("BladeBall/rec_%s.txt"):format(os.date("%Y%m%d_%H%M%S"))
        pcall(function()
            if makefolder and isfolder and not isfolder("BladeBall") then makefolder("BladeBall") end
            if writefile then writefile(Rec.path, "") end
        end)
        local n6, n2 = parryWin()
        Rec.line(("H|%s|%s|place %s|%d min|window %.2f lockout %.2f|parry %s %s|ap %s tb %s pre %s hp %s dot %s|acc %s smart %s|spam auto %s rate %s adapt %s speed %s pf %s"):format(
            SCRIPT_VERSION, os.date("%Y-%m-%d %H:%M"), tostring(game.PlaceId), minutes, n6 or 0, n2 or 0, tostring(S.parry_mode),
            Core.cap and "armed" or "unarmed", tostring(S.autoparry), tostring(S.triggerbot), tostring(S.preparry), tostring(S.hp_preparry),
            tostring(S.dot_protect), tostring(S.accuracy), tostring(S.smart_timing), tostring(SP.auto), tostring(SP.auto_rate),
            tostring(SP.adapt), tostring(SP.speed_mode), tostring(SP.per_frame)))
        Rec.line("# H header | N t|ping|reach lo|mid|hi|smoothing|correction(ms)|fps|curve law m/a/b/pow/err|react|growth|outspam")
        Rec.line("# P t|ball|from|to|speed|gap  S t|ball|on me|speed|angle to target|dist  A t|player|launch angle|at me")
        Rec.line("# F t|ball|rule|how|lands lo|mid|hi after up|lead|dist|speed|reach  L t landed  M t|late+/early-(ms)|closest|how")
        Rec.line("# C t|on/off|partner|why|speed  R t|spam sent/s|target/s|partner  D t|ball speed|dist|on me  E t|end reason")
        logp(("ball recorder ON for %d min -> %s"):format(minutes, Rec.path))
    end
    function Rec.stop(why)
        if not Rec.on then return end
        Rec.line(("E|%d|%s"):format(Rec.ms(), tostring(why)))
        Rec.flush()
        Rec.on = false
        if not appendfile and writefile then pcall(writefile, Rec.path, table.concat(Rec.chunks)) end
        logp(("ball recorder OFF (%s): %d KB -> %s"):format(tostring(why), math.floor(Rec.size / 1024), tostring(Rec.path)))
        if Parry.onRecEnd then pcall(Parry.onRecEnd, why) end
    end
    function Rec.tick(now)
        if not Rec.on then return end
        if now >= Rec.until_t then Rec.stop("time up"); return end
        if Rec.size >= Rec.CAP then Rec.stop("2MB limit"); return end
        if now >= Rec.net_at then
            -- keep the whole recording under 2MB: every 5s, thin the ball samples so the growth rate fits what's left
            local grew = (Rec.size - (Rec.size_at or 0)) / 5
            local allowed = (Rec.CAP * 0.97 - Rec.size) / math.max(Rec.until_t - now, 1)
            if Rec.size_at and grew > 0 then
                Rec.thin = math.clamp(math.ceil(Rec.thin * grew / math.max(allowed, 1)), 1, 12)
            end
            Rec.size_at = Rec.size
            Rec.net_at = now + 5
            pcall(Rec.net, now)
        end
        local char = LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        local alive = hum ~= nil and hum.Health > 0
        if Rec.alive and not alive then
            local root, best, bd, on = getRoot(), nil, math.huge, 0
            for _, ball in ipairs(liveBalls()) do
                local d = root and (ball.Position - root.Position).Magnitude or 0
                if d < bd then best, bd, on = ball, d, ball:GetAttribute('target') == me and 1 or 0 end
            end
            Rec.line(("D|%d|%.0f|%.1f|%d"):format(Rec.ms(), best and ballVel(best).Magnitude or 0, best and bd or -1, on))
        end
        Rec.alive = alive
        if now >= Rec.flush_at then Rec.flush_at = now + 2; Rec.flush() end
    end
    function Rec.status()
        if not Rec.on then
            return Rec.path and ("Last recording: %s (%d KB)"):format(Rec.path, math.floor((Rec.size or 0) / 1024)) or "Not recording"
        end
        local left = math.max(Rec.until_t - clock_(), 0)
        return ("Recording: %d:%02d left, %d KB of 1950 KB\n%s"):format(math.floor(left / 60), math.floor(left % 60),
            math.floor(Rec.size / 1024), Rec.path)
    end
    function Rec.text() return Rec.chunks and table.concat(Rec.chunks) or "" end
    Parry.Rec = Rec
    onRetarget = function(ball, st, new, now)
        if Rec.on then Rec.pass(ball, st, new, now) end
        if new == me then
            if SP.auto then clashCheck(ball, now) end
            if Util.hasClash(ball, now) then spamInstant() end
            if S.autoparry and not S.triggerbot then
                local root = apRoot()
                if root then decide(ball, st, root, now, "retarget") end
                task.defer(function()
                    if not active or not isLive() or st.target ~= me then return end
                    local root = apRoot()
                    if root then decide(ball, st, root, clock_(), "retarget") end
                end)
            end
            if S.triggerbot then
                local root = apRoot()
                if root then trigger(ball, st, now) end
            end
            if SP.manual then spamInstant() end
        elseif SP.auto then
            if AutoSpam.ball == ball and type(new) == 'string' and new ~= '' and new ~= AutoSpam.partner then
                Util.endClash("ball went to " .. new, true)
            else
                clashCheck(ball, now)
                if Util.hasClash(ball, now) and not SP.manual then spamInstant() end
            end
        end
    end
    onVelocity = function(ball, st)
        DBG.counts.vel = DBG.counts.vel + 1
        if not (S.autoparry or S.triggerbot) then return end
        local root = apRoot()
        if not root then return end
        if st.reopen_until and clock_() < st.reopen_until and (st.parried or st.landed)
            and ballVel(ball):Dot(root.Position - Core.ball_now(ball)) > 0 then
            st.reopen_until = nil
            Util.openPass(st); G.until_t = 0
        end
        if S.triggerbot then trigger(ball, st, clock_()) else decide(ball, st, root, clock_(), "velocity") end
    end

    local function capSafe()
        local root = getRoot()
        if not root then return false end
        for _, ball in ipairs(liveBalls()) do
            if ball:GetAttribute('target') == me then return false end
            local speed, d = ballVel(ball).Magnitude, (ball.Position - root.Position).Magnitude
            if d < 20 or (speed > 1 and d / speed < 1.6) then return false end
        end
        return true
    end
    local function needsCap()
        return ((S.autoparry or S.triggerbot) and S.parry_mode ~= "Keypress") or ((SP.manual or SP.auto) and SP.mode ~= "Keypress")
    end
    local function primeCap(now)
        if Core.cap or not needsCap() then return end
        if capMethod() == "getgc" then pcall(Util.gcGet); return end
        if not (Util.inMatch() or Util.inLobbyTrain()) or not canParryNow() then Capture.since = nil; return end
        Capture.since = Capture.since or now
        if capMethod() ~= "getgc" and Capture.mode == "Spam" then
            local wasUp = (H.nc or H.fire) ~= nil
            if arm(0.5) and not wasUp then logp(("capture: spamming F until the remote is read (%s hook)"):format(capMethod())) end
            if now - Capture.last_press >= 0.1 then
                Capture.last_press = now
                pressBlockKey()
                if H.check then H.check() end
            end
            return
        end
        if capMethod() ~= "getgc" and Capture.mode ~= "Auto press" then
            local wasUp = (H.nc or H.fire) ~= nil
            if arm(0.5) and not wasUp then
                logp(("capture: %s hook up until %s"):format(capMethod(),
                    Capture.mode == "Auto parry" and "auto parry's first press" or "your first real parry"))
            end
            return
        end
        if Capture.mode == "Auto press" then
            if now - Capture.since < 1 or now - Capture.last_press < 1.4 then return end
            if Capture.dry >= 3 then
                if now - Capture.last_press < 20 then return end
                Capture.dry = 0
            end
            if not gateOpen() or not capSafe() then return end
            Capture.last_press = now
            local window = Util.capWin()
            if arm(window) then
                pressBlockKey(); gateStart()
                logp(("capture press (%s, %s, hook up <= %.0fms, no ball near)"):format(capMethod(), Core.ctx, window * 1000))
            end
            return
        end
        if Capture.mode ~= "Incoming ball" then return end
        local imminent = false
        do
            local root = getRoot()
            if root then
                local horizon = reachT() + (parryWin() or 0.5)
                for _, ball in ipairs(liveBalls()) do
                    if ball:GetAttribute('target') == me then
                        local vel = ballVel(ball)
                        local speed, off = vel.Magnitude, root.Position - ball.Position
                        local d = off.Magnitude
                        if d <= 18 or (speed > 1 and d > 0.01 and (vel / speed):Dot(off / d) > 0 and d / speed <= horizon) then
                            imminent = true; break
                        end
                    end
                end
            end
        end
        if not imminent then return end
        if now - Capture.last_press < 0.3 then return end
        Capture.last_press = now
        if arm(math.clamp(tonumber(getgenv().CaptureWindow) or 0.4, 0.12, 1.5)) and now - (Capture.notified or 0) > 5 then
            Capture.notified = now
            logp("capture: block this ball yourself -- the hook reads that one real parry, then auto-forge takes over (" .. capMethod() .. ")")
        end
    end

    Capture.binds = { F = true, MouseButton1 = true, ButtonR1 = true }
    Capture.learn = {}
    function Capture.on_block_button(pos)
        Capture.gui = Capture.gui or cloneref(game:GetService("GuiService"))
        local inset = Capture.gui:GetGuiInset()
        for _, b in ipairs(CollectionService:GetTagged("BlockButton")) do
            if b:IsA("GuiObject") and b.Visible then
                local p, sz = b.AbsolutePosition, b.AbsoluteSize
                for _, dy in ipairs({ 0, inset.Y }) do
                    local x, y = pos.X, pos.Y + dy
                    if x >= p.X - 6 and x <= p.X + sz.X + 6 and y >= p.Y - 6 and y <= p.Y + sz.Y + 6 then return true end
                end
            end
        end
        return false
    end
    function Parry.onInput(input, processed)
        if not isLive() then return end
        local t, k = input.UserInputType, input.KeyCode
        local touch, name = t == Enum.UserInputType.Touch, (k ~= Enum.KeyCode.Unknown) and k.Name or t.Name
        if not touch and not processed then Capture.last_in, Capture.last_in_at = name, clock_() end
        if Core.cap or Capture.mode ~= "Your press" or not needsCap() then return end
        local block
        if touch then
            local ok, hit = pcall(Capture.on_block_button, input.Position)
            block = ok and hit
        else
            block = not processed and Capture.binds[name] == true
        end
        if not block or not canParryNow() then return end
        local now = clock_()
        if now - Capture.last_press < 0.15 then return end
        Capture.last_press = now
        if arm(touch and 0.8 or 0.3) and now - (Capture.notified or 0) > 5 then
            Capture.notified = now
            logp("capture: reading your block press (" .. capMethod() .. ")")
        end
    end
    function Parry.learnBind()
        local n, at = Capture.last_in, Capture.last_in_at or -math.huge
        if not n or Capture.binds[n] or clock_() - at > 0.2 then return end
        Capture.learn[n] = (Capture.learn[n] or 0) + 1
        if Capture.learn[n] >= 2 then
            Capture.binds[n] = true
            logp("capture: learned your block key " .. n)
        end
    end

    function Util.missVerdict(w)
        if not w then return "parry unanswered (no ball watched)" end
        local head = ("parry unanswered [%s]: fired at %.0f studs"):format(tostring(w.how), w.d0)
        if w.min_d == math.huge then return head .. " -- ball gone before it got near" end
        local dt = w.min_t - w.t
        local open, close = w.ping, w.ping + w.W
        local tail = ("; closest %.0f studs, %.2fs after the fire (parry up ~%.2f-%.2fs, ping %.0fms%s)"):format(
            w.min_d, dt, open, close, w.ping * 1000, w.lead and (", lead %.2f"):format(w.lead) or "")
        local verdict
        if w.min_d > 15 then verdict = " -> ball never reached you (curved off / went elsewhere): not a timing miss"
        elseif dt > close then verdict = (" -> EARLY by %.2fs"):format(dt - close); Core.verdict = -(dt - close)
        elseif dt < open then verdict = (" -> LATE by %.2fs"):format(open - dt); Core.verdict = open - dt
        else verdict = " -> ON TIME by what we see: the server didn't count it" end
        local c = w.cap
        local capinfo = c and ("\n    capture #%d (taken %.0fms after its press): %d of %d remote parries landed"):format(
            c.id or 0, (c.lat or 0) * 1000, c.landed or 0, c.sent or 0) or ""
        return head .. tail .. verdict .. capinfo
    end

    function Parry.frame(dt, point)
        if not active or not isLive() then return end
        local now = clock_()
        if point == 1 then
            if dt then frameDt = math.clamp(dt, 1 / 240, 0.1) end
            Core.fid = (Core.fid or 0) + 1
            AP.netTick(now)
            if Rec.on then Rec.tick(now) end
            do
                local char = LocalPlayer.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                local alive = hum ~= nil and hum.Health > 0
                if Core.was_alive and not alive then
                    local root = getRoot()
                    for _, ball in ipairs(liveBalls()) do
                        if root and ball:GetAttribute('target') == me then
                            AP.noteDeath((Core.ball_now(ball) - root.Position).Magnitude, ballVel(ball).Magnitude)
                        end
                    end
                end
                Core.was_alive = alive
            end
            Pump.frame = Pump.frame + 1
            local ctx = Util.inLobbyTrain() and "training" or "match"
            if ctx ~= Core.ctx then
                if Core.pending then logp(Util.missVerdict(Core.watch) .. " [round ended]") end
                Core.ctx = ctx
                Core.misses, Core.pending, Core.watch = 0, nil, nil
            end
            local aw = Core.await
            if aw then
                local E = Core.echo
                local fair = E.forged_ok and aw.cap == Core.cap and aw.t - aw.spam_at > 1.5
                    and Core.last_spam_at <= aw.spam_at and (aw.gap or math.huge) > 1.45
                if not fair then
                    if now - aw.t > 1 then Core.await = nil end
                else
                    local r_lo, r_mid, r_hi = AP.reach("remote")
                    local limit = math.max((E.rtt or r_mid) * 2 + 0.1, r_hi * 2 + frameDt * 2 + 0.1, 0.3)
                    if now - aw.t > limit then
                        Core.await = nil
                        Core.refused(aw, now, now - aw.t)
                    end
                end
            end
            local w = Core.watch
            if w then
                local root = getRoot()
                if w.ball.Parent and root and now - w.t < 2.5 then
                    local d = (w.ball.Position - root.Position).Magnitude
                    if d < w.min_d then w.min_d, w.min_t = d, now end
                end
            end
            if Core.pending and now > Core.pending then
                local sh = AP.shot
                local echoed = sh ~= nil and sh.echo ~= nil and not sh.void
                Core.pending, Core.misses = nil, Core.misses + (echoed and 0 or 1)
                Core.verdict = nil
                logp(Util.missVerdict(Core.watch))
                if Rec.on then
                    local w = Core.watch
                    Rec.line(("M|%d|%s|%s|%s"):format(Rec.ms(), Core.verdict and ("%.0f"):format(Core.verdict * 1000) or "-",
                        w and ("%.1f"):format(w.min_d) or "-", w and tostring(w.how) or "-"))
                end
                do
                    local D = Core.diag
                    if Core.verdict then
                        if Core.verdict > 0 then D.late = D.late + 1 else D.early = D.early + 1 end
                    elseif Core.watch and Core.watch.min_d <= 15 then D.ontime = D.ontime + 1 end
                end
                if DBG.on then DBG.ev("MISS: " .. Util.missVerdict(Core.watch):gsub("\n.*", "")) end
                AP.onMiss(Core.verdict)
                if AP.cal.n > 0 then logp(("  timing correction now %+.0fms"):format(AP.cal.bias * 1000)) end
                Core.watch = nil
                if S.parry_mode == "Keypress" then
                    Core.misses = 0
                elseif echoed then
                    logp("  the server took the parry: a timing miss, the capture is fine")
                elseif Capture.auto() then
                    logp("  the next parry is a native press that refreshes the capture")
                end
            end
            if not Core.cap then primeCap(now) end
            spamEval(now)
            if AutoSpam.ball then Opp.update(AutoSpam.ball, now) end
            local act = now < AutoSpam.active_until
            if act and not AutoSpam.was_active and not SP.manual then spamInstant() end
            AutoSpam.was_active = act
        end
        if S.autoparry or S.triggerbot then
            local root = apRoot()
            if root then
                local mine
                for _, ball in ipairs(liveBalls()) do
                    local st = ballState(ball)
                    if point == 1 then
                        if st.aim then AP.readAim(ball, st, now) end
                        Pred.measureBuf(ball, now)
                        if not ball:FindFirstChild('zoomies') then Pred.sample(ball, st, now) end
                    end
                    if st.target == me then
                        if not mine then mine = { ball, st }
                        else
                            if not mine.list then mine = { list = { { ball = mine[1], st = mine[2] } } } end
                            mine.list[#mine.list + 1] = { ball = ball, st = st }
                        end
                    elseif not S.triggerbot then
                        AP.anticipate(ball, st, root, now)
                    end
                    if st.hold and S.autoparry and not S.triggerbot then AP.holdGuard(ball, st, root, now) end
                end
                if mine and not mine.list then
                    if S.triggerbot then trigger(mine[1], mine[2], now) else decide(mine[1], mine[2], root, now) end
                elseif mine then
                    local rp = root.Position
                    for _, e in ipairs(mine.list) do
                        e.eta = (Core.ball_now(e.ball) - rp).Magnitude / math.max(ballVel(e.ball).Magnitude, 1)
                    end
                    table.sort(mine.list, function(x, y) return x.eta < y.eta end)
                    for _, e in ipairs(mine.list) do
                        if S.triggerbot then trigger(e.ball, e.st, now) else decide(e.ball, e.st, root, now) end
                    end
                end
            end
        elseif SP.auto or SP.manual or Rec.on then
            for _, ball in ipairs(liveBalls()) do ballState(ball) end
        end
        spamTick(now, point)
    end

    function Parry.onBallFeed(ball, p)
        if typeof(ball) ~= "Instance" or not ball:IsA("BasePart") then return end
        if typeof(p) == "CFrame" then p = p.Position end
        if typeof(p) ~= "Vector3" then return end
        local F, now = Core.feed, clock_()
        if F.since == 0 then F.since = now end
        F.n, F.total = F.n + 1, F.total + 1
        DBG.counts.feed = DBG.counts.feed + 1
        F.pos[ball], F.at[ball] = p, now
        local v = ballVel(ball)
        local sp = v.Magnitude
        if sp > 20 then
            local ahead = (p - ball.Position):Dot(v / sp) / sp
            if math.abs(ahead) < 0.5 then F.ahead = F.ahead and (F.ahead * 0.9 + ahead * 0.1) or ahead end
        end
        if active and SP.auto and not SP.manual and Util.hasClash(ball, now) then spamInstant() end
        if active and SP.method == "On ball" then
            local st = tracked[ball]
            if st and st.target == me then spamInstant() end
        end
        if active and (S.autoparry or S.triggerbot) then
            local st = tracked[ball]
            if st and st.target == me then
                local root = apRoot()
                if root then
                    if S.triggerbot then trigger(ball, st, now) else decide(ball, st, root, now, "feed") end
                end
            end
        end
        if now - F.since >= 30 then
            logp(("server ball feed: %.0f msgs/s, ahead of the physics ball by %s (Core.interp %.0fms)"):format(
                F.n / (now - F.since), F.ahead and ("%.0fms"):format(F.ahead * 1000) or "n/a (ball slow)", Core.interp * 1000))
            F.n, F.since = 0, now
        end
    end
    function Parry.feedUrs(n) Core.feed.urs = n end
    function Parry.feedCheck()
        local F = Core.feed
        if F.total == 0 then logp(("server ball feed: no messages on %d unreliable remote(s) yet -- try the game's Settings > Misc > Lag-Ball on"):format(F.urs)) end
    end
    function Parry.onBallAdded(ball)
        task.defer(function()
            if not active or not ball.Parent or not ball:GetAttribute('realBall') then return end
            local st = ballState(ball)
            if st.target == me then onRetarget(ball, st, me, clock_()) end
        end)
    end
    function Parry.ballFolders()
        local list = {}
        for _, name in ipairs({ "Balls", "TrainingBalls" }) do
            local f = Workspace:FindFirstChild(name)
            if f then list[#list + 1] = f end
        end
        return list
    end
    pcall(function()
        if isfile and isfile("BladeBall/echo.txt") and readfile("BladeBall/echo.txt") == "1" then Core.echo.forged_ok = true end
    end)
    function Parry.onAttempt(who)
        if who ~= nil and who ~= LocalPlayer.Character then return end
        local E, now = Core.echo, clock_()
        E.at, E.seen = now, E.seen + 1
        AP.onEcho(now)
        local aw = Core.await
        if not aw then return end
        Core.await = nil
        local rtt = now - aw.t
        if rtt < 0 or rtt > math.max(pingS(), AP.rtt()) * 2.5 + 0.12 then return end
        E.rtt = E.rtt and (E.rtt * 0.7 + rtt * 0.3) or rtt
        Lag.echo = E.rtt
        if aw.cap then aw.cap.taken, aw.cap.refused_row = (aw.cap.taken or 0) + 1, 0 end
        if not E.forged_ok then
            E.forged_ok = true
            logp(("the server answers remote parry attempts (%.0fms round trip): captures are checked on every parry from now on"):format(rtt * 1000))
            pcall(function()
                if makefolder and isfolder and not isfolder("BladeBall") then makefolder("BladeBall") end
                if writefile then writefile("BladeBall/echo.txt", "1") end
            end)
        end
    end
    function Core.refused(aw, now, waited)
        local cap, D = aw.cap, Core.diag
        D.refused = D.refused + 1
        if cap then
            cap.refused, cap.refused_row = (cap.refused or 0) + 1, (cap.refused_row or 0) + 1
            logp(("remote parry NOT taken by the server (no attempt answer in %.0fms): capture #%d, %d taken / %d refused"):format(
                waited * 1000, cap.id or 0, cap.taken or 0, cap.refused))
            if DBG.on then DBG.ev(("NOT TAKEN: no attempt answer in %.0fms"):format(waited * 1000)) end
            if Core.cap == cap then
                local never = (cap.taken or 0) == 0 and (cap.landed or 0) == 0
                if never and cap.alt_key and not cap.alt_tried then
                    cap.key, cap.alt_key, cap.alt_tried, cap.refused_row = cap.alt_key, cap.key, true, 0
                    logp("  trying this capture's second key (the sender's clock ticked before the hook read it)")
                elseif never or cap.refused_row >= 2 then
                    Core.cap, Core.misses = nil, 0
                    logp("  capture dropped: the server isn't taking it -- parry once to take a fresh one")
                    if Parry.onCaptureBad then task.defer(pcall, Parry.onCaptureBad) end
                end
            end
        end
        local st, ball = aw.st, aw.ball
        if st and ball and ball.Parent and st.target == me and not st.landed then
            st.parried, st.parry_until = false, 0
            G.until_t, Core.pending, Core.watch = 0, nil, nil
            if S.rescue_press then st.rescue = true end
            local root = apRoot()
            if root and S.autoparry and not S.triggerbot then decide(ball, st, root, now, "not taken") end
        end
    end
    function Parry.timingLines()
        local D, E, L = Core.diag, Core.echo, {}
        L[#L + 1] = ("parries: %d fired, %d landed, %d early, %d late, %d on time but not counted, %d not taken, %d rescued"):format(
            D.fired, D.landed, D.early, D.late, D.ontime, D.refused, D.rescued)
        local U, C = AP.cal.uses, AP.cal
        if #U > 0 then
            local o = table.clone(U)
            table.sort(o)
            L[#L + 1] = ("window: balls land %.0fms into the parry (median of %d, parry lasts %.0fms), correction %+.0fms"):format(
                o[math.ceil(#o * 0.5)] * 1000, #o, (parryWin() or 0.5) * 1000, C.bias * 1000)
        else
            L[#L + 1] = ("window: no landed parries measured yet, correction %+.0fms"):format(C.bias * 1000)
        end
        local r_lo, r_mid, r_hi = AP.reach(AP.kind())
        local N = AP.net
        L[#L + 1] = ("latency: ping %.0fms (%.0f-%.0f), reach %.0fms, smoothing %.0fms, parry round trip %s"):format(
            (N.med or 0) * 1000, (N.lo or 0) * 1000, (N.hi or 0) * 1000, r_mid * 1000, Pred.buf * 1000,
            (N.off_rem or N.off_key) and ("%+.0fms vs ping"):format((N.off_rem or N.off_key) * 1000) or "not measured")
        local cap = Core.cap
        L[#L + 1] = cap and ("capture #%d: %d taken, %d refused%s%s"):format(cap.id or 0, cap.taken or 0, cap.refused or 0,
                cap.alt_tried and ", on its second key" or "", E.forged_ok and "" or " (server answers not seen yet: can't be checked)")
            or "capture: none"
        return L
    end
    function Parry.onParrySuccess()
        DBG.ev("our parry LANDED")
        if Rec.on then Rec.line(("L|%d"):format(Rec.ms())) end
        Anim.onSuccess()
        local char = LocalPlayer.Character
        if not (char and char:IsDescendantOf(Workspace)) then return end
        G.until_t = 0
        local w = Core.watch
        Core.await = nil
        local D = Core.diag
        D.landed = D.landed + 1
        local now0 = clock_()
        local sh = AP.shot
        local use = sh and sh.echo and not sh.void and not sh.done and now0 - sh.echo or nil
        AP.onLanded(now0)
        if w then
            if w.cap then w.cap.landed = (w.cap.landed or 0) + 1 end
            local note = ""
            if use and sh.raw then
                note = (", %.0fms into the parry (planned %.0fms)"):format(use * 1000, (sh.raw + AP.cal.bias) * 1000)
                D.n = D.n + 1
            end
            logp(("  -> landed %.2fs after the parry (fired at %.0f studs%s)"):format(now0 - w.t, w.d0, note))
            if D.landed % 10 == 0 then for _, l in ipairs(Parry.timingLines()) do logp("  [timing] " .. l) end end
        end
        local firedBall = w and w.ball
        Core.watch = nil
        Core.pending, Core.misses = nil, 0
        local fst = firedBall and tracked[firedBall]
        if fst and fst.target == me and fst.pass_open and fst.parried then
            fst.landed = true
        else
            for _, st in pairs(tracked) do if st.target == me and st.pass_open and st.parried then st.landed = true end end
        end
        spamInstant()
        if S.fast_follow and S.autoparry and not S.triggerbot and firedBall then AP.followUp(firedBall) end
        if S.autoparry and not S.triggerbot then
            local root = apRoot()
            if root then
                local now = clock_()
                for ball, st in pairs(tracked) do
                    if ball ~= firedBall and st.target == me and ball.Parent and not st.landed then
                        decide(ball, st, root, now, "after a landed parry")
                    end
                end
            end
        end
    end
    function Util.parryAllWho(...)
        local n = select('#', ...)
        for i = 1, n do
            local a = select(i, ...)
            if typeof(a) == 'Instance' and a:IsA('Player') then return a.Name end
        end
        for i = 1, n do
            local a = select(i, ...)
            if typeof(a) == 'Instance' then
                local m = a:IsA('Model') and a or a:FindFirstAncestorOfClass('Model')
                if m and Players:FindFirstChild(m.Name) then return m.Name end
            elseif type(a) == 'string' and Players:FindFirstChild(a) then
                return a
            end
        end
        return nil
    end
    function Parry.onParryAll(...)
        local who, now = Util.parryAllWho(...), clock_()
        parryAll[#parryAll + 1] = { t = now, who = who }
        if #parryAll > 16 then table.remove(parryAll, 1) end
        if who and who ~= me and active then
            local reopened, r, their = false, getRoot(), charRoot(who)
            for ball, st in pairs(tracked) do
                local near = false
                if their and ball.Parent then
                    local spd = ballVel(ball).Magnitude
                    near = (their.Position - Core.ball_now(ball)).Magnitude <= Util.clashRange(spd) + spd * (pingS() + 0.1)
                end
                local sw = st.swaps[#st.swaps]
                local same = sw and sw.to == me and (sw.from == who or sw.from == nil) and now - sw.t < 0.35
                if r and st.target == me and not same and (st.landed or (st.parried and near)) and ball.Parent then
                    if ballVel(ball):Dot(r.Position - Core.ball_now(ball)) > 0 then
                        Util.openPass(st); reopened = true
                    else
                        st.reopen_until = now + 0.5
                    end
                end
            end
            if reopened then G.until_t = 0 end
            DBG.ev(("parry by %s%s"):format(who, reopened and "  -> ball coming back: new pass opened" or ""))
            if S.autoparry or S.triggerbot then
                local root = apRoot()
                if root then
                    for ball, st in pairs(tracked) do
                        if st.target == me and ball.Parent then
                            if S.triggerbot then trigger(ball, st, now) else decide(ball, st, root, now, "their parry") end
                        end
                    end
                end
            end
        end
        if AutoSpam.ball or SP.manual then spamInstant() end
    end
    function Parry.onNoobParry() task.wait(0.11); G.until_t = 0 end
    function Parry.onM1Stop(v) G.m1, G.m1_at = v and true or false, clock_() end

    function Parry.debugLines()
        local now = clock_()
        local c, R = DBG.counts, DBG.rates
        local span = now - c.since
        if span >= 1 then R.vel, R.feed = c.vel / span, c.feed / span; c.vel, c.feed, c.since = 0, 0, now end
        local L = {}
        local r_lo, r_mid, r_hi = AP.reach(AP.kind())
        L[#L + 1] = ("ping %.0fms  reach %.0f-%.0fms  smoothing %.0fms  correction %+.0fms"):format(pingMs(), r_lo * 1000,
            r_hi * 1000, Pred.buf * 1000, AP.cal.bias * 1000)
        local F = Core.feed
        L[#L + 1] = ("server feed %.0f/s (ahead %s)  velocity updates %.0f/s"):format(R.feed,
            F.ahead and ("%.0fms"):format(F.ahead * 1000) or "-", R.vel)
        local cap = Core.cap
        L[#L + 1] = cap and ("capture: yes, %s"):format(cap.verified and "real hash confirmed" or "hash not confirmed")
            or ("capture: none (hook %s)"):format(Parry.hookState())
        L[#L + 1] = gateOpen() and "parry gate: open" or ("parry gate: locked %.2fs"):format(math.max(G.until_t - now, 0))
        local onMe
        for _, b in ipairs(liveBalls()) do
            local st = tracked[b]
            if st and st.target == me then onMe = st; break end
        end
        L[#L + 1] = onMe and ("ball ON YOU, pass: %s"):format(onMe.landed and "landed" or (onMe.parried and "fired" or "open"))
            or "no ball on you"
        local e = DBG.eval
        if e.t and now - e.t < 1.5 then
            L[#L + 1] = ("check (%s%s): spd %.0f  d %.0f  heading %.2f"):format(e.via, e.feed and ", feed" or "", e.speed, e.dist, e.heading)
            L[#L + 1] = ("  lands %.2f / %.2f / %.2fs after a parry now  fires at %.2fs%s"):format(math.min(e.lo or 0, 9.99),
                math.min(e.mid or 0, 9.99), math.min(e.hi or 0, 9.99), e.lead or 0,
                e.k and ("  turn %s %.1f"):format(({ [1] = "prop", [2] = "rate", [3] = "ramp", [4] = "blend", [5] = "rate" })[e.model or 0] or "?", e.k) or "")
        end
        if DBG.block and now - DBG.block_at < 2 then L[#L + 1] = ("held: %s (%.1fs ago)"):format(DBG.block, now - DBG.block_at) end
        for _, l in ipairs(Parry.timingLines()) do L[#L + 1] = l end
        return L
    end
    function Parry.status()
        local lp, last = Core.last_parry, "none"
        if lp then
            last = ("%s, %.1fs ago"):format(lp.via or "?", clock_() - lp.t)
            if lp.info and lp.info.eta then last = last .. (" (eta %.2fs / lead %.2fs)"):format(math.min(lp.info.eta, 9.99), lp.info.lead or 0) end
        end
        local clash
        if not SP.auto then clash = "off"
        elseif clock_() < AutoSpam.active_until then clash = "SPAMMING " .. tostring(AutoSpam.reason)
        else clash = "watching for clashes" end
        if SP.auto and SP.adapt ~= "Off" then
            clash = clash .. "\n" .. SP.adapt .. ": " .. (Opp.info or "measuring (needs 3 returns each way)")
        end
        local manual = not SP.manual and "off" or (Pump.waiting and "waiting for a threat" or "spamming")
        return {
            armed = Core.cap and ("YES%s -- %d parries taken%s"):format(Core.cap.verified and " (real hash confirmed)" or "",
                    math.max(Core.cap.taken or 0, Core.cap.landed or 0),
                    (Core.cap.refused or 0) > 0 and (", %d refused"):format(Core.cap.refused) or "")
                or (Capture.mode == "Your press" and "NO -- parry once yourself" or "NO -- taking one at the next chance"),
            last = last, clash = clash, manual = manual, rate = SpamMeter.rate, ping = pingMs(),
            target = SP.rate_now(clock_()), speed_mode = SP.speed_mode,
            curve = S.random_curve and "Random each parry" or (Util.CURVE_NAMES[S.curve_mode] or "?"),
            detect = blocked() and "PAUSED (ability detected)" or "clear",
        }
    end

    function Parry.resolve()
        Alive = Alive or Workspace:FindFirstChild("Alive") or Workspace:WaitForChild("Alive", 5)
        Remotes = Remotes or ReplicatedStorage:FindFirstChild("Remotes") or ReplicatedStorage:WaitForChild("Remotes", 5)
        if type(FIRE_FN) ~= 'function' and Remotes then
            pcall(function() FIRE_FN = Remotes:FindFirstChild("ParrySuccess") and Remotes.ParrySuccess.FireServer end)
            if type(FIRE_FN) ~= 'function' then
                pcall(function()
                    for _, d in ipairs(Remotes:GetDescendants()) do
                        if d:IsA("RemoteEvent") then FIRE_FN = d.FireServer; break end
                    end
                end)
            end
        end
        return Remotes ~= nil and Alive ~= nil
    end
    function Parry.activate()
        active = Parry.resolve()
        return active
    end
    function Parry.deactivate()
        active = false
        pcall(unhook)
        for _, c in ipairs(ballConns) do pcall(function() c:Disconnect() end) end
        ballConns = {}
        for k in pairs(tracked) do tracked[k] = nil end
        Util.endClash("engine off")
        Pump.credit, Pump.on, Pump.waiting = 0, false, false
        if Core.pending then pcall(function() logp(Util.missVerdict(Core.watch) .. " [engine stopped]") end) end
        Core.pending, Core.misses, Core.watch = nil, 0, nil
        G.until_t, Capture.dry, Capture.since = 0, 0, nil
    end
    function Parry.spamParry()
        if not Parry.resolve() then return false end
        if S.parry_mode == "Keypress" and SP.mode == "Keypress" then return pressBlockKey() end
        if Core.cap and send(true) == "sent" then Anim.spamBlock(); return true end
        return keyParry(Core.cap == nil)
    end
    function Parry.rehook()
        pcall(unhook)
        Core.cap, Core.pending, Core.misses = nil, nil, 0
        tokCache.cap = nil
        Capture.dry, Capture.last_press = 0, -math.huge
        Capture.since = canParryNow() and (clock_() - 1) or nil
        logp("rehook: capture dropped -- taking a fresh one at the next safe moment (" .. capMethod() .. ")")
        return active
    end
    function Parry.rehookSource()
        Core.fn_failed, Util.gcFails = nil, 0
        GC.dispatcher, GC.fn, GC.kind = nil, nil, nil
        if Core.cap and Core.cap.gc then Core.cap = nil end
        if Core.cap then Parry.rehook() end
    end
    function Parry.gameSwing()
        if clock_() - Core.last_send_at < 0.5 then return end
        gateStart()
    end
    function Parry.remotes() return Remotes end
    function Parry.spamRate() return SpamMeter.rate end
    function Parry.isMe(name) return name == me end
end

local Library
local StatusHook, UiTick

local Flight = { path = "BladeBall/rewrite_log.txt", started = false }
function Flight.write(line)
    pcall(function()
        if not Flight.started then
            Flight.started = true
            if makefolder and isfolder and not isfolder("BladeBall") then makefolder("BladeBall") end
            if writefile then writefile(Flight.path, ("==== %s session %s\n"):format(SCRIPT_VERSION, os.date("%Y-%m-%d %H:%M:%S"))) end
        end
        if appendfile then appendfile(Flight.path, ("[%s +%6.1fs] %s\n"):format(os.date("%H:%M:%S"), clock_() - LOAD_T, tostring(line))) end
    end)
end
Parry.onLog = Flight.write
featureLog = Flight.write

local Engine = { users = {}, conns = {}, watch = {}, running = false, armed = false, status_at = 0, tick_at = 0, sleep_tok = nil }
local function econnect(signal, fn)
    local c = signal:Connect(function(...)
        if not isLive() then return end
        fn(...)
    end)
    Engine.conns[#Engine.conns + 1] = c
end
function Engine.start()
    if not Parry.activate() then
        if Library then Library:Notify({ Title = "Blade Ball", Description = "Couldn't find the game's Remotes / Alive.", Time = 4 }) end
        return false
    end
    Engine.running = true
    local R = Parry.remotes()
    pcall(function() econnect(R.ParrySuccess.OnClientEvent, Parry.onParrySuccess) end)
    pcall(function() econnect(R.ParrySuccessAll.OnClientEvent, Parry.onParryAll) end)
    pcall(function() econnect(R.ParryAttempt.OnClientEvent, function() Parry.onAttempt(nil) end) end)
    pcall(function() econnect(R.ParryAttemptAll.OnClientEvent, function(_, char) if char ~= nil then Parry.onAttempt(char) end end) end)
    pcall(function() econnect(R.NoobParryHappened.OnClientEvent, Parry.onNoobParry) end)
    pcall(function() econnect(R.M1Stop.Event, Parry.onM1Stop) end)
    econnect(UserInputService.InputBegan, Parry.onInput)
    for _, folder in ipairs(Parry.ballFolders()) do econnect(folder.ChildAdded, Parry.onBallAdded) end
    pcall(function()
        local idx = ReplicatedStorage:FindFirstChild("Packages") and ReplicatedStorage.Packages:FindFirstChild("_Index")
        local pkg = idx and idx:FindFirstChild("sleitnick_net@0.1.0")
        local net = pkg and pkg:FindFirstChild("net")
        if not net then return end
        local n = 0
        for _, r in ipairs(net:GetChildren()) do
            if r.ClassName == "UnreliableRemoteEvent" then econnect(r.OnClientEvent, Parry.onBallFeed); n = n + 1 end
        end
        Parry.feedUrs(n)
        task.delay(20, function() if Engine.running then pcall(Parry.feedCheck) end end)
    end)
    local function watchAnimator(char)
        task.spawn(function()
            local hum = char:WaitForChild("Humanoid", 10)
            local animator = hum and hum:WaitForChild("Animator", 10)
            if not animator or not Engine.running then return end
            econnect(animator.AnimationPlayed, function(track)
                if Anim.isGamePress(track) then Parry.gameSwing(); pcall(Parry.learnBind) end
            end)
        end)
    end
    if LocalPlayer.Character then watchAnimator(LocalPlayer.Character) end
    econnect(LocalPlayer.CharacterAdded, function(char) Anim.reset(); watchAnimator(char) end)
    econnect(RunService.PreSimulation, function(dt) Parry.frame(dt, 1) end)
    pcall(function() econnect(RunService.PostSimulation, function() Parry.frame(nil, 2) end) end)
    pcall(function() econnect(RunService.PreAnimation, function() Parry.frame(nil, 4) end) end)
    econnect(RunService.Heartbeat, function()
        local now = clock_()
        if UiTick and now - Engine.tick_at > 0.1 then Engine.tick_at = now; pcall(UiTick, Parry.spamRate()) end
        if StatusHook and now - Engine.status_at > 0.25 then Engine.status_at = now; pcall(StatusHook, Parry.status()) end
    end)
    pcall(function() econnect(RunService.PreRender, function() Parry.frame(nil, 3) end) end)
    Engine.running = true
    return true
end
function Engine.stop()
    for _, c in ipairs(Engine.conns) do pcall(function() c:Disconnect() end) end
    Engine.conns = {}
    pcall(Parry.deactivate)
    Engine.running = false
    if UiTick then pcall(UiTick, 0) end
    if StatusHook then pcall(StatusHook, nil, Engine.armed) end
end

local function inPlay()
    local char = LocalPlayer.Character
    if not char or not char.Parent then return false end
    local alive = Workspace:FindFirstChild("Alive")
    if alive and char.Parent == alive then return true end
    if LocalPlayer:GetAttribute("LobbyParry") then return true end
    if LocalPlayer:GetAttribute("LobbyTraining") then
        local dead = Workspace:FindFirstChild("Dead")
        if dead and char.Parent == dead then return true end
    end
    return false
end
Stagger.round_check = inPlay
do
    task.spawn(function()
        local last = nil
        while isLive() do
            local inr = inPlay()
            if inr ~= last then
                last = inr
                for _, f in pairs(Features) do
                    if f.round_only and (f.want or f.on) then pcall(function() f:setEnabled(f.want) end) end
                end
            end
            task.wait(0.4)
        end
    end)
end
local function wconnect(signal, fn)
    local c = signal:Connect(function(...)
        if not isLive() then return end
        fn(...)
    end)
    Engine.watch[#Engine.watch + 1] = c
end
local function reevaluate()
    if not Engine.armed then return end
    if inPlay() then
        Engine.sleep_tok = nil
        if not Engine.running then
            if Engine.start() then Flight.write("engine AWAKE (in a round / training / lobby parry)") end
        end
    elseif Engine.running and not Engine.sleep_tok then
        local tok = {}
        Engine.sleep_tok = tok
        task.delay(1.5, function()
            if Engine.sleep_tok ~= tok then return end
            Engine.sleep_tok = nil
            if Engine.armed and Engine.running and not inPlay() then
                Engine.stop()
                Flight.write("engine ASLEEP (lobby) -- no loops, no remote listeners; hook: " .. Parry.hookState())
            end
        end)
    end
end
function Engine.arm()
    if Engine.armed then return end
    Engine.armed = true
    local tok = {}
    Engine.poll_tok = tok
    task.spawn(function()
        while Engine.armed and Engine.poll_tok == tok and isLive() do
            pcall(reevaluate)
            task.wait(0.4)
        end
    end)
    Flight.write("parry/spam feature on -- engine " .. (inPlay() and "waking" or "asleep until a round"))
    reevaluate()
    if not Engine.running and StatusHook then pcall(StatusHook, nil, true) end
end
function Engine.disarm()
    if not Engine.armed then return end
    Engine.armed, Engine.sleep_tok, Engine.poll_tok = false, nil, nil
    for _, c in ipairs(Engine.watch) do pcall(function() c:Disconnect() end) end
    Engine.watch = {}
    if Engine.running then Engine.stop() end
    if StatusHook then pcall(StatusHook, nil, false) end
    Flight.write("all parry/spam features off -- engine off; hook: " .. Parry.hookState())
end
Engine.pending = {}
function Engine.want(name, on)
    Engine.pending[name] = on and true or false
    if on and Stagger.active() then
        Stagger.push("engine:" .. name, name, function() Engine.want_now(name, Engine.pending[name]) end)
        return
    end
    Engine.want_now(name, on)
end
function Engine.want_now(name, on)
    if (Engine.users[name] ~= nil) ~= (on and true or false) then Flight.write(("%s %s"):format(name, on and "ON" or "OFF")) end
    Engine.users[name] = on and true or nil
    if next(Engine.users) ~= nil then Engine.arm() else Engine.disarm() end
end

do
    local exec = "?"
    pcall(function() exec = table.concat({ identifyexecutor() }, " ") end)
    Flight.write(("loaded | executor %s | place %s"):format(exec, tostring(game.PlaceId)))
    if Stagger.delay > 0 then
        Flight.write(("load stagger: config features start %ds after load, %ds apart (getgenv().BBStagger = seconds, 0 = off)"):format(Stagger.delay, Stagger.gap))
    end
    pcall(function()
        local GuiService = cloneref(game:GetService("GuiService"))
        Flight.kick_conn = GuiService.ErrorMessageChanged:Connect(function(msg)
            if not isLive() then return end
            local on = {}
            for name, f in pairs(Features) do if f.on then on[#on + 1] = name end end
            for name in pairs(Engine.users) do on[#on + 1] = name end
            table.sort(on)
            Flight.write(("!!!! KICK / ERROR: %s"):format(tostring(msg)))
            Flight.write(("     %.1fs after load | on: %s | engine %s | hook %s"):format(clock_() - LOAD_T,
                #on > 0 and table.concat(on, ", ") or "NOTHING", Engine.running and "awake" or "asleep", Parry.hookState()))
        end)
    end)
end

if getgenv().BBStop == 1 then Flight.write("BBStop 1: stopped after the core (no UI)"); return end

local Orb = {}
do
    local SP, TweenService = Parry.SP, cloneref(game:GetService("TweenService"))
    local W, H, PAD = 172, 58, 6
    local THUMB = H - PAD * 2
    local C = {
        track_off = Color3.fromRGB(22, 23, 29), track_on = Color3.fromRGB(10, 32, 26),
        stroke = Color3.fromRGB(255, 255, 255),
        g1 = Color3.fromRGB(0, 232, 140), g2 = Color3.fromRGB(0, 186, 255),
        thumb_off = Color3.fromRGB(58, 60, 72), thumb_on = Color3.fromRGB(246, 255, 251),
        icon_off = Color3.fromRGB(205, 208, 220), icon_on = Color3.fromRGB(0, 150, 95),
        text = Color3.fromRGB(238, 240, 246), dim = Color3.fromRGB(148, 152, 168),
    }
    local gui, root, track, fill, grad, thumb, ring, bar, notch, textbox, title, sub
    local pressing, dragging = false, false
    local pressInput, pressPos, startAbs = nil, nil, nil
    local pressConns, painted, lastRate = {}, nil, 0
    local function tween(obj, props, t)
        TweenService:Create(obj, TweenInfo.new(t or 0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), props):Play()
    end
    local function corner(obj, r) local c = Instance.new("UICorner"); c.CornerRadius = r or UDim.new(1, 0); c.Parent = obj; return c end
    local function setSpam(on) SP.manual = on and true or false end
    local function dropPress()
        for _, c in ipairs(pressConns) do pcall(function() c:Disconnect() end) end
        pressConns = {}
    end
    local function paint(rate)
        if not track then return end
        if rate then lastRate = rate end
        local on = SP.manual
        local state = not on and "off" or (Parry.spamWaiting() and "wait" or "on")
        if state ~= painted then
            painted = state
            tween(thumb, {
                Position = on and UDim2.fromOffset(W - PAD - THUMB, PAD) or UDim2.fromOffset(PAD, PAD),
                BackgroundColor3 = on and C.thumb_on or C.thumb_off,
            })
            tween(fill, { BackgroundTransparency = state == "on" and 0.05 or (state == "wait" and 0.55 or 1) })
            tween(track, { BackgroundColor3 = on and C.track_on or C.track_off })
            tween(textbox, { Position = on and UDim2.fromOffset(PAD * 3, 0) or UDim2.fromOffset(THUMB + PAD * 3, 0) })
            local ic = on and C.icon_on or C.icon_off
            tween(ring, { Color = ic }); tween(bar, { BackgroundColor3 = ic })
            tween(notch, { BackgroundColor3 = on and C.thumb_on or C.thumb_off })
        end
        if state == "off" then sub.Text, sub.TextColor3 = "tap to start", C.dim
        elseif state == "wait" then sub.Text, sub.TextColor3 = "ready", C.dim
        else sub.Text, sub.TextColor3 = (math.floor(lastRate + 0.5) .. "/s"), C.g1 end
        if state == "on" then grad.Offset = Vector2.new(math.sin(clock_() * 3) * 0.3, 0) end
    end
    function Orb.tick(rate) paint(rate) end
    local function releasePress()
        pressing = false
        dropPress()
        if dragging then dragging = false
        else
            setSpam(not SP.manual)
            root.Size = UDim2.fromOffset(W * 0.96, H * 0.96)
            tween(root, { Size = UDim2.fromOffset(W, H) }, 0.25)
        end
        paint()
    end
    function Orb.show()
        if gui or not touchUI then return end
        gui = Instance.new("ScreenGui")
        gui.Name = randName(); gui.ResetOnSpawn = false; gui.IgnoreGuiInset = true
        gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling; gui.DisplayOrder = 9999
        root = Instance.new("Frame")
        root.Size = UDim2.fromOffset(W, H); root.AnchorPoint = Vector2.new(0.5, 0.5)
        root.Position = UDim2.new(1, -(W / 2 + 18), 0.62, 0); root.BackgroundTransparency = 1
        root.Parent = gui
        for i, a in ipairs({ 0.82, 0.9 }) do
            local sh = Instance.new("Frame")
            sh.Size = UDim2.new(1, i * 6, 1, i * 6); sh.AnchorPoint = Vector2.new(0.5, 0.5)
            sh.Position = UDim2.new(0.5, 0, 0.5, 3); sh.BackgroundColor3 = Color3.new(0, 0, 0)
            sh.BackgroundTransparency = a; sh.ZIndex = 0; sh.Parent = root; corner(sh)
        end
        track = Instance.new("TextButton")
        track.Name = "Track"; track.Text = ""; track.AutoButtonColor = false
        track.Size = UDim2.fromScale(1, 1); track.BackgroundColor3 = C.track_off; track.ZIndex = 1
        track.Parent = root; corner(track)
        local st = Instance.new("UIStroke"); st.Color = C.stroke; st.Transparency = 0.86; st.Thickness = 1.2
        st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border; st.Parent = track
        fill = Instance.new("Frame")
        fill.Size = UDim2.fromScale(1, 1); fill.BackgroundColor3 = Color3.new(1, 1, 1); fill.BackgroundTransparency = 1
        fill.ZIndex = 2; fill.Active = false; fill.Parent = track; corner(fill)
        grad = Instance.new("UIGradient"); grad.Color = ColorSequence.new(C.g1, C.g2); grad.Parent = fill
        textbox = Instance.new("Frame")
        textbox.Size = UDim2.fromOffset(W - THUMB - PAD * 5, H); textbox.Position = UDim2.fromOffset(THUMB + PAD * 3, 0)
        textbox.BackgroundTransparency = 1; textbox.ZIndex = 3; textbox.Parent = track
        title = Instance.new("TextLabel")
        title.BackgroundTransparency = 1; title.Size = UDim2.new(1, 0, 0, 20); title.Position = UDim2.new(0, 0, 0.5, -18)
        title.Font = Enum.Font.GothamBlack; title.TextSize = 16; title.Text = "SPAM"; title.TextColor3 = C.text
        title.TextXAlignment = Enum.TextXAlignment.Left; title.ZIndex = 3; title.Parent = textbox
        sub = Instance.new("TextLabel")
        sub.BackgroundTransparency = 1; sub.Size = UDim2.new(1, 0, 0, 16); sub.Position = UDim2.new(0, 0, 0.5, 2)
        sub.Font = Enum.Font.GothamMedium; sub.TextSize = 12; sub.Text = "tap to start"; sub.TextColor3 = C.dim
        sub.TextXAlignment = Enum.TextXAlignment.Left; sub.ZIndex = 3; sub.Parent = textbox
        thumb = Instance.new("Frame")
        thumb.Size = UDim2.fromOffset(THUMB, THUMB); thumb.Position = UDim2.fromOffset(PAD, PAD)
        thumb.BackgroundColor3 = C.thumb_off; thumb.ZIndex = 4; thumb.Active = false; thumb.Parent = track; corner(thumb)
        local icon = Instance.new("Frame")
        icon.Size = UDim2.fromOffset(18, 18); icon.AnchorPoint = Vector2.new(0.5, 0.5); icon.Position = UDim2.fromScale(0.5, 0.52)
        icon.BackgroundTransparency = 1; icon.ZIndex = 5; icon.Parent = thumb; corner(icon)
        ring = Instance.new("UIStroke"); ring.Thickness = 2.4; ring.Color = C.icon_off; ring.Parent = icon
        notch = Instance.new("Frame")
        notch.Size = UDim2.fromOffset(8, 6); notch.AnchorPoint = Vector2.new(0.5, 0.5); notch.Position = UDim2.new(0.5, 0, 0, -1)
        notch.BackgroundColor3 = C.thumb_off; notch.BorderSizePixel = 0; notch.ZIndex = 6; notch.Parent = icon
        bar = Instance.new("Frame")
        bar.Size = UDim2.fromOffset(2.6, 10); bar.AnchorPoint = Vector2.new(0.5, 0); bar.Position = UDim2.new(0.5, 0, 0, -3)
        bar.BackgroundColor3 = C.icon_off; bar.BorderSizePixel = 0; bar.ZIndex = 7; bar.Parent = icon; corner(bar)
        track.InputBegan:Connect(function(input)
            local t = input.UserInputType
            if t ~= Enum.UserInputType.Touch and t ~= Enum.UserInputType.MouseButton1 then return end
            if pressing then return end
            pressing, dragging = true, false
            pressInput, pressPos = input, input.Position
            startAbs = root.AbsolutePosition + root.AbsoluteSize * 0.5
            pressConns[#pressConns + 1] = UserInputService.InputChanged:Connect(function(i)
                if not pressing then return end
                if i ~= pressInput and i.UserInputType ~= Enum.UserInputType.MouseMovement then return end
                local d = i.Position - pressPos
                if not dragging and Vector2.new(d.X, d.Y).Magnitude > 14 then dragging = true end
                if dragging then root.Position = UDim2.fromOffset(startAbs.X + d.X, startAbs.Y + d.Y) end
            end)
            pressConns[#pressConns + 1] = UserInputService.InputEnded:Connect(function(i)
                if not pressing then return end
                if i == pressInput or i.UserInputType == Enum.UserInputType.MouseButton1 then releasePress() end
            end)
        end)
        hideGui(gui)
        painted = nil
        paint()
    end
    function Orb.hide()
        dropPress()
        pressing, dragging = false, false
        setSpam(false)
        if gui then pcall(function() gui:Destroy() end) end
        gui, root, track = nil, nil, nil
        painted = nil
    end
end

do
    local fn = loadstring(game:HttpGet("https://raw.githubusercontent.com/iamdookie1/Ui3/main/Ui.lua"))
    local function quiet(...)
        local t = {}
        for i = 1, select("#", ...) do t[i] = tostring((select(i, ...))) end
        pcall(Flight.write, "ui (kept off the console): " .. table.concat(t, " "))
    end
    pcall(function() setfenv(fn, setmetatable({ warn = quiet, print = quiet }, { __index = getfenv(fn) })) end)
    Library = fn()
end
if getgenv().BBStop == 2 then Flight.write("BBStop 2: stopped after loading the menu library (no window)"); return end
local Options, Toggles = Library.Options, Library.Toggles
local S, SP, Det = Parry.S, Parry.SP, Parry.Det
local function Notify(title, text, time) pcall(function() Library:Notify({ Title = title, Description = text, Time = time or 3 }) end) end

Gui.Window = Library:CreateWindow({
    Title = "Blade Ball",
    Footer = "version: " .. SCRIPT_VERSION,
    Icon = "swords",
    Center = true,
    AutoShow = true,
    Resizable = true,
    ToggleKeybind = Enum.KeyCode.LeftControl,
})

Gui.Tabs = {
    Parry = Gui.Window:AddTab("Auto Parry", "swords", "Auto parry, triggerbot, curves, abilities"),
    Detection = Gui.Window:AddTab("Detection", "shield-alert", "Pause parrying during enemy abilities"),
    Spam = Gui.Window:AddTab("Spam", "zap", "Manual and auto spam"),
    Player = Gui.Window:AddTab("Player", "user", "Avatar, cosmetics, movement"),
    Visuals = Gui.Window:AddTab("Visuals", "eye", "Overlays and ESP"),
    Orbit = Gui.Window:AddTab("Orbit", "orbit", "Circle a point you can walk, or the ball"),
    Misc = Gui.Window:AddTab("Misc", "wrench", "Skin changer and extras"),
    UI = Gui.Window:AddTab("UI", "layout-dashboard", "Restyle the game's own menus"),
    Debug = Gui.Window:AddTab("Debug", "bug", "On-screen debug overlay"),
}

Gui.AP = Gui.Tabs.Parry:AddLeftGroupbox("Auto Parry", "swords")
Gui.AP:AddToggle("AutoParry", {
    Text = "Auto parry", Default = false,
    Tooltip = "Parries every ball sent at you, curves included. Predicts when the ball lands (your real ping, the ball's measured curve) and times the parry inside its window; it corrects itself from the server's answers.",
    Callback = function(v) S.autoparry = v; Engine.want("autoparry", v) end,
}):AddKeyPicker("AutoParryKey", { Default = "None", Mode = "Toggle", SyncToggleState = true, Text = "Auto parry" })
Gui.AP:AddToggle("Triggerbot", {
    Text = "Triggerbot", Default = false,
    Tooltip = "Parries the instant the ball turns to you, at any distance. Overrides auto parry's timing while on.",
    Callback = function(v) S.triggerbot = v; Engine.want("triggerbot", v) end,
}):AddKeyPicker("TriggerbotKey", { Default = "None", Mode = "Toggle", SyncToggleState = true, Text = "Triggerbot" })
Gui.AP:AddDropdown("ParryMode", {
    Values = { "Remote", "Keypress" }, Default = "Remote", Text = "Parry mode",
    Tooltip = "Remote: the captured parry, forged (curve and target options work). Keypress: presses block.",
    Callback = function(v) S.parry_mode = v end,
})
Gui.AP:AddToggle("ParryAnimation", {
    Text = "Parry animation", Default = true,
    Tooltip = "Plays your sword's block swing on remote parries.",
    Callback = function(v) Anim.enabled = v end,
})
Gui.AP:AddToggle("UnlockFPS", {
    Text = "Unlock FPS", Default = true,
    Tooltip = "Frame cap 240: auto parry checks the ball 4 times a frame, so more frames = more checks.",
    Callback = function(v)
        local function apply() pcall(function() if type(setfpscap) == "function" then setfpscap(v and 240 or 60) end end) end
        if v and Stagger.active() then Stagger.push("fps", "Unlock FPS", apply) else apply() end
    end,
})

Gui.APS = Gui.Tabs.Parry:AddRightGroupbox("Timing", "sliders-horizontal")
Gui.APS:AddSlider("Accuracy", {
    Text = "Accuracy", Default = 50, Min = 1, Max = 100, Rounding = 0,
    Tooltip = "How close to the ball the parry goes up. 100 = just before it lands (a safety margin that is never under 3 studs of the ball's travel or twice your ping jitter). 1 = early in the parry, the most room for lag spikes. A curve the prediction isn't sure about waits for the last safe moment at any setting.",
    Callback = function(v) S.accuracy_base = v; Parry.roll() end,
})
Gui.APS:AddToggle("SmartTiming", {
    Text = "Smart timing (ignores Accuracy)", Default = false,
    Tooltip = "Picks the safest moment for every ball by itself (early in the window, room for lag spikes). Accuracy and Randomize do nothing while this is on.",
    Callback = function(v) S.smart_timing = v end,
})
Gui.APS:AddToggle("RandomAccuracy", { Text = "Randomize accuracy", Default = false, Callback = function(v) S.random_accuracy = v; Parry.roll() end })
Gui.APS:AddSlider("RandomAccuracyAmount", {
    Text = "Randomize amount", Default = 10, Min = 0, Max = 50, Rounding = 0, Suffix = " +/-",
    Callback = function(v) S.random_accuracy_amount = v; Parry.roll() end,
})

Gui.AIM = Gui.Tabs.Parry:AddRightGroupbox("Aim & Curve", "spline")
Gui.AIM:AddDropdown("TargetMode", {
    Values = Parry.targetNames, Default = "Cursor", Text = "Target mode",
    Callback = function(v) Parry.setTargetMode(v) end,
})
Gui.AIM:AddDropdown("TargetMethod", {
    Values = { "Angle", "Ray distance", "Weighted", "Screen" }, Default = "Angle", Text = "Aim method (Camera / Cursor)",
    Tooltip = "How Camera and Cursor pick who you're aiming at. Angle: smallest angle off your view (best all-round). Ray distance: whoever your aim line passes closest to, in studs. Weighted: angle, leaning toward nearer players (crowds). Screen: pixel distance on screen (the old way).",
    Callback = function(v) S.target_method = v end,
})
Gui.AIM:AddDropdown("CurveMode", {
    Values = Parry.curveNames, Default = "Camera", Text = "Curve mode", Searchable = true,
    Tooltip = "The direction sent with every parry (auto parry, triggerbot and spam).",
    Callback = function(v) Parry.setCurveMode(v) end,
})
Gui.AIM:AddToggle("RandomCurve", { Text = "Random curve each parry", Default = false, Callback = function(v) S.random_curve = v end })
function Mods.cycleCurve(dir)
    local names = Parry.curveNames
    local idx = (S.curve_mode - 1 + dir) % #names + 1
    pcall(function() Options.CurveMode:SetValue(names[idx]) end)
    Notify("Curve", names[idx], 1)
end
Gui.AIM:AddLabel("Next curve"):AddKeyPicker("NextCurveKey", {
    Default = "None", Mode = "Toggle", Text = "Next curve", Callback = function() Mods.cycleCurve(1) end,
})
Gui.AIM:AddLabel("Previous curve"):AddKeyPicker("PrevCurveKey", {
    Default = "None", Mode = "Toggle", Text = "Previous curve", Callback = function() Mods.cycleCurve(-1) end,
})

Gui.CAP = Gui.Tabs.Parry:AddLeftGroupbox("Capture", "key-round")
Gui.CapLabel = Gui.CAP:AddLabel("Capture: off (turn on auto parry or spam)", true)
Gui.CAP:AddLabel("Parry once yourself: the hook reads that real parry (the real hash only, never the game's decoys) and auto parry takes over. A notification says when it has it.", true)
Gui.CAP:AddDropdown("ParrySource", {
    Values = { "Hook (forge)", "Game function", "Game handler only", "Game PRY only" }, Default = "Game function", Text = "Parry source",
    Tooltip = "Game function: runs the game's own parry, found by itself: first its key-press handler (exactly what pressing your Parry key runs: animation, timing report and input report included), then PRY. Nothing is captured or forged, so it survives the game changing its packet. The handler uses your camera and cursor for aim; the curve mode still applies. Hook (forge): the old way, reads one real parry and forges the rest. Switching takes effect on the next parry.",
    Callback = function(v)
        S.parry_source = v
        Parry.rehookSource()
    end,
})
Gui.CAP:AddToggle("OneParryCapture", {
    Text = "One-parry capture", Default = true,
    Tooltip = "Catches your first parry every time: also hooks FireServer while there's no capture (the game sends half its parries that way). That path only takes the game's real hash. Off = namecall only, which can take a few parries.",
    Callback = function(v) S.one_parry_capture = v end,
})
Gui.CAP:AddButton({ Text = "Spy on the parry packet (10s)", Tooltip = "Press this, then parry 3-5 times yourself within 10 seconds (in a match, with players around). It records every remote the game fires (name, class, each argument's type and value) to BladeBall/parry_spy.txt and the clipboard: send me that file when the hook stops catching parries.",
    Func = function()
        if Parry.spyStart(10) then Notify("Parry spy", "Recording for 10s: parry 3-5 times yourself now.", 4)
        else Notify("Parry spy", "Already recording.", 2) end
    end })
Parry.onSpyDone = function(n) Notify("Parry spy", ("Done: %d remote calls saved to BladeBall/parry_spy.txt and copied."):format(n), 6) end
Gui.CAP:AddButton({ Text = "Find parry remote (no press)", Tooltip = "Asks the game's own Net module for every remote by plain name and reads its cache; the hashed RemoteEvent left over with no listener is the parry remote. Saves BladeBall/remote_hunt.txt and copies it.",
    Func = function()
        local started = Parry.findRemote(function(r, n)
            if r then Notify("Remote hunt", "Parry remote: " .. r.Name:sub(1, 16) .. "... (saved to remote_hunt.txt)", 8)
            else Notify("Remote hunt", ("%d candidates with no listener -- see BladeBall/remote_hunt.txt"):format(n or 0), 8) end
        end)
        Notify("Remote hunt", started and "Looking..." or "Already running.", 3)
    end })
Gui.CAP:AddButton({ Text = "Replay test: keep next parry's signature", Tooltip = "Hooks once and keeps the signature of the next parry the game sends (press Parry yourself once), then unhooks.",
    Func = function()
        if Parry.replayArm() then Notify("Replay test", "Armed: parry once yourself now.", 4)
        else Notify("Replay test", "Already armed, or no hook available.", 3) end
    end })
Parry.onReplayCaught = function(sig, hooked, total)
    if sig then Notify("Replay test", "Signature kept (" .. sig:sub(1, 8) .. "...). Use 'Replay test: fire'.", 5)
    else Notify("Replay test", ("Gave up: %d hooks up, saw %d FireServer calls, none was the parry."):format(hooked or 0, total or 0), 8) end
end
Gui.CAP:AddButton({ Text = "Replay test: fire (same signature)", Tooltip = "Sends the kept signature again with the counter +1, fresh server time, and a payload rebuilt from your camera, the players and your mouse. Watch whether the ball is parried.",
    Func = function()
        local ok, err = Parry.replayFire()
        Notify("Replay test", ok and "Sent." or ("Not sent: " .. tostring(err)), 3)
    end })
Gui.CAP:AddButton({ Text = "Signer hunt (20s) - parry once", Tooltip = "Hooks the functions inside the game's parry code, waits for a real parry (press Parry yourself once, or let auto parry fire), and keeps the function that returns the signed packet string. From then on the script calls it itself to sign its own parries. Needs a match with a ball. Saves BladeBall/signer_hunt.txt and copies it: send that file if it says 'not found'.",
    Func = function()
        local ok, err = Parry.signerHunt(20, function(found, remote)
            Notify("Signer hunt", found and (remote and "Signer found and remote caught: Remote parry now signs itself." or "Signer found but the remote wasn't caught - run it again.") or "No signer found - see BladeBall/signer_hunt.txt", 8)
        end)
        Notify("Signer hunt", ok and "Hooked. Parry once now." or ("Not started: " .. tostring(err)), 5)
    end })
Gui.CAP:AddButton({ Text = "Key hunt (collect strings)", Tooltip = "Follows the parry function's own upvalues and constants (no memory scan, no hooks) and saves every string, buffer and large number it finds there to BladeBall/key_hunt.txt (a few seconds). Used offline to test which one keys the parry signature. Run it once in a match, then send the file with a parry spy recording.",
    Func = function()
        if Parry.keyHunt(function(n) Notify("Key hunt", ("Done: %d strings saved to BladeBall/key_hunt.txt"):format(n), 6) end) then
            Notify("Key hunt", "Collecting, a few seconds...", 3)
        else Notify("Key hunt", "Already running, or the parry function / getupvalues is not available.", 3) end
    end })
Gui.CAP:AddToggle("RescuePress", {
    Text = "Rescue press", Default = true,
    Tooltip = "When the server doesn't answer a remote parry (a bad capture: the swing plays, nothing is parried), that ball is parried with a real F press instead, and a dropped capture is retaken on that press.",
    Callback = function(v) S.rescue_press = v end,
})
Gui.CAPTURE_MODES = { ["Your press"] = "Your press", ["Auto parry"] = "Auto parry", ["Spam"] = "Spam", ["Safe press"] = "Auto press" }
Gui.CAP:AddDropdown("AutoCaptureMode", {
    Values = { "Your press", "Auto parry", "Spam", "Safe press" }, Default = "Your press", Text = "Auto capture",
    Tooltip = "Your press: parry once yourself. Auto parry: auto parry presses F itself (a real parry) until the remote is read. Spam: presses F every 0.1s in a round / training until it's read. Safe press: one press when no ball is near. Presses use keypress (F), only while Roblox is focused.",
    Callback = function(v) Parry.Capture.mode = Gui.CAPTURE_MODES[v] or "Your press" end,
})
Parry.onCaptureBad = function()
    Notify("Capture dropped", "The server wasn't taking its parries. Parry once to take a fresh one.", 5)
end
Parry.onCapture = function(cap)
    Notify("Parry remote captured", (cap.verified and "Real parry hash confirmed" or "Captured (couldn't read the game's real hash to confirm it)")
        .. (cap.exact and ", key exact -- auto parry is armed." or ". Key read from the hook's clock: if parries only animate, press Rehook."), 4)
end
Gui.CAP:AddButton({
    Text = "Rehook",
    Tooltip = "Drop the capture and take a fresh one. Use it if parries stop landing.",
    Func = function()
        if Parry.rehook() then
            Notify("Rehook", "Capture dropped -- taking a fresh one.", 3)
        else
            Notify("Rehook", "Capture dropped. Turn on Auto parry or spam to take a fresh one.", 4)
        end
    end,
})

Gui.PP = Gui.Tabs.Parry:AddLeftGroupbox("Pre-parry", "fast-forward")
Gui.PP:AddToggle("PreParry", {
    Text = "Pre-parry", Default = false,
    Tooltip = "Parries ahead of a return your ping can't react to. It reads every hit's first direction to learn how each player hits (straight dots or curves, and how hard), simulates their next return to you with the curve physics it learned from the session's balls, and only parries ahead when that catches clearly more of their returns than waiting and reacting. Any range in a 1v1; in a crowd only within Pre-parry range and when you're their likely target (can waste a parry there).",
    Callback = function(v) S.preparry = v end,
})
Gui.PP:AddSlider("PreParryRange", {
    Text = "Pre-parry range", Default = 30, Min = 8, Max = 80, Rounding = 0, Suffix = " studs",
    Callback = function(v) S.preparry_range = v end,
})
Gui.PP:AddToggle("DotProtect", {
    Text = "Dot protection", Default = true,
    Tooltip = "Pre-parry for anyone within 20 studs, on by default: a point-blank dot lands before your ping lets you react. Same rules as pre-parry: only when parrying ahead catches more of that player's returns (their real dots and curves) than reacting would.",
    Callback = function(v) S.dot_protect = v end,
})
Gui.PP:AddToggle("FastFollowUp", {
    Text = "Close & fast follow-up", Default = false,
    Tooltip = "Off by default. When your parry lands and the player you sent it to is so close at this speed that their return would reach you before your ping lets you see it, presses once more right away (one press per hit, not spam). Only with Auto parry on; skipped when auto spam has the clash, during ability holds, and in a crowd unless you're their likely target. Can waste a parry if they hold it or send it wide.",
    Callback = function(v) S.fast_follow = v end,
})
Gui.PP:AddToggle("HighPingPreParry", {
    Text = "Auto pre-parry in 1v1", Default = true,
    Tooltip = "In a 1v1 the ball can only come back to you, so pre-parry runs by itself. It only fires when parrying ahead catches more returns than reacting, so at low ping it rarely does. Off = only the Pre-parry toggle does it.",
    Callback = function(v) S.hp_preparry = v end,
})

Gui.AB = Gui.Tabs.Parry:AddLeftGroupbox("Abilities", "sparkles")
Gui.AB:AddToggle("AutoAbility", {
    Text = "Auto ability", Default = false,
    Tooltip = "Parry with your ability when it's ready and is a parry ability (Raging/Calming Deflection, Rapture, Aerodynamic Slash, Fracture, Death Slash).",
    Callback = function(v) S.auto_ability = v end,
})
Gui.AB:AddToggle("CooldownProtection", {
    Text = "Cooldown protection", Default = false,
    Tooltip = "Use Raging/Calming Deflection or Rapture as the parry when they're ready.",
    Callback = function(v) S.cooldown_protection = v end,
})

local function getRemotes() return ReplicatedStorage:FindFirstChild("Remotes") end

Mods.DetInfinity = Feature("DetInfinity")
Mods.DetInfinity.round_only = true
function Mods.DetInfinity.start()
    local R = getRemotes()
    if R and R:FindFirstChild("InfinityBall") then
        Mods.DetInfinity:connect(R.InfinityBall.OnClientEvent, function(ball, on)
            if typeof(ball) == "Instance" then Det.inf[ball] = on and (clock_() + 15) or nil end
        end)
    end
end
function Mods.DetInfinity.stop() table.clear(Det.inf) end

Mods.DetDeathSlash = Feature("DetDeathSlash")
Mods.DetDeathSlash.round_only = true
function Mods.DetDeathSlash.start()
    local R = getRemotes()
    if R and R:FindFirstChild("DeathBall") then
        Mods.DetDeathSlash:connect(R.DeathBall.OnClientEvent, function(ball, on)
            if typeof(ball) == "Instance" then Det.death[ball] = on and (clock_() + 8) or nil end
        end)
    end
end
function Mods.DetDeathSlash.stop() table.clear(Det.death) end

Mods.DetTimeHole = Feature("DetTimeHole")
Mods.DetTimeHole.round_only = true
function Mods.DetTimeHole.start()
    Det.timehole_on = true
    local R = getRemotes()
    if R and R:FindFirstChild("TimeHoleHoldBall") then
        Mods.DetTimeHole:connect(R.TimeHoleHoldBall.OnClientEvent, function(ball, on)
            if typeof(ball) == "Instance" then Det.th_hold[ball] = on and (clock_() + 15) or nil end
        end)
    end
end
function Mods.DetTimeHole.stop() Det.timehole_on = false; table.clear(Det.th_hold) end

Mods.Slashes = { delay = 0.05, max = 36, count = 0, looping = false }
Mods.DetSlashes = Feature("DetSlashes")
Mods.DetSlashes.round_only = true
function Mods.runSlashes()
    if Mods.Slashes.looping or not Det.slashes then return end
    Mods.Slashes.looping = true
    local token = Mods.DetSlashes._token
    task.spawn(function()
        local sent = 0
        while Mods.DetSlashes:alive(token) and Det.slashes and sent < Mods.Slashes.max and LocalPlayer.Character do
            Parry.spamParry()
            sent = sent + 1
            task.wait(Mods.Slashes.delay)
        end
        Mods.Slashes.looping = false
    end)
end
function Mods.watchFury(char)
    if not char then return end
    local function update()
        local on = char:GetAttribute("FuryCatch") and true or false
        if on and not Det.slashes then Det.slashes, Mods.Slashes.count = true, 0; Mods.runSlashes()
        elseif not on and Det.slashes then Det.slashes = false; pcall(Parry.evaluateNow, "slashes over") end
    end
    Mods.DetSlashes:connect(char:GetAttributeChangedSignal("FuryCatch"), update)
    update()
end
function Mods.DetSlashes.start()
    Mods.watchFury(LocalPlayer.Character)
    Mods.DetSlashes:connect(LocalPlayer.CharacterAdded, function(char) Det.slashes = false; Mods.watchFury(char) end)
end
function Mods.DetSlashes.stop() Det.slashes, Mods.Slashes.count, Mods.Slashes.looping = false, 0, false end

Mods.DetPhantom = Feature("DetPhantom")
Mods.DetPhantom.round_only = true
function Mods.DetPhantom.start()
    local runtime = Workspace:FindFirstChild("Runtime")
    if not runtime then return end
    Mods.DetPhantom:connect(runtime.ChildAdded, function(obj)
        if obj.Name ~= "maxTransmission" and obj.Name ~= "transmissionpart" then return end
        local weld = obj:FindFirstChildWhichIsA("WeldConstraint")
        local root = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
        if not weld or not root or weld.Part1 ~= root then return end
        local ball = Parry.mainBall()
        pcall(function() weld:Destroy() end)
        if not ball then return end
        local watch
        watch = RunService.RenderStepped:Connect(function()
            local hl = ball:GetAttribute("highlighted")
            if hl == true then
                Parry.resolve(); Parry.abilityPress()
                Det.phantom_until = clock_() + 1
            elseif hl == false then
                watch:Disconnect()
            end
        end)
        task.delay(3, function() if watch and watch.Connected then watch:Disconnect() end end)
    end)
end
function Mods.DetPhantom.stop() Det.phantom_until = 0 end

local DL = Gui.Tabs.Detection:AddLeftGroupbox("Abilities", "shield-alert")
DL:AddToggle("DetInfinity", { Text = "Infinity detection", Default = false, Callback = function(v) Mods.DetInfinity:setEnabled(v) end })
DL:AddToggle("DetDeathSlash", { Text = "Death Slash detection", Default = false, Callback = function(v) Mods.DetDeathSlash:setEnabled(v) end })
DL:AddToggle("DetTimeHole", { Text = "Time Hole detection", Default = false, Callback = function(v) Mods.DetTimeHole:setEnabled(v) end })
DL:AddToggle("DetPhantom", { Text = "Anti-Phantom [BETA]", Default = false, Callback = function(v) Mods.DetPhantom:setEnabled(v) end })
Gui.DR = Gui.Tabs.Detection:AddRightGroupbox("Slashes Of Fury", "swords")
Gui.DR:AddToggle("DetSlashes", { Text = "Slashes detection", Default = false, Callback = function(v) Mods.DetSlashes:setEnabled(v) end })
Gui.DR:AddSlider("SlashesDelay", { Text = "Parry delay", Default = 0.05, Min = 0.05, Max = 0.25, Rounding = 2, Suffix = "s", Callback = function(v) Mods.Slashes.delay = v end })
Gui.DR:AddSlider("SlashesMax", { Text = "Max parry count", Default = 36, Min = 1, Max = 100, Rounding = 0, Callback = function(v) Mods.Slashes.max = v end })

Gui.MS = Gui.Tabs.Spam:AddLeftGroupbox("Manual Spam", "zap")
Gui.MS:AddToggle("ManualSpam", {
    Text = touchUI and "Manual spam (show switch)" or "Manual spam", Default = false,
    Tooltip = touchUI and "Shows the spam switch: tap it to turn spam on/off, drag to move it."
        or "Press the key (E by default) to turn spam on, press again to turn it off.",
    Callback = function(v)
        if touchUI then
            if v then Orb.show() else Orb.hide() end
        else
            SP.manual = v
        end
        Engine.want("manualspam", v)
    end,
}):AddKeyPicker("ManualSpamKey", { Default = "E", Mode = "Toggle", SyncToggleState = not touchUI, Text = "Manual spam" })
Gui.MS:AddToggle("SpamAnimation", {
    Text = "Spam animation", Default = true,
    Tooltip = "Plays the block swing with spam the way a real held key looks: block, success swing, block -- never restarted every parry.",
    Callback = function(v) Anim.spam = v end,
})
Gui.MS:AddToggle("SmartStop", {
    Text = "Smart stop", Default = true,
    Tooltip = "Only spams while a ball is on you, close to you, or heading at you -- stops by itself the rest of the time.",
    Callback = function(v) SP.smart = v end,
})
Gui.MS:AddDropdown("SpamMode", {
    Values = { "Remote", "Keypress" }, Default = "Remote", Text = "Mode",
    Callback = function(v) SP.mode = v end,
})
Gui.MS:AddDropdown("SpamMethod", {
    Values = { "Fixed rate", "Per frame", "Ping adaptive", "On ball" }, Default = "Fixed rate", Text = "Method",
    Tooltip = "Fixed rate: exactly the Speed. Per frame: one a frame (your FPS). Ping adaptive: the Speed, capped at 12 per round trip so high ping doesn't clog. On ball: the Speed only while a ball is on you, plus one instantly on each server update of it.",
    Callback = function(v) SP.method = v end,
})
Gui.SPAM_SPEEDS = {}
for r = 50, 1000, 50 do Gui.SPAM_SPEEDS[#Gui.SPAM_SPEEDS + 1] = r .. "/s" end
Gui.MS:AddDropdown("SpamSpeed", {
    Values = Gui.SPAM_SPEEDS, Default = "700/s", Text = "Speed",
    Tooltip = "Parries a second for manual and auto spam, held exactly at this rate at any FPS.",
    Callback = function(v) SP.speed_mode = v end,
})
Gui.MS:AddToggle("SpamPerFrame", {
    Text = "Per frame", Default = false,
    Tooltip = "Fire a set number of parries every frame (your FPS x Count a second) instead of the timing below.",
    Callback = function(v) SP.per_frame = v end,
})
Gui.MS:AddSlider("SpamPerFrameCount", {
    Text = "Per frame count", Default = 1, Min = 1, Max = 20, Rounding = 0,
    Tooltip = "Parries each frame while Per frame is on.",
    Callback = function(v) SP.per_frame_count = v end,
})
Gui.MS:AddDropdown("SpamTiming", {
    Values = { "Per second", "Every X ms" }, Default = "Per second", Text = "Timing",
    Tooltip = "Per second: the Speed above. Every X ms: one parry every Interval ms. Ignored while Per frame is on.",
    Callback = function(v) SP.timing = v end,
})
Gui.MS:AddInput("SpamIntervalMs", {
    Text = "Interval (ms)", Default = "2", Numeric = true, Finished = true, Placeholder = "e.g. 2",
    Tooltip = "Milliseconds between parries for Every X ms (0.5 - 1000). 2 ms = 500/s, 1 ms = 1000/s.",
    Callback = function(v)
        local n = tonumber(v)
        if n then SP.interval_ms = math.clamp(n, 0.5, 1000) end
    end,
})
Gui.MS:AddToggle("SpamHighSpeedFix", {
    Text = "High speed fix", Default = false,
    Tooltip = "Very fast balls are decided in server ticks (~60 a second): more than a couple of parries per tick just queue. While the ball is at least High speed at, every spam mode is paced to Sends per tick x 60/s, evenly, so every tick still gets one.",
    Callback = function(v) SP.hs_fix = v end,
})
Gui.MS:AddSlider("SpamHighSpeedAt", {
    Text = "High speed at", Default = 400, Min = 150, Max = 1500, Rounding = 0, Suffix = " sps",
    Callback = function(v) SP.hs_speed = v end,
})
Gui.MS:AddSlider("SpamHighSpeedPerTick", {
    Text = "Sends per tick", Default = 2, Min = 1, Max = 6, Rounding = 0,
    Tooltip = "Parries per server tick while the high speed fix is pacing (2 = 120/s).",
    Callback = function(v) SP.hs_per_tick = v end,
})
Gui.SpamRateLabel = Gui.MS:AddLabel("Actual: 0/s", true)

Gui.AS = Gui.Tabs.Spam:AddRightGroupbox("Auto Spam", "activity")
Gui.AS:AddToggle("AutoSpam", {
    Text = "Auto spam", Default = false,
    Tooltip = "Spams through clashes and stops the moment the exchange is over.",
    Callback = function(v) SP.auto = v; Engine.want("autospam", v) end,
}):AddKeyPicker("AutoSpamKey", { Default = "None", Mode = "Toggle", SyncToggleState = true, Text = "Auto spam" })
Gui.AS:AddDropdown("AutoSpamRate", {
    Values = { "Smart", "Spam speed" }, Default = "Smart", Text = "Rate",
    Tooltip = "Smart: one parry on every ball update and every frame step (about 4 a frame) plus one the instant the ball is hit either way, and only while a parry sent now could still be up when the ball returns. Spam speed: the manual spam Speed.",
    Callback = function(v) SP.auto_rate = v end,
})
Gui.AS:AddDropdown("SpamAdapt", {
    Values = { "Off", "Outspam", "Match" }, Default = "Off", Text = "Speed vs them",
    Tooltip = "Starts at your Spam speed (Manual Spam tab) and watches the clash: how fast they send the ball back once it reaches them against how fast you do, over the last 10s. Outspam: raises your rate until you return it faster than they do, never lowers it (kept for that player). Match: follows their speed, up or down. Both use your Spam speed as the starting rate instead of Smart.",
    Callback = function(v) SP.adapt = v; Parry.Opp.reset(nil) end,
})
Gui.AS:AddToggle("PredictiveClash", {
    Text = "Predictive start", Default = true,
    Tooltip = "Start as you send the ball to a close player whose return would be too fast to react to.",
    Callback = function(v) SP.predictive = v end,
})
Gui.AS:AddSlider("ClashSensitivity", {
    Text = "Sensitivity", Default = 1.3, Min = 0.6, Max = 2.5, Rounding = 2,
    Tooltip = "Higher = calls a clash sooner. Lower = only very fast exchanges.",
    Callback = function(v) SP.sensitivity = v end,
})
Gui.AS:AddSlider("ClashRangeBonus", {
    Text = "Clash range", Default = 0, Min = -10, Max = 30, Rounding = 0, Suffix = " studs",
    Callback = function(v) SP.range_bonus = v end,
})
Gui.AS:AddSlider("ClashHold", {
    Text = "Hold", Default = 0.15, Min = 0, Max = 0.5, Rounding = 2, Suffix = "s",
    Tooltip = "Keeps spamming this long once the clash fades (hard stops still end it at once).",
    Callback = function(v) SP.hold = v end,
})
Gui.ClashLabel = Gui.AS:AddLabel("Status: off", true)

Mods.Avatar = { target = "", original = nil }
Mods.AvatarChanger = Feature("AvatarChanger")
do
    local function strip(char)
        for _, obj in ipairs(char:GetChildren()) do
            if obj:IsA("Accessory") or obj:IsA("Accoutrement") or obj:IsA("Shirt") or obj:IsA("Pants")
                or obj:IsA("BodyColors") or obj:IsA("CharacterMesh") or obj:IsA("ShirtGraphic") then obj:Destroy() end
        end
    end
    local function saveOrig()
        if Mods.Avatar.original then return end
        local char = LocalPlayer.Character; if not char then return end
        local o, head = { Accessories = {}, CharacterMeshes = {} }, char:FindFirstChild("Head")
        if head then
            local face = head:FindFirstChildOfClass("Decal"); if face then o.Face = face.Texture end
            local hm = head:FindFirstChildOfClass("SpecialMesh"); if hm then o.HeadMesh = hm:Clone() end
        end
        local shirt = char:FindFirstChildOfClass("Shirt"); if shirt then o.Shirt = shirt.ShirtTemplate end
        local pants = char:FindFirstChildOfClass("Pants"); if pants then o.Pants = pants.PantsTemplate end
        local bc = char:FindFirstChildOfClass("BodyColors")
        if bc then
            o.BodyColors = { HeadColor3 = bc.HeadColor3, LeftArmColor3 = bc.LeftArmColor3, RightArmColor3 = bc.RightArmColor3,
                LeftLegColor3 = bc.LeftLegColor3, RightLegColor3 = bc.RightLegColor3, TorsoColor3 = bc.TorsoColor3 }
        end
        for _, obj in ipairs(char:GetChildren()) do
            if obj:IsA("Accessory") or obj:IsA("Accoutrement") then o.Accessories[#o.Accessories + 1] = obj:Clone()
            elseif obj:IsA("CharacterMesh") then o.CharacterMeshes[#o.CharacterMeshes + 1] = obj:Clone() end
        end
        Mods.Avatar.original = o
    end
    local function restore()
        local char, o = LocalPlayer.Character, Mods.Avatar.original
        if not char or not o then return end
        pcall(function()
            strip(char)
            local head = char:FindFirstChild("Head")
            if head then
                local face = head:FindFirstChildOfClass("Decal"); if face then face:Destroy() end
                if o.Face then local f = Instance.new("Decal"); f.Name = "face"; f.Texture = o.Face; f.Parent = head end
                local hm = head:FindFirstChildOfClass("SpecialMesh"); if hm then hm:Destroy() end
                if o.HeadMesh then o.HeadMesh:Clone().Parent = head end
            end
            if o.Shirt then local s = Instance.new("Shirt"); s.Name = "Shirt"; s.ShirtTemplate = o.Shirt; s.Parent = char end
            if o.Pants then local p = Instance.new("Pants"); p.Name = "Pants"; p.PantsTemplate = o.Pants; p.Parent = char end
            if o.BodyColors then local bc = Instance.new("BodyColors"); for k, v in pairs(o.BodyColors) do bc[k] = v end; bc.Parent = char end
            for _, m in ipairs(o.CharacterMeshes) do m:Clone().Parent = char end
            for _, a in ipairs(o.Accessories) do a:Clone().Parent = char end
        end)
    end
    local function attach(char, acc)
        local handle = acc:FindFirstChild("Handle")
        if not handle or not handle:IsA("BasePart") then return end
        local accAtt = handle:FindFirstChildOfClass("Attachment")
        local charAtt
        if accAtt then
            for _, part in ipairs(char:GetChildren()) do
                if part:IsA("BasePart") then charAtt = part:FindFirstChild(accAtt.Name); if charAtt then break end end
            end
        end
        local part = charAtt and charAtt.Parent or char:FindFirstChild("Head")
        if not part then acc.Parent = char; return end
        acc.Parent = char; handle.CanCollide = false; handle.Anchored = false
        local weld = Instance.new("Weld"); weld.Name = "AccessoryWeld"; weld.Part0 = handle; weld.Part1 = part
        if charAtt and charAtt:IsA("Attachment") and accAtt then
            handle.CFrame = part.CFrame * charAtt.CFrame * accAtt.CFrame:Inverse()
            weld.C0, weld.C1 = accAtt.CFrame, charAtt.CFrame
        else
            handle.CFrame = part.CFrame * CFrame.new(0, 0.6, 0)
            weld.C0, weld.C1 = CFrame.new(0, 0.6, 0), CFrame.new()
        end
        weld.Parent = handle
    end
    local function apply(userId)
        local char = LocalPlayer.Character; if not char then return false end
        local ok, model = pcall(function() return Players:CreateHumanoidModelFromUserId(userId) end)
        if not ok or not model then return false end
        pcall(function()
            strip(char)
            local head, mhead = char:FindFirstChild("Head"), model:FindFirstChild("Head")
            if head and mhead then
                local face = head:FindFirstChildOfClass("Decal"); if face then face:Destroy() end
                local mface = mhead:FindFirstChildOfClass("Decal"); if mface then mface:Clone().Parent = head end
                local hm, mm = head:FindFirstChildOfClass("SpecialMesh"), mhead:FindFirstChildOfClass("SpecialMesh")
                if hm then hm:Destroy() end
                if mm then mm:Clone().Parent = head end
                head.Size = mhead.Size; head.Color = mhead.Color
            end
            for _, obj in ipairs(model:GetChildren()) do
                if obj:IsA("Shirt") or obj:IsA("Pants") or obj:IsA("BodyColors") or obj:IsA("ShirtGraphic") or obj:IsA("CharacterMesh") then
                    obj:Clone().Parent = char
                elseif obj:IsA("Accessory") or obj:IsA("Accoutrement") then
                    pcall(attach, char, obj:Clone())
                end
            end
            model:Destroy()
        end)
        return true
    end
    local function resolveId(value)
        if value == nil or value == "" then return nil end
        local id = tonumber(value); if id then return id end
        local ok, r = pcall(function() return Players:GetUserIdFromNameAsync(value) end)
        return ok and r or nil
    end
    function Mods.AvatarChanger.start()
        local token = Mods.AvatarChanger._token
        task.spawn(function()
            local id = resolveId(Mods.Avatar.target)
            if not Mods.AvatarChanger:alive(token) then return end
            if not id then Notify("Avatar Changer", "Invalid username or id", 3); return end
            saveOrig()
            if apply(id) then Notify("Avatar Changer", "Appearance changed", 3) end
            Mods.AvatarChanger:connect(LocalPlayer.CharacterAdded, function()
                task.wait(1)
                if Mods.AvatarChanger:alive(token) then apply(id) end
            end)
        end)
    end
    function Mods.AvatarChanger.stop() restore() end
end

Gui.AVC = Gui.Tabs.Player:AddLeftGroupbox("Avatar Changer", "user")
Gui.AVC:AddInput("AvatarTarget", { Text = "Target", Placeholder = "Username or user id", Default = "", Finished = true,
    Callback = function(t) Mods.Avatar.target = t end })
Gui.AVC:AddToggle("AvatarChanger", { Text = "Avatar changer", Default = false, Callback = function(v) Mods.AvatarChanger:setEnabled(v) end })

Mods.headlessOrig = setmetatable({}, { __mode = "k" })
function Mods.setHeadless(char, on)
    local head = char and char:FindFirstChild("Head"); if not head then return end
    head.Transparency = on and 1 or 0
    for _, child in head:GetChildren() do
        if child:IsA("Decal") or child.Name == "face" then child.Transparency = on and 1 or 0
        elseif child:IsA("SpecialMesh") or child:IsA("DataModelMesh") then
            if on and Mods.headlessOrig[child] == nil then
                Mods.headlessOrig[child] = child.Scale; child.Scale = Vector3.new(0, 0, 0)
            elseif not on and Mods.headlessOrig[child] ~= nil then
                child.Scale = Mods.headlessOrig[child]; Mods.headlessOrig[child] = nil
            end
        end
    end
end
Mods.korbloxMesh = setmetatable({}, { __mode = "k" })
function Mods.setKorblox(char, on)
    local leg = char and char:FindFirstChild("Right Leg"); if not leg then return end
    if on then
        local mine = Mods.korbloxMesh[leg]
        if mine and mine.Parent == leg then return end
        for _, v in leg:GetChildren() do if v:IsA("SpecialMesh") then v:Destroy() end end
        local m = Instance.new("SpecialMesh"); m.Name = "Mesh"; Mods.korbloxMesh[leg] = m
        m.MeshId = "rbxassetid://902942096"; m.TextureId = "rbxassetid://902843398"
        m.Offset = Vector3.new(0, 0.7, 0); m.Parent = leg
    else
        for _, v in leg:GetChildren() do if v:IsA("SpecialMesh") then v:Destroy() end end
    end
end
Mods.Headless = Feature("Headless")
function Mods.Headless.start()
    pcall(Mods.setHeadless, LocalPlayer.Character, true)
    Mods.Headless:connect(LocalPlayer.CharacterAdded, function(c) task.wait(0.5); if Mods.Headless.on then pcall(Mods.setHeadless, c, true) end end)
end
function Mods.Headless.stop() pcall(Mods.setHeadless, LocalPlayer.Character, false) end
Mods.Korblox = Feature("Korblox")
function Mods.Korblox.start()
    pcall(Mods.setKorblox, LocalPlayer.Character, true)
    Mods.Korblox:connect(LocalPlayer.CharacterAdded, function(c) task.wait(0.5); if Mods.Korblox.on then pcall(Mods.setKorblox, c, true) end end)
end
function Mods.Korblox.stop() pcall(Mods.setKorblox, LocalPlayer.Character, false) end

Gui.HK = Gui.Tabs.Player:AddRightGroupbox("Cosmetics", "shirt")
Gui.HK:AddToggle("Headless", { Text = "Headless", Default = false, Callback = function(v) Mods.Headless:setEnabled(v) end })
Gui.HK:AddToggle("Korblox", { Text = "Korblox", Default = false, Callback = function(v) Mods.Korblox:setEnabled(v) end })

Mods.AutoJump = Feature("AutoJump")
Mods.AutoJump.round_only = true
do
    local lastGrounded = false
    function Mods.AutoJump.start()
        lastGrounded = false
        Mods.AutoJump:connect(RunService.Heartbeat, function()
            local char = LocalPlayer.Character
            local hum = char and char:FindFirstChildOfClass("Humanoid")
            if not hum then return end
            local grounded = hum.FloorMaterial ~= Enum.Material.Air
            if grounded and not lastGrounded then hum:ChangeState(Enum.HumanoidStateType.Jumping) end
            lastGrounded = grounded
        end)
    end
end
Gui.MV = Gui.Tabs.Player:AddRightGroupbox("Movement", "footprints")
Gui.MV:AddToggle("AutoJump", {
    Text = "Auto jump", Default = false,
    Callback = function(v) Mods.AutoJump:setEnabled(v) end,
}):AddKeyPicker("AutoJumpKey", { Default = "J", Mode = "Toggle", SyncToggleState = true, Text = "Auto jump" })

Mods.OrbitCfg = { Center = "Yourself", Shape = "Circle", Radius = 8, Speed = 0.5, Clockwise = false, Height = 0,
    Walk = 1, Face = false, Bob = false, BobAmp = 25, BobMode = "Range", BobRange = 30 }
function Mods.orbitCtx()
    local char = LocalPlayer.Character
    if not char or not char.Parent then return nil end
    local alive = Workspace:FindFirstChild("Alive")
    if alive and char.Parent == alive then return "match" end
    if LocalPlayer:GetAttribute("LobbyTraining") then
        local dead = Workspace:FindFirstChild("Dead")
        if dead and char.Parent == dead then return "training" end
    end
    return nil
end
function Mods.orbitBall(ctx)
    local folder = Workspace:FindFirstChild(ctx == "training" and "TrainingBalls" or "Balls")
    if not folder then return nil end
    local first
    for _, b in ipairs(folder:GetChildren()) do
        if b:IsA("BasePart") and (ctx == "training" or b:GetAttribute("realBall")) then
            if b:GetAttribute("target") == LocalPlayer.Name then return b end
            first = first or b
        end
    end
    return first
end
function Mods.shapePt(shape, t)
    if shape == "Ellipse" then return math.cos(t), math.sin(t) * 0.5 end
    if shape == "Figure 8" then return math.sin(t), math.sin(t) * math.cos(t) end
    if shape == "Flower" then local r = math.cos(3 * t); return r * math.cos(t), r * math.sin(t) end
    local n, inner
    if shape == "Triangle" then n = 3 elseif shape == "Square" then n = 4 elseif shape == "Hexagon" then n = 6
    elseif shape == "Star" then n, inner = 10, 0.45 else return math.cos(t), math.sin(t) end
    local u = (t / (2 * math.pi)) * n
    local i0 = math.floor(u)
    local f = u - i0
    local function vert(k)
        local a, r = 2 * math.pi * (k % n) / n - math.pi / 2, (inner and k % 2 == 1) and inner or 1
        return math.cos(a) * r, math.sin(a) * r
    end
    local x1, z1 = vert(i0)
    local x2, z2 = vert(i0 + 1)
    return x1 + (x2 - x1) * f, z1 + (z2 - z1) * f
end
Mods.Bob = { flip = false, base = nil, last = nil, avoid_p = nil }
function Mods.Bob.vel(b)
    local z = b:FindFirstChild("zoomies")
    return z and z.VectorVelocity or b.AssemblyLinearVelocity
end
function Mods.Bob.dodge(ctx, home, dt)
    local b = Mods.orbitBall(ctx)
    if not b or b:GetAttribute("target") ~= LocalPlayer.Name then return nil end
    local v = Mods.Bob.vel(b)
    local speed, to = v.Magnitude, home - b.Position
    local dist, step = to.Magnitude, speed * math.max(dt, 1 / 60)
    if dist > 15 + speed * 0.35 then return nil end
    local range = math.max(Mods.OrbitCfg.BobRange, step * 1.5 + 6)
    local dir = speed > 1 and v / speed or (dist > 0.01 and -to / dist or Vector3.yAxis)
    local off = to - dir * to:Dot(dir)
    if off.Magnitude < 0.5 then
        off = dir:Cross(Vector3.yAxis)
        if off.Magnitude < 0.5 then off = Vector3.xAxis end
    end
    local n = off.Unit
    if n.Y < 0 then n = Vector3.new(n.X, -n.Y, n.Z) end
    if dist > 0.01 then n = (n + (to / dist) * 0.25).Unit end
    return n * range, dist <= step * 3 + 10
end
function Mods.Bob.delta(ctx, home, dt)
    if not Mods.OrbitCfg.Bob then Mods.Bob.flip = false; return Vector3.zero end
    Mods.Bob.flip = not Mods.Bob.flip
    if Mods.OrbitCfg.BobMode ~= "Range" then return Mods.Bob.flip and Vector3.new(0, Mods.OrbitCfg.BobAmp, 0) or Vector3.zero end
    local d, close = Mods.Bob.dodge(ctx, home, dt)
    if not d then return Mods.Bob.flip and Vector3.new(0, Mods.OrbitCfg.BobRange, 0) or Vector3.zero end
    return (Mods.Bob.flip or close) and d or Vector3.zero
end
function Mods.Bob.avoid(ctx, anchor, r)
    local b = Mods.orbitBall(ctx)
    if not b then Mods.Bob.avoid_p = nil; return anchor end
    local bp, v = b.Position, Mods.Bob.vel(b)
    local function score(p)
        local s = math.huge
        for i = 0, 3 do
            local q = bp + v * (i * 0.1)
            s = math.min(s, Vector3.new(p.X - q.X, 0, p.Z - q.Z).Magnitude)
        end
        return s
    end
    local best, bestS = anchor, score(anchor)
    for i = 0, 23 do
        local a = i * math.pi / 12
        local p = anchor + Vector3.new(math.cos(a) * r, 0, math.sin(a) * r)
        local sc = score(p)
        if sc > bestS then best, bestS = p, sc end
    end
    local old = Mods.Bob.avoid_p
    if old and (Vector3.new(old.X - anchor.X, 0, old.Z - anchor.Z)).Magnitude <= r + 0.01 and score(old) >= bestS - 2 then
        best = old
    end
    Mods.Bob.avoid_p = best
    return best
end
Mods.Orbit = Feature("Orbit")
Mods.SemiImmortal = Feature("SemiImmortal")
Mods.orbitSaved = { hum = nil, autorotate = nil }
function Mods.camReset()
    local h = Mods.orbitSaved.hum
    if h then
        pcall(function() h.CameraOffset = Vector3.zero end)
        if Mods.orbitSaved.autorotate ~= nil then pcall(function() h.AutoRotate = Mods.orbitSaved.autorotate end) end
    end
    Mods.orbitSaved.hum, Mods.orbitSaved.autorotate = nil, nil
end
function Mods.camHold(hum)
    if Mods.orbitSaved.hum ~= hum then
        Mods.camReset()
        Mods.orbitSaved.hum, Mods.orbitSaved.autorotate = hum, hum.AutoRotate
        hum.AutoRotate = false
    end
end
do
    local anchor, angle, charSeen = nil, 0, nil
    local function step(dt)
        local ctx, char = Mods.orbitCtx(), LocalPlayer.Character
        local hrp, hum = char and char:FindFirstChild("HumanoidRootPart"), char and char:FindFirstChildOfClass("Humanoid")
        if not ctx or not hrp or not hum or hum.Health <= 0 then anchor, Mods.Bob.base, Mods.Bob.last = nil, nil, nil; Mods.camReset(); return end
        if char ~= charSeen then charSeen, anchor, Mods.Bob.base, Mods.Bob.last = char, nil, nil, nil end
        local r = Mods.OrbitCfg.Radius
        local center, selfMode
        if Mods.OrbitCfg.Center == "Ball" then
            local b = Mods.orbitBall(ctx)
            if not b then anchor = nil; Mods.camReset(); return end
            center, anchor = b.Position, nil
        else
            selfMode = true
            if not anchor or (Vector3.new(anchor.X, 0, anchor.Z) - Vector3.new(hrp.Position.X, 0, hrp.Position.Z)).Magnitude > r * 2 + 40 then
                anchor = hrp.Position
            end
            local md = hum.MoveDirection
            if md.Magnitude > 0.01 then
                anchor = anchor + Vector3.new(md.X, 0, md.Z).Unit * hum.WalkSpeed * Mods.OrbitCfg.Walk * dt
            end
            center = anchor
        end
        angle = (angle + Mods.OrbitCfg.Speed * 2 * math.pi * (Mods.OrbitCfg.Clockwise and -1 or 1) * dt) % (2 * math.pi)
        local ox, oz = Mods.shapePt(Mods.OrbitCfg.Shape, angle)
        local hover = Mods.OrbitCfg.Height ~= 0
        local baseY
        if hover then
            baseY = center.Y + Mods.OrbitCfg.Height
        elseif Mods.OrbitCfg.Bob then
            Mods.Bob.base = Mods.Bob.base or hrp.Position.Y
            baseY = Mods.Bob.base
        else
            Mods.Bob.base = nil
            baseY = hrp.Position.Y
        end
        local home
        if Mods.OrbitCfg.Center == "Avoid ball" then
            local a = Mods.Bob.avoid(ctx, center, r)
            home = Vector3.new(a.X, baseY, a.Z)
        else
            home = Vector3.new(center.X + ox * r, baseY, center.Z + oz * r)
        end
        local off = Mods.Bob.delta(ctx, home, dt)
        Mods.Bob.last = off
        local pos = home + off
        local rot = Mods.OrbitCfg.Face and CFrame.lookAt(pos, Vector3.new(center.X, pos.Y, center.Z)).Rotation or hrp.CFrame.Rotation
        Mods.camHold(hum)
        hrp.CFrame = CFrame.new(pos) * rot
        local v = hrp.AssemblyLinearVelocity
        hrp.AssemblyLinearVelocity = Vector3.new(0, (hover or Mods.OrbitCfg.Bob) and 0 or v.Y, 0)
        local focus = selfMode and Vector3.new(center.X, baseY, center.Z) or home
        hum.CameraOffset = hrp.CFrame:VectorToObjectSpace(focus - hrp.Position)
    end
    function Mods.Orbit.start()
        anchor, charSeen, Mods.Bob.base = nil, nil, nil
        local tok = Mods.Orbit._token
        task.spawn(function()
            local last = os.clock()
            while Mods.Orbit:alive(tok) do
                local now = os.clock()
                local dt = math.min(now - last, 0.1)
                last = now
                pcall(step, dt)
                task.wait()
            end
        end)
    end
    function Mods.Orbit.stop() anchor, Mods.Bob.base, Mods.Bob.avoid_p = nil, nil, nil; Mods.camReset() end
end
function Mods.SemiImmortal.start()
    local tok = Mods.SemiImmortal._token
    Mods.Bob.base, Mods.Bob.last = nil, nil
    task.spawn(function()
        local lastT = os.clock()
        while Mods.SemiImmortal:alive(tok) do
            local now = os.clock()
            local dt = math.min(now - lastT, 0.1)
            lastT = now
            pcall(function()
                if Mods.Orbit.on then return end
                local char = LocalPlayer.Character
                local hrp, hum = char and char:FindFirstChild("HumanoidRootPart"), char and char:FindFirstChildOfClass("Humanoid")
                local ctx = Mods.orbitCtx()
                if not ctx or not hrp or not hum or hum.Health <= 0 then Mods.Bob.base, Mods.Bob.last = nil, nil; Mods.camReset(); return end
                local p = hrp.Position - (Mods.Bob.last or Vector3.zero)
                Mods.Bob.base = Mods.Bob.base or p.Y
                local home = Vector3.new(p.X, Mods.Bob.base, p.Z)
                local off = Mods.Bob.delta(ctx, home, dt)
                Mods.camHold(hum)
                hrp.CFrame = CFrame.new(home + off) * hrp.CFrame.Rotation
                Mods.Bob.last = off
                local v = hrp.AssemblyLinearVelocity
                hrp.AssemblyLinearVelocity = Vector3.new(v.X, 0, v.Z)
                hum.CameraOffset = hrp.CFrame:VectorToObjectSpace(-off)
            end)
            task.wait()
        end
    end)
end
function Mods.SemiImmortal.stop() Mods.Bob.base, Mods.Bob.last = nil, nil; if not Mods.Orbit.on then Mods.camReset() end end

Gui.OB = Gui.Tabs.Orbit:AddLeftGroupbox("Orbit", "orbit")
Gui.OB:AddToggle("Orbit", {
    Text = "Orbit", Default = false,
    Tooltip = "Works in a match and in lobby training; does nothing in the lobby. Fast orbits move you faster than walking.",
    Callback = function(v) Mods.Orbit:setEnabled(v) end,
}):AddKeyPicker("OrbitKey", { Default = "O", Mode = "Toggle", SyncToggleState = true, Text = "Orbit" })
Gui.OB:AddDropdown("OrbitCenter", {
    Values = { "Yourself", "Ball", "Avoid ball" }, Default = "Yourself", Text = "Orbit around",
    Tooltip = "Yourself: the spot you were standing on -- walking moves that spot and the camera stays on it. Ball: the match ball in a match, your training ball in training. Avoid ball: walkable like Yourself, but you stand on the point within Radius farthest from the ball and its path.",
    Callback = function(v) Mods.OrbitCfg.Center = v end,
})
Gui.OB:AddDropdown("OrbitShape", {
    Values = { "Circle", "Ellipse", "Triangle", "Square", "Hexagon", "Star", "Figure 8", "Flower" }, Default = "Circle", Text = "Shape",
    Callback = function(v) Mods.OrbitCfg.Shape = v end,
})
Gui.OB:AddSlider("OrbitRadius", { Text = "Radius", Default = 8, Min = 2, Max = 80, Rounding = 1, Suffix = " studs",
    Callback = function(v) Mods.OrbitCfg.Radius = v end })
Gui.OB:AddSlider("OrbitSpeed", { Text = "Speed", Default = 0.5, Min = 0.05, Max = 20, Rounding = 2, Suffix = " laps/s",
    Callback = function(v) Mods.OrbitCfg.Speed = v end })
Gui.OB:AddDropdown("OrbitDirection", { Values = { "Counter-clockwise", "Clockwise" }, Default = "Counter-clockwise", Text = "Direction",
    Callback = function(v) Mods.OrbitCfg.Clockwise = v == "Clockwise" end })
Gui.OB:AddSlider("OrbitHeight", { Text = "Height", Default = 0, Min = -10, Max = 40, Rounding = 1, Suffix = " studs",
    Tooltip = "0 = stay on the ground (gravity and jumping still work). Anything else holds you that high above the centre.",
    Callback = function(v) Mods.OrbitCfg.Height = v end })
Gui.OB:AddSlider("OrbitWalk", { Text = "Walk speed", Default = 1, Min = 0, Max = 3, Rounding = 2, Suffix = "x",
    Tooltip = "How fast your movement input moves the centre (x your walk speed). 0 = the centre stays put.",
    Callback = function(v) Mods.OrbitCfg.Walk = v end })
Gui.OB:AddToggle("OrbitFace", { Text = "Face the centre", Default = false,
    Callback = function(v) Mods.OrbitCfg.Face = v end })
Gui.SI = Gui.Tabs.Orbit:AddRightGroupbox("Semi immortal", "shield")
Gui.SI:AddToggle("SemiImmortal", { Text = "Semi immortal", Default = false,
    Tooltip = "Moves you off your spot and back every frame, so the ball can't settle on you. Works with or without orbit; the camera ignores it. In a match / training only.",
    Callback = function(v) Mods.OrbitCfg.Bob = v; Mods.SemiImmortal:setEnabled(v) end })
Gui.SI:AddDropdown("SemiImmortalMode", { Values = { "Range", "Flip" }, Default = "Range", Text = "Mode",
    Tooltip = "Range: to the point within Range farthest off the incoming ball's line, farther for faster balls (1000+ speed), and every frame once it's about to land. Flip: straight up by Flip height.",
    Callback = function(v) Mods.OrbitCfg.BobMode = v end })
Gui.SI:AddSlider("SemiImmortalRange", { Text = "Range", Default = 30, Min = 5, Max = 120, Rounding = 0, Suffix = " studs",
    Tooltip = "Minimum distance for Range mode; fast balls push it further automatically.",
    Callback = function(v) Mods.OrbitCfg.BobRange = v end })
Gui.SI:AddSlider("SemiImmortalAmp", { Text = "Flip height", Default = 25, Min = 5, Max = 120, Rounding = 0, Suffix = " studs",
    Callback = function(v) Mods.OrbitCfg.BobAmp = v end })

function Mods.hexc(c) return ("%02x%02x%02x"):format(math.floor(c.R * 255), math.floor(c.G * 255), math.floor(c.B * 255)) end
function Mods.speedColor(s)
    if s > 2000 then return Color3.fromRGB(255, 0, 0) elseif s > 1500 then return Color3.fromRGB(255, 165, 0)
    elseif s > 1000 then return Color3.fromRGB(255, 215, 0) end
    return Color3.fromRGB(255, 255, 0)
end
function Mods.panel(name, size, pos, titleText)
    local gui = Instance.new("ScreenGui"); gui.Name = randName(); gui.ResetOnSpawn = false
    gui.IgnoreGuiInset = true; gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling; gui.DisplayOrder = 999
    local frame = Instance.new("Frame"); frame.Size = size; frame.Position = pos
    frame.BackgroundColor3 = Color3.fromRGB(14, 14, 18); frame.BackgroundTransparency = 0.25
    frame.BorderSizePixel = 0; frame.Active = true; frame.Draggable = true; frame.Parent = gui
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 8)
    local stroke = Instance.new("UIStroke", frame); stroke.Color = Color3.fromRGB(60, 60, 70)
    if titleText then
        local t = Instance.new("TextLabel", frame); t.Size = UDim2.new(1, 0, 0, 18); t.Position = UDim2.new(0, 0, 0, 4)
        t.BackgroundTransparency = 1; t.Text = titleText; t.TextColor3 = Color3.fromRGB(255, 255, 255)
        t.Font = Enum.Font.GothamBold; t.TextSize = 13
    end
    local function line(y)
        local l = Instance.new("TextLabel", frame); l.Size = UDim2.new(1, -12, 0, 20); l.Position = UDim2.new(0, 6, 0, y)
        l.BackgroundTransparency = 1; l.TextColor3 = Color3.fromRGB(255, 255, 255); l.Font = Enum.Font.GothamBold
        l.TextSize = 14; l.RichText = true; l.TextXAlignment = Enum.TextXAlignment.Left
        return l
    end
    hideGui(gui)
    return gui, line
end

Mods.BallVelocity = Feature("BallVelocity")
Mods.BallVelocity.round_only = true
function Mods.BallVelocity.start()
    local gui, line = Mods.panel("BB_BallVelocity", UDim2.new(0, 200, 0, 70), UDim2.new(0, 10, 0.78, 0), "Ball Status")
    Mods.BallVelocity:own(gui)
    local cur, peakl = line(24), line(44)
    local peak, lastBall = 0, nil
    pcall(Parry.resolve)
    Mods.BallVelocity:connect(RunService.RenderStepped, function()
        local ball = Parry.mainBall()
        if not ball then cur.Text = "Current: 0"; return end
        if ball ~= lastBall then peak, lastBall = 0, ball end
        local s = Parry.ballVelocity(ball).Magnitude
        if s > peak then peak = s end
        cur.Text = ("Current: <font color='#%s'>%.1f</font>"):format(Mods.hexc(Mods.speedColor(s)), s)
        peakl.Text = ("Peak: <font color='#%s'>%.1f</font>"):format(Mods.hexc(Mods.speedColor(peak)), peak)
    end)
end

Mods.PingOverlay = Feature("PingOverlay")
function Mods.PingOverlay.start()
    local gui, line = Mods.panel("BB_Ping", UDim2.new(0, 110, 0, 32), UDim2.new(0, 15, 0.9, 0), nil)
    Mods.PingOverlay:own(gui)
    local l = line(6)
    l.TextXAlignment = Enum.TextXAlignment.Center
    Mods.PingOverlay:loop(0.5, function()
        local p = Parry.pingMs()
        local c = p < 80 and Color3.fromRGB(0, 255, 0) or (p < 150 and Color3.fromRGB(255, 220, 0) or Color3.fromRGB(255, 60, 60))
        l.Text = ("Ping: <font color='#%s'>%dms</font>"):format(Mods.hexc(c), math.floor(p + 0.5))
    end)
end

Mods.EspCfg = { Color = Color3.fromRGB(255, 255, 255), TextSize = 14, Height = 3.5, ShowName = true, ShowDistance = false,
    OnlyWithAbility = false, MaxDistance = 0, ShowActive = true, ShowCooldown = true, ShowSelf = true }
Mods.AbilityESP = Feature("AbilityESP")
do
    local gui, entries = nil, {}
    local function esc(t) return (tostring(t):gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;')) end
    local function equipped(player, character)
        local a = player:GetAttribute('EquippedAbility') or (character and character:GetAttribute('Ability'))
        if a and a ~= '' then return tostring(a) end
        local ab = character and character:FindFirstChild('Abilities')
        if not ab then return nil end
        for _, sc in ipairs(ab:GetChildren()) do
            local ok, en = pcall(function() return sc.Enabled end)
            if ok and en then return sc.Name end
        end
        return nil
    end
    local function mkGui()
        local g = Instance.new("ScreenGui")
        g.Name = randName(); g.IgnoreGuiInset = true; g.ResetOnSpawn = false; g.DisplayOrder = 2
        pcall(function() if protectgui then protectgui(g) elseif syn and syn.protect_gui then syn.protect_gui(g) end end)
        if not pcall(function() g.Parent = hui() end) or not g.Parent then pcall(function() g.Parent = CoreGui end) end
        return g
    end
    local function remove(player)
        local e = entries[player]
        if e then pcall(function() e.label:Destroy() end) end
        entries[player] = nil
    end
    local function clearAll()
        for p in pairs(entries) do remove(p) end
        if gui then pcall(function() gui:Destroy() end); gui = nil end
    end
    local function newLabel()
        local l = Instance.new("TextLabel")
        l.AnchorPoint = Vector2.new(0.5, 1)
        l.Size = UDim2.fromOffset(320, 44)
        l.BackgroundTransparency = 1
        l.Font = Enum.Font.GothamBold
        l.RichText = true
        l.TextStrokeTransparency = 0.15
        l.TextYAlignment = Enum.TextYAlignment.Bottom
        l.Visible = false
        l.Parent = gui
        return l
    end
    local function refresh()
        local my, now, clock, seen = getRoot(), Workspace:GetServerTimeNow(), os.clock(), {}
        for _, player in ipairs(Players:GetPlayers()) do
            if player ~= LocalPlayer or Mods.EspCfg.ShowSelf then
                local character = player.Character
                local head = character and character.Parent and (character:FindFirstChild('Head') or character.PrimaryPart)
                if head then
                    seen[player] = true
                    local e = entries[player]
                    if not e then e = { label = newLabel() }; entries[player] = e end
                    if e.char ~= character then e.char, e.ab_at = character, 0 end
                    e.head = head
                    if clock - e.ab_at > 1 then e.ab_at, e.ability = clock, equipped(player, character) end
                    local dist = my and player ~= LocalPlayer and (my.Position - head.Position).Magnitude or nil
                    e.show = not (Mods.EspCfg.MaxDistance > 0 and dist and dist > Mods.EspCfg.MaxDistance)
                        and not (Mods.EspCfg.OnlyWithAbility and not e.ability)
                    if e.show then
                        local name = e.ability
                        if name then
                            local up = player:FindFirstChild('Upgrades')
                            local lv = up and up:FindFirstChild(name)
                            if lv and type(lv.Value) == 'number' and lv.Value > 0 then name = name .. ' V' .. lv.Value end
                        end
                        local parts = {}
                        if Mods.EspCfg.ShowName then parts[#parts + 1] = esc(player.DisplayName) end
                        if name then parts[#parts + 1] = '[' .. esc(name) .. ']' end
                        if Mods.EspCfg.ShowDistance and dist then parts[#parts + 1] = ('%.0fm'):format(dist) end
                        if #parts == 0 then parts[1] = esc(player.DisplayName) end
                        local text = '<b>' .. table.concat(parts, ' ') .. '</b>'
                        if Mods.EspCfg.ShowCooldown then
                            local exp = character:GetAttribute('CooldownExpiration') or player:GetAttribute('CooldownExpiration')
                            if type(exp) == 'number' then
                                local left = exp - now
                                text = text .. ((left > 0 and left < 600) and ('\n<font color="#FF6A6A">CD %.1fs</font>'):format(left)
                                    or '\n<font color="#5CFF7A">READY</font>')
                            end
                        end
                        if text ~= e.text then e.text = text; e.label.Text = text end
                        if e.size ~= Mods.EspCfg.TextSize then e.size = Mods.EspCfg.TextSize; e.label.TextSize = Mods.EspCfg.TextSize end
                        if e.color ~= Mods.EspCfg.Color then e.color = Mods.EspCfg.Color; e.label.TextColor3 = Mods.EspCfg.Color end
                    end
                end
            end
        end
        for player in pairs(entries) do if not seen[player] then remove(player) end end
    end
    local function place()
        local cam = Workspace.CurrentCamera
        if not cam then return end
        local up = Vector3.new(0, Mods.EspCfg.Height, 0)
        for _, e in pairs(entries) do
            local head, vis = e.head, false
            if e.show and head and head.Parent then
                local p, on = cam:WorldToViewportPoint(head.Position + up)
                if on and p.Z > 0 then
                    e.label.Position = UDim2.fromOffset(math.floor(p.X + 0.5), math.floor(p.Y + 0.5))
                    vis = true
                end
            end
            if e.label.Visible ~= vis then e.label.Visible = vis end
        end
    end
    function Mods.AbilityESP.start()
        local tok = Mods.AbilityESP._token
        gui = mkGui()
        pcall(function() Parry.logp(("ability esp ON: %d other player(s)%s, overlay in %s"):format(
            #Players:GetPlayers() - 1, Mods.EspCfg.ShowSelf and " + you" or "", tostring(gui.Parent and gui.Parent.ClassName))) end)
        task.spawn(function()
            while Mods.AbilityESP:alive(tok) do pcall(refresh); task.wait(0.1) end
        end)
        task.spawn(function()
            while Mods.AbilityESP:alive(tok) do pcall(place); task.wait() end
        end)
    end
    function Mods.AbilityESP.stop() clearAll() end
end

Gui.VS = Gui.Tabs.Visuals:AddLeftGroupbox("Overlays", "monitor")
Gui.VS:AddToggle("BallVelocity", { Text = "Ball velocity overlay", Default = false, Callback = function(v) Mods.BallVelocity:setEnabled(v) end })
Gui.VS:AddToggle("ShowPing", { Text = "Ping overlay", Default = false, Callback = function(v) Mods.PingOverlay:setEnabled(v) end })

Gui.AE = Gui.Tabs.Visuals:AddRightGroupbox("Ability ESP", "eye")
Gui.AE:AddToggle("AbilityESP", { Text = "Ability ESP", Default = false, Callback = function(v) Mods.AbilityESP:setEnabled(v) end })
Gui.AE:AddToggle("AbilityESPSelf", { Text = "Show on yourself", Default = true,
    Callback = function(v) Mods.EspCfg.ShowSelf = v; if Mods.AbilityESP.on then Mods.AbilityESP:setEnabled(false); Mods.AbilityESP:setEnabled(true) end end })
Gui.AE:AddToggle("AbilityESPName", { Text = "Show name", Default = true, Callback = function(v) Mods.EspCfg.ShowName = v end })
Gui.AE:AddToggle("AbilityESPDistance", { Text = "Show distance", Default = false, Callback = function(v) Mods.EspCfg.ShowDistance = v end })
Gui.AE:AddToggle("AbilityESPOnlyWith", { Text = "Only players with an ability", Default = false, Callback = function(v) Mods.EspCfg.OnlyWithAbility = v end })
Gui.AE:AddToggle("AbilityESPCooldown", { Text = "Show ready / cooldown", Default = true, Callback = function(v) Mods.EspCfg.ShowCooldown = v end })
Gui.AE:AddSlider("AbilityESPTextSize", { Text = "Text size", Default = 14, Min = 8, Max = 30, Rounding = 0, Callback = function(v) Mods.EspCfg.TextSize = v end })
Gui.AE:AddSlider("AbilityESPHeight", { Text = "Height offset", Default = 3.5, Min = 0, Max = 15, Rounding = 1, Suffix = " studs", Callback = function(v) Mods.EspCfg.Height = v end })
Gui.AE:AddSlider("AbilityESPMaxDistance", { Text = "Max distance", Default = 0, Min = 0, Max = 2000, Rounding = 0, Suffix = " studs",
    Tooltip = "0 = unlimited.", Callback = function(v) Mods.EspCfg.MaxDistance = v end })
Gui.AE:AddLabel("Text color"):AddColorPicker("AbilityESPColor", { Default = Color3.fromRGB(255, 255, 255), Title = "Ability ESP color",
    Callback = function(v) Mods.EspCfg.Color = v end })

Mods.Skin = { name = "", file = "BladeBall/skin.json" }
pcall(function()
    if isfile and isfile(Mods.Skin.file) then
        local d = HttpService:JSONDecode(readfile(Mods.Skin.file))
        if type(d) == "table" and type(d.swordModel) == "string" then Mods.Skin.name = d.swordModel end
    end
end)
function Mods.saveSkin()
    pcall(function()
        if makefolder and isfolder and not isfolder("BladeBall") then makefolder("BladeBall") end
        if writefile then writefile(Mods.Skin.file, HttpService:JSONEncode({ swordModel = Mods.Skin.name })) end
    end)
end
Mods.SkinChanger = Feature("SkinChanger")
do
    local K = { real = nil, applied = nil, busy = false, again = false, paused = {}, wraps = {}, swords = nil, getSword = nil }
    local ATTR = "CurrentlyEquippedSword"
    local function folder()
        local ok, f = pcall(function() return ReplicatedStorage.Shared.ReplicatedInstances.Swords end)
        return ok and f or nil
    end
    local function info(name)
        local f = folder()
        local ok, data = pcall(function() return f.GetSword:Invoke(name) end)
        return ok and type(data) == "table" and data or nil
    end
    function Mods.Skin.valid(name) return type(name) == "string" and name ~= "" and info(name) ~= nil end
    local function invRealName()
        local ok, name = pcall(function()
            local C = require(ReplicatedStorage.Shared.Inventory).Client
            local eq = C:GetEquipped("Sword")
            local id = type(eq) == "table" and (eq.Id or eq.Name) or eq
            local it = type(id) == "string" and C:GetItem("Sword", id)
            return (type(it) == "table" and it.Name) or (type(eq) == "table" and eq.Name) or nil
        end)
        return ok and type(name) == "string" and name ~= "" and name or nil
    end
    local function note(v)
        if type(v) == "string" and v ~= "" and v ~= K.applied then K.real = v end
    end
    local function realName()
        local n = invRealName()
        if n then K.real = n end
        return K.real
    end
    local function worn(char, name)
        if char:GetAttribute(ATTR) ~= name then return false end
        for _, m in ipairs(char:GetChildren()) do
            if m:IsA("Model") and m:GetAttribute("_equippedSword") then return true end
        end
        return false
    end
    local function equip(name)
        local char, f = LocalPlayer.Character, folder()
        if not (char and f and type(name) == "string" and name ~= "") then return false end
        if K.busy then K.again = name; return false end
        K.busy = true
        local ok = pcall(function() f.EquipSwordTo:Invoke(char, name) end)
        if not ok and K.swords then ok = pcall(function() K.swords:EquipSwordTo(char, name) end) end
        K.busy = false
        local nxt = K.again
        K.again = false
        if nxt and nxt ~= name then return equip(nxt) end
        return ok
    end
    local function want()
        local n = Mods.Skin.name
        return (Mods.SkinChanger.on and n ~= "") and n or nil
    end
    local function sync()
        local char = LocalPlayer.Character
        if not char then return end
        note(char:GetAttribute(ATTR)); note(LocalPlayer:GetAttribute(ATTR))
        local n = want()
        if n then
            if not worn(char, n) then
                K.applied = n
                if not equip(n) then return end
                if not worn(char, n) and not info(n) then
                    Notify("Skin Changer", "No sword called " .. n, 3)
                    Mods.Skin.name = ""
                end
            end
        elseif K.applied then
            local real = realName() or "Base Sword"
            K.applied = nil
            if not worn(char, real) then equip(real) end
        end
    end
    local function slash()
        local d = info(Mods.Skin.name)
        return (d and type(d.SlashName) == "string") and d.SlashName or "SlashEffect"
    end
    local function prefetch()
        task.spawn(function()
            pcall(function() ReplicatedStorage.Shared.ReplicatedInstances.SwordFX.GetInstance:Invoke(slash()) end)
        end)
    end
    local function fxScript()
        local ok, sc = pcall(function() return LocalPlayer.PlayerScripts.EffectScripts.ClientFX end)
        return ok and sc or nil
    end
    local function swapFx()
        local R = getRemotes()
        if not (R and getconnections) then return end
        local isours = isexecutorclosure or is_synapse_function or isourclosure
        for _, sig in ipairs({ R:FindFirstChild("ParrySuccessAll") and R.ParrySuccessAll.OnClientEvent,
                R:FindFirstChild("ParrySuccessClient") and R.ParrySuccessClient.Event }) do
            for _, c in ipairs(sig and getconnections(sig) or {}) do
                local f = c.Function
                if type(f) == "function" and not K.paused[c] and (not isours or not isours(f)) and (not islclosure or islclosure(f)) then
                    K.paused[c] = true
                    c:Disable()
                    K.wraps[#K.wraps + 1] = sig:Connect(function(...)
                        local cfx = fxScript()
                        if cfx and cfx.Disabled then return end
                        local args = table.pack(...)
                        if isLive() and want() and args[4] == LocalPlayer then
                            pcall(function() args[1], args[3] = slash(), Mods.Skin.name end)
                        end
                        f(table.unpack(args, 1, args.n))
                    end)
                end
            end
        end
    end
    local function unswapFx()
        for c in pairs(K.paused) do pcall(function() c:Enable() end) end
        for _, c in ipairs(K.wraps) do pcall(function() c:Disconnect() end) end
        K.paused, K.wraps = {}, {}
    end
    local function remap(on)
        if on then
            if K.getSword then return end
            pcall(function()
                K.swords = K.swords or require(folder())
                local real = K.swords.GetSword
                if type(real) ~= "function" then return end
                K.getSword = real
                rawset(K.swords, "GetSword", function(self, name, ...)
                    local n = want()
                    if n and n ~= name and name == K.real then
                        local ok, data = pcall(real, self, n, ...)
                        if ok and type(data) == "table" then return data end
                    end
                    return real(self, name, ...)
                end)
            end)
        elseif K.getSword then
            pcall(rawset, K.swords, "GetSword", K.getSword)
            K.getSword = nil
        end
    end
    function Mods.SkinChanger.apply()
        if not Mods.SkinChanger.on then return end
        Mods.saveSkin()
        task.spawn(function() pcall(sync); if want() then prefetch() end end)
    end
    function Mods.SkinChanger.realName() return realName() end
    function Mods.SkinChanger.setReal(name) K.real = name end
    function Mods.SkinChanger.start()
        local token = Mods.SkinChanger._token
        task.spawn(function()
            local t0 = clock_()
            while not folder() and clock_() - t0 < 10 and Mods.SkinChanger:alive(token) do task.wait(0.25) end
            if not Mods.SkinChanger:alive(token) then return end
            if not folder() then Notify("Skin Changer", "Couldn't find the game's sword list.", 4); return end
            note(LocalPlayer:GetAttribute(ATTR))
            realName()
            remap(true)
            Mods.SkinChanger:connect(LocalPlayer:GetAttributeChangedSignal(ATTR), function() note(LocalPlayer:GetAttribute(ATTR)) end)
            Mods.SkinChanger:loop(0.5, function()
                local inr = Stagger.round_check and Stagger.round_check()
                if inr and want() and next(K.paused) == nil then swapFx()
                elseif not inr and next(K.paused) ~= nil then unswapFx() end
                sync()
            end)
            if want() then prefetch() end
        end)
    end
    function Mods.SkinChanger.stop()
        remap(false)
        unswapFx()
        task.spawn(function() pcall(sync) end)
    end
end

Gui.SC = Gui.Tabs.Misc:AddLeftGroupbox("Skin Changer", "palette")
Gui.SC:AddInput("SkinName", { Text = "Sword name", Placeholder = "e.g. DualPrince", Default = Mods.Skin.name, Finished = true,
    Callback = function(t) Mods.Skin.name = t; Mods.saveSkin(); Mods.SkinChanger.apply() end })
Gui.SC:AddToggle("SkinChanger", { Text = "Skin changer", Default = false,
    Tooltip = "Wears the sword named above (only you see it). Turning it off puts your real sword back.",
    Callback = function(v) Mods.SkinChanger:setEnabled(v) end })
Anim.skin = function() return (Mods.SkinChanger.on and Mods.Skin.name ~= "") and Mods.Skin.name or nil end

Mods.NoRender = Feature("NoRender")
Mods.NoRender.round_only = true
Mods.NR_SEL = { ["Ability effects"] = true, ["Parry effects"] = true }
Mods.NR_FX = { ParticleEmitter = true, Trail = true, Beam = true, Smoke = true, Fire = true, Sparkles = true }
Mods.NR_POST = { BloomEffect = true, BlurEffect = true, ColorCorrectionEffect = true, SunRaysEffect = true, DepthOfFieldEffect = true }
Mods.nrSaved = {}
function Mods.nrSet(inst, prop, val)
    local ok, old = pcall(function() return inst[prop] end)
    if not ok or old == val then return end
    Mods.nrSaved[inst] = Mods.nrSaved[inst] or {}
    if Mods.nrSaved[inst][prop] == nil then Mods.nrSaved[inst][prop] = old end
    pcall(function() inst[prop] = val end)
end
function Mods.nrFx(inst) if Mods.NR_FX[inst.ClassName] then Mods.nrSet(inst, "Enabled", false) end end
function Mods.nrTree(root, token)
    if not root then return end
    Mods.NoRender:connect(root.DescendantAdded, Mods.nrFx)
    task.spawn(function()
        local list = root:GetDescendants()
        for k = 1, #list do
            if not Mods.NoRender:alive(token) then return end
            Mods.nrFx(list[k])
            if k % 2000 == 0 then task.wait() end
        end
    end)
end
function Mods.NoRender.start()
    local token, sel = Mods.NoRender._token, Mods.NR_SEL
    if sel["Parry effects"] then
        pcall(function() Mods.nrSet(LocalPlayer.PlayerScripts.EffectScripts.ClientFX, "Disabled", true) end)
    end
    if sel["Ability effects"] then
        local runtime = Workspace:FindFirstChild("Runtime")
        if runtime then Mods.NoRender:connect(runtime.ChildAdded, function(v) task.defer(pcall, v.Destroy, v) end) end
    end
    if sel["All particles"] then
        Mods.nrTree(Workspace, token)
    else
        if sel["Ball trails"] then
            for _, name in ipairs({ "Balls", "TrainingBalls" }) do Mods.nrTree(Workspace:FindFirstChild(name), token) end
        end
        if sel["Character effects"] then
            for _, name in ipairs({ "Alive", "Dead" }) do Mods.nrTree(Workspace:FindFirstChild(name), token) end
        end
    end
    if sel["Post effects"] or sel["Shadows"] then
        local Lighting = game:GetService("Lighting")
        if sel["Shadows"] then Mods.nrSet(Lighting, "GlobalShadows", false) end
        if sel["Post effects"] then
            for _, v in ipairs(Lighting:GetDescendants()) do if Mods.NR_POST[v.ClassName] then Mods.nrSet(v, "Enabled", false) end end
            pcall(function()
                for _, v in ipairs(Workspace.CurrentCamera:GetChildren()) do if Mods.NR_POST[v.ClassName] then Mods.nrSet(v, "Enabled", false) end end
            end)
            Mods.NoRender:connect(Lighting.DescendantAdded, function(v) if Mods.NR_POST[v.ClassName] then Mods.nrSet(v, "Enabled", false) end end)
        end
    end
end
function Mods.NoRender.stop()
    local saved = Mods.nrSaved
    Mods.nrSaved = {}
    for inst, props in pairs(saved) do
        for prop, old in pairs(props) do pcall(function() inst[prop] = old end) end
    end
end
Mods.DeviceSpoof = { on = false, device = "PC", hooked = false, real = nil, p = nil, lastfn = nil,
    skip = setmetatable({}, { __mode = "k" }), dl = setmetatable({}, { __mode = "k" }) }
function Mods.deviceProfiles()
    local PI = {}
    pcall(function() PI.kbm, PI.touch, PI.pad = Enum.PreferredInput.KeyboardAndMouse, Enum.PreferredInput.Touch, Enum.PreferredInput.Gamepad end)
    return {
        PC = { TouchEnabled = false, KeyboardEnabled = true, MouseEnabled = true, GamepadEnabled = false,
            PreferredInput = PI.kbm, last = Enum.UserInputType.MouseMovement },
        Phone = { TouchEnabled = true, KeyboardEnabled = false, MouseEnabled = false, GamepadEnabled = false,
            PreferredInput = PI.touch, last = Enum.UserInputType.Touch, vpY = 400 },
        Tablet = { TouchEnabled = true, KeyboardEnabled = false, MouseEnabled = false, GamepadEnabled = false,
            PreferredInput = PI.touch, last = Enum.UserInputType.Touch, vpY = 900 },
        Console = { TouchEnabled = false, KeyboardEnabled = false, MouseEnabled = false, GamepadEnabled = true,
            PreferredInput = PI.pad, last = Enum.UserInputType.Gamepad1 },
    }
end
function Mods.DeviceSpoof.install()
    if Mods.DeviceSpoof.hooked then return true end
    if type(hookmetamethod) ~= "function" or type(checkcaller) ~= "function" then return false end
    local RealUIS, RealGui, RealCore = game:GetService("UserInputService"), game:GetService("GuiService"), game:GetService("CoreGui")
    local getcs = getcallingscript
    local UIS_KEYS = { TouchEnabled = true, KeyboardEnabled = true, MouseEnabled = true, GamepadEnabled = true,
        PreferredInput = true, GetLastInputType = true }
    local function gameScript()
        if type(getcs) ~= "function" then return false end
        local ok, sc = pcall(getcs)
        if not ok or typeof(sc) ~= "Instance" then return false end
        local c = Mods.DeviceSpoof.skip[sc]
        if c == nil then
            local ok2, keepReal = pcall(function()
                return sc:FindFirstAncestor("PlayerModule") ~= nil or sc:IsDescendantOf(RealCore)
            end)
            c = ok2 and not keepReal
            Mods.DeviceSpoof.skip[sc] = c
        end
        return c, sc
    end
    Mods.DeviceSpoof.lastfn = newcclosure(function() return Mods.DeviceSpoof.p and Mods.DeviceSpoof.p.last end)
    local old
    local ok = pcall(function()
        old = hookmetamethod(game, "__index", newcclosure(function(self, k)
            if Mods.DeviceSpoof.on and type(k) == "string" and not checkcaller() then
                local p = Mods.DeviceSpoof.p
                if p then
                    if UIS_KEYS[k] and rawequal(self, RealUIS) then
                        if gameScript() then
                            if k == "GetLastInputType" then return Mods.DeviceSpoof.lastfn end
                            local v = p[k]
                            if v ~= nil then return v end
                        end
                    elseif k == "TouchControlsEnabled" and rawequal(self, RealGui) then
                        if gameScript() then return p.TouchEnabled end
                    elseif k == "ViewportSize" and p.vpY then
                        local gs, sc = gameScript()
                        if gs then
                            local isDl = Mods.DeviceSpoof.dl[sc]
                            if isDl == nil then
                                local okn, n = pcall(function() return sc.Name end)
                                isDl = okn and n == "DeviceListener"
                                Mods.DeviceSpoof.dl[sc] = isDl
                            end
                            if isDl then
                                local real = old(self, k)
                                return Vector2.new(real.X, p.vpY)
                            end
                        end
                    end
                end
            end
            return old(self, k)
        end))
    end)
    Mods.DeviceSpoof.hooked = ok and type(old) == "function"
    return Mods.DeviceSpoof.hooked
end
function Mods.DeviceSpoof.apply()
    pcall(function()
        local DL = require(ReplicatedStorage.ClientGameModules.DeviceListener)
        if Mods.DeviceSpoof.real == nil then Mods.DeviceSpoof.real = DL.Device end
        local dev = Mods.DeviceSpoof.on and Mods.DeviceSpoof.device or Mods.DeviceSpoof.real
        if dev and DL.Device ~= dev then
            DL.Device = dev
            pcall(function() DL.State:Set(dev) end)
            pcall(function() DL.OnChange:Fire(dev) end)
        end
    end)
end
Mods.DeviceSpoofF = Feature("DeviceSpoof")
function Mods.DeviceSpoofF.start()
    Mods.DeviceSpoof.p = Mods.deviceProfiles()[Mods.DeviceSpoof.device] or Mods.deviceProfiles().PC
    if not Mods.DeviceSpoof.install() then
        Notify("Device spoofer", "Your executor is missing hookmetamethod / checkcaller.", 4)
        return
    end
    Mods.DeviceSpoof.apply()
    Mods.DeviceSpoof.on = true
    Mods.DeviceSpoof.apply()
    Mods.DeviceSpoofF:loop(2, function() Mods.DeviceSpoof.apply() end)
end
function Mods.DeviceSpoofF.stop()
    Mods.DeviceSpoof.on = false
    Mods.DeviceSpoof.apply()
end

Gui.DS = Gui.Tabs.Misc:AddLeftGroupbox("Device spoofer", "smartphone")
Gui.DS:AddToggle("DeviceSpoof", {
    Text = "Device spoofer", Default = false,
    Tooltip = "The game treats you as the device below (its mobile buttons, layouts and anything it decides by device). Your real thumbstick and camera keep working. Off puts your real device back.",
    Callback = function(v) Mods.DeviceSpoofF:setEnabled(v) end,
})
Gui.DS:AddDropdown("DeviceSpoofType", {
    Values = { "PC", "Phone", "Tablet", "Console" }, Default = "PC", Text = "Device",
    Callback = function(v)
        Mods.DeviceSpoof.device = v
        Mods.DeviceSpoof.p = Mods.deviceProfiles()[v]
        if Mods.DeviceSpoof.on then Mods.DeviceSpoof.apply() end
    end,
})

Mods.InfAbility = { on = false, last = -math.huge, direction = "Move", gap = 0.2, fov_base = nil, fov_until = 0, tracks = setmetatable({}, { __mode = 'k' }) }
Mods.INF_ABILITIES = {
    ["Blink"] = { kind = "tp", remote = "Blinked", dist = function(up) return 16 + 5 * up end },
    ["Thunder Dash"] = { kind = "tp", remote = "ThunderDash", dist = function(up) return 22 + 10 * up end },
    ["Dash"] = { kind = "dash" },
}
function Mods.infEquipped(char)
    local name = LocalPlayer:GetAttribute("AbilityOverride") or LocalPlayer:GetAttribute("CurrentlyEquippedAbility")
        or LocalPlayer:GetAttribute("EquippedAbility")
    local folder = char:FindFirstChild("Abilities")
    if type(name) == "string" then
        if Mods.INF_ABILITIES[name] and (not folder or folder:FindFirstChild(name)) then return name, Mods.INF_ABILITIES[name] end
        return nil
    end
    if folder then
        for n, def in pairs(Mods.INF_ABILITIES) do
            local sc = folder:FindFirstChild(n)
            if sc and sc:IsA("LocalScript") and sc.Enabled then return n, def end
        end
    end
    return nil
end
function Mods.infDir(hum)
    if Mods.InfAbility.direction == "Camera" then
        local look = Workspace.CurrentCamera.CFrame.LookVector
        local flat = Vector3.new(look.X, 0, look.Z)
        if flat.Magnitude > 1e-3 then return flat.Unit end
    end
    local md = hum.MoveDirection
    if md.Magnitude > 1e-3 then return md.Unit end
    return nil
end
function Mods.infTp(char, hrp, def, up, dir)
    local dist, pos = def.dist(up), hrp.Position
    pcall(function()
        ReplicatedStorage.Remotes[def.remote]:FireServer(pos, { char.Head.CFrame, char["Left Arm"].CFrame,
            char["Right Arm"].CFrame, char["Right Leg"].CFrame, char["Left Leg"].CFrame, char.Torso.CFrame })
    end)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local skip = {}
    for _, n in ipairs({ "Runtime", "Alive", "Dead", "Balls", "TrainingBalls" }) do
        local f = Workspace:FindFirstChild(n)
        if f then skip[#skip + 1] = f end
    end
    params.FilterDescendantsInstances = skip
    local hit = Workspace:Raycast(pos, dir * dist, params)
    if hit and hit.Instance then hrp.CFrame = CFrame.new(hit.Position)
    else hrp.CFrame = hrp.CFrame + dir * dist end
end
function Mods.infDash(char, hum, hrp, up, dir)
    local now = clock_()
    pcall(function() ReplicatedStorage.Remotes.PlrDashed:FireServer() end)
    pcall(function()
        local cam = Workspace.CurrentCamera
        if now >= Mods.InfAbility.fov_until or not Mods.InfAbility.fov_base then Mods.InfAbility.fov_base = cam.FieldOfView end
        Mods.InfAbility.fov_until = now + 0.5
        cam.FieldOfView = Mods.InfAbility.fov_base
        game:GetService("TweenService"):Create(cam, TweenInfo.new(0.25, Enum.EasingStyle.Linear, Enum.EasingDirection.Out, 0, true, 0),
            { FieldOfView = Mods.InfAbility.fov_base * 1.25 }):Play()
    end)
    pcall(function()
        local anim, animator = char.Abilities.Dash:FindFirstChild("Dash"), hum:FindFirstChildOfClass("Animator")
        if anim and animator then
            local t = Mods.InfAbility.tracks[animator]
            if not t then t = animator:LoadAnimation(anim); Mods.InfAbility.tracks[animator] = t end
            t:Play()
        end
    end)
    local power, scale = (up == 1 and 180) or (up == 2 and 200) or 160, 1
    pcall(function() scale = char:GetScale() end)
    if scale > 1 then power = power * scale end
    local cf = hrp.CFrame
    local look, right = cf.LookVector, cf.RightVector
    local top = 1 - 1e-8
    local f, r = math.clamp(dir:Dot(look), -1, top), math.clamp(dir:Dot(right), -1, top)
    local att = Instance.new("Attachment")
    att.Parent = hrp
    local lv = Instance.new("LinearVelocity")
    lv.Name = "Dash"
    lv.ForceLimitMode = Enum.ForceLimitMode.PerAxis
    lv.MaxAxesForce = Vector3.new(100000, 0, 100000)
    lv.Attachment0 = att
    lv.VectorVelocity = look * f * power + right * r * power
    lv.Parent = att
    task.delay(0.01, function() pcall(att.Destroy, att) end)
    local made = {}
    for _, v in ipairs(char:GetDescendants()) do
        if v:IsA("BasePart") and not v.Massless then v.Massless = true; made[#made + 1] = v end
    end
    local pin
    pcall(function() pin = char.Colliders.Pin:FindFirstChildWhichIsA("RigidConstraint") end)
    if pin then pin.Enabled = false end
    task.delay(0.3, function()
        for _, v in ipairs(made) do pcall(function() v.Massless = false end) end
        if pin then pcall(function() pin.Enabled = true end) end
        local pp = char.PrimaryPart
        if pp then pp.AssemblyLinearVelocity, pp.AssemblyAngularVelocity = Vector3.zero, Vector3.zero end
    end)
end
function Mods.InfAbility.use()
    if not Mods.InfAbility.on or not isLive() then return end
    local now = clock_()
    if now - Mods.InfAbility.last < Mods.InfAbility.gap then return end
    local char = LocalPlayer.Character
    local hum, hrp = char and char:FindFirstChildOfClass("Humanoid"), char and char:FindFirstChild("HumanoidRootPart")
    if not (hum and hrp) or hum.Health <= 0 or char.Parent ~= Workspace:FindFirstChild("Alive") then return end
    local okr, red = pcall(function() return LocalPlayer.PlayerGui.Hotbar.Ability.Red.Visible end)
    if okr and red ~= false then return end
    if char.PrimaryPart and char.PrimaryPart:FindFirstChild("FREEZER") then return end
    local name, def = Mods.infEquipped(char)
    if not name then Notify("Infinite ability", "Equip Blink, Thunder Dash or Dash.", 3); return end
    local dir = Mods.infDir(hum)
    if not dir then return end
    Mods.InfAbility.last = now
    local up = 0
    pcall(function() up = LocalPlayer.Upgrades[name].Value end)
    if def.kind == "dash" then Mods.infDash(char, hum, hrp, up, dir) else Mods.infTp(char, hrp, def, up, dir) end
end
Mods.InfAbility.paused, Mods.InfAbility.conn = {}, nil
function Mods.infUnroute()
    for c in pairs(Mods.InfAbility.paused) do pcall(function() c:Enable() end) end
    Mods.InfAbility.paused = {}
    if Mods.InfAbility.conn then pcall(function() Mods.InfAbility.conn:Disconnect() end); Mods.InfAbility.conn = nil end
end
function Mods.infRoute(char, name)
    local ev = ReplicatedStorage:FindFirstChild("Remotes") and ReplicatedStorage.Remotes:FindFirstChild("AbilityButtonPress")
    if not (ev and getconnections) then return end
    local tail = "Abilities." .. name
    for _, c in ipairs(getconnections(ev.Event)) do
        local f = c.Function
        if type(f) == "function" and not Mods.InfAbility.paused[c] then
            local ok, src = pcall(debug.info, f, "s")
            if ok and type(src) == "string" and src:sub(-#tail) == tail then
                Mods.InfAbility.paused[c] = true
                pcall(function() c:Disable() end)
            end
        end
    end
    if not Mods.InfAbility.conn then
        Mods.InfAbility.conn = ev.Event:Connect(function()
            if Mods.InfAbility.on and isLive() then Mods.InfAbility.use() end
        end)
    end
end
function Mods.InfAbility.watch()
    if Mods.InfAbility.watching then return end
    Mods.InfAbility.watching = true
    task.spawn(function()
        while Mods.InfAbility.on and isLive() do
            local char = LocalPlayer.Character
            local name = char and char.Parent == Workspace:FindFirstChild("Alive") and Mods.infEquipped(char)
            if name then pcall(Mods.infRoute, char, name) elseif next(Mods.InfAbility.paused) or Mods.InfAbility.conn then Mods.infUnroute() end
            task.wait(0.5)
        end
        Mods.infUnroute()
        Mods.InfAbility.watching = false
    end)
end
Gui.IA = Gui.Tabs.Misc:AddRightGroupbox("Abilities", "zap")
Gui.IA:AddToggle("InfAbility", {
    Text = "Infinite Blink / Thunder Dash / Dash", Default = false,
    Tooltip = "Uses your equipped Blink, Thunder Dash or Dash like the game does, with no charges or cooldown (the game keeps those on your side). PC: the key below. Phone: your normal ability button does it while this is on. Experimental: the server sees every use -- if it kicks, turn it off.",
    Callback = function(v) Mods.InfAbility.on = v; if v then Mods.InfAbility.watch() end end,
})
Gui.IA:AddDropdown("InfAbilityDir", {
    Values = { "Move", "Camera" }, Default = "Move", Text = "Direction",
    Tooltip = "Move: the way you're walking (the game's way). Camera: where you're looking, flat -- works standing still.",
    Callback = function(v) Mods.InfAbility.direction = v end,
})
Gui.IA:AddSlider("InfAbilityGap", {
    Text = "Min time between uses", Default = 0.2, Min = 0.05, Max = 2, Rounding = 2, Suffix = "s",
    Callback = function(v) Mods.InfAbility.gap = v end,
})
Gui.IA:AddLabel("Ability key"):AddKeyPicker("InfAbilityKey", {
    Default = "None", Mode = "Toggle", Text = "Infinite ability", Callback = function() Mods.InfAbility.use() end,
})

Mods.Panel = { sel = {}, spam = false, spam_for = 10, spam_every = 0.25, token = nil }
Mods.PANEL_PLACE = 15234596844
function Mods.Panel.gui() return LocalPlayer.PlayerGui:FindFirstChild("TrainingModeServerPanel") end
function Mods.Panel.owner()
    if LocalPlayer:GetAttribute("ServerAdminAccess") == true then return true end
    local training = game.PlaceId == Mods.PANEL_PLACE or Mods.Panel.gui() ~= nil
    if not training then return false end
    local info = ReplicatedStorage:FindFirstChild("ServerInfo")
    local so = info and info:FindFirstChild("serverOwner")
    if so then return so.Value == LocalPlayer.UserId end
    return game.PrivateServerId ~= "" and game.PrivateServerOwnerId == LocalPlayer.UserId
end
function Mods.Panel.press(btn)
    if typeof(btn) ~= "Instance" or not btn:IsA("GuiButton") then return false end
    if type(firesignal) == "function" and pcall(firesignal, btn.Activated) then return true end
    local ok, conns = pcall(getconnections, btn.Activated)
    if not ok or type(conns) ~= "table" or #conns == 0 then return false end
    for _, c in ipairs(conns) do pcall(function() c:Fire() end) end
    return true
end
function Mods.Panel.button(path)
    if not Mods.Panel.owner() then Notify("Panel", "You're not the owner of this training server.", 3); return nil end
    local gui = Mods.Panel.gui()
    if not gui then Notify("Panel", "No training server panel here.", 3); return nil end
    local node = gui
    for _, part in ipairs(path) do
        node = node and node:FindFirstChild(part)
    end
    if not node then Notify("Panel", "Couldn't find " .. table.concat(path, ".") .. " in the game's panel.", 3) end
    return node
end
function Mods.Panel.click(path) local b = Mods.Panel.button(path); return b ~= nil and Mods.Panel.press(b) end
function Mods.Panel.selected()
    local list = {}
    for name, on in pairs(Mods.Panel.sel) do
        local plr = on and Players:FindFirstChild(name)
        if plr and plr:IsA("Player") then list[#list + 1] = plr end
    end
    return list
end
function Mods.Panel.names()
    local list = {}
    for _, plr in ipairs(Players:GetPlayers()) do list[#list + 1] = plr.Name end
    table.sort(list, function(a, b) return a:lower() < b:lower() end)
    return list
end
function Mods.Panel.row(plr)
    local gui = Mods.Panel.gui()
    local pp = gui and gui:FindFirstChild("PlayerPanel")
    if not pp then return nil end
    local want = "@" .. plr.Name
    for _, list in ipairs({ pp:FindFirstChild("Playing"), pp:FindFirstChild("NotPlaying") }) do
        for _, row in ipairs(list and list:GetChildren() or {}) do
            local u = row:FindFirstChild("Username")
            if u and u:IsA("TextLabel") and u.Text == want then return row end
        end
    end
    return nil
end
function Mods.Panel.player_action(plr, which)
    if not Mods.Panel.owner() then Notify("Panel", "You're not the owner of this training server.", 3); return false end
    local row = Mods.Panel.row(plr)
    local btn = row and row:FindFirstChild(which)
    if not btn then return false end
    return Mods.Panel.press(btn)
end
function Mods.Panel.checked(path)
    local ok, v = pcall(function()
        local f = Mods.Panel.gui().Frame
        for _, part in ipairs(path) do f = f[part] end
        return f.CheckFrame.CheckIcon.Visible
    end)
    if ok then return v end
    return nil
end
function Mods.Panel.options(group, list)
    local names = {}
    pcall(function()
        for _, c in ipairs(Mods.Panel.gui().Frame[group][list]:GetChildren()) do
            if c:IsA("GuiButton") and c.Name ~= "Custom" then names[#names + 1] = c.Name end
        end
    end)
    table.sort(names)
    return names
end
function Mods.Panel.bot_count()
    local ok, n = pcall(function() return tonumber(Mods.Panel.gui().Frame.Bots.Counter.Count.Text:match("^(%d+)")) end)
    return ok and n or nil
end
function Mods.Panel.set_bots(want)
    task.spawn(function()
        for _ = 1, 12 do
            local n = Mods.Panel.bot_count()
            if not n or n == want then return end
            if not Mods.Panel.click({ "Frame", "Bots", n < want and "BotIncrease" or "BotDecrease" }) then return end
            task.wait(0.15)
        end
    end)
end
function Mods.Panel.reset_selected()
    local n = 0
    for _, plr in ipairs(Mods.Panel.selected()) do
        if Mods.Panel.player_action(plr, "Reset") then n = n + 1 end
    end
    return n
end
function Mods.Panel.spam_start()
    local token = {}
    Mods.Panel.token = token
    task.spawn(function()
        local t0 = clock_()
        while Mods.Panel.spam and Mods.Panel.token == token and isLive() do
            if not Mods.Panel.owner() then Notify("Panel", "Spam reset stopped: you're not the owner.", 3); break end
            if Mods.Panel.spam_for > 0 and clock_() - t0 >= Mods.Panel.spam_for then break end
            Mods.Panel.reset_selected()
            task.wait(Mods.Panel.spam_every)
        end
        if Mods.Panel.token == token then
            Mods.Panel.spam, Mods.Panel.token = false, nil
            pcall(function() Toggles.PanelSpamReset:SetValue(false) end)
        end
    end)
end

function Mods.mkPanel()
local PO = Gui.Tabs.Panel:AddLeftGroupbox("Server", "crown")
local PanelStatus = PO:AddLabel("Owner: checking...", true)
local function panelStatus()
    pcall(function()
        PanelStatus:SetText(Mods.Panel.owner() and "Owner: yes -- panel actions work here."
            or "Owner: no -- the server only takes these from its owner.")
    end)
end
PO:AddButton({ Text = "Start match", Func = function() Mods.Panel.click({ "Frame", "Server", "StartRound" }) end })
PO:AddButton({ Text = "End match", Func = function() Mods.Panel.click({ "Frame", "Server", "EndRound" }) end })
PO:AddSlider("PanelBots", { Text = "Bots", Default = 1, Min = 0, Max = 10, Rounding = 0,
    Callback = function(v) Mods.Panel.bots = v end })
PO:AddButton({ Text = "Set bots", Func = function() Mods.Panel.set_bots(Mods.Panel.bots or 1) end })
local PanelDiff = PO:AddDropdown("PanelDifficulty", { Values = {}, Text = "Difficulty",
    Tooltip = "Filled from the game's panel -- press Refresh options if it's empty.",
    Callback = function(v) Mods.Panel.difficulty = v end })
PO:AddButton({ Text = "Set difficulty", Func = function()
    if Mods.Panel.difficulty then Mods.Panel.click({ "Frame", "Bots", "Difficulties", Mods.Panel.difficulty }) end
end })
local PanelMode = PO:AddDropdown("PanelMode", { Values = {}, Text = "Game mode",
    Callback = function(v) Mods.Panel.mode = v end })
PO:AddButton({ Text = "Set game mode", Func = function()
    if Mods.Panel.mode then Mods.Panel.click({ "Frame", "Game", "Modes", Mods.Panel.mode }) end
end })
for _, cb in ipairs({ { "Respawn", { "Bots", "Respawn" } }, { "BotsMove", { "Bots", "Move" } },
        { "AutoStart", { "Server", "AutoStart" } }, { "ChangeAbilitiesMiddleRound", { "Game", "Abilitymidround" } } }) do
    PO:AddButton({ Text = "Toggle " .. cb[1], Func = function()
        Mods.Panel.click({ "Frame", cb[2][1], cb[2][2], "CheckFrame" })
    end })
end
PO:AddButton({ Text = "Refresh options", Func = function()
    pcall(function() PanelDiff:SetValues(Mods.Panel.options("Bots", "Difficulties")) end)
    pcall(function() PanelMode:SetValues(Mods.Panel.options("Game", "Modes")) end)
    panelStatus()
end })

local PP2 = Gui.Tabs.Panel:AddRightGroupbox("Players", "users")
local PanelPlayers = PP2:AddDropdown("PanelPlayers", { Values = Mods.Panel.names(), Default = {}, Multi = true, Text = "Players",
    Searchable = true,
    Callback = function(v)
        Mods.Panel.sel = {}
        for name, on in pairs(type(v) == "table" and v or {}) do if on then Mods.Panel.sel[name] = true end end
    end })
PP2:AddButton({ Text = "Refresh players", Func = function()
    pcall(function() PanelPlayers:SetValues(Mods.Panel.names()) end)
    panelStatus()
end })
PP2:AddButton({ Text = "Reset selected", Func = function()
    local n = Mods.Panel.reset_selected()
    if n == 0 and #Mods.Panel.selected() == 0 then Notify("Panel", "No players selected.", 2) end
end })
PP2:AddButton({ Text = "Add / remove selected", Tooltip = "Adds or removes them from the round queue (the game won't toggle you).",
    Func = function()
        for _, plr in ipairs(Mods.Panel.selected()) do
            if plr ~= LocalPlayer then Mods.Panel.player_action(plr, "Toggle") end
        end
    end })
PP2:AddToggle("PanelSpamReset", { Text = "Spam reset selected", Default = false,
    Tooltip = "Keeps resetting the selected players for the time below, at the speed below. Owner only; stops by itself.",
    Callback = function(v)
        Mods.Panel.spam = v
        if v then
            if #Mods.Panel.selected() == 0 then Notify("Panel", "Select players first.", 2) end
            Mods.Panel.spam_start()
        else Mods.Panel.token = nil end
    end })
local PANEL_FOR = { ["5s"] = 5, ["10s"] = 10, ["30s"] = 30, ["1 min"] = 60, ["5 min"] = 300, ["Until off"] = 0 }
PP2:AddDropdown("PanelSpamFor", { Values = { "5s", "10s", "30s", "1 min", "5 min", "Until off" }, Default = "10s", Text = "For",
    Callback = function(v) Mods.Panel.spam_for = PANEL_FOR[v] or 10 end })
local PANEL_EVERY = { ["0.1s"] = 0.1, ["0.25s"] = 0.25, ["0.5s"] = 0.5, ["1s"] = 1, ["2s"] = 2, ["5s"] = 5 }
PP2:AddDropdown("PanelSpamEvery", { Values = { "0.1s", "0.25s", "0.5s", "1s", "2s", "5s" }, Default = "0.25s", Text = "Every",
    Callback = function(v) Mods.Panel.spam_every = PANEL_EVERY[v] or 0.25 end })
task.defer(panelStatus)
end
function Mods.panelTry()
    if Mods.Panel.built or not isLive() then return end
    local admin = LocalPlayer:GetAttribute("ServerAdminAccess") == true
    if not admin and not (game.PlaceId == Mods.PANEL_PLACE and Mods.Panel.owner()) then return end
    Mods.Panel.built = true
    Gui.Tabs.Panel = Gui.Window:AddTab("Panel", "crown", "Training server owner panel")
    Mods.mkPanel()
end
pcall(Mods.panelTry)
if not Mods.Panel.built then
    task.spawn(function()
        while isLive() and not Mods.Panel.built do
            task.wait(3)
            pcall(Mods.panelTry)
        end
    end)
end

Gui.NR = Gui.Tabs.Misc:AddRightGroupbox("Performance", "cpu")
Gui.NR:AddToggle("NoRender", { Text = "No render", Default = false, Tooltip = "Turns off what's picked below.",
    Callback = function(v) Mods.NoRender:setEnabled(v) end })
Gui.NR:AddDropdown("NoRenderWhat", {
    Values = { "Ability effects", "Parry effects", "Ball trails", "Character effects", "All particles", "Post effects", "Shadows" },
    Default = { "Ability effects", "Parry effects" }, Multi = true, Text = "Removes",
    Tooltip = "Ability effects: spawned ability visuals. Parry effects: the game's hit/parry FX script. Ball trails / Character effects: particles, trails and beams on balls / players. All particles: every particle, trail and beam in the map. Post effects: bloom, blur, color correction, sun rays, depth of field. Shadows: global shadows.",
    Callback = function(v)
        Mods.NR_SEL = {}
        for name, on in pairs(type(v) == "table" and v or {}) do if on then Mods.NR_SEL[name] = true end end
        if Mods.NoRender.on then Mods.NoRender:setEnabled(false); Mods.NoRender:setEnabled(true) end
    end,
})

Mods.Unlock = Feature("UnlockAll")
do
    local U = { bypass = false, saved = setmetatable({}, { __mode = "k" }) }
    local function me(p) return p == nil or p == LocalPlayer end
    local function act(p) return Mods.Unlock.on and not U.bypass and me(p) end
    local function ups(f)
        local g = getupvalues or (debug and debug.getupvalues)
        if type(g) ~= "function" or type(f) ~= "function" then return {} end
        local ok, t = pcall(g, f)
        return ok and type(t) == "table" and t or {}
    end
    local function owned(name)
        U.bypass = true
        local ok, ids = pcall(function() return U.inv.Client:FindItems("Sword", name) end)
        U.bypass = false
        return ok and type(ids) == "table" and ids[1] or nil
    end
    local function nameOf(arg)
        local n = arg:match("^virtual_%d+_Sword_(.+)$")
        if n then return n end
        local it = U.byId and U.byId[arg]
        if it then return it.Name end
        U.bypass = true
        local ok, real = pcall(function() return U.inv.Client:GetItem("Sword", arg) end)
        U.bypass = false
        return ok and type(real) == "table" and type(real.Name) == "string" and real.Name or arg
    end
    local function build()
        if U.byId then return true end
        local ok, base = pcall(U.fn.BuildInventory, U.vi, LocalPlayer, "Sword")
        if not ok or type(base) ~= "table" then return false end
        U.byId, U.byName = base, {}
        for id, it in pairs(base) do U.byName[it.Name] = id end
        return true
    end
    local function patch()
        local f = U.fn
        local over = {
            IsEnabledFor = function(self, p, ...)
                if act(p) then return true end
                return f.IsEnabledFor(self, p, ...)
            end,
            BuildInventory = function(self, p, kind, ...)
                if act(p) then
                    if kind == "Sword" then return table.clone(U.byId) end
                    if not f.IsEnabledFor(self, p) then return nil end
                end
                return f.BuildInventory(self, p, kind, ...)
            end,
            GetItem = function(self, p, kind, id, ...)
                if act(p) then
                    if kind == "Sword" then
                        local it = type(id) == "string" and (U.byId[id] or U.byId[U.byName[id] or ""])
                        return it and table.clone(it) or nil
                    end
                    if not f.IsEnabledFor(self, p) then return nil end
                end
                return f.GetItem(self, p, kind, id, ...)
            end,
            FindItems = function(self, p, kind, name, ...)
                if act(p) then
                    if kind == "Sword" then
                        local id = type(name) == "string" and U.byName[name]
                        return id and { id } or {}
                    end
                    if not f.IsEnabledFor(self, p) then return {} end
                end
                return f.FindItems(self, p, kind, name, ...)
            end,
        }
        for k, v in pairs(over) do
            if not pcall(rawset, U.vi, k, v) then return false end
        end
        return true
    end
    local function unpatch()
        for k, v in pairs(U.fn or {}) do pcall(rawset, U.vi, k, v) end
    end
    local function refresh(on)
        if not U.api then return end
        local n = 0
        for _, cache in pairs(ups(rawget(U.api, "GetSwordData") or U.api.GetSwordData)) do
            local e = type(cache) == "table" and select(2, next(cache)) or nil
            if type(e) == "table" and rawget(e, "OwnedCopies") and rawget(e, "ParsedItemKey") then
                for key, d in pairs(cache) do
                    if on ~= Mods.Unlock.on then return end
                    pcall(function()
                        local c
                        if on then
                            if U.saved[d] == nil then U.saved[d] = d.OwnedCopies:Get() or 0 end
                            c = math.max(U.saved[d], 1)
                        else
                            c = U.saved[d] or d.OwnedCopies:Get() or 0
                            U.saved[d] = nil
                        end
                        d.OwnedCopies:Set(c)
                        U.api:GetItemBaseOwnedState("Sword", U.inv.Client:KeyToItem(key).Name):SetTag(key, c > 0)
                    end)
                    n = n + 1
                    if n % 100 == 0 then task.wait() end
                end
            end
        end
    end
    local function pick(name, real)
        if not Mods.Unlock.on or name == "" then return end
        if real then
            Mods.SkinChanger.setReal(name)
            if Mods.SkinChanger.on then
                pcall(function() Toggles.SkinChanger:SetValue(false) end)
                if Mods.SkinChanger.on then Mods.SkinChanger:setEnabled(false) end
            end
            Notify("Unlock All", "Equipped your " .. name, 2)
            return
        end
        Mods.Skin.name = name
        Mods.saveSkin()
        pcall(function() Options.SkinName:SetValue(name) end)
        if not Mods.SkinChanger.on then pcall(function() Toggles.SkinChanger:SetValue(true) end) end
        if not Mods.SkinChanger.on then Mods.SkinChanger:setEnabled(true) end
        Mods.SkinChanger.apply()
        Notify("Unlock All", "Sword: " .. name, 2)
    end
    local function route(remote, arg)
        if U.skip or type(arg) ~= "string" or not remote:find("RequestEquipSword", 1, true) then return nil end
        local name = nameOf(arg)
        local real = owned(name)
        task.spawn(pick, name, real)
        if real then return "pass", real end
        return "stop", true
    end
    local function body(self, ...)
        if self == U.probe then U.seen = true end
        if Mods.Unlock.on and not (checkcaller and checkcaller()) and getnamecallmethod() == "InvokeServer" and typeof(self) == "Instance" and self.ClassName == "RemoteFunction" then
            local ok, a, v = pcall(route, self.Name, ...)
            if ok and a == "stop" then return v end
            if ok and a == "pass" then return U.old(self, v, select(2, ...)) end
        end
        return U.old(self, ...)
    end
    local function alive()
        if not U.old then return false end
        U.seen = false
        pcall(function() U.probe:GetAttribute("x") end)
        return U.seen
    end
    local function hook()
        U.probe = U.probe or Instance.new("Folder")
        if alive() then return true end
        if not (hookmetamethod and getnamecallmethod) then return false end
        local ok, old = pcall(hookmetamethod, game, "__namecall", newcclosure and newcclosure(body) or body)
        if ok and type(old) == "function" then U.old = old; return true end
        return false
    end
    function Mods.Unlock.start()
        local token = Mods.Unlock._token
        task.spawn(function()
            local ok = pcall(function()
                local sh = ReplicatedStorage:WaitForChild("Shared", 10)
                U.inv = U.inv or require(sh:WaitForChild("Inventory", 10))
                U.vi = U.vi or require(sh.Inventory:WaitForChild("Internal", 10):WaitForChild("VirtualInventory", 10))
            end)
            if not ok or not U.vi or not U.inv or not Mods.Unlock:alive(token) then
                if Mods.Unlock:alive(token) then Notify("Unlock All", "Couldn't load the game's inventory.", 4) end
                return
            end
            U.fn = U.fn or { IsEnabledFor = U.vi.IsEnabledFor, BuildInventory = U.vi.BuildInventory, GetItem = U.vi.GetItem, FindItems = U.vi.FindItems }
            if not build() then Notify("Unlock All", "Couldn't read the sword list.", 4); return end
            if not patch() then unpatch(); Notify("Unlock All", "Couldn't patch the inventory.", 4); return end
            pcall(function() U.api = U.api or require(ReplicatedStorage.Controllers.UI.ShopControllerAPI) end)
            if U.api and not U.setEq and type(U.api.SetEquipped) == "function" then
                local orig = U.api.SetEquipped
                local ok = pcall(rawset, U.api, "SetEquipped", function(self, kind, id, ...)
                    if not (Mods.Unlock.on and kind == "Sword" and type(id) == "string") then return orig(self, kind, id, ...) end
                    local name = nameOf(id)
                    local real = owned(name)
                    task.spawn(pick, name, real)
                    if not real then return true end
                    U.skip = true
                    local r = table.pack(pcall(orig, self, kind, real, ...))
                    U.skip = false
                    if r[1] then return table.unpack(r, 2, r.n) end
                    return false
                end)
                if ok then U.setEq = orig end
            end
            refresh(true)
            for _ = 1, 50 do
                if not Mods.Unlock:alive(token) then return end
                if Parry.hookState() == "down" then break end
                task.wait(0.1)
            end
            if not hook() then Notify("Unlock All", "No namecall hook: equips won't switch the sword.", 4); return end
            Mods.Unlock:loop(1, function() if Parry.hookState() == "down" then hook() end end)
        end)
    end
    function Mods.Unlock.stop()
        unpatch()
        if U.api and U.setEq then pcall(rawset, U.api, "SetEquipped", U.setEq); U.setEq = nil end
        task.spawn(refresh, false)
    end
end

Gui.UA = Gui.Tabs.Misc:AddRightGroupbox("Unlock All", "unlock")
Gui.UA:AddToggle("UnlockAll", { Text = "Unlock all swords", Default = false,
    Tooltip = "Shows every sword as owned in your inventory (only you see it). Equipping one puts it on with the skin changer.",
    Callback = function(v) Mods.Unlock:setEnabled(v) end })

Mods.BetterUI = Feature("BetterUI")
do
    local B = { radius = 10, accent = Color3.fromRGB(110, 140, 255), recolor = true, art = true, corners = true, depth = true,
        outlines = true, scroll = true, saved = {}, made = {}, dark = {}, queue = {} }
    Mods.BetterCfg = B
    local function keep(o, prop)
        local t = B.saved[o]
        if not t then t = {}; B.saved[o] = t end
        if t[prop] == nil then t[prop] = o[prop] end
    end
    local function make(class, parent)
        local i = Instance.new(class)
        i.Name = "BetterUI"
        B.made[i] = true
        i.Parent = parent
        return i
    end
    local function surface(c)
        local h, sat, v = c:ToHSV()
        local ah = B.accent:ToHSV()
        if sat < 0.28 then return Color3.fromHSV(ah, 0.38 - v * 0.12, 0.07 + v * 0.17), true end
        return Color3.fromHSV(h, math.min(sat * 0.9, 0.82), math.clamp(v * 0.95, 0.25, 0.92)), false
    end
    local function onDark(o)
        for _ = 1, 4 do
            o = o.Parent
            if not o then return false end
            if B.dark[o] then return true end
            if o:IsA("GuiObject") and o.BackgroundTransparency < 0.5 then return false end
        end
        return false
    end
    local function style(o)
        if B.made[o] or not o.Parent then return end
        if o:IsA("ScrollingFrame") then
            if B.scroll then
                keep(o, "ScrollBarThickness"); keep(o, "ScrollBarImageColor3"); keep(o, "ScrollBarImageTransparency")
                o.ScrollBarThickness = math.min(o.ScrollBarThickness, 4)
                o.ScrollBarImageColor3, o.ScrollBarImageTransparency = B.accent, 0.2
            end
            return
        end
        if not o:IsA("GuiObject") then return end
        local gui = o:FindFirstAncestorOfClass("ScreenGui")
        local hotbar = gui ~= nil and gui.Name == "Hotbar"
        local text = o:IsA("TextLabel") or o:IsA("TextButton") or o:IsA("TextBox")
        local image = o:IsA("ImageLabel") or o:IsA("ImageButton")
        local size, cam = o.AbsoluteSize, Workspace.CurrentCamera
        local vp = cam and cam.ViewportSize or Vector2.new(1920, 1080)
        local full = size.X > vp.X * 0.7 and size.Y > vp.Y * 0.7
        local thin = size.X > 0 and math.min(size.X, size.Y) < 6
        local solid = o.BackgroundTransparency < 0.95 and (text or image or o:IsA("Frame"))
        if solid and B.recolor and not full and not hotbar then
            local c, neutral = surface(o.BackgroundColor3)
            keep(o, "BackgroundColor3")
            o.BackgroundColor3 = c
            if neutral then
                B.dark[o] = true
                if o.BackgroundTransparency < 0.1 and not thin then
                    keep(o, "BackgroundTransparency")
                    o.BackgroundTransparency = 0.1
                end
            end
        end
        if text and B.recolor and not hotbar then
            local _, sat, v = o.TextColor3:ToHSV()
            if v < 0.4 and sat < 0.4 and (B.dark[o] or onDark(o)) then
                keep(o, "TextColor3")
                o.TextColor3 = Color3.fromRGB(236, 239, 250)
            end
        end
        if image and B.art and not hotbar and o.ScaleType == Enum.ScaleType.Slice and not full then
            local _, sat, v = o.ImageColor3:ToHSV()
            if sat < 0.2 and v > 0.5 then
                local ah = B.accent:ToHSV()
                keep(o, "ImageColor3")
                o.ImageColor3 = Color3.fromHSV(ah, 0.3, v)
            end
        end
        if not solid or full or thin then return end
        if B.corners and B.radius > 0 and not o:FindFirstChildOfClass("UICorner") then
            make("UICorner", o).CornerRadius = UDim.new(0, B.radius)
        end
        if hotbar then return end
        if B.depth and not o:FindFirstChildOfClass("UIGradient") then
            local g = make("UIGradient", o)
            g.Rotation = 90
            g.Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(176, 180, 200))
        end
        local button = o:IsA("GuiButton")
        local panel = o:IsA("Frame") and size.X >= 90 and size.Y >= 40
        if B.outlines and (button or panel) and not o:FindFirstChildOfClass("UIStroke") then
            local st = make("UIStroke", o)
            st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
            st.Thickness, st.Color, st.Transparency = button and 1.5 or 1, B.accent, button and 0.25 or 0.6
        end
    end
    function Mods.BetterUI.start()
        local token = Mods.BetterUI._token
        local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
        if not pg then return end
        B.queue = pg:GetDescendants()
        Mods.BetterUI:connect(pg.DescendantAdded, function(o) if not B.made[o] then B.queue[#B.queue + 1] = o end end)
        Mods.BetterUI:connect(pg.DescendantRemoving, function(o) B.saved[o] = nil; B.made[o] = nil; B.dark[o] = nil end)
        task.spawn(function()
            while Mods.BetterUI:alive(token) do
                local q = B.queue
                B.queue = {}
                for i = 1, #q do
                    pcall(style, q[i])
                    if i % 200 == 0 then
                        task.wait()
                        if not Mods.BetterUI:alive(token) then return end
                    end
                end
                task.wait(0.1)
            end
        end)
    end
    function Mods.BetterUI.stop()
        local saved, made = B.saved, B.made
        B.saved, B.made, B.dark, B.queue = {}, {}, {}, {}
        for o, props in pairs(saved) do
            for k, v in pairs(props) do pcall(function() o[k] = v end) end
        end
        for i in pairs(made) do pcall(function() i:Destroy() end) end
    end
    function Mods.BetterUI.redo()
        if not Mods.BetterUI.on or B.pending then return end
        B.pending = true
        task.delay(0.3, function()
            B.pending = false
            if Mods.BetterUI.on and isLive() then Mods.BetterUI:setEnabled(false); Mods.BetterUI:setEnabled(true) end
        end)
    end
end

Gui.BU = Gui.Tabs.UI:AddLeftGroupbox("Better UI", "sparkles")
Gui.BU:AddToggle("BetterUI", { Text = "Better UI", Default = false,
    Tooltip = "Gives Blade Ball's own menus a dark theme in your accent color: recolored panels, accent outlines, rounded corners, shading and slim scrollbars. Fonts are left alone. Turning it off puts everything back exactly.",
    Callback = function(v) Mods.BetterUI:setEnabled(v) end })
Gui.BU:AddLabel("Accent color"):AddColorPicker("BetterUIAccent", { Default = Color3.fromRGB(110, 140, 255), Title = "Better UI accent",
    Callback = function(v) Mods.BetterCfg.accent = v; Mods.BetterUI.redo() end })
Gui.BU:AddSlider("BetterUIRadius", { Text = "Corner roundness", Default = 10, Min = 0, Max = 20, Rounding = 0, Suffix = " px",
    Callback = function(v) Mods.BetterCfg.radius = v; Mods.BetterUI.redo() end })
Gui.BP = Gui.Tabs.UI:AddRightGroupbox("Parts", "list-checks")
for _, e in ipairs({ { "BetterUIRecolor", "Dark theme colors", "recolor" }, { "BetterUIArt", "Tint panel art", "art" },
        { "BetterUIOutlines", "Accent outlines", "outlines" }, { "BetterUICorners", "Rounded corners", "corners" },
        { "BetterUIDepth", "Shading", "depth" }, { "BetterUIScroll", "Slim scrollbars", "scroll" } }) do
    Gui.BP:AddToggle(e[1], { Text = e[2], Default = true, Callback = function(v) Mods.BetterCfg[e[3]] = v; Mods.BetterUI.redo() end })
end

local function set(label, text) if label then pcall(function() label:SetText(text) end) end end
StatusHook = function(s, armed)
    if not s then
        set(Gui.CapLabel, armed and "Capture: asleep in the lobby -- wakes when you join a round" or "Capture: off (turn on auto parry or spam)")
        set(Gui.SpamRateLabel, "Actual: 0/s"); set(Gui.ClashLabel, "Status: off")
        return
    end
    Parry.drainLog()
    if not Library.Toggled then return end
    set(Gui.CapLabel, "Capture: " .. s.armed)
    set(Gui.SpamRateLabel, ("Actual: %d/s of %d (%s, %s)"):format(math.floor(s.rate + 0.5), math.floor((s.target or 0) + 0.5), tostring(s.speed_mode), s.manual))
    set(Gui.ClashLabel, "Status: " .. s.clash)
    if Gui.TimingLabel then set(Gui.TimingLabel, table.concat(Parry.timingLines(), "\n")) end
end
UiTick = function(rate) Orb.tick(rate) end

Mods.DebugCfg = { Size = 1 }
Mods.DebugUI = Feature("DebugUI")
function Mods.DebugUI.start()
    Parry.DBG.on = true
    local W0, H0 = 360, 330
    local gui = Instance.new("ScreenGui"); gui.Name = randName(); gui.ResetOnSpawn = false
    gui.IgnoreGuiInset = true; gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling; gui.DisplayOrder = 1000
    local frame = Instance.new("Frame"); frame.Size = UDim2.fromOffset(W0, H0); frame.Position = UDim2.fromOffset(16, 90)
    frame.BackgroundColor3 = Color3.fromRGB(12, 12, 16); frame.BackgroundTransparency = 0.15
    frame.BorderSizePixel = 0; frame.Active = true; frame.Parent = gui
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 8)
    local stroke = Instance.new("UIStroke", frame); stroke.Color = Color3.fromRGB(70, 70, 85)
    local scale = Instance.new("UIScale", frame)
    local function label(y, h, size, font)
        local l = Instance.new("TextLabel", frame)
        l.Position, l.Size = UDim2.fromOffset(8, y), UDim2.new(1, -16, 0, h)
        l.BackgroundTransparency = 1; l.TextColor3 = Color3.fromRGB(235, 235, 240)
        l.Font = font or Enum.Font.Code; l.TextSize = size or 12
        l.TextXAlignment = Enum.TextXAlignment.Left; l.TextYAlignment = Enum.TextYAlignment.Top
        l.TextWrapped = true; l.RichText = false; l.Text = ""
        return l
    end
    local title = label(5, 16, 13, Enum.Font.GothamBold); title.Text = "Debug  (drag to move)"
    local live = label(24, 128)
    local sep = Instance.new("Frame", frame); sep.Position, sep.Size = UDim2.fromOffset(8, 155), UDim2.new(1, -16, 0, 1)
    sep.BackgroundColor3 = Color3.fromRGB(70, 70, 85); sep.BorderSizePixel = 0
    local events = label(160, H0 - 166)
    events.ClipsDescendants = true
    hideGui(gui)
    Mods.DebugUI:own(gui)

    local function fit()
        local cam = Workspace.CurrentCamera
        local vp = cam and cam.ViewportSize or Vector2.new(800, 600)
        local s = math.min(Mods.DebugCfg.Size, (vp.X * 0.96) / W0, (vp.Y * 0.92) / H0)
        scale.Scale = math.max(s, 0.3)
    end
    local function place(x, y)
        local cam = Workspace.CurrentCamera
        local vp, sz = cam and cam.ViewportSize or Vector2.new(800, 600), frame.AbsoluteSize
        x = math.clamp(x, 0, math.max(vp.X - sz.X, 0))
        y = math.clamp(y, 0, math.max(vp.Y - sz.Y, 0))
        frame.Position = UDim2.fromOffset(x, y)
    end
    local drag
    local function grab(i)
        local t = i.UserInputType
        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
            drag = { at = i.Position, from = frame.AbsolutePosition, input = t }
        end
    end
    Mods.DebugUI:connect(frame.InputBegan, grab)
    for _, c in ipairs(frame:GetChildren()) do
        if c:IsA("GuiObject") then Mods.DebugUI:connect(c.InputBegan, grab) end
    end
    Mods.DebugUI:connect(UserInputService.InputChanged, function(i)
        if not drag then return end
        local t = i.UserInputType
        if t == Enum.UserInputType.MouseMovement or t == Enum.UserInputType.Touch then
            local d = i.Position - drag.at
            place(drag.from.X + d.X, drag.from.Y + d.Y)
        end
    end)
    Mods.DebugUI:connect(UserInputService.InputEnded, function(i)
        local t = i.UserInputType
        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then drag = nil end
    end)

    Mods.DebugUI:loop(0.1, function()
        fit()
        if not drag then place(frame.AbsolutePosition.X, frame.AbsolutePosition.Y) end
        local ok, lines = pcall(Parry.debugLines)
        live.Text = ok and table.concat(lines, "\n") or ("debug error: " .. tostring(lines))
        local now, out, list = os.clock(), {}, Parry.DBG.list
        for i = #list, math.max(#list - 13, 1), -1 do
            local e = list[i]
            out[#out + 1] = ("%5.1fs  %s"):format(now - e.t, e.text)
        end
        events.Text = #out > 0 and table.concat(out, "\n") or "(no events yet -- they show here as they happen)"
    end)
end
function Mods.DebugUI.stop() Parry.DBG.on = false end

Gui.DBGTM = Gui.Tabs.Debug:AddRightGroupbox("Timing", "timer")
Gui.TimingLabel = Gui.DBGTM:AddLabel("Timing: turn on auto parry and play a few parries.", true)
Gui.DBGTM:AddLabel("'into the parry' = how long after your parry was up the ball landed (half the window = perfectly centred). Correction - = firing earlier than planned because balls landed sooner. Not taken = the server ignored a remote parry (bad capture).", true)
Gui.REC = Gui.Tabs.Debug:AddRightGroupbox("Ball recorder", "disc")
Mods.RecMinutes = 10
Gui.REC:AddToggle("RecordBalls", {
    Text = "Record ball behaviour", Default = false,
    Tooltip = "Records every ball (speed, curve, who sent it where), your parries and how each ended (landed / early / late by how much), clashes and spam rates, deaths and your ping, for the minutes below. Saved as text under 2MB in your executor's workspace folder: BladeBall/rec_<date>.txt. Send that file to tune auto parry and spam. Turn auto parry / spam on as you normally play.",
    Callback = function(v)
        if v then
            if not (writefile or appendfile) then Notify("Recorder", "This executor can't write files: use Copy recording when it's done.", 5) end
            Parry.Rec.start(Mods.RecMinutes)
            Engine.want("recorder", true)
        else
            Parry.Rec.stop("turned off")
            Engine.want("recorder", false)
        end
    end,
})
Gui.REC:AddSlider("RecordMinutes", {
    Text = "Minutes", Default = 10, Min = 1, Max = 30, Rounding = 0, Suffix = " min",
    Callback = function(v) Mods.RecMinutes = v end,
})
Gui.RecLabel = Gui.REC:AddLabel("Not recording", true)
Gui.REC:AddButton({ Text = "Copy recording", Func = function()
    local text = Parry.Rec.text()
    if text == "" then Notify("Recorder", "Nothing recorded yet.", 3); return end
    if setclipboard then setclipboard(text); Notify("Recorder", ("Copied %d KB."):format(math.floor(#text / 1024)), 3)
    else Notify("Recorder", "This executor can't copy to the clipboard.", 4) end
end })
Parry.onRecEnd = function(why)
    pcall(function() Toggles.RecordBalls:SetValue(false) end)
    Notify("Recorder", ("Done (%s): %s"):format(tostring(why), tostring(Parry.Rec.path)), 6)
end
task.spawn(function()
    while isLive() do
        pcall(function() Gui.RecLabel:SetText(Parry.Rec.status()) end)
        task.wait(1)
    end
end)
Gui.DBGB = Gui.Tabs.Debug:AddLeftGroupbox("Debug overlay", "bug")
Gui.DBGB:AddToggle("DebugUI", {
    Text = "Debug overlay", Default = false,
    Tooltip = "On-screen panel: live ping / reach / feed / capture / gate / the ball on you and the last decision, plus the newest events (retargets, fires, landed / missed, their parries, captures).",
    Callback = function(v) Mods.DebugUI:setEnabled(v) end,
})
Gui.DBGB:AddSlider("DebugUISize", {
    Text = "Size", Default = 100, Min = 50, Max = 200, Rounding = 0, Suffix = "%",
    Tooltip = "It never gets bigger than the screen, whatever this says.",
    Callback = function(v) Mods.DebugCfg.Size = v / 100 end,
})
Gui.DBGB:AddButton({ Text = "Clear events", Func = function() table.clear(Parry.DBG.list) end })

Mods.PcMoveCfg = { Snap = true, bind = nil, cur = nil }
Mods.PcMove = Feature("PcMove")
function Mods.PcMove.start()
    local name = randName()
    Mods.PcMoveCfg.bind = name
    pcall(function()
        RunService:BindToRenderStep(name, Enum.RenderPriority.Input.Value + 1, function()
            if not isLive() then return end
            local char = LocalPlayer.Character
            local hum = char and char:FindFirstChildOfClass("Humanoid")
            if not hum or hum.Health <= 0 then return end
            local md = hum.MoveDirection
            local flat = Vector3.new(md.X, 0, md.Z)
            if flat.Magnitude < 0.05 then Mods.PcMoveCfg.cur = nil; return end
            local dir = flat.Unit
            if Mods.PcMoveCfg.Snap then
                local cam = Workspace.CurrentCamera
                if cam then
                    local f = Vector3.new(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
                    local r = Vector3.new(cam.CFrame.RightVector.X, 0, cam.CFrame.RightVector.Z)
                    if f.Magnitude > 0.01 and r.Magnitude > 0.01 then
                        f, r = f.Unit, r.Unit
                        local a, step = math.atan2(dir:Dot(r), dir:Dot(f)), math.pi / 4
                        local function off(idx)
                            local d = (a - idx * step + math.pi) % (2 * math.pi) - math.pi
                            return math.abs(d)
                        end
                        local best, bestD
                        for idx = 0, 7 do
                            local d = off(idx) - (idx % 2 == 0 and math.rad(8) or 0)
                            if not bestD or d < bestD then best, bestD = idx, d end
                        end
                        local cur = Mods.PcMoveCfg.cur
                        if cur and cur ~= best and off(cur) < step / 2 + math.rad(15) then best = cur end
                        Mods.PcMoveCfg.cur = best
                        local sa = best * step
                        dir = f * math.cos(sa) + r * math.sin(sa)
                    end
                end
            end
            hum:Move(dir, false)
        end)
    end)
end
function Mods.PcMove.stop()
    if Mods.PcMoveCfg.bind then pcall(function() RunService:UnbindFromRenderStep(Mods.PcMoveCfg.bind) end) end
    Mods.PcMoveCfg.bind = nil
end

Gui.DBGM = Gui.Tabs.Debug:AddLeftGroupbox("Movement", "gamepad-2")
Gui.DBGM:AddToggle("PcMovement", {
    Text = "PC-style movement", Default = false,
    Tooltip = "Mobile thumbstick moves like WASD: any tilt is full walk speed (no slow part-tilt walking).",
    Callback = function(v) Mods.PcMove:setEnabled(v) end,
})
Gui.DBGM:AddToggle("PcMovementSnap", {
    Text = "Snap to 8 directions", Default = true,
    Tooltip = "Like W, A, S, D and the diagonals: the stick's direction rounds to the nearest of 8, relative to the camera.",
    Callback = function(v) Mods.PcMoveCfg.Snap = v end,
})

Gui.DBGT = Gui.Tabs.Debug:AddRightGroupbox("Experimental", "flask-conical")
Gui.DBGT:AddButton({
    Text = "Capture without parrying (this server)",
    Tooltip = "Arms auto parry with NO parry and NO hook: reads the game's parry sender (require + upvalue reads, raw only) and asks its own token function for the key on a game-env thread. For this server only. Experimental -- if it ever kicks, drop it.",
    Func = function()
        task.spawn(function()
            local ok, ok2, why = pcall(Parry.hooklessCapture)
            if ok and ok2 then
                Notify("Hookless capture", "Armed with no parry -- auto parry is ready for this server.", 5)
            else
                Notify("Hookless capture", "Didn't work: " .. tostring(ok and why or ok2) .. " (details in the debug overlay / log)", 6)
            end
        end)
    end,
})
Gui.DBGB:AddLabel("Times in the event list are seconds ago. 'lands a / b / c' = earliest / likely / latest time the ball lands after a parry sent now would be up; 'fires at' = when auto parry sends it; 'reach' = your ping delay.", true)

Library:OnUnload(function()
    for _, f in pairs(Features) do pcall(function() f:setEnabled(false) end) end
    pcall(Orb.hide)
    Engine.users = {}
    pcall(Engine.disarm)
    pcall(Engine.stop)
    pcall(function() Flight.kick_conn:Disconnect() end)
    if genv.__BladeBallInstance == INSTANCE then genv.__BladeBallInstance = nil end
end)

genv.__BladeBallShutdown = function()
    for _, f in pairs(Features) do pcall(function() f:setEnabled(false) end) end
    pcall(Orb.hide)
    Engine.users = {}
    pcall(Engine.disarm)
    pcall(Engine.stop)
    pcall(function() Flight.kick_conn:Disconnect() end)
    pcall(function() Library:Unload() end)
    if genv.__BladeBallInstance == INSTANCE then genv.__BladeBallInstance = nil end
end

if getgenv().BBStop == 3 then Flight.write("BBStop 3: whole menu + config loaded, stopping before the loaded notice") end
Notify("Blade Ball", "Rewrite " .. SCRIPT_VERSION .. " loaded. " .. (touchUI and "Tap the menu button to open." or "LeftControl toggles the menu."), 5)

end)

