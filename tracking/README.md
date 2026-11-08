# Tracking and prediction (Block 3)

Ball tracking and crossing prediction: the RTL block, Python reference models,
a cocotb testbench, and synthetic test vectors. Everything here uses paths
relative to this folder, so run commands from `tracking/`.

| Folder | Contents |
|---|---|
| `rtl/track/` | `ball_track.v` and its README (ports, latency, parameters) |
| `model/` | Float model (`track.py`), bit-exact integer model (`track_int.py`), shared constants, path generator, plotting and comparison scripts |
| `tb/track/` | cocotb testbench (`test_ball_track.py`) and runner (`run_tests.py`) |
| `vectors/synth/` | Synthetic ball paths (`path_*.csv`) and expected tracker output (`expected_track_*.csv`) |
| `docs/` | Fixed-point formats and rounding rules (`track_fixed_point.md`) |
| `plots/` | Output of `model/plot_demo.py` |

## Common commands

```
python model/synth_paths.py      # regenerate vectors/synth/path_*.csv
python model/track_int.py        # regenerate vectors/synth/expected_track_*.csv
python model/plot_demo.py        # regenerate plots/
python model/compare_models.py   # integer model vs float model
.venv-sim/bin/python.exe tb/track/run_tests.py   # run the RTL testbench
```

The RTL testbench needs Icarus Verilog and the `.venv-sim` environment
(one-time setup in `rtl/track/README.md`; packages in `requirements-sim.txt`).
The model and plot scripts need only your normal Python with matplotlib.

See `rtl/track/README.md` for details on the block and its tests.
