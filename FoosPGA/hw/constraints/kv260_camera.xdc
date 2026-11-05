# =============================================================================
# kv260_camera.xdc  --  pins for the camera on the KV260 Pi connector (J9)
# =============================================================================

# ---- Camera I2C -> PCA9546 switch @0x74, camera on channel 2 (Stage 1, works)
set_property PACKAGE_PIN G11 [get_ports iic_scl_io]
set_property PACKAGE_PIN F10 [get_ports iic_sda_io]
set_property IOSTANDARD LVCMOS33 [get_ports iic_*]

# ---- Camera enable (driven by a Constant = 1) (Stage 1, works)
set_property PACKAGE_PIN F11 [get_ports {cam_enable}]
set_property IOSTANDARD LVCMOS33 [get_ports {cam_enable}]

# ---- MIPI lanes (Stage 2)
# Do NOT add PACKAGE_PIN / IOSTANDARD lines for the MIPI pins here.
# The CSI-2 receiver IP places them itself from its "Pin Assignment" tab and
# sets the special MIPI_DPHY I/O standard. Adding them here too can clash.
#
# For reference, the J9 pins (from AMD's kria-vitis-platforms files) are:
#   clock lane  +/-  : D7 / D6
#   data lane 0 +/-  : E5 / D5
#   data lane 1 +/-  : G6 / F6
# Pick exactly these in the IP's Pin Assignment tab (positive pin: D7, E5, G6).
