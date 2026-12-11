# FoosPGA on the Kria: how to run it

Everything that touches pixels runs in the FPGA:
- capture
- ball detection (background subtraction)
- Kevin's tracker and prediction
- the overlay drawn on the display

The scripts on the Kria only **load** the design, **set up** the camera and the
display, and let you **tune and watch** the tracker.

```
camera ──MIPI──► FPGA: capture ─► ball_detect ─► ball_track ─► overlay ─► DisplayPort ─► monitor
                       ▲ start_cam.sh / ov9281_init.py      ▲ vision.py          ▲ dp_live.py
```

All files are in `~/cam_track/`.

| File | What it's for |
|---|---|
| `run_demo.sh` | **Everything in one go:** load, camera, settings, learn, live view |
| `start_cam.sh` | Load the FPGA design (`cam_track`) and start the camera |
| `ov9281_init.py` | Camera register setup over I²C (called by `start_cam.sh`) |
| `vision.py` | Tracker settings, rod masks, learn background, watch the tracker |
| `dp_live.py` | Monitor: FPGA live view on or off |
| `table.json` | Your saved table setup (made by `vision.py save`) |
| `csi_status.py`, `iic_*.py`, `axi_iic.py` | Debugging only |
| `tracker.py`, `kv260_view_tracker.py`, `goalie*.py`, … | Old all-Python tracker (USB camera). Not needed. |

---

## 1. Every time you power up

**Quick way:**
```bash
cd ~/cam_track
./run_demo.sh
```
It loads the design, starts the camera, loads `table.json`, and asks you to clear
the table so it can learn the background. Then it turns the live view on and
**keeps it on**. Leave that terminal open; Ctrl+C there takes you back to the desktop.

To see the numbers, open a second terminal:
```bash
sudo python3 vision.py watch
```

**The same thing step by step:**
```bash
cd ~/cam_track
./start_cam.sh                          # load cam_track + start the camera
sudo python3 vision.py load table.json  # your table's settings
sudo python3 vision.py learn            # table EMPTY, hands off
sudo python3 dp_live.py keep            # live view on (Ctrl+C = off)
```

---

## 2. Display: live view on and off

| | Command |
|---|---|
| **On, and stay on** | `sudo python3 dp_live.py keep` (leave it running) |
| **Off** (back to the Ubuntu desktop) | Ctrl+C in the `keep` window. From another terminal: `sudo pkill -f "dp_live.py keep"` |
| On once (may flip back) | `sudo python3 dp_live.py on` |
| Off after `on` | `sudo python3 dp_live.py off` |

What's on the screen: the camera picture at 2×, plus
- **blue** line: the defending rod (`rod=` setting)
- **green** crosshair and **orange** trail: the ball
- **yellow** box: where the tracker is looking
- **magenta**: predicted crossing point at the rod
- **dashed cyan** lines: the edges of each rod mask (detection ignores
  everything between a pair). Hide them with `vision.py set showmasks=0`;
  show them with `showmasks=1`.

**Why `keep`:** the Linux display driver still owns the DisplayPort hardware. Every
time the desktop redraws (clock, notifications, mouse), it can write its own
settings back and the desktop comes back on top. `keep` checks 50 times a second
and puts the live view back straight away. It prints a line each time; that's
normal.

**Rules:**
- Load the design (`start_cam.sh`) **before** turning the live view on.
- Turn the live view **off before** loading a new design or rebooting.
  `run_demo.sh` does this for you.

---

## 3. Learning the table (background)

The detector compares every frame with a stored picture of the **empty** table.
Anything that changed is a candidate ball.

```bash
sudo python3 vision.py learn        # no ball, hands off the rods, lights as they'll be
```

**Learn again whenever:**
- you loaded the bitstream (the background memory starts empty: `watch` says `NO BACKGROUND`)
- the lights changed (LED strip on or off, room lights, daylight)
- the camera or table moved
- `watch` shows lots of changed pixels with nothing on the table

Learning takes 64 frames (about 0.3 s) and averages every 4th one, so keep the
table still for that moment.

---

## 4. Setting up a table (first time, or after the camera moves)

`table_from_photos.json` holds settings **measured from photos of your table's
live view** (Nov 28): crop, side walls, end walls, goalie rod and the 8 rod masks. Each mask
**leans with its rod**, because the rods aren't vertical in the picture (they lean
up to 14 px). Start from it:

