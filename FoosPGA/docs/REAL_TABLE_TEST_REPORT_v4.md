# Ball tracker vs. the real table: test report (Nov 28)

## What was tested

There's no table or camera here, so I built test video **from your 4 photos of
the live view** and ran the actual Verilog on it, cycle-accurate (Verilator):

1. **Each photo turned into a camera frame (640×400).**
   - Photo 2 was rectified from its corners. Photos 1, 3 and 4 were aligned to it
     by matching features on the table.
   - The blue rod line (known to be x = 600) landed within 0.6 px in every photo,
     and the ball's center agreed within 0.3 px across all four. So the
     geometry is right.
2. **Ball painted out → empty-table background**, for LED off and LED on.
3. **Measured from the frames:**
   - ball size
   - ball contrast
   - rod positions and their lean
   - which rods have white or black players
   - what sits above the ball (rods, players, wires)
4. **Test video: a ball moving over the real table.** The ball is:
   - 14.5 px, shaded, with its faint shadow
   - motion-blurred over the 4.5 ms exposure
   - hidden under rods, players and wires
   - overlaid with camera noise and light flicker

   The 20 scenarios:
   - slow, medium, hard (7 m/s) and very hard (12 m/s) shots
   - along the walls, ball stopping
   - kicking players, every rod sliding (full game), wires moving
   - camera wobble, lights switched after learning
   - washed-out contrast, extra noise
5. **Scoring.** **Tracked** = the tracker is within 6 px of the ball (locked or
   coasting), out of every frame with the ball on the table, including frames
   where it's hidden under a rod. **Prediction** = error of the predicted crossing
   at the goalie rod (median / 90th percentile).

The test video can't capture everything: real sensor noise, real player shapes
in motion, the LED flicker frequency, ball spin. Treat the numbers as *relative*
(old vs new, setting A vs B), not as promises.

## What the photos show about the setup

| Finding | Effect | What I did |
|---|---|---|
| **Ball = 14.5 px across, area ~160 px** | The default `area` was 64 (your USB-camera setup) | New default `area 160`, `min 100`, `max 600` |
| **Rods lean up to 14 px** across the playfield, the table is slightly rotated in the picture | Straight up-and-down masks must be very wide to cover a leaning rod | **Slanted masks** (each has a lean) |
| **Vertical masks hid ~60 % of the playfield** | The ball vanished behind a mask every few frames: the main reason it couldn't lock | Slanted ±11 px masks hide ~36 % |
| **White players are ball-sized and ball-coloured**, and rods slide all the time in a game | Without masks, sliding white players look like balls | Masks on all 8 rods (needed) |
| LED strip makes the rails glow (~220–230 of 255) | Less contrast near the walls, still enough (93 % tracked along the wall) | none needed |
| **4.5 ms exposure**: a hard shot is a 30–40 px streak | Fast balls are faint and long | Blob checks allow 3:1 streaks; **try a shorter exposure** (below) |
| The camera sees well beyond the table (floor, mount, remote) | Must be cropped | Crop/walls measured: `table_from_photos.json` |
| Thick cables lie across the bottom-right of the playfield | The ball is hidden under them there | If you can, route them off the playfield |

## Results: the current design vs v4

| Scenario | **Now** (v3, defaults, vertical masks) | **v4** |
|---|---|---|
| Slow roll | 62 % | **93 %** |
| Medium shot, LED off / on | 56 % / 48 % | **96 % / 91 %** |
| Hard shot (7 m/s), LED off / on | 17 % / 22 % | **86 % / 81 %** |
| Very hard shot (12 m/s) | 3 % | 29 % (**42 %** with short exposure) |
| Along the wall, LED off / on | 56 % / 56 % | **94 % / 93 %** |
| Ball slows and stops | 83 % | **99.6 %** |
| Players kicking, LED off / on | 55 % / 34 % | **76 % / 81 %** |
| Wires moving / camera wobble | 53 % / 57 % | **96 % / 96 %** |
| Lights switched on after learning | 19 % | **63 %** (re-learns by itself) |
| Washed-out picture (low contrast) | 69 % | 79 % (83 % with `min=70`) |
| Noisy picture, ball dropped in | 53 % | **95 %** |
| **Full game**: all 8 rods sliding, kicks, hits, LED off / on | 12 % / 14 % | **64 % / 67 %** |

