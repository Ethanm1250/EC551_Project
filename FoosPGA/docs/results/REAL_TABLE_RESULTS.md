# Real-table results (Dec 2026)

Measured on the KV260 with the v6 design, from games recorded with
`vision.py record` (log of every tracker frame + camera frames). The logs are
in `FoosPGA/test/real_game/`; the plots below come from `replay_plot.py`.

Table: 119.38 × 68.58 cm playfield. Camera: OV9281, 640×400.

## Headline numbers

| Measure | Result |
|---|---|
| Tracker update rate (measured on the board) | 210.9 fps, one update every 4.7 ms |
| Fastest shot tracked all the way to the goalie rod | 11.0 mph (4.9 m/s) |
| Prediction error 5 frames (24 ms) before the rod | 0.4 cm (shot 1), 0.04 cm (shot 2) |
| First prediction before the ball reached the rod | 47 ms (shot 1), 57 ms (shot 2) |
| Rod occlusions bridged by coasting (31 s game) | 25, up to 66 ms long (median 14 ms) |

Only two shots in `game1` were tracked cleanly all the way to the rod, so the
two errors above are examples, not an average. The simulated results over 28
scenarios are in `../TRACKER_TEST_REPORT_v5.md`.

## Shot 1: 11.0 mph, 0.4 cm

Left: tracked path (green) and the predictions 10 and 5 frames before the rod,
on the real camera frame from when the shot started. Right: the predicted
crossing point as the ball came in; it is within one ball radius from 46 ms out.

![shot 1](images/shot1_11mph.png)

## Shot 2: 10.6 mph, 0.04 cm

![shot 2](images/shot2_11mph.png)

## Bank shot (limitation)

Recording `bankshot`, 14.4 s. The ball hit the top wall under the defender rod
at about 2.6 mph and lost about 75 % of its speed. The predictor reflects the
path like a mirror, so its predictions before the bounce were about 19 cm off.
The tracker picked the ball up again about 0.2 s after the bounce, and its
predictions then averaged 2.3 cm off.

![bank shot](images/bank_shot.png)

## Known issues

- **Ball half under a rod:** still the weakest case (about 50 % of frames
  tracked in shooting drills).
- **Bounces:** prediction assumes a perfect mirror bounce; real bounces lose
  speed and change angle.
- **Goal mouth:** after a goal, the coasting tracker reflects off the end wall,
  so the drawn track comes back out of the goal for about 8 frames. Accuracy
  numbers are unaffected (they are measured at the rod).

## Resource use

Placed design, Vivado 2026.1, xck26 (full report:
`../reports/utilization_placed_2026-11-29.rpt`).

![utilization](images/utilization.png)

| Resource | Used | Available | % |
|---|---|---|---|
| LUTs | 17,887 | 117,120 | 15.3 |
| Flip-flops | 19,384 | 234,240 | 8.3 |
| Block RAM tiles | 128.5 | 144 | 89.2 |
| UltraRAM | 13 | 64 | 20.3 |
| DSPs | 18 | 1,248 | 1.4 |

Block RAM holds mostly two full 640×400 frame copies: the display frame buffer
and the snapshot buffer the ARM reads. The empty-table background and the
8192-frame track log are in UltraRAM.