1. **Start the camera** (`./start_cam.sh`) and turn the live view on (`dp_live.py keep`).
2. **Load the measured settings:**
   ```bash
   sudo python3 vision.py load table_from_photos.json
   ```
   The masks appear on the live view as **dashed cyan** line pairs. Each pair
   should sit over one rod, with that rod's players between the lines.
3. **If the camera has moved since the photos**, let the rods tool adjust them:
   ```bash
   sudo python3 vision.py rods --apply
   ```
   Hands off for a second, then **slide every rod back and forth** (don't spin)
   when it says *Go*. Starting from the current masks, it finds each rod within
   ±14 px of its mask and fits its lean. A mask whose rod it can't find stays as
   it was.
   - Fix one mask by hand: `vision.py mask 2 245:267:-11`
     (x0:x1 at the top of the picture, then the lean in px per 256 rows)
   - Wider masks: `rods --apply --hw 13` (default half-width 11 px)
   - `vision.py mask list` shows all 8.
4. **Crop, walls, end walls and goalie rod.** Check them against a snapshot if the camera moved:
   ```bash
   sudo python3 vision.py snap frame.pgm
   python3 -c "import cv2; cv2.imwrite('frame.png', cv2.imread('frame.pgm', 0))"
   ```
   Copy `frame.png` to the laptop (`scp ubuntu@<kria-ip>:~/cam_track/frame.png .`)
   and open it in Paint. The bottom-left corner shows the pixel position under the mouse.

   | Setting | What it is | From the photos |
   |---|---|---|
   | `crop=X0:X1,Y0:Y1` | Inside edges of the playfield | `98:585,60:320` |
   | `walls=TOP:BOTTOM` | Farthest the ball's CENTER can go (playfield edge ± 7) | `70:312` |
   | `xwalls=LEFT:RIGHT` | Same for the end walls (the tracker bounces the ball off them) | `106:578` |
   | `rod=X` | Defending rod at mid-height. The blue line follows it. | `555` = right goalie rod, `122` = left |
5. **Learn and save:**
   ```bash
   sudo python3 vision.py learn
   sudo python3 vision.py save table.json
   ```
6. **Test:** `sudo python3 vision.py watch` and roll the ball.

---

## 5. Watching the tracker

```bash
sudo python3 vision.py watch          # Ctrl+C to stop
sudo python3 vision.py status         # settings + one reading
```

```
det #12345 window ball ( 123.5, 200.2)  156px  | LOCKED ( 123.4, 200.2) v( +9.2, -2.8) k8      rod y 287.5 in 52 fr  [  210 fps]
```

| Part | Meaning |
|---|---|
| `search` / `seed` / `window` | Where the detector looked: whole table, checking a candidate, or the tracker's window |
| `ball (x,y) N px` | Measured position and size (`no ball` + N = changed pixels in that frame) |
| `*` after `px` | The ball touches a rod mask, so part of it is hidden: the tracker trusts this position less |
| `SEARCH` / `LOCKED` / `COAST` | Tracker state. COAST means it's riding its prediction, e.g. while the ball is under a rod. |
| `v(...)` | Velocity in pixels per frame |
| `k1` … `k8` | Sightings since the tracker (re)started on this ball. `k1` = speed not known yet (no prediction); predictions from `k5` on are the reliable ones |
| `HIT` / `bnc` | This frame the tracker decided the ball was hit (started over), or bounced off a wall |
| `rod y … in N fr` | Where the ball will cross the defending rod, and in how many frames |
| `[210 fps]` | Camera frame rate |

### 5b. On-screen stats, predicted path, saving games (v6)

`run_demo.sh` starts the stats by itself. **Measure your playfield first**
(inside the walls, end wall to end wall, and side to side) and give it as
`TABLE=LENGTHxWIDTH` in cm. Speeds and cm on the screen are only as right as
this number.

```bash
TABLE=121x70 ./run_demo.sh                      # e.g. 121 x 70 cm (UNITS=kmh for km/h)
# or by hand, in its own terminal:
sudo python3 vision.py hud --table 121x70       # Ctrl+C stops it and clears the text
```

What's on the display:

| Where | What |
|---|---|
| On the picture | Green + = the ball, orange dots = its trail, **magenta line = the predicted path** (bouncing off the side walls, blended so the ball shows through), **magenta box = where it will cross the goalie rod** (the goalie target) |
| Left panel | Ball speed now and the session's max speed, the predicted crossing (y and ms to go). "rough (early)" means the tracker has only seen the ball a few times since it was hit; "sure" from the 5th sighting on |
| Right panel | Shots at the goalie rod, saves, goals; the last shot's speed and how far off its prediction was 5 frames (24 ms) earlier; the fastest shot; the average prediction error |
| Top | Frame rate and tracker state |

How the numbers are worked out (from every tracker frame, not just what's on
screen when the text refreshes):
- **Speed / max speed:** the median of the last 3 tracked frames, once the
  tracker has seen the ball 3 times. One bad reading can't set a record.
  In the tests, max speeds came out 0–10 % under the truth, never over.
- **A shot:** the tracked ball crosses the goalie rod line heading for the
  goal. **Save:** within 0.4 s it's seen in front of the rod again, heading
  away. Otherwise it's a **goal**. In the tests: 26 of 32 shots counted,
  23 of 25 saves/goals right.
- **Prediction error:** the prediction 5 frames before the crossing against
  where the ball crossed. It's only scored if the camera saw the ball after
  that prediction; "not checked" if it was hidden under rods the whole time.
  In the tests this was within 1 px of the true error on average.

Switch the extras on and off:

```bash
sudo python3 vision.py set path=0       # no predicted path   (1 = on)
sudo python3 vision.py set text=0       # no text             (1 = on)
sudo python3 vision.py set blend=0      # path drawn solid instead of see-through
```

**Saving a game** (the FPGA keeps the last 8192 tracker frames, ~39 s):

```bash
sudo python3 vision.py log game.csv              # the whole ~39 s; or --seconds 10
sudo python3 vision.py snap table.pgm            # a picture of the table, for the plots
python3 replay_plot.py game.csv --bg table.pgm --table 121x70
```

`replay_plot.py` draws every shot: the real path and camera sightings, the
predicted paths 20 / 10 / 5 frames before, and a chart of the predicted
crossing as the ball came in (how early it was right). It works on any
computer with `pip install numpy matplotlib`: copy `game.csv` and
`game.csv.json` over.

**Recording a game with video** (log + camera frames, for replays):

```bash
sudo python3 vision.py record game --seconds 30     # up to 38 s
```

This grabs camera frames (~70 per second reach Linux) while the FPGA logs
every tracker frame, then freezes the log and saves four files:

| File | What |
|---|---|
| `game.csv` | every tracker frame (210 fps) |
| `game.csv.json` | the settings and the measured frame rate |
| `game_frames.bin` | the camera frames, raw 640×400 bytes each |
| `game_frames.csv` | which log record each camera frame belongs to |

Don't run `vision.py hud` and `record` from two scripts reading the log at
the same moment: they share one log read register. The HUD now waits while
the log is frozen, so running `run_demo.sh` alongside `record` is fine.

On a laptop (`pip install numpy matplotlib`, plus `ffmpeg` for the video):

```bash
python3 replay_plot.py game.csv --frames game_frames.bin --table 119.38x68.58 --out plots
python3 replay_video.py game.csv --frames game_frames.bin --table 119.38x68.58 \
        --keep "6.8-10.3,14.7-17.6" --ff 4 --slow 0.25 --replay -o replay.mp4
```

- `replay_plot.py --frames`: each shot plot is drawn on the real camera frame
  from the moment the shot started.
- `replay_video.py`: the real frames with the tracked path, predicted path,
  speed and accuracy drawn over them. `--keep` picks the clips (seconds),
  `--ff` fast-forwards idle play, `--slow` slows down around shots,
  `--replay` plays each shot at full speed and then again slowed down,
  `--speed 0.2` plays a whole short clip at one speed.

---

## 6. Tuning

Change any setting live with `vision.py set ...`, then `vision.py save table.json`.

| Problem | Try |
|---|---|
| `NO BACKGROUND` | `vision.py learn` |
| Ball found sometimes, small px count (under ~100) | The ball is dim: `set min=70` (or `thresh=20`). Check it isn't under a mask (cyan lines). |
| Empty table shows many changed px | `learn` again; `set thresh=35`; check the lighting is steady |
| Locks onto players | Masks over every rod? (`rods --apply`, or `--hw 13` for wider); `area` = the ball's size in px (measured 160) |
| Loses hard shots | Shorter exposure (section 7); `set win=32` |
| Loses the ball after it bounces / gets hit | Normal for a frame or two. Check `xwalls` matches the end walls. If it often stays lost after hits, try `set rescue=1` |
| Locks onto a kicking foot / moved wire | `rescue` must be 0 (the default). Masks wide enough for the players? |
| Jittery crosshair | `set alpha=96` |
| Picture too dark or bright | Change `--gain` in `start_cam.sh` (currently 48) |
| Lights switched on/off | Nothing to do: it re-learns by itself after ~6 frames (`autorelearn=1`); keep the table clear for a moment |
| Want the old "both directions" test | `set brightonly=0` (counts darker changes too) |

All settings: `vision.py -h`.

---

## 7. Camera settings (in `start_cam.sh`)

The last line of `start_cam.sh` should be:
```bash
sudo python3 ov9281_init.py --vts 520 --exposure 495 --gain 48 "$@"
```
- **`--vts 520`** gives about 210 fps. **Don't go below about 520.** At 422 the sensor
  streams frames but never exposes them, so the picture is black even under a
  flashlight. That was the cause of the earlier black screen.
- **`--exposure`** is in lines, up to VTS − 25. 495 lines is about 4.5 ms. A hard
  shot smears into a 30–40 px streak at that exposure. In the real-table tests a
  third of it (**`--exposure 165`**, ~1.5 ms) halved the position error on hard
  shots and got more of the very fast ones. It needs 3× the gain
  (**`--gain 144`**). If the picture gets noisy, `vision.py set thresh=30`.
- **`--gain`**: 16 = 1×, up to about 248. Aim for a snapshot mean of about 80–130.
  Check with:
  ```bash
  sudo python3 vision.py snap frame.pgm
  python3 -c "import numpy as n; d=open('frame.pgm','rb').read()[-256000:]; a=n.frombuffer(d,n.uint8); print('mean',a.mean(),'max',a.max())"
  ```
- `sudo python3 ov9281_init.py --pattern` turns on the camera's test pattern (tests
  the whole path without needing light).

