"""
foos_hud.py -- live stats on the display (FoosPGA), from the tracker's log

Used by `vision.py hud` (draws the stats panels) and `vision.py log` (saves
the last ~39 s of tracker frames to a CSV file). Nothing here needs root
except through vision.py's Regs.

HOW IT WORKS
  The FPGA writes one RECORD per tracker frame (~210 per second) into a ring
  of 8192 (track_log.v). Every ~0.1 s we read the records written since last
  time (LOG_HEAD / LOG_COUNT tell us which), feed them one by one to Stats,
  and redraw the text (only the characters that changed).

  Stats works on every frame, so nothing is missed between screen updates:
    - speed: the tracker's velocity (px/frame) x frames per second / pixels per metre
    - speed / max speed: the median of the last 3 believable speeds (the
      tracker has seen the ball at least 3 times in this track; its first
      speeds are rough), and the highest such median
    - a SHOT: the ball crosses the defended rod going toward the goal
        save: within 0.4 s it's seen in front of the rod again, going away
        goal: otherwise
    - prediction error of a shot: where the tracker said the ball would cross,
      LEAD frames before it did, against where it really crossed (the
      tracker's position at the rod: within 3 px of the truth in the tests)

The same records are what a replay will use: `vision.py log` saves them.
"""
import math
import time

LOG_SIZE = 8192
LOG_RADDR, LOG_DATA0, LOG_HEAD, LOG_COUNT = 0xA0, 0xA4, 0xB4, 0xB8
DISP_CTRL, HUD_ADDR, HUD_DATA = 0xBC, 0xC0, 0xC4
COLS, ROWS = 120, 33

# colours (hud_text.v palette)
WHITE, GREY, RED, GREEN, BLUE, YELLOW, CYAN, MAGENTA, ORANGE = 0, 1, 2, 3, 4, 5, 6, 7, 8
LGREEN, LBLUE, PINK, DGREY, LYELLOW, PURPLE = 9, 10, 11, 12, 13, 14


def s16(v):
    return v - 0x10000 if v & 0x8000 else v


def decode(w0, w1, w2, w3):
    """One log record (4 words) -> dict. Positions in px, speeds in px/frame."""
    return {
        "tx": (w0 & 0x3FFF) / 16.0,
        "ty": (w0 >> 14 & 0x3FFF) / 16.0,
        "state": w0 >> 28 & 3,                    # 0 search, 1 locked, 2 coasting
        "pred_ok": w0 >> 30 & 1,
        "found": w0 >> 31 & 1,
        "vx": s16(w1 & 0xFFFF) / 256.0,
        "vy": s16(w1 >> 16 & 0xFFFF) / 256.0,
        "pred_y": (w2 & 0x3FFF) / 16.0,
        "pred_n": w2 >> 14 & 0xFFF,
        "hit": w2 >> 26 & 1,
        "bounce": w2 >> 27 & 1,
        "k": w2 >> 28 & 0xF,
        "mx": (w3 & 0x3FFF) / 16.0,
        "my": (w3 >> 14 & 0x3FFF) / 16.0,
        "partial": w3 >> 28 & 1,
        "learning": w3 >> 29 & 1,
        "look": w3 >> 30 & 3,
    }


FIELDS = ["n", "found", "mx", "my", "partial", "look", "learning", "state", "tx", "ty",
          "vx", "vy", "k", "hit", "bounce", "pred_ok", "pred_y", "pred_n"]


