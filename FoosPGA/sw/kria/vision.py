#!/usr/bin/env python3
"""
vision.py -- set up and watch the FPGA ball tracker (vision_tracker_0)

Talks to the vision_regs registers at 0xB003_0000 through /dev/mem (so: sudo).
Register map: see vision_regs.v.

FIRST TIME ON A TABLE
    sudo python3 vision.py load table_from_photos.json   # starting point (crop, walls,
                                                         # slanted rod masks) measured
                                                         # from photos of the table
    sudo python3 vision.py learn                 # table EMPTY, hands off
    (check the dashed cyan mask lines sit over the rods on the display; if the
     camera moved: sudo python3 vision.py rods --apply  and SLIDE every rod)
    sudo python3 vision.py save table.json       # keep these settings
    sudo python3 vision.py watch                 # roll the ball

AFTER A REBOOT / NEW BITSTREAM
    sudo python3 vision.py load table.json
    sudo python3 vision.py learn

COMMANDS
    status                      settings + one reading (the default)
    watch [--hz 10]             one line per reading until Ctrl+C
                                (a * after the pixel count: the ball touches a rod mask;
                                 k = sightings in this track, 1 = speed not known yet;
                                 HIT / bnc = hit or wall bounce this frame)
    learn                       learn a new background (empty table!)
    set key=value ...           change settings, any of:
        thresh=25               how much a pixel must change (0..255)
        mode=diff|bright        background subtraction / old brightness test
        brightonly=1|0          count only pixels BRIGHTER than the background (1)
        autorelearn=1|0         re-learn by itself after a big lighting change (1)
        rescue=0|1              when the tracker loses the ball, jump to the best
                                ball-like thing anywhere (0: off is better in tests)
        showmasks=1|0           draw the rod masks on the display (dashed cyan)
        crop=x0:x1,y0:y1        playfield in camera pixels
        min=100 max=600         blob size limits (pixels); try min=70 if the ball is dim
        area=160                expected ball area (pixels, pi * r^2; measured 160)
        alpha=128 beta=32       tracker filter gains (x 256)
        rod=555                 x of the defending rod (prediction + display line)
        hit=12                  residual (px) that counts as a hit
        walls=70:312            rows the ball CENTER can reach (top:bottom)
        xwalls=106:578          columns the ball CENTER can reach (end walls, left:right)
        win=24                  search window half-size (px)
        coast=15                frames to coast before giving up
    mask list | clear           show / remove all rod masks
    mask N x0:x1[:slope]        set mask N (0..7): columns x0..x1 at the TOP of the
                                picture, leaning slope px per 256 rows (e.g. -10)
    mask off N                  switch mask N off
    rods [--seconds 4] [--apply] [--hw 11]
                                find slanted rod masks: SLIDE every rod when told
                                (masks are each rod +/- hw px, leaning with the rod)
    snap file.pgm               save a camera frame (to read off coordinates)
    save file.json | load file.json
    hud [--units mph|kmh|mps] [--table 120x68] [--keep]
                                live stats on the display (speed, max speed, shots,
                                saves / goals, prediction error) until Ctrl+C.
                                --table = the PLAYFIELD's length x width in cm
                                (measure it: speeds and cm depend on it)
    grabtest                    how fast camera frames can be copied out (for the replay plan)
    log file.csv [--seconds 39] save the tracker's last frames (up to ~39 s) to a CSV
                                (+ file.csv.json with the settings): for replays
                                and for checking the tracker afterwards
    record NAME [--seconds 30]  play for --seconds while camera frames are copied out
                                as fast as Linux can, then save the tracker log too:
                                NAME.csv (+ .json), NAME_frames.bin (raw 640x400 frames),
                                NAME_frames.csv (which log record each frame belongs to).
                                For replay_video.py --frames NAME_frames.bin

    display extras (set): path=1|0 (predicted path) text=1|0 (stats text)
                          blend=1|0 (path mixed with the picture, or solid)
"""

import argparse
import ctypes
import json
import mmap
import os
import sys
import time

BASE = 0xB0030000

