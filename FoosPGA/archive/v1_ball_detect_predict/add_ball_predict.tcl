# =============================================================================
# add_ball_predict.tcl  --  adds ball_predict after ball_detect in the block design
# =============================================================================
#
# WHAT IT DOES
#   1. Adds ball_predict.v to the project as a design source.
#   2. Adds a ball_predict module to the block design, on the same clock and
#      reset as ball_detect_0, fed from ball_detect_0's outputs.
#   3. Adds a new AXI GPIO ("pred_gpio") so Linux can read the results:
#        channel 1 (32-bit input) <- pred_word  (pred_x, pred_y, pred_valid)
#        channel 2 (32-bit input) <- vel_word   (vel_x, vel_y)
#   4. Adds one more master port to the AXI SmartConnect for pred_gpio and
#      puts it at address 0xB008_0000.
#   5. Validates and saves the block design.
#   6. Optionally (BUILD = 1) builds the bitstream and makes cam_track.bit.bin.
#
# NEEDS: add_ball_detect.tcl already run (ball_detect_0 in the design).
#
# HOW TO RUN
#   1. Open the project and its block design (save a copy first if you like).
#   2. Check the settings just below.
#   3. In the Tcl Console:   source C:/path/to/add_ball_predict.tcl
#   Run it only ONCE per project.
# =============================================================================

# ----------------------------- settings --------------------------------------
# Where ball_predict.v is. Default: found relative to this script, i.e.
#   <repo>/sw/scripts/add_ball_predict.tcl -> <repo>/hw/rtl/vision/tracker/ball_predict.v
# If yours is elsewhere, replace this with the full path (forward slashes).
set REPO         [file normalize [file join [file dirname [info script]] .. ..]]
set PREDICT_RTL  [file join $REPO hw rtl vision tracker ball_predict.v]

# How many frames ahead to predict (4 frames is about 19 ms at 210 fps)
set LOOKAHEAD 4

# 1 = also build the bitstream (takes a while), 0 = stop after the block design
set BUILD 0
# -----------------------------------------------------------------------------


proc say  {msg} { puts "### add_ball_predict: $msg" }
proc fail {msg} { puts "### add_ball_predict: ERROR: $msg"; error $msg }

# ---------------------------------------------------------------------------
# 0. Checks
# ---------------------------------------------------------------------------
if {![file exists $PREDICT_RTL]} {
    fail "can't find $PREDICT_RTL -- fix PREDICT_RTL at the top of this script"
}
if {[current_bd_design -quiet] eq ""} {
    fail "no block design is open -- open it and run again"
}
if {[llength [get_bd_cells -quiet ball_detect_0]] == 0} {
    fail "ball_detect_0 isn't in the design -- run add_ball_detect.tcl first"
}
if {[llength [get_bd_cells -quiet ball_predict_0]]} {
    fail "ball_predict_0 is already in the design -- this script has been run before"
}

# ---------------------------------------------------------------------------
# 1. Add the Verilog file (linked, not copied)
# ---------------------------------------------------------------------------
if {[llength [get_files -quiet $PREDICT_RTL]] == 0} {
    add_files -norecurse -fileset sources_1 $PREDICT_RTL
}
update_compile_order -fileset sources_1
say "added $PREDICT_RTL"

# ---------------------------------------------------------------------------
# 2. Find what we connect to
# ---------------------------------------------------------------------------
set det [get_bd_cells ball_detect_0]

set zynq [get_bd_cells -quiet -filter {VLNV =~ "*zynq_ultra_ps_e*"}]
if {$zynq eq ""} { fail "couldn't find the Zynq MPSoC block" }

# ball_gpio (from add_ball_detect.tcl): we copy its AXI clock, reset and SmartConnect
set ref_gpio [get_bd_cells -quiet ball_gpio]
if {$ref_gpio eq ""} { fail "couldn't find ball_gpio (from add_ball_detect.tcl)" }

set ref_net [get_bd_intf_nets -of_objects [get_bd_intf_pins $ref_gpio/S_AXI]]
set smc ""
foreach p [get_bd_intf_pins -of_objects $ref_net] {
    set owner [get_bd_cells -of_objects $p]
    if {$owner ne $ref_gpio} { set smc $owner }
}
if {$smc eq ""} { fail "couldn't find the SmartConnect that ball_gpio is on" }

set pix_clk_net [get_bd_nets -of_objects [get_bd_pins $det/clk]]
set pix_rst_net [get_bd_nets -of_objects [get_bd_pins $det/resetn]]
set axi_clk_net [get_bd_nets -of_objects [get_bd_pins $ref_gpio/s_axi_aclk]]
set axi_rst_net [get_bd_nets -of_objects [get_bd_pins $ref_gpio/s_axi_aresetn]]