---

## 8. Installing a new bitstream

On the laptop, after Generate Bitstream, run this in Vivado's Tcl Console:
```tcl
cd [get_property DIRECTORY [get_runs impl_1]]
file delete -force cam_track.bit.bin design_1_wrapper.bit.bin
set f [open cam_track.bif w]; puts $f "all: { design_1_wrapper.bit }"; close $f
exec bootgen -image cam_track.bif -arch zynqmp -process_bitstream bin -w
file rename -force design_1_wrapper.bit.bin cam_track.bit.bin
pwd
```
Copy it over (PowerShell): `scp <that folder>\cam_track.bit.bin ubuntu@<kria-ip>:~/cam_track/`

On the Kria (live view off first):
```bash
sudo pkill -f "dp_live.py keep"
sudo xmutil unloadapp
sudo cp ~/cam_track/cam_track.bit.bin /lib/firmware/xilinx/cam_track/
./run_demo.sh
```

The overlay (`cam_track.dtbo`) and `shell.json` only change if the address map changes.

---

## 9. One-time setup (already done on this board)

- `/lib/firmware/xilinx/cam_track/` holds `cam_track.bit.bin`, `cam_track.dtbo` and `shell.json`.
- PYNQ's Jupyter service is disabled and `zocl` is blacklisted (they clashed with
  our interrupt).