# settings registers
CTRL, CROP_X, CROP_Y, BLOB, BALL = 0x00, 0x04, 0x08, 0x0C, 0x10
TRK_GAIN, TRK_ROD, TRK_WALL, TRK_WIN, TRK_XWALL = 0x20, 0x24, 0x28, 0x2C, 0x30
MASK0 = 0x40                      # MASK0..7 = 0x40..0x5C
# status registers
DET_POS, DET_INFO, TRK_POS, TRK_VEL, TRK_PRED, FRAME, ID = 0x80, 0x84, 0x88, 0x8C, 0x90, 0x94, 0x98
TRK_INFO = 0x9C
ID_VALUE = 0x56495336             # "VIS6"
ID_V5    = 0x56495335             # "VIS5" (no track log / path / text: no hud, no log)
ID_V4    = 0x56495334             # "VIS4" (no end walls / rescue switch / TRK_INFO)
ID_OLD   = 0x56495332             # "VIS2" (v2/v3 bitstreams: no slopes / new switches)
SLOPE0 = 0x60                     # MASK0..7 slope = 0x60..0x7C
DISP_CTRL = 0xBC                  # v6: [0] predicted path [1] text [2] blend the path

LOOK = {0: "search", 1: "seed", 2: "window", 3: "?"}
STATE = {0: "SEARCH", 1: "LOCKED", 2: "COAST", 3: "?"}

# frame grabbing (frame_to_bram, same as kv260Frames.py)
FRAME_GPIO = 0xB0020000
FRAME_BRAM = 0xB0040000
W, H = 640, 400


# =============================================================================
# Register access: one 32-bit read or write at a time (ctypes, NOT struct:
# struct can split an access into smaller ones, which AXI peripherals hate)
# =============================================================================
class Regs:
    def __init__(self, base, size=0x1000):
        fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
        self.mm = mmap.mmap(fd, size, mmap.MAP_SHARED,
                            mmap.PROT_READ | mmap.PROT_WRITE, offset=base)
        os.close(fd)

    def rd(self, off):
        return ctypes.c_uint32.from_buffer(self.mm, off).value

    def wr(self, off, value):
        ctypes.c_uint32.from_buffer(self.mm, off).value = value & 0xFFFFFFFF

    # two 10-bit fields: [9:0] and [25:16]
    def wr_pair(self, off, lo, hi):
        self.wr(off, ((hi & 0x3FF) << 16) | (lo & 0x3FF))

    def rd_pair(self, off):
        v = self.rd(off)
        return v & 0x3FF, (v >> 16) & 0x3FF


def s16(v):
    return v - 0x10000 if v & 0x8000 else v


# =============================================================================
# Reading the status
# =============================================================================
def reading(r):
    pos, info, tp, tv, pr, fr, ti = (r.rd(a) for a in (DET_POS, DET_INFO, TRK_POS, TRK_VEL, TRK_PRED,
                                                        FRAME, TRK_INFO))
    return {
        "det_frame": fr & 0xFFFF,
        "found":     bool(pos >> 30 & 1),
        "bg_ready":  bool(pos >> 31 & 1),
        "mx":        (pos & 0x3FFF) / 16.0,
        "my":        (pos >> 16 & 0x3FFF) / 16.0,
        "n":         info & 0xFFF,
        "look":      LOOK[info >> 12 & 3],
        "learning":  bool(info >> 14 & 1),
        "seed":      bool(info >> 15 & 1),
        "best":      info >> 16 & 0x7FF,
        "partial":   bool(info >> 27 & 1),
        "state":     STATE[tp >> 30 & 3],
        "tx":        (tp & 0x3FFF) / 16.0,
        "ty":        (tp >> 16 & 0x3FFF) / 16.0,
        "vx":        s16(tv & 0xFFFF) / 256.0,
        "vy":        s16(tv >> 16 & 0xFFFF) / 256.0,
        "pred_ok":   bool(pr >> 15 & 1),
        "pred_y":    (pr & 0x3FFF) / 16.0,
        "pred_n":    pr >> 16 & 0xFFF,
        "hit":       bool(pr >> 29 & 1),
        "bounce":    bool(pr >> 28 & 1),
        "k":         ti & 0xF,            # sightings in this track (1 = speed not known yet)
        "gap":       ti >> 4 & 0x1F,      # frames since the last sighting
    }


