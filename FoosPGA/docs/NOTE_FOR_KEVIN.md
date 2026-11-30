# Note for Kevin: what changed in ball_track.v (v5)

Your structure is kept: the same state machine, the same I2/I3/I4 signals and
number formats, and the same prediction (divider + folding off the side walls)
and window code. The changes come from running the whole vision pipeline on
video built from photos of the real table (see `TRACKER_TEST_REPORT_v5.md`).
`model/track_int.py` is no longer bit-exact. The behaviour changes to port
if you want to keep the model in step:

## Ports
| New | Dir | What |
|---|---|---|
| `trk_wall_left`, `trk_wall_right` [9:0] | in | End walls (ball-centre limits), register TRK_XWALL 0x30. 0 / 639 = no bounce (old behaviour) |
| `ball_area` [9:0] | in | Pixels in a fully visible ball (BALL register) |
| `meas_partial` | in | From ball_detect: the blob touches a rod mask |
| `trk_k` [3:0] | out | Sightings in this track (1 = speed unknown, max 8) |
| `trk_gap` [4:0] | out | Frames since the last sighting |

## Behaviour
1. **gap** = frames from the last sighting to the next frame (1 = seen last
   frame). Coasting gives up when gap > coast_max (the same count as before).
2. **Speed update** `v += beta_used * r / gap`, using a 256/gap table for
   gap 1..16. Position `x = xp + alpha_used * r`.
3. **Start-up gains** for the k-th sighting (x 256): alpha 256, 213, 179, 154,
   134, 119 and beta 256, 128, 77, 51, 37, 27 for k = 2..7, then the registers.
   The larger of the table value and the register is used. That's the expanding-memory
   alpha-beta: k = 2 gives position = sighting, speed = (this - last) / gap.
   It replaces the `acquiring` / `prev_found` logic.
4. **First sighting / hit** → x = sighting, **v = 0**, k = 1 (prediction off
   until k ≥ 2). Your version kept the old v on a hit when the frame before
   was missed.
5. With k = 1, a second sighting more than VMAX (40) px/frame away restarts
   the track there (and sets evt_hit).
6. Hit threshold grows like the window: `hit + COAST_GROW * (gap - 1)`.
7. **Weak sighting** (`meas_partial`, or 4·n < 3·ball_area) with k ≥ 2:
   beta_used is halved.
8. **Bounces**: the prediction is mirrored off the end walls too (vx flips),
   and the next-window centre as well. The position is clamped to all 4 walls.
9. **Window** half = win_half + min(COAST_GROW·(gap-1) + (k == 1 ? 24 : 0), 40).
10. **Prediction** only if k ≥ PRED_MIN_K (2) and the ball is on the playfield
    side of the rod: the side the middle of the end walls is on.
11. The gain path takes 3 more states. A frame still finishes in under 50
    clocks.

`hw/sim/vision/tb_ball_track.v` has 24 directed checks of these.
`tb_ball_track_on_v4.txt` is the same testbench run on your version, through
a small adapter.
