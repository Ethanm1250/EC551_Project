# FoosPGA handoff: from ball tracking to a robot goalie

**For:** a new chat working on the FoosPGA capstone (Ethan Manfredi, BU CompE).
**From:** the EC551 vision work (Nov 21–29, 2026).
**Goal of the next phase:** keep the live display, and add a simple "PID-like" controller that
moves the goalie rod with a motor to block shots, driven by the FPGA's ball
tracking and prediction.

Read this first, then `docs/WHATS_NEW_v6.md` (what's in the hardware now) and
`sw/kria/README_workflow.md` (how it's run on the board). Paths below are
relative to `FoosPGA/` in the repo.

---

## 0. Ground rules for working with Ethan

- **Verilog style:** keep it as simple and barebones as possible.
  - Plain `always` blocks, clear state machines, good comments explaining each part.
  - No clever conventions. Ethan is brushing up on Verilog.
  - Every file in this repo's `hw/` follows that style; match it.
- **Test everything before it touches hardware:**
  - a testbench per module with checks that print PASS/FAIL
  - simulation against realistic data: the test kit runs the real RTL on video built from photos of the real table
  - one file in a deliverable zip, with a short "what's new / how to install" note
- **Hardware limits on the KV260 (K26):**
  - All Pmod ports are reserved for the motor interface.
  - Block RAM is nearly full: ~129 of 144 used. UltraRAM is mostly free: ~13 of 64.
  - Timing is unverified for v6: ask Ethan for the WNS of his last build.
- Ethan builds in Vivado on Windows: `C:/Users/ethan/Desktop/Senior_Design/Vivado/FoosPGA`.
- The Kria is Ubuntu: user `ubuntu`, files in `~/cam_track/`, everything run with `sudo python3`.

---

## 1. Where things stand (Nov 29, 2026)

On the real table it works "pretty good" (Ethan's words), with some tweaks still
to do (§9). Everything runs in the FPGA from pixels to the picture on the monitor:

```
OV9281 camera ─MIPI─► capture ─► ball_detect ─► ball_track ─► tracking_display_cdc ─► display ─► DisplayPort ─► monitor
   (210 fps,          (pixel    (background    (alpha-beta,        (Michael's           (overlay: path,
    640×400 mono)      stream)   subtraction)   prediction at        clock crossing)       target box, text)
                                    ▲                 the goalie rod)
                                    │                     │
                          vision_regs (AXI-Lite @ 0xB003_0000) ◄── Linux: vision.py / foos_hud.py
                                                          │
                                                    track_log (last 8192 frames, UltraRAM)
```

- **Detection (`ball_detect.v`):**
  - empty-table background in UltraRAM
  - "brighter than the background" pixels, inside the crop, outside 8 slanted rod masks
  - 3×3 speckle filter
  - looks in the tracker's window, or searches 32×32 boxes for the best ball-sized one, with shape checks
  - centroid at ×16 sub-pixel
- **Tracking (`ball_track.v`, Kevin's, reworked in v5):**
  - alpha-beta filter, with speed from any two sightings and fast-settling start-up gains
  - hit detection
  - side and end-wall bounces
  - coasting under rods
  - prediction of where the ball crosses the defended rod, folded off the side walls
- **Display:**
  - camera picture at 2× in the middle of 1920×1080
  - crosshair and trail
  - predicted path (magenta, see-through) and target box at the crossing
  - rod masks
  - 120×33 text grid; the side panels hold live stats written by Linux
- **Linux tools:**
  - `run_demo.sh` (one command)
  - `vision.py` (settings, learn, watch, log)
  - `foos_hud.py` (stats)
  - `replay_plot.py` (per-shot plots: real path vs prediction)

### How good the prediction is

Measured on 28 simulated scenarios built from photos of this table, with 75
shots at the goalie. See `docs/TRACKER_TEST_REPORT_v5.md`.

- The last prediction 3+ frames before the crossing is within 10 px for **91 %**
  of shots. That's about 2.7 cm across the table; see §3 for the scale.
- Early predictions (the 2nd–4th sighting after a hit, `k` = 2–4) are rough:
  16–27 % are more than 20 px off. From `k ≥ 5`, 92 % are within 8 px.
  **A goalie controller should trust predictions according to `k`.**
- In 3-bar drills, the first good prediction comes a **median of 3 frames
  (14 ms) after the shot**.
  - A hard 3-bar shot (10+ m/s) reaches the goalie in ~6 frames (28 ms), so
    the motor gets ~15 ms for those.
  - Medium shots give 60–200 ms.

  This is the main design constraint for the goalie: see §5.
- A ball pinned under a player is invisible (inside the rod mask), and fast
  streaks lose detail. Hard shots therefore depend on reacting fast and on
  where the goalie already is.

---

## 2. The signals a goalie controller connects to

`vision_tracker` (block-design cell `vision_tracker_0`) already brings these out,
on its `clk`. That's the vision/pixel clock: pl_clk1, nominally 200 MHz; confirm
in the block design. Once per camera frame, about 50 clocks after the last pixel,
`trk_valid` pulses for one clock and the outputs below hold the new values until
the next frame.

| Port | Format | Meaning |
|---|---|---|
| `trk_valid` | 1 clock pulse | new result, once per frame (~210 Hz) |
| `trk_state[1:0]` | 0 / 1 / 2 | SEARCHING (no ball) / LOCKED (seen this frame) / COASTING (riding the prediction, e.g. under a rod) |
| `trk_x[13:0]`, `trk_y[13:0]` | camera px × 16 | ball position |
| `trk_vx[15:0]`, `trk_vy[15:0]` | signed px/frame × 256 | ball velocity |
| `pred_valid` | 1 bit | a crossing prediction exists: ball coming at the rod from the playfield side, speed known (`k ≥ 2`) |
| `pred_y[13:0]` | camera px × 16 | where it will cross the defended rod (`rod_x`) |
| `pred_frames[11:0]` | frames | how many frames until it crosses (× 4.76 ms) |
| `evt_hit`, `evt_bounce` | 1 bit | this frame: the tracker decided the ball was hit / it bounced off a wall |
| `trk_frame[15:0]` | count | frame number |
| `rod_x[9:0]` | camera px | the defended rod's x (register TRK_ROD) |

Two more signals live inside `vision_tracker` and are not ports yet:

- `trk_k[3:0]`: sightings since the last hit or new track. 1 = speed unknown, up to 8.
- `trk_gap[4:0]`: frames since the last sighting.

**Export `trk_k`**: it's the confidence signal for the goalie. They're also in
register TRK_INFO 0x9C.

Settings the controller will want are in registers already:
- walls: TRK_WALL 0x28 (ball-centre y range)
- end walls: TRK_XWALL 0x30
- rod: TRK_ROD 0x24

**Where to put the controller.** Two reasonable options:

1. **Inside `vision_tracker`** as a new module `goalie_ctrl.v`:
   - same clock, direct wires from `ball_track`
   - registers added to `vision_regs.v` in the free addresses 0xC8–0xFC
   - new top-level ports only for the motor pins, plus an XDC for the Pmod pins

   Least block-design work. This is what I'd do.
2. **A separate block-design cell** on the same clock, wired to
   `vision_tracker_0`'s outputs, with its own AXI-Lite slave. Cleaner separation,
   but more block-design plumbing.

**Do not** close the control loop in Python on the ARM: Linux timing jitter is
milliseconds and the whole budget for a hard shot is ~15 ms. Linux is for
settings, calibration, logging and the stats display.

---

## 3. Geometry and scale (this table, this camera)

| | Value |
|---|---|
| Playfield (measured by Ethan) | **119.38 × 68.58 cm** (`TABLE=119.38x68.58`) |
| Ball | ~3.5 cm, ~14.5 px across, ~160 px area |
| Camera | 640×400, 8-bit mono, ~209–219 fps |
| Ball-centre limits | y = 70 (top wall) .. 312 (bottom wall); x = 106 .. 578 (end walls) |
| Scale | across the table ≈ 242 px / (68.58 − 3.5) cm ≈ **3.72 px/cm** (1 px ≈ 2.7 mm); along ≈ 472 px / (119.38 − 3.5) cm ≈ 4.07 px/cm |
| Defended rod | **right goalie, x = 555** (left goalie would be 122) |
| Rods, from the left | x ≈ 122, 183, 247, 306, 365, 427, 494, 555 at mid-height. They lean in the picture: up to 14 px over the playfield height. |
| Rod colours | black players on rods 1, 2, 4, 6; white on 3, 5, 7, 8 |
| Attackers | the opponent's 3-bar is rod 6 (x ≈ 427), 128 px ≈ 31 cm from the goalie rod. Rod 7 (2-bar, x ≈ 494) sits between them. |
| Goal mouth (simulation estimate) | y ≈ 156..226 px. **Measure it**. |

The camera's x and y scales differ (the view is foreshortened), so convert
across the table with the y scale.

---

## 4. Proposed control strategy ("PID-like", simple)

Two layers, both in the FPGA, both updated every camera frame (`trk_valid`).
The inner motor loop may run faster.

### 4a. Target selection: where should the goalie be?

Each frame, pick a target y in camera px:

1. **Shot coming** (`pred_valid`): target = `pred_y`.
   - Blend by confidence: target = shadow + w·(pred_y − shadow), with w from `k`.
     For example: k = 2 → ¼, 3 → ½, 4 → ¾, ≥ 5 → 1.
   - Optional: if `pred_frames` is very small, go straight to `pred_y` at full
     speed (bang-bang).
2. **Ball on the table, no shot** (`trk_state ≠ 0`, no prediction):
   **shadow** the ball.
   - Stand on the line from the ball to the middle of the goal, where it
     crosses the rod: target = goal_y + (ball_y − goal_y) · (goal_x − rod_x) / (goal_x − ball_x).
   - Cheap, and it covers most hard shots *before* they're shot. That
     matters because a hard 3-bar shot leaves ~15 ms to react.
3. **No ball** (`trk_state = 0` for a while): go to the middle of the goal.
4. **Limits:**
   - Clamp to the rod's travel.
   - If the goalie rod has 3 men, pick the man nearest the target and move
     the rod so that man lands on it. That cuts the travel needed to about
     ⅓, which matters a lot for speed.

### 4b. Position control: get the rod there

- Convert the target to motor units with a linear calibration:
  `motor_pos = a · y_px + b`. Find `a` and `b` by moving the rod to two known
  motor positions and reading the goalie's y off camera snapshots. Store them in
  registers.
- Then, depending on the motor (**not known yet: see §7**):
  - **Stepper + step/dir driver:** re-plan a trapezoidal move toward the
    target every frame: max speed, max acceleration, stop distance. This is a
    P controller on position with speed and acceleration limits: the
    "PID-like" part. A step-pulse generator turns velocity into step pulses.
  - **DC motor + H-bridge + encoder:** a PID (often PD is enough) on
    position, at a few kHz to tens of kHz. Velocity feed-forward from the
    target's change, integral clamped (anti-windup), PWM out.
- **Safety:**
  - home at power-up (limit switch or stall)
  - soft limits
  - enable bit (off at reset)
  - watchdog: no `trk_valid` for N frames → hold
  - max speed and acceleration registers
  - an emergency stop

### 4c. Show it on the display

The display already draws the predicted path and a target box at the crossing.
Add:

- the goalie's **commanded** and **actual** position as markers on the rod line
- stats in the side panels: blocks, misses, reaction time

Changes needed:

- **Display side:** the goalie position needs a path into `display_overlay.v`.
  It changes slowly, so the same direct-wire treatment as `rod_x` is fine for a
  marker. Or pass it through `tracking_display_cdc`.
- **Linux side:** `foos_hud.py` reads new goalie registers and adds lines to the
  panels. Its `layout()` function is where the text goes.

---

## 5. How to test it before the motor ever moves

1. **Closed-loop simulation in Python first** (fast to iterate):
   - Inputs:
     - simulated games: the test kit's per-frame CSVs. `batch.py` makes them
       in `test/real_table_sim/res/<build>/<label>/<scenario>.csv` by running the real
       RTL on 28 scenarios; `README_TESTKIT.md` has the command.
     - real games from the board: `sudo python3 vision.py log game.csv` saves
       every tracker frame of the last ~39 s
   - Feed each frame's tracker outputs into a Python model of the target
     selection plus a simple motor model (max speed, acceleration, delay).
   - Score each shot: was the goalie within (ball radius + half the foot's
     width) of the true crossing at the crossing time?
   - The simulated shots come with ground truth: `scen2/<name>/truth.json`
     and `test/real_table_sim/play.py`.
   - This gives a **block rate** to tune against, and answers "how fast does
     the motor need to be?" before buying or wiring anything.
2. **Then `goalie_ctrl.v`**, with a testbench against the Python model:
   - same inputs, same targets
   - a motor model in the testbench, PASS/FAIL checks
3. **Then hardware, in steps:**
   1. motor alone, driven to fixed targets from a register
   2. calibration
   3. shadowing a slowly rolled ball
   4. shots

---

## 6. Where things are (under `FoosPGA/`)

| Folder | What |
|---|---|
| `docs/FOOSPGA_GOALIE_HANDOFF.md` | this |
| `docs/` | `WHATS_NEW_v6.md` (current hardware, registers, install), `TRACKER_TEST_REPORT_v5.md` (tracker design + test results), `REAL_TABLE_TEST_REPORT_v4.md` (detector tuning), `REPLAY_PLAN.md` (the unfinished 30 s replay), `NOTE_FOR_KEVIN.md` (tracker changes vs Kevin's original), `images/` (what the monitor shows, a replay plot) |
| `hw/rtl/vision/tracker/` | **current v6 vision RTL**: `vision_tracker.v` (top), `vision_regs.v` (AXI registers), `ball_detect.v`, `ball_track.v`, `track_log.v` |
| `hw/rtl/display/` | **current display RTL**: `display_v2.v` (top, module `display_pipeline`), `display_overlay.v`, `hud_path.v`, `hud_text.v`, `hud_font.v`, plus `display.v`, `display_framebuffer.v` and `tracking_display_cdc.v` (Michael's, unchanged) |
| `hw/sim/` | testbenches + their results: `tb_ball_track.v` (24 tracker checks), `tb_vision_tracker.v` (whole vision block on a noisy synthetic table), `tb_track_log.v`, `tb_display_hud.v` (renders a real 1080p frame), `tb_display_masks.v` |
| `sw/scripts/` | `update_vision_v6.tcl` (adds files, refreshes the blocks, connects the v6 pins, reports WNS); `add_vision_tracker.tcl`, `add_display.tcl` (the original first-install scripts, for reference) |
| `sw/kria/` | what's on the board in `~/cam_track/`: `run_demo.sh`, `vision.py`, `foos_hud.py`, `replay_plot.py`, `dp_live.py`, `table_from_photos.json`, `README_workflow.md`; plus `start_cam.sh` / `ov9281_init.py` (working camera settings: VTS 520, exposure 495, gain 48) |
| capture | the camera capture RTL (`capture_top.v`, `axis_to_pixel.v`, `frame_to_bram.v`, …) is in `hw/rtl/vision/tracker/`; pins in `hw/constraints/kv260_camera.xdc`; `cam_track` firmware in `sw/firmware/` |
| `tools/` | `hud_sim.py` (runs the HUD code against a fake FPGA fed with a simulated game), `make_font.py` |
| `test/real_table_sim/` | **the real-table simulator**: Verilator harness for the real RTL, scenario generator from photos of the table (`gen.py`, `play.py`: game-like play with pin shots, blocks, goals), scoring, results. `README_TESTKIT.md` explains it. A Verilator build takes ~8 s; all 28 scenarios ~5 min. |

---

## 7. Questions to settle first (ask Ethan)

1. **Motor and driver:**
   - stepper (which driver: step/dir?), DC motor + H-bridge, or servo?
   - supply voltage and current
   - Which Pmod port(s) and pins? KV260 Pmod I/O is 3.3 V.
2. **Mechanism:**
   - How does the motor slide the goalie rod (belt, rack, lead screw)?
   - travel range, mm per step or count, top speed and acceleration
   - Is there a second motor to rotate the rod (kick or block)?
3. **Feedback:** an encoder? limit or home switches?
4. **Men on the goalie rod and their spacing.** Many tables have 3 on the goalie
   rod; that changes the target selection, see §4a.
5. **Goal mouth size and position**: measure it in camera px from a snapshot.
6. **Who does what** on the capstone team.
7. **Timing of the current build:** the WNS of the v6 bitstream.
8. **The capstone plan said tracking runs in Python on the ARM.** This hands the
   FPGA tracker to the capstone instead. Confirm that's the decision for the
   capstone, or whether both are compared.

---

## 8. Registers (vision_regs, AXI-Lite base 0xB003_0000)

Reset values in brackets.

| Off | Name | Fields |
|---|---|---|
| 0x00 | CTRL | [7:0] threshold (25), [8] bright mode (0), [9] show masks (1), [10] brighter-only (1), [11] auto re-learn (1), [12] rescue (0), [13] freeze log (0), [16] learn (self-clearing) |
| 0x04 / 0x08 | CROP_X / CROP_Y | [9:0] lo, [25:16] hi |
| 0x0C | BLOB | [9:0] min px (100), [25:16] max px (600) |
| 0x10 | BALL | [9:0] ball area (160) |
| 0x20 | TRK_GAIN | [7:0] alpha (128), [15:8] beta (32) |
| 0x24 | TRK_ROD | [9:0] rod_x (600), [23:16] hit threshold (12) |
| 0x28 | TRK_WALL | [9:0] top (7), [25:16] bottom (392) |
| 0x2C | TRK_WIN | [7:0] window half (24), [15:8] coast max frames (15) |
| 0x30 | TRK_XWALL | [9:0] left (0), [25:16] right (639) |
| 0x40–0x5C | MASK0–7 | [9:0] x0, [25:16] x1 (at row 0), [31] on |
| 0x60–0x7C | MASK0–7 slope | [7:0] signed px per 256 rows |
| 0x80 | DET_POS | [13:0] x×16, [29:16] y×16, [30] found, [31] background ready |
| 0x84 | DET_INFO | [11:0] px, [13:12] look, [14] learning, [15] seed, [26:16] best box, [27] partly hidden |
| 0x88 | TRK_POS | [13:0] x×16, [29:16] y×16, [31:30] state |
| 0x8C | TRK_VEL | [15:0] vx, [31:16] vy (signed px/frame × 256) |
| 0x90 | TRK_PRED | [13:0] y×16, [15] valid, [27:16] frames, [28] bounce, [29] hit |
| 0x94 | FRAME | [15:0] detector, [31:16] tracker frame counters |
| 0x98 | ID | 0x56495336 "VIS6" |
| 0x9C | TRK_INFO | [3:0] k, [8:4] frames since the last sighting |
| 0xA0–0xB8 | LOG_* | track log: read address, 4 data words (read DATA0 first: it copies the record and steps), head, count |
| 0xBC | DISP_CTRL | [0] path, [1] text, [2] path see-through (7) |
| 0xC0 / 0xC4 | HUD_ADDR / HUD_DATA | text cells (row × 120 + column; [7:0] char, [11:8] colour, [12] dark box) |
| **0xC8–0xFC** | free | room for the goalie registers |

The settings on the board are in `~/cam_track/table.json`, made by `vision.py save`.

---

## 9. Known issues and tweaks (from the first real-table runs, Nov 29)

- **Empty-table noise:** the changed-pixel count jumped between 0 and 100–1,500
  px every few frames. Probably LED-strip flicker beating with the frame rate,
  or people near the table. Check LEDs on vs off; `vision.py set thresh=35`
  helps if it's flicker.
- **The ball is dimmer than in the photos:** often 103–118 px against a
  minimum of 100. Try `vision.py set min=70`.
- **Blobs of 400–575 px around the ball:** something next to it is counted
  with it (a hand, or a white foot sticking out of a mask). It can make the
  tracker jump between two objects.
- **Rod masks were slightly off;** refit with `vision.py rods --apply`, then
  `learn` and `save table.json`.
- **Fixed today:**
  - Ctrl+C in `run_demo.sh` didn't stop it: the stats are now started detached
    and stopped with SIGTERM.
  - The display didn't come on from `run_demo.sh` once; it was working again
    by the end of the session.
- **Not done yet:**
  - the 30 s replay (`docs/REPLAY_PLAN.md`; needs `vision.py grabtest` run on
    the board)
  - `vision.py log` + `replay_plot.py` from real games

**Best way to get real data:** after a minute of play, run

```bash
sudo python3 vision.py log game.csv
sudo python3 vision.py snap table.pgm
```

Then `python3 replay_plot.py game.csv --bg table.pgm --table 119.38x68.58`
gives per-shot plots, and those logs are exactly what the goalie simulation in
§5 needs.
