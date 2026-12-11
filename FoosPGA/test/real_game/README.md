# Recorded real games

Tracker logs recorded on the KV260 with `vision.py record` (v6 design).
Each `.csv` has one row per tracker frame (210.9 fps); the `.csv.json` next to
it holds the settings in use and the measured frame rate.

| File | Length | What's in it |
|---|---|---|
| `game1.csv` | 31 s | Clean game used for the results: shots 1 (11.0 mph) and 2 (10.6 mph) at 9.1 s and 16.8 s |
| `bankshot.csv` | 31 s | Bank-shot session; the wall bounce at 14.4 s |

The camera frames (`*_frames.bin`, about 540 MB each) are not in the repo.
Without them the plots are drawn on a plain background:

```bash
pip install numpy matplotlib
python3 ../../sw/kria/replay_plot.py game1.csv --table 119.38x68.58 --out plots
```

Results and plots: `../../docs/results/REAL_TABLE_RESULTS.md`.
