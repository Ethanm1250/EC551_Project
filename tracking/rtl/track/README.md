# ball_track: tracking and prediction (Block 3, Kevin Zhang)

Takes one I2 ball measurement per frame from detection and produces the I4
track state (smoothed position, velocity, predicted crossing at the defending
rod) plus the I3 search window for the next frame. Everything is on `pix_clk`,
with an active-high synchronous `rst`, and every output is registered.

- Algorithm: `model/track.py` (float) and `model/track_int.py` (integer, bit-exact with this RTL)
- Number formats: `docs/track_fixed_point.md`
- Latency: about 40-45 clocks from `meas_valid` to `trk_valid` (contract limit: 500)

## Ports

| Group | Port | Width | Notes |
|---|---|---|---|
| clock | `pix_clk`, `rst` | 1 | `rst` active high, synchronous |
| I2 in | `meas_valid` | 1 | 1-clock pulse, once per frame (even with no ball) |
| | `meas_found` | 1 | |
| | `meas_x`, `meas_y` | 14 | px × 16 |
| | `meas_n` | 12 | not used yet |
| | `meas_frame` | 16 | copied to `trk_frame` |
| I6 in | `trk_alpha`, `trk_beta` | 8 | gain × 256 |
| | `trk_rod_x`, `trk_wall_top`, `trk_wall_bot` | 10 | whole pixels; walls = rows the ball **center** reaches |
| | `trk_win_half`, `trk_coast_max`, `trk_hit_thresh` | 8 | pixels / frames / pixels |
| I3 out | `win_x0`, `win_x1`, `win_y0`, `win_y1` | 10 | inclusive, clamped to the image |
| | `win_all` | 1 | 1 after reset and while SEARCHING |
| I4 out | `trk_valid` | 1 | 1-clock pulse; all I3/I4 outputs change on this clock |
| | `trk_state` | 2 | 0 SEARCHING, 1 LOCKED, 2 COASTING |
| | `trk_x`, `trk_y` | 14 | px × 16 |
| | `trk_vx`, `trk_vy` | 16 signed | px/frame × 256 |
| | `pred_valid`, `pred_y`, `pred_frames` | 1 / 14 / 12 | crossing at `trk_rod_x`; `pred_y` px × 16 |
| | `evt_bounce`, `evt_hit` | 1 | high for the frame's result only |
| | `trk_frame` | 16 | |

Settings are latched on `meas_valid`, so they can change at any time.
A `meas_valid` that arrives while a frame is still being processed is ignored
(cannot happen with the contract's 1,000-clock frame gap).

Parameters: `IMG_W` (640), `IMG_H` (400), `COAST_GROW` (4 px per coasted
frame), `PRED_MAX_FRAMES` (255, max 4095).

## Instantiation (for the top level)

```verilog
ball_track #(.IMG_W(640), .IMG_H(400)) u_track (
    .pix_clk(pix_clk), .rst(rst),
    // I2 from ball_detect
    .meas_valid(meas_valid), .meas_found(meas_found),
    .meas_x(meas_x), .meas_y(meas_y), .meas_n(meas_n), .meas_frame(meas_frame),
    // I6 from regs_axil
    .trk_alpha(trk_alpha), .trk_beta(trk_beta), .trk_rod_x(trk_rod_x),
    .trk_wall_top(trk_wall_top), .trk_wall_bot(trk_wall_bot),
    .trk_win_half(trk_win_half), .trk_coast_max(trk_coast_max),
    .trk_hit_thresh(trk_hit_thresh),
    // I3 back to ball_detect
    .win_x0(win_x0), .win_x1(win_x1), .win_y0(win_y0), .win_y1(win_y1), .win_all(win_all),
    // I4 to display / laptop link
    .trk_valid(trk_valid), .trk_state(trk_state), .trk_x(trk_x), .trk_y(trk_y),
    .trk_vx(trk_vx), .trk_vy(trk_vy), .pred_valid(pred_valid), .pred_y(pred_y),
    .pred_frames(pred_frames), .evt_bounce(evt_bounce), .evt_hit(evt_hit),
    .trk_frame(trk_frame)
);
```

## Running the test

The cocotb testbench (`tb/track/test_ball_track.py`) drives measurements into
the RTL and checks every I3/I4 output on every frame against
`model/track_int.py`. It also checks that `trk_valid` comes within 500 clocks
and is a 1-clock pulse.

Tests: reset state, the four shared paths in `vectors/synth/`, the frame
counter wrapping, 25 random paths with random settings (including the rod on
the left), and junk measurements with extreme settings.

Needs Icarus Verilog and cocotb. **On Windows, use MSYS2's Python, not the
Microsoft Store Python** (the simulator can't load the Store Python's library):

```
# one-time setup, from tracking/ (MSYS2 ucrt64 with iverilog installed)
C:/msys64/ucrt64/bin/python3.exe -m venv .venv-sim
.venv-sim/bin/python.exe -m pip install -r requirements-sim.txt

# run all tests (about 30 s), from tracking/
export PATH=/c/msys64/ucrt64/bin:$PATH    # if iverilog isn't already on PATH
.venv-sim/bin/python.exe tb/track/run_tests.py
.venv-sim/bin/python.exe tb/track/run_tests.py --waves   # also writes a waveform
```

On Linux or macOS, any Python with `pip install -r requirements-sim.txt` works.

matplotlib can't be installed into MSYS2's Python, so the plotting scripts
(`model/plot_demo.py`, `model/compare_models.py`) run with your normal Python.

To regenerate the test paths after changing the generator:
`python model/synth_paths.py`, then rerun the tests.
