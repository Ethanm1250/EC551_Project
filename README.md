# FoosPGA: foosball ball tracking on an FPGA (EC551)

**Project video:** https://drive.google.com/file/d/1pFYCej0svVvoeK8zW54kZ0z9_K7nXLg-/view?usp=sharing

**Group members:** Ethan Manfredi, Kevin Zhang, Conor Ruane, Michael Salak

**Description:** A camera above a foosball table streams 640×400 frames at ~210 fps into an
AMD Kria KV260. The FPGA finds the ball, tracks it, predicts where it will
cross the goalie rod, and draws everything live on a monitor: the ball, its
trail, the predicted path, the goalie target and live stats.

![what the monitor shows](FoosPGA/docs/images/preview_display.png)

```
OV9281 ─MIPI─► capture ─► ball_detect ─► ball_track ─► tracking_display_cdc ─► display ─► DisplayPort
                              ▲              │                                    ▲
                    vision_regs (AXI-Lite) ◄─┴─ track_log            text written by Linux (vision.py hud)
```

| Block | Who | Where |
|---|---|---|
| Camera link, capture | Ethan | `FoosPGA/hw/rtl/vision/tracker/capture_top.v`, `axis_to_pixel.v`, `frame_to_bram.v` |
| Ball detection | Conor | `FoosPGA/hw/rtl/vision/tracker/ball_detect.v` |
| Tracking and prediction | Kevin | `FoosPGA/hw/rtl/vision/tracker/ball_track.v` |
| Display, integration | Michael | `FoosPGA/hw/rtl/display/` |

## Status (Dec 2026): final submission, vision v6 working on the real table

- **Detection:**
  - background subtraction against a learned empty table
  - slanted rod masks
  - speckle filter
  - window and search looks with shape checks
- **Tracking:** an alpha-beta filter that gets the speed from any two
  sightings, handles hits, wall and end-wall bounces, and predicts the
  crossing at the goalie rod.
- **Display:** camera picture with crosshair, trail, predicted path, target
  box, rod masks and a text layer for stats.
- **Linux tools on the Kria:**
  - settings, learning, watching
  - on-screen stats: speed, max speed, shots, saves/goals, prediction accuracy
  - saving the last ~39 s of tracking
  - recording games with camera video, per-shot plots and replay videos

## Results

| Measure | Result |
|---|---|
| Tracker update rate (on the board) | 210.9 fps |
| Prediction error 24 ms before the goalie rod, real 11 mph shots | 0.4 cm and 0.04 cm |
| First prediction before the ball reaches the rod | about 50 ms |
| Good shot predictions, 28 simulated scenarios | 91 % |
| FPGA use | 15 % LUTs, 8 % FFs, 89 % block RAM, 20 % UltraRAM, 1.4 % DSPs |

Details and plots: `FoosPGA/docs/results/REAL_TABLE_RESULTS.md` (real table),
`FoosPGA/docs/TRACKER_TEST_REPORT_v5.md` (simulation),
`FoosPGA/docs/WHATS_NEW_v6.md` (v6 hardware and registers).

## Deliverables

| File | What |
|---|---|
| `deliverables/FoosBall_Tracking_EC551_Final_Project.pptx` | Final presentation |
| `deliverables/Demo_Video_Script.pdf` | Script and shot list for the demo video |
| `FoosPGA/docs/figures/` | Figures 1–7 (Mermaid sources + PNGs) |
| `FoosPGA/docs/reports/` | Vivado utilization report of the placed design |

## Repo map

```
FoosPGA/                      the Vivado project (FoosPGA.xpr) and its sources
├── hw/
│   ├── rtl/vision/tracker/   capture + vision tracker (v6): vision_tracker.v (top),
│   │                         vision_regs.v, ball_detect.v, ball_track.v, track_log.v
│   ├── rtl/display/          display pipeline: display_v2.v (top), overlay, path, text, font
│   ├── sim/vision/           testbenches (+ results/): tracker, whole vision block, log, capture
│   ├── sim/display/          testbenches (+ results/): HUD frame render, rod masks
│   └── constraints/          kv260_camera.xdc
├── sw/
│   ├── scripts/              Vivado Tcl: update_vision_v6.tcl, first-install scripts
│   ├── kria/                 everything that runs on the board (~/cam_track): run_demo.sh,
│   │                         vision.py, foos_hud.py, replay_plot.py, dp_live.py, ...
│   ├── firmware/             cam_track device tree + shell.json (xmutil loadapp)
│   └── legacy_python/        the first all-Python (USB camera) tracker
├── test/real_table_sim/      runs the real RTL on video built from photos of the table
├── test/real_game/           tracker logs recorded on the real table (for replay_plot.py)
├── tools/                    hud_sim.py, make_font.py
├── docs/                     reports, install notes, goalie handoff, images
│   ├── results/              real-table results with plots
│   ├── figures/              presentation figures (Mermaid)
│   └── reports/              Vivado utilization report
└── archive/                  superseded v1 detector/predictor
cam_track/                    the original camera-only project (Nov 4), kept for reference
deliverables/                 final presentation, demo video script
```

## Quick start

**On the Kria** (files from `FoosPGA/sw/kria/` in `~/cam_track/`, the
bitstream in `/lib/firmware/xilinx/cam_track/`):

```bash
cd ~/cam_track
TABLE=119.38x68.58 ./run_demo.sh      # load, camera, settings, learn, stats, live view
sudo python3 vision.py watch          # (second terminal) the tracker, line by line
```

Full guide: `FoosPGA/sw/kria/README_workflow.md`.

**In Vivado:** open `FoosPGA/FoosPGA.xpr`. To bring an older block design up to
v6, run `source FoosPGA/sw/scripts/update_vision_v6.tcl` in the Tcl console. Then
generate the bitstream, check the WNS is ≥ 0, and make `cam_track.bit.bin`
with bootgen (README_workflow, section 8).

**Simulation:** each testbench's header has its `iverilog` command. The
real-table simulator is in `FoosPGA/test/real_table_sim/README_TESTKIT.md`.

## Other branches

- **`tracking-and-prediction`** (Kevin, Nov 8): the original `ball_track.v`
  with its Python models and vectors.
  - v5/v6 reworked `ball_track.v`.
  - The Python model (`track_int.py`) is no longer bit-exact with it.
  - `FoosPGA/docs/NOTE_FOR_KEVIN.md` lists the changes.
- **`tap`**: same commit as `tracking-and-prediction`.
- **`display`** (Michael, Nov 22): the original display project. Its
  `display.v`, `display_overlay.v`, `display_v2.v` and
  `tracking_display_cdc.v` are the starting point of `FoosPGA/hw/rtl/display/`.

## Next

- **Tracker fixes found on the real table:** a goal-mouth gap in the end walls
  (the coasting track bounces back out of the goal), and bounce loss in the
  prediction (`FoosPGA/docs/results/REAL_TABLE_RESULTS.md`).
- **The FoosPGA capstone's robot goalie**, driven by this tracking:
  `FoosPGA/docs/FOOSPGA_GOALIE_HANDOFF.md`.
