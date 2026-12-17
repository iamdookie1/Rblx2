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

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
local SCRIPT_URL = "https://raw.githubusercontent.com/iamdookie1/Rblx2/main/Games/RoChess.lua"

local Brain = (function()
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

    local TBITS = 2 ^ 18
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
    local ML, MS = {}, {}
    for p = 0, MAXPLY + 2 do
        ML[p], MS[p] = {}, {}
        K1[p], K2[p] = 0, 0
    end

    local nodes, deadline, hardDeadline, sliceStart, stopped, canStop = 0, 0, 0, 0, false, false
    local yieldFn, SLICE = nil, 0.01
    local MIN_DEPTH = 6
    local rootBest, rootScore = 0, 0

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
        if (canStop and now >= deadline) or now >= hardDeadline then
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
            if stand + gain + 200 > alpha then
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
        if v > 400000 then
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
        if not pv and not inCheck and abs(beta) < MATE_BOUND then
            if depth <= 6 and ev - 85 * depth >= beta then return ev end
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
            end
        end
        if pv and ttMove == 0 and depth >= 5 then depth -= 1 end
        local list, scores = ML[ply], MS[ply]
        local n = gen(list, scores, false, ply)
        if ttMove ~= 0 then
            for i = 1, n do
                if list[i] == ttMove then
                    scores[i] = 100000000
                    break
                end
            end
        end
        local futile = not pv and not inCheck and depth <= 3 and ev + 90 + 110 * depth <= alpha
        local lmpLimit = 3 + depth * depth * 2
        local best, bestMove, legal = -INF, 0, 0
        local origAlpha = alpha
        for i = 1, n do
            local m = pick(list, scores, i, n)
            local from = m % 128
            local to = (m // 128) % 128
            local p = board[from]
            local flag = m // 131072
            local quiet = board[to] == 0 and (m // 16384) % 8 == 0 and flag ~= 2
            makeMove(m)
            if attacked(kingSq[1 - side], side) then
                unmakeMove()
            else
                legal += 1
                local gives = attacked(kingSq[side], 1 - side)
                local skip = false
                if quiet and not gives and not inCheck and legal > 1 and best > -MATE_BOUND then
                    if futile then
                        skip = true
                    elseif not pv and depth <= 4 and legal > lmpLimit then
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
                            if HIST[p][to] > 20000 then r -= 1 end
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
                                    bumpHistory(p, to, depth * depth)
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

    local function think(seconds, maxDepth, yielder)
        local start = clock()
        deadline = start + (seconds or 1)
        hardDeadline = start + max((seconds or 1) * 4, 1.5)
        sliceStart = start
        yieldFn = yielder
        stopped, canStop, nodes = false, false, 0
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
        if #moves == 0 then return nil end
        local bestMove, bestScore, doneDepth = moves[1], evaluate(), 0
        if #moves == 1 then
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
            if d >= MIN_DEPTH then canStop = true end
            if abs(sc) > MATE_BOUND and d >= (MATE - abs(sc)) + 1 then break end
            if canStop and clock() - start > (seconds or 1) * 0.6 then break end
        end
        yieldFn = nil
        local res = { best = toUci(bestMove), score = bestScore, depth = doneDepth, nodes = nodes }
        if abs(bestScore) > MATE_BOUND then
            local plies = MATE - abs(bestScore)
            local moves2 = (plies + 1) // 2
            res.mate = bestScore > 0 and moves2 or -moves2
        end
        return res
    end

    local busy = false

    local function analyse(fen, ucis, seconds, maxDepth, yielder)
        while busy do
            if yielder then yielder() else return nil end
        end
        busy = true
        local ok, res = pcall(function()
            if not setPosition(fen, ucis) then return nil end
            return think(seconds, maxDepth, yielder)
        end)
        busy = false
        if ok then return res end
        return nil
    end

    return {
        analyse = analyse,
        setPosition = setPosition,
        think = think,
        perft = perft,
        START_FEN = START_FEN,
    }
end)()

--// Variant games (Chess960, three-check, atomic, giveaway, horde, ...): a small search that runs on
-- the game's own variant rules (ReplicatedStorage.Chess.Variants), so every variant plays legally.
local VBrain = {}
do
    local VAL = { 100, 315, 330, 500, 920, 0 }
    -- a little positional sense: knights and bishops toward the middle, pawns forward
    local CENTER, CW = {}, { 3, 6, 5, 1, 2, 0 }
    for i = 1, 64 do
        local f, r = (i - 1) % 8, (i - 1) // 8
        CENTER[i] = 3.5 - math.max(math.abs(f - 3.5), math.abs(r - 3.5))
    end
    function VBrain.analyse(V, E, variant, startFen, ucis, seconds, maxDepth)
        local okE, e = pcall(V.newEngine, variant, startFen or V.STANDARD_FEN)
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
        local anti = type(e.def) == "table" and e.def.royal == "none"
        local deadline = os.clock() + (seconds or 1)
        local slice = os.clock()
        local stopped = false
        local nodes = 0
        local MATE = 90000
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
            local ok, st, winner = pcall(e.status, e)
            if not ok or st == nil or st == "ongoing" then
                return nil
            end
            if winner == nil or winner == 0 then
                return 0
            end
            return winner == e.side and MATE or -MATE
        end
        local function ordered()
            local list = e:legalMoves()
            local caps, quiet = {}, {}
            for _, m in ipairs(list) do
                local okC, cap = pcall(V.isCapture, e, m)
                if okC and cap then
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
        local function search(depth, alpha, beta, ply)
            nodes += 1
            if os.clock() - slice > 0.008 then
                if os.clock() > deadline then
                    stopped = true
                    return 0
                end
                task.wait()
                slice = os.clock()
            end
            local t = terminal()
            if t then
                if t > 0 then
                    return t - ply
                elseif t < 0 then
                    return t + ply
                end
                return 0
            end
            if depth <= 0 then
                return evalSide()
            end
            local best = -math.huge
            for _, m in ipairs(ordered()) do
                local before = e.side
                e:makeMove(m)
                local sc
                if e.side == before then
                    -- double-move variants: still my turn
                    sc = search(depth - 1, alpha, beta, ply + 1)
                else
                    sc = -search(depth - 1, -beta, -alpha, ply + 1)
                end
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
        local bestMove, bestScore, done = roots[1], 0, 0
        for depth = 1, maxDepth or 4 do
            local alpha, dBest, dScore = -math.huge, nil, nil
            for _, m in ipairs(roots) do
                local before = e.side
                e:makeMove(m)
                local sc
                if e.side == before then
                    sc = search(depth - 1, alpha, math.huge, 1)
                else
                    sc = -search(depth - 1, -math.huge, -alpha, 1)
                end
                e:undoMove()
                if stopped then
                    break
                end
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
            bestMove, bestScore, done = dBest, dScore, depth
            -- try the best move first next time
            for i, m in ipairs(roots) do
                if m == dBest then
                    table.remove(roots, i)
                    table.insert(roots, 1, m)
                    break
                end
            end
            if math.abs(dScore) > MATE - 200 or os.clock() > deadline then
                break
            end
        end
        local res = { best = e:moveToUci(bestMove), depth = done, nodes = nodes }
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
    BotDelay = 0.3, Requeue = true, BotRequeueDelay = 2,
    -- online
    OnlinePlay = false, OnlineThink = 1.5, DelayMin = 0.8, DelayMax = 3, Accuracy = 92, ClockAware = true,
    OnlineQueue = false, OnlineTc = "3+2", QueueDelay = 3, SkipVariants = false,
    -- puzzles
    SolvePuzzles = false, NextPuzzle = true, PuzzleThink = 0.6, PuzzleDelay = 0.4,
    SolveRush = false, AutoRush = false, RushDelay = 0.1, RushRestart = 4,
    -- assist
    Arrow = false, ArrowThink = 0.6, ArrowTheirs = false, ArrowEngine = "Same as bots",
    -- engine
    MaxDepth = 64,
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
local function clearArrows()
    for name in pairs(Arrows) do
        showArrow(name, nil)
    end
end
onCleanup(clearArrows)

--// Thinking \\--
local function fenSide(fen)
    local side = type(fen) == "string" and fen:match("^%S+%s+([wb])") or "w"
    return side == "b" and -1 or 1
end
local function searchArgs(s, ply)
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
-- engine: "Built-in", "Vortex (server)" or "Game bot". Online games always use the built-in one.
local function analyse(s, seconds, opts)
    opts = opts or {}
    local fen, ucis = searchArgs(s, opts.ply)
    local engine = opts.engine or "Built-in"
    if s.kind == "online" or onlineLive() then
        engine = "Built-in"
    end
    if s.variant then
        engine = "Variant"
    end
    local key = ("%s|%d|%s|%s|%s|%s"):format(tostring(s), #ucis, tostring(fen), engine, tostring(opts.maxDepth), tostring(seconds))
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
            if s.fog or (s.vdef and s.vdef.duck) or not Mods.Variants or not Mods.Engine then
                return
            end
            res = VBrain.analyse(Mods.Variants, Mods.Engine, s.variant, fen, ucis, seconds, opts.maxDepth or 4)
            if res then
                res.src = "variant"
            end
            return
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
        local r = Brain.analyse(fen, table.clone(ucis), seconds, opts.maxDepth or S.MaxDepth, yielder)
        if type(r) == "table" and r.best then
            -- the built-in engine scores for the side to move; show it from White's side like the game
            local stm = fenSide(fen) * ((#ucis % 2 == 0) and 1 or -1)
            res = { best = r.best, score = (r.score or 0) * stm, mate = r.mate and r.mate * stm, depth = r.depth, src = "built-in" }
        end
    end)
    Think.busy[key] = nil
    if not ok then
        warn("[RoChess] think: " .. tostring(err))
    end
    if res then
        Think.cache[key] = res
        table.insert(Think.order, key)
        if #Think.order > 24 then
            Think.cache[table.remove(Think.order, 1)] = nil
        end
    end
    return res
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
                    local res = analyse(s, S.BotThink, { engine = S.BotEngine })
                    if res and res.best and a.session == s and #s.ucis == plyAt and ready(s) then
                        local wait = S.BotDelay - (os.clock() - started)
                        if wait > 0 then
                            task.wait(wait)
                        end
                        if a.session == s and #s.ucis == plyAt and ready(s) then
                            playUci(s, res.best)
                            Stats.Status = "Played " .. res.best
                            Stats.Eval = res.best .. "  " .. describe(res)
                        end
                    end
                else
                    Stats.Status = "Bot's turn"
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
    local weak = math.random() * 100 >= S.Accuracy
    local res = analyse(s, think, { maxDepth = weak and math.random(1, 3) or nil })
    if not res or not res.best or a.session ~= s or #s.ucis ~= plyAt or not ready(s) then
        return
    end
    local wait = dmin + math.random() * (dmax - dmin) - (os.clock() - started)
    if wait > 0 then
        task.wait(wait)
    end
    if a.session == s and #s.ucis == plyAt and ready(s) then
        playUci(s, res.best)
        Stats.Status = ("Played %s (online%s)"):format(res.best, weak and ", human move" or "")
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
                elseif s.fog or (s.vdef and s.vdef.duck) then
                    Stats.Status = "Fog / duck games: play these yourself"
                elseif ready(s) then
                    overAt = nil
                    Stats.Status = "Thinking (online)"
                    onlineMove(a, s)
                else
                    Stats.Status = "Opponent's turn"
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
    local lastKey
    while alive() do
        local a = findApp()
        local s = a and a.session
        if S.Arrow and s and ARROW_KINDS[s.kind] and not s.over and type(s.ucis) == "table" then
            local ply = s.kind == "analysis" and s.viewPly or #s.ucis
            local key = ("%s:%d:%d:%s"):format(tostring(s), #s.ucis, ply, tostring(S.ArrowTheirs))
            if key ~= lastKey then
                lastKey = key
                showArrow("dookieBest", nil)
                local mine = s.kind == "analysis" or (type(s.isMyTurn) == "function" and s:isMyTurn())
                if mine or S.ArrowTheirs then
                    local engine = S.ArrowEngine == "Same as bots" and S.BotEngine or S.ArrowEngine
                    local res = analyse(s, S.ArrowThink, { engine = engine, ply = s.kind == "analysis" and ply or nil })
                    local now = findApp()
                    if res and res.best and now and now.session == s and lastKey == key and S.Arrow then
                        local color = mine and Color3.fromRGB(90, 170, 255) or Color3.fromRGB(255, 95, 95)
                        showArrow("dookieBest", res.best, color, mine and 0.15 or 0.25)
                        local ucis = table.move(s.ucis, 1, ply, 1, {})
                        Stats.Eval = ("%s%s  %s  (%s, depth %s)"):format(mine and "" or "they: ", sanOf(s, ucis, res.best), describe(res), res.src or "?", tostring(res.depth or "?"))
                    end
                end
            elseif arrowGone("dookieBest") then
                -- the board cleared its arrows (a redraw): put ours back
                local uci = Arrows.dookieBest
                Arrows.dookieBest = nil
                showArrow("dookieBest", uci, Color3.fromRGB(90, 170, 255), 0.15)
            end
        else
            lastKey = nil
            if Arrows.dookieBest then
                showArrow("dookieBest", nil)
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
    slider(F, "BotDelay", "Move delay", 0, 5, 1, "s")
    toggle(F, "Requeue", "Start the next game by itself")
    slider(F, "BotRequeueDelay", "Wait before the next game", 0.5, 10, 1, "s")

    local E = Tab:AddSection({ Title = "Engines", Description = "Built-in: this script's engine, runs on your device. Vortex (server): the game's 2800 engine the Analysis page uses, very strong. Game bot: the game's own Bot module. Online games always use the built-in one", Side = "Right" })
    slider(E, "MaxDepth", "Built-in max depth", 1, 64, 0, "")
    button(E, "Start a bot game now", startBotGame)
    button(E, "Play the best move once", function()
        local s = session()
        if ready(s) and s.kind ~= "online" then
            local res = analyse(s, S.BotThink, { engine = S.BotEngine })
            if res and res.best then
                playUci(s, res.best)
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
    slider(O, "Accuracy", "Accuracy", 50, 100, 0, "%")
    toggle(O, "ClockAware", "Play faster when the clock is low", "Never spends more than a fair share of your time left")
    toggle(O, "SkipVariants", "Leave variant games to me")

    local Q = Tab:AddSection({ Title = "Queue", Side = "Right" })
    toggle(Q, "OnlineQueue", "Queue the next game", "Finds a new game when one ends (waits while the bot farm is on)")
    dropdown(Q, "OnlineTc", "Time control", #TC_LABELS > 0 and TC_LABELS or { "3+2" }, tcLabel(S.OnlineTc), TC_BY_LABEL)
    slider(Q, "QueueDelay", "Wait after a game", 0.5, 15, 1, "s")
    button(Q, "Queue now", function()
        queueOnline(true)
    end)

    local G = Tab:AddSection({ Title = "Staying hidden", Description = "The client reports some things about your online moves to the server. This keeps them looking like yours", Side = "Right" })
    G:AddLabel({ Text = "Moves go through the board like a finger, with a tap or two counted first. Only the built-in engine thinks (the game's engines report your position). The arrow is drawn without the board's reporting copy. Accuracy below 100% sometimes plays a quick, shallow move like a person would.", Color = "SubText" })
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