- Screen blanking is off. If it comes back, run this in a terminal **on the Kria
  desktop**:
  ```bash
  gsettings set org.gnome.desktop.session idle-delay 0
  gsettings set org.gnome.desktop.screensaver idle-activation-enabled false
  gsettings set org.gnome.desktop.screensaver lock-enabled false
  xset s off -dpms
  ```

---

## 10. When something's wrong

| Symptom | Check |
|---|---|
| Live view black, blue line visible | Camera not exposing: check the `start_cam.sh` line (VTS ≥ 520), lights, gain. `vision.py snap` + mean. |
| Live view flips back to the desktop | Use `dp_live.py keep`, not `on` |
| Screen goes dark after a while | Blanking is back: see section 9, then move the mouse |
| `vision.py`: "ID register = …" | The loaded bitstream doesn't have the tracker. Copy the new `.bit.bin` (section 8). |
| `vision.py`: "note: … VIS4" / "… VIS5" | You're running an older bitstream: build and copy the v6 one |
| No stats text on the display | Is `vision.py hud` running (`cat /tmp/hud.log`)? `vision.py set text=1` |
| Speeds look too high / low | Check `--table` / `TABLE=` (the playfield in cm) and `xwalls` / `walls` |
| `watch`: `det #` doesn't count up | No frames: read the `start_cam.sh` output, run `sudo python3 csi_status.py` |
| `start_cam.sh` hangs or the board freezes | `AFI_FS` must print `0xa00`. The fix is in `start_cam.sh`; don't run `xmutil loadapp` by hand. |
| `chip ID` wrong or I²C errors | Camera cable seated at both ends? Power-cycle the board. |