# =============================================================================
# Reading the log
# =============================================================================
class LogReader:
    """Reads the records the FPGA wrote since the last call."""

    def __init__(self, regs):
        self.r = regs
        self.last = regs.rd(LOG_COUNT)      # start from now
        self.lost = 0                       # records we were too slow for

    def read_range(self, first, n):
        """n records starting at ring index `first` (oldest first).
        The read address is set again for EVERY record: LOG_RADDR is one register
        shared by every program reading the log (the HUD and `vision.py log/record`),
        so one reader must never rely on where another left it."""
        r = self.r
        out = []
        for i in range(n):
            r.wr(LOG_RADDR, (first + i) % LOG_SIZE)
            w = [r.rd(LOG_DATA0 + 4 * j) for j in range(4)]   # (reading word 0 steps on)
            out.append(decode(*w))
        return out

    def new_records(self):
        if self.r.rd(0x00) >> 13 & 1:       # someone is saving the log (frozen): keep out
            return []
        head = self.r.rd(LOG_HEAD) & 0x1FFF
        count = self.r.rd(LOG_COUNT)
        n = (count - self.last) & 0xFFFFFFFF
        if n == 0:
            return []
        if n > LOG_SIZE - 512:              # far behind: keep only the newest part
            self.lost += n - 2048
            n = 2048
        recs = self.read_range(head - n, n)
        self.last = count
        return recs

    def last_records(self, n):
        """The newest n records (for `vision.py log`)."""
        head = self.r.rd(LOG_HEAD) & 0x1FFF
        count = self.r.rd(LOG_COUNT)
        n = min(n, count, LOG_SIZE)
        return self.read_range(head - n, n)


