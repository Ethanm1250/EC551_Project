# Legacy: the all-Python ball tracker (USB camera / ARM)

The first ball tracker, written in Python (OpenCV) for a USB camera, plus
frame-grab and viewer helpers. The FPGA vision tracker (`hw/rtl/vision/tracker`)
was built from its ideas (`tracker.py`'s background-difference mode) and has
replaced it on the Kria. Kept for the capstone comparison (Python on the ARM vs
the FPGA) and for reference. Not used by `sw/kria/run_demo.sh`.
