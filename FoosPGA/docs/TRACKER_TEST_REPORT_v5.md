# Ball tracker v5: Kevin's ball_track reworked and tested (Nov 28)

## What was tested

Same method as the detection work (`REAL_TABLE_TEST_REPORT_v4.md`): video built
from the photos of your table, with the **real Verilog** run cycle-accurately
(Verilator) through AXI, like `vision.py` drives it.

The tracker needed harder tests than the detector, so I added **game-like
play** (`test_kit/play.py`). In the old scenarios a ball got hit at random
spots. Here the ball is hit **by the players, at the rods**, which means under
the rod masks, the way it happens on the real table:
- **Shooting drills.** The ball is **pinned** in front of the 3-bar (half under
  the mask), sometimes pulled sideways, then **shot at the right goal** at
  5–22 px/frame. That's up to 12 m/s, sometimes banked off a side wall.
- **Blocks.** The 2-bar and the goalie block some shots.
- **Goals.** The ball disappears and is re-served at mid-field.
- **Rallies.** Passes, shots, pins and blocks from every rod.
- **Clutter.** All 8 rods slide the whole time, and players kick (feet out past
  the masks).

That's 8 new scenarios (400 frames each) on top of the 20 old ones, with **75
shots at the goalie** in total.

### New goalie metrics

None of these care whether the tracker happens to be right at that moment:
- **Good shot prediction:** the last prediction made 3 or more frames before
  the ball crosses the goalie rod is within 10 px.
- **Prediction within 8 px:** % of frames 2–40 before a crossing whose
  prediction is within 8 px. Also tracked: how many are more than 20 px off.

## What was wrong with the old tracker

From the per-frame logs, nearly every loss came from one of these:

1. **Speed needed two sightings IN A ROW.** A fast ball hides under a rod
   every 2–3 frames, so it was never seen twice in a row. The tracker kept
   speed 0, never predicted, and lost it.
   (Log: a 24 px/frame ball seen at frames 4, 7, 14, 26 and never tracked.)
2. **After a hit it could keep the OLD speed.** If the frame before the hit
   was missed, it coasted the wrong way, for 10+ frames in the logs.
3. **No end-wall bounces.** It coasted through the end walls, which is right
   where the goalie is.
4. **One blob per window.** The detector adds every changed pixel in the
   window into one blob. With a kicking foot in the window as well, the blob
   fails its checks and the ball is "not found" while it's in plain view.
   This hurt most right after a hit, when the window is big.
5. **A ball half under a mask is measured off-centre** (up to ~7 px for a fast,
   blurred ball). Used for a speed, that gave half the real speed.
6. **The detector's "rescue"** (v4: jump to the best ball-like thing anywhere
   after 2 misses) was the main cause of locking onto kicking feet and moved
   wires.
7. It also "predicted" shots for a ball **behind** the goalie coming back.

The tracker testbench below shows 1–3 directly: on Kevin's version those
checks fail.

## What changed

### ball_track.v (Kevin's file, rewritten in the same style)

