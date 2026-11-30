# Debugging helpers (on the Kria, in ~/cam_track)

- `csi_status.py`: CSI-2 receiver status (are camera frames arriving?)
- `axi_iic.py`, `iic_diag.py`, `iic_probe.py`: talk to the camera over the
  FPGA's AXI IIC without the Linux I2C driver (used to bring the camera up)
