"""Ball tracking and prediction model (integer version, bit-exact with the RTL).

Same algorithm and step order as track.py, but every value is an integer in
the fixed-point formats of docs/track_fixed_point.md. rtl/track/ball_track.v
must produce exactly these outputs; the cocotb testbench compares the two.

Internal formats:
    x, y, mx, my, walls, rod   px x 256, signed 19 bits
    vx, vy                     px/frame x 256, signed 16 bits
    rx, ry (residual)          px x 256, signed 20 bits

Rounding rules (must match the RTL):
    right shift of signed values -> floor  (Python >>, Verilog >>>)
    division                     -> truncate toward zero (magnitude divider)
    overflow                     -> saturate at the field limits

Usage:
    python model/track_int.py                      # all paths -> expected_*.csv
    python model/track_int.py vectors/synth/path_hit.csv   # print one path
"""

import csv
import glob
import os
import sys

from foos_params import (IMG_W, IMG_H, SEARCHING, LOCKED, COASTING,
                         STATE_NAMES, TrackParams)

FRAC = 8          # fraction bits inside the block (x 256)
IO_SHIFT = 4      # x 256 inside  <->  x 16 on the interfaces
FOLD_ITERS = 16   # fold loop limit (1 iteration per clock in the RTL)

# Port and internal widths
POS_W = 19        # internal position, signed
VEL_W = 16        # velocity, signed
OUT_POS_W = 14    # trk_x, trk_y, pred_y, unsigned
PRED_F_W = 12     # pred_frames, unsigned


def sat_s(v, bits):
    """Saturate v to a signed field of the given width."""
    lo, hi = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
    return max(lo, min(hi, v))


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


def div_trunc(a, b):
    """Unsigned shift-and-subtract divider: a, b >= 0, quotient truncated."""
    return a // b


def fold_int(y, top, bot):
    """Reflect y between the walls by adding/subtracting the period.

    Returns None if y is more than FOLD_ITERS periods away (prediction dropped).
    """
    span = bot - top
    if span <= 0:
        return top
    period = 2 * span
    u = y - top
    for _ in range(FOLD_ITERS):
        if u < 0:
            u += period
        elif u >= period:
            u -= period
        else:
            break
    if u < 0 or u >= period:
        return None
    return top + (period - u if u > span else u)


class TrackerInt:
    def __init__(self, params=None):
        self.p = params or TrackParams()
        self.reset()

    def reset(self):
        self.state = SEARCHING
        self.x = self.y = self.vx = self.vy = 0
        self.coast = 0
        self.acquiring = False
        self.prev_found = False
        self.prev_mx = self.prev_my = 0

    def _bounce(self, y, vy):
        """Mirror y off a wall (at most one bounce per frame) and flip vy."""
        top, bot = self.p.wall_top << FRAC, self.p.wall_bot << FRAC
        if y < top:
            return sat_s(2 * top - y, POS_W), sat_s(-vy, VEL_W), True
        if y > bot:
            return sat_s(2 * bot - y, POS_W), sat_s(-vy, VEL_W), True
        return y, vy, False

    def step(self, found, meas_x, meas_y, frame=0):
        """One I2 measurement (meas_x/y in px x 16). Returns a dict of I4 + I3 port values."""
        p = self.p
        top, bot = p.wall_top << FRAC, p.wall_bot << FRAC
        mx, my = meas_x << IO_SHIFT, meas_y << IO_SHIFT
        evt_bounce = evt_hit = False

        if self.state == SEARCHING:
            # 8. First sighting: start at the measurement with zero velocity
            if found:
                self.x, self.y = mx, my
                self.vx = self.vy = 0
                self.state = LOCKED
                self.acquiring = True
                self.coast = 0
        else:
            # 1. Predict one frame ahead
            xp = sat_s(self.x + self.vx, POS_W)
            yp = sat_s(self.y + self.vy, POS_W)
            # 5. Wall bounce on the prediction
            yp, self.vy, evt_bounce = self._bounce(yp, self.vy)

            if found:
                rx, ry = mx - xp, my - yp
                miss = max(abs(rx), abs(ry))

                if self.acquiring:
                    # Second sighting: velocity from the last two measurements
                    if self.prev_found:
                        self.vx = sat_s(mx - self.prev_mx, VEL_W)
                        self.vy = sat_s(my - self.prev_my, VEL_W)
                        self.acquiring = False
                    self.x, self.y = mx, my
                elif miss > (p.hit_thresh << FRAC):
                    # 3. Hit: jump to the measurement, restart velocity
                    evt_hit = True
                    self.x, self.y = mx, my
                    if self.prev_found:
                        self.vx = sat_s(mx - self.prev_mx, VEL_W)
                        self.vy = sat_s(my - self.prev_my, VEL_W)
                    else:
                        self.acquiring = True
                else:
                    # 2. Alpha-beta filter: gain x 256, so shift right by 8 after multiplying
                    self.x = sat_s(xp + ((p.alpha * rx) >> 8), POS_W)
                    self.y = sat_s(yp + ((p.alpha * ry) >> 8), POS_W)
                    self.vx = sat_s(self.vx + ((p.beta * rx) >> 8), VEL_W)
                    self.vy = sat_s(self.vy + ((p.beta * ry) >> 8), VEL_W)
                # Keep the filtered position inside the walls
                self.y = clamp(self.y, top, bot)
                self.state = LOCKED
                self.coast = 0
            else:
                # 4. Not found: coast on the prediction
                self.x, self.y = xp, yp
                self.coast += 1
                self.state = COASTING
                if self.coast > p.coast_max:
                    self.reset()

        # Remember this measurement for the next hit / acquisition
        self.prev_found = bool(found)
        if found:
            self.prev_mx, self.prev_my = mx, my

        # 6. Prediction at the defending rod
        pred_valid, pred_y, pred_frames = False, 0, 0
        if self.state != SEARCHING and not self.acquiring and self.vx != 0:
            dist = (p.rod_x << FRAC) - self.x
            if (dist > 0) == (self.vx > 0) and dist != 0:
                t_q4 = div_trunc(abs(dist) << 4, abs(self.vx))   # frames x 16
                pf = t_q4 >> 4
                if pf <= p.pred_max_frames:
                    y_unf = self.y + ((self.vy * t_q4) >> 4)
                    y_fold = fold_int(y_unf, top, bot)
                    if y_fold is not None:
                        pred_valid = True
                        pred_y = y_fold >> IO_SHIFT
                        pred_frames = pf

        # 7. Search window for the next frame
        win_all = self.state == SEARCHING
        if win_all:
            win = (0, IMG_W - 1, 0, IMG_H - 1)
        else:
            cx = self.x + self.vx
            cy, _, _ = self._bounce(self.y + self.vy, self.vy)
            half = p.win_half + p.coast_grow * self.coast
            # floor(c) - half .. ceil(c) + half, in whole pixels, clamped to the image
            win = (clamp((cx >> FRAC) - half, 0, IMG_W - 1),
                   clamp(((cx + 255) >> FRAC) + half, 0, IMG_W - 1),
                   clamp((cy >> FRAC) - half, 0, IMG_H - 1),
                   clamp(((cy + 255) >> FRAC) + half, 0, IMG_H - 1))

        # I4 outputs: positions back to x 16, clamped to the image
        return dict(
            trk_frame=frame & 0xFFFF,
            trk_state=self.state,
            trk_x=clamp(self.x >> IO_SHIFT, 0, (IMG_W - 1) << 4),
            trk_y=clamp(self.y >> IO_SHIFT, 0, (IMG_H - 1) << 4),
            trk_vx=self.vx, trk_vy=self.vy,
            pred_valid=int(pred_valid), pred_y=pred_y,
            pred_frames=min(pred_frames, (1 << PRED_F_W) - 1),
            evt_bounce=int(evt_bounce), evt_hit=int(evt_hit),
            win_x0=win[0], win_x1=win[1], win_y0=win[2], win_y1=win[3],
            win_all=int(win_all),
        )


