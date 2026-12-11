#!/usr/bin/env python3
"""
replay_video.py -- turn a saved tracker log into a replay video (MP4).

    sudo python3 vision.py log game.csv            (on the Kria: the last ~39 s)
    sudo python3 vision.py snap table.pgm          (an empty-table picture)
    python3 replay_video.py game.csv --bg table.pgm --table 119.38x68.58 -o replay.mp4

What it shows, frame by frame:
  - the ball's tracked path (green trail) and the camera sightings (dots)
  - the PREDICTED path the FPGA had at that moment (purple, bouncing off the
    side walls) and its predicted crossing at the goalie rod (x)
  - at every shot: where the ball really crossed (star) next to the
    prediction made LEAD frames earlier, with the error in cm
  - a side panel: speed now / max, shots, saves / goals, average error
Shots are slowed down (--slow, default 1/4 speed) so the eye can follow them;
the rest plays in real time.

Real gameplay underneath: record on the Kria with
    sudo python3 vision.py record game --seconds 30
then
    python3 replay_video.py game.csv --frames game_frames.bin --table 119.38x68.58
(game_frames.csv, written next to it, says which log record each camera frame
belongs to; the picture updates as often as frames were copied out, the paths
every record). --frames with no _frames.csv (the simulator) = one frame per record.

Needs numpy, matplotlib and ffmpeg. Runs on any computer.
"""
import argparse
import os
import subprocess
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import foos_hud as H                                   # noqa: E402  (same shot logic as the HUD)
from replay_plot import load, predicted_path          # noqa: E402

W_OUT, H_OUT, FPS_OUT = 1280, 720, 30
GREEN, PURPLE, BLUE = "#40ff40", "#c040ff", "#3080ff"