def line(s, fps=None):
    out = f"det #{s['det_frame']:5d} {s['look']:6s} "
    if not s["bg_ready"]:
        out += "NO BACKGROUND (run: vision.py learn)    "
    elif s["found"]:
        out += f"ball ({s['mx']:6.1f},{s['my']:6.1f}) {s['n']:4d}px{'*' if s['partial'] else ' '} "
    else:
        out += f"no ball       {s['n']:4d}px changed  "
    out += f"| {s['state']:6s}"
    if s["state"] != "SEARCH":
        out += f" ({s['tx']:6.1f},{s['ty']:6.1f}) v({s['vx']:+5.1f},{s['vy']:+5.1f}) k{s['k']}"
        out += " HIT" if s["hit"] else (" bnc" if s["bounce"] else "    ")
        if s["pred_ok"]:
            out += f"  rod y {s['pred_y']:5.1f} in {s['pred_n']} fr"
    if fps is not None:
        out += f"  [{fps:5.0f} fps]"
    return out


# =============================================================================
# Settings
# =============================================================================
def get_settings(r):
    ctrl = r.rd(CTRL)
    gain, rod, win = r.rd(TRK_GAIN), r.rd(TRK_ROD), r.rd(TRK_WIN)
    masks = []
    for i in range(8):
        m = r.rd(MASK0 + 4 * i)
        if m >> 31 & 1:
            sl = r.rd(SLOPE0 + 4 * i) & 0xFF
            masks.append([m & 0x3FF, m >> 16 & 0x3FF, sl - 256 if sl & 0x80 else sl])
    return {
        "thresh": ctrl & 0xFF,
        "mode":   "bright" if ctrl >> 8 & 1 else "diff",
        "showmasks": ctrl >> 9 & 1,
        "brightonly": ctrl >> 10 & 1,
        "autorelearn": ctrl >> 11 & 1,
        "rescue": ctrl >> 12 & 1,
        "crop":   list(r.rd_pair(CROP_X) + r.rd_pair(CROP_Y)),
        "min":    r.rd_pair(BLOB)[0],
        "max":    r.rd_pair(BLOB)[1],
        "area":   r.rd(BALL) & 0x3FF,
        "alpha":  gain & 0xFF,
        "beta":   gain >> 8 & 0xFF,
        "rod":    rod & 0x3FF,
        "hit":    rod >> 16 & 0xFF,
        "walls":  list(r.rd_pair(TRK_WALL)),
        "xwalls": list(r.rd_pair(TRK_XWALL)),
        "win":    win & 0xFF,
        "coast":  win >> 8 & 0xFF,
        "masks":  masks,
        "path":   r.rd(DISP_CTRL) & 1,
        "text":   r.rd(DISP_CTRL) >> 1 & 1,
        "blend":  r.rd(DISP_CTRL) >> 2 & 1,
    }


