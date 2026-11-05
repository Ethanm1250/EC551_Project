"""
kv260_view_tracker.py

view_tracker.py for the KV260. Same tracker (tracker.py), same drawing
(view_tracker.render), but:
  - frames come from the FPGA through kv260Frames.FrameGrabber
  - the "window" is a live web page, because the Kria has no screen

    sudo python3 kv260_view_tracker.py --ball-radius 9
    python3 kv260_view_tracker.py --fake                  # no hardware

  then on the laptop:
    ssh -L 8080:localhost:8080 <user>@<kria-ip>           # keep it open
    open http://localhost:8080

Keys on the page are the same as view_tracker: b = learn background (clear the
table first), r = reset, m = mask view. The thresh slider works live. The
final detector and tracker configs are printed when you stop it (Ctrl+C).

Threads:
    grabber thread   FPGA handshake + BRAM copy   (kv260Frames)
    tracking thread  trk.update() on EVERY frame, in order
    render thread    render() + JPEG at --display-fps, so drawing never slows tracking
    web threads      one per browser connection
"""

import argparse
import collections
import math
import threading
import time
import types
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

import cv2
import numpy as np

from kv260Frames import FakeSource, FpgaSource, FrameGrabber, parse_crop
from tracker import (BallDetector, BallTracker, DetectorConfig, TrackerConfig,
                     SEARCH, TENTATIVE, TRACK, COAST)
from view_tracker import learn_background, render


