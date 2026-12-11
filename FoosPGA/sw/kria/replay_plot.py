#!/usr/bin/env python3
"""
replay_plot.py -- how good was the tracker? Plots every shot in a saved log.

    sudo python3 vision.py log game.csv          (on the Kria: the last ~39 s)
    python3 replay_plot.py game.csv [--bg frame.pgm] [--table 120x68] [--out plots]
    python3 replay_plot.py game.csv --frames game_frames.bin ...   (from vision.py record:
        each shot is drawn on the real camera frame from when the shot started)

For each shot at the defended rod it draws one picture:
  left : the table. The ball's real path (the tracker, thick line) and the
         camera's sightings (dots; hollow = partly hidden by a rod mask),
         with the PREDICTED paths the tracker showed 20, 10 and 5 frames
         before the crossing (thin lines, bouncing off the side walls),
         each ending where it said the ball would cross the rod (x), and
         where it really crossed (star).
  right: the predicted crossing point (y) frame by frame as the ball came
         in, against where it really crossed (+/- one ball radius shaded):
         how early the prediction was good.
plus summary.png (every shot: speed and prediction error) and summary.txt.

Needs numpy and matplotlib (pip install numpy matplotlib). Works on any
computer: copy game.csv and game.csv.json off the Kria.
"""
import argparse
import json
import math
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import foos_hud as H                                   # noqa: E402  (same shot logic as the HUD)

BALL_R = 7.2                                           # ball radius in camera px (measured)


def load(path):
    a = np.genfromtxt(path, delimiter=",", names=True)
    recs = [{k: a[k][i].item() for k in a.dtype.names} for i in range(len(a))]
    with open(path + ".json") as f:
        settings = json.load(f)
    return recs, settings


def predicted_path(x, y, vx, vy, rod, top, bot):
    """The straight line from (x, y) to the rod, bouncing off the side walls
    (what the FPGA draws): a list of (x, y) points."""
    pts = [(x, y)]
    if vx == 0 or (rod - x) * vx <= 0:
        return pts
    for _ in range(20):
        t_rod = (rod - x) / vx
        t_wall = math.inf
        if vy > 0:
            t_wall = (bot - y) / vy
        elif vy < 0:
            t_wall = (top - y) / vy
        if t_rod <= t_wall:
            pts.append((rod, y + vy * t_rod))
            return pts
        x, y = x + vx * t_wall, (bot if vy > 0 else top)
        pts.append((x, y))
        vy = -vy
    return pts


def shot_start(recs, n0, back=40):
    """Record where this shot started: walking back from the crossing along the
    same track, the last hit (the strike), or the first sighting of the track."""
    i = n0
    while i > max(0, n0 - back) and recs[i - 1]["state"] != 0:
        i -= 1
        if recs[i]["hit"]:
            return i
    return i