def apply_settings(r, s):
    """s: dict like get_settings() returns; missing keys are left alone."""
    if any(k in s for k in ("thresh", "mode", "showmasks", "brightonly", "autorelearn", "rescue")):
        ctrl = r.rd(CTRL)
        thr = int(s.get("thresh", ctrl & 0xFF))
        bright = s.get("mode", "bright" if ctrl >> 8 & 1 else "diff") == "bright"
        show = int(s.get("showmasks", ctrl >> 9 & 1)) & 1
        bonly = int(s.get("brightonly", ctrl >> 10 & 1)) & 1
        auto = int(s.get("autorelearn", ctrl >> 11 & 1)) & 1
        resc = int(s.get("rescue", ctrl >> 12 & 1)) & 1
        r.wr(CTRL, resc << 12 | auto << 11 | bonly << 10 | show << 9 | int(bright) << 8 | (thr & 0xFF))
        # (learn bit = 0)
    if "crop" in s:
        x0, x1, y0, y1 = s["crop"]
        r.wr_pair(CROP_X, x0, x1)
        r.wr_pair(CROP_Y, y0, y1)
    if "min" in s or "max" in s:
        lo, hi = r.rd_pair(BLOB)
        r.wr_pair(BLOB, int(s.get("min", lo)), int(s.get("max", hi)))
    if "area" in s:
        r.wr(BALL, int(s["area"]) & 0x3FF)
    if "alpha" in s or "beta" in s:
        g = r.rd(TRK_GAIN)
        r.wr(TRK_GAIN, (int(s.get("beta", g >> 8 & 0xFF)) & 0xFF) << 8 | (int(s.get("alpha", g & 0xFF)) & 0xFF))
    if "rod" in s or "hit" in s:
        v = r.rd(TRK_ROD)
        r.wr(TRK_ROD, (int(s.get("hit", v >> 16 & 0xFF)) & 0xFF) << 16 | (int(s.get("rod", v & 0x3FF)) & 0x3FF))
    if "walls" in s:
        r.wr_pair(TRK_WALL, *s["walls"])
    if "xwalls" in s:
        r.wr_pair(TRK_XWALL, *s["xwalls"])
    if "win" in s or "coast" in s:
        v = r.rd(TRK_WIN)
        r.wr(TRK_WIN, (int(s.get("coast", v >> 8 & 0xFF)) & 0xFF) << 8 | (int(s.get("win", v & 0xFF)) & 0xFF))
    if "masks" in s:
        set_masks(r, s["masks"])
    if any(k in s for k in ("path", "text", "blend")):
        d = r.rd(DISP_CTRL)
        path = int(s.get("path", d & 1)) & 1
        text = int(s.get("text", d >> 1 & 1)) & 1
        blend = int(s.get("blend", d >> 2 & 1)) & 1
        r.wr(DISP_CTRL, blend << 2 | text << 1 | path)


def set_mask(r, i, x0, x1, slope=0):
    r.wr(MASK0 + 4 * i, 1 << 31 | (x1 & 0x3FF) << 16 | (x0 & 0x3FF))
    r.wr(SLOPE0 + 4 * i, slope & 0xFF)


def set_masks(r, strips):
    """strips: [[x0, x1], ...] or [[x0, x1, slope], ...] (edges at the top row)"""
    if len(strips) > 8:
        print(f"only 8 masks fit; keeping the first 8 of {len(strips)}")
    for i in range(8):
        if i < len(strips):
            m = strips[i]
            set_mask(r, i, int(m[0]), int(m[1]), int(m[2]) if len(m) > 2 else 0)
        else:
            r.wr(MASK0 + 4 * i, 0)
            r.wr(SLOPE0 + 4 * i, 0)


def parse_pair(text):
    a, b = text.split(":")
    return [int(a), int(b)]


def parse_set(items):
    s = {}
    for it in items:
        if "=" not in it:
            sys.exit(f"bad setting '{it}' (want key=value)")
        k, v = it.split("=", 1)
        if k == "crop":
            xs, ys = v.split(",")
            s["crop"] = parse_pair(xs) + parse_pair(ys)
        elif k in ("walls", "xwalls"):
            s[k] = parse_pair(v)
        elif k == "mode":
            if v not in ("diff", "bright"):
                sys.exit("mode is diff or bright")
            s["mode"] = v
        elif k in ("thresh", "min", "max", "area", "alpha", "beta", "rod", "hit", "win", "coast", "showmasks",
                   "brightonly", "autorelearn", "rescue", "path", "text", "blend"):
            s[k] = int(v, 0)
        else:
            sys.exit(f"unknown setting '{k}'")
    return s


def show_settings(r):
    s = get_settings(r)
    print(f"  detect : mode {s['mode']}, thresh {s['thresh']}, crop x {s['crop'][0]}..{s['crop'][1]} "
          f"y {s['crop'][2]}..{s['crop'][3]}, blob {s['min']}..{s['max']} px, ball area {s['area']}")
    print(f"           brighter-only {'on' if s['brightonly'] else 'off'}, "
          f"auto re-learn {'on' if s['autorelearn'] else 'off'}, "
          f"rescue {'on' if s['rescue'] else 'off'}")
    print(f"  track  : alpha {s['alpha']}/256, beta {s['beta']}/256, rod x {s['rod']}, hit {s['hit']} px, "
          f"walls {s['walls'][0]}..{s['walls'][1]}, end walls {s['xwalls'][0]}..{s['xwalls'][1]}, "
          f"window +/-{s['win']}, coast {s['coast']} frames")
    print("  masks  : " + (", ".join(f"{m[0]}..{m[1]}" + (f" ({m[2]:+d}/256)" if m[2] else "")
                                     for m in s["masks"]) or "none")
          + ("   (shown on the display)" if s["showmasks"] else "   (hidden: set showmasks=1)"))