Prediction at the goalie rod (median / 90 %):
- medium: 23 / 65 px now → **1.9 / 5.1 px**
- hard shot: 6 / 10 px now → **1.2 / 4.6 px**
- full game: 41 / 58 px now → **0.9 / 7.3 px**

Position error when the ball is fully visible: ~0.5 px.

## What changed in the Verilog (v4)

All in `ball_detect.v`, plus the display and register file. Kevin's
`ball_track.v` is unchanged. Each change fixes something a test showed:

1. **Rescue while coasting.** After 2 frames with no ball in the tracker's
   window, check the best search candidate instead. *Problem:* after a bounce off
   the end wall the tracker coasted the wrong way for 40 frames while the ball
   was in plain view.
2. **Wider look after a new sighting.** The frame after the ball is found
   somewhere new, look 32 px wider (the tracker doesn't know the speed yet).
   *Problem:* a fast ball was never seen twice in a row, so the tracker never got
   its speed. Hard shots: 70 % → 86 %.
3. **Slanted rod masks** (8 new slope registers; the display draws them leaning).
4. **Brighter-only** (CTRL bit 10, on): only pixels that got brighter count, as
   the ball is white. This ignores shadows, dark wires and black players moving in.
5. **Auto re-learn** (CTRL bit 11, on): if ≥ 20,000 pixels change for 6 frames in
   a row (lights switched on or off), learn the background again. It counts both
   directions so lights going *off* triggers it too.
6. **Blob checks:** up to 3:1 long (fast balls are streaks).
7. **New defaults** (all tested):
   - `area 160`, `min 100` (a half-hidden ball at a mask edge is rejected, because
     it spoiled the speed estimate), `max 600`
   - `hit 12` (was 6: one noisy measurement made the tracker throw its speed away)
   - `coast 15` (was 40)
   - register ID is now `VIS4`

Tried and **dropped** (didn't help in the tests):
- a smaller tracker window
- smoother filter gains
- thin masks on the black-player rods
- ignoring pixels whose background is very dark

## What to do first on the real table

1. Install v4. `vision.py status` should say nothing about the ID (it checks for `VIS4`).
2. Camera brightness: snapshot mean 80–130 (README section 7). **Try
   `--exposure 165 --gain 144`** as well as the current 495/48, and keep the
   one that tracks hard shots better.
3. `vision.py load table_from_photos.json`. On the monitor:
   - each dashed cyan pair should sit over a rod
   - the blue line should sit on your goalie rod (`rod=555` right, `122` left)

   If the camera moved: `vision.py rods --apply` and slide every rod.
4. `vision.py learn` with the table empty, then `vision.py watch`. An empty table
   should show `no ball` with a changed-pixel count near 0.
5. Roll the ball slowly. You want `window ... LOCKED`, with **px count about
   150–250** when the ball is in the open.
   - If it's mostly under 100: the real ball is dimmer than in the photos, so
     `set min=70`.
   - If the empty table shows hundreds of changed px: `set thresh=35`.
6. `vision.py save table.json`.

## Known limits / ideas for later

- **Very hard shots (≥10 m/s) with masks.** Kevin's tracker needs the ball in
  *two consecutive* frames to measure its speed. With 36 % of the width masked,
  that's hard at 25 px/frame. Fix (Kevin's file): on the second sighting, divide
  the distance by the number of frames since the first one.
- **One blob per window.** A ball touching a kicking foot fails the blob checks,
  and the tracker coasts for that frame. Splitting changed pixels into separate
  blobs (connected components) is the real fix, but not a simple one.
- The rods tool **refines** masks near where they are. On a fresh table without
  masks its guess is less reliable, so check it by eye.

## Re-running the tests

See `test_kit/README_TESTKIT.md`. One command reruns all 20 scenarios on any RTL
version, in about 2.5 minutes.
