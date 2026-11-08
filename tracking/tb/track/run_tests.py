"""Build ball_track.v with Icarus Verilog and run the cocotb tests.

Usage:  python tb/track/run_tests.py            # all tests
        python tb/track/run_tests.py --waves    # also dump a waveform (sim_build/ball_track.fst)
Needs:  Icarus Verilog (iverilog on PATH) and cocotb (pip install cocotb).
"""

import os
import sys

from cocotb_tools.runner import get_runner

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))


def main():
    waves = "--waves" in sys.argv
    runner = get_runner("icarus")
    runner.build(
        sources=[os.path.join(ROOT, "rtl", "track", "ball_track.v")],
        hdl_toplevel="ball_track",
        build_dir=os.path.join(HERE, "sim_build"),
        always=True,
        waves=waves,
    )
    runner.test(
        hdl_toplevel="ball_track",
        test_module="test_ball_track",
        test_dir=HERE,
        waves=waves,
    )


if __name__ == "__main__":
    main()