# =============================================================================
# Frames from frame_to_bram (for 'rods' and 'snap')
# =============================================================================
class FrameGrab:
    def __init__(self):
        import numpy as np
        self.np = np
        self.gpio = Regs(FRAME_GPIO)
        self.bram = Regs(FRAME_BRAM, 0x40000)
        self.gpio.wr(0x00, 0)

    def _wait(self, want, timeout):
        t = time.time() + timeout
        while (self.gpio.rd(0x08) & 1) != want:
            if time.time() > t:
                return False
        return True

    def grab(self):
        self.gpio.wr(0x00, 1)                              # ask for a frame
        if not self._wait(1, 0.5):
            self.gpio.wr(0x00, 0)
            raise RuntimeError("frame_to_bram didn't answer (camera streaming?)")
        img = self.np.frombuffer(self.bram.mm, self.np.uint8, count=W * H).reshape(H, W).copy()
        self.gpio.wr(0x00, 0)                              # release
        self._wait(0, 0.1)
        return img


def cmd_snap(path):
    img = FrameGrab().grab()
    with open(path, "wb") as f:
        f.write(b"P5\n%d %d\n255\n" % (W, H))
        f.write(img.tobytes())
    print(f"saved {path} ({W} x {H}); pixel coordinates in it = camera coordinates")


def cmd_record(r, name, seconds, settings):
    """Copy camera frames out for `seconds` while the game is played, then save
    the tracker log for the same time. Each saved frame is tagged with the
    tracker's frame count (LOG_COUNT) read right after the copy, so the replay
    can put every frame under the right log record."""
    import numpy as np
    import foos_hud as hud
    seconds = min(seconds, 38.0)                       # the log only holds ~39 s
    g = FrameGrab()
    cap = int(seconds * 80) + 10                       # room for up to 80 frames/s
    frames = np.empty((cap, H, W), np.uint8)
    counts, times = [], []
    print(f"recording {seconds:.0f} s -- play now! (Ctrl+C stops early)")
    t0 = time.time()
    try:
        while time.time() - t0 < seconds and len(counts) < cap:
            frames[len(counts)] = g.grab()
            counts.append(r.rd(hud.LOG_COUNT))
            times.append(time.time() - t0)
    except KeyboardInterrupt:
        pass
    n = len(counts)
    dt = times[-1] if n > 1 else 1.0
    print(f"{n} frames in {dt:.1f} s = {n / dt:.1f} frames/s copied out")

    # the tracker log, frozen so it lines up with LOG_COUNT
    ctrl = r.rd(CTRL)
    r.wr(CTRL, ctrl | 1 << 13)
    time.sleep(0.2)                                    # let a running HUD finish its read
    try:
        count_end = r.rd(hud.LOG_COUNT)
        nrec = min(hud.LOG_SIZE, int((time.time() - t0 + 1.0) * 210), count_end)
        recs = hud.LogReader(r).last_records(nrec)
    finally:
        r.wr(CTRL, ctrl & ~(1 << 13) & ~(1 << 16))
    first = count_end - len(recs)                      # LOG_COUNT of record 0
    fps = (counts[-1] - counts[0]) / (times[-1] - times[0]) if n > 1 else 210.0   # real camera rate
    with open(name + ".csv", "w") as f:
        f.write(",".join(hud.FIELDS) + "\n")
        for i, q in enumerate(recs):
            q["n"] = i
            f.write(",".join(str(q[k]) for k in hud.FIELDS) + "\n")
    with open(name + ".csv.json", "w") as f:
        json.dump(dict(settings, fps=round(fps, 1), records=len(recs)), f, indent=1)
    frames[:n].tofile(name + "_frames.bin")
    with open(name + "_frames.csv", "w") as f:
        f.write("frame,log_index,t\n")
        for k in range(n):
            f.write(f"{k},{(counts[k] - 1) - first},{times[k]:.4f}\n")
    print(f"camera: {fps:.0f} frames/s (saved in {name}.csv.json for speeds and times)")
    print(f"saved {name}.csv ({len(recs)} log records), {name}_frames.bin ({n} frames, "
          f"{n * W * H / 1e6:.0f} MB) and {name}_frames.csv")


