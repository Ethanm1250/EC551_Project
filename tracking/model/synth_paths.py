"""Generate synthetic ball paths with true positions (vectors/synth/*.csv).

Each CSV has one row per frame:
    frame, true_x, true_y, true_vx, true_vy, visible, meas_found, meas_x, meas_y

true_*      : float, pixels (pixel centers on whole numbers, origin top-left)
visible     : 1 if the ball is in view (Conor's renderer draws it), 0 if hidden
meas_found  : what an ideal detector would report this frame (= visible)
meas_x/y    : I2 format, pixels x 16 (integer), true position + Gaussian noise

The true path bounces off the same wall lines the tracker uses
(TrackParams.wall_top / wall_bot = rows the ball center can reach).

Usage:  python model/synth_paths.py [--out vectors/synth] [--seed 551]
"""

import argparse
import csv
import os
import random

from foos_params import IMG_W, IMG_H, POS_SCALE, TrackParams

MEAS_NOISE_PX = 0.25   # 1-sigma detector noise, matches Conor's 0.25 px target

# Each scenario: start position, list of (start_frame, vx, vy) velocity
# segments (a new segment = player hit), and hidden frame ranges.
SCENARIOS = {
    "straight": dict(
        start=(30.0, 100.0),
        segments=[(0, 9.0, 1.2)],
        hidden=[],
    ),
    "bounce2": dict(
        start=(30.0, 250.0),
        segments=[(0, 6.0, 8.5)],
        hidden=[],
    ),
    "hidden40": dict(
        start=(30.0, 300.0),
        segments=[(0, 7.0, -1.5)],
        hidden=[(15, 54)],            # inclusive: 40 hidden frames
    ),
    "hit": dict(
        start=(330.0, 120.0),
        segments=[(0, -3.0, 3.0), (25, 11.0, -4.0)],
        hidden=[],
    ),
}


def gen_path(start, segments, hidden, params, rng, max_frames=400):
    """Step the true ball forward one frame at a time, bouncing off the walls."""
    top, bot = float(params.wall_top), float(params.wall_bot)
    x, y = start
    vx, vy = segments[0][1], segments[0][2]
    seg_starts = {f: (sx, sy) for f, sx, sy in segments}
    rows = []
    for frame in range(max_frames):
        if frame in seg_starts and frame > 0:
            vx, vy = seg_starts[frame]       # player hit: new velocity
        if frame > 0:
            x += vx
            y += vy
            # Mirror off a wall (at most one bounce per frame at these speeds)
            if y < top:
                y, vy = 2 * top - y, -vy
            elif y > bot:
                y, vy = 2 * bot - y, -vy
        # Stop once the ball is past the rod or leaving the image
        if x > params.rod_x + 20 or x < 0 or x > IMG_W - 1:
            break
        visible = not any(a <= frame <= b for a, b in hidden)
        if visible:
            mx = round((x + rng.gauss(0, MEAS_NOISE_PX)) * POS_SCALE)
            my = round((y + rng.gauss(0, MEAS_NOISE_PX)) * POS_SCALE)
            mx = min(max(mx, 0), (IMG_W - 1) * POS_SCALE)
            my = min(max(my, 0), (IMG_H - 1) * POS_SCALE)
        else:
            mx = my = 0
        rows.append(dict(frame=frame, true_x=round(x, 4), true_y=round(y, 4),
                         true_vx=vx, true_vy=vy, visible=int(visible),
                         meas_found=int(visible), meas_x=mx, meas_y=my))
    return rows


FIELDS = ["frame", "true_x", "true_y", "true_vx", "true_vy",
          "visible", "meas_found", "meas_x", "meas_y"]


def write_csv(path, rows):
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS)
        w.writeheader()
        w.writerows(rows)


def read_csv(path):
    with open(path, newline="") as f:
        rows = []
        for r in csv.DictReader(f):
            rows.append(dict(
                frame=int(r["frame"]),
                true_x=float(r["true_x"]), true_y=float(r["true_y"]),
                true_vx=float(r["true_vx"]), true_vy=float(r["true_vy"]),
                visible=int(r["visible"]), meas_found=int(r["meas_found"]),
                meas_x=int(r["meas_x"]), meas_y=int(r["meas_y"])))
        return rows


def main():
    ap = argparse.ArgumentParser()
    root = os.path.join(os.path.dirname(__file__), "..")
    ap.add_argument("--out", default=os.path.join(root, "vectors", "synth"))
    ap.add_argument("--seed", type=int, default=551)
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    params = TrackParams()
    rng = random.Random(args.seed)
    for name, sc in SCENARIOS.items():
        rows = gen_path(sc["start"], sc["segments"], sc["hidden"], params, rng)
        path = os.path.join(args.out, f"path_{name}.csv")
        write_csv(path, rows)
        print(f"{path}: {len(rows)} frames")


if __name__ == "__main__":
    main()