| | Change |
|---|---|
| a | Speed from **any two sightings**: the correction is divided by the frames since the last sighting (a 16-entry 256/gap table) |
| b | **Fast start-up gains**: the first sightings of a track use alpha = beta = 1, then 5/6, 1/2, ... down to the alpha/beta registers. This is an "expanding memory" filter: each early estimate is the best straight line through the sightings so far |
| c | **Hit → start over**: position = sighting, speed thrown away, speed from the next sighting |
| d | **End walls** (new register TRK_XWALL 0x30), mirrored like the side walls |
| e | Window **+24 px while the speed is unknown**; growth capped at +40 px |
| f | **Half-hidden sightings** (detector flag, or fewer than 3/4 of the ball's pixels) give half the speed correction |
| g | A second sighting that would mean more than 40 px/frame starts a new track |
| h | Predict only for a ball **in front of** the rod, coming at it. Works for the left goalie too: the side comes from the end walls |
| i | Status: **k** (sightings in this track: 1 = speed unknown, up to 8) and frames since the last sighting, in the new register TRK_INFO 0x9C |
| j | Gain path split over 3 states (timing). One frame still takes under 50 clocks of the 500 allowed |

Kevin's prediction (divider, folding off the side walls), window and I3/I4
interface are kept as they were.

### ball_detect.v

- **Best box in the window.** If the window blob fails its checks, measure the
  32×32 box inside the window that looks most like the ball. The tiles now
  also keep x/y sums for its centre. This only applies to the tracker's
  window, not to a new candidate, so a lone kicking foot can't start a track.
- **Box shape checks.** Each box gets the same fill and long/short checks as a
  blob (each tile keeps the box around its pixels). Search candidates can't be
  lines or edges any more.
- **Partly-hidden flag** (`meas_partial`, DET_INFO bit 27): 4 or more of the
  ball's pixels touch a rod mask.
- **Rescue switch** (CTRL bit 12), **off** by default.
- Box adder **pipelined to 3 clocks** for the 200 MHz timing.

### Tried and dropped

| Tried | Result |
|---|---|
| Slowing the coast down when unseen (for pinned balls) | Worse: 99 → 71 % on medium shots (they hide ~5 frames under a mask) |
| Half-hidden sightings can't start a speed | Worse: very hard shots 82 → 41 % (fast streaks nearly always touch a mask) |
| Predict only from the 3rd sighting | Good-prediction shots 84 → 80 % (fewer early bad ones, 7.4 → 5.5 %): left as parameter `PRED_MIN_K` = 2 |
| Window ±16 / ±32, hit 8 / 18 | Within noise; ±32 adds bad predictions. Kept ±24 / 12 |
| Rescue on (final v5) | Tracked 84 → 81 %, good-prediction shots 91 → 88 %, false locks 30 → 45; bad predictions 5.7 → 3.0 %. Kept off, as a switch |

## Results: v4 vs v5 (same settings, all 28 scenarios)

| Scenario | Tracked v4 | Tracked **v5** | Shots | Good shot predictions v4 | **v5** |
|---|---|---|---|---|---|
| Slow roll | 93 % | **100 %** |  |  |  |
| Medium shot, LED off / on | 96 / 91 % | **99 / 99 %** | 2 / 2 | 100 % | **100 %** |
| Hard shot (7 m/s), LED off / on | 86 / 80 % | **98 / 97 %** | 3 / 3 | 100 % | **100 %** |
| Very hard shot (12 m/s) | 29 % | **79 %** | 4 | 0 % | **100 %** |
| Very hard shot, short exposure | 42 % | **97 %** | 4 | 0 % | **100 %** |
| Along the wall, LED off / on | 94 / 93 % | **97 / 95 %** |  |  |  |
| Washed-out picture | 79 % | **88 %** | 2 | 100 % | **100 %** |
| Ball slows and stops | 100 % | **99 %** |  |  |  |
| Players kicking, LED off / on | 76 / 81 % | **99 / 99 %** | 2 / 2 | 100 % | **100 %** |
| Wires moving / camera wobble | 96 / 96 % | **99 / 99 %** |  |  |  |
| Lights switched on after learning | 63 % | 60 % | 2 | 100 % | 100 % |
| Noisy picture, ball dropped in | 95 % | **98 %** |  |  |  |
| Old full game (random hits), LED off / on | 64 / 67 % | **84 / 84 %** | 3 / 3 | 100 % | **100 %** |
| Shooting drill A, LED off / on | 48 / 56 % | **57 / 66 %** | 8 / 5 | 50 / 80 % | **75 / 100 %** |
| Shooting drill B, LED off / on | 44 / 50 % | 47 / 49 % | 6 / 6 | 100 / 50 % | 100 / 50 % |
| Slow-shot drill, LED off / on | 47 / 43 % | 46 / **51 %** | 2 / 3 | 50 / 100 % | **100** / 100 % |
| Rally (hits at the rods), LED off / on | 68 / 70 % | **81 / 80 %** |  |  |  |
| **All 28 scenarios** | **73 %** | **84 %** | **75** | **75 %** | **91 %** |

- **Predictions within 8 px:** 64 → **77 %** of the frames before a crossing.
- **Frames locked on the wrong thing:** 60 → **30** per scenario.
- **Predictions more than 20 px off:** 2.8 → 5.7 % of those frames. This is the
  price of predicting much earlier. Predictions from a track's 2nd–4th
  sighting are more than 20 px off 16–27 % of the time; from the 5th on, 92 %
  are within 8 px. The goalie code can read **k** (TRK_INFO) and move less
  on early predictions.
- **The drills** stay at about 50–65 % tracked, because a pinned ball (20–33 %
  of drill frames) is under a player and invisible. Leaving those frames out,
  the drills track 63–77 %.
- **"Lights switched"** is the detector re-learning (unchanged).

### Testbenches

- **`tb_ball_track.v`** (new): 24 directed checks on the tracker alone. All
  pass on v5, and the longest frame takes 47 clocks. On Kevin's version
  (`tb_ball_track_on_v4.txt`) the gap speed, the hit and the end-wall checks
  fail, plus the checks for features that are new in v5.
- **`tb_vision_tracker.v`** (the noisy synthetic table): passes. The ball is
  found 1 frame after it appears, 37 accurate-position checks (v4: 35), locked
  41 of 50 frames (v4: 39), crossing predicted within 0.2 px.
- On the way, this testbench caught a v5 regression: a kicking foot started a
  track when there was no ball. That's why the box fallback is
  tracker-window-only.

## What to check first on the real table

1. Build with `sw/scripts/update_vision_v5.tcl`. **It reports WNS: it must be
   ≥ 0.** The new logic is pipelined, but I can't run Vivado here.
2. `vision.py status`: no ID note means VIS5. Load `table_from_photos.json`.
   It now has the **end walls** `xwalls=106:578`. Check them on a snapshot:
   the column the ball's centre reaches when it touches each end wall.
3. `vision.py watch` and roll the ball:
   - **k** should count up to `k8`
   - `HIT` appears when you hit it, `bnc` when it bounces off a wall
   - a `*` after the pixel count means the ball is touching a mask
4. Shots at the goalie: the predicted `rod y` should settle within 1–2
   frames of the ball leaving the 3-bar.
5. If the tracker often stays lost after a hit or bounce, try `set rescue=1`
   and compare.

## Limits / ideas for later

- **A pinned ball is invisible** (under the player, inside the mask). The
  tracker picks the shot up when the ball comes out. In the drills, the
  first good prediction (within 10 px) comes a median of **3 frames** after
  the shot (v4: 3.5), and **27 of 30** drill shots get one (v4: 24). A hard
  3-bar shot reaches the goalie in ~6 frames, so the goalie motor has about
  3 frames (15 ms) for those. Medium shots leave much more.
- **Kicking white feet** can still win when the real ball is hidden. Shape
  and size checks can't tell a 10×10 foot from a partly hidden ball. A real
  fix would use time: a foot sticks out from a rod and goes back, a ball
  travels.
- **A white player held horizontal** (rod rotated to let the ball pass) is a
  persistent ball-coloured blob that wasn't in the background. Not in the
  tests; watch for it. Re-learning with the rods in that position, or
  `brightonly` plus the masks, mostly covers it.
- **Kevin's Python model** (`model/track_int.py`) is no longer bit-exact with
  `ball_track.v`. See `NOTE_FOR_KEVIN.md`.