def run_path(rows, params=None):
    """Run over rows from synth_paths.read_csv(). Returns raw port values per frame."""
    trk = TrackerInt(params)
    return [trk.step(r["meas_found"], r["meas_x"], r["meas_y"], r["frame"]) for r in rows]


def run_path_px(rows, params=None):
    """Same as run_path, converted to pixels with the field names track.py uses (for plots)."""
    outs = []
    for o in run_path(rows, params):
        outs.append(dict(
            frame=o["trk_frame"], trk_state=o["trk_state"],
            trk_x=o["trk_x"] / 16, trk_y=o["trk_y"] / 16,
            trk_vx=o["trk_vx"] / 256, trk_vy=o["trk_vy"] / 256,
            pred_valid=bool(o["pred_valid"]), pred_y=o["pred_y"] / 16,
            pred_frames=o["pred_frames"],
            evt_bounce=bool(o["evt_bounce"]), evt_hit=bool(o["evt_hit"]),
            win_x0=o["win_x0"], win_x1=o["win_x1"], win_y0=o["win_y0"], win_y1=o["win_y1"],
            win_all=bool(o["win_all"])))
    return outs


OUT_FIELDS = ["trk_frame", "trk_state", "trk_x", "trk_y", "trk_vx", "trk_vy",
              "pred_valid", "pred_y", "pred_frames", "evt_bounce", "evt_hit",
              "win_x0", "win_x1", "win_y0", "win_y1", "win_all"]


def write_expected(path_csv, out_csv, params=None):
    """Write the answer key the cocotb testbench checks ball_track.v against."""
    from synth_paths import read_csv
    outs = run_path(read_csv(path_csv), params)
    with open(out_csv, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=OUT_FIELDS)
        w.writeheader()
        w.writerows(outs)
    return len(outs)


def main():
    from synth_paths import read_csv
    if len(sys.argv) > 1:
        print(f"{'frm':>4} {'state':<9} {'trk_x':>6} {'trk_y':>6} {'vx':>6} {'vy':>6} "
              f"{'pred_y':>6} {'pfrm':>4}  events")
        for o in run_path(read_csv(sys.argv[1])):
            ev = ("B" if o["evt_bounce"] else "") + ("H" if o["evt_hit"] else "")
            pred = f"{o['pred_y']:6d} {o['pred_frames']:4d}" if o["pred_valid"] else f"{'-':>6} {'-':>4}"
            print(f"{o['trk_frame']:4d} {STATE_NAMES[o['trk_state']]:<9} {o['trk_x']:6d} "
                  f"{o['trk_y']:6d} {o['trk_vx']:6d} {o['trk_vy']:6d} {pred}  {ev}")
        return

    synth = os.path.join(os.path.dirname(__file__), "..", "vectors", "synth")
    for path in sorted(glob.glob(os.path.join(synth, "path_*.csv"))):
        name = os.path.basename(path)[5:-4]
        out = os.path.join(synth, f"expected_track_{name}.csv")
        n = write_expected(path, out)
        print(f"{out}: {n} frames")


if __name__ == "__main__":
    main()
