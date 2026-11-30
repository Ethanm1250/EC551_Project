# Vision v6: predicted path, on-screen stats, track log (groundwork for replay)

![preview](images/preview_display.png)

`images/preview_display.png` is what the monitor will show. It's not a mock-up: the
display Verilog drew it in simulation, from a camera frame of a simulated
game on your table (LED on), with the tracker's values and the HUD text
from the same moment.

## What's new

**On the picture** (display Verilog):
- **Predicted path:** a magenta line from the ball to the goalie rod,
  bouncing off the side walls, mixed 50/50 with the picture so the ball shows
  through. (`hud_path.v`: each display frame, a small state machine works
  out which rows the path covers in each column, during vertical blanking.)
- **Goalie target:** a box around the predicted crossing at the rod.
- **Text:** a 120 × 33 grid of characters over the whole screen. The side
  panels next to the picture hold the stats. (`hud_text.v` + the 8×16
  Spleen font in `hud_font.v`. Linux writes the characters.)

**Stats** (Linux: `vision.py hud`, started by `run_demo.sh`):
- the ball's speed now, and the session's max speed
- predicted crossing (y) and time to impact, plus whether the prediction is
  early/rough or sure
- shots at the goalie, saves and goals
- the last shot's speed and how far off its prediction was 5 frames before
- the fastest shot
- the average prediction error and % within 2 cm

**Track log** (vision Verilog, `track_log.v`): every tracker frame of the last
~39 s (8192 frames) is kept in UltraRAM. Linux reads it, so no frame is
missed even though the text only refreshes 10 times a second.
- `vision.py log game.csv` saves it.
- `replay_plot.py game.csv` draws every shot, real path vs predicted
  ("how accurate is our tracker"), on any computer.

It's also the data the replay will play back: see `REPLAY_PLAN.md`.

## Install

1. Copy over the old files:
   - `hw/rtl/vision/tracker/`: `ball_detect.v`, `ball_track.v`, `vision_regs.v`,
     `vision_tracker.v` and the new **`track_log.v`**
   - `hw/rtl/display/`: `display_overlay.v`, `display_v2.v` and the new
     **`hud_path.v`, `hud_text.v`, `hud_font.v`**
   - `sw/scripts/update_vision_v6.tcl`
2. Vivado: open the block design, run `source .../sw/scripts/update_vision_v6.tcl`.
   - It adds the 4 new files to the project.
   - It refreshes both blocks and connects the new pins:
     - text writes + their clock, walls, display switches: from vision_tracker
     - ball speed: from tracking_display_cdc
3. Generate Bitstream → `cam_track.bit.bin`. **Check WNS ≥ 0** (BUILD 1 in
   the script prints it). New logic runs on both clocks, and I can't run
   Vivado here.
   - If timing fails only between the vision clock and the display clock on
     `wall_lines` / `disp_ctrl` / `mask_lines`: those only change when Linux
     writes a register, so a false path is safe there.
4. Kria: copy `cam_track.bit.bin` to `/lib/firmware/xilinx/cam_track/`, and
   copy the `sw/kria/` files to `~/cam_track/`:
   - `vision.py`
   - `foos_hud.py` (new)
   - `replay_plot.py` (new)
   - `run_demo.sh`
   - `table_from_photos.json`
   - `README_workflow.md`
5. **Measure your playfield** (length × width inside the walls, in cm), then
   `TABLE=121x70 ./run_demo.sh` (your numbers). README_workflow section 5b
   has the details.

Resources: +4 UltraRAM (13 of 64 used), +2 block RAM (129 of 144), a few
hundred LUTs. Block RAM was nearly full, so the big log is in UltraRAM.

## Register changes (vision_regs.v)

| Off | Name | |
|---|---|---|
| 0x00 CTRL | [13] | freeze the track log (`vision.py log` uses it) |
| 0xA0 | LOG_RADDR | record to read |
| 0xA4–0xB0 | LOG_DATA0..3 | that record. Read in order: reading DATA0 copies it and steps to the next |
| 0xB4 | LOG_HEAD | [12:0] where the next record goes, [31] frozen |
| 0xB8 | LOG_COUNT | records written since reset |
| 0xBC | DISP_CTRL | [0] path, [1] text, [2] blend the path (all on) |
| 0xC0 / 0xC4 | HUD_ADDR / HUD_DATA | text cell = row × 120 + column; data [7:0] char, [11:8] colour, [12] dark box; HUD_ADDR steps by itself |
| 0x98 | ID | `0x56495336` "VIS6" |

`vision.py` still works with VIS5/VIS4/VIS2 bitstreams (without hud/log) and
says so.

## Tests

| Test | Result |
|---|---|
| `tb_display_hud.v`: real table picture, path with a bounce, target box, text | 13 checks, PASS |
| `tb_display_masks.v`: the v3/v4 mask drawing with the new display | PASS |
| `tb_track_log.v`: 10,000 records into the 8192 ring, newest 8192 read back across the wrap | PASS |
| `tb_vision_tracker.v`: noisy synthetic table, whole vision tracker (VIS6) | PASS |
| Verilator, real-table drills: log read back over AXI like `foos_hud.py` does, against the status registers every frame | 1,036 frames, 0 mismatches; tracking identical to v5 |
| HUD stats against the simulation's ground truth (8 game scenarios) | see below |

HUD stats against ground truth:

| Stat | Result |
|---|---|
| Shots detected | 26 of 32 (plus 3 that weren't real shots) |
| Save vs goal | 23 of 25 right |
| Shot speed | median error 4 % |
| Max speed | 0–10 % low, never high |
| Prediction error as shown | median 2.1 px; the real error is 2.3 px |

One bug found and fixed on the way: the first version stepped to the next
log record on the 4th read. Back-to-back reads could then get word 0 of the
previous record, so it now copies the record on the 1st read.
