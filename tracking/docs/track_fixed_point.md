# Tracking block: fixed-point formats

Owner: Kevin Zhang · Block 3, `ball_track.v` · Draft, Oct 28 2026

These are the number formats the RTL (`rtl/track/ball_track.v`) and the
integer model (`model/track_int.py`) both use, so the two match bit for bit.
`model/track.py` is the floating-point version of the same algorithm.

## 1. Interface fields (fixed by the contract)

| Field | Dir | Width | Scale | Meaning |
|---|---|---|---|---|
| `meas_x`, `meas_y` | in (I2) | 14 u | px × 16 | Ball center from detection |
| `meas_n` | in (I2) | 12 u | count | Ball pixel count (not used yet) |
| `trk_x`, `trk_y` | out (I4) | 14 u | px × 16 | Filtered position |
| `trk_vx`, `trk_vy` | out (I4) | 16 s | px/frame × 256 | Velocity, range ±128 px/frame |
| `pred_y` | out (I4) | 14 u | px × 16 | Crossing row at the rod line |
| `pred_frames` | out (I4) | 12 u | frames | Frames until the crossing (whole frames) |
| `win_x0..win_y1` | out (I3) | 10 u | px | Search window, inclusive |
| `TRK_ALPHA`, `TRK_BETA` | reg | 8 u | gain × 256 | 128 = 0.5 |
| `TRK_ROD_X`, `TRK_WALL_*` | reg | 10 u | px | Whole pixels |
| `TRK_WIN_HALF`, `TRK_HIT_THRESH` | reg | 8 u | px | Whole pixels |

## 2. Internal formats (my proposal)

**Main idea: keep positions inside the block at × 256, the same scale as
velocity.** Then `x + vx` is a plain add with no shift, and the two-scale
problem (positions × 16 on the interfaces, velocity × 256) only shows up
at the ports.

| Signal | Width | Scale | Notes |
|---|---|---|---|
| `x`, `y` (state) | 19 s | px × 256 | 640 × 256 = 163,840 < 2¹⁸; signed so a prediction can go slightly negative |
| `vx`, `vy` (state) | 16 s | px/frame × 256 | Same register as the I4 output |
| `mx`, `my` | 19 s | px × 256 | `meas_x << 4` |
| `rx`, `ry` (residual) | 20 s | px × 256 | `mx − xp` |
| `ALPHA × r` | 28 s | px × 256² | then `>>> 8` → px × 256. Fits one DSP48 (27 × 18) |
| `BETA × r` | 28 s | | then `>>> 8` → px/frame × 256 |
| Walls, rod, thresholds | 19 s | px × 256 | Register `<< 8` before comparing |

**Output conversion:** `trk_x = x >>> 4` (× 256 → × 16), clamped to 0 … 16·(IMG_W−1).

## 3. Prediction at the rod

```
dist   = (TRK_ROD_X << 8) − x                 // px × 256, signed
toward = sign(dist) == sign(vx), vx ≠ 0
t_q4   = (|dist| << 4) / |vx|                 // frames × 16, 22-bit ÷ 15-bit
pred_frames = t_q4 >> 4                       // whole frames for I4
y_unf  = y + ((vy × t_q4) >>> 4)              // px × 256, uses the FRACTIONAL time
pred_y = fold(y_unf, WALL_TOP << 8, WALL_BOT << 8) >>> 4
```

- **Why 4 fraction bits on `t`:** if we used whole frames only, `vy × pred_frames`
  could be off by up to one frame of `vy` (as much as 12 px), which breaks the 2 px requirement.
- **Divider:** one unsigned shift-and-subtract divider, 22 iterations (about 24 clocks),
  shared by every divide in the block. It divides the magnitudes and then applies the sign,
  so it **truncates toward zero**.
- **No prediction** if `pred_frames > 255` (over 0.6 s away at 400 fps). This also bounds `y_unf`.
- **`fold`:** reflect between the walls by repeatedly adding or subtracting the period
  `2·(BOT − TOP)`. It is bounded to 16 iterations (1 per clock). If `y_unf` is still
  outside one period after 16 iterations, `pred_valid = 0`.
- **Next window center:** `y + vy` is mirrored off a wall at most once (the same
  `_bounce` as step 5), not fully folded. The window is `floor(c) − half … ceil(c) + half`
  in whole pixels, clamped to the image, where `ceil(c) = (c + 255) >>> 8`.

## 4. Rounding rules (the RTL and the Python model must both follow these)

| Operation | Rule | Verilog | Python |
|---|---|---|---|
| Right shift of signed values | floor (toward −∞) | `>>>` on `signed` | `>>` |
| Division | truncate toward zero | magnitude divider + sign | `int(a / b)`, **not** `//` |
| Overflow | saturate at the field limits | explicit compare | `min`/`max` |

## 5. Algorithm choices beyond the contract (to confirm with the team)

1. **Bounce on the prediction:** the bounce is applied to the predicted position *before*
   the residual is computed. Otherwise every bounce looks like a big miss and would be flagged as a hit.
2. **Miss distance** = `max(|rx|, |ry|)` (Chebyshev). It needs no multiplier.
3. **Acquisition:** after the first sighting (zero velocity), the second sighting sets
   velocity from the two measurements, *without* `evt_hit`. Without this, every new
   shot over 6 px/frame would be flagged as a hit on its second frame.
4. **Hit after coasting:** snap to the measurement, pulse `evt_hit`, then rebuild velocity on the next frame.
5. **`pred_valid` is 0** while SEARCHING or acquiring.
6. **Walls are center limits:** `TRK_WALL_TOP/BOT` should be the rows the ball
   *center* reaches (wall row ± 7 px radius). The demo uses 7 and 392.
7. **"Toward the rod"** = `sign(TRK_ROD_X − x) == sign(vx)`, so the rod can be on either side.
8. **Coasting window** grows by 4 px per coasted frame (a fixed constant for now; could become a register).
