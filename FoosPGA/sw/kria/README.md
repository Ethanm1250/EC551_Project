# Files for the Kria (`~/cam_track/` on the board)

Copy everything here into `~/cam_track/` on the Kria, **flat** (the `debug/`
files too), plus the bitstream to `/lib/firmware/xilinx/cam_track/`
(`cam_track.bit.bin`, with `../firmware/cam_track/cam_track.dtsi` and
`shell.json`). How to run it: **`README_workflow.md`**.

| File | What |
|---|---|
| `run_demo.sh` | everything in one go: load, camera, settings, learn, stats, live view. `TABLE=119.38x68.58 ./run_demo.sh` |
| `start_cam.sh`, `ov9281_init.py` | load the design and start the camera (working settings: VTS 520, exposure 495, gain 48) |
| `vision.py` | tracker settings, rod masks, learn, watch, save/load, `hud`, `log`, `snap`, `grabtest` |
| `foos_hud.py` | on-screen stats (used by `vision.py hud`) |
| `replay_plot.py` | per-shot plots from a saved log: real path vs predicted (runs on any PC) |
| `dp_live.py` | live view on/off (`keep` holds it against the Linux display driver) |
| `table_from_photos.json` | starting settings measured from photos of the table; your own go in `table.json` (`vision.py save`) |
| `debug/` | camera bring-up helpers |

From Windows (PowerShell, in this folder):
```
scp run_demo.sh start_cam.sh ov9281_init.py vision.py foos_hud.py replay_plot.py dp_live.py table_from_photos.json README_workflow.md ubuntu@<kria-ip>:~/cam_track/
```
then on the Kria, once: `sed -i 's/\r$//' ~/cam_track/*.sh && chmod +x ~/cam_track/*.sh`
(Windows line endings break shell scripts).