class LaneDetector(BallDetector):
    """
    BallDetector with extra, STRICT checks used only while the tracker is
    looking for a NEW ball (SEARCH / TENTATIVE). Once it is tracking the real
    ball (TRACK / COAST), the checks are off, so the ball can still be
    followed under a rod, next to a player, or while pinned.

    Players and rod glints are white and ball-sized, and they show up in diff
    mode whenever a rod moves. The strict checks throw out a blob if:

      1. lanes:     its centre is within lane_half px of a rod
                    (heads and glints always sit on a rod line, and the rods
                    never move sideways in the image)
      2. max_fill:  it fills its bounding box too completely
                    (a ball-sized disc fills ~0.86 of its box after the
                    speckle filter; a player's square foot fills ~1.0)
      3. isolation: other changed pixels sit right next to it
                    (a foot is always attached to the player's body; a free
                    ball has a clean dark ring around it in the mask)

    The detection itself is the same as BallDetector.detect (tracker.py),
    repeated here so the checks can see each blob's box and its neighbours.
    lanes = x positions of the rods in the (cropped, rotated) frame.
    """

    def __init__(self, cfg, lanes=None, lane_half=8, max_fill=1.0,
                 isolation=0, max_neighbours=0.1, diff_sign="abs"):
        super().__init__(cfg)
        self.diff_sign = diff_sign                # "abs", "brighter" or "darker" (diff mode)
        rim = max(1, isolation // 2)              # the ball's own soft edge, in px
        self._rim_kernel = np.ones((2 * rim + 1, 2 * rim + 1), np.uint8)
        self.lanes = list(lanes or [])
        self.lane_half = lane_half
        self.max_fill = max_fill                # 1.0 = check off
        self.isolation = isolation              # ring width in px, 0 = check off
        self.max_neighbours = max_neighbours    # allowed neighbour pixels, as a fraction of the blob area
        self.exclude = True                     # set by the tracking loop each frame

    def on_lane(self, x):
        return any(abs(x - lx) <= self.lane_half for lx in self.lanes)

    def detect(self, gray, roi=None):
        c = self.cfg
        if roi is None:
            x0 = y0 = 0
            sub = gray
        else:
            x0, y0, x1, y1 = roi
            sub = gray[y0:y1, x0:x1]

        # ---- same mask as BallDetector.detect ----
        if c.mode == "diff":
            if self.background is None:
                raise RuntimeError("diff mode needs learn_background() first")
            bg = self.background if roi is None else self.background[y0:y1, x0:x1]
            # How much each pixel changed. 'brighter' only counts pixels that got
            # BRIGHTER than the background: a white ball always does, while the
            # ghost of a player who moved away makes the frame darker.
            if self.diff_sign == "brighter":
                diff = cv2.subtract(sub, bg)          # saturates at 0
            elif self.diff_sign == "darker":
                diff = cv2.subtract(bg, sub)
            else:
                diff = cv2.absdiff(sub, bg)
        elif c.mode == "bright":
            diff = sub
        elif c.mode == "dark":
            diff = cv2.bitwise_not(sub)
        else:
            raise ValueError(f"unknown detector mode {c.mode!r}")
        if c.mode == "dark":                       # same as tracker.py: pixel <= thresh
            thresh = 255 - c.thresh                # (for the faint isolation mask below)
            _, mask = cv2.threshold(sub, c.thresh, 255, cv2.THRESH_BINARY_INV)
        else:
            thresh = c.thresh
            _, mask = cv2.threshold(diff, thresh, 255, cv2.THRESH_BINARY)
        if self._kernel is not None:
            mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, self._kernel)

        n, labels, stats, cents = cv2.connectedComponentsWithStats(mask, connectivity=8)
        hh, ww = mask.shape
        faint = None                                   # made only if the isolation check needs it
        out = []
        for i in range(1, n):
            x, y, w, h, area = stats[i]
            # ---- same checks as BallDetector.detect ----
            if not (c.min_area <= area <= c.max_area):
                continue
            fill = area / float(w * h)
            if fill < c.min_fill:
                continue
            if max(w, h) / float(min(w, h)) > c.max_aspect:
                continue
            cx, cy = float(cents[i, 0]) + x0, float(cents[i, 1]) + y0

            # ---- strict checks, only while looking for a new ball ----
            if self.exclude:
                if self.lanes and self.on_lane(cx):
                    continue                                   # 1. on a rod
                if fill > self.max_fill:
                    continue                                   # 2. too square
                if self.isolation > 0:                         # 3. attached to something
                    # Look for ANY change around the blob, at half the threshold:
                    # a fading or faint player body still counts, a clean table doesn't.
                    if faint is None:
                        faint = diff > (thresh // 2)
                    # The ball's own soft rim (blur, motion smear) is faint change
                    # too, so ignore everything within `rim` px of the blob and
                    # only count what lies further out, where a body would be.
                    m = self.isolation
                    ys = slice(max(0, y - m), min(hh, y + h + m))
                    xs = slice(max(0, x - m), min(ww, x + w + m))
                    own = (labels[ys, xs] == i).astype(np.uint8)
                    own = cv2.dilate(own, self._rim_kernel)
                    others = np.count_nonzero(faint[ys, xs] & (own == 0))
                    if others > self.max_neighbours * area:
                        continue
            out.append((cx, cy, int(area)))
        return out

    def toggle_lane(self, x):
        """Add a lane at x, or remove the lane that is already there."""
        near = [lx for lx in self.lanes if abs(lx - x) <= self.lane_half]
        if near:
            self.lanes = [lx for lx in self.lanes if lx not in near]
        else:
            self.lanes = sorted(self.lanes + [int(x)])   # new list: safe for other threads

    def rods_arg(self):
        return "--rods " + ",".join(str(x) for x in self.lanes) if self.lanes else "(no rods set)"


def draw_lanes(img, det, scale):
    """Faint purple bands over the rod lanes (drawn on the display picture only)."""
    if not det.lanes:
        return img
    over = img.copy()
    for lx in det.lanes:
        x0 = int((lx - det.lane_half) * scale)
        x1 = int((lx + det.lane_half + 1) * scale)
        cv2.rectangle(over, (x0, 0), (x1, img.shape[0]), (200, 60, 200), -1)
    return cv2.addWeighted(over, 0.18, img, 0.82, 0)


class RotatedSource:
    """
    Wraps a frame source and turns every frame by 90/180/270 degrees
    (clockwise) BEFORE tracking, so the tracker, the drawing and the text
    are all upright. Positions (and --bounds) are then in the rotated picture.
    """

    TURN = {90: cv2.ROTATE_90_CLOCKWISE, 180: cv2.ROTATE_180,
            270: cv2.ROTATE_90_COUNTERCLOCKWISE}

    def __init__(self, src, degrees):
        self.src = src
        self.code = self.TURN[degrees]
        self.w, self.h = (src.h, src.w) if degrees in (90, 270) else (src.w, src.h)

    def grab(self):
        gray, stamp = self.src.grab()
        return cv2.rotate(gray, self.code), stamp

    def close(self):
        self.src.close()


class Live:
    """Everything the threads share."""

    def __init__(self):
        self.lock = threading.Lock()
        self.cond = threading.Condition(self.lock)
        self.snap = None              # latest state for the render thread
        self.jpeg = None              # latest rendered picture
        self.jpeg_id = 0
        self.commands = collections.deque()   # keys pressed on the web page
        self.running = True


# ============================================================================
# Tracking thread: the same loop as view_tracker.main(), minus the window
# ============================================================================

class AdaptiveBackground:
    """
    Keeps det.background up to date during play.

    The background from 'b' is a single snapshot. During play, players come
    to rest in new positions and the table/camera shift a little, and every
    one of those changes shows up in the diff mask forever. Here each new
    frame is blended slowly into the background (a running average with a
    time constant of `tau` seconds), so anything that STAYS put for a few
    seconds fades out of the mask by itself.

    The area around the tracked ball is NOT blended in, so a ball that stops
    while being tracked does not fade away.
    """

    def __init__(self, tau, protect_px):
        self.tau = tau                    # seconds; 0 = off
        self.protect_px = protect_px      # radius kept out of the update around the ball
        self.acc = None                   # float32 running average
        self.src = None                   # the det.background we last wrote (to notice a new 'b')
        self.last_stamp = None

    def update(self, det, gray, stamp, ball_xy):
        if self.tau <= 0 or det.background is None:
            return
        if det.background is not self.src or self.acc is None:
            self.acc = det.background.astype(np.float32)   # new 'b' (or first frame): start from it
            self.last_stamp = stamp
        dt = min(max(stamp - self.last_stamp, 0.0), 0.2)
        self.last_stamp = stamp
        alpha = min(1.0, dt / self.tau)
        mask = None
        if ball_xy is not None:                            # don't blend the ball in
            mask = np.full(gray.shape, 255, np.uint8)
            cv2.circle(mask, (int(round(ball_xy[0])), int(round(ball_xy[1]))),
                       int(self.protect_px), 0, -1)
        cv2.accumulateWeighted(gray, self.acc, alpha, mask)
        self.src = self.acc.astype(np.uint8)
        det.background = self.src


def tracking_loop(grabber, det, trk, live, args):
    trail = collections.deque(maxlen=args.trail)
    proc = collections.deque(maxlen=400)
    last_gray, last_state, show_mask = None, None, False
    stuck_since = None            # when the track started sitting still on a rod lane
    adapt = AdaptiveBackground(args.bg_adapt, protect_px=4 * args.ball_radius + 10)

    while live.running:
        # keys from the web page
        while live.commands:
            k = live.commands.popleft()
            if k == "b":
                learn_background(grabber, det)
                trk.reset()
                trail.clear()
            elif k == "r":
                trk.reset()
                trail.clear()
            elif k == "m":
                show_mask = not show_mask

        ready = det.cfg.mode != "diff" or det.background is not None
        for _seq, stamp, gray in grabber.wait_frames(0.05):
            last_gray = gray
            if not ready:
                continue
            t0 = time.perf_counter()
            # Ignore blobs on rods while looking for a new ball; allow them once
            # the real ball is being tracked (or always, with --lanes-always).
            det.exclude = args.lanes_always or trk.state in (SEARCH, TENTATIVE)
            last_state = trk.update(gray, stamp)
            proc.append((time.perf_counter() - t0) * 1000.0)

            # Stuck on a rod? A track that sits nearly still on a rod lane for
            # longer than --lane-stuck seconds is almost always a player head
            # or a glint the tracker slid onto. Drop it; the new search
            # ignores the lanes, so it can't grab the same thing again.
            st = last_state
            if (det.lanes and args.lane_stuck > 0 and st.state in (TRACK, COAST)
                    and st.x is not None and det.on_lane(st.x)
                    and math.hypot(st.vx, st.vy) < args.lane_stuck_speed):
                if stuck_since is None:
                    stuck_since = stamp
                elif stamp - stuck_since > args.lane_stuck:
                    trk.reset()
                    trail.clear()
                    stuck_since = None
            else:
                stuck_since = None

            # Slowly absorb whatever stays put (resting players, table shift)
            # into the background, except around the ball being tracked.
            ball_xy = ((last_state.x, last_state.y)
                       if trk.state in (TENTATIVE, TRACK, COAST) and last_state.x is not None else None)
            adapt.update(det, gray, stamp, ball_xy)

            if last_state.state == SEARCH:
                trail.clear()
            elif last_state.x is not None:
                trail.append((last_state.x, last_state.y))
            if args.log_file:
                s = last_state
                args.log_file.write(f"{stamp:.6f},{s.state},{s.x},{s.y},{s.vx},{s.vy},{int(s.measured)}\n")

        if last_gray is None:
            continue

        # A frozen copy of what render() reads from the tracker, so the render
        # thread never sees the tracker half-way through an update.
        ahead = trk.lookahead(0.020)
        view = types.SimpleNamespace(last_roi=trk.last_roi, last_cands=list(trk.last_cands),
                                     cfg=trk.cfg, lookahead=lambda _sec, a=ahead: a)
        with grabber.lock:
            iv = list(grabber.live_intervals)
            dropped = grabber.dropped
        info = {"cam_fps": 1000.0 / np.mean(iv) if iv else 0.0,
                "proc_ms": float(np.mean(proc)) if proc else 0.0,
                "dropped": dropped}
        with live.lock:
            live.snap = (last_gray, last_state, view, list(trail), info, show_mask, ready)


# ============================================================================
# Render thread: draw + JPEG at display_fps
# ============================================================================

def render_loop(det, grabber, live, args):
    period = 1.0 / args.display_fps
    while live.running:
        t0 = time.monotonic()
        with live.lock:
            snap = live.snap
        if snap is not None:
            gray, s, view, trail, info, show_mask, ready = snap
            img = render(gray, s, view, det, trail, info, args.scale, show_mask, ready)
            img = draw_lanes(img, det, args.scale)
            if grabber.error:
                cv2.putText(img, "FPGA: " + grabber.error[:60], (8, 80),
                            cv2.FONT_HERSHEY_SIMPLEX, 0.5, (60, 60, 255), 1, cv2.LINE_AA)
            ok, jpg = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, args.jpeg_quality])
            if ok:
                with live.cond:
                    live.jpeg = jpg.tobytes()
                    live.jpeg_id += 1
                    live.cond.notify_all()
        time.sleep(max(0.0, period - (time.monotonic() - t0)))


