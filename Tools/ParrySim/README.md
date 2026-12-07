# ParrySim

Offline simulator for `Games/BladeBallRewrite.lua`'s auto parry. It runs the script's real core
(everything up to the `BBStop == 1` line) in LuaJIT against fake Roblox services, a simulated
Blade Ball server and a lossy network, so timing changes can be measured before testing in game.

```
apt-get install -y luajit          # once
luajit Tools/ParrySim/run.lua <suite> <script.lua> [variant] [trials] [seed]
python3 Tools/ParrySim/compare.py a.csv b.csv ...   # same seeds, per-trial comparison
```

Suites
- `pass`: one ball sent at you by a bot (random speed 40-1300, distance 12-120, curve type).
- `rally`: 1v1 against a perfect bot that curves randomly; speed grows every hit.
- `ffa`: you and 5 bots for 45s, random targets; deaths per minute.
- `session`: a long 1v1 at random speeds, so the in-game timing correction has time to learn.
- `ability`: a bot holds the ball with a Singularity / Slashes of Fury style hold (orbit, hold
  attribute, sometimes already targeting you), then launches it at you 2-5x faster.
- `dots`: a 1v1 at 8-20 studs where the bot hits straight back (a dot) 75% of the time.
- `match`: 90s matches with respawns (2s after a death) against `SIM_BOTS` bots (default 1; 3 = a
  crowd where bots also hit each other), random curves, speed climbing 4-8% a hit with resets. Reports
  every pass sent at you, split into "reachable" (the flight is longer than your round trip, so a
  reaction can catch it) and "unreachable" (only a pre-parry can). `SIM_MATCH_SECS` match length,
  `SIM_MATCH_MOVE=1` bots walk around, `SIM_PLOG=path` one CSV row per pass (flight, result, which rule
  fired, the predicted arrival bounds against the true one), `SIM_GFIT=1` the true steering law next to
  the one the script learned, `SIM_TRUELAW=1` hands the script the true law (a ceiling for learning).
- `smoke`: three quick pass trials with the flight log.

Every suite also reports double parries (a second parry reaching the server within 0.8s of the
first with no landed parry in between).

Variants: `ap` (auto parry, Remote), `apkey` (auto parry, Keypress), `tb` / `tbkey` (triggerbot).

`luajit Tools/ParrySim/capture_test.lua <script.lua> [trials]` runs the script's real capture hook
against a fake PRY sender (clock read, token, FireServer by namecall or plain call, sometimes across a
10ms clock tick) and counts captures whose key comes out wrong ("animation, no parry").

Every trial randomises ping (20-500ms, by trial index), jitter, lag spikes, frame rate (60/144/240),
the render smoothing delay, the server's homing law (proportional / constant rate / tightening, with
or without speed scaling), the deflect range, whether Roblox signals are deferred, and whether you
are strafing.

Environment switches
- `SIM_CSV=path` per-trial CSV (for compare.py), `SIM_SHOTS=path` every landed parry's speed and
  how long the parry was up before the ball landed, `SIM_VERBOSE=1` one line per trial,
  `SIM_ONLY=n` run only trial n, `SIM_LOG=1` the script's flight log, `SIM_DBG=1` debug events and
  holds, `SIM_EVAL=1` every auto parry evaluation, `SIM_WLOG=1` server events.
- `SIM_S=key=value,...` override settings (`hp_preparry=false`, `dot_protect=false`, `preparry=true`, ...).
- `SIM_PRY=1` uses the script's "Game function" parry source against a mocked game PRY / ParryFuncTiming /
  UseBall2 (a call to PRY is a parry reaching the server). Without it the sim uses the "Hook (forge)" source with
  an injected capture.
  `SIM_PRY=2` also removes PRY and offers only a fake key-press handler behind an InputBegan connection, to
  exercise the script's handler discovery.
  `SIM_PRY=3` the same, but the handler is only behind a GuiButton tagged `BlockButton` (its Activated connection).
- `SIM_KILL=8` the distance at which the ball kills (default 3.5). Real recordings show slow balls killing at
  about 8-9 studs.
- `SIM_PINGBIAS=0.5` Data Ping reports half the real round trip; `SIM_BUF=0.22` a long render
  smoothing delay; `SIM_NOCAL=1` turns off the residual timing correction.

The server model is a guess (the real ball physics run on Blade Ball's server and are not in the
client dumps), so the numbers compare versions under the same assumptions; they are not a promise
of in-game hit rates. `compare.py` scores the "reachable" passes separately: a pass shorter than
your round trip can only be hit by pre-parrying.