# =============================================================================
# Stats
# =============================================================================
class Stats:
    LEAD = 5              # prediction error measured this many frames before the crossing
    ARM_PX = 20           # a new shot needs the ball this far in front of the rod first
    OUTCOME_FRAMES = 84   # look this long after a crossing for a save (0.4 s at 210 fps)
    MAX_K = 3             # speeds count once the tracker has seen the ball 3+ times,
    HOLD = 3              #   as the median of 3 frames in a row (one bad reading
                          #   can't show up or set a record)

    def __init__(self, rod_x, xwalls, fps=210.0, ppm_x=405.0, ppm_y=405.0):
        self.rod = rod_x
        self.right = 2 * rod_x > xwalls[0] + xwalls[1]    # defending the right goal?
        self.fps = fps
        self.ppm_x = ppm_x            # camera pixels per metre along the table
        self.ppm_y = ppm_y            #   and across it (the camera sees them differently)
        self.reset()

    def reset(self):
        self.hist = []                   # the last ~100 records
        self.n = 0                       # frames seen
        self.cur = None                  # newest record
        self.speed = 0.0                 # m/s, now
        self.max_speed = 0.0             # m/s, this session
        self.recent = []                 # the last few believable speeds
        self.shots = []                  # finished shots (dicts)
        self.pending = []                # shots still waiting for save / goal
        self.armed = False
        self.prev_front = None

    def mps(self, vx, vy):
        """speed in m/s from px/frame"""
        return math.hypot(vx / self.ppm_x, vy / self.ppm_y) * self.fps

    def cm_y(self, px):
        """a distance across the table (like a prediction error), px -> cm"""
        return px / self.ppm_y * 100

    def front(self, x):
        """+ px in front of the rod (the playfield side), - behind it"""
        return (self.rod - x) if self.right else (x - self.rod)

    def feed(self, r):
        r = dict(r)
        r["n"] = self.n
        self.n += 1
        self.cur = r
        self.hist.append(r)
        if len(self.hist) > 120:
            del self.hist[0]

        # speed now = the median of the last 3 believable speeds (one bad
        # reading can't show up); max speed = the highest of those
        tracking = r["state"] != 0
        v = self.mps(r["vx"], r["vy"])
        if tracking and r["k"] >= self.MAX_K:
            self.recent.append(v)
            if len(self.recent) > self.HOLD:
                del self.recent[0]
            srt = sorted(self.recent)
            if len(srt) == 1:
                self.speed = srt[0]                  # just after a hit: the only reading
            else:
                self.speed = srt[(len(srt) - 1) // 2]  # 2: the lower one, 3: the middle one
                self.max_speed = max(self.max_speed, self.speed)
        else:
            self.recent = []
            if not tracking:
                self.speed = 0.0

        # ---- shots: the tracked ball crossing the rod toward the goal ----
        d = self.front(r["tx"]) if tracking else None
        if d is not None and d > self.ARM_PX:
            self.armed = True
        if (self.armed and d is not None and self.prev_front is not None and
                self.prev_front > 0 >= d):
            self.armed = False
            self.pending.append(self._new_shot())
        self.prev_front = d

        # ---- save or goal? ----
        for s in list(self.pending):
            if (r["state"] == 1 and r["found"] and self.front(r["mx"]) > 15 and
                    (r["vx"] < 0 if self.right else r["vx"] > 0)):
                s["result"] = "save"
            elif self.n - s["n_cross"] > self.OUTCOME_FRAMES:
                s["result"] = "goal"
            if s["result"]:
                self.pending.remove(s)
                self.shots.append(s)

    def _new_shot(self):
        h = self.hist
        a, b = h[-2], h[-1]
        da, db = self.front(a["tx"]), self.front(b["tx"])
        t = da / (da - db) if da != db else 1.0
        n_cross = a["n"] + t
        y_trk = a["ty"] + t * (b["ty"] - a["ty"])

        # Where it really crossed: the tracker's own position at the rod. (The
        # ball is hidden under the goalie's mask there; in the tests this was
        # within 3 px of the truth, far better than fitting a line through
        # the last sightings, which a hit or bounce can throw off.)
        y_real = y_trk
        # top speed in the 10 frames before the crossing
        sp = [self.mps(q["vx"], q["vy"]) for q in h[-11:]
              if q["state"] != 0 and q["k"] >= 2]
        # the prediction LEAD frames before
        lead_rec = None
        for q in h:
            if q["n"] <= n_cross - self.LEAD:
                lead_rec = q
        # Only score it if the camera saw the ball AFTER that prediction was
        # made: if the ball was hidden under rods the whole time, the tracker
        # just followed its own prediction and the "error" would always be 0.
        seen_after = lead_rec is not None and any(
            q["found"] and lead_rec["n"] < q["n"] <= b["n"] for q in h)
        pred_err = None
        if lead_rec is not None and lead_rec["pred_ok"] and seen_after:
            pred_err = lead_rec["pred_y"] - y_real
        first_pred = next((n_cross - q["n"] for q in h if q["pred_ok"] and q["n"] > n_cross - 60),
                          None)
        return {"n_cross": n_cross, "y": y_real, "y_trk": y_trk, "speed": max(sp) if sp else 0.0,
                "pred_err": pred_err, "first_pred": first_pred, "result": None}

    # summaries
    def counts(self):
        saves = sum(1 for s in self.shots if s["result"] == "save")
        return len(self.shots) + len(self.pending), saves, len(self.shots) - saves

    def accuracy(self):
        e = [abs(s["pred_err"]) for s in self.shots if s["pred_err"] is not None]
        if not e:
            return None, None
        within = 100.0 * sum(1 for v in e if self.cm_y(v) <= 2.0) / len(e)
        return sum(e) / len(e), within


# =============================================================================
# The screen
# =============================================================================
class Screen:
    """A 120 x 33 text grid; write() only sends the cells that changed."""

    def __init__(self, regs):
        self.r = regs
        self.shown = [None] * (COLS * ROWS)
        self.want = [0] * (COLS * ROWS)

    def clear(self):
        self.want = [0] * (COLS * ROWS)

    def text(self, row, col, s, colour=WHITE, box=False):
        for i, ch in enumerate(s):
            c = col + i
            if 0 <= c < COLS and 0 <= row < ROWS:
                o = ord(ch) if 32 <= ord(ch) < 128 else 63
                self.want[row * COLS + c] = (box << 12) | (colour << 8) | o

    def write(self):
        """Send the changed cells (runs of changed cells use HUD_ADDR's auto-step)."""
        i, n = 0, COLS * ROWS
        sent = 0
        while i < n:
            if self.want[i] == self.shown[i]:
                i += 1
                continue
            self.r.wr(HUD_ADDR, i)
            while i < n and self.want[i] != self.shown[i]:
                self.r.wr(HUD_DATA, self.want[i])
                self.shown[i] = self.want[i]
                i += 1
                sent += 1
        return sent

    def blank_all(self):
        self.r.wr(HUD_ADDR, 0)
        for _ in range(COLS * ROWS):
            self.r.wr(HUD_DATA, 0)
        self.shown = [0] * (COLS * ROWS)


def speed_text(mps, units):
    if units == "kmh":
        return f"{mps * 3.6:5.1f} km/h"
    if units == "mps":
        return f"{mps:5.1f} m/s"
    return f"{mps * 2.23694:5.1f} mph"


def layout(scr, st, units, fps, lost=0):
    """Fill the screen from the stats. The camera picture covers columns
    20..99, rows 5..29; the left panel is columns 0..19, the right 100..119."""
    scr.clear()
    r = st.cur or {}
    state = ["SEARCH", "LOCKED", "COAST", "?"][r.get("state", 0)]
    scol = {"SEARCH": GREY, "LOCKED": GREEN, "COAST": YELLOW}.get(state, GREY)
    # top band
    scr.text(1, 20, "FoosPGA", WHITE)
    scr.text(1, 29, "ball tracking + goalie prediction", GREY)
    scr.text(1, 80, f"{fps:5.0f} fps", GREY)
    scr.text(1, 92, state, scol)
    if r.get("learning"):
        scr.text(2, 20, "learning the empty table...", YELLOW)

    # ---- left panel: the ball now ----
    L = 1
    scr.text(5, L, "BALL", CYAN)
    scr.text(7, L, "speed", GREY)
    scr.text(8, L, speed_text(st.speed, units), YELLOW)
    scr.text(10, L, "max speed", GREY)
    scr.text(11, L, speed_text(st.max_speed, units), ORANGE)
    if r.get("state", 0) != 0:
        scr.text(13, L, f"x {r['tx']:5.1f}  y {r['ty']:5.1f}", GREY)
        k = r.get("k", 0)
        scr.text(14, L, "speed known" if k >= 2 else "finding speed",
                 LGREEN if k >= 5 else (YELLOW if k >= 2 else GREY))

    scr.text(17, L, "PREDICTION", MAGENTA)
    if r.get("pred_ok"):
        ms = r["pred_n"] / max(fps, 1) * 1000
        scr.text(19, L, "crosses rod at", GREY)
        scr.text(20, L, f"y = {r['pred_y']:5.1f}", MAGENTA)
        scr.text(21, L, f"in {ms:4.0f} ms", MAGENTA)
        scr.text(22, L, "sure" if r["k"] >= 5 else "rough (early)",
                 LGREEN if r["k"] >= 5 else YELLOW)
    else:
        scr.text(19, L, "-", GREY)

    # ---- right panel: shots ----
    R = 101
    shots, saves, goals = st.counts()
    scr.text(5, R, "SHOTS", CYAN)
    scr.text(7, R, f"shots   {shots:5d}", WHITE)
    scr.text(8, R, f"saves   {saves:5d}", GREEN)
    scr.text(9, R, f"goals   {goals:5d}", RED)
    if st.shots:
        s = st.shots[-1]
        scr.text(11, R, "LAST SHOT", CYAN)
        scr.text(12, R, speed_text(s["speed"], units), ORANGE)
        scr.text(13, R, s["result"].upper(), GREEN if s["result"] == "save" else RED)
        if s["pred_err"] is not None:
            cm = st.cm_y(abs(s["pred_err"]))
            scr.text(14, R, f"pred off {cm:4.1f} cm", LGREEN if cm <= 2 else YELLOW)
            scr.text(15, R, f"({st.LEAD} frames before)", GREY)
        else:
            scr.text(14, R, "pred not checked", GREY)
            scr.text(15, R, "(ball hidden)", GREY)
        fastest = max(st.shots, key=lambda q: q["speed"])
        scr.text(17, R, "FASTEST", CYAN)
        scr.text(18, R, speed_text(fastest["speed"], units), ORANGE)
    avg, within = st.accuracy()
    if avg is not None:
        scr.text(20, R, "PREDICTION", MAGENTA)
        scr.text(21, R, f"avg off {st.cm_y(avg):5.1f} cm", WHITE)
        scr.text(22, R, f"<= 2 cm {within:5.0f} %", LGREEN)

    # bottom band: legend
    scr.text(31, 20, "green +", GREEN)
    scr.text(31, 28, "ball", GREY)
    scr.text(31, 34, "orange", ORANGE)
    scr.text(31, 41, "trail", GREY)
    scr.text(31, 48, "magenta", MAGENTA)
    scr.text(31, 56, "predicted path, box = goalie target", GREY)
    if lost:
        scr.text(32, 20, f"(stats skipped {lost} frames: system busy)", DGREY)


def scale(walls, xwalls, crop, table_cm, ball_cm=3.5):
    """Camera pixels per metre along (x) and across (y) the table.
    The end/side walls are where the ball's CENTRE stops, so the distance
    between them is the playfield minus one ball."""
    length, width = table_cm
    x0, x1 = xwalls
    if x1 - x0 >= 600 or x1 <= x0:             # end walls not set: use the crop
        x0, x1 = crop[0], crop[1]
        ppm_x = (x1 - x0) / (length / 100.0)
    else:
        ppm_x = (x1 - x0) / ((length - ball_cm) / 100.0)
    ppm_y = (walls[1] - walls[0]) / ((width - ball_cm) / 100.0)
    return ppm_x, ppm_y


def run_hud(r, settings, units="mph", table_cm=(120.0, 68.0), lead=5, keep=False, rate=10.0):
    """The HUD loop: read new log records, update the stats, redraw. Ctrl+C stops."""
    # Stop cleanly (clearing the text) on Ctrl+C AND on kill / SIGTERM, which is
    # how run_demo.sh stops it. (A program started in the background by a
    # script starts with Ctrl+C ignored, so set it back explicitly.)
    import signal

    def stop(signum, frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGINT, stop)
    signal.signal(signal.SIGTERM, stop)

    ppm_x, ppm_y = scale(settings["walls"], settings["xwalls"], settings["crop"], table_cm)
    st = Stats(settings["rod"], settings["xwalls"], 210.0, ppm_x, ppm_y)
    st.LEAD = lead
    log = LogReader(r)
    scr = Screen(r)
    scr.blank_all()
    fps, t_fps, c_fps = 210.0, time.time(), r.rd(LOG_COUNT)
    print(f"HUD running: {ppm_x:.0f} px/m along the table, {ppm_y:.0f} px/m across, "
          f"speeds in {units}. Ctrl+C to stop.")
    try:
        while True:
            t0 = time.time()
            # frames per second, from how fast records arrive (over ~1 s)
            if t0 - t_fps >= 1.0:
                c = r.rd(LOG_COUNT)
                f = ((c - c_fps) & 0xFFFFFFFF) / (t0 - t_fps)
                if f > 1:
                    fps = 0.7 * fps + 0.3 * f
                t_fps, c_fps = t0, c
            st.fps = fps
            for rec in log.new_records():
                st.feed(rec)
            layout(scr, st, units, fps, log.lost)
            scr.write()
            time.sleep(max(0.0, 1.0 / rate - (time.time() - t0)))
    except KeyboardInterrupt:
        pass
    finally:
        if not keep:
            scr.blank_all()
        shots, saves, goals = st.counts()
        print(f"\n{shots} shots ({saves} saves, {goals} goals), max speed "
              f"{speed_text(st.max_speed, units).strip()}")


def save_log(r, path, seconds=None, fps=210.0, settings=None):
    """Save the newest records (all 8192 = ~39 s by default) to a CSV, plus the
    settings next to it (path + .json) -- what a replay or an analysis needs."""
    n = LOG_SIZE if seconds is None else int(seconds * fps)
    ctrl = r.rd(0x00)
    r.wr(0x00, ctrl | 1 << 13)                    # freeze the log while reading
    time.sleep(0.2)                               # let a running HUD finish its read
    try:
        recs = LogReader(r).last_records(n)
    finally:
        r.wr(0x00, ctrl & ~(1 << 13) & ~(1 << 16))
    with open(path, "w") as f:
        f.write(",".join(FIELDS) + "\n")
        for i, q in enumerate(recs):
            q["n"] = i
            f.write(",".join(str(q[k]) for k in FIELDS) + "\n")
    if settings is not None:
        import json
        with open(path + ".json", "w") as f:
            json.dump(dict(settings, fps=fps, records=len(recs)), f, indent=1)
    return len(recs)