def frame_plan(recs, shots, fps, slow, before, after, keep=None, ff=1.0, replay=False):
    """Which log record each video frame shows, and how: (record, mode, clip).
    mode: 'slow' near shots, 'ff' (fast-forward) while the ball sits still or
    is gone, 'real' otherwise. keep = [(first, last) record ranges] to show.
    replay: play each shot at real time first ('live'), then again slowed down."""
    n = len(recs)
    slow_zone = np.zeros(n, bool)
    for s in shots:
        c = int(s["n_cross"])
        slow_zone[max(0, c - before):min(n, c + after)] = True
    moving = np.array([q["state"] != 0 and abs(q["vx"]) + abs(q["vy"]) > 0.25 for q in recs])
    busy = np.convolve(moving, np.ones(int(0.6 * fps)), "same") > 0    # with a margin
    plan = []
    for ci, (a, b) in enumerate(keep or [(0, n - 1)]):
        t = float(a)
        while t <= b:
            i = int(t)
            if replay and slow_zone[i]:                 # the whole shot: live, then slow
                z = i
                while z < b and slow_zone[z + 1]:
                    z += 1
                for mode, step in (("live", 1.0), ("slow", slow)):
                    u = float(i)
                    while u <= z:
                        plan.append((int(u), mode, ci))
                        u += fps / FPS_OUT * step
                    if mode == "live":                  # hold the result a moment before the replay
                        plan += [(z, "live", ci)] * int(0.8 * FPS_OUT)
                t = z + 1
                continue
            mode = "slow" if slow_zone[i] else ("real" if busy[i] or ff == 1 else "ff")
            plan.append((i, mode, ci))
            t += fps / FPS_OUT * {"slow": slow, "real": 1.0, "ff": ff}[mode]
    return plan


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv")
    ap.add_argument("--bg", help="still camera picture (.pgm) under the paths")
    ap.add_argument("--frames", help="recorded frames (uint8 N x 400 x 640) to use as the background")
    ap.add_argument("--skip", type=int, default=0, help="--frames without an index: frames before log record 0")
    ap.add_argument("--table", default="120x68", help="playfield length x width in cm")
    ap.add_argument("--units", default="mph", choices=["mph", "kmh", "mps"])
    ap.add_argument("--lead", type=int, default=5, help="score the prediction made this many frames before")
    ap.add_argument("--slow", type=float, default=0.25, help="speed near shots (1 = real time)")
    ap.add_argument("--replay", action="store_true",
                    help="play each shot at real speed first, then replay it in slow motion")
    ap.add_argument("--keep", help="only these stretches, in seconds: '6.6-12,14.6-19.6'")
    ap.add_argument("--speed", type=float, default=None,
                    help="play EVERYTHING at this speed (e.g. 0.25 for a short slow-motion clip)")
    ap.add_argument("--ff", type=float, default=1.0,
                    help="play stretches where the ball is still or gone this many times faster")
    ap.add_argument("--title", default="Replay")
    ap.add_argument("-o", "--out", default="replay.mp4")
    a = ap.parse_args()

    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    recs, settings = load(a.csv)
    fps = settings.get("fps", 210.0)
    rod = settings["rod"]
    top, bot = settings["walls"]
    crop = settings.get("crop", [0, 639, 0, 399])
    length, width = (float(v) for v in a.table.lower().split("x"))
    ppm_x, ppm_y = H.scale(settings["walls"], settings["xwalls"], crop, (length, width))

    # ---- one pass: the stats as they were at every record ----
    st = H.Stats(rod, settings["xwalls"], fps, ppm_x, ppm_y)
    st.LEAD = a.lead
    st.OUTCOME_FRAMES = int(0.4 * fps)
    speed_now, speed_max = [], []
    for q in recs:
        st.feed(q)
        speed_now.append(st.speed)
        speed_max.append(st.max_speed)
    shots = st.shots + st.pending
    keep = None
    if a.keep:
        keep = [(int(float(u) * fps), min(len(recs) - 1, int(float(v) * fps)))
                for u, v in (p.split("-") for p in a.keep.split(","))]
        inside = lambda i: any(u <= i <= v for u, v in keep)
        shots = [s for s in shots if inside(s["n_cross"])]
        best = 0.0                                      # max speed: kept stretches only
        for i in range(len(recs)):
            if inside(i) and speed_now[i]:
                best = max(best, speed_now[i])
            speed_max[i] = best
    for s in st.pending:
        s["result"] = "?"

    # ---- backgrounds ----
    still = None
    if a.bg:
        with open(a.bg, "rb") as f:
            f.readline(); f.readline(); f.readline()
            still = np.frombuffer(f.read(), np.uint8).reshape(400, 640)
    video, vid_of = None, None
    if a.frames:
        video = np.memmap(a.frames, np.uint8, "r").reshape(-1, 400, 640)
        idx = a.frames[:-4] + ".csv" if a.frames.endswith(".bin") else None
        if idx and os.path.exists(idx):
            # recorded on the Kria: frame k was copied out at log record log_index[k];
            # every record shows the newest frame copied out at or before it
            pairs = np.loadtxt(idx, delimiter=",", skiprows=1, ndmin=2)
            log_index = pairs[:, 1].astype(int)
            vid_of = np.searchsorted(log_index, np.arange(len(recs)), side="right") - 1
            print(f"{len(video)} camera frames for {len(recs)} log records "
                  f"({len(video) / (len(recs) / fps):.0f} frames/s of video)")

    # ---- the figure (drawn once, then updated) ----
    fig = plt.figure(figsize=(W_OUT / 100, H_OUT / 100), dpi=100, facecolor="white")
    ax = fig.add_axes([0.01, 0.10, 0.72, 0.80])
    side = fig.add_axes([0.745, 0.10, 0.245, 0.80]); side.axis("off")
    bar = fig.add_axes([0.01, 0.04, 0.72, 0.035])
    fig.text(0.01, 0.94, a.title, fontsize=18, weight="bold")
    note = fig.text(0.73, 0.94, "", fontsize=14, ha="right", color="#c03030", weight="bold")

    img = ax.imshow(np.zeros((400, 640), np.uint8), cmap="gray", vmin=0, vmax=255)
    for m in settings.get("masks", []):
        x0, x1, sl = m[0], m[1], (m[2] if len(m) > 2 else 0)
        ys = np.array([0, 399])
        ax.fill_betweenx(ys, x0 + sl * ys / 256, x1 + sl * ys / 256, color="cyan", alpha=0.10, lw=0)
    ax.axvline(rod, color=BLUE, lw=1.5)
    trail, = ax.plot([], [], "-", color=GREEN, lw=3)
    ball, = ax.plot([], [], "o", ms=12, mfc="none", mec=GREEN, mew=2.5)
    seen, = ax.plot([], [], "o", ms=4, color=GREEN, mec="k", mew=0.5)
    pred, = ax.plot([], [], "-", color=PURPLE, lw=2)
    pred_x, = ax.plot([], [], "x", color=PURPLE, ms=14, mew=3)
    real_star, = ax.plot([], [], "*", color="w", mec="k", ms=20)
    lead_x, = ax.plot([], [], "x", color="#ff9020", ms=14, mew=3)
    shot_txt = ax.text(0, 0, "", color="w", fontsize=13, weight="bold",
                       bbox=dict(facecolor="black", alpha=0.6, lw=0))
    ax.set_xlim(crop[0], crop[1]); ax.set_ylim(crop[3], crop[2])
    ax.set_xticks([]); ax.set_yticks([])
    ax.plot([], [], "-", color=GREEN, lw=3, label="tracked path")
    ax.plot([], [], "-", color=PURPLE, lw=2, label="predicted path")
    ax.plot([], [], "*", color="w", mec="k", ms=12, label="real crossing")
    ax.plot([], [], "x", color="#ff9020", ms=10, mew=2, label=f"prediction {a.lead} frames before")
    ax.legend(loc="lower left", fontsize=10, framealpha=0.85)

    stats = side.text(0.0, 1.0, "", va="top", fontsize=14, family="monospace", linespacing=1.6)

    n = len(recs)
    bar.set_xlim(0, n / fps); bar.set_ylim(0, 1); bar.set_yticks([])
    bar.tick_params(labelsize=9)
    bar.set_xlabel("seconds  (green = save, red = goal)", fontsize=9, labelpad=1)
    for s in shots:
        c = "#2E9E44" if s["result"] == "save" else ("#c03030" if s["result"] == "goal" else "#999999")
        bar.axvline(s["n_cross"] / fps, color=c, lw=2)
    cursor = bar.axvline(0, color="k", lw=2)
    if keep:                                           # grey = cut out of the replay
        edges = [0] + [x for u, v in keep for x in (u, v)] + [n - 1]
        for u, v in zip(edges[0::2], edges[1::2]):
            if v > u:
                bar.axvspan(u / fps, v / fps, color="#cccccc", lw=0)

    plan = frame_plan(recs, shots, fps, a.slow, 60, 30, keep, a.ff, a.replay)
    if a.speed:                                   # one speed for the whole clip
        plan, a.slow = [], a.speed
        for ci, (u, v) in enumerate(keep or [(0, n - 1)]):
            t = float(u)
            while t <= v:
                plan.append((int(t), "slow", ci))
                t += fps / FPS_OUT * a.speed
    cmd = ["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgba",
           "-s", f"{W_OUT}x{H_OUT}", "-r", str(FPS_OUT), "-i", "-",
           "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "20", "-movflags", "+faststart", a.out]
    ff = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    hold = int(1.2 * FPS_OUT)            # how long a shot result stays on screen (video frames)
    show_shot, show_left = None, 0
    done = set()

    prev = -1
    for k, (i, mode, clip) in enumerate(plan):
        q = recs[i]
        if i < prev:                                    # rewound for the slow replay
            done = {j for j in done if shots[j]["n_cross"] <= i}
            show_left = 0
        prev = i
        if vid_of is not None:
            img.set_data(video[max(vid_of[i], 0)] if vid_of[i] >= 0 else (still if still is not None else video[0]))
        elif video is not None and i + a.skip < len(video):
            img.set_data(video[i + a.skip])
        elif still is not None:
            img.set_data(still)
        # trail: the last 1/3 s of tracked positions
        xs, ys, last = [], [], None
        lo = keep[clip][0] if keep else 0               # never trail back into a cut part
        for r in recs[max(lo, i - 70):i + 1]:
            if r["state"] == 0 or r["k"] <= 1 or (last and abs(r["tx"] - last[0]) + abs(r["ty"] - last[1]) > 40):
                xs.append(np.nan); ys.append(np.nan)       # a new track starts here: break the line
            if r["state"] != 0:
                xs.append(r["tx"]); ys.append(r["ty"]); last = (r["tx"], r["ty"])
        trail.set_data(xs, ys)
        if q["state"] != 0:
            ball.set_data([q["tx"]], [q["ty"]])
        else:
            ball.set_data([], [])
        sv = [r for r in recs[max(lo, i - 70):i + 1] if r["found"]]
        seen.set_data([r["mx"] for r in sv], [r["my"] for r in sv])
        if q["pred_ok"]:
            p = predicted_path(q["tx"], q["ty"], q["vx"], q["vy"], rod, top, bot)
            pred.set_data([u for u, _ in p], [v for _, v in p])
            pred_x.set_data([rod], [q["pred_y"]])
        else:
            pred.set_data([], []); pred_x.set_data([], [])
        # a shot just crossed: show where it really crossed vs the prediction
        for j, s in enumerate(shots):
            if j not in done and i >= s["n_cross"]:
                done.add(j); show_shot, show_left = j, hold
        if show_left > 0:
            s = shots[show_shot]
            real_star.set_data([rod], [s["y"]])
            kl = int(s["n_cross"]) - a.lead
            if 0 <= kl < n and recs[kl]["pred_ok"]:
                lead_x.set_data([rod], [recs[kl]["pred_y"]])
            err = s["pred_err"]
            etxt = "ball hidden, not scored" if err is None else f"prediction off {st.cm_y(abs(err)):.1f} cm"
            if mode == "live":
                etxt = "replay coming up"
            shot_txt.set_text(f"shot {show_shot + 1}: {H.speed_text(s['speed'], a.units).strip()}\n{etxt}")
            shot_txt.set_position((rod - 230, s["y"] - 30 if s["y"] > 150 else s["y"] + 50))
            show_left -= 1
        else:
            real_star.set_data([], []); lead_x.set_data([], []); shot_txt.set_text("")

        # side panel
        so_far = [s for s in shots if s["n_cross"] <= i]
        decided = [s for s in so_far if i >= s["n_cross"] + st.OUTCOME_FRAMES]
        saves = sum(s["result"] == "save" for s in decided)
        goals = sum(s["result"] == "goal" for s in decided)
        errs = [st.cm_y(abs(s["pred_err"])) for s in so_far if s["pred_err"] is not None]
        avg = f"{np.mean(errs):4.1f} cm" if errs else "   --"
        within = f"{100 * np.mean(np.array(errs) <= 2):3.0f} %" if errs else "  --"
        stats.set_text(
            f"time      {i / fps:5.1f} s\n"
            f"speed     {H.speed_text(speed_now[i], a.units)}\n"
            f"max       {H.speed_text(speed_max[i], a.units)}\n\n"
            f"shots     {len(so_far):5d}\n"
            f"saves     {saves:5d}\n"
            f"goals     {goals:5d}\n\n"
            f"prediction error\n"
            f"({a.lead} frames before)\n"
            f"average   {avg}\n"
            f"within 2 cm {within}")
        label = {"slow": (f"replay x{a.slow:g}" if a.replay else f"slow motion x{a.slow:g}"),
                 "live": "real speed", "real": "real time", "ff": f"fast forward x{a.ff:g}"}[mode]
        if keep and len(keep) > 1:
            label = f"clip {clip + 1}/{len(keep)}   " + label
        note.set_text(label)
        cursor.set_xdata([i / fps, i / fps])
        fig.canvas.draw()
        ff.stdin.write(np.asarray(fig.canvas.buffer_rgba()).tobytes())
    ff.stdin.close()
    ff.wait()
    print(f"{a.out}: {len(plan) / FPS_OUT:.1f} s of video, {n / fps:.1f} s of play, {len(shots)} shots")


if __name__ == "__main__":
    main()