def plot_shot(plt, i, s, recs, st, settings, bg, out, units, frame_at=None):
    rod = settings["rod"]
    top, bot = settings["walls"]
    n0 = int(s["n_cross"])
    if frame_at is not None:                      # the real camera frame from the strike
        bg = frame_at(max(0, shot_start(recs, n0) - 1))
    lo, hi = max(0, n0 - 40), min(len(recs), n0 + 6)
    seg = recs[lo:hi]
    fig, (ax, ay) = plt.subplots(1, 2, figsize=(14, 5.2), gridspec_kw={"width_ratios": [1.6, 1]})

    # ---- left: the table ----
    crop = settings.get("crop", [0, 639, 0, 399])
    if bg is not None:
        ax.imshow(bg, cmap="gray", vmin=0, vmax=255)
    for m in settings.get("masks", []):              # rod masks, leaning
        x0, x1, sl = m[0], m[1], (m[2] if len(m) > 2 else 0)
        ys = np.array([0, 399])
        ax.fill_betweenx(ys, x0 + sl * ys / 256, x1 + sl * ys / 256, color="cyan", alpha=0.12, lw=0)
    ax.axvline(rod, color="#3080ff", lw=1)
    ax.axhline(top, color="w", lw=0.5, ls=":")
    ax.axhline(bot, color="w", lw=0.5, ls=":")
    trk = [q for q in seg if q["state"] != 0]
    ax.plot([q["tx"] for q in trk], [q["ty"] for q in trk], "-", color="#40ff40", lw=2.5,
            label="tracked path (real)")
    seen = [q for q in seg if q["found"] and not q["partial"]]
    part = [q for q in seg if q["found"] and q["partial"]]
    ax.plot([q["mx"] for q in seen], [q["my"] for q in seen], "o", ms=4, color="#40ff40", mec="k", mew=0.5,
            label="camera sightings")
    ax.plot([q["mx"] for q in part], [q["my"] for q in part], "o", ms=5, mfc="none", mec="#40ff40",
            label="sighting, partly hidden")
    colours = {20: "#ffd040", 10: "#ff9020", 5: "#ff40ff"}
    for lead, c in colours.items():
        k = n0 - lead
        if 0 <= k < len(recs) and recs[k]["pred_ok"]:
            q = recs[k]
            p = predicted_path(q["tx"], q["ty"], q["vx"], q["vy"], rod, top, bot)
            ax.plot([a for a, _ in p], [b for _, b in p], "-", color=c, lw=1.2,
                    label=f"predicted {lead} frames before ({lead / st.fps * 1000:.0f} ms)")
            ax.plot([rod], [q["pred_y"]], "x", color=c, ms=9, mew=2)
    ax.plot([rod], [s["y"]], "*", color="w", mec="k", ms=14, label="real crossing")
    ax.set_xlim(crop[0], crop[1])
    ax.set_ylim(crop[3], crop[2])
    ax.set_aspect("equal")
    ax.set_facecolor("#202020")
    ax.legend(loc="lower left", fontsize=7, framealpha=0.85)
    err = s["pred_err"]
    etxt = "not checked (ball hidden)" if err is None else f"{st.cm_y(abs(err)):.1f} cm"
    ax.set_title(f"shot {i + 1}: {H.speed_text(s['speed'], units).strip()}, {s['result']}, "
                 f"prediction {st.LEAD} frames before: {etxt}", fontsize=10)

    # ---- right: the predicted crossing, frame by frame ----
    xs, ys = [], []
    for q in recs[max(0, n0 - 60):n0 + 1]:
        if q["pred_ok"]:
            xs.append(-(s["n_cross"] - q["n"]) / st.fps * 1000)
            ys.append(q["pred_y"])
    ay.axhspan(s["y"] - BALL_R, s["y"] + BALL_R, color="#40ff40", alpha=0.25, label="real crossing +/- ball radius")
    ay.axhline(s["y"], color="#20a020", lw=1)
    ay.plot(xs, ys, "o-", color="#d030d0", ms=3, label="predicted crossing")
    ay.set_xlabel("ms before the ball crossed the rod")
    ay.set_ylabel("y at the rod (camera px)")
    ay.invert_yaxis()
    ay.grid(alpha=0.3)
    ay.legend(fontsize=8)
    if xs:
        good = [x for x, y in zip(xs, ys) if abs(y - s["y"]) <= BALL_R]
        if good:
            # the earliest point from which every prediction was within a ball radius
            j = len(xs) - 1
            while j > 0 and abs(ys[j - 1] - s["y"]) <= BALL_R:
                j -= 1
            if abs(ys[j] - s["y"]) <= BALL_R:
                ay.axvline(xs[j], color="#20a020", ls="--", lw=1)
                ay.set_title(f"right (within a ball radius) from {-xs[j]:.0f} ms before", fontsize=10)
    fig.tight_layout()
    fig.savefig(os.path.join(out, f"shot_{i + 1:02d}.png"), dpi=110)
    plt.close(fig)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv")
    ap.add_argument("--bg", help="a camera picture (vision.py snap file.pgm) to draw under the paths")
    ap.add_argument("--frames", help="frames from vision.py record (NAME_frames.bin, with NAME_frames.csv)")
    ap.add_argument("--table", default="120x68", help="playfield length x width in cm")
    ap.add_argument("--units", default="mph", choices=["mph", "kmh", "mps"])
    ap.add_argument("--lead", type=int, default=5)
    ap.add_argument("--out", default=None, help="folder for the pictures (default: <csv>_plots)")
    a = ap.parse_args()

    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    recs, settings = load(a.csv)
    length, width = (float(v) for v in a.table.lower().split("x"))
    ppm_x, ppm_y = H.scale(settings["walls"], settings["xwalls"], settings["crop"], (length, width))
    fps = settings.get("fps", 210.0)
    st = H.Stats(settings["rod"], settings["xwalls"], fps, ppm_x, ppm_y)
    st.LEAD = a.lead
    st.OUTCOME_FRAMES = int(0.4 * fps)
    for q in recs:
        st.feed(q)
    shots = st.shots + st.pending
    for s in st.pending:
        s["result"] = "?"
    bg = None
    if a.bg:
        with open(a.bg, "rb") as f:
            f.readline(); f.readline(); f.readline()
            bg = np.frombuffer(f.read(), np.uint8).reshape(400, 640)
    frame_at = None
    if a.frames:
        video = np.memmap(a.frames, np.uint8, "r").reshape(-1, 400, 640)
        pairs = np.loadtxt(a.frames[:-4] + ".csv", delimiter=",", skiprows=1, ndmin=2)
        log_index = pairs[:, 1].astype(int)
        def frame_at(rec):                        # the newest frame copied out at or before rec
            k = max(0, int(np.searchsorted(log_index, rec, side="right")) - 1)
            return np.array(video[k])
    out = a.out or os.path.splitext(a.csv)[0] + "_plots"
    os.makedirs(out, exist_ok=True)
    for i, s in enumerate(shots):
        plot_shot(plt, i, s, recs, st, settings, bg, out, a.units, frame_at)

    # summary
    lines = [f"{len(recs)} frames ({len(recs) / fps:.1f} s at {fps:.0f} fps), {len(shots)} shots",
             f"max speed {H.speed_text(st.max_speed, a.units).strip()}"]
    errs = [st.cm_y(abs(s["pred_err"])) for s in shots if s["pred_err"] is not None]
    if errs:
        lines.append(f"prediction {st.LEAD} frames before the crossing: average off {np.mean(errs):.1f} cm, "
                     f"{100 * np.mean(np.array(errs) <= 2):.0f} % within 2 cm ({len(errs)} shots checked)")
    for i, s in enumerate(shots):
        e = "not checked" if s["pred_err"] is None else f"{st.cm_y(abs(s['pred_err'])):.1f} cm"
        lines.append(f"  shot {i + 1:2d}: {H.speed_text(s['speed'], a.units)}  {s['result']:4s}  "
                     f"prediction off {e}")
    open(os.path.join(out, "summary.txt"), "w").write("\n".join(lines) + "\n")
    print("\n".join(lines))
    if shots:
        fig, ax = plt.subplots(figsize=(7, 4))
        sp = [H.speed_text(s["speed"], a.units).split()[0] for s in shots]
        er = [st.cm_y(abs(s["pred_err"])) if s["pred_err"] is not None else np.nan for s in shots]
        ax.scatter([float(v) for v in sp], er, c=["#20a020" if s["result"] == "save" else "#d03030" for s in shots])
        ax.set_xlabel(f"shot speed ({a.units})")
        ax.set_ylabel(f"prediction error {st.LEAD} frames before (cm)")
        ax.grid(alpha=0.3)
        ax.set_title("every shot (green = save, red = goal)")
        fig.tight_layout()
        fig.savefig(os.path.join(out, "summary.png"), dpi=110)
    print(f"pictures in {out}/")


if __name__ == "__main__":
    main()
