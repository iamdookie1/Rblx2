--// RoChess! (1 Elo Chess) ------------------------------------------------------------------------
-- Both RoChess games: game 10768845402 and game 10773907070 (place 130878180532794, built against
-- version 571 of its client). Built on Vanta (Ui3 repo). Works with touch and mouse.
--
-- How the game works (as the client shows it, from the dumps):
--   App       ReplicatedStorage.ChessClient.App is the whole client. app.session is the game on the
--             board (kind "bot", "online", "puzzle", "rush", "analysis", "idle", ...), app.board is the
--             BoardView. A move you make with your finger goes board:commit(from, to, promo) ->
--             board.onMove -> app.onBoardMove -> app.commitMove, which sends it to the server for
--             online games (squares are 1..64 from a8, promo 5/4/3/2 = q/r/b/n).
--   Session   ucis (moves so far), startFen, myColor (1 white / -1 black), viewPly, over, result,
--             isMyTurn(), variant / vdef for variant games, pz for puzzles (sol, step, busy, done).
--   Bots      app.startBotGame(id, "white"/"black"/nil). Bots from 1100 up think on the server
--             (VortexBot -> VortexThink); the Analysis page asks the server's engine through
--             VortexBot.analyse (VortexAnalyse).
--   Online    app.startSearch(timeControl) queues, app.newGame() queues the same again.
--   Requests  app.request({ type = ... }) -> Remotes.Request: claimTask, redeemCode, openCrate, ...
--
-- What the newer client reports about your online games (sent with every move, from ply 10, on
-- your turn): how often the game's own Bot searched your live position, how often an arrow was
-- drawn from one of your pieces through board:setArrow, how many times app.debug was called, how
-- many moves went through app.onBoardMove without a board press, and how many inputs you made
-- since your last move. So in online games this script only thinks with its own engine, draws its
-- arrow with BoardView's own method (not the board's reporting copy), plays through board:commit
-- like a finger does, counts a couple of inputs per move and never calls app.debug.
-- The game's engine check hands the game's Bot the same position flipped (board mirrored, colours
-- swapped): a different FEN, so the client's check never matches, and the move is flipped back.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
local SCRIPT_URL = "https://raw.githubusercontent.com/iamdookie1/Rblx2/main/Games/RoChess.lua"

