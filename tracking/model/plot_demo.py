"""Run the float tracker on every synthetic path, plot it, and check the requirements.

Writes plots/<scenario>.png (table view + prediction error over time) and
plots/overview.png (all four table views), and prints a requirement summary.

Usage:  python model/plot_demo.py
"""

import glob
import os

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import Patch, Rectangle

from foos_params import IMG_W, IMG_H, POS_SCALE, SEARCHING, LOCKED, COASTING, TrackParams
from synth_paths import read_csv
from track import run_path

ROOT = os.path.join(os.path.dirname(__file__), "..")

# Colors (reference categorical palette, light mode)
C_TRUE = "#9a9893"
C_MEAS = "#52514e"
C_TRACK = "#2a78d6"
C_PRED = "#eb6834"
C_TEXT = "#0b0b0b"
C_GRID = "#e4e3df"
STATE_COLORS = {LOCKED: "#1baf7a", COASTING: "#eda100", SEARCHING: "#c3c2b7"}
STATE_LABELS = {LOCKED: "LOCKED", COASTING: "COASTING", SEARCHING: "SEARCHING"}

plt.rcParams.update({
    "font.size": 9, "axes.edgecolor": C_GRID, "axes.labelcolor": C_MEAS,
    "xtick.color": C_MEAS, "ytick.color": C_MEAS, "axes.titlesize": 10,
    "axes.titleweight": "bold", "axes.spines.top": False, "axes.spines.right": False,
})


def true_crossing(rows, rod_x):
    """y where the true path crosses the rod line (last crossing toward +x)."""
    cross = None
    for r0, r1 in zip(rows, rows[1:]):
        if r0["true_x"] <= rod_x < r1["true_x"]:
            t = (rod_x - r0["true_x"]) / (r1["true_x"] - r0["true_x"])
            cross = (r0["frame"] + t, r0["true_y"] + t * (r1["true_y"] - r0["true_y"]))
    return cross


def draw_table(ax, rows, outs, p, cross, title):
    """Top-down table view: true path, measurements, track, predictions, rod."""
    ax.add_patch(Rectangle((0, 0), IMG_W - 1, IMG_H - 1, fill=False, ec=C_GRID, lw=1))
    for wy in (p.wall_top, p.wall_bot):
        ax.axhline(wy, color=C_MEAS, lw=1, ls=(0, (4, 3)))
    ax.axvline(p.rod_x, color=C_TEXT, lw=1.5)
    ax.text(p.rod_x + 4, p.wall_top + 14, "rod", color=C_TEXT, fontsize=8)

    ax.plot([r["true_x"] for r in rows], [r["true_y"] for r in rows],
            color=C_TRUE, lw=2, label="true path")
    seen = [r for r in rows if r["meas_found"]]
    ax.scatter([r["meas_x"] / POS_SCALE for r in seen], [r["meas_y"] / POS_SCALE for r in seen],
               s=8, color=C_MEAS, zorder=3, label="measurement (I2)")
    ax.plot([o["trk_x"] for o in outs], [o["trk_y"] for o in outs],
            color=C_TRACK, lw=2, label="track (I4)", zorder=4)
    # Coasting frames as hollow markers
    co = [o for o in outs if o["trk_state"] == COASTING]
    if co:
        ax.scatter([o["trk_x"] for o in co], [o["trk_y"] for o in co], s=14,
                   facecolor="white", edgecolor=C_TRACK, lw=1, zorder=5, label="coasting")
    # Predicted crossings over time, along the rod line
    pv = [o for o in outs if o["pred_valid"]]
    ax.scatter([p.rod_x] * len(pv), [o["pred_y"] for o in pv], marker="_", s=120,
               color=C_PRED, lw=1.5, zorder=5, label="predicted crossing")
    if cross:
        ax.scatter([p.rod_x], [cross[1]], marker="*", s=140, color=C_TEXT,
                   edgecolor="white", lw=1, zorder=6, label="true crossing")
    for o in outs:
        if o["evt_hit"]:
            ax.annotate("hit", (o["trk_x"], o["trk_y"]), xytext=(6, -10),
                        textcoords="offset points", color=C_TEXT, fontsize=8)
    ax.set_xlim(-5, IMG_W + 5)
    ax.set_ylim(IMG_H + 5, -5)      # y down, like the image
    ax.set_aspect("equal")
    ax.set_title(title, loc="left", color=C_TEXT)
    ax.set_xlabel("x (px)")
    ax.set_ylabel("y (px)")


