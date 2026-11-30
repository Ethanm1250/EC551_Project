# =============================================================================
# add_display.tcl  --  adds the display (DisplayPort output) to the block design
# =============================================================================
#
# WHAT IT ADDS (Michael's display, connected to our camera + tracker)
#
#   camera side (pl_clk1, 200 MHz)              display side (148.5 MHz, new)
#   ------------------------------              -----------------------------
#   capture_top pix_* ─────────────► display_framebuffer ─────► display_pipeline ──► Zynq
#   ball_detect_0 ─┐                   (live picture,      ▲    (2x scaled image   DisplayPort
#   ball_predict_0 ┴► track_to_display  two clocks)        │     + overlay)        live video
#                         │                                │          ▲
#                         └──► tracking_display_cdc ───────┘          │
#                              (Michael's clock crossing)       VTC IP (1080p timing)
#                                                                     ▲
#   pl_clk0 (100 MHz) ──► clk_wiz_disp ──► 148.5 MHz ─────────────────┘
#
#   - Zynq: turns on the DisplayPort "live video" input (PSU__USE__VIDEO)
#   - clk_wiz_disp: 148.5 MHz pixel clock for 1920x1080 @ 60 Hz
#   - disp_rst: reset block for the display clock
#   - v_tc_disp: AMD Video Timing Controller, 1080p, no AXI (same as Michael's)
#   - Michael's modules: display_pipeline, tracking_display_cdc,
#     display_frame_commit (unchanged)
#   - two new modules: display_framebuffer (live camera picture, replaces
#     temp_framebuffer) and track_to_display (ball_detect/ball_predict -> the
#     tracking signals the display expects)
#   - a timing constraints file telling Vivado the three clocks are unrelated
#
# NEEDS: add_ball_detect.tcl and add_ball_predict.tcl already run.
#
# HOW TO RUN
#   1. Put the files from this zip in your repo:
#        hw/rtl/display/*.v                       (6 files)
#        hw/constraints/display_timing.xdc
#        sw/scripts/add_display.tcl               (this script)
#   2. Open the project and its block design. Save a copy first.
#   3. Tcl Console:  source C:/.../FoosPGA/sw/scripts/add_display.tcl
#   Run it only ONCE per project.
#
# BLOCK RAM NOTE
#   display_framebuffer needs ~60 block RAMs, frame_to_bram ~64, of 144. If
#   implementation says it ran out of RAMB36, the quickest fix is to remove
#   frame_to_bram's memory (the Python snapshot path) for the display build.
# =============================================================================

# ----------------------------- settings --------------------------------------
set REPO     [file normalize [file join [file dirname [info script]] .. ..]]
set DISP_DIR [file join $REPO hw rtl display]
set XDC      [file join $REPO hw constraints display_timing.xdc]

set ROD_X      600     ;# x of the rod line the display draws (0..639)
set OVERLAY_EN 31      ;# 5 bits: 1 crosshair, 2 trail, 4 search box, 8 prediction, 16 rod line

set BUILD 0            ;# 1 = also build the bitstream and make cam_track.bit.bin
# -----------------------------------------------------------------------------

proc say  {msg} { puts "### add_display: $msg" }
proc fail {msg} { puts "### add_display: ERROR: $msg"; error $msg }

# connect pin "from" to pin "to", reusing the net "from" is already on
proc hook {from to} {
    set fp [get_bd_pins -quiet $from]
    set tp [get_bd_pins -quiet $to]
    if {$fp eq ""} { fail "pin $from not found" }
    if {$tp eq ""} { fail "pin $to not found" }
    set n [get_bd_nets -quiet -of_objects $fp]
    if {$n eq ""} { connect_bd_net $fp $tp } else { connect_bd_net -net $n $tp }
}

# ---------------------------------------------------------------------------
# 0. Checks
# ---------------------------------------------------------------------------
set FILES {display_v2.v display.v display_overlay.v tracking_display_cdc.v
           display_framebuffer.v track_to_display.v}
foreach f $FILES {
    if {![file exists [file join $DISP_DIR $f]]} {
        fail "can't find [file join $DISP_DIR $f] -- put the display files in hw/rtl/display/"
    }
}
if {[current_bd_design -quiet] eq ""}                       { fail "no block design is open" }
if {[llength [get_bd_cells -quiet ball_detect_0]]  == 0}    { fail "run add_ball_detect.tcl first" }
if {[llength [get_bd_cells -quiet ball_predict_0]] == 0}    { fail "run add_ball_predict.tcl first" }
if {[llength [get_bd_cells -quiet display_pipeline_0]]}     { fail "the display is already in this design" }