local BRAIN_SRC = [==========[return (function(cfg)
    cfg = type(cfg) == "table" and cfg or {}
    local band, bxor = bit32.band, bit32.bxor
    local clock = os.clock
    local abs, min, max, floor, log = math.abs, math.min, math.max, math.floor, math.log

    local INF = 1000000
    local MATE = 100000
    local MATE_BOUND = MATE - 1000
    local MAXPLY = 100
    local EXACT, LOWER, UPPER = 0, 1, 2
    local START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

    local OFF_N = { 33, 31, 18, 14, -14, -18, -31, -33 }
    local OFF_K = { 17, 16, 15, 1, -1, -15, -16, -17 }
    local OFF_B = { 17, 15, -15, -17 }
    local OFF_R = { 16, 1, -1, -16 }
    local PVAL = { 100, 320, 330, 500, 950, 20000 }
    local PHASE = { 0, 1, 1, 2, 4, 0 }
    local MGV = { 82, 337, 365, 477, 1025, 0 }
    local EGV = { 94, 281, 297, 512, 936, 0 }

    local MGP = {
        {
            0, 0, 0, 0, 0, 0, 0, 0,
            98, 134, 61, 95, 68, 126, 34, -11,
            -6, 7, 26, 31, 65, 56, 25, -20,
            -14, 13, 6, 21, 23, 12, 17, -23,
            -27, -2, -5, 12, 17, 6, 10, -25,
            -26, -4, -4, -10, 3, 3, 33, -12,
            -35, -1, -20, -23, -15, 24, 38, -22,
            0, 0, 0, 0, 0, 0, 0, 0,
        },
        {
            -167, -89, -34, -49, 61, -97, -15, -107,
            -73, -41, 72, 36, 23, 62, 7, -17,
            -47, 60, 37, 65, 84, 129, 73, 44,
            -9, 17, 19, 53, 37, 69, 18, 22,
            -13, 4, 16, 13, 28, 19, 21, -8,
            -23, -9, 12, 10, 19, 17, 25, -16,
            -29, -53, -12, -3, -1, 18, -14, -19,
            -105, -21, -58, -33, -17, -28, -19, -23,
        },
        {
            -29, 4, -82, -37, -25, -42, 7, -8,
            -26, 16, -18, -13, 30, 59, 18, -47,
            -16, 37, 43, 40, 35, 50, 37, -2,
            -4, 5, 19, 50, 37, 37, 7, -2,
            -6, 13, 13, 26, 34, 12, 10, 4,
            0, 15, 15, 15, 14, 27, 18, 10,
            4, 15, 16, 0, 7, 21, 33, 1,
            -33, -3, -14, -21, -13, -12, -39, -21,
        },
        {
            32, 42, 32, 51, 63, 9, 31, 43,
            27, 32, 58, 62, 80, 67, 26, 44,
            -5, 19, 26, 36, 17, 45, 61, 16,
            -24, -11, 7, 26, 24, 35, -8, -20,
            -36, -26, -12, -1, 9, -7, 6, -23,
            -45, -25, -16, -17, 3, 0, -5, -33,
            -44, -16, -20, -9, -1, 11, -6, -71,
            -19, -13, 1, 17, 16, 7, -37, -26,
        },
        {
            -28, 0, 29, 12, 59, 44, 43, 45,
            -24, -39, -5, 1, -16, 57, 28, 54,
            -13, -17, 7, 8, 29, 56, 47, 57,
            -27, -27, -16, -16, -1, 17, -2, 1,
            -9, -26, -9, -10, -2, -4, 3, -3,
            -14, 2, -11, -2, -5, 2, 14, 5,
            -35, -8, 11, 2, 8, 15, -3, 1,
            -1, -18, -9, 10, -15, -25, -31, -50,
        },
        {
            -65, 23, 16, -15, -56, -34, 2, 13,
            29, -1, -20, -7, -8, -4, -38, -29,
            -9, 24, 2, -16, -20, 6, 22, -22,
            -17, -20, -12, -27, -30, -25, -14, -36,
            -49, -1, -27, -39, -46, -44, -33, -51,
            -14, -14, -22, -46, -44, -30, -15, -27,
            1, 7, -8, -64, -43, -16, 9, 8,
            -15, 36, 12, -54, 8, -28, 24, 14,
        },
    }

    local EGP = {
        {
            0, 0, 0, 0, 0, 0, 0, 0,
            178, 173, 158, 134, 147, 132, 165, 187,
            94, 100, 85, 67, 56, 53, 82, 84,
            32, 24, 13, 5, -2, 4, 17, 17,
            13, 9, -3, -7, -7, -8, 3, -1,
            4, 7, -6, 1, 0, -5, -1, -8,
            13, 8, 8, 10, 13, 0, 2, -7,
            0, 0, 0, 0, 0, 0, 0, 0,
        },
        {
            -58, -38, -13, -28, -31, -27, -63, -99,
            -25, -8, -25, -2, -9, -25, -24, -52,
            -24, -20, 10, 9, -1, -9, -19, -41,
            -17, 3, 22, 22, 22, 11, 8, -18,
            -18, -6, 16, 25, 16, 17, 4, -18,
            -23, -3, -1, 15, 10, -3, -20, -22,
            -42, -20, -10, -5, -2, -20, -23, -44,
            -29, -51, -23, -15, -22, -18, -50, -64,
        },
        {
            -14, -21, -11, -8, -7, -9, -17, -24,
            -8, -4, 7, -12, -3, -13, -4, -14,
            2, -8, 0, -1, -2, 6, 0, 4,
            -3, 9, 12, 9, 14, 10, 3, 2,
            -6, 3, 13, 19, 7, 10, -3, -9,
            -12, -3, 8, 10, 13, 3, -7, -15,
            -14, -18, -7, -1, 4, -9, -15, -27,
            -23, -9, -23, -5, -9, -16, -5, -17,
        },
        {
            13, 10, 18, 15, 12, 12, 8, 5,
            11, 13, 13, 11, -3, 3, 8, 3,
            7, 7, 7, 5, 4, -3, -5, -3,
            4, 3, 13, 1, 2, 1, -1, 2,
            3, 5, 8, 4, -5, -6, -8, -11,
            -4, 0, -5, -1, -7, -12, -8, -16,
            -6, -6, 0, 2, -9, -9, -11, -3,
            -9, 2, 3, -1, -5, -13, 4, -20,
        },
        {
            -9, 22, 22, 27, 27, 19, 10, 20,
            -17, 20, 32, 41, 58, 25, 30, 0,
            -20, 6, 9, 49, 47, 35, 19, 9,
            3, 22, 24, 45, 57, 40, 57, 36,
            -18, 28, 19, 47, 31, 34, 39, 23,
            -16, -27, 15, 6, 9, 17, 10, 5,
            -22, -23, -30, -16, -16, -23, -36, -32,
            -33, -28, -22, -43, -5, -32, -20, -41,
        },
        {
            -74, -35, -18, -18, -11, 15, 4, -17,
            -12, 17, 14, 17, 17, 38, 23, 11,
            10, 17, 23, 15, 20, 45, 44, 13,
            -8, 22, 24, 27, 26, 33, 26, 3,
            -18, -4, 21, 24, 27, 23, 9, -11,
            -19, -3, 11, 21, 23, 16, 7, -9,
            -27, -11, 4, 13, 14, 4, -5, -17,
            -53, -34, -21, -11, -28, -14, -24, -43,
        },
    }

    local PASS_MG = { 0, 5, 10, 15, 30, 55, 90, 0 }
    local PASS_EG = { 0, 10, 15, 30, 55, 95, 150, 0 }

    local SQ = {}
    for r = 0, 7 do
        for f = 0, 7 do
            SQ[#SQ + 1] = r * 16 + f
        end
    end

    local function rnd()
        return math.random(0, 65535) * 65536 + math.random(0, 65535)
    end

    local MGT, EGT, Z1, Z2 = {}, {}, {}, {}
    for t = 1, 6 do
        for c = 0, 1 do
            local code = t + c * 8
            local mgt, egt, z1, z2 = {}, {}, {}, {}
            for r = 0, 7 do
                for f = 0, 7 do
                    local sq = r * 16 + f
                    local i = (c == 0 and (7 - r) * 8 + f or r * 8 + f) + 1
                    mgt[sq] = MGV[t] + MGP[t][i]
                    egt[sq] = EGV[t] + EGP[t][i]
                    z1[sq] = rnd()
                    z2[sq] = rnd()
                end
            end
            MGT[code], EGT[code], Z1[code], Z2[code] = mgt, egt, z1, z2
        end
    end

    local ZS1, ZS2 = rnd(), rnd()
    local ZC1, ZC2, ZE1, ZE2 = {}, {}, {}, {}
    for i = 0, 15 do
        ZC1[i], ZC2[i] = rnd(), rnd()
    end
    for i = 0, 7 do
        ZE1[i], ZE2[i] = rnd(), rnd()
    end

    local CM = {}
    for i = 0, 127 do
        CM[i] = 15
    end
    CM[0], CM[4], CM[7] = 13, 12, 14
    CM[112], CM[116], CM[119] = 7, 3, 11

    local LMR = {}
    for d = 1, 64 do
        LMR[d] = {}
        for m = 1, 64 do
            LMR[d][m] = floor(0.8 + log(d) * log(m) / 2.4)
        end
    end

    local board = {}
    for i = 0, 127 do
        board[i] = 0
    end
    local cnt = {}
    for i = 0, 15 do
        cnt[i] = 0
    end
    local kingSq = { [0] = 4, [1] = 116 }
    local side, castle, ep, half = 0, 0, -1, 0
    local h1, h2, ph1, ph2 = 0, 0, 0, 0
    local mg, eg, phase = 0, 0, 0

    local sp, hp = 0, 0
    local STM, SCap, SC, SE, SH, S1, S2, SP1, SP2 = {}, {}, {}, {}, {}, {}, {}, {}, {}
    local HH1, HH2 = {}, {}

    local TBITS = cfg.ttBits or 2 ^ 18
    local TMASK = TBITS - 1
    local TK1 = table.create(TBITS, -1)
    local TK2 = table.create(TBITS, -1)
    local TMV = table.create(TBITS, 0)
    local TDP = table.create(TBITS, 0)
    local TSC = table.create(TBITS, 0)
    local TFL = table.create(TBITS, 0)

    local PBITS = 2 ^ 14
    local PMASK = PBITS - 1
    local PK1 = table.create(PBITS, -1)
    local PK2 = table.create(PBITS, -1)
    local PM = table.create(PBITS, 0)
    local PE = table.create(PBITS, 0)

    local HIST = {}
    for c = 0, 15 do
        HIST[c] = table.create(128, 0)
        HIST[c][0] = 0
    end
    local K1, K2 = {}, {}
    local ML, MS, QT, SEV = {}, {}, {}, {}
    for p = 0, MAXPLY + 2 do
        ML[p], MS[p], QT[p], SEV[p] = {}, {}, {}, 0
        K1[p], K2[p] = 0, 0
    end

    local nodes, deadline, hardDeadline, sliceStart, stopped, canStop = 0, 0, 0, 0, false, false
    local yieldFn, SLICE = nil, cfg.slice or 0.01
    local abortReq = false
    local stopFn = nil
    local depthFn = nil
    -- a per-game style: a small, fixed nudge per position in the opening, so each game plays differently
    local noiseSeed, noiseAmp, noiseOn = 0, 0, false
    local MIN_DEPTH = 6
    -- strict: stop right at the think time (the move from the last finished depth)
    local strict = false
    -- searching only some root moves (a helper thread's share)
    local rootFilter = nil
    local rootBest, rootScore = 0, 0
    local guardMove

    local function addPiece(sq, p)
        board[sq] = p
        local t = p % 8
        if p < 8 then
            mg += MGT[p][sq]
            eg += EGT[p][sq]
        else
            mg -= MGT[p][sq]
            eg -= EGT[p][sq]
        end
        phase += PHASE[t]
        cnt[p] += 1
        local k1, k2 = Z1[p][sq], Z2[p][sq]
        h1 = bxor(h1, k1)
        h2 = bxor(h2, k2)
        if t == 1 or t == 6 then
            ph1 = bxor(ph1, k1)
            ph2 = bxor(ph2, k2)
        end
    end

    local function removePiece(sq)
        local p = board[sq]
        board[sq] = 0
        local t = p % 8
        if p < 8 then
            mg -= MGT[p][sq]
            eg -= EGT[p][sq]
        else
            mg += MGT[p][sq]
            eg += EGT[p][sq]
        end
        phase -= PHASE[t]
        cnt[p] -= 1
        local k1, k2 = Z1[p][sq], Z2[p][sq]
        h1 = bxor(h1, k1)
        h2 = bxor(h2, k2)
        if t == 1 or t == 6 then
            ph1 = bxor(ph1, k1)
            ph2 = bxor(ph2, k2)
        end
        return p
    end

    local function attacked(sq, by)
        local a
        if by == 0 then
            a = sq - 15
            if band(a, 0x88) == 0 and board[a] == 1 then return true end
            a = sq - 17
            if band(a, 0x88) == 0 and board[a] == 1 then return true end
        else
            a = sq + 15
            if band(a, 0x88) == 0 and board[a] == 9 then return true end
            a = sq + 17
            if band(a, 0x88) == 0 and board[a] == 9 then return true end
        end
        local o = by * 8
        local kn, bi, rk, qn, kg = 2 + o, 3 + o, 4 + o, 5 + o, 6 + o
        for i = 1, 8 do
            a = sq + OFF_N[i]
            if band(a, 0x88) == 0 and board[a] == kn then return true end
            a = sq + OFF_K[i]
            if band(a, 0x88) == 0 and board[a] == kg then return true end
        end
        for i = 1, 4 do
            local d = OFF_B[i]
            a = sq + d
            while band(a, 0x88) == 0 do
                local q = board[a]
                if q ~= 0 then
                    if q == bi or q == qn then return true end
                    break
                end
                a += d
            end
            d = OFF_R[i]
            a = sq + d
            while band(a, 0x88) == 0 do
                local q = board[a]
                if q ~= 0 then
                    if q == rk or q == qn then return true end
                    break
                end
                a += d
            end
        end
        return false
    end

    -- static exchange: does this move win at least `threshold` once all captures on its square are played out?
    local SEEV = { 100, 320, 330, 500, 950, 20000 }
    local function leastAttacker(sq, by)
        local a
        if by == 0 then
            a = sq - 15
            if band(a, 0x88) == 0 and board[a] == 1 then return a, 1 end
            a = sq - 17
            if band(a, 0x88) == 0 and board[a] == 1 then return a, 1 end
        else
            a = sq + 15
            if band(a, 0x88) == 0 and board[a] == 9 then return a, 1 end
            a = sq + 17
            if band(a, 0x88) == 0 and board[a] == 9 then return a, 1 end
        end
        local o = by * 8
        local kn = 2 + o
        for i = 1, 8 do
            a = sq + OFF_N[i]
            if band(a, 0x88) == 0 and board[a] == kn then return a, 2 end
        end
        local bi, rk, qn = 3 + o, 4 + o, 5 + o
        local queen
        for i = 1, 4 do
            local d = OFF_B[i]
            a = sq + d
            while band(a, 0x88) == 0 do
                local q = board[a]
                if q ~= 0 then
                    if q == bi then return a, 3 end
                    if q == qn and not queen then queen = a end
                    break
                end
                a += d
            end
        end
        for i = 1, 4 do
            local d = OFF_R[i]
            a = sq + d
            while band(a, 0x88) == 0 do
                local q = board[a]
                if q ~= 0 then
                    if q == rk then return a, 4 end
                    if q == qn and not queen then queen = a end
                    break
                end
                a += d
            end
        end
        if queen then return queen, 5 end
        local kg = 6 + o
        for i = 1, 8 do
            a = sq + OFF_K[i]
            if band(a, 0x88) == 0 and board[a] == kg then return a, 6 end
        end
        return nil
    end
    local SEE_SQ, SEE_PC = {}, {}
    local function seeGE(m, threshold)
        local from = m % 128
        local to = (m // 128) % 128
        local flag = m // 131072
        if flag == 3 then return threshold <= 0 end
        local victim = board[to]
        local swap = (victim ~= 0 and SEEV[victim % 8] or (flag == 2 and 100 or 0)) - threshold
        if swap < 0 then return false end
        local mover = board[from]
        swap = SEEV[mover % 8] - swap
        if swap <= 0 then return true end
        local n = 1
        SEE_SQ[1], SEE_PC[1] = from, mover
        board[from] = 0
        if flag == 2 then
            n = 2
            local capSq = mover < 8 and to - 16 or to + 16
            SEE_SQ[2], SEE_PC[2] = capSq, board[capSq]
            board[capSq] = 0
        end
        local stm = mover > 8 and 1 or 0
        local res = 1
        while true do
            stm = 1 - stm
            local asq, at = leastAttacker(to, stm)
            if not asq then break end
            res = 1 - res
            if at == 6 then
                if leastAttacker(to, 1 - stm) then res = 1 - res end
                break
            end
            swap = SEEV[at] - swap
            if swap < res then break end
            n += 1
            SEE_SQ[n], SEE_PC[n] = asq, board[asq]
            board[asq] = 0
        end
        for i = n, 1, -1 do
            board[SEE_SQ[i]] = SEE_PC[i]
        end
        return res == 1
    end

    local function makeMove(m)
        local from = m % 128
        local to = (m // 128) % 128
        local promo = (m // 16384) % 8
        local flag = m // 131072
        sp += 1
        STM[sp], SC[sp], SE[sp], SH[sp] = m, castle, ep, half
        S1[sp], S2[sp], SP1[sp], SP2[sp] = h1, h2, ph1, ph2
        hp += 1
        HH1[hp], HH2[hp] = h1, h2
        local p = board[from]
        local cap = board[to]
        SCap[sp] = cap
        if ep >= 0 then
            h1 = bxor(h1, ZE1[ep % 16])
            h2 = bxor(h2, ZE2[ep % 16])
            ep = -1
        end
        half += 1
        if cap ~= 0 then
            removePiece(to)
            half = 0
        end
        removePiece(from)
        if promo ~= 0 then
            addPiece(to, promo + side * 8)
        else
            addPiece(to, p)
        end
        local t = p % 8
        if t == 1 then
            half = 0
            if flag == 2 then
                removePiece(side == 0 and to - 16 or to + 16)
            elseif flag == 1 then
                local enemy = 9 - side * 8
                local l, r = to - 1, to + 1
                if (band(l, 0x88) == 0 and board[l] == enemy) or (band(r, 0x88) == 0 and board[r] == enemy) then
                    ep = (from + to) // 2
                    h1 = bxor(h1, ZE1[ep % 16])
                    h2 = bxor(h2, ZE2[ep % 16])
                end
            end
        elseif t == 6 then
            kingSq[side] = to
            if flag == 3 then
                if to > from then
                    addPiece(from + 1, removePiece(from + 3))
                else
                    addPiece(from - 1, removePiece(from - 4))
                end
            end
        end
        local nc = band(castle, CM[from], CM[to])
        if nc ~= castle then
            h1 = bxor(h1, ZC1[castle], ZC1[nc])
            h2 = bxor(h2, ZC2[castle], ZC2[nc])
            castle = nc
        end
        side = 1 - side
        h1 = bxor(h1, ZS1)
        h2 = bxor(h2, ZS2)
    end

    local function unmakeMove()
        local m = STM[sp]
        local from = m % 128
        local to = (m // 128) % 128
        local promo = (m // 16384) % 8
        local flag = m // 131072
        side = 1 - side
        local p = removePiece(to)
        if promo ~= 0 then p = 1 + side * 8 end
        addPiece(from, p)
        local cap = SCap[sp]
        if cap ~= 0 then addPiece(to, cap) end
        if flag == 2 then
            addPiece(side == 0 and to - 16 or to + 16, 9 - side * 8)
        elseif flag == 3 then
            if to > from then
                addPiece(from + 3, removePiece(from + 1))
            else
                addPiece(from - 4, removePiece(from - 1))
            end
        end
        if p % 8 == 6 then kingSq[side] = from end
        castle, ep, half = SC[sp], SE[sp], SH[sp]
        h1, h2, ph1, ph2 = S1[sp], S2[sp], SP1[sp], SP2[sp]
        sp -= 1
        hp -= 1
    end

    local function makeNull()
        sp += 1
        STM[sp], SC[sp], SE[sp], SH[sp] = 0, castle, ep, half
        S1[sp], S2[sp], SP1[sp], SP2[sp] = h1, h2, ph1, ph2
        hp += 1
        HH1[hp], HH2[hp] = h1, h2
        if ep >= 0 then
            h1 = bxor(h1, ZE1[ep % 16])
            h2 = bxor(h2, ZE2[ep % 16])
            ep = -1
        end
        half = 0
        side = 1 - side
        h1 = bxor(h1, ZS1)
        h2 = bxor(h2, ZS2)
    end

    local function unmakeNull()
        side = 1 - side
        castle, ep, half = SC[sp], SE[sp], SH[sp]
        h1, h2, ph1, ph2 = S1[sp], S2[sp], SP1[sp], SP2[sp]
        sp -= 1
        hp -= 1
    end

    local GL, GS, GN, GPly
    local GCounter = 0
    local COUNTER = table.create(16384, 0)

    local function addCap(from, to, p, victim, promo)
        GN += 1
        GL[GN] = from + to * 128 + promo * 16384
        GS[GN] = 1000000 + PVAL[victim % 8] * 10 - (p % 8) + (promo == 5 and 500000 or 0)
    end

    local function addQuiet(from, to, p, flag)
        local m = from + to * 128 + flag * 131072
        GN += 1
        GL[GN] = m
        if m == K1[GPly] then
            GS[GN] = 900000
        elseif m == K2[GPly] then
            GS[GN] = 800000
        elseif m == GCounter then
            GS[GN] = 700000
        else
            GS[GN] = HIST[p][to]
        end
    end

    local function addPromos(from, to, victim, capsOnly)
        local base = from + to * 128
        local vb = victim ~= 0 and PVAL[victim % 8] * 10 or 0
        GN += 1
        GL[GN] = base + 5 * 16384
        GS[GN] = 1500000 + vb
        if not capsOnly then
            for pr = 4, 2, -1 do
                GN += 1
                GL[GN] = base + pr * 16384
                GS[GN] = (pr == 2 and 700000 or -1000) + vb
            end
        end
    end

    local function gen(list, scores, capsOnly, ply)
        GL, GS, GN, GPly = list, scores, 0, ply
        local us = side
        local ub = us == 1
        for i = 1, 64 do
            local sq = SQ[i]
            local p = board[sq]
            if p ~= 0 and (p > 8) == ub then
                local t = p % 8
                if t == 1 then
                    local dir = ub and -16 or 16
                    local to = sq + dir
                    local promoRank = to >= 112 or to < 8
                    if board[to] == 0 then
                        if promoRank then
                            addPromos(sq, to, 0, capsOnly)
                        elseif not capsOnly then
                            addQuiet(sq, to, p, 0)
                            local r = sq // 16
                            if (r == 1 and not ub) or (r == 6 and ub) then
                                local to2 = to + dir
                                if board[to2] == 0 then addQuiet(sq, to2, p, 1) end
                            end
                        end
                    end
                    for k = -1, 1, 2 do
                        local c = to + k
                        if band(c, 0x88) == 0 then
                            local q = board[c]
                            if q ~= 0 then
                                if (q > 8) ~= ub then
                                    if promoRank then
                                        addPromos(sq, c, q, capsOnly)
                                    else
                                        addCap(sq, c, p, q, 0)
                                    end
                                end
                            elseif c == ep then
                                GN += 1
                                GL[GN] = sq + c * 128 + 2 * 131072
                                GS[GN] = 1000000 + 999
                            end
                        end
                    end
                elseif t == 2 or t == 6 then
                    local offs = t == 2 and OFF_N or OFF_K
                    for k = 1, 8 do
                        local to = sq + offs[k]
                        if band(to, 0x88) == 0 then
                            local q = board[to]
                            if q == 0 then
                                if not capsOnly then addQuiet(sq, to, p, 0) end
                            elseif (q > 8) ~= ub then
                                addCap(sq, to, p, q, 0)
                            end
                        end
                    end
                    if t == 6 and not capsOnly then
                        local them = 1 - us
                        if us == 0 and sq == 4 then
                            if band(castle, 1) ~= 0 and board[5] == 0 and board[6] == 0 and board[7] == 4
                                and not attacked(4, them) and not attacked(5, them) then
                                addQuiet(4, 6, p, 3)
                            end
                            if band(castle, 2) ~= 0 and board[3] == 0 and board[2] == 0 and board[1] == 0 and board[0] == 4
                                and not attacked(4, them) and not attacked(3, them) then
                                addQuiet(4, 2, p, 3)
                            end
                        elseif us == 1 and sq == 116 then
                            if band(castle, 4) ~= 0 and board[117] == 0 and board[118] == 0 and board[119] == 12
                                and not attacked(116, them) and not attacked(117, them) then
                                addQuiet(116, 118, p, 3)
                            end
                            if band(castle, 8) ~= 0 and board[115] == 0 and board[114] == 0 and board[113] == 0 and board[112] == 12
                                and not attacked(116, them) and not attacked(115, them) then
                                addQuiet(116, 114, p, 3)
                            end
                        end
                    end
                else
                    local s1, s2 = 1, 4
                    if t == 3 then
                        s2 = 0
                    elseif t == 4 then
                        s1 = 0
                    end
                    for pass = 1, 2 do
                        local offs = pass == 1 and OFF_B or OFF_R
                        if (pass == 1 and s1 ~= 0) or (pass == 2 and s2 ~= 0) then
                            for k = 1, 4 do
                                local d = offs[k]
                                local to = sq + d
                                while band(to, 0x88) == 0 do
                                    local q = board[to]
                                    if q == 0 then
                                        if not capsOnly then addQuiet(sq, to, p, 0) end
                                    else
                                        if (q > 8) ~= ub then addCap(sq, to, p, q, 0) end
                                        break
                                    end
                                    to += d
                                end
                            end
                        end
                    end
                end
            end
        end
        return GN
    end

    local WF, BF, WMIN, BMAX = {}, {}, {}, {}
    local PW, PB = {}, {}

    local function pawnEval()
        for f = -1, 8 do
            WF[f], BF[f], WMIN[f], BMAX[f] = 0, 0, 8, -1
        end
        local nw, nb = 0, 0
        for i = 1, 64 do
            local sq = SQ[i]
            local p = board[sq]
            if p == 1 then
                local f, r = sq % 16, sq // 16
                WF[f] += 1
                if r < WMIN[f] then WMIN[f] = r end
                nw += 1
                PW[nw] = sq
            elseif p == 9 then
                local f, r = sq % 16, sq // 16
                BF[f] += 1
                if r > BMAX[f] then BMAX[f] = r end
                nb += 1
                PB[nb] = sq
            end
        end
        local m, e = 0, 0
        for f = 0, 7 do
            if WF[f] > 1 then
                m -= 10 * (WF[f] - 1)
                e -= 25 * (WF[f] - 1)
            end
            if BF[f] > 1 then
                m += 10 * (BF[f] - 1)
                e += 25 * (BF[f] - 1)
            end
        end
        for i = 1, nw do
            local sq = PW[i]
            local f, r = sq % 16, sq // 16
            if WF[f - 1] == 0 and WF[f + 1] == 0 then
                m -= 12
                e -= 15
            end
            if BMAX[f - 1] <= r and BMAX[f] <= r and BMAX[f + 1] <= r then
                m += PASS_MG[r + 1]
                e += PASS_EG[r + 1]
            end
        end
        for i = 1, nb do
            local sq = PB[i]
            local f, r = sq % 16, sq // 16
            if BF[f - 1] == 0 and BF[f + 1] == 0 then
                m += 12
                e += 15
            end
            if WMIN[f - 1] >= r and WMIN[f] >= r and WMIN[f + 1] >= r then
                m -= PASS_MG[8 - r]
                e -= PASS_EG[8 - r]
            end
        end
        local wk, bk = kingSq[0], kingSq[1]
        local shield = 0
        local wkf = wk % 16
        if wk < 16 then
            for f = max(0, wkf - 1), min(7, wkf + 1) do
                local p1, p2 = board[16 + f], board[32 + f]
                if p1 == 1 then shield += 12 elseif p2 == 1 then shield += 6 else shield -= 10 end
            end
        end
        local bkf = bk % 16
        if bk >= 112 then
            for f = max(0, bkf - 1), min(7, bkf + 1) do
                local p1, p2 = board[96 + f], board[80 + f]
                if p1 == 9 then shield -= 12 elseif p2 == 9 then shield -= 6 else shield += 10 end
            end
        end
        m += shield
        return m, e
    end

    local function evaluate()
        local ph = phase
        if ph > 24 then ph = 24 end
        local m, e = mg, eg
        local idx = band(ph1, PMASK) + 1
        if PK1[idx] == ph1 and PK2[idx] == ph2 then
            m += PM[idx]
            e += PE[idx]
        else
            local pm, pe = pawnEval()
            PK1[idx], PK2[idx], PM[idx], PE[idx] = ph1, ph2, pm, pe
            m += pm
            e += pe
        end
        if cnt[3] >= 2 then
            m += 30
            e += 50
        end
        if cnt[11] >= 2 then
            m -= 30
            e -= 50
        end
        local s = (m * ph + e * (24 - ph)) // 24
        if ph <= 7 and (s > 250 or s < -250) then
            local wk, bk = kingSq[0], kingSq[1]
            local loser = s > 0 and bk or wk
            local lf, lr = loser % 16, loser // 16
            local cd = max(3 - lf, lf - 4) + max(3 - lr, lr - 4)
            local kd = abs(wk % 16 - bk % 16) + abs(wk // 16 - bk // 16)
            local bonus = cd * 12 + (14 - kd) * 5
            if s > 0 then s += bonus else s -= bonus end
        end
        if s > 0 and cnt[1] == 0 and cnt[4] + cnt[5] == 0 and cnt[2] + cnt[3] <= 1 then s = 0 end
        if s < 0 and cnt[9] == 0 and cnt[12] + cnt[13] == 0 and cnt[10] + cnt[11] <= 1 then s = 0 end
        if noiseOn then
            s += bxor(h1, noiseSeed) % (2 * noiseAmp + 1) - noiseAmp
        end
        return (side == 0 and s or -s) + 12
    end

    local function insufficient()
        if cnt[1] + cnt[9] + cnt[4] + cnt[12] + cnt[5] + cnt[13] ~= 0 then return false end
        return cnt[2] + cnt[3] + cnt[10] + cnt[11] <= 1
    end

    local function isRep()
        local stop = hp - half + 1
        if stop < 1 then stop = 1 end
        for i = hp - 1, stop, -2 do
            if HH1[i] == h1 and HH2[i] == h2 then return true end
        end
        return false
    end

    local function hasPieces(s)
        local o = s * 8
        return cnt[2 + o] + cnt[3 + o] + cnt[4 + o] + cnt[5 + o] > 0
    end

    local function poll()
        local now = clock()
        if abortReq or (canStop and now >= deadline) or now >= hardDeadline or (stopFn and stopFn()) then
            stopped = true
            return
        end
        if yieldFn and now - sliceStart >= SLICE then
            yieldFn()
            sliceStart = clock()
        end
    end

    local function pick(list, scores, i, n)
        local bi, bs = i, scores[i]
        for j = i + 1, n do
            if scores[j] > bs then
                bi, bs = j, scores[j]
            end
        end
        if bi ~= i then
            list[i], list[bi] = list[bi], list[i]
            scores[i], scores[bi] = scores[bi], scores[i]
        end
        return list[i]
    end

    local function qsearch(alpha, beta, ply)
        nodes += 1
        if band(nodes, 255) == 0 then poll() end
        if stopped then return 0 end
        if ply >= MAXPLY then return evaluate() end
        if attacked(kingSq[side], 1 - side) then
            local list, scores = ML[ply], MS[ply]
            local n = gen(list, scores, false, ply)
            local legal = 0
            for i = 1, n do
                local m = pick(list, scores, i, n)
                makeMove(m)
                if attacked(kingSq[1 - side], side) then
                    unmakeMove()
                else
                    legal += 1
                    local sc = -qsearch(-beta, -alpha, ply + 1)
                    unmakeMove()
                    if stopped then return 0 end
                    if sc > alpha then
                        if sc >= beta then return sc end
                        alpha = sc
                    end
                end
            end
            if legal == 0 then return -MATE + ply end
            return alpha
        end
        local qi = band(h1, TMASK) + 1
        if TK1[qi] == h1 and TK2[qi] == h2 then
            local sc = TSC[qi]
            if sc > MATE_BOUND then
                sc -= ply
            elseif sc < -MATE_BOUND then
                sc += ply
            end
            local fl = TFL[qi]
            if fl == EXACT or (fl == LOWER and sc >= beta) or (fl == UPPER and sc <= alpha) then return sc end
        end
        local stand = evaluate()
        if stand >= beta then return stand end
        if stand > alpha then alpha = stand end
        local list, scores = ML[ply], MS[ply]
        local n = gen(list, scores, true, ply)
        for i = 1, n do
            local m = pick(list, scores, i, n)
            local to = (m // 128) % 128
            local promo = (m // 16384) % 8
            local victim = board[to]
            local gain = victim ~= 0 and PVAL[victim % 8] or 100
            if promo ~= 0 then gain += 800 end
            if stand + gain + 200 > alpha and (promo ~= 0 or (victim ~= 0 and PVAL[victim % 8] >= PVAL[board[m % 128] % 8]) or seeGE(m, 0)) then
                makeMove(m)
                if attacked(kingSq[1 - side], side) then
                    unmakeMove()
                else
                    local sc = -qsearch(-beta, -alpha, ply + 1)
                    unmakeMove()
                    if stopped then return 0 end
                    if sc > alpha then
                        if sc >= beta then return sc end
                        alpha = sc
                    end
                end
            end
        end
        return alpha
    end

    local function bumpHistory(p, to, bonus)
        local row = HIST[p]
        local v = row[to] + bonus
        row[to] = v
        if v > 400000 or v < -400000 then
            for c = 0, 15 do
                local r = HIST[c]
                for s = 0, 127 do
                    r[s] = r[s] // 2
                end
            end
        end
    end

    local function negamax(depth, alpha, beta, ply, doNull)
        if ply > 0 then
            if half >= 100 or isRep() or insufficient() then return 0 end
            local ma = -MATE + ply
            if alpha < ma then alpha = ma end
            local mb = MATE - ply - 1
            if beta > mb then beta = mb end
            if alpha >= beta then return alpha end
        end
        local inCheck = attacked(kingSq[side], 1 - side)
        if inCheck then depth += 1 end
        if depth <= 0 or ply >= MAXPLY - 4 then return qsearch(alpha, beta, ply) end
        nodes += 1
        if band(nodes, 255) == 0 then poll() end
        if stopped then return 0 end
        local pv = beta - alpha > 1
        local idx = band(h1, TMASK) + 1
        local ttMove = 0
        if TK1[idx] == h1 and TK2[idx] == h2 then
            ttMove = TMV[idx]
            if not pv and ply > 0 and TDP[idx] >= depth then
                local sc = TSC[idx]
                if sc > MATE_BOUND then
                    sc -= ply
                elseif sc < -MATE_BOUND then
                    sc += ply
                end
                local fl = TFL[idx]
                if fl == EXACT or (fl == LOWER and sc >= beta) or (fl == UPPER and sc <= alpha) then return sc end
            end
        end
        local ev = 0
        if not inCheck then ev = evaluate() end
        SEV[ply] = inCheck and -INF or ev
        local improving = not inCheck and ply >= 2 and ev > SEV[ply - 2]
        if not pv and not inCheck and abs(beta) < MATE_BOUND then
            if depth <= 6 and ev - 85 * depth + (improving and 35 or 0) >= beta then return ev end
            -- razoring: far below alpha near the leaves, only captures can save it
            if depth <= 2 and ev + 200 + 120 * depth <= alpha then
                local q = qsearch(alpha, alpha + 1, ply)
                if stopped then return 0 end
                if q <= alpha then return q end
            end
            if doNull and depth >= 3 and ev >= beta and hasPieces(side) then
                local R = 3 + depth // 6
                makeNull()
                local sc = -negamax(depth - 1 - R, -beta, -beta + 1, ply + 1, false)
                unmakeNull()
                if stopped then return 0 end
                if sc >= beta then
                    if sc > MATE_BOUND then sc = beta end
                    return sc
                end
                -- passing gets us mated: a real threat, look one ply deeper here
                if sc < -MATE_BOUND and depth <= 8 then depth += 1 end
            end
        end
        if ttMove == 0 and depth >= (pv and 5 or 4) then depth -= 1 end
        local list, scores = ML[ply], MS[ply]
        local prev = sp > 0 and STM[sp] or 0
        GCounter = prev ~= 0 and COUNTER[prev % 16384] or 0
        -- the stored best move is tried before any move is generated: it often ends the node by itself
        if ttMove ~= 0 then
            local tf, tt = ttMove % 128, (ttMove // 128) % 128
            local tp, tq = board[tf], board[tt]
            if tp == 0 or (tp > 8) ~= (side == 1) or (tq ~= 0 and (tq > 8) == (side == 1)) or tq % 8 == 6 then
                ttMove = 0
            end
        end
        local n, i, generated = 0, 0, false
        local futile = not pv and not inCheck and depth <= 3 and ev + 90 + 110 * depth <= alpha
        local lmpLimit = 3 + depth * depth * 2
        local quiets = QT[ply]
        local nq = 0
        local best, bestMove, legal = -INF, 0, 0
        local origAlpha = alpha
        local useTT = ttMove ~= 0
        while true do
            local m, msc
            if useTT then
                useTT = false
                m, msc = ttMove, 100000000
            else
                if not generated then
                    generated = true
                    n = gen(list, scores, false, ply)
                    for k = 1, n do
                        local mk = list[k]
                        if mk == ttMove then
                            scores[k] = -100000000
                        else
                            local sc = scores[k]
                            if sc >= 1000000 and sc < 1500000 then
                                -- a capture of a cheaper piece that loses material goes after the quiet moves
                                local victim = board[(mk // 128) % 128]
                                if victim ~= 0 and PVAL[victim % 8] < PVAL[board[mk % 128] % 8] and not seeGE(mk, 0) then
                                    scores[k] = -1000000 + PVAL[victim % 8]
                                end
                            end
                        end
                    end
                end
                i += 1
                if i > n then break end
                m = pick(list, scores, i, n)
                msc = scores[i]
                if m == ttMove then break end
            end
            if ply == 0 and rootFilter and not rootFilter[m] then
                continue
            end
            local from = m % 128
            local to = (m // 128) % 128
            local p = board[from]
            local flag = m // 131072
            local quiet = board[to] == 0 and (m // 16384) % 8 == 0 and flag ~= 2
            local seeBad = false
            if not pv and not inCheck and legal >= 1 and best > -MATE_BOUND and m ~= ttMove then
                if quiet then
                    if depth <= 3 then seeBad = not seeGE(m, -60 * depth * depth) end
                elseif depth <= 5 and msc < 0 then
                    -- only captures already found to lose material
                    seeBad = not seeGE(m, -120 * depth)
                end
            end
            makeMove(m)
            if attacked(kingSq[1 - side], side) then
                unmakeMove()
            else
                legal += 1
                local gives = attacked(kingSq[side], 1 - side)
                local skip = false
                if not gives and not inCheck and legal > 1 and best > -MATE_BOUND then
                    if quiet and futile then
                        skip = true
                    elseif quiet and not pv and depth <= 4 and legal > lmpLimit then
                        skip = true
                    elseif seeBad then
                        skip = true
                    end
                end
                if skip then
                    unmakeMove()
                else
                    local sc
                    if legal == 1 then
                        sc = -negamax(depth - 1, -beta, -alpha, ply + 1, true)
                    else
                        local r = 0
                        if depth >= 3 and quiet and not inCheck and not gives and m ~= K1[ply] and m ~= K2[ply] then
                            r = LMR[min(depth, 64)][min(legal, 64)]
                            if pv then r -= 1 end
                            local hs = HIST[p][to]
                            if hs > 20000 then r -= 1 elseif hs < -20000 then r += 1 end
                            if r < 0 then r = 0 end
                            if r > depth - 2 then r = depth - 2 end
                        end
                        sc = -negamax(depth - 1 - r, -alpha - 1, -alpha, ply + 1, true)
                        if sc > alpha and r > 0 then
                            sc = -negamax(depth - 1, -alpha - 1, -alpha, ply + 1, true)
                        end
                        if sc > alpha and sc < beta then
                            sc = -negamax(depth - 1, -beta, -alpha, ply + 1, true)
                        end
                    end
                    unmakeMove()
                    if stopped then return 0 end
                    if quiet then
                        nq += 1
                        quiets[nq] = m
                    end
                    if sc > best then
                        best, bestMove = sc, m
                        if sc > alpha then
                            alpha = sc
                            if ply == 0 then
                                rootBest, rootScore = m, sc
                            end
                            if sc >= beta then
                                if quiet then
                                    if K1[ply] ~= m then
                                        K2[ply] = K1[ply]
                                        K1[ply] = m
                                    end
                                    local bonus = depth * depth
                                    bumpHistory(p, to, bonus)
                                    -- the quiet moves tried before it didn't work: try them later next time
                                    for j = 1, nq - 1 do
                                        local q = quiets[j]
                                        local qf = q % 128
                                        bumpHistory(board[qf], (q // 128) % 128, -bonus)
                                    end
                                    if prev ~= 0 then COUNTER[prev % 16384] = m end
                                end
                                break
                            end
                        end
                    end
                end
            end
        end
        if legal == 0 then
            return inCheck and (-MATE + ply) or 0
        end
        local fl = best >= beta and LOWER or (best > origAlpha and EXACT or UPPER)
        local st = best
        if st > MATE_BOUND then
            st += ply
        elseif st < -MATE_BOUND then
            st -= ply
        end
        TK1[idx], TK2[idx], TMV[idx], TDP[idx], TSC[idx], TFL[idx] = h1, h2, bestMove, depth, st, fl
        return best
    end

    local function sqName(sq)
        return string.char(97 + sq % 16) .. tostring(sq // 16 + 1)
    end

    local function nameSq(s)
        if type(s) ~= "string" or #s ~= 2 then return nil end
        local f = s:byte(1) - 97
        local r = s:byte(2) - 49
        if f < 0 or f > 7 or r < 0 or r > 7 then return nil end
        return r * 16 + f
    end

    local PROMO_CHAR = { [2] = "n", [3] = "b", [4] = "r", [5] = "q" }
    local CHAR_PROMO = { n = 2, b = 3, r = 4, q = 5 }

    local function toUci(m)
        local from = m % 128
        local to = (m // 128) % 128
        local promo = (m // 16384) % 8
        return sqName(from) .. sqName(to) .. (PROMO_CHAR[promo] or "")
    end

    local function legalMoves()
        local list, scores = {}, {}
        local n = gen(list, scores, false, MAXPLY + 1)
        local out = {}
        for i = 1, n do
            local m = list[i]
            makeMove(m)
            if not attacked(kingSq[1 - side], side) then out[#out + 1] = m end
            unmakeMove()
        end
        return out
    end

    local function findMove(uci)
        if type(uci) ~= "string" or #uci < 4 then return nil end
        local from, to = nameSq(uci:sub(1, 2)), nameSq(uci:sub(3, 4))
        if not from or not to then return nil end
        local promo = CHAR_PROMO[uci:sub(5, 5):lower()] or 0
        local p = board[from]
        if p % 8 == 6 and abs(to - from) ~= 2 and abs(to - from) ~= 1 and abs(to - from) ~= 15 and abs(to - from) ~= 16 and abs(to - from) ~= 17 then
            if to == from + 3 or to == from - 4 then
                to = to > from and from + 2 or from - 2
            end
        end
        local fallback
        for _, m in ipairs(legalMoves()) do
            if m % 128 == from and (m // 128) % 128 == to then
                local mp = (m // 16384) % 8
                if mp == promo then return m end
                if mp == 5 then fallback = m end
            end
        end
        return fallback
    end

    local FEN_PIECE = { P = 1, N = 2, B = 3, R = 4, Q = 5, K = 6, p = 9, n = 10, b = 11, r = 12, q = 13, k = 14 }

    local function loadFen(fen)
        for i = 0, 127 do
            board[i] = 0
        end
        for i = 0, 15 do
            cnt[i] = 0
        end
        h1, h2, ph1, ph2, mg, eg, phase = 0, 0, 0, 0, 0, 0, 0
        sp, hp = 0, 0
        local parts = {}
        for w in tostring(fen or START_FEN):gmatch("%S+") do
            parts[#parts + 1] = w
        end
        local placement = parts[1] or ""
        local r, f = 7, 0
        for ch in placement:gmatch(".") do
            if ch == "/" then
                r -= 1
                f = 0
            elseif ch:match("%d") then
                f += tonumber(ch)
            else
                local p = FEN_PIECE[ch]
                if p and r >= 0 and f <= 7 then
                    local sq = r * 16 + f
                    addPiece(sq, p)
                    if p == 6 then kingSq[0] = sq elseif p == 14 then kingSq[1] = sq end
                end
                f += 1
            end
        end
        side = parts[2] == "b" and 1 or 0
        castle = 0
        local c = parts[3] or "-"
        if c:find("K") and board[4] == 6 and board[7] == 4 then castle += 1 end
        if c:find("Q") and board[4] == 6 and board[0] == 4 then castle += 2 end
        if c:find("k") and board[116] == 14 and board[119] == 12 then castle += 4 end
        if c:find("q") and board[116] == 14 and board[112] == 12 then castle += 8 end
        ep = nameSq(parts[4] or "-") or -1
        half = tonumber(parts[5] or "0") or 0
        h1 = bxor(h1, ZC1[castle])
        h2 = bxor(h2, ZC2[castle])
        if ep >= 0 then
            h1 = bxor(h1, ZE1[ep % 16])
            h2 = bxor(h2, ZE2[ep % 16])
        end
        if side == 1 then
            h1 = bxor(h1, ZS1)
            h2 = bxor(h2, ZS2)
        end
        return cnt[6] == 1 and cnt[14] == 1
    end

    local function setPosition(fen, ucis)
        if not loadFen(fen) then return false end
        for _, u in ipairs(ucis or {}) do
            local m = findMove(u)
            if not m then return false end
            makeMove(m)
        end
        sp = 0
        noiseOn = noiseAmp > 0 and #(ucis or {}) < 30
        return true
    end

    local function perft(depth)
        if depth == 0 then return 1 end
        local list, scores = ML[depth], MS[depth]
        local n = gen(list, scores, false, depth)
        local moves = table.move(list, 1, n, 1, {})
        local total = 0
        for i = 1, n do
            makeMove(moves[i])
            if not attacked(kingSq[1 - side], side) then total += perft(depth - 1) end
            unmakeMove()
        end
        return total
    end

    -- does the side to move have a mate in one?
    local function mateInOne()
        local list, scores = {}, {}
        local n = gen(list, scores, false, MAXPLY + 1)
        for i = 1, n do
            local r = list[i]
            makeMove(r)
            if not attacked(kingSq[1 - side], side) and attacked(kingSq[side], 1 - side) then
                local l2, s2 = {}, {}
                local n2 = gen(l2, s2, false, MAXPLY + 2)
                local escape = false
                for j = 1, n2 do
                    makeMove(l2[j])
                    local ok = not attacked(kingSq[1 - side], side)
                    unmakeMove()
                    if ok then
                        escape = true
                        break
                    end
                end
                if not escape then
                    unmakeMove()
                    return true
                end
            end
            unmakeMove()
        end
        return false
    end
    local function allowsMate(m)
        makeMove(m)
        local bad = mateInOne()
        unmakeMove()
        return bad
    end
    -- swaps a move that allows mate in one for the best safe move (by a quick capture search); returns move, newScore?
    function guardMove(m, moves)
        if m == 0 or not allowsMate(m) then return m, nil end
        local saved = { stopped, canStop, hardDeadline, deadline, stopFn, yieldFn }
        stopped, canStop, stopFn, yieldFn = false, false, nil, nil
        hardDeadline = clock() + 2
        local best, bestSc = nil, -INF
        for _, alt in moves do
            if alt ~= m and not allowsMate(alt) then
                makeMove(alt)
                local sc = -qsearch(-INF, INF, 1)
                unmakeMove()
                if sc > bestSc then best, bestSc = alt, sc end
            end
        end
        stopped, canStop, hardDeadline, deadline, stopFn, yieldFn = saved[1], saved[2], saved[3], saved[4], saved[5], saved[6]
        if not best then return m, nil end
        return best, bestSc
    end

    local function think(seconds, maxDepth, yielder)
        local start = clock()
        deadline = start + (seconds or 1)
        -- strict: stops at the think time, but never before a safe depth (3) is done (capped a little later)
        hardDeadline = strict and (start + (seconds or 1) + max(0.15, (seconds or 1) * 0.5)) or (start + max((seconds or 1) * 4, 1.5))
        sliceStart = start
        yieldFn = yielder
        stopped, canStop, nodes = false, false, 0
        abortReq = false
        maxDepth = maxDepth or 64
        for c = 0, 15 do
            local row = HIST[c]
            for s = 0, 127 do
                row[s] = row[s] // 4
            end
        end
        for p = 0, MAXPLY + 2 do
            K1[p], K2[p] = 0, 0
        end
        local moves = legalMoves()
        if rootFilter then
            local kept = {}
            for _, m in moves do
                if rootFilter[m] then kept[#kept + 1] = m end
            end
            moves = kept
        end
        if #moves == 0 then return nil end
        local bestMove, bestScore, doneDepth = moves[1], evaluate(), 0
        if #moves == 1 and not rootFilter then
            return { best = toUci(bestMove), score = bestScore, depth = 0, nodes = 0 }
        end
        local prev = 0
        for d = 1, maxDepth do
            rootBest = 0
            local sc
            if d >= 5 and abs(prev) < MATE_BOUND then
                local w = 35
                local a, b = prev - w, prev + w
                while true do
                    sc = negamax(d, a, b, 0, true)
                    if stopped then break end
                    if sc <= a then
                        a = sc - w
                    elseif sc >= b then
                        b = sc + w
                    else
                        break
                    end
                    w *= 2
                    if w > 600 then a, b = -INF, INF end
                end
            else
                sc = negamax(d, -INF, INF, 0, true)
            end
            if stopped then
                if rootBest ~= 0 then bestMove = rootBest end
                break
            end
            if rootBest ~= 0 then bestMove = rootBest end
            bestScore, doneDepth, prev = sc, d, sc
            if depthFn then
                pcall(depthFn, toUci(bestMove), sc, d)
            end
            if d >= (strict and 3 or MIN_DEPTH) then canStop = true end
            if abs(sc) > MATE_BOUND and d >= (MATE - abs(sc)) + 1 then break end
            if canStop and clock() - start > (seconds or 1) * 0.6 then break end
        end
        -- last check: never play a move that lets them mate at once when another move doesn't
        local guarded
        bestMove, guarded = guardMove(bestMove, moves)
        if guarded then bestScore = guarded end
        yieldFn = nil
        local res = { best = toUci(bestMove), score = bestScore, depth = doneDepth, nodes = nodes, guarded = guarded ~= nil }
        if abs(bestScore) > MATE_BOUND then
            local plies = MATE - abs(bestScore)
            local moves2 = (plies + 1) // 2
            res.mate = bestScore > 0 and moves2 or -moves2
        end
        return res
    end

    local busy = false

    local function analyse(fen, ucis, seconds, maxDepth, yielder, shouldStop, onDepth, only)
        while busy do
            if shouldStop and shouldStop() then return nil end
            if yielder then yielder() else return nil end
        end
        if shouldStop and shouldStop() then return nil end
        busy = true
        stopFn, depthFn = shouldStop, onDepth
        local ok, res = pcall(function()
            if not setPosition(fen, ucis) then return nil end
            if only then
                rootFilter = {}
                for _, m in legalMoves() do
                    if only[toUci(m)] then rootFilter[m] = true end
                end
            end
            return think(seconds, maxDepth, yielder)
        end)
        rootFilter = nil
        stopFn, depthFn = nil, nil
        busy = false
        if ok then return res end
        return nil
    end

    -- every legal move with a short-search score for the side to move (best first)
    local function rank(fen, ucis, depth, seconds, yielder, only, shouldStop)
        while busy do
            if shouldStop and shouldStop() then return nil end
            if yielder then yielder() else return nil end
        end
        busy = true
        stopFn = shouldStop
        local ok, res = pcall(function()
            if not setPosition(fen, ucis) then return nil end
            local start = clock()
            deadline = start + (seconds or 0.5)
            hardDeadline = deadline
            sliceStart = start
            yieldFn = yielder
            stopped, canStop, nodes = false, true, 0
            abortReq = false
            local out = {}
            for _, m in ipairs(legalMoves()) do
                if only and not only[toUci(m)] then continue end
                makeMove(m)
                local sc = -negamax(max(0, (depth or 3) - 1), -INF, INF, 1, true)
                unmakeMove()
                if stopped then break end
                out[#out + 1] = { uci = toUci(m), score = sc }
            end
            yieldFn = nil
            if stopFn and stopFn() then return nil end
            table.sort(out, function(a, b)
                return a.score > b.score
            end)
            return out
        end)
        busy = false
        yieldFn = nil
        stopFn = nil
        if ok then return res end
        return nil
    end

    -- every legal move (uci) in a position
    local function legal(fen, ucis, yielder)
        while busy do
            if yielder then yielder() else return nil end
        end
        busy = true
        local ok, res = pcall(function()
            if not setPosition(fen, ucis) then return nil end
            local out = {}
            for _, m in ipairs(legalMoves()) do
                out[#out + 1] = toUci(m)
            end
            return out
        end)
        busy = false
        if ok then return res end
        return nil
    end
    local function setStyle(seed, amp)
        local ns = band(tonumber(seed) or 0, 0x3fffffff)
        if ns ~= noiseSeed and not busy then
            -- a new style: forget scores the old one left behind, or the next game plays the same moves
            for i = 1, TBITS do
                TK1[i] = -1
            end
        end
        noiseSeed = ns
        noiseAmp = math.floor(math.max(0, tonumber(amp) or 0))
    end

    -- stop the running search now (it returns what it has)
    local function abort()
        if busy then abortReq = true end
    end

    return {
        abort = abort,
        legal = legal,
        setStrict = function(on) strict = on == true end,
        allowsMate = function(fen, ucis, uci)
            if busy or not setPosition(fen, ucis) then return nil end
            local m = findMove(uci)
            return m ~= nil and allowsMate(m)
        end,
        setSlice = function(sec) SLICE = math.clamp(tonumber(sec) or 0.01, 0.002, 0.25) end,
        getStyle = function() return noiseSeed, noiseAmp end,
        setStyle = setStyle,
        isBusy = function() return busy end,
        rank = rank,
        analyse = analyse,
        setPosition = setPosition,
        think = think,
        perft = perft,
        START_FEN = START_FEN,
    }
end)(...)
]==========]
local Brain = assert(loadstring(BRAIN_SRC, "Brain"))()

--// Variant games (Chess960, three-check, atomic, giveaway, horde, duck, fog, ...): a search that runs
-- on the game's own variant rules (ReplicatedStorage.Chess.Variants), so every move it picks is legal.
local VBrain = {}
do
    local VAL = { 100, 315, 330, 500, 920, 0 }
    -- a little positional sense: knights and bishops toward the middle, pawns forward
    local CENTER, CW = {}, { 3, 6, 5, 1, 2, 0 }
    for i = 1, 64 do
        local f, r = (i - 1) % 8, (i - 1) // 8
        CENTER[i] = 3.5 - math.max(math.abs(f - 3.5), math.abs(r - 3.5))
    end
    local MATE = 90000

    -- fen/ucis: the position. Fog: the fog view (hidden squares empty). Duck: the answer is "move,duck".
    function VBrain.analyse(V, E, variant, fen, ucis, seconds, maxDepth)
        local okE, e = pcall(V.newEngine, variant, fen or V.STANDARD_FEN)
        if not okE or type(e) ~= "table" then
            return nil
        end
        for _, u in ipairs(ucis) do
            local m = e:moveFromUci(u)
            if not m then
                return nil
            end
            e:makeMove(m)
        end
        local def = type(e.def) == "table" and e.def or {}
        local anti = def.royal == "none"
        local fog = def.fog == true
        local duck = def.duck == true
        local forced = def.forcedCapture == true
        local start = os.clock()
        local deadline = start + (seconds or 1)
        local hard = start + (seconds or 1) * 1.5 + 0.2
        local slice = os.clock()
        local stopped = false
        local nodes = 0
        -- in fog the enemy king may be out of sight: only a king that was seen can be captured
        local seenKing = { [1] = e:kingOf(1) ~= nil, [-1] = e:kingOf(-1) ~= nil }

        local function evalSide()
            local b = e:boardArray()
            local sc = 0
            for i = 1, 64 do
                local p = b[i]
                if p ~= 0 then
                    local a = math.abs(p)
                    local v = (VAL[a] or 0) + CENTER[i] * (CW[a] or 0)
                    if a == 1 then
                        -- squares go from a8 (1) to h1 (64): row 0 is the 8th rank
                        local row = (i - 1) // 8
                        v += (p > 0 and (6 - row) or (row - 1)) * 4
                    end
                    if p > 0 then
                        sc += v
                    else
                        sc -= v
                    end
                end
            end
            if anti then
                sc = -sc
            end
            return sc * e.side
        end
        local function terminal()
            if fog then
                for _, sd in ipairs({ 1, -1 }) do
                    if seenKing[sd] and e:kingOf(sd) == nil then
                        return sd == e.side and -MATE or MATE
                    end
                end
                return nil
            end
            local ok, st, winner = pcall(e.status, e)
            if not ok or st == nil or st == "ongoing" then
                return nil
            end
            if winner == nil or winner == 0 then
                return 0
            end
            return winner == e.side and MATE or -MATE
        end
        local function isCap(m)
            local ok, cap = pcall(V.isCapture, e, m)
            return ok and cap
        end
        local function ordered()
            local list = e:legalMoves()
            local caps, quiet = {}, {}
            for _, m in ipairs(list) do
                if isCap(m) then
                    caps[#caps + 1] = m
                else
                    quiet[#quiet + 1] = m
                end
            end
            for _, m in ipairs(quiet) do
                caps[#caps + 1] = m
            end
            return caps
        end
        local function tick()
            nodes += 1
            if os.clock() - slice > 0.008 then
                if os.clock() > hard then
                    stopped = true
                    return
                end
                task.wait()
                slice = os.clock()
            end
        end
        local function scoreTerminal(t, ply)
            if t > 0 then
                return t - ply
            elseif t < 0 then
                return t + ply
            end
            return 0
        end
        -- after a move: same side still to move (double move) keeps the sign
        local function child(fn, before, depth, alpha, beta, ply, ...)
            if e.side == before then
                return fn(depth, alpha, beta, ply, ...)
            end
            return -fn(depth, -beta, -alpha, ply, ...)
        end
        local function qsearch(_, alpha, beta, ply, qd)
            tick()
            if stopped then
                return 0
            end
            local t = terminal()
            if t then
                return scoreTerminal(t, ply)
            end
            local stand = evalSide()
            if forced or qd >= 4 then
                return stand
            end
            if stand >= beta then
                return stand
            end
            if stand > alpha then
                alpha = stand
            end
            for _, m in ipairs(e:legalMoves()) do
                if isCap(m) and E.moveFlag(m) ~= V.F_DROP then
                    local before = e.side
                    e:makeMove(m)
                    local sc = child(qsearch, before, 0, alpha, beta, ply + 1, qd + 1)
                    e:undoMove()
                    if stopped then
                        return 0
                    end
                    if sc > alpha then
                        if sc >= beta then
                            return sc
                        end
                        alpha = sc
                    end
                end
            end
            return alpha
        end
        local function search(depth, alpha, beta, ply)
            tick()
            if stopped then
                return 0
            end
            local t = terminal()
            if t then
                return scoreTerminal(t, ply)
            end
            if depth <= 0 then
                return qsearch(0, alpha, beta, ply, 0)
            end
            local best = -math.huge
            local list = ordered()
            if #list == 0 then
                return evalSide()
            end
            for _, m in ipairs(list) do
                local before = e.side
                e:makeMove(m)
                local sc = child(search, before, depth - 1, alpha, beta, ply + 1)
                e:undoMove()
                if stopped then
                    return 0
                end
                if sc > best then
                    best = sc
                end
                if sc > alpha then
                    alpha = sc
                end
                if alpha >= beta then
                    break
                end
            end
            return best
        end

        local roots = {}
        for _, m in ipairs(ordered()) do
            if E.moveFlag(m) ~= V.F_DROP then
                roots[#roots + 1] = m
            end
        end
        if #roots == 0 then
            return nil
        end
        local rootScore = {}
        local bestMove, bestScore, done = roots[1], 0, 0
        for depth = 1, maxDepth or 4 do
            local alpha, dBest, dScore = -math.huge, nil, nil
            local scores = {}
            for _, m in ipairs(roots) do
                local before = e.side
                e:makeMove(m)
                local sc = child(search, before, depth - 1, alpha, math.huge, 1)
                e:undoMove()
                if stopped then
                    break
                end
                scores[m] = sc
                if not dScore or sc > dScore then
                    dBest, dScore = m, sc
                end
                if sc > alpha then
                    alpha = sc
                end
            end
            if stopped then
                break
            end
            bestMove, bestScore, done, rootScore = dBest, dScore, depth, scores
            -- try the best move first next time
            for i, m in ipairs(roots) do
                if m == dBest then
                    table.remove(roots, i)
                    table.insert(roots, 1, m)
                    break
                end
            end
            if math.abs(dScore) > MATE - 200 or os.clock() > start + (seconds or 1) * 0.5 then
                break
            end
        end

        local bestUci = e:moveToUci(bestMove)
        if duck and type(V.withDuck) == "function" then
            -- the duck: for the best few moves, put it where the opponent's captures hurt us least
            stopped = false
            hard = math.max(hard, os.clock() + 0.3) + (seconds or 1) * 0.5
            local cands = {}
            for _, m in ipairs(roots) do
                cands[#cands + 1] = m
            end
            table.sort(cands, function(a, b)
                return (rootScore[a] or -math.huge) > (rootScore[b] or -math.huge)
            end)
            local bestPair, bestVal
            for i = 1, math.min(4, #cands) do
                local m = cands[i]
                local okD, sqs = pcall(e.duckSquares, e, m)
                if okD and type(sqs) == "table" then
                    for _, d in ipairs(sqs) do
                        local md = V.withDuck(m, d)
                        local before = e.side
                        e:makeMove(md)
                        local val = child(qsearch, before, 0, -math.huge, math.huge, 1, 0)
                        e:undoMove()
                        if stopped then
                            break
                        end
                        -- keep the deeper search's preference between moves
                        val += (rootScore[m] or 0) * 0.5
                        if not bestVal or val > bestVal then
                            bestPair, bestVal = md, val
                        end
                    end
                end
                if stopped then
                    break
                end
            end
            if bestPair then
                bestUci = e:moveToUci(bestPair)
            else
                local okD, sqs = pcall(e.duckSquares, e, bestMove)
                if okD and type(sqs) == "table" and sqs[1] then
                    bestUci = e:moveToUci(V.withDuck(bestMove, sqs[1]))
                end
            end
        end

        local res = { best = bestUci, depth = done, nodes = nodes }
        local white = bestScore * e.side
        if math.abs(bestScore) > MATE - 200 then
            local plies = MATE - math.abs(bestScore)
            res.mate = ((plies + 1) // 2) * (white > 0 and 1 or -1)
        end
        res.score = math.clamp(white, -MATE, MATE)
        return res
    end
end

--// Script state \\--
local Genv = (typeof(getgenv) == "function" and getgenv()) or _G
for _, old in ipairs({ "__RoChessUnload", "__RoChessStop" }) do
    if type(Genv[old]) == "function" then
        pcall(Genv[old])
    end
end
Genv.__RoChessRun = (Genv.__RoChessRun or 0) + 1
local RUN = Genv.__RoChessRun
local Unloaded = false
local function alive()
    return not Unloaded and Genv.__RoChessRun == RUN
end

local IsTouch = UserInputService.TouchEnabled and not UserInputService.MouseEnabled

local S = {
    -- bots
    BotFarm = false, Bot = "jasper", BotColor = "Random", BotEngine = "Built-in", BotThink = 0.8,
    BotDelay = 0.3, Requeue = true, BotRequeueDelay = 2, BotAccuracy = 100,
    -- online
    OnlinePlay = false, OnlineThink = 1.5, DelayMin = 0.8, DelayMax = 3, Accuracy = 92, ClockAware = true,
    OnlineQueue = false, OnlineTc = "3+2", QueueDelay = 3, SkipVariants = false,
    -- puzzles
    SolvePuzzles = false, NextPuzzle = true, PuzzleThink = 0.6, PuzzleDelay = 0.4,
    SolveRush = false, AutoRush = false, RushDelay = 0.1, RushRestart = 4,
    -- assist
    Arrow = false, ArrowThink = 0.6, ArrowTheirs = false, ArrowEngine = "Same as bots",
    -- engine
    MaxDepth = 64, UseBook = true, Ponder = true, CrossCheck = false, CrossThink = 0.5, Variety = 8, Premove = true, Threads = 3, StrictTime = true, Speed = "Balanced",
    -- rewards
    ClaimTasks = false, AutoCrate = false, Crate = "pieces", AntiAfk = true,
    -- script
    Resume = true,
}
local SETTINGS_FILE = "RoChessDookie.json"
do
    local ok, data = pcall(function()
        return HttpService:JSONDecode(readfile(SETTINGS_FILE))
    end)
    if ok and type(data) == "table" then
        for k, v in pairs(data) do
            if S[k] ~= nil and type(S[k]) == type(v) then
                S[k] = v
            end
        end
    end
end
local saveQueued = false
local function saveSettings()
    if saveQueued then
        return
    end
    saveQueued = true
    task.delay(1, function()
        saveQueued = false
        pcall(function()
            writefile(SETTINGS_FILE, HttpService:JSONEncode(S))
        end)
    end)
end

local Stats = { Games = 0, Wins = 0, Draws = 0, Losses = 0, Puzzles = 0, Missed = 0, Status = "Idle", Eval = "-" }

local Connections, Cleanups = {}, {}
local function bind(signal, fn)
    local c = signal:Connect(fn)
    table.insert(Connections, c)
    return c
end
local function onCleanup(fn)
    table.insert(Cleanups, fn)
end

--// The game's modules \\--
local Chess = ReplicatedStorage:WaitForChild("Chess", 30)
local ClientFolder = ReplicatedStorage:WaitForChild("ChessClient", 30)
local function safeRequire(inst)
    if not inst then
        return nil
    end
    local ok, result = pcall(require, inst)
    return ok and result or nil
end
local function child(parent, name)
    return parent and parent:FindFirstChild(name)
end
local Mods = {
    Engine = safeRequire(child(Chess, "Engine")),
    Config = safeRequire(child(Chess, "Config")),
    Levels = safeRequire(child(Chess, "Levels")),
    Variants = safeRequire(child(Chess, "Variants")),
    Cosmetics = safeRequire(child(Chess, "Cosmetics")),
}
-- the game's own engines: only for bot games, puzzles and analysis (never while an online game is on)
local function gameBot()
    Mods.Bot = Mods.Bot or safeRequire(child(Chess, "Bot"))
    return Mods.Bot
end
local function vortexBot()
    Mods.Vortex = Mods.Vortex or safeRequire(child(Chess, "VortexBot"))
    return Mods.Vortex
end

local App
local NextScan = 0
local function isApp(t)
    return type(t) == "table" and type(rawget(t, "onBoardMove")) == "function"
        and type(rawget(t, "startBotGame")) == "function"
end
local function findApp()
    if isApp(App) then
        return App
    end
    local t = safeRequire(child(ClientFolder, "App"))
    if isApp(t) then
        App = t
        return App
    end
    if typeof(getgc) == "function" and os.clock() >= NextScan then
        NextScan = os.clock() + 5
        local ok, list = pcall(getgc, true)
        if ok and type(list) == "table" then
            for _, v in ipairs(list) do
                if isApp(v) then
                    App = v
                    return App
                end
            end
        end
    end
    return nil
end
local function session()
    local a = findApp()
    return a and a.session or nil
end
-- an online game that isn't over (the client reports on these)
local function onlineLive()
    local s = session()
    return s ~= nil and s.kind == "online" and not s.over
end
local function ready(s)
    return s ~= nil and not s.over and type(s.ucis) == "table"
        and type(s.isMyTurn) == "function" and s:isMyTurn()
end

--// Moves the way a finger makes them \\--
local Guard = { fn = nil, nextLook = 0 }
-- The client counts your inputs between moves (an InputBegan handler in App with one number in it).
-- A move with none at all is easy to spot, so each script move counts a tap or two first.
function Guard.find()
    if Guard.fn then
        return Guard.fn
    end
    if os.clock() < Guard.nextLook or typeof(getconnections) ~= "function" then
        return nil
    end
    Guard.nextLook = os.clock() + 10
    local ok, list = pcall(getconnections, UserInputService.InputBegan)
    if not ok or type(list) ~= "table" then
        return nil
    end
    for _, c in ipairs(list) do
        local okF, f = pcall(function()
            return c.Function
        end)
        if okF and type(f) == "function" then
            local okS, src = pcall(debug.info, f, "s")
            local okA, nparams = pcall(debug.info, f, "a")
            if okS and type(src) == "string" and src:find("ChessClient%.App$") and okA and nparams == 0 then
                local okU, ups = pcall(debug.getupvalues, f)
                local count, num = 0, nil
                if okU and type(ups) == "table" then
                    for _, v in pairs(ups) do
                        count += 1
                        num = v
                    end
                end
                if count == 1 and type(num) == "number" then
                    Guard.fn = f
                    return f
                end
            end
        end
    end
    return nil
end
function Guard.touch()
    local f = Guard.find()
    if not f then
        return false
    end
    for _ = 1, math.random(2, 4) do
        pcall(f)
    end
    return true
end

local PROMO = { q = 5, r = 4, b = 3, n = 2 }
local function squares(uci)
    local E = Mods.Engine
    if not E or type(uci) ~= "string" or #uci < 4 then
        return nil
    end
    local okF, from = pcall(E.algToIndex64, uci:sub(1, 2))
    local okT, to = pcall(E.algToIndex64, uci:sub(3, 4))
    if not okF or not okT or not from or not to then
        return nil
    end
    return from, to, PROMO[uci:sub(5, 5)] or 0
end
local function playUci(s, uci)
    local a = findApp()
    if not a or a.session ~= s or s.over then
        return false
    end
    local from, to, promo = squares(uci)
    if not from then
        return false
    end
    local before = #s.ucis
    if s.viewPly ~= #s.ucis and type(a.navigate) == "function" then
        -- looking back through the moves: the board only takes a move on the live position
        pcall(a.navigate, #s.ucis)
    end
    if s.kind == "online" then
        Guard.touch()
    end
    local board = a.board
    if board and type(board.commit) == "function" then
        -- the same call a finger ends in: the client sees a board press
        pcall(board.commit, board, from, to, promo, false)
    else
        pcall(a.onBoardMove, from, to, promo ~= 0 and promo or nil)
    end
    -- duck chess: "e2e4,d5" -> the board now waits for the duck's square, like the tap after a move
    local duckAt = uci:match(",(%a%d)$")
    if duckAt and Mods.Engine then
        local okD, dsq = pcall(Mods.Engine.algToIndex64, duckAt)
        local pick = board and rawget(board, "pickSquare")
        if okD and dsq and type(pick) == "function" then
            if s.kind == "online" then
                Guard.touch()
            end
            pcall(pick, dsq)
        end
    end
    return #s.ucis > before or a.session ~= s or s.over
end

--// Arrows: BoardView's own method (the board's copy reports arrows from your pieces online) \\--
local function rawSetArrow(board, name, from, to, color, alpha)
    local f
    local mt = getmetatable(board)
    if type(mt) == "table" then
        local cls = type(mt.__index) == "table" and mt.__index or mt
        f = rawget(cls, "setArrow")
    end
    if type(f) ~= "function" then
        if rawget(board, "setArrow") and onlineLive() then
            return false
        end
        f = board.setArrow
    end
    if type(f) ~= "function" then
        return false
    end
    return (pcall(f, board, name, from, to, color, alpha))
end
local Arrows = {}
local function showArrow(name, uci, color, alpha)
    local a = findApp()
    local board = a and a.board
    if not board then
        return
    end
    if not uci then
        if Arrows[name] then
            rawSetArrow(board, name, nil)
            Arrows[name] = nil
        end
        return
    end
    local from, to = squares(uci)
    if from and rawSetArrow(board, name, from, to, color, alpha) then
        Arrows[name] = uci
    end
end
local function arrowGone(name)
    local a = findApp()
    local board = a and a.board
    return Arrows[name] ~= nil and type(board) == "table" and type(board.arrows) == "table" and board.arrows[name] == nil
end
-- duck chess: light up the square the duck should go to (the class method, like the arrows)
local Tints = {}
local function rawSetTint(board, name, sq, color, alpha)
    local f
    local mt = getmetatable(board)
    if type(mt) == "table" then
        local cls = type(mt.__index) == "table" and mt.__index or mt
        f = rawget(cls, "setTint")
    end
    if type(f) ~= "function" then
        f = board.setTint
    end
    if type(f) ~= "function" then
        return false
    end
    return (pcall(f, board, name, sq, color, alpha))
end
local DUCK_TINT = Color3.fromRGB(80, 230, 120)
local function showDuck(uci)
    local a = findApp()
    local board = a and a.board
    if not board then
        return
    end
    local at = type(uci) == "string" and uci:match(",(%a%d)$")
    local okD, sq = false, nil
    if at and Mods.Engine then
        okD, sq = pcall(Mods.Engine.algToIndex64, at)
    end
    if okD and sq then
        if rawSetTint(board, "dookieDuck", sq, DUCK_TINT, 0.35) then
            Tints.dookieDuck = sq
        end
    elseif Tints.dookieDuck then
        rawSetTint(board, "dookieDuck", nil)
        Tints.dookieDuck = nil
    end
end
local function duckGone()
    local a = findApp()
    local board = a and a.board
    return Tints.dookieDuck ~= nil and type(board) == "table" and (type(board.tints) ~= "table" or board.tints.dookieDuck == nil)
end
local function clearArrows()
    for name in pairs(Arrows) do
        showArrow(name, nil)
    end
    showDuck(nil)
end
onCleanup(clearArrows)

--// Thinking \\--
local function fenSide(fen)
    local side = type(fen) == "string" and fen:match("^%S+%s+([wb])") or "w"
    return side == "b" and -1 or 1
end
local function searchArgs(s, ply)
    if s.fog and s.engine then
        -- fog: the moves you can't see are "?", so think from the view you have
        local ok, fen = pcall(s.engine.getFen, s.engine)
        if ok and type(fen) == "string" then
            return fen, {}
        end
    end
    if ply == nil and type(s.searchArgs) == "function" then
        local ok, fen, ucis = pcall(s.searchArgs, s)
        if ok and type(ucis) == "table" then
            return fen, ucis
        end
    end
    return s.startFen, table.move(s.ucis, 1, ply or #s.ucis, 1, {})
end
local function describe(res)
    if type(res) ~= "table" then
        return "-"
    end
    if res.book then
        return "book"
    end
    if res.mate then
        return ("%sM%d"):format(res.mate > 0 and "+" or "-", math.abs(res.mate))
    end
    if type(res.score) == "number" then
        return ("%+.2f"):format(res.score / 100)
    end
    return "-"
end
local function sanOf(s, ucis, uci)
    if s.variant then
        local mv, duck = tostring(uci):match("^([^,]+),(%a%d)$")
        if mv then
            return mv .. "  (duck to " .. duck .. ")"
        end
        return uci
    end
    local E = Mods.Engine
    local ok, san = pcall(function()
        local e = E.new(s.startFen)
        for _, u in ipairs(ucis) do
            e:makeMove(e:moveFromUci(u))
        end
        return e:moveToSan(e:moveFromUci(uci))
    end)
    return ok and type(san) == "string" and san or uci
end

local Think = { cache = {}, order = {}, busy = {} }
local function yielder()
    task.wait()
end
local STANDARD_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

--// Threads: helper engines in Actors (Parallel Luau), each searching its share of the moves at the same time \--
-- Each helper is a full copy of the engine running in its own Actor. A search splits the legal moves: this
-- thread takes one share, each helper another, all for the same think time; the best score at the deepest
-- depth every share finished wins. Needs the executor's run_on_actor + create_comm_channel; otherwise 1 thread.
local Threads = { workers = {}, jobId = 0, results = {}, status = "1 (this one)", supported = nil }
local WORKER_SRC = [[
local WID, CID = %d, %s
local ch = get_comm_channel(CID)
local Brain = loadstring(%s)({ ttBits = %d, slice = 0.006 })
local stopId, queue = {}, {}
local function flush()
    for i = 1, #queue do
        ch:Fire(table.unpack(queue[i]))
    end
    table.clear(queue)
end
ch.Event:Connect(function(kind, a)
    if kind == "job" and type(a) == "table" and a.w and a.w[WID] then
        local job = a
        task.spawn(function()
            local par = pcall(task.desynchronize)
            local function y()
                if par then
                    task.synchronize()
                    flush()
                    task.desynchronize()
                else
                    flush()
                    task.wait()
                end
            end
            Brain.setStrict(job.strict)
            Brain.setStyle(job.seed, job.amp)
            if job.kind == "answers" then
                -- one whole opponent move each: our answer to it (no work shared, none repeated)
                for _, u in job.w[WID] do
                    if stopId[job.id] then
                        break
                    end
                    local line = table.clone(job.ucis)
                    table.insert(line, u)
                    local t0 = os.clock()
                    local r = Brain.analyse(job.fen, line, job.seconds, job.maxDepth, y, function()
                        return stopId[job.id] == true
                    end)
                    queue[#queue + 1] = { "answer", WID, job.id, u, r and r.best, r and r.score, r and r.depth, r and r.mate, os.clock() - t0 }
                end
                if par then
                    task.synchronize()
                end
                flush()
                return
            end
            local only = {}
            for _, u in job.w[WID] do
                only[u] = true
            end
            local r = Brain.analyse(job.fen, job.ucis, job.seconds, job.maxDepth, y, function()
                return stopId[job.id] == true
            end, function(u, sc, d)
                queue[#queue + 1] = { "depth", WID, job.id, u, sc, d }
            end, only)
            if par then
                task.synchronize()
            end
            flush()
            ch:Fire("done", WID, job.id, r and r.best, r and r.score, r and r.depth)
        end)
    elseif kind == "stop" then
        stopId[a] = true
    elseif kind == "ping" then
        ch:Fire("ready", WID)
    end
end)
ch:Fire("ready", WID)
]]
function Threads.onMessage(kind, wid, jobId, u, sc, d, ...)
    if kind == "answer" then
        local r = Threads.results[jobId]
        if r and r.answer then
            r.answer(u, sc, d, ...)
        end
        return
    end
    if kind == "ready" then
        local w = Threads.workers[wid]
        if w then
            w.ready, w.missed = true, 0
        end
    elseif kind == "depth" then
        local r = Threads.results[jobId]
        if r and r[wid] and type(d) == "number" then
            r[wid][d] = { u, sc }
        end
    elseif kind == "done" then
        local r = Threads.results[jobId]
        if r then
            r.done[wid] = true
        end
    end
end
function Threads.live()
    local out = {}
    -- helpers that went quiet get asked again (a "ready" brings them back)
    if Threads.channel and os.clock() - (Threads.lastPing or 0) > 3 then
        for i = 1, math.max(0, (S.Threads or 1) - 1) do
            local w = Threads.workers[i]
            if w and (not w.ready or (w.missed or 0) >= 2) then
                Threads.lastPing = os.clock()
                pcall(function()
                    Threads.channel:Fire("ping")
                end)
                break
            end
        end
    end
    for i = 1, math.max(0, (S.Threads or 1) - 1) do
        local w = Threads.workers[i]
        if w and w.ready and (w.missed or 0) < 2 then
            out[#out + 1] = w
        end
    end
    return out
end
function Threads.refreshStatus()
    local n = #Threads.live()
    if (S.Threads or 1) <= 1 then
        Threads.status = "1 (this one)"
    elseif Threads.supported == false then
        Threads.status = "1: your executor can't run helper threads (needs run_on_actor)"
    elseif n == 0 then
        Threads.status = "Starting " .. (S.Threads - 1) .. " helper threads..."
    else
        Threads.status = ("%d running (this one + %d helpers)"):format(n + 1, n)
    end
end
function Threads.start()
    local want = math.max(0, (S.Threads or 1) - 1)
    if want == 0 or Threads.supported == false then
        Threads.refreshStatus()
        return
    end
    if typeof(run_on_actor) ~= "function" or typeof(create_comm_channel) ~= "function" or typeof(loadstring) ~= "function" then
        Threads.supported = false
        Threads.refreshStatus()
        return
    end
    if not Threads.channel then
        local ok, id, ch = pcall(create_comm_channel)
        if not ok or ch == nil then
            Threads.supported = false
            Threads.refreshStatus()
            return
        end
        Threads.cid, Threads.channel = id, ch
        Threads.conn = ch.Event:Connect(Threads.onMessage)
    end
    local cidLit = type(Threads.cid) == "number" and tostring(Threads.cid) or ("%q"):format(tostring(Threads.cid))
    local brainLit = ("%q"):format(BRAIN_SRC)
    local tt = math.floor(want <= 3 and 2 ^ 15 or want <= 7 and 2 ^ 14 or 2 ^ 13)
    for i = 1, want do
        if not Threads.workers[i] then
            -- one at a time: starting many engines at once is a CPU spike
            if i > 1 then
                task.wait(0.15)
            end
            local actor = Instance.new("Actor")
            actor.Name = "Worker"
            local okP = pcall(function()
                actor.Parent = game:GetService("ReplicatedFirst")
            end)
            if not okP then
                actor.Parent = workspace
            end
            local w = { id = i, actor = actor, ready = false, missed = 0 }
            Threads.workers[i] = w
            -- memory per helper shrinks as more are made (phones have little to spare)
            local src = WORKER_SRC:format(i, cidLit, brainLit, tt)
            local ok, err = pcall(run_on_actor, actor, src)
            if not ok then
                w.err = tostring(err)
            end
        end
    end
    Threads.refreshStatus()
    task.delay(4, function()
        if #Threads.live() == 0 and (S.Threads or 1) > 1 and alive() then
            Threads.supported = false
        end
        Threads.refreshStatus()
    end)
end
function Threads.stopAll()
    for _, w in Threads.workers do
        pcall(function()
            w.actor:Destroy()
        end)
    end
    Threads.workers = {}
    if Threads.conn then
        Threads.conn:Disconnect()
        Threads.conn = nil
    end
end
Brain.setStrict(S.StrictTime ~= false)
local SPEED_SLICE = { Smooth = 0.008, Balanced = 0.016, Fast = 0.03 }
Brain.setSlice(SPEED_SLICE[S.Speed] or 0.016)
onCleanup(Threads.stopAll)
task.defer(function()
    pcall(Threads.start)
end)
-- one search split over this thread and the helpers; nil when there are no helpers (or nothing to split)
function Threads.search(fen, ucis, seconds, maxDepth, stopIf)
    local live = Threads.live()
    if #live == 0 or not Threads.channel then
        return nil
    end
    local moves = Brain.legal(fen, ucis, yielder)
    if type(moves) ~= "table" or #moves < 3 then
        return nil
    end
    -- splitting one search over more than 3 helpers mostly repeats work: cap it (all helpers still
    -- answer their moves in parallel on their time, where nothing is repeated)
    local parts = math.min(#live + 1, #moves, 4)
    if parts < 2 then
        return nil
    end
    local shares = {}
    for i = 1, parts do
        shares[i] = {}
    end
    -- the previous best for this position (if any) goes to this thread; the rest round robin
    local hint = Threads.hint and Threads.hint[tostring(fen) .. "|" .. #ucis]
    if hint and table.find(moves, hint) then
        table.remove(moves, table.find(moves, hint))
        table.insert(moves, 1, hint)
    end
    for i, u in moves do
        table.insert(shares[((i - 1) % parts) + 1], u)
    end
    Threads.jobId += 1
    local id = Threads.jobId
    local seed, amp = 0, 0
    if Brain.getStyle then
        seed, amp = Brain.getStyle()
    end
    local job = { id = id, fen = fen, ucis = ucis, seconds = seconds, maxDepth = maxDepth, strict = S.StrictTime, seed = seed, amp = amp, w = {} }
    local res = { done = {}, [0] = {} }
    local used = {}
    for k = 2, parts do
        local w = live[k - 1]
        job.w[w.id] = shares[k]
        res[w.id] = {}
        used[#used + 1] = w
    end
    Threads.results[id] = res
    Threads.channel:Fire("job", job)
    -- this thread searches every move (so threads never make it worse); helpers search their share deeper
    local t0 = os.clock()
    local mr = Brain.analyse(fen, ucis, seconds, maxDepth, yielder, stopIf)
    local fullRun = os.clock() - t0 >= math.min(seconds * 0.8, 0.5)
    Threads.channel:Fire("stop", id)
    Threads.results[id] = nil
    if not mr or not mr.best then
        return mr
    end
    local function deepest(t)
        local m = 0
        for d in t do
            if type(d) == "number" and d > m then
                m = d
            end
        end
        return m
    end
    local pick = { u = mr.best, sc = mr.score or 0, d = mr.depth or 0 }
    local helped = 0
    for k = 2, parts do
        local w = live[k - 1]
        local t = res[w.id]
        local dd = deepest(t)
        if dd == 0 then
            if fullRun then
                w.missed = (w.missed or 0) + 1
            end
        else
            w.missed = 0
            local e = t[dd]
            local covers = table.find(shares[k], mr.best) ~= nil
            if covers and dd > pick.d then
                -- deeper look at the share holding our move: its pick is at least as good there
                pick = { u = e[1], sc = e[2], d = dd }
                helped += 1
            elseif dd >= pick.d and e[2] > pick.sc + 15 then
                pick = { u = e[1], sc = e[2], d = dd }
                helped += 1
            elseif e[2] > 99000 and e[2] > pick.sc then
                pick = { u = e[1], sc = e[2], d = dd }
                helped += 1
            end
        end
    end
    if pick.u ~= mr.best and Brain.allowsMate and Brain.allowsMate(fen, ucis, pick.u) then
        pick = { u = mr.best, sc = mr.score or 0, d = mr.depth or 0 }
    end
    Threads.hint = { [tostring(fen) .. "|" .. #ucis] = pick.u }
    local out = { best = pick.u, score = pick.sc, depth = math.max(pick.d, mr.depth or 0), threads = parts, helped = helped }
    if math.abs(pick.sc) > 99000 then
        local plies = 100000 - math.abs(pick.sc)
        local m2 = (plies + 1) // 2
        out.mate = pick.sc > 0 and m2 or -m2
    end
    return out
end

-- the game's opening book (the one its bots use): good opening moves straight away
local function bookMove(fen, ucis)
    if not S.UseBook or #ucis >= 24 or (fen ~= nil and fen ~= STANDARD_FEN) then
        return nil
    end
    Mods.Book = Mods.Book or safeRequire(child(Chess, "OpeningBook"))
    local B = Mods.Book
    if not B or type(B.candidates) ~= "function" then
        return nil
    end
    local ok, list = pcall(B.candidates, table.clone(ucis), { rating = 2400 })
    if not ok or type(list) ~= "table" or #list == 0 then
        return nil
    end
    -- the main lines; with "Mix it up" on, the less common good lines come up a lot more often
    local flat = math.clamp((S.Variety or 0) / 20, 0, 0.75)
    local top = math.min(flat > 0 and 6 or 3, #list)
    local best = list[1].w
    local weights, total = {}, 0
    for i = 1, top do
        -- skip rare sidelines (under 3% of the main move)
        local w = (list[i].w >= best * 0.03 or i == 1) and list[i].w ^ (1 - flat) or 0
        weights[i] = w
        total += w
    end
    local pick = math.random() * total
    for i = 1, top do
        pick -= weights[i]
        if pick <= 0 and weights[i] > 0 then
            return list[i].uci
        end
    end
    return list[1].uci
end

-- engine: "Built-in", "Vortex (server)" or "Game bot". Online games always use the built-in one.
local Style = { session = nil }
local function analyse(s, seconds, opts)
    opts = opts or {}
    if Style.session ~= s then
        -- a new game, a new style: the engine leans a little differently each game (opening only)
        Style.session = s
        if Brain.setStyle then
            Brain.setStyle(math.random(1, 0x3fffffff), S.Variety or 0)
        end
    end
    local fen, ucis = searchArgs(s, opts.ply)
    if opts.extra then
        ucis = table.clone(ucis)
        for _, u in opts.extra do
            table.insert(ucis, u)
        end
    end
    local engine = opts.engine or "Built-in"
    if s.kind == "online" or onlineLive() then
        engine = "Built-in"
    end
    if s.variant then
        engine = "Variant"
    end
    local key = ("%s|%d|%s|%s|%s|%s|%s"):format(tostring(s), #ucis, tostring(fen), engine, tostring(opts.maxDepth), tostring(seconds), opts.extra and table.concat(opts.extra, ",") or "")
    while Think.busy[key] and alive() do
        task.wait(0.05)
    end
    if Think.cache[key] then
        return Think.cache[key]
    end
    Think.busy[key] = true
    local res
    local ok, err = pcall(function()
        if engine == "Variant" then
            if not Mods.Variants or not Mods.Engine then
                return
            end
            res = VBrain.analyse(Mods.Variants, Mods.Engine, s.variant, fen, ucis, seconds, opts.maxDepth or 5)
            if res then
                res.src = "variant"
            end
            return
        end
        if not opts.maxDepth and s.kind ~= "puzzle" and s.kind ~= "rush" then
            local b = bookMove(fen, ucis)
            if b then
                res = { best = b, book = true, src = "book", depth = 0 }
                return
            end
        end
        if engine == "Vortex (server)" then
            local V = vortexBot()
            if V and V.analyse then
                local okV, r = pcall(V.analyse, fen, table.clone(ucis), seconds, 22)
                if okV and type(r) == "table" and r.best then
                    res = { best = r.best, score = r.score, mate = r.mate, depth = r.depth, src = "vortex" }
                    return
                end
            end
        elseif engine == "Game bot" then
            local B = gameBot()
            if B and B.analyse then
                local okB, r = pcall(B.analyse, fen, table.clone(ucis), seconds, 30)
                if okB and type(r) == "table" and r.best then
                    res = { best = r.best, score = r.score, mate = r.mate, depth = r.depth, src = "game" }
                    return
                end
            end
        end
        local stm = fenSide(fen) * ((#ucis % 2 == 0) and 1 or -1)
        local onDepth = opts.onDepth and function(uci, score, depth)
            opts.onDepth(uci, score * stm, depth)
        end
        local r
        if not opts.single and not onDepth and (S.Threads or 1) > 1 then
            r = Threads.search(fen, table.clone(ucis), seconds, opts.maxDepth or S.MaxDepth, opts.stopIf)
        end
        r = r or Brain.analyse(fen, table.clone(ucis), seconds, opts.maxDepth or S.MaxDepth, yielder, opts.stopIf, onDepth)
        if type(r) == "table" and r.best then
            -- the built-in engine scores for the side to move; show it from White's side like the game
            res = { best = r.best, score = (r.score or 0) * stm, mate = r.mate and r.mate * stm, depth = r.depth,
                src = (r.threads and r.threads > 1) and ("built-in x" .. r.threads) or "built-in" }
        end
    end)
    Think.busy[key] = nil
    if not ok then
        warn("[RoChess] think: " .. tostring(err))
    end
    if res and not opts.noCache then
        Think.cache[key] = res
        table.insert(Think.order, key)
        if #Think.order > 24 then
            Think.cache[table.remove(Think.order, 1)] = nil
        end
    end
    return res
end

--// Checking with the game's engine \\--
-- The client reports when its engine searches your live online position (by the position's FEN).
-- The same position seen from the other side (board flipped, colours swapped) is a different FEN
-- with the same best move (flipped back), so the game's engine can look at that one instead.
local function mirrorFen(fen)
    local place, side, castle, ep, half, full = fen:match("^(%S+)%s+(%S+)%s*(%S*)%s*(%S*)%s*(%S*)%s*(%S*)")
    if not place then
        return nil
    end
    local ranks = {}
    for r in place:gmatch("[^/]+") do
        table.insert(ranks, 1, (r:gsub("%a", function(c)
            return c == c:upper() and c:lower() or c:upper()
        end)))
    end
    local rights = ""
    castle = castle ~= "" and castle or "-"
    for _, c in ipairs({ "K", "Q", "k", "q" }) do
        local from = c == c:upper() and c:lower() or c:upper()
        if castle:find(from, 1, true) then
            rights ..= c
        end
    end
    if ep and ep:match("^%a%d$") then
        ep = ep:sub(1, 1) .. tostring(9 - tonumber(ep:sub(2, 2)))
    else
        ep = "-"
    end
    return ("%s %s %s %s %s %s"):format(table.concat(ranks, "/"), side == "w" and "b" or "w", rights == "" and "-" or rights, ep,
        half ~= "" and half or "0", full ~= "" and full or "1")
end
local function mirrorUci(u)
    if type(u) ~= "string" or not u:match("^%a%d%a%d") then
        return nil
    end
    return u:sub(1, 1) .. tostring(9 - tonumber(u:sub(2, 2))) .. u:sub(3, 3) .. tostring(9 - tonumber(u:sub(4, 4))) .. u:sub(5)
end
local function fenKey(fen)
    return type(fen) == "string" and fen:match("^(%S+ %S+ %S+ %S+)") or fen
end
local Cross = { checked = 0, agreed = 0, theirs = 0, last = "-" }
local function gameEngineMove(s, seconds)
    if s.variant or s.fog then
        return nil
    end
    local B = gameBot()
    if not B or type(B.analyse) ~= "function" or not s.engine then
        return nil
    end
    local okF, fen = pcall(s.engine.getFen, s.engine)
    if not okF or type(fen) ~= "string" then
        return nil
    end
    local mf = mirrorFen(fen)
    -- never hand it the live position itself
    if not mf or fenKey(mf) == fenKey(fen) then
        return nil
    end
    local okB, r = pcall(B.analyse, mf, {}, seconds, 30)
    if not okB or type(r) ~= "table" or not r.best then
        return nil
    end
    return { best = mirrorUci(r.best), score = r.score and -r.score, mate = r.mate and -r.mate, depth = r.depth, src = "game (flipped)" }
end

-- best move for the game on the board, with the opening book, the cross-check and accuracy
-- answers worked out before the opponent moved: to their only legal move (a premove), or to the move
-- we expected while thinking on their time. Used the moment that move lands.
local Ahead = { map = {} }
-- keyed by the exact moves so far + their move: an answer can never be used in another position
local function lineKey(s, base)
    return tostring(s) .. "|" .. table.concat(base, " ")
end
function Ahead.put(s, base, after, res, kind, spent, locked)
    local bk = lineKey(s, base)
    local k = bk .. ">" .. tostring(after)
    local old = Ahead.map[k]
    if old and (old.locked or (old.kind == "forced" and kind ~= "forced")) then
        -- a shown premove is final: more thinking never changes it
        old.spent += spent or 0
        return old
    end
    if old and (old.res.depth or 0) > (res.depth or 0) and not res.book then
        old.spent += spent or 0
        return old
    end
    local e = { s = s, base = bk, n = #base, after = after, res = res, kind = kind, spent = (old and old.spent or 0) + (spent or 0), locked = locked }
    Ahead.map[k] = e
    return e
end
function Ahead.get(s, base, after)
    local e = Ahead.map[lineKey(s, base) .. ">" .. tostring(after)]
    return e and e.res and e.res.best and e or nil
end
-- the answer for the move that just landed (s.ucis ends with their move)
function Ahead.landed(s)
    local n = #s.ucis
    if n == 0 then
        return nil
    end
    return Ahead.get(s, table.move(s.ucis, 1, n - 1, 1, {}), s.ucis[n])
end
-- everything ready for one position: { [theirMove] = entry }, count, forced entry
function Ahead.ready(s, base)
    local bk = lineKey(s, base)
    local out, n, forced = {}, 0, nil
    for _, e in Ahead.map do
        if e.base == bk and e.res and e.res.best then
            out[e.after] = e
            n += 1
            if e.kind == "forced" then
                forced = e
            end
        end
    end
    return out, n, forced
end
function Ahead.prune(s, n)
    for k, e in Ahead.map do
        if e.s ~= s or e.n < n then
            Ahead.map[k] = nil
        end
    end
end
-- good enough to play at once instead of thinking again
function Ahead.usable(e, think)
    if not e then
        return false
    end
    return e.locked or e.kind == "forced" or e.res.book or (e.res.mate and e.res.mate > 0) or (e.res.depth or 0) >= 6 or (e.spent or 0) >= (think or 0) * 0.9
end
-- their only legal move (after `extra` is played), or nil when they have a choice
local function forcedReply(s, extra)
    if s.variant or s.fog or not Brain.legal then
        return nil
    end
    local fen, ucis = searchArgs(s)
    ucis = table.clone(ucis)
    for _, u in extra or {} do
        table.insert(ucis, u)
    end
    local list = Brain.legal(fen, ucis, yielder)
    if type(list) == "table" and #list == 1 then
        return list[1]
    end
    return nil
end

-- thinking on the opponent's time: first their likely move, then our answer to it, until they move.
-- When they have only one legal move, our answer is a real premove: worked out fully and played at once.
local Ponder = { key = nil, running = false, forced = false, their = nil }
-- our answers to a list of their moves. With helper threads each one takes whole moves of its own,
-- so nothing is searched twice (the cheapest way to use more threads)
local function answerMoves(s, fen, ucis, base, list, t, stop)
    local todo = {}
    for i, u in list do
        if i % 6 == 0 then
            -- book lookups spread over frames (no hitch)
            task.wait()
            if stop() then
                return
            end
        end
        local e = Ahead.get(s, base, u)
        if not (e and (e.locked or e.kind == "forced" or e.res.book or (e.spent or 0) >= t * 0.9)) then
            local line = table.clone(ucis)
            table.insert(line, u)
            local b = S.UseBook and bookMove(fen, line)
            if b then
                Ahead.put(s, base, u, { best = b, book = true, src = "book", depth = 0 }, "answer", 0)
            else
                table.insert(todo, u)
            end
        end
    end
    if #todo == 0 or stop() then
        return
    end
    local live = #todo >= 2 and Threads.live() or {}
    local H = math.min(#live, #todo - 1)
    local mine, id, pending = todo, nil, 0
    if H > 0 and Threads.channel then
        Threads.jobId += 1
        id = Threads.jobId
        local seed, amp = 0, 0
        if Brain.getStyle then
            seed, amp = Brain.getStyle()
        end
        local job = { kind = "answers", id = id, fen = fen, ucis = ucis, seconds = t, maxDepth = S.MaxDepth, strict = S.StrictTime, seed = seed, amp = amp, w = {} }
        mine = {}
        for i, u in todo do
            local k = (i - 1) % (H + 1)
            if k == 0 then
                table.insert(mine, u)
            else
                local wid = live[k].id
                job.w[wid] = job.w[wid] or {}
                table.insert(job.w[wid], u)
                pending += 1
            end
        end
        Threads.results[id] = {
            answer = function(u, best, score, depth, mate, spent)
                pending -= 1
                if best and not stop() then
                    local line = table.clone(ucis)
                    table.insert(line, u)
                    local stm = fenSide(fen) * ((#line % 2 == 0) and 1 or -1)
                    Ahead.put(s, base, u, { best = best, score = (score or 0) * stm, mate = mate and mate * stm, depth = depth, src = "built-in (helper)" }, "answer", spent or t)
                end
            end,
        }
        Threads.channel:Fire("job", job)
    end
    for _, u in mine do
        if stop() then
            break
        end
        local t0 = os.clock()
        local r = analyse(s, t, { noCache = true, extra = { u }, stopIf = stop, single = true })
        if r and r.best and not stop() then
            Ahead.put(s, base, u, r, "answer", os.clock() - t0)
        end
    end
    if id then
        -- the helpers finish their share while this one rests (no busy waiting)
        local untilT = os.clock() + t * (math.ceil(#todo / (H + 1)) + 2) + 1
        while pending > 0 and not stop() and os.clock() < untilT do
            task.wait(0.05)
        end
        Threads.channel:Fire("stop", id)
        Threads.results[id] = nil
    end
end
local function ponder(s, seconds, think)
    if s.variant or s.fog or s.over or Ponder.running or not (S.Ponder or S.Premove) then
        return
    end
    local ply = #s.ucis
    local key = tostring(s) .. ":" .. ply
    if Ponder.key == key then
        return
    end
    Ponder.key = key
    Ponder.running = true
    task.spawn(function()
        pcall(function()
            local function stop()
                return not alive() or s.over or #s.ucis ~= ply
            end
            local base = table.clone(s.ucis)
            Ahead.prune(s, ply)
            local forced = S.Premove and forcedReply(s) or nil
            if forced then
                -- their only move: our answer gets a full search even if they move at once (a real premove)
                Ponder.forced = true
                Ponder.guess = forced
                Ponder.their = { forced }
                if not Ahead.get(s, base, forced) then
                    local t0 = os.clock()
                    local r = analyse(s, math.max(think or 1, 0.6), { noCache = true, extra = { forced }, stopIf = function()
                        return not alive() or s.over
                    end })
                    if r and r.best then
                        Ahead.put(s, base, forced, r, "forced", os.clock() - t0)
                    end
                end
                return
            end
            if not S.Ponder then
                return
            end
            -- premove v2: their moves likeliest first. The likeliest gets a deep answer first (it's the one
            -- shown, and a shown answer never changes); then every other move; then the likely ones deeper.
            -- It stops there and rests: no endless thinking draining the battery.
            local fen, ucis = searchArgs(s)
            local list = Brain.rank(fen, ucis, 2, 0.3, yielder, nil, stop)
            if type(list) ~= "table" or #list == 0 or stop() then
                return
            end
            local their = {}
            for i, it in list do
                their[i] = it.uci
            end
            Ponder.their = their
            Ponder.guess = their[1]
            local t = math.max(think or 0.5, 0.1)
            answerMoves(s, fen, ucis, base, { their[1] }, math.max(t * 3, 0.4), stop)
            answerMoves(s, fen, ucis, base, their, t, stop)
            answerMoves(s, fen, ucis, base, table.move(their, 2, math.min(8, #their), 1, {}), math.max(t * 3, 0.4), stop)
        end)
        Ponder.forced = false
        Ponder.guess = nil
        Ponder.running = false
    end)
end

local function chooseMove(s, think, opts)
    opts = opts or {}
    -- an answer worked out on their time: wait the moment it takes to land (longer for a premove)
    local waitUntil = os.clock() + (Ponder.forced and (math.max(think, 0.6) * 1.5 + 0.5) or 0.3)
    while Ponder.running and alive() and os.clock() < waitUntil do
        task.wait(0.02)
    end
    local res
    local hit = (not s.variant) and Ahead.landed(s) or nil
    local final = hit and not opts.noAhead and (hit.locked or hit.kind == "forced")
    if final then
        -- a premove that was shown: play exactly that, like a real premove
        local r = table.clone(hit.res)
        r.premove = true
        return r.best, r
    end
    if hit and not opts.noAhead and Ahead.usable(hit, think) then
        res = table.clone(hit.res)
        res.premove = hit.kind == "forced"
        res.ponderHit = hit.kind ~= "forced"
    elseif hit and not opts.noAhead then
        -- half-done on their time: the engine remembers that work, so only the rest of the time is needed
        res = analyse(s, math.max(think - (hit.spent or 0), think * 0.35), opts)
    else
        res = analyse(s, think, opts)
    end
    if not res or not res.best then
        return nil, res
    end
    local move = res.best
    -- the game's engine looks at it too; when they disagree, a short search of both moves decides
    if opts.cross and not res.book and not s.variant and not (res.mate and res.mate > 0) then
        local other = gameEngineMove(s, opts.crossTime or 0.5)
        if other and other.best then
            Cross.checked += 1
            if other.best == move then
                Cross.agreed += 1
                Cross.last = "Agreed on " .. move
            else
                local fen, ucis = searchArgs(s)
                local only = { [move] = true, [other.best] = true }
                local list = Brain.rank(fen, ucis, math.clamp((res.depth or 4) - 1, 3, 8), opts.crossTime or 0.5, yielder, only)
                if type(list) == "table" and #list == 2 and list[1].uci == other.best and list[1].score > list[2].score then
                    Cross.theirs += 1
                    Cross.last = ("Played the game's %s over %s (%+d)"):format(other.best, move, list[1].score - list[2].score)
                    move = other.best
                else
                    Cross.last = ("Kept %s over the game's %s"):format(move, other.best)
                end
            end
        end
    end
    -- accuracy: now and then a slightly worse move, never a blunder
    local acc = opts.accuracy or 100
    if acc < 100 and not res.book and not (res.mate and res.mate > 0) and math.random() * 100 >= acc then
        if s.variant then
            local weak = analyse(s, math.min(think, 0.4), { maxDepth = math.random(1, 2), noCache = true })
            if weak and weak.best then
                return weak.best, res, true
            end
        else
            local fen, ucis = searchArgs(s)
            local list = Brain.rank(fen, ucis, 3, math.clamp(think * 0.5, 0.2, 1), yielder)
            if type(list) == "table" and #list >= 2 then
                local top = list[1].score
                local margin = 25 + (100 - acc) * 4
                local pool, total = {}, 0
                for _, it in ipairs(list) do
                    if it.uci ~= move and it.score >= top - margin and it.score > -50000 then
                        local w = 1 / (1 + (top - it.score) / 25)
                        table.insert(pool, { uci = it.uci, w = w })
                        total += w
                    end
                end
                if #pool > 0 then
                    local pick, alt = math.random() * total, pool[#pool].uci
                    for _, it in ipairs(pool) do
                        pick -= it.w
                        if pick <= 0 then
                            alt = it.uci
                            break
                        end
                    end
                    -- a 3-ply look can miss a mate or a lost piece a bit further on: check both moves deeper
                    local sure = Brain.rank(fen, ucis, 5, math.clamp(think * 0.5, 0.25, 1.2), yielder, { [alt] = true, [move] = true })
                    if type(sure) == "table" and #sure == 2 then
                        local a, b = sure[1], sure[2]
                        local altScore = (a.uci == alt) and a.score or b.score
                        local bestScore = (a.uci == move) and a.score or b.score
                        if altScore > -50000 and altScore >= bestScore - margin - 40 then
                            return alt, res, true
                        end
                    end
                    -- not sure it's safe: play the real move
                    return move, res, false
                end
            end
        end
    end
    return move, res, false
end

local function countResult(s)
    if s.__dookieCounted or not s.over or not s.result or s.result == "*" then
        return
    end
    s.__dookieCounted = true
    Stats.Games += 1
    local outcome
    if s.result == "1/2-1/2" then
        Stats.Draws += 1
        outcome = "Draw"
    elseif (s.result == "1-0") == (s.myColor == 1) then
        Stats.Wins += 1
        outcome = "Win"
    else
        Stats.Losses += 1
        outcome = "Loss"
    end
    return outcome
end

--// Bot farm \\--
local BOT_IDS, BOT_LABELS, BOT_BY_LABEL = {}, {}, {}
for _, b in ipairs(Mods.Config and Mods.Config.BOTS or {}) do
    local label = ("%s (%d)"):format(b.name or b.id, b.rating or 0)
    table.insert(BOT_IDS, b.id)
    table.insert(BOT_LABELS, label)
    BOT_BY_LABEL[label] = b.id
end
local function botLabel(id)
    for i, b in ipairs(BOT_IDS) do
        if b == id then
            return BOT_LABELS[i]
        end
    end
    return BOT_LABELS[1]
end
local function startBotGame()
    local a = findApp()
    if not a or onlineLive() or a.joining then
        return
    end
    local color = S.BotColor == "White" and "white" or S.BotColor == "Black" and "black" or nil
    pcall(a.startBotGame, S.Bot, color)
end

task.spawn(function()
    local overAt
    while alive() do
        if S.BotFarm then
            local a = findApp()
            local s = a and a.session
            if not a then
                Stats.Status = "Waiting for the game to load"
            elseif onlineLive() then
                Stats.Status = "Online game on: bot farm waits"
            elseif s and s.kind == "bot" then
                if s.over then
                    countResult(s)
                    overAt = overAt or os.clock()
                    if S.Requeue and os.clock() - overAt >= S.BotRequeueDelay then
                        overAt = nil
                        Stats.Status = "Starting the next game"
                        startBotGame()
                        task.wait(1)
                    end
                elseif ready(s) then
                    overAt = nil
                    Stats.Status = "Thinking"
                    local started = os.clock()
                    local plyAt = #s.ucis
                    local move, res, human = chooseMove(s, S.BotThink, {
                        engine = S.BotEngine,
                        accuracy = S.BotAccuracy,
                        cross = S.CrossCheck and S.BotEngine == "Built-in",
                        crossTime = S.CrossThink,
                    })
                    if move and a.session == s and #s.ucis == plyAt and ready(s) then
                        local wait = S.BotDelay - (os.clock() - started)
                        if res and res.premove then
                            wait = math.min(wait, 0.15)
                        end
                        if wait > 0 then
                            task.wait(wait)
                        end
                        if a.session == s and #s.ucis == plyAt and ready(s) then
                            playUci(s, move)
                            Stats.Status = "Played " .. move .. (human and " (human move)" or "")
                            Stats.Eval = res.best .. "  " .. describe(res)
                        end
                    end
                else
                    Stats.Status = "Bot's turn"
                    if S.BotEngine == "Built-in" then
                        ponder(s, 4, S.BotThink)
                    end
                end
            elseif not a.searching and not a.joining then
                Stats.Status = "Starting a bot game"
                startBotGame()
                task.wait(1.5)
            end
        end
        task.wait(0.05)
    end
end)

--// Online \\--
local TC_IDS, TC_LABELS, TC_BY_LABEL = {}, {}, {}
for _, tc in ipairs(Mods.Config and Mods.Config.TIME_CONTROLS or {}) do
    local label = ("%s (%s)"):format(tc.label or tc.id, tc.class or "?")
    table.insert(TC_IDS, tc.id)
    table.insert(TC_LABELS, label)
    TC_BY_LABEL[label] = tc.id
end
-- variant queues (the game only lets you in after enough rated games; duck and fog are left out)
for _, v in ipairs(Mods.Variants and Mods.Variants.LIST or {}) do
    if type(v) == "table" and v.tc and v.id ~= "fog" and not v.duck then
        local label = ("%s (variant)"):format(v.name or v.id)
        table.insert(TC_IDS, v.tc)
        table.insert(TC_LABELS, label)
        TC_BY_LABEL[label] = v.tc
    end
end
local function tcLabel(id)
    for i, t in ipairs(TC_IDS) do
        if t == id then
            return TC_LABELS[i]
        end
    end
    return TC_LABELS[1]
end
-- seconds left on my clock right now (nil for untimed games)
local function myClock(s)
    local c = type(s.clocks) == "table" and s.clocks[s.myColor]
    if type(c) ~= "number" then
        return nil
    end
    local left = c / 1000
    if type(s.turnStart) == "number" and s.turnStart > 0 and #s.ucis >= 2 then
        left -= math.max(0, workspace:GetServerTimeNow() - s.turnStart)
    end
    return math.max(0, left)
end
-- older client: find its queue function by name
local function legacyQueue(a)
    for _, name in ipairs({ "findMatch", "startOnlineGame", "playOnline", "joinQueue", "queueOnline", "quickPlay" }) do
        if type(rawget(a, name)) == "function" then
            return rawget(a, name)
        end
    end
    return nil
end
local function queueOnline(fresh)
    local a = findApp()
    if not a or a.searching or a.joining or (a.inLiveGame and a.inLiveGame()) then
        return false
    end
    local s = a.session
    if not fresh and s and s.kind == "online" and s.over and type(a.newGame) == "function" then
        return (pcall(a.newGame))
    end
    if type(a.startSearch) == "function" then
        return (pcall(a.startSearch, S.OnlineTc))
    end
    local f = legacyQueue(a)
    return f ~= nil and (pcall(f))
end
local function onlineMove(a, s)
    local started = os.clock()
    local plyAt = #s.ucis
    local think = S.OnlineThink
    local dmin, dmax = S.DelayMin, math.max(S.DelayMin, S.DelayMax)
    local left = myClock(s)
    if S.ClockAware and left then
        -- about 30 moves to go: never spend more than a fair share of what's left
        local share = left / 30
        think = math.max(0.05, math.min(think, share * 0.6))
        dmin = math.min(dmin, share * 0.4)
        dmax = math.min(dmax, math.max(dmin, share * 0.8))
    end
    local move, res, human = chooseMove(s, think, {
        accuracy = S.Accuracy,
        cross = S.CrossCheck,
        crossTime = math.min(S.CrossThink, think),
    })
    if not move or a.session ~= s or #s.ucis ~= plyAt or not ready(s) then
        return
    end
    local wait = dmin + math.random() * (dmax - dmin) - (os.clock() - started)
    if res and res.premove then
        -- their move was forced and our answer was ready: play it like a premove
        wait = math.min(wait, 0.05 + math.random() * 0.1)
    end
    if wait > 0 then
        task.wait(wait)
    end
    if a.session == s and #s.ucis == plyAt and ready(s) then
        playUci(s, move)
        Stats.Status = ("Played %s (online%s)"):format(move, res.premove and ", premove" or res.ponderHit and ", ready on their time" or human and ", human move" or "")
        Stats.Eval = res.best .. "  " .. describe(res)
    end
end
task.spawn(function()
    local overAt
    while alive() do
        if S.OnlinePlay then
            local a = findApp()
            local s = a and a.session
            if s and s.kind == "online" then
                if s.over then
                    local outcome = countResult(s)
                    if outcome then
                        Stats.Status = "Game over: " .. outcome
                    end
                    if S.OnlineQueue and not S.BotFarm then
                        overAt = overAt or os.clock()
                        if os.clock() - overAt >= S.QueueDelay then
                            overAt = nil
                            Stats.Status = "Looking for the next game"
                            queueOnline(false)
                            task.wait(3)
                        end
                    end
                elseif S.SkipVariants and s.variant then
                    Stats.Status = "Variant game: playing it yourself"
                elseif ready(s) then
                    overAt = nil
                    Stats.Status = "Thinking (online)"
                    onlineMove(a, s)
                else
                    Stats.Status = "Opponent's turn"
                    ponder(s, 5, S.OnlineThink)
                end
            elseif a and S.OnlineQueue and not S.BotFarm and not a.searching and not a.joining
                and (not s or s.kind == "idle") then
                Stats.Status = "Queueing " .. tostring(S.OnlineTc)
                queueOnline(true)
                task.wait(3)
            elseif a and a.searching then
                Stats.Status = "Searching for an opponent"
            end
        end
        task.wait(0.05)
    end
end)

--// Puzzles and puzzle sprint \\--
local function puzzleMove(s)
    local pz = s.pz
    local known = pz and pz.sol and pz.sol[pz.step]
    local E = Mods.Engine
    if type(known) == "string" and E then
        local ok, legal = pcall(function()
            local e = E.new(s.startFen)
            for _, u in ipairs(s.ucis) do
                local m = e:moveFromUci(u)
                if not m then
                    return false
                end
                e:makeMove(m)
            end
            return e:moveFromUci(known) ~= nil
        end)
        if ok and legal then
            return known
        end
    end
    local res = analyse(s, S.PuzzleThink, { engine = S.BotEngine })
    return res and res.best
end
local function findPage(a, name)
    local gui = a and a.gui
    if typeof(gui) ~= "Instance" then
        gui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
        gui = gui and gui:FindFirstChild("ChessUI")
    end
    return gui and gui:FindFirstChild(name, true)
end
-- presses one of the game's buttons (ui.button: a "Face" TextButton with a "Label") by its text
local function pressButton(root, text)
    if not root then
        return false
    end
    for _, d in ipairs(root:GetDescendants()) do
        if d:IsA("TextLabel") and d.Name == "Label" and d.Text == text then
            local face = d:FindFirstAncestor("Face")
            if face and face:IsA("GuiButton") and face.AbsoluteSize.X > 0 then
                if typeof(firesignal) == "function" and pcall(firesignal, face.Activated) then
                    return true
                end
                if typeof(getconnections) == "function" then
                    local ok, list = pcall(getconnections, face.Activated)
                    if ok and type(list) == "table" and #list > 0 then
                        for _, c in ipairs(list) do
                            pcall(function()
                                if c.Function then
                                    c.Function()
                                else
                                    c:Fire()
                                end
                            end)
                        end
                        return true
                    end
                end
            end
        end
    end
    return false
end
local function nextPuzzle(a)
    if not a or (a.inLiveGame and a.inLiveGame()) then
        return
    end
    pcall(a.goHome)
    task.wait(0.3)
    pcall(a.openPuzzles)
end
task.spawn(function()
    local doneAt, rushIdleAt
    while alive() do
        local a = findApp()
        local s = a and a.session
        local kind = s and s.kind
        if (kind == "puzzle" and S.SolvePuzzles) or (kind == "rush" and S.SolveRush) then
            local pz = s.pz
            if pz and (pz.done or pz.wrong or s.over) then
                if not pz.__dookie then
                    pz.__dookie = true
                    if pz.outcome == "solved" and not pz.missed then
                        Stats.Puzzles += 1
                    elseif pz.wrong or pz.missed then
                        Stats.Missed += 1
                    end
                end
                if kind == "puzzle" and S.NextPuzzle then
                    doneAt = doneAt or os.clock()
                    if os.clock() - doneAt > 1.2 then
                        doneAt = nil
                        nextPuzzle(a)
                    end
                end
            elseif pz and not pz.busy and ready(s) then
                doneAt = nil
                local plyAt = #s.ucis
                local mv = puzzleMove(s)
                local delay = kind == "rush" and S.RushDelay or S.PuzzleDelay
                if delay > 0 then
                    task.wait(delay)
                end
                if mv and a.session == s and #s.ucis == plyAt and not pz.busy and ready(s) then
                    playUci(s, mv)
                end
            end
        else
            doneAt = nil
        end
        -- sprint: start the next run by itself
        if S.SolveRush and S.AutoRush and a and a.pages and a.pages.current == "rush" and not (kind == "rush" and not s.over) then
            rushIdleAt = rushIdleAt or os.clock()
            if os.clock() - rushIdleAt >= S.RushRestart then
                rushIdleAt = os.clock()
                pcall(a.openRush)
                task.wait(0.4)
                pressButton(findPage(a, "rush"), "Start")
            end
        else
            rushIdleAt = nil
        end
        task.wait(0.05)
    end
end)

--// Best-move arrow \\--
local ARROW_KINDS = { bot = true, online = true, puzzle = true, rush = true, analysis = true }
task.spawn(function()
    local lastKey, preShown
    while alive() do
        local a = findApp()
        local s = a and a.session
        if S.Arrow and s and ARROW_KINDS[s.kind] and not s.over and type(s.ucis) == "table" then
            local ply = s.kind == "analysis" and s.viewPly or #s.ucis
            local key = ("%s:%d:%d:%s"):format(tostring(s), #s.ucis, ply, tostring(S.ArrowTheirs))
            if key ~= lastKey then
                lastKey = key
                showArrow("dookieBest", nil)
                showArrow("dookiePre", nil)
                showDuck(nil)
                preShown = nil
                local mine = s.kind == "analysis" or (type(s.isMyTurn) == "function" and s:isMyTurn())
                if mine or S.ArrowTheirs then
                    local engine = S.ArrowEngine == "Same as bots" and S.BotEngine or S.ArrowEngine
                    local color = mine and Color3.fromRGB(90, 170, 255) or Color3.fromRGB(255, 95, 95)
                    local ucisNow = table.move(s.ucis, 1, ply, 1, {})
                    local hit = mine and s.kind ~= "analysis" and engine == "Built-in" and Ahead.landed(s) or nil
                    local res = (hit and (hit.locked or Ahead.usable(hit, S.ArrowThink))) and hit.res
                        or analyse(s, S.ArrowThink, { engine = engine, ply = s.kind == "analysis" and ply or nil })
                    local now = findApp()
                    if res and res.best and now and now.session == s and lastKey == key and S.Arrow then
                        showArrow("dookieBest", res.best, color, mine and 0.15 or 0.25)
                        if mine then
                            showDuck(res.best)
                        end
                        local ucis = table.move(s.ucis, 1, ply, 1, {})
                        Stats.Eval = ("%s%s  %s  (%s, depth %s)"):format(mine and "" or "they: ", sanOf(s, ucis, res.best), describe(res), res.src or "?", tostring(res.depth or "?"))
                        -- after our move, is their reply forced? then show our premove too
                        if mine and S.Premove and s.kind ~= "analysis" and not s.variant and not s.fog then
                            local forced = forcedReply(s, { res.best })
                            if forced and lastKey == key then
                                -- shown now = final: it gets a proper search and is stored, so that exact move gets played
                                local base = table.clone(s.ucis)
                                table.insert(base, res.best)
                                local old = Ahead.get(s, base, forced)
                                local t0 = os.clock()
                                local r2 = old and old.res or analyse(s, math.max(S.ArrowThink * 3, 0.5), { engine = engine, extra = { res.best, forced }, noCache = true })
                                if r2 and r2.best and not old then
                                    Ahead.put(s, base, forced, r2, "forced", os.clock() - t0, true)
                                end
                                if r2 and r2.best and lastKey == key and S.Arrow then
                                    preShown = r2.best
                                    showArrow("dookiePre", r2.best, Color3.fromRGB(175, 95, 255), 0.3)
                                    Stats.Eval ..= ("\nPremove: %s (their %s is forced)"):format(r2.best, forced)
                                end
                            end
                        end
                    end
                end
            elseif (S.Premove or S.Ponder) and s.kind ~= "analysis" and not s.variant and not s.fog
                and not (type(s.isMyTurn) == "function" and s:isMyTurn()) and preShown ~= "none" then
                -- their turn: answers to their moves get worked out; show the one for their likeliest move
                ponder(s, 5, S.ArrowThink)
                local ready, n, forcedE = Ahead.ready(s, s.ucis)
                local their = Ponder.their or {}
                local top = forcedE or (their[1] and ready[their[1]])
                if top then
                    top.locked = true
                end
                if top and preShown ~= top.res.best .. n then
                    preShown = top.res.best .. n
                    showArrow("dookiePre", top.res.best, Color3.fromRGB(175, 95, 255), top.kind == "forced" and 0.3 or 0.45)
                    if top.kind == "forced" then
                        Stats.Eval = ("Premove: %s (their only move is %s)"):format(top.res.best, top.after)
                    else
                        local lines = { ("Answers ready: %d of %d of their moves"):format(n, math.max(#their, n)) }
                        for i = 1, math.min(3, #their) do
                            local r = ready[their[i]]
                            if r then
                                -- listed = promised: this is what gets played if they play it
                                r.locked = true
                                table.insert(lines, ("if %s -> %s (%s)"):format(their[i], r.res.best, r.res.book and "book" or ("depth " .. tostring(r.res.depth or "?"))))
                            end
                        end
                        Stats.Eval = table.concat(lines, "\n")
                    end
                elseif not top and not Ponder.running and not S.Ponder then
                    preShown = "none"
                end
            elseif arrowGone("dookieBest") then
                -- the board cleared its arrows (a redraw): put ours back
                local uci = Arrows.dookieBest
                Arrows.dookieBest = nil
                showArrow("dookieBest", uci, Color3.fromRGB(90, 170, 255), 0.15)
            elseif duckGone() then
                local sq = Tints.dookieDuck
                Tints.dookieDuck = nil
                local a2 = findApp()
                if a2 and a2.board and rawSetTint(a2.board, "dookieDuck", sq, DUCK_TINT, 0.35) then
                    Tints.dookieDuck = sq
                end
            end
        else
            lastKey = nil
            if Arrows.dookieBest then
                showArrow("dookieBest", nil)
            end
            if Arrows.dookiePre then
                showArrow("dookiePre", nil)
            end
            if Tints.dookieDuck then
                showDuck(nil)
            end
        end
        task.wait(0.1)
    end
end)

--// Rewards \\--
local function request(payload)
    local a = findApp()
    if not a or type(a.request) ~= "function" then
        return nil
    end
    local ok, res = pcall(a.request, payload)
    return ok and res or nil
end
local function claimTasks()
    local a = findApp()
    if not a then
        return
    end
    local ids = {}
    for _, t in ipairs(Mods.Config and Mods.Config.DAILY_TASKS or {}) do
        table.insert(ids, t.id)
    end
    if #ids == 0 then
        ids = { "play", "win", "capture" }
    end
    local page = a.pages and a.pages.tasks
    if type(page) == "table" and type(page.claim) == "function" then
        -- the game's own claim button: it checks what's finished and shows the reward
        local fresh = request({ type = "tasks" })
        if type(fresh) == "table" and type(page.apply) == "function" then
            pcall(page.apply, fresh, true)
        end
        for _, id in ipairs(ids) do
            pcall(page.claim, id)
        end
        pcall(page.claim, "weekly")
        return
    end
    for _, id in ipairs(ids) do
        request({ type = "claimTask", id = id })
    end
end
task.spawn(function()
    while alive() do
        if S.ClaimTasks then
            claimTasks()
        end
        for _ = 1, 30 do
            if not alive() then
                break
            end
            task.wait(1)
        end
    end
end)
local function codesFromNote()
    local note = Chess and Chess:GetAttribute("CodesNote")
    local found = {}
    if type(note) == "string" then
        for word in note:gmatch("%f[%w][%u%d]+%f[%W]") do
            if #word >= 5 and word:find("%u") then
                table.insert(found, word)
            end
        end
    end
    return found
end
local function redeem(code)
    if type(code) ~= "string" or code == "" then
        return "empty"
    end
    local res = request({ type = "redeemCode", code = code })
    if type(res) ~= "table" then
        return "no answer"
    end
    return res.ok and "ok" or tostring(res.reason or res.error or res.msg or "refused")
end
local CRATES = {}
for _, c in ipairs(Mods.Cosmetics and Mods.Cosmetics.CRATES or {}) do
    if type(c) == "table" and c.id then
        table.insert(CRATES, c.id)
    end
end
if #CRATES == 0 then
    CRATES = { "pieces", "board", "effect", "background", "accessory" }
end
local CrateLog = "-"
task.spawn(function()
    while alive() do
        if S.AutoCrate then
            local res = request({ type = "openCrate", crate = S.Crate })
            if type(res) ~= "table" or not res.ok then
                local why = type(res) == "table" and (res.reason or res.error) or "no answer"
                if why ~= "busy" then
                    S.AutoCrate = false
                    CrateLog = "Stopped: " .. tostring(why)
                end
            else
                CrateLog = "Opened a " .. S.Crate .. " crate" .. (res.item and (": " .. tostring(res.item)) or "")
            end
        end
        task.wait(3)
    end
end)

local IdleOff = {}
local function setAntiAfk(on)
    if typeof(getconnections) ~= "function" then
        return false
    end
    local ok, list = pcall(getconnections, LocalPlayer.Idled)
    if not ok or type(list) ~= "table" then
        return false
    end
    if on then
        for _, c in ipairs(list) do
            pcall(function()
                c:Disable()
                table.insert(IdleOff, c)
            end)
        end
    else
        for _, c in ipairs(IdleOff) do
            pcall(function()
                c:Enable()
            end)
        end
        table.clear(IdleOff)
    end
    return true
end
task.delay(3, function()
    if S.AntiAfk and alive() then
        setAntiAfk(true)
    end
end)
onCleanup(function()
    setAntiAfk(false)
end)

-- matches can move you to another server: run again when you get there
local Queued = false
local function queueResume()
    if Queued or not S.Resume then
        return
    end
    local q = (typeof(queue_on_teleport) == "function" and queue_on_teleport)
        or (typeof(queueonteleport) == "function" and queueonteleport)
        or (typeof(syn) == "table" and syn.queue_on_teleport)
        or (typeof(fluxus) == "table" and fluxus.queue_on_teleport)
    if q and pcall(q, ("loadstring(game:HttpGet(%q))()"):format(SCRIPT_URL)) then
        Queued = true
    end
end
bind(LocalPlayer.OnTeleport, function(state)
    if state == Enum.TeleportState.Started or state == Enum.TeleportState.InProgress then
        pcall(writefile, SETTINGS_FILE, HttpService:JSONEncode(S))
        queueResume()
    end
end)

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
        Unloaded = true
        error("Couldn't load Vanta: " .. tostring(lib), 0)
    end
    Library = lib
end
if not alive() then
    return
end
local function notify(text, dur)
    pcall(Library.Notify, Library, { Title = "RoChess", Content = text, Duration = dur or 4 })
end

local Window = Library:CreateWindow({
    Title = "dookie hub",
    Subtitle = "RoChess",
    Size = IsTouch and Vector2.new(620, 400) or Vector2.new(860, 580),
    Keybind = Enum.KeyCode.RightControl,
    Search = true,
})
local function set(key, v)
    S[key] = v
    saveSettings()
end
local function toggle(box, key, text, tip, after)
    return box:AddToggle(key, {
        Text = text, Description = tip, Default = S[key],
        Callback = function(v)
            set(key, v)
            if after then
                after(v)
            end
        end,
    })
end
local function module(tab, key, title, tip, side, after)
    return tab:AddModule(key, {
        Title = title, Description = tip, Side = side, Default = S[key],
        Callback = function(v)
            set(key, v)
            if after then
                after(v)
            end
        end,
    })
end
-- every slider moves in tenths at least
local function slider(box, key, text, min, max, rounding, suffix, after)
    return box:AddSlider(key, {
        Text = text, Default = S[key], Min = min, Max = max, Increment = 1 / 10 ^ math.max(rounding or 0, 1), Suffix = suffix,
        Callback = function(v)
            set(key, v)
            if after then
                after(v)
            end
        end,
    })
end
local function dropdown(box, key, text, values, default, map)
    return box:AddDropdown(key, {
        Text = text, Values = values, Default = default or S[key], Searchable = #values > 8,
        Callback = function(v)
            set(key, map and map[v] or v)
        end,
    })
end
local function button(box, text, fn)
    return box:AddButton({ Text = text, Callback = function()
        task.spawn(fn)
    end })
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
local ENGINES = { "Built-in", "Vortex (server)", "Game bot" }

-- Play (bots)
do
    local Tab = Window:AddTab("Bots", "bot")
    local F = module(Tab, "BotFarm", "Bot farm", "Plays real games against the bot you pick, then starts the next one. Wins pay 30 XP; levels pay tokens", "Left")
    dropdown(F, "Bot", "Opponent", #BOT_LABELS > 0 and BOT_LABELS or { "jasper" }, botLabel(S.Bot), BOT_BY_LABEL)
    dropdown(F, "BotColor", "Play as", { "Random", "White", "Black" })
    dropdown(F, "BotEngine", "Engine", ENGINES)
    slider(F, "BotThink", "Think time", 0.1, 10, 1, "s")
    slider(F, "BotAccuracy", "Accuracy", 0, 100, 0, "%")
    slider(F, "BotDelay", "Move delay", 0, 5, 1, "s")
    toggle(F, "Requeue", "Start the next game by itself")
    slider(F, "BotRequeueDelay", "Wait before the next game", 0.5, 10, 1, "s")

    local E = Tab:AddSection({ Title = "Engines", Description = "Built-in: this script's engine, runs on your device. Vortex (server): the game's 2800 engine the Analysis page uses, very strong. Game bot: the game's own Bot module. Online games always use the built-in one", Side = "Right" })
    slider(E, "MaxDepth", "Built-in max depth", 1, 64, 0, "")
    toggle(E, "UseBook", "Opening book", "Plays the game's own opening book moves instantly in normal chess")
    toggle(E, "Ponder", "Premove v2: answers to all their moves", "While they think: our answer to EVERY move they could play (likeliest first, then deeper). Whatever they play, the move is ready at once. Purple arrow: the answer to their likeliest move")
    toggle(E, "Premove", "Premoves", "When the opponent has only one legal move, shows (purple arrow) and plays your answer right away")
    slider(E, "Variety", "Mix it up (a new style each game, 0 = off)", 0, 20, 1, "")
    toggle(E, "StrictTime", "Exact think time", "Stops right at the think time and shows only the move it settled on (off: may run a bit over to finish a depth)", function(on)
        Brain.setStrict(on)
    end)
    E:AddDropdown("Speed", {
        Text = "Think speed (Fast = deeper, tiny stutter while thinking)", Values = { "Smooth", "Balanced", "Fast" }, Default = S.Speed or "Balanced",
        Callback = function(v)
            set("Speed", v)
            Brain.setSlice(SPEED_SLICE[v] or 0.016)
        end,
    })
    E:AddDropdown("Threads", {
        Text = "Threads (engines thinking at once)", Values = { "1", "2", "3", "4", "5", "6", "8", "10", "12", "16", "24", "32" }, Default = tostring(S.Threads or 1),
        Callback = function(v)
            set("Threads", tonumber(v) or 1)
            if (tonumber(v) or 1) > 1 then
                task.spawn(Threads.start)
            else
                Threads.refreshStatus()
            end
        end,
    })
    status(E, function()
        return "Threads: " .. Threads.status
    end)
    button(E, "Start a bot game now", startBotGame)
    button(E, "Play the best move once", function()
        local s = session()
        if ready(s) and s.kind ~= "online" then
            local move = chooseMove(s, S.BotThink, { engine = S.BotEngine, cross = S.CrossCheck and S.BotEngine == "Built-in", crossTime = S.CrossThink })
            if move then
                playUci(s, move)
            end
        elseif s and s.kind == "online" then
            notify("Online: turn on Auto play online instead (it plays like a finger)", 4)
        end
    end)

    local St = Tab:AddSection({ Title = "Stats", Side = "Right" })
    status(St, function()
        local a = findApp()
        local p = a and a.profile
        local lines = {}
        local xp = p and tonumber(p.xp)
        if xp and Mods.Levels and Mods.Levels.of then
            local okL, level, into, need = pcall(Mods.Levels.of, xp)
            if okL then
                table.insert(lines, ("Level %s (%s / %s XP)"):format(tostring(level), tostring(into), tostring(need)))
            end
        end
        if p then
            local r = type(p.ratings) == "table" and p.ratings or {}
            local function rt(c)
                return r[c] and r[c].r and tostring(math.floor(r[c].r)) or "-"
            end
            table.insert(lines, ("Tokens %s   Bullet %s  Blitz %s  Rapid %s  Puzzles %s"):format(tostring(p.tokens or "-"), rt("bullet"), rt("blitz"), rt("rapid"),
                type(p.puzzle) == "table" and p.puzzle.r and tostring(math.floor(p.puzzle.r)) or "-"))
        end
        table.insert(lines, ("This run: %d games  %dW %dD %dL   puzzles %d solved, %d missed"):format(Stats.Games, Stats.Wins, Stats.Draws, Stats.Losses, Stats.Puzzles, Stats.Missed))
        local s = a and a.session
        table.insert(lines, (a and Stats.Status or "Waiting for the game to load") .. "   (" .. (s and (tostring(s.kind) .. (s.over and ", over" or "")) or "no game") .. ")")
        return table.concat(lines, "\n")
    end)
end

-- Online
do
    local Tab = Window:AddTab("Online", "globe")
    local O = module(Tab, "OnlinePlay", "Auto play online", "Plays your moves in live online games with the built-in engine, timed like a person", "Left")
    slider(O, "OnlineThink", "Think time", 0.1, 10, 1, "s")
    slider(O, "DelayMin", "Shortest move time", 0, 10, 1, "s")
    slider(O, "DelayMax", "Longest move time", 0, 15, 1, "s")
    slider(O, "Accuracy", "Accuracy", 0, 100, 0, "%")
    toggle(O, "ClockAware", "Play faster when the clock is low", "Never spends more than a fair share of your time left")
    toggle(O, "SkipVariants", "Leave variant games to me")

    local C = Tab:AddSection({ Title = "Check with the game's engine", Description = "Asks the game's own engine too. When the two disagree, a short search of both moves picks the better one", Side = "Left" })
    toggle(C, "CrossCheck", "Compare with the game's engine", "Online and in the bot farm (built-in engine). The game's engine is shown the same position flipped to the other side, which it doesn't report")
    slider(C, "CrossThink", "Its think time", 0.1, 5, 1, "s")
    status(C, function()
        if Cross.checked == 0 then
            return "No moves compared yet"
        end
        return ("Compared %d moves: agreed on %d (%d%%), played the game's move %d times\n%s"):format(Cross.checked, Cross.agreed,
            math.floor(Cross.agreed / Cross.checked * 100 + 0.5), Cross.theirs, Cross.last)
    end)

    local Q = Tab:AddSection({ Title = "Queue", Side = "Right" })
    toggle(Q, "OnlineQueue", "Queue the next game", "Finds a new game when one ends (waits while the bot farm is on)")
    dropdown(Q, "OnlineTc", "Time control", #TC_LABELS > 0 and TC_LABELS or { "3+2" }, tcLabel(S.OnlineTc), TC_BY_LABEL)
    slider(Q, "QueueDelay", "Wait after a game", 0.5, 15, 1, "s")
    button(Q, "Queue now", function()
        queueOnline(true)
    end)

    local G = Tab:AddSection({ Title = "Staying hidden", Description = "The client reports some things about your online moves to the server. This keeps them looking like yours", Side = "Right" })
    G:AddLabel({ Text = "Moves go through the board like a finger, with a tap or two counted first. Only the built-in engine thinks on the real position (the game's engines report it); the game's engine check uses the flipped copy. The arrow is drawn without the board's reporting copy. Below 100% accuracy it sometimes plays a slightly worse move, never a blunder.", Color = "SubText" })
    status(G, function()
        return ("Input counter: %s"):format(Guard.find() and "found" or "not found (older client, or not loaded yet)")
    end)
end

-- Puzzles
do
    local Tab = Window:AddTab("Puzzles", "puzzle")
    local P = module(Tab, "SolvePuzzles", "Auto solve puzzles", "Plays the puzzle's solution, or the engine's move when the server keeps it hidden", "Left")
    toggle(P, "NextPuzzle", "Load the next puzzle")
    slider(P, "PuzzleThink", "Engine time", 0.1, 10, 1, "s")
    slider(P, "PuzzleDelay", "Move delay", 0, 5, 1, "s")
    button(P, "Open puzzles", function()
        local a = findApp()
        if a then
            pcall(a.openPuzzles)
        end
    end)

    local R = module(Tab, "SolveRush", "Auto solve sprint", "Solves each Puzzle Sprint puzzle as it shows up", "Right")
    toggle(R, "AutoRush", "Start runs by itself", "Presses the sprint page's Start button when a run ends (open the page first)")
    slider(R, "RushDelay", "Move delay", 0, 3, 1, "s")
    slider(R, "RushRestart", "Wait between runs", 1, 30, 1, "s")
    button(R, "Open sprint", function()
        local a = findApp()
        if a then
            pcall(a.openRush)
        end
    end)
end

-- Assist
do
    local Tab = Window:AddTab("Assist", "lightbulb")
    local A = module(Tab, "Arrow", "Best-move arrow", "Draws the best move on the board in bot games, online games, puzzles and analysis", "Left", function(v)
        if not v then
            clearArrows()
        end
    end)
    slider(A, "ArrowThink", "Think time", 0.1, 10, 1, "s")
    toggle(A, "ArrowTheirs", "Show their best move too", "A red arrow on the opponent's turn: what they'll probably play")
    dropdown(A, "ArrowEngine", "Engine", { "Same as bots", "Built-in", "Vortex (server)", "Game bot" })
    local Ev = Tab:AddSection({ Title = "Engine says", Side = "Right" })
    status(Ev, function()
        return "Best: " .. Stats.Eval
    end)
end

-- Rewards
do
    local Tab = Window:AddTab("Rewards", "gift")
    local T = Tab:AddSection({ Title = "Daily tasks", Side = "Left" })
    toggle(T, "ClaimTasks", "Claim finished tasks", "Daily and weekly rewards, through the game's own claim button", function(v)
        if v then
            task.spawn(claimTasks)
        end
    end)
    button(T, "Claim now", claimTasks)

    local C = Tab:AddSection({ Title = "Codes", Description = "Codes need you to be in the game's group", Side = "Right" })
    local codeLabel = C:AddLabel({ Text = "", Color = "SubText" })
    button(C, "Redeem the game's codes", function()
        local list = codesFromNote()
        if #list == 0 then
            codeLabel:SetText("No code in the game's note right now")
            return
        end
        local out = {}
        for _, c in ipairs(list) do
            table.insert(out, c .. ": " .. redeem(c))
        end
        codeLabel:SetText(table.concat(out, "\n"))
    end)
    local typed = ""
    C:AddInput("TypedCode", { Text = "Code", Placeholder = "type a code", Default = "", Callback = function(v)
        typed = v
    end })
    button(C, "Redeem typed code", function()
        codeLabel:SetText(typed .. ": " .. redeem(typed))
    end)

    local K = Tab:AddSection({ Title = "Crates", Description = "10 tokens each. Stops by itself when you run out", Side = "Left" })
    dropdown(K, "Crate", "Crate", CRATES)
    toggle(K, "AutoCrate", "Open crates")
    status(K, function()
        return CrateLog
    end)

    local I = Tab:AddSection({ Title = "Script", Side = "Right" })
    toggle(I, "AntiAfk", "Anti-AFK", "Stops the 20 minute idle kick", setAntiAfk)
    toggle(I, "Resume", "Run again after a teleport", "Matches can move you to another server; this starts the script there with your settings")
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
Genv.__RoChessUnload = function()
    cleanup()
    pcall(Library.Unload, Library)
end

notify(findApp() and "Loaded. Bot farm, online play, puzzles and the arrow are in the tabs" or "Loaded. Waiting for the chess client...", 5)
