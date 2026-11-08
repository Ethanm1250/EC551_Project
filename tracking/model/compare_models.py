"""Compare the integer model (track_int.py) with the float model (track.py).

The integer model should stay within a fraction of a pixel of the float one;
a bigger gap means the fixed-point formats lose too much precision. Also
re-runs the requirement checks from plot_demo.py on the integer model.

Usage:  python model/compare_models.py
"""

import glob
import os

from foos_params import TrackParams
from synth_paths import read_csv
import track
import track_int
from plot_demo import check, true_crossing

ROOT = os.path.join(os.path.dirname(__file__), "..")


def main():
    p = TrackParams()
    paths = sorted(glob.glob(os.path.join(ROOT, "vectors", "synth", "path_*.csv")))
    if not paths:
        raise SystemExit("No paths found. Run model/synth_paths.py first.")

    print("Integer model vs float model (largest difference over each path)\n")
    print(f"{'scenario':<10} {'position':>9} {'velocity':>12} {'pred_y':>9} "
          f"{'state diffs':>11} {'pred_valid diffs':>16}")
    for path in paths:
        name = os.path.basename(path)[5:-4]
        rows = read_csv(path)
        f_out = track.run_path(rows, p)
        i_out = track_int.run_path_px(rows, p)

        d_pos = max(max(abs(a["trk_x"] - b["trk_x"]), abs(a["trk_y"] - b["trk_y"]))
                    for a, b in zip(f_out, i_out))
        d_vel = max(max(abs(a["trk_vx"] - b["trk_vx"]), abs(a["trk_vy"] - b["trk_vy"]))
                    for a, b in zip(f_out, i_out))
        both = [(a, b) for a, b in zip(f_out, i_out) if a["pred_valid"] and b["pred_valid"]]
        d_pred = max((abs(a["pred_y"] - b["pred_y"]) for a, b in both), default=0.0)
        n_state = sum(a["trk_state"] != b["trk_state"] for a, b in zip(f_out, i_out))
        n_pv = sum(a["pred_valid"] != b["pred_valid"] for a, b in zip(f_out, i_out))
        print(f"{name:<10} {d_pos:7.3f}px {d_vel:8.4f}px/f {d_pred:7.3f}px "
              f"{n_state:>11} {n_pv:>16}")

    print("\nRequirement checks on the integer model\n")
    print(f"{'scenario':<10} {'requirement':<36} {'result':>8}  status")
    for path in paths:
        name = os.path.basename(path)[5:-4]
        rows = read_csv(path)
        outs = track_int.run_path_px(rows, p)
        for req, val, ok in check(name, rows, outs, true_crossing(rows, p.rod_x)):
            print(f"{name:<10} {req:<36} {val:>8}  {'PASS' if ok else 'FAIL'}")


if __name__ == "__main__":
    main()