def find_rods(np, still, act, crop, guesses=None):
    """Rods = long straight edges crossing the whole table (found in the still
    picture). With guesses [(x at the top row, lean), ...] (the current masks)
    each rod is searched for near its guess -- reliable. Without, the whole
    table is searched and moving players decide -- check the result by eye.
    Returns [(x at the top row, lean px per 256 rows), ...] (up to 8)."""
    x0, x1, y0, y1 = crop
    img = still.astype(np.float32)
    gx = np.zeros_like(img)
    gx[:, 1:-1] = np.abs(img[:, 2:] - img[:, :-2])          # left-right brightness steps
    band_h = 24
    bands = range(y0 + 4, y1 - band_h, band_h)
    # 1. candidate rods: the guesses, or columns with steps in most rows
    if guesses:
        cands = [(xt, lean) for xt, lean in guesses]
    else:
        prof = np.median(gx[y0:y1], axis=0)
        prof[:x0] = 0; prof[x1:] = 0
        cands = []
        p = prof.copy()
        for _ in range(16):
            c = int(p.argmax())
            if p[c] <= 0:
                break
            cands.append((c, 0))
            p[max(0, c - 18):c + 19] = 0
    # 2. fit each candidate: in each band of rows, the middle of the two strongest
    #    steps near it (a rod has an edge on each side), then a straight line
    rods = []
    for c0, lean0 in cands:
        ys, xs = [], []
        for yb in bands:
            prof_b = gx[yb:yb + band_h].mean(axis=0)
            c = int(round(c0 + lean0 * (yb + band_h / 2.0) / 256.0))   # guess at this band
            lo, hi = max(0, c - 14), min(W, c + 15)
            seg = prof_b[lo:hi]
            i = np.argsort(seg)[-2:]
            if abs(int(i[0]) - int(i[1])) <= 8 and seg[i].min() > 6:
                ys.append(yb + band_h / 2.0)
                xs.append(lo + i.mean())
        if len(ys) < 4:
            if guesses:
                rods.append((float(c0), float(lean0), 0.0, 0.0))   # keep the guess
            continue
        ys, xs = np.array(ys), np.array(xs)
        a, cc = np.polyfit(ys, xs, 1)
        keep = np.abs(xs - (a * ys + cc)) < 3
        if keep.sum() < 4:
            if guesses:
                rods.append((float(c0), float(lean0), 0.0, 0.0))   # keep the guess
            continue
        a, cc = np.polyfit(ys[keep], xs[keep], 1)
        quality = keep.sum() / float(len(list(bands)))
        # moving players next to it?
        rr = np.arange(y0, y1)
        xc = np.round(a * rr + cc).astype(int)
        move = sum(act[y, max(0, x - 12):x + 13].sum() for y, x in zip(rr, xc))
        rods.append((cc, a * 256.0, quality, move))
    if guesses:
        return [(int(round(c)), int(round(l))) for c, l, q, mv in rods]
    # 3. keep 8: real rods cross the whole table AND have players moving
    rods.sort(key=lambda t: -(t[2] * (1.0 + t[3] / (1.0 + max(m for *_, m in rods)))) if rods else 0)
    out = []
    for cc, lean, q, mv in rods:
        if all(abs(cc - o[0]) > 30 for o in out):
            out.append((cc, lean))
        if len(out) == 8:
            break
    return sorted((int(round(c)), int(round(l))) for c, l in out)