# ---------------------------------------------------------------------------
# 1. Add the Verilog files (linked, not copied) and the timing constraints
# ---------------------------------------------------------------------------
foreach f $FILES {
    set p [file join $DISP_DIR $f]
    if {[llength [get_files -quiet $p]] == 0} { add_files -norecurse -fileset sources_1 $p }
}
update_compile_order -fileset sources_1
if {[file exists $XDC] && [llength [get_files -quiet $XDC]] == 0} {
    add_files -norecurse -fileset constrs_1 $XDC
    set_property USED_IN_SYNTHESIS false [get_files $XDC]
    say "added $XDC"
} elseif {![file exists $XDC]} {
    say "WARNING: $XDC not found -- timing across clocks will be reported wrong"
}
say "added the display Verilog files"

# ---------------------------------------------------------------------------
# 2. Find what we connect to
# ---------------------------------------------------------------------------
set zynq [get_bd_cells -quiet -filter {VLNV =~ "*zynq_ultra_ps_e*"}]
if {$zynq eq ""} { fail "couldn't find the Zynq MPSoC block" }

# capture_top: the block whose pix_eof is an OUTPUT (ball_detect has it as an input)
set cap ""
foreach c [get_bd_cells] {
    set p [get_bd_pins -quiet $c/pix_eof]
    if {$p ne "" && [get_property DIR $p] eq "O"} { set cap $c }
}
if {$cap eq ""} { fail "couldn't find capture_top" }

set det  [get_bd_cells ball_detect_0]
set pred [get_bd_cells ball_predict_0]

# camera-side active-HIGH reset: the peripheral_reset pin of the reset block
# that drives capture_top's resetn
set cap_rstn_net [get_bd_nets -of_objects [get_bd_pins $cap/resetn]]
set pix_rst_blk ""
foreach p [get_bd_pins -of_objects $cap_rstn_net] {
    if {[get_property DIR $p] eq "O"} { set pix_rst_blk [get_bd_cells -of_objects $p] }
}
if {$pix_rst_blk eq "" || [llength [get_bd_pins -quiet $pix_rst_blk/peripheral_reset]] == 0} {
    fail "couldn't find the reset block that drives $cap/resetn"
}
say "camera side: $cap, reset block $pix_rst_blk"

# ---------------------------------------------------------------------------
# 3. Zynq: turn on the DisplayPort live video input
# ---------------------------------------------------------------------------
set_property CONFIG.PSU__USE__VIDEO {1} $zynq
if {[llength [get_bd_pins -quiet $zynq/dp_video_in_clk]] == 0} {
    fail "turning on PSU__USE__VIDEO didn't create dp_video_in_clk on the Zynq block"
}
say "Zynq DisplayPort live video input enabled"

# ---------------------------------------------------------------------------
# 4. Display clock (148.5 MHz) and its reset
# ---------------------------------------------------------------------------
set cw [create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wiz clk_wiz_disp]
set_property -dict [list \
    CONFIG.PRIM_SOURCE                {Global_buffer} \
    CONFIG.PRIM_IN_FREQ               {99.999001} \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ {148.500} \
    CONFIG.NUM_OUT_CLKS               {1} \
    CONFIG.USE_LOCKED                 {true} \
    CONFIG.USE_RESET                  {true} \
    CONFIG.RESET_TYPE                 {ACTIVE_LOW} \
    CONFIG.RESET_PORT                 {resetn} ] $cw
hook $zynq/pl_clk0    $cw/clk_in1
hook $zynq/pl_resetn0 $cw/resetn
set DCLK $cw/clk_out1

set dr [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset disp_rst]
catch { set_property CONFIG.C_EXT_RESET_HIGH {0} $dr }
hook $DCLK            $dr/slowest_sync_clk
hook $zynq/pl_resetn0 $dr/ext_reset_in
hook $cw/locked       $dr/dcm_locked
set DRST  $dr/peripheral_reset      ;# active high, for Michael's modules
set DRSTN $dr/peripheral_aresetn    ;# active low, for the VTC

# ---------------------------------------------------------------------------
# 5. Constants
# ---------------------------------------------------------------------------
proc const {name width value} {
    set c [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant $name]
    set_property -dict [list CONFIG.CONST_WIDTH $width CONFIG.CONST_VAL $value] $c
    return $c
}
set c_one  [const disp_const_one  1  1]
set c_zero [const disp_const_zero 1  0]
set c_rod  [const disp_rod_x      10 $ROD_X]
set c_ovl  [const disp_overlay_en 5  $OVERLAY_EN]

# ---------------------------------------------------------------------------
# 6. Video Timing Controller (1080p, same settings as Michael's design)
# ---------------------------------------------------------------------------
set vtc [create_bd_cell -type ip -vlnv xilinx.com:ip:v_tc v_tc_disp]
set_property -dict [list \
    CONFIG.HAS_AXI4_LITE    {false} \
    CONFIG.VIDEO_MODE       {1080p} \
    CONFIG.enable_detection {false} ] $vtc
