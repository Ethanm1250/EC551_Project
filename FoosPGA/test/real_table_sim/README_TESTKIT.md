# Real-table test kit

Runs the vision tracker Verilog (cycle-accurate, Verilator) on video built from
photos of the real table, and scores it. About 25 frames/s per scenario; all 28
scenarios take ~5 min on 2 cores, the 13-scenario quick set (`core.sh`) ~4 min.

## Needs

Linux or WSL with: `python3`, `numpy`, `opencv-python`, `verilator` (≥ 5).

```bash
pip install numpy opencv-python
sudo apt install verilator
```

## Files

| File | What it does |
|---|---|
| `photos/` + `rectify.py` | The 4 live-view photos and how they were turned into 640×400 camera frames (`rect_*.png`) |
| `bg_*.png` | Empty-table backgrounds (ball painted out): `p1_off` LED off, `p4_on` LED on |
| `rodfits.npy`, `occluders.npy` | Rod lines (x = a·y + c) and what sits above the ball (rods, players, wires) |
| `gen.py` | Builds a scenario: moving ball (size, shading, blur, shadow measured), occlusion, noise, events |
| `play.py` | Game-like ball motion (v5): players hit the ball AT THE RODS (under the masks), pin-and-shoot from the 3-bar, goalie/defence blocks, goals and re-serves |
| `run.py` | The scenario list (`SCEN`), runs the RTL, scores it |
| `batch.py` | Runs scenarios 2 at a time with a given set of settings |
| `vsim/harness.cpp`, `vsim/build.sh` | The Verilator test bench: pixels in, AXI writes like `vision.py`, register reads every frame |
| `core.sh`, `summ.py`, `mktable.py` | Quick 13-scenario comparison + one-line summary; v4-vs-v5 table |
| `results/*.txt`, `results/*.json` | Results from Nov 28 (`v3_user`, `full_v4` = v4, `full_v5` = v5) |

## Use

```bash
# 1. build the simulator for an RTL folder (needs vision_tracker.v, vision_regs.v,
#    ball_detect.v, ball_track.v)
cd vsim && ./build.sh ../path/to/rtl obj_mine && cd ..

# 2. run every scenario with some settings (JSON; anything left out = default)
#    (these are the v5 defaults: ctrl_extra 3072 = brighter-only + auto re-learn,
#     add 4096 for rescue)
python3 batch.py vsim/obj_mine mytest '{"area":160,"min":100,"max":600,"coast":15,"hit":12,"ctrl_extra":3072,"win":24,"slanted":11,"xwalls":[106,578]}'

# quick comparison set + summary line
./core.sh vsim/obj_mine mytest

# just some scenarios:
python3 batch.py vsim/obj_mine mytest '{...}' medium_off game2_on fast_off
```

Settings keys:
- `thresh`, `area`, `min`, `max`, `alpha`, `beta`, `hit`, `win`, `coast`, `rod`, `walls`, `xwalls`, `crop`
- `slanted: 11` = slanted masks ±11 px (`pad_black: 4` for thinner masks on the black-player rods)
- `masks: 13` = old vertical strips; `masks: -1` = no masks
- `ctrl_extra: 3072` turns on CTRL bits 10 + 11 (brighter-only, auto re-learn)

Each line of output:
`track %` (tracker within 6 px), `acq` (frames to lock), `det %`,
`err` (median/95 % position error, px), `lock %`, `falseDet`, `falseLock`,
`pred` (median/90 % error at the goalie rod).

The game scenarios (`drill_*`, `slowshot_*`, `rally_*`) print goalie metrics instead:
- `shots`: crossings of the goalie rod that no player touches first
- `save-able`: % of shots whose last prediction made 3+ frames before the crossing
  was within 10 px
- `predGood` / `predBad`: % of frames (2..40 before a crossing) with a prediction
  within 8 px / more than 20 px off
- `falsePred`: % of predictions made while the ball is gone or going away. Most
  of these are a ball heading at the goal that a player touches later, which
  no tracker can know.

None of these are filtered by whether the tracker is right.

Per-frame logs are in `res/<build>/<label>/<scenario>.csv`. They have the
detector's look/found/n/partial and the tracker's state, position, velocity, k
(sightings) and gap, plus the hit/bounce flags. Compare them with the truth in
`scen2/<scenario>/truth.json`, which also lists the frames where a player
touched the ball (`hits`).

## Adding a scenario

Add an entry to `SCEN` in `run.py`:
- `bg`: `off`, `on` or `off_lo`
- `start`, `vel` (px/frame)
- `hits` (velocity changes at frames), `decel`, `exposure` (fraction of a frame), `noise`
- `events` (`kicks`, `slides`, `wire_moves`), `shakes`, `switch_bg`
- or `play: {...}` for game-like motion (see `play.py` for the knobs, and the
  `DRILL` settings in `run.py`)

The first run builds the frames into `scen2/<name>/` (about 300 MB for 300 frames).
