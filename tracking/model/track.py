"""Ball tracking and prediction model (floating-point version).

This is the algorithm reference for rtl/track/ball_track.v. It works in
floating-point pixels so the algorithm can be checked on its own; the
integer version (bit-exact with the RTL, formats in docs/track_fixed_point.md)
follows the same structure step for step.

One call to Tracker.step() = one frame = one I2 measurement in, one I4 track
state + I3 window out.

Usage:  python model/track.py vectors/synth/path_straight.csv
"""

import math
import sys

from foos_params import (IMG_W, IMG_H, POS_SCALE, SEARCHING, LOCKED, COASTING,
                         STATE_NAMES, TrackParams)


def fold(y, top, bot):
    """Reflect y back between the walls, for any number of bounces."""
    span = bot - top
    if span <= 0:
        return top
    period = 2 * span
    u = (y - top) % period
    return top + (period - u if u > span else u)


class Tracker:
    def __init__(self, params=None):
        self.p = params or TrackParams()
        self.reset()

    def reset(self):
        self.state = SEARCHING
        self.x = self.y = self.vx = self.vy = 0.0
        self.coast = 0              # frames coasted since the last sighting
        self.acquiring = False      # 1 sighting so far, velocity not known yet
        self.prev_found = False     # was the ball found on the previous frame
        self.prev_mx = self.prev_my = 0.0

    def _bounce(self, y, vy):
        """Mirror y off a wall and flip vy. Returns (y, vy, bounced)."""
        top, bot = self.p.wall_top, self.p.wall_bot
        if y < top:
            return 2 * top - y, -vy, True
        if y > bot:
            return 2 * bot - y, -vy, True
        return y, vy, False

    def step(self, found, mx, my, frame=0):
        """Process one I2 measurement (mx, my in pixels). Returns a dict of I4 + I3."""
        p = self.p
        a, b = p.alpha / 256.0, p.beta / 256.0
        evt_bounce = evt_hit = False

        if self.state == SEARCHING:
            # 8. First sighting: start at the measurement with zero velocity
            if found:
                self.x, self.y = mx, my
                self.vx = self.vy = 0.0
                self.state = LOCKED
                self.acquiring = True
                self.coast = 0
        else:
            # 1. Predict one frame ahead
            xp, yp = self.x + self.vx, self.y + self.vy
            # 5. Wall bounce, applied to the prediction so the residual
            #    below compares like with like
            yp, self.vy, evt_bounce = self._bounce(yp, self.vy)

            if found:
                rx, ry = mx - xp, my - yp
                miss = max(abs(rx), abs(ry))   # Chebyshev distance: cheap in RTL

                if self.acquiring:
                    # Second sighting: velocity from the last two measurements
                    if self.prev_found:
                        self.vx, self.vy = mx - self.prev_mx, my - self.prev_my
                        self.acquiring = False
                    self.x, self.y = mx, my
                elif miss > p.hit_thresh:
                    # 3. Hit: jump to the measurement, restart velocity
                    evt_hit = True
                    self.x, self.y = mx, my
                    if self.prev_found:
                        self.vx, self.vy = mx - self.prev_mx, my - self.prev_my
                    else:
                        self.acquiring = True   # get velocity on the next frame
                else:
                    # 2. Alpha-beta filter
                    self.x = xp + a * rx
                    self.y = yp + a * ry
                    self.vx += b * rx
                    self.vy += b * ry
                # Keep the filtered position inside the walls
                self.y = min(max(self.y, p.wall_top), p.wall_bot)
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
        pred_valid, pred_y, pred_t = False, 0.0, 0.0
        if self.state != SEARCHING and not self.acquiring and self.vx != 0:
            dist = p.rod_x - self.x
            if dist * self.vx > 0:                      # moving toward the rod
                pred_t = dist / self.vx
                if pred_t <= p.pred_max_frames:
                    pred_y = fold(self.y + self.vy * pred_t, p.wall_top, p.wall_bot)
                    pred_valid = True

        # 7. Search window for the next frame
        win_all = self.state == SEARCHING
        if win_all:
            win = (0, IMG_W - 1, 0, IMG_H - 1)
        else:
            cx = self.x + self.vx
            cy = fold(self.y + self.vy, p.wall_top, p.wall_bot)
            half = p.win_half + p.coast_grow * self.coast
            win = (max(0, math.floor(cx - half)), min(IMG_W - 1, math.ceil(cx + half)),
                   max(0, math.floor(cy - half)), min(IMG_H - 1, math.ceil(cy + half)))

        return dict(
            frame=frame, trk_state=self.state,
            trk_x=self.x, trk_y=self.y, trk_vx=self.vx, trk_vy=self.vy,
            pred_valid=pred_valid, pred_y=pred_y,
            pred_frames=int(pred_t) if pred_valid else 0, pred_t=pred_t,
            evt_bounce=evt_bounce, evt_hit=evt_hit,
            win_x0=win[0], win_x1=win[1], win_y0=win[2], win_y1=win[3],
            win_all=win_all,
        )


def run_path(rows, params=None):
    """Run the tracker over rows from synth_paths.read_csv(). Returns a list of outputs."""
    trk = Tracker(params)
    return [trk.step(r["meas_found"], r["meas_x"] / POS_SCALE,
                     r["meas_y"] / POS_SCALE, r["frame"]) for r in rows]


def main():
    from synth_paths import read_csv
    rows = read_csv(sys.argv[1])
    print(f"{'frm':>4} {'state':<9} {'x':>7} {'y':>7} {'vx':>6} {'vy':>6} "
          f"{'pred_y':>7} {'pfrm':>4}  events")
    for o in run_path(rows):
        ev = ("B" if o["evt_bounce"] else "") + ("H" if o["evt_hit"] else "")
        pred = f"{o['pred_y']:7.1f} {o['pred_frames']:4d}" if o["pred_valid"] else f"{'-':>7} {'-':>4}"
        print(f"{o['frame']:4d} {STATE_NAMES[o['trk_state']]:<9} {o['trk_x']:7.1f} "
              f"{o['trk_y']:7.1f} {o['trk_vx']:6.2f} {o['trk_vy']:6.2f} {pred}  {ev}")


if __name__ == "__main__":
    main()
