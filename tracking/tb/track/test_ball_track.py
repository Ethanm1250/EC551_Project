"""cocotb testbench for rtl/track/ball_track.v.

Drives I2 measurements one frame at a time and checks every I3/I4 output on
every frame against the integer model (model/track_int.py), bit for bit.
Also checks that trk_valid comes within 500 clocks of meas_valid and is a
1-clock pulse.

Run with:  python tb/track/run_tests.py
"""

import glob
import os
import random
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, ReadOnly, RisingEdge

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "model"))

from foos_params import IMG_W, IMG_H, TrackParams   # noqa: E402
from synth_paths import read_csv                    # noqa: E402
import track_int                                    # noqa: E402

MAX_LATENCY = 500          # contract: trk_valid within 500 clocks of meas_valid
IDLE_CLOCKS = 10           # gap between frames (the real gap is >= 1000)
SIGNED_FIELDS = {"trk_vx", "trk_vy"}
PATHS = sorted(glob.glob(os.path.join(ROOT, "vectors", "synth", "path_*.csv")))


# ----------------------------------------------------------------------------
# Helpers
# ----------------------------------------------------------------------------
def apply_params(dut, p):
    """Drive the TRK_* setting ports."""
    dut.trk_alpha.value = p.alpha
    dut.trk_beta.value = p.beta
    dut.trk_rod_x.value = p.rod_x
    dut.trk_wall_top.value = p.wall_top
    dut.trk_wall_bot.value = p.wall_bot
    dut.trk_win_half.value = p.win_half
    dut.trk_coast_max.value = p.coast_max
    dut.trk_hit_thresh.value = p.hit_thresh


async def start(dut, p):
    """Start the 150 MHz clock, apply settings, and reset."""
    cocotb.start_soon(Clock(dut.pix_clk, 6666, unit="ps").start())
    apply_params(dut, p)
    dut.meas_valid.value = 0
    dut.meas_found.value = 0
    dut.meas_x.value = 0
    dut.meas_y.value = 0
    dut.meas_n.value = 0
    dut.meas_frame.value = 0
    dut.rst.value = 1
    await ClockCycles(dut.pix_clk, 5)
    dut.rst.value = 0
    await ClockCycles(dut.pix_clk, 2)


def read_outputs(dut):
    out = {}
    for name in track_int.OUT_FIELDS:
        v = getattr(dut, name).value
        out[name] = v.to_signed() if name in SIGNED_FIELDS else int(v)   # int() also works on 1-bit signals
    return out


async def run_frame(dut, found, meas_x, meas_y, frame):
    """Send one measurement, wait for trk_valid, return (outputs, latency in clocks)."""
    await RisingEdge(dut.pix_clk)
    dut.meas_found.value = int(found)
    dut.meas_x.value = meas_x
    dut.meas_y.value = meas_y
    dut.meas_frame.value = frame & 0xFFFF
    dut.meas_valid.value = 1
    await RisingEdge(dut.pix_clk)          # the block samples meas_valid here
    dut.meas_valid.value = 0

    for latency in range(1, MAX_LATENCY + 1):
        await RisingEdge(dut.pix_clk)
        await ReadOnly()
        if dut.trk_valid.value == 1:
            break
    else:
        raise AssertionError(f"frame {frame}: no trk_valid within {MAX_LATENCY} clocks")

    out = read_outputs(dut)

    # trk_valid must be a 1-clock pulse
    await RisingEdge(dut.pix_clk)
    await ReadOnly()
    assert dut.trk_valid.value == 0, f"frame {frame}: trk_valid longer than 1 clock"
    return out, latency


async def check_sequence(dut, meas, p, label):
    """Run a list of (found, meas_x, meas_y, frame) and compare with the model."""
    model = track_int.TrackerInt(p)
    worst = 0
    for i, (found, mx, my, frame) in enumerate(meas):
        expected = model.step(found, mx, my, frame)
        got, latency = await run_frame(dut, found, mx, my, frame)
        worst = max(worst, latency)
        diffs = [f"{k}: rtl={got[k]} model={expected[k]}"
                 for k in track_int.OUT_FIELDS if got[k] != expected[k]]
        assert not diffs, (f"{label}, step {i} (frame {frame}, found={found}, "
                           f"meas=({mx},{my})): " + "; ".join(diffs))
        await ClockCycles(dut.pix_clk, IDLE_CLOCKS)
    dut._log.info(f"{label}: {len(meas)} frames match, worst latency {worst} clocks")
    return worst


def rows_to_meas(rows, frame0=0):
    return [(r["meas_found"], r["meas_x"], r["meas_y"], frame0 + r["frame"]) for r in rows]