def cmd_rods(r, seconds, apply, thresh, hw):
    """Slanted rod masks: each rod found in the picture, +/- hw pixels."""
    g = FrameGrab()
    np = g.np
    crop = get_settings(r)["crop"]
    x0, x1, y0, y1 = crop
    print("Hands off the rods for a moment...")
    time.sleep(1.0)
    still = np.median(np.stack([g.grab() for _ in range(7)]), axis=0).astype(np.int16)
    print(f"Now SLIDE every rod back and forth (don't spin them), for {seconds:g} s. Go!")
    act = np.zeros((H, W))
    n = 0
    t_end = time.time() + seconds
    while time.time() < t_end:
        act += (g.grab().astype(np.int16) - still) > thresh      # brighter only
        n += 1
    print(f"done ({n} frames)")
    act[:y0] = 0; act[y1 + 1:] = 0; act[:, :x0] = 0; act[:, x1 + 1:] = 0
    current = [((m[0] + m[1]) // 2, m[2]) for m in get_settings(r)["masks"]]
    if current:
        print(f"refining the {len(current)} masks that are set now (each rod searched within +/-14 px)")
    else:
        print("no masks set yet: searching the whole table -- CHECK THE RESULT on the display "
              "(or start from: vision.py load table_from_photos.json)")
    rods = find_rods(np, still, act, crop, current or None)
    masks = [[xt - hw, xt + hw, lean] for xt, lean in rods]
    print(f"rod masks (+/-{hw} px around each rod; x at the top row, lean per 256 rows):")
    for m in masks:
        print(f"   {m[0]:3d}..{m[1]:3d}  lean {m[2]:+d}")
    if len(masks) < 8:
        print(f"only found {len(masks)} rods -- is the crop window right (vision.py set crop=...)?")
    if apply:
        set_masks(r, masks)
        print("applied -- check the dashed cyan lines sit over the rods. "
              "Remember: vision.py save table.json")
    else:
        print("not applied (add --apply)")


# =============================================================================
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base", type=lambda s: int(s, 0), default=BASE)
    ap.add_argument("--hz", type=float, default=10.0, help="watch: readings per second")
    ap.add_argument("--seconds", type=float, default=4.0, help="rods: how long to move the rods")
    ap.add_argument("--apply", action="store_true", help="rods: write the masks it finds")
    ap.add_argument("--rod-thresh", type=int, default=30, help="rods: change threshold")
    ap.add_argument("--hw", type=int, default=11, help="rods: mask half-width in px (default 11)")
    ap.add_argument("--units", default="mph", choices=["mph", "kmh", "mps"], help="hud: speed units")
    ap.add_argument("--table", default="120x68",
                    help="hud: playfield length x width in cm (default 120x68 -- measure yours)")
    ap.add_argument("--lead", type=int, default=5,
                    help="hud: prediction error is measured this many frames before the crossing")
    ap.add_argument("--keep", action="store_true", help="hud: leave the text on the screen at the end")
    ap.add_argument("cmd", nargs="?", default="status")
    ap.add_argument("args", nargs="*")
    a = ap.parse_args()

    r = Regs(a.base)
    ident = r.rd(ID)
    if ident == ID_V5 and a.cmd in ("hud", "log"):
        sys.exit("this bitstream is vision tracker v5 (VIS5): it has no track log -- "
                 "build and load the v6 bitstream for hud / log")
    if ident == ID_V5:
        print("note: this bitstream is vision tracker v5 (VIS5): no hud / log / path, "
              "and path/text/blend do nothing on it")
    elif ident == ID_OLD:
        print("note: this bitstream is the older vision tracker (VIS2): mask slopes, "
              "brightonly, autorelearn, xwalls and rescue do nothing on it")
    elif ident == ID_V4:
        print("note: this bitstream is vision tracker v4 (VIS4): xwalls and rescue do nothing "
              "on it, and k / * in 'watch' read as 0")
    elif ident != ID_VALUE:
        sys.exit(f"ID register = 0x{ident:08X}, expected 0x{ID_VALUE:08X}: "
                 f"wrong address or the bitstream doesn't have vision_tracker")

    if a.cmd == "status":
        show_settings(r)
        print("  now    : " + line(reading(r)))

    elif a.cmd == "watch":
        last_f, last_t = None, None
        try:
            while True:
                s = reading(r)
                now = time.time()
                fps = None
                if last_f is not None:
                    fps = ((s["det_frame"] - last_f) & 0xFFFF) / (now - last_t)
                last_f, last_t = s["det_frame"], now
                print(line(s, fps), flush=True)
                time.sleep(1.0 / a.hz)
        except KeyboardInterrupt:
            pass

    elif a.cmd == "learn":
        print("learning the background -- the table must be EMPTY (no ball, hands off)")
        r.wr(CTRL, r.rd(CTRL) | 1 << 16)
        t = time.time() + 3.0
        time.sleep(0.05)
        while time.time() < t:
            s = reading(r)
            if s["bg_ready"] and not s["learning"]:
                print("done")
                return
            time.sleep(0.01)
        sys.exit("timed out -- is the camera streaming? (vision.py watch: does det # count up?)")

    elif a.cmd == "set":
        apply_settings(r, parse_set(a.args))
        show_settings(r)

    elif a.cmd == "mask":
        if not a.args or a.args[0] == "list":
            pass                                           # just show them
        elif a.args[0] == "clear":
            set_masks(r, [])
        elif a.args[0] == "off":
            i = int(a.args[1])
            r.wr(MASK0 + 4 * i, r.rd(MASK0 + 4 * i) & 0x7FFFFFFF)
        else:
            i = int(a.args[0])
            parts = [int(v) for v in a.args[1].split(":")]
            set_mask(r, i, parts[0], parts[1], parts[2] if len(parts) > 2 else 0)
        for i in range(8):
            m = r.rd(MASK0 + 4 * i)
            sl = r.rd(SLOPE0 + 4 * i) & 0xFF
            sl = sl - 256 if sl & 0x80 else sl
            state = "on " if m >> 31 & 1 else "off"
            print(f"  mask {i}: {state} {m & 0x3FF:3d}..{m >> 16 & 0x3FF:3d}  lean {sl:+d}/256 rows")

    elif a.cmd == "rods":
        cmd_rods(r, a.seconds, a.apply, a.rod_thresh, a.hw)

    elif a.cmd == "snap":
        cmd_snap(a.args[0] if a.args else "frame.pgm")

    elif a.cmd == "save":
        path = a.args[0] if a.args else "table.json"
        with open(path, "w") as f:
            json.dump(get_settings(r), f, indent=1)
        print(f"saved {path}")

    elif a.cmd == "hud":
        import foos_hud
        try:
            length, width = (float(v) for v in a.table.lower().split("x"))
        except ValueError:
            sys.exit("--table is LENGTHxWIDTH in cm, e.g. 120x68")
        foos_hud.run_hud(r, get_settings(r), a.units, (length, width), a.lead, a.keep)

    elif a.cmd == "log":
        import foos_hud
        path = a.args[0] if a.args else "track_log.csv"
        secs = a.seconds if "--seconds" in sys.argv else None
        n = foos_hud.save_log(r, path, secs, settings=get_settings(r))
        print(f"saved {n} frames to {path} (+ {path}.json with the settings)")

    elif a.cmd == "record":
        cmd_record(r, a.args[0] if a.args else "game",
                   a.seconds if "--seconds" in sys.argv else 30.0, get_settings(r))

    elif a.cmd == "grabtest":
        # how fast Linux can copy camera frames out (decides how a video replay works)
        g = FrameGrab()
        g.grab()
        t = time.time()
        n = 60
        for _ in range(n):
            g.grab()
        dt = time.time() - t
        print(f"{n} frames in {dt:.2f} s = {n / dt:.1f} frames/s ({n * W * H / dt / 1e6:.1f} MB/s)")
        print("(a video replay needs about 30 frames/s of this while the game is on)")

    elif a.cmd == "load":
        path = a.args[0] if a.args else "table.json"
        with open(path) as f:
            apply_settings(r, json.load(f))
        show_settings(r)
        print("(learn a background if you haven't since power-up: vision.py learn)")

    else:
        sys.exit(f"unknown command '{a.cmd}' (see vision.py -h)")


if __name__ == "__main__":
    main()