# ---------------------------------------------------------------------------
# 3. ball_predict module
# ---------------------------------------------------------------------------
set pr [create_bd_cell -type module -reference ball_predict ball_predict_0]
set_property CONFIG.LOOKAHEAD $LOOKAHEAD $pr

connect_bd_net -net $pix_clk_net [get_bd_pins $pr/clk]
connect_bd_net -net $pix_rst_net [get_bd_pins $pr/resetn]

# ball_detect outputs -> ball_predict inputs
foreach p {result_valid ball_found ball_x ball_y} {
    set n [get_bd_nets -quiet -of_objects [get_bd_pins $det/$p]]
    if {$n eq ""} {
        connect_bd_net [get_bd_pins $det/$p] [get_bd_pins $pr/$p]
    } else {
        connect_bd_net -net $n [get_bd_pins $pr/$p]
    }
}
say "ball_predict_0 connected to ball_detect_0 (LOOKAHEAD = $LOOKAHEAD frames)"

# ---------------------------------------------------------------------------
# 4. pred_gpio: both channels are 32-bit inputs
# ---------------------------------------------------------------------------
set gpio [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio pred_gpio]
set_property -dict [list \
    CONFIG.C_ALL_INPUTS    {1} \
    CONFIG.C_GPIO_WIDTH    {32} \
    CONFIG.C_IS_DUAL       {1} \
    CONFIG.C_ALL_INPUTS_2  {1} \
    CONFIG.C_GPIO2_WIDTH   {32} ] $gpio

connect_bd_net [get_bd_pins $pr/pred_word] [get_bd_pins $gpio/gpio_io_i]
connect_bd_net [get_bd_pins $pr/vel_word]  [get_bd_pins $gpio/gpio2_io_i]

connect_bd_net -net $axi_clk_net [get_bd_pins $gpio/s_axi_aclk]
connect_bd_net -net $axi_rst_net [get_bd_pins $gpio/s_axi_aresetn]

set nmi [get_property CONFIG.NUM_MI $smc]
set_property CONFIG.NUM_MI [expr {$nmi + 1}] $smc
set new_mi [format "M%02d_AXI" $nmi]
connect_bd_intf_net [get_bd_intf_pins $smc/$new_mi] [get_bd_intf_pins $gpio/S_AXI]
say "pred_gpio on $smc/$new_mi"

# address 0xB008_0000 (after the frame BRAM at 0xB004_0000, which is 256 KB)
set seg [get_bd_addr_segs $gpio/S_AXI/Reg]
if {[catch {
    assign_bd_address -offset 0xB0080000 -range 64K \
        -target_address_space [get_bd_addr_spaces $zynq/Data] $seg -force
}]} {
    say "couldn't force 0xB008_0000, letting Vivado pick an address"
    assign_bd_address $seg
}
foreach s [get_bd_addr_segs -of_objects [get_bd_addr_spaces $zynq/Data]] {
    if {[string match "*pred_gpio*" $s]} {
        say "pred_gpio address = [get_property OFFSET $s]   <- use this in ball_read.py (--pred-base)"
    }
}

# ---------------------------------------------------------------------------
# 5. Validate and save
# ---------------------------------------------------------------------------
regenerate_bd_layout
validate_bd_design
save_bd_design
say "block design updated and saved"

# ---------------------------------------------------------------------------
# 6. (optional) build. Incremental compile is turned off: the BASIC license
#    doesn't include it.
# ---------------------------------------------------------------------------
if {$BUILD} {
    foreach r {synth_1 impl_1} {
        set_property AUTO_INCREMENTAL_CHECKPOINT 0 [get_runs $r]
        set_property INCREMENTAL_CHECKPOINT {}    [get_runs $r]
    }
    say "building... (synthesis + implementation, this takes a while)"
    reset_run synth_1
    launch_runs impl_1 -to_step write_bitstream -jobs 4
    wait_on_run impl_1
    if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
        fail "implementation didn't finish -- check the Messages tab"
    }
    set impl_dir [get_property DIRECTORY [get_runs impl_1]]
    set old_dir [pwd]
    cd $impl_dir
    set f [open cam_track.bif w]
    puts $f "all: { [lindex [glob *.bit] 0] }"
    close $f
    exec bootgen -image cam_track.bif -arch zynqmp -process_bitstream bin -w
    file rename -force [lindex [glob *.bit.bin] 0] cam_track.bit.bin
    cd $old_dir
    say "done: $impl_dir/cam_track.bit.bin"
} else {
    say "BUILD = 0: run Generate Bitstream yourself, then make cam_track.bit.bin as before"
}