# ============================================================================
# Web page
# ============================================================================

PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FoosPGA Tracker</title>
<style>
  :root { --bg:#101214; --panel:#1a1d21; --line:#2b3036; --text:#e7eaee; --muted:#8c95a0; }
  body { margin:0; background:var(--bg); color:var(--text);
         font:14px/1.45 system-ui,-apple-system,"Segoe UI",sans-serif; }
  main { max-width:1300px; margin:0 auto; padding:16px; }
  h1 { font-size:18px; font-weight:600; margin:0 0 12px; }
  img { width:100%; height:auto; max-height:78vh; object-fit:contain; display:block; background:#000;
        border:1px solid var(--line); border-radius:6px; image-rendering:pixelated; }
  .bar { display:flex; flex-wrap:wrap; gap:10px 18px; align-items:center; margin-top:12px;
         background:var(--panel); border:1px solid var(--line); border-radius:6px; padding:10px 12px; }
  label { display:flex; align-items:center; gap:8px; color:var(--muted); }
  input[type=range] { width:200px; }
  button { background:#2a3038; color:var(--text); border:1px solid #3a414b; border-radius:5px;
           padding:6px 10px; font:inherit; cursor:pointer; }
  button:hover { background:#343b45; }
  kbd { font:12px ui-monospace,monospace; border:1px solid #3a414b; border-radius:3px; padding:0 4px; }
</style></head>
<body><main>
  <h1>FoosPGA tracker &middot; KV260</h1>
  <img id="v" src="/stream" alt="live tracker view" style="cursor:crosshair">
  <div class="bar">
    <button data-k="b"><kbd>b</kbd> learn background</button>
    <button data-k="r"><kbd>r</kbd> reset tracker</button>
    <button data-k="m"><kbd>m</kbd> mask view</button>
    <label>thresh <input id="t" type="range" min="0" max="255" value="__THRESH__">
      <output id="tv">__THRESH__</output></label>
    <span style="color:var(--muted)">mode: __MODE__</span>
  </div>
  <div class="bar">
    <span style="color:var(--muted)">Rod lanes: click on a rod in the picture to add a lane, click it again to remove it.</span>
    <button id="clear">clear lanes</button>
    <code id="rods">__RODS__</code>
  </div>
</main>
<script>
  const send = (k) => fetch("/cmd?k=" + k);
  document.querySelectorAll("button[data-k]").forEach(b => b.onclick = () => send(b.dataset.k));
  document.addEventListener("keydown", e => { if ("brm".includes(e.key)) send(e.key); });
  const t = document.getElementById("t"), tv = document.getElementById("tv");
  t.oninput = () => { tv.textContent = t.value; fetch("/set?thresh=" + t.value); };

  // Click -> frame x. The picture is FW x FH frame pixels drawn SCALE times
  // bigger, then fitted into the <img> box (object-fit: contain).
  const FW = __FW__, FH = __FH__, SCALE = __SCALE__;
  const v = document.getElementById("v"), rods = document.getElementById("rods");
  v.addEventListener("click", (e) => {
    const r = v.getBoundingClientRect();
    const nw = FW * SCALE, nh = FH * SCALE;
    const s = Math.min(r.width / nw, r.height / nh);
    const ox = (r.width - nw * s) / 2;
    const px = (e.clientX - r.left - ox) / s;          // in rendered pixels
    if (px < 0 || px >= nw) return;
    fetch("/rod?x=" + Math.round(px / SCALE)).then(r => r.text()).then(t => rods.textContent = t);
  });
  document.getElementById("clear").onclick = () =>
    fetch("/rod?clear=1").then(r => r.text()).then(t => rods.textContent = t);
</script></body></html>"""


def make_handler(live, det, args):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def small(self, body, ctype):
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            url = urlparse(self.path)
            q = parse_qs(url.query)
            if url.path == "/":
                page = (PAGE.replace("__THRESH__", str(det.cfg.thresh))
                            .replace("__MODE__", det.cfg.mode)
                            .replace("__RODS__", det.rods_arg())
                            .replace("__FW__", str(args.frame_w))
                            .replace("__FH__", str(args.frame_h))
                            .replace("__SCALE__", str(args.scale)))
                self.small(page.encode(), "text/html; charset=utf-8")
            elif url.path == "/rod":
                if "clear" in q:
                    det.lanes = []
                elif "x" in q:
                    det.toggle_lane(int(q["x"][0]))
                print("rod lanes:", det.rods_arg())
                self.small(det.rods_arg().encode(), "text/plain")
            elif url.path == "/cmd":
                k = q.get("k", [""])[0]
                if k in ("b", "r", "m"):
                    live.commands.append(k)
                self.small(b"ok", "text/plain")
            elif url.path == "/set":
                if "thresh" in q:
                    det.cfg.thresh = max(0, min(255, int(q["thresh"][0])))
                self.small(b"ok", "text/plain")
            elif url.path == "/snapshot.jpg":
                with live.lock:
                    jpg = live.jpeg
                if jpg:
                    self.small(jpg, "image/jpeg")
                else:
                    self.send_error(503)
            elif url.path == "/stream":
                self.stream()
            else:
                self.send_error(404)

        def stream(self):
            # MJPEG: one long response, each part is a new JPEG. Browsers show
            # it in a plain <img> tag.
            self.send_response(200)
            self.send_header("Content-Type", "multipart/x-mixed-replace; boundary=frame")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            last = 0
            try:
                while live.running:
                    with live.cond:
                        live.cond.wait_for(lambda: live.jpeg_id != last, timeout=1.0)
                        jpg, last = live.jpeg, live.jpeg_id
                    if jpg is None:
                        continue
                    self.wfile.write(b"--frame\r\nContent-Type: image/jpeg\r\n"
                                     b"Content-Length: %d\r\n\r\n" % len(jpg))
                    self.wfile.write(jpg)
                    self.wfile.write(b"\r\n")
            except (BrokenPipeError, ConnectionResetError):
                pass                     # browser tab closed

    return Handler


# ============================================================================
# main
# ============================================================================

def main():
    ap = argparse.ArgumentParser(description="Live tracker viewer for the KV260 (web page)")
    ap.add_argument("--fake", action="store_true", help="no hardware: fake bouncing ball")
    ap.add_argument("--gpio-base", type=lambda s: int(s, 0), default=0xB0020000)
    ap.add_argument("--bram-base", type=lambda s: int(s, 0), default=0xB0040000)
    ap.add_argument("--safe-copy", action="store_true", help="use if you get 'Bus error'")
    ap.add_argument("--crop", metavar="X0:X1",
                    help="keep only columns X0..X1, e.g. 200:480; --bounds is then in cropped pixels")
    ap.add_argument("--rotate", type=int, choices=[0, 90, 180, 270], default=0,
                    help="turn the picture clockwise by this many degrees (applied after --crop)")
    ap.add_argument("--host", default="127.0.0.1",
                    help="127.0.0.1 = only through the SSH tunnel; 0.0.0.0 = whole network")
    ap.add_argument("--port", type=int, default=8080)
    # same tracker options as view_tracker.py
    ap.add_argument("--mode", choices=["diff", "bright", "dark"], default="diff")
    ap.add_argument("--thresh", type=int, default=30)
    ap.add_argument("--min-area", type=int, default=12)
    ap.add_argument("--max-area", type=int, default=400)
    ap.add_argument("--min-fill", type=float, default=0.35,
                    help="blob area / box area; a disc is 0.785, a head+shoulders is lower (try 0.55)")
    ap.add_argument("--max-aspect", type=float, default=2.5,
                    help="long side / short side of the blob box; ball ~1 (try 1.6)")
    ap.add_argument("--max-fill", type=float, default=1.0,
                    help="new-ball check: reject blobs fuller than this (ball ~0.86, square foot ~1.0; try 0.93)")
    ap.add_argument("--isolation", type=int, default=0,
                    help="new-ball check: ring width in px that must be (almost) empty around the ball (try 6)")
    ap.add_argument("--max-neighbours", type=float, default=0.1,
                    help="changed pixels allowed in that ring, as a fraction of the ball's area")
    ap.add_argument("--diff", choices=["abs", "brighter", "darker"], default="abs",
                    help="diff mode: which changes count. 'brighter' for a white ball (ignores the "
                         "ghosts left where players used to be)")
    ap.add_argument("--bg-adapt", type=float, default=3.0,
                    help="diff mode: things that stay put fade into the background over about "
                         "this many seconds (resting players, table shift). 0 = off (old behaviour)")
    ap.add_argument("--rods", default="",
                    help="x of each rod in the frame, e.g. 63,123,181 (or click rods on the page)")
    ap.add_argument("--rod-width", type=int, default=16,
                    help="width of each rod lane in pixels (about a player head)")
    ap.add_argument("--lane-stuck", type=float, default=0.5,
                    help="drop a track that sits still on a rod lane this many seconds (0 = off)")
    ap.add_argument("--lane-stuck-speed", type=float, default=150.0,
                    help="'still' means slower than this, in px/s")
    ap.add_argument("--lanes-always", action="store_true",
                    help="ignore blobs on rods even while tracking (default: only while searching)")
    ap.add_argument("--ball-radius", type=float, default=5.0, help="ball radius in pixels")
    ap.add_argument("--bounds", help="x0,y0,x1,y1: region the ball CENTER can reach")
    ap.add_argument("--px-scale", type=float, default=1.0,
                    help="multiply TrackerConfig's pixel distances (gate, ROI, reacquire pad); "
                         "~2 if the ball looks twice as big as it did at 320x240")
    ap.add_argument("--scale", type=int, default=1, help="display magnification (640x400 already)")
    ap.add_argument("--display-fps", type=float, default=30.0)
    ap.add_argument("--jpeg-quality", type=int, default=80)
    ap.add_argument("--trail", type=int, default=120)
    ap.add_argument("--log", help="CSV of every tracker output: stamp,state,x,y,vx,vy,measured")
    args = ap.parse_args()

    bounds = tuple(float(v) for v in args.bounds.split(",")) if args.bounds else None
    crop = parse_crop(args.crop)
    src = FakeSource(crop=crop) if args.fake else \
        FpgaSource(args.gpio_base, args.bram_base, args.safe_copy, crop)
    if args.rotate:
        src = RotatedSource(src, args.rotate)
    grabber = FrameGrabber(src)
    if not grabber.first_frame.wait(5.0):
        print("no frames within 5 s:", grabber.error)
        grabber.release()
        return 1
    print(f"frames: {grabber.w} x {grabber.h} from {'fake source' if args.fake else 'FPGA'}")

    args.frame_w, args.frame_h = grabber.w, grabber.h
    lanes = [int(v) for v in args.rods.split(",") if v.strip()]
    det = LaneDetector(DetectorConfig(mode=args.mode, thresh=args.thresh,
                                      min_area=args.min_area, max_area=args.max_area,
                                      min_fill=args.min_fill, max_aspect=args.max_aspect),
                       lanes=lanes, lane_half=args.rod_width // 2,
                       max_fill=args.max_fill, isolation=args.isolation,
                       max_neighbours=args.max_neighbours, diff_sign=args.diff)
    base = TrackerConfig()
    trk = BallTracker(det, TrackerConfig(
        ball_area=math.pi * args.ball_radius ** 2,
        gate_min_px=base.gate_min_px * args.px_scale,
        reacquire_pad_px=int(round(base.reacquire_pad_px * args.px_scale)),
        roi_min_px=int(round(base.roi_min_px * args.px_scale))), bounds=bounds)

    args.log_file = open(args.log, "w", buffering=1) if args.log else None
    if args.log_file:
        args.log_file.write("stamp,state,x,y,vx,vy,measured\n")

    live = Live()
    threading.Thread(target=tracking_loop, args=(grabber, det, trk, live, args), daemon=True).start()
    threading.Thread(target=render_loop, args=(det, grabber, live, args), daemon=True).start()

    server = ThreadingHTTPServer((args.host, args.port), make_handler(live, det, args))
    server.daemon_threads = True
    print(f"live view on http://{args.host}:{args.port}   (Ctrl+C to stop)")
    if args.host == "127.0.0.1" and not args.fake:
        print(f"laptop: ssh -L {args.port}:localhost:{args.port} <user>@<kria-ip>, "
              f"then open http://localhost:{args.port}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        live.running = False
        grabber.release()
        print()
        print(det.cfg)
        print(trk.cfg)
        print("rod lanes:", det.rods_arg(), f"--rod-width {det.lane_half * 2}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
