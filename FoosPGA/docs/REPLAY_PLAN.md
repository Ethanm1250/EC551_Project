# The ~30 s replay: what's in place, and how to build the rest

> **Done (Dec 2026):** the replay was built as `sw/kria/replay_video.py`, fed by
> `vision.py record` (log + camera frames from the snapshot BRAM). This plan is
> kept for the design notes; how to run it is in `sw/kria/README_workflow.md` (5b).

## Already in place (v6)

- **Every tracker frame of the last ~39 s is kept in the FPGA** (`track_log.v`,
  8192 records, UltraRAM). For each frame it holds:
  - the detector's measurement (and whether the ball was partly hidden)
  - the tracker's position, speed, state and sighting count
  - the predicted crossing

  The predicted path for any past frame can be redrawn from that: it's the
  same bounce-off-the-walls line, from the tracker's position and speed.
- `vision.py log game.csv` saves it (with the settings next to it).
- `replay_plot.py game.csv` draws every shot: the real path vs the predicted
  paths, and how the prediction settled as the ball came in. That's the
  "how accurate is our tracker" comparison as still pictures, available now.
- The display can already draw a predicted path, a target box, a trail and
  text, from tracker values. A replay only has to feed it old values instead
  of live ones.

## What's missing for a replay on the monitor

1. **A way to feed old tracker values to the display** (instead of the live
   ones).
2. **The real path drawn as a line** over the predicted one. The trail only
   keeps 32 points.
3. **The camera pictures**, if the replay should show the actual video
   rather than a still picture with the overlays moving on it.

## Options

| | A. Overlays on a still picture | B. Real video replay | C. Linux draws it all |
|---|---|---|---|
| What you see | The table frozen; ball marker, trail, predicted path and target box move exactly as they did, slowed down if wanted; the real path builds up as a line | The real camera video (~30 fps) with the same overlays on top | Anything (OpenCV) |
| FPGA work | Small: freeze the camera picture (1 bit), a live/replay switch on the display's tracker inputs, an "actual path" layer | A: + a second framebuffer Linux can write (8 UltraRAM, which is free) | None |
| Linux work | Play the log back: write the tracker values for each replay frame into registers (~100 lines of Python) | A: + record camera frames during the game, write them back during the replay | All of it, through the Linux desktop graphics |
| Risk | Low | Depends on how fast frames can be copied out (`vision.py grabtest`): ≥ 30 frames/s needed | High: the Linux display driver is what kept flipping the screen back to the desktop |

**Recommendation: A first, then B.** A reuses everything the live view
already draws, so live and replay look the same. It already gives the
"actual path over predicted path" comparison, moving, with slow motion.
B then swaps the still picture for real video, if `grabtest` shows Linux can
copy frames fast enough.

## The pieces, in order

1. **`grabtest` on the board** (10 s): how many frames/s Linux can copy out.
2. **Replay switch (FPGA):** a register bit that makes the display take its
   tracker values from replay registers instead of `tracking_display_cdc`.
   The path, target box, trail and crosshair then just work. Plus a bit
   that stops the camera writing the display framebuffer (freeze).
3. **Actual-path layer (FPGA):** a 640×400, 1-bit picture Linux draws the
   real path into: 32 KB, in UltraRAM, written over AXI. Shown in its own
   colour under the predicted path.
4. **`vision.py replay` (Linux):**
   - freeze the log and the picture
   - for each replay frame (at 60 Hz, 1× or slowed down), write that
     record's tracker values to the replay registers, add the ball's
     position to the actual-path layer, and update the text
   - at the end, unfreeze
5. **(B) Video:** during the game, a background loop copies camera frames
   out at ~30 fps into memory (30 s ≈ 230 MB, fine with 4 GB). Each frame is
   stamped with the log position it belongs to. In the replay, each picture
   is written into a replay framebuffer while the matching records play.

Each step works and can be tested on its own, the same way as v6: a
testbench for the FPGA parts, and the simulated games for the Linux parts.