def draw_error(ax, outs, cross):
    """Prediction error vs frame, with the tracker state as a strip underneath."""
    ax.axhspan(-2, 2, color="#2a78d6", alpha=0.08, lw=0)
    ax.axhline(0, color=C_GRID, lw=1)
    ax.text(0.995, 0.97, "±2 px requirement band", transform=ax.transAxes,
            ha="right", va="top", fontsize=8, color=C_MEAS)
    pv = [o for o in outs if o["pred_valid"]]
    if cross and pv:
        ax.plot([o["frame"] for o in pv], [o["pred_y"] - cross[1] for o in pv],
                color=C_PRED, lw=2, marker="o", ms=3)
    for o in outs:
        if o["evt_bounce"]:
            ax.axvline(o["frame"], color=C_MEAS, lw=0.8, ls=":")
        if o["evt_hit"]:
            ax.axvline(o["frame"], color=C_TEXT, lw=1, ls="--")
    ax.set_ylim(-20, 20)
    ax.set_ylabel("pred_y − true (px)")
    ax.set_xlabel("frame   (dotted = bounce, dashed = hit)")
    ax.grid(axis="y", color=C_GRID, lw=0.6)
    # State strip along the bottom
    for o in outs:
        ax.add_patch(Rectangle((o["frame"] - 0.5, -20), 1, 2.2,
                               color=STATE_COLORS[o["trk_state"]], lw=0))
    ax.set_xlim(-1, outs[-1]["frame"] + 1)
    ax.legend(handles=[Patch(color=STATE_COLORS[s], label=STATE_LABELS[s])
                       for s in (LOCKED, COASTING, SEARCHING)],
              loc="upper center", bbox_to_anchor=(0.5, -0.22), ncol=3, frameon=False,
              fontsize=8, title="tracker state (strip along the bottom)", title_fontsize=8)


def check(name, rows, outs, cross):
    """Return a list of (requirement, result string, pass/fail) for this scenario."""
    res = []
    if cross:
        # Error of the prediction 10 frames before the crossing (time to react)
        ref = cross[0] - 10
        pv = [o for o in outs if o["pred_valid"] and o["frame"] <= ref]
        if pv:
            err = abs(pv[-1]["pred_y"] - cross[1])
            res.append(("pred_y error 10 frames out", f"{err:.2f} px", err <= 2.0))
    if name == "hit":
        hit_f = next(o["frame"] for o in outs if o["evt_hit"])
        relock = next(o["frame"] for o in outs
                      if o["frame"] > hit_f and o["trk_state"] == LOCKED and o["pred_valid"])
        res.append(("frames to re-lock after hit", f"{relock - hit_f}", relock - hit_f <= 3))
    if name == "hidden40":
        lost = any(o["trk_state"] == SEARCHING for o in outs[1:])
        hidden = sum(1 for r in rows if not r["visible"])
        res.append((f"keeps ball through {hidden} hidden frames", "yes" if not lost else "no",
                    not lost))
    return res


def main():
    p = TrackParams()
    out_dir = os.path.join(ROOT, "plots")
    os.makedirs(out_dir, exist_ok=True)
    paths = sorted(glob.glob(os.path.join(ROOT, "vectors", "synth", "path_*.csv")))
    if not paths:
        raise SystemExit("No paths found. Run model/synth_paths.py first.")

    fig_all, axes_all = plt.subplots(2, 2, figsize=(13, 8.5))
    print(f"{'scenario':<10} {'requirement':<36} {'result':>8}  status")
    for i, path in enumerate(paths):
        name = os.path.basename(path)[5:-4]
        rows = read_csv(path)
        outs = run_path(rows, p)
        cross = true_crossing(rows, p.rod_x)

        fig, (ax1, ax2) = plt.subplots(2, 1, figsize=(9, 9),
                                       gridspec_kw=dict(height_ratios=[1.6, 1]))
        draw_table(ax1, rows, outs, p, cross, f"Scenario: {name}")
        ax1.legend(loc="upper center", bbox_to_anchor=(0.5, -0.12), ncol=4,
                   frameon=False, fontsize=8)
        draw_error(ax2, outs, cross)
        fig.tight_layout()
        fig.savefig(os.path.join(out_dir, f"{name}.png"), dpi=150)
        plt.close(fig)

        draw_table(axes_all.flat[i], rows, outs, p, cross, name)

        for req, val, ok in check(name, rows, outs, cross):
            print(f"{name:<10} {req:<36} {val:>8}  {'PASS' if ok else 'FAIL'}")

    handles, labels = axes_all.flat[0].get_legend_handles_labels()
    for ax in axes_all.flat[1:]:
        for h, l in zip(*ax.get_legend_handles_labels()):
            if l not in labels:
                handles.append(h)
                labels.append(l)
    fig_all.legend(handles, labels, loc="lower center", ncol=7, frameon=False)
    fig_all.suptitle("Float tracking model on synthetic paths", x=0.06, ha="left",
                     fontweight="bold", color=C_TEXT)
    fig_all.tight_layout(rect=(0, 0.04, 1, 0.97))
    fig_all.savefig(os.path.join(out_dir, "overview.png"), dpi=150)
    print(f"\nPlots written to {os.path.abspath(out_dir)}")


if __name__ == "__main__":
    main()
