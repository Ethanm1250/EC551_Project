"""Shared constants for the FoosPGA Python models.

Mirrors rtl/common/foos_defs.vh and the I6 register reset values, so the
models and the RTL start from the same numbers.
"""

from dataclasses import dataclass

# Image size (bring-up mode). Never hard-code these elsewhere.
IMG_W = 640
IMG_H = 400

# Fixed-point scales used on the interfaces (see docs/track_fixed_point.md)
POS_SCALE = 16    # meas_x, trk_x, pred_y: pixels x 16
VEL_SCALE = 256   # trk_vx, trk_vy: pixels per frame x 256
GAIN_SCALE = 256  # TRK_ALPHA, TRK_BETA: gain x 256

# Tracker state codes (I4 trk_state)
SEARCHING = 0
LOCKED = 1
COASTING = 2
STATE_NAMES = {SEARCHING: "SEARCHING", LOCKED: "LOCKED", COASTING: "COASTING"}

# Ball geometry, used by the path generator
BALL_RADIUS = 7.0


@dataclass
class TrackParams:
    """TRK_* registers (I6), in the same units as the registers."""
    alpha: int = 128        # TRK_ALPHA, x256 (128 = 0.5)
    beta: int = 32          # TRK_BETA, x256
    rod_x: int = 600        # TRK_ROD_X, column of the defending rod line
    # TRK_WALL_TOP/BOT are the rows the ball *center* can reach (wall + radius).
    # The register reset values are 0/399; the demo uses the center limits.
    wall_top: int = 7       # TRK_WALL_TOP
    wall_bot: int = 392     # TRK_WALL_BOT
    win_half: int = 24      # TRK_WIN_HALF, pixels
    coast_max: int = 40     # TRK_COAST_MAX, frames
    hit_thresh: int = 6     # TRK_HIT_THRESH, pixels

    # Internal constants (not registers yet)
    coast_grow: int = 4     # window grows this many pixels per coasted frame
    pred_max_frames: int = 255  # no prediction if the crossing is further away