hook $DCLK        $vtc/clk
hook $DRSTN       $vtc/resetn
hook $c_one/dout  $vtc/clken
hook $c_one/dout  $vtc/gen_clken
hook $c_zero/dout $vtc/sof_state

# ---------------------------------------------------------------------------
# 7. Modules
# ---------------------------------------------------------------------------
set fb   [create_bd_cell -type module -reference display_framebuffer  display_framebuffer_0]
set t2d  [create_bd_cell -type module -reference track_to_display     track_to_display_0]
set cdc  [create_bd_cell -type module -reference tracking_display_cdc tracking_display_cdc_0]
set fc   [create_bd_cell -type module -reference display_frame_commit display_frame_commit_0]
set dp   [create_bd_cell -type module -reference display_pipeline     display_pipeline_0]

# track_to_display uses the same crop window and lookahead as the tracker
set_property -dict [list \
    CONFIG.X_MIN     [get_property CONFIG.X_MIN $det] \
    CONFIG.X_MAX     [get_property CONFIG.X_MAX $det] \
    CONFIG.Y_MIN     [get_property CONFIG.Y_MIN $det] \
    CONFIG.Y_MAX     [get_property CONFIG.Y_MAX $det] \
    CONFIG.LOOKAHEAD [get_property CONFIG.LOOKAHEAD $pred] ] $t2d

# ---- display_framebuffer: camera writes, display reads ----
hook $cap/clk $fb/wr_clk
foreach p {pix_valid pix_data pix_x pix_y} { hook $cap/$p $fb/$p }
hook $DCLK $fb/clk

# ---- track_to_display: camera clock, fed by ball_detect + ball_predict ----
hook $det/clk    $t2d/clk
hook $det/resetn $t2d/resetn
foreach p {ball_found ball_x ball_y} { hook $det/$p $t2d/$p }
foreach p {pred_ready pred_valid pred_y vel_x vel_y} { hook $pred/$p $t2d/$p }

# ---- tracking_display_cdc: camera clock in, display clock out ----
hook $cap/clk                         $cdc/src_clk
hook $pix_rst_blk/peripheral_reset    $cdc/src_rst
foreach {from to} {
    trk_valid src_trk_valid   trk_state src_trk_state   trk_x src_trk_x   trk_y src_trk_y
    trk_vx src_trk_vx         trk_vy src_trk_vy         trk_pred_valid src_pred_valid
    trk_pred_y src_pred_y     pred_frames src_pred_frames
    evt_bounce src_evt_bounce evt_hit src_evt_hit       trk_frame src_trk_frame
    win_x0 src_win_x0 win_x1 src_win_x1 win_y0 src_win_y0 win_y1 src_win_y1 win_all src_win_all
} { hook $t2d/$from $cdc/$to }
hook $DCLK $cdc/dst_clk
hook $DRST $cdc/dst_rst

# ---- display_frame_commit: one pulse per display frame ----
hook $DCLK           $fc/clk
hook $DRST           $fc/rst
hook $vtc/vsync_out  $fc/vtc_vsync
hook $fc/frame_commit $cdc/dst_frame_commit

# ---- display_pipeline ----
hook $DCLK $dp/clk
hook $DRST $dp/rst
hook $dp/fb_rd_addr $fb/rd_addr
hook $dp/fb_rd_en   $fb/rd_en
hook $fb/rd_data    $dp/fb_rd_data
foreach {from to} {
    dst_track_update track_update  dst_trk_state trk_state  dst_trk_x trk_x  dst_trk_y trk_y
    dst_pred_valid pred_valid      dst_pred_y pred_y
    dst_win_x0 win_x0  dst_win_x1 win_x1  dst_win_y0 win_y0  dst_win_y1 win_y1  dst_win_all win_all
} { hook $cdc/$from $dp/$to }
hook $c_rod/dout $dp/rod_x
hook $c_ovl/dout $dp/overlay_en
hook $vtc/active_video_out $dp/vtc_active_video
hook $vtc/hsync_out        $dp/vtc_hsync
hook $vtc/vsync_out        $dp/vtc_vsync

# ---- to the Zynq DisplayPort live input ----
hook $DCLK          $zynq/dp_video_in_clk
hook $dp/dp_pixel   $zynq/dp_live_video_in_pixel1
hook $dp/dp_de      $zynq/dp_live_video_in_de
hook $dp/dp_hsync   $zynq/dp_live_video_in_hsync
hook $dp/dp_vsync   $zynq/dp_live_video_in_vsync
say "display connected"

# ---------------------------------------------------------------------------
# 8. Validate and save
# ---------------------------------------------------------------------------
regenerate_bd_layout
validate_bd_design
save_bd_design
say "block design updated and saved"

# ---------------------------------------------------------------------------
# 9. (optional) build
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
    say "check Reports > Timing: WNS should be >= 0"
} else {
    say "BUILD = 0: run Generate Bitstream yourself, then make cam_track.bit.bin as before"
}