def random_path(rng, p, n_frames):
    """A ball path with bounces, hits, hidden stretches and noise, in I2 format."""
    top, bot = p.wall_top, p.wall_bot
    x = rng.uniform(5, IMG_W - 5)
    y = rng.uniform(min(top, bot), max(top, bot))
    vx, vy = rng.uniform(-12, 12), rng.uniform(-12, 12)
    hidden = 0
    meas = []
    for _ in range(n_frames):
        if rng.random() < 0.05:                       # player hit: new velocity
            vx, vy = rng.uniform(-12, 12), rng.uniform(-12, 12)
        x += vx
        y += vy
        if bot > top:
            if y < top:
                y, vy = 2 * top - y, -vy
            elif y > bot:
                y, vy = 2 * bot - y, -vy
        if x < 0 or x > IMG_W - 1:                    # bounce off the ends too
            vx = -vx
            x = min(max(x, 0), IMG_W - 1)
        if hidden == 0 and rng.random() < 0.04:       # ball goes behind a rod
            hidden = rng.randint(1, 50)
        if hidden:
            hidden -= 1
            meas.append((0, rng.randrange(1 << 14), rng.randrange(1 << 14)))  # junk x, y
        else:
            mx = round((x + rng.gauss(0, 0.3)) * 16)
            my = round((y + rng.gauss(0, 0.3)) * 16)
            meas.append((1, min(max(mx, 0), (1 << 14) - 1), min(max(my, 0), (1 << 14) - 1)))
    return meas


# ----------------------------------------------------------------------------
# Tests
# ----------------------------------------------------------------------------
@cocotb.test()
async def test_reset_state(dut):
    """After reset: SEARCHING, whole-frame search window, no trk_valid."""
    await start(dut, TrackParams())
    await ReadOnly()
    assert dut.win_all.value == 1
    assert dut.trk_state.value == 0
    assert dut.trk_valid.value == 0
    assert (dut.win_x0.value, dut.win_x1.value) == (0, IMG_W - 1)
    assert (dut.win_y0.value, dut.win_y1.value) == (0, IMG_H - 1)


@cocotb.test()
@cocotb.parametrize(path=PATHS)
async def test_synth_path(dut, path):
    """The shared synthetic paths in vectors/synth/, default settings."""
    p = TrackParams()
    await start(dut, p)
    await check_sequence(dut, rows_to_meas(read_csv(path)), p, os.path.basename(path))


@cocotb.test()
async def test_frame_counter_wrap(dut):
    """trk_frame follows meas_frame through the 16-bit wrap."""
    p = TrackParams()
    await start(dut, p)
    rows = read_csv(PATHS[0])
    await check_sequence(dut, rows_to_meas(rows, frame0=65536 - 20), p, "frame wrap")


@cocotb.test()
async def test_random_paths(dut):
    """Random paths with random (but sensible) settings, incl. rod on the left."""
    rng = random.Random(551)
    worst = 0
    for k in range(25):
        top = rng.randint(0, 30)
        p = TrackParams(
            alpha=rng.randint(32, 224), beta=rng.randint(4, 96),
            rod_x=rng.choice([40, 600, rng.randint(0, IMG_W - 1)]),
            wall_top=top, wall_bot=rng.randint(IMG_H - 31, IMG_H - 1),
            win_half=rng.randint(8, 60), coast_max=rng.randint(5, 60),
            hit_thresh=rng.randint(2, 20))
        await start(dut, p)
        meas = random_path(rng, p, 80)
        seq = [(f, x, y, 1000 * k + i) for i, (f, x, y) in enumerate(meas)]
        worst = max(worst, await check_sequence(dut, seq, p, f"random path {k}"))
    dut._log.info(f"worst latency over all random paths: {worst} clocks")


@cocotb.test()
async def test_extremes(dut):
    """Junk measurements and extreme settings: saturation, clamps, bad walls."""
    rng = random.Random(9281)
    settings = [
        TrackParams(alpha=255, beta=255, rod_x=1023, wall_top=0, wall_bot=1023,
                    win_half=255, coast_max=0, hit_thresh=255),
        TrackParams(alpha=0, beta=0, rod_x=0, wall_top=0, wall_bot=399,
                    win_half=0, coast_max=255, hit_thresh=0),
        TrackParams(wall_top=300, wall_bot=100),          # walls set backwards
        TrackParams(wall_top=200, wall_bot=200),          # zero-height table
        TrackParams(alpha=255, beta=255, hit_thresh=255, coast_max=3),
    ]
    for k, p in enumerate(settings):
        await start(dut, p)
        seq = []
        for i in range(120):
            mode = rng.random()
            if mode < 0.15:
                mx, my = rng.choice([0, (1 << 14) - 1]), rng.choice([0, (1 << 14) - 1])
            else:
                mx, my = rng.randrange(1 << 14), rng.randrange(1 << 14)
            seq.append((int(rng.random() < 0.8), mx, my, i))
        await check_sequence(dut, seq, p, f"extremes {k}")
