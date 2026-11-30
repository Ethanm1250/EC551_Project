# =============================================================================
# add_vision_tracker.tcl  --  swap the old ball blocks for the new tracker
# =============================================================================
#
# WHAT IT DOES
#   1. Removes the old blocks (whichever are there):
#        ball_detect_0, ball_gpio, ball_predict_0, pred_gpio, track_to_display_0
#      and drops ball_predict.v / track_to_display.v from the project (the
#      files stay on disk).
#   2. Adds the new Verilog files (all in hw/rtl/vision/tracker/):
#        vision_tracker.v  vision_regs.v  ball_detect.v  ball_track.v
#   3. Adds ONE block, vision_tracker_0, and connects it to:
#        - capture_top's clock, reset and pixel stream
#        - the AXI SmartConnect at 0xB003_0000 (the old ball_gpio address).
#          The SmartConnect gets a second clock (the pixel clock) and does
#          the clock crossing itself.
#        - the display: tracking_display_cdc's src_* inputs, and
#          display_pipeline's rod_x (instead of the old constant)
#   4. Validates and saves. Optionally (BUILD = 1) builds cam_track.bit.bin.
#
# HOW TO RUN
#   1. Copy the 4 .v files to  <repo>/hw/rtl/vision/tracker/  (ball_detect.v
#      replaces the old one) and this script to  <repo>/sw/scripts/.
#   2. Open the project and its block design. SAVE A COPY FIRST
#      (File > Project > Save As) -- this script deletes blocks.
#   3. Tcl Console:   source C:/.../FoosPGA/sw/scripts/add_vision_tracker.tcl
#   Run it once. If it stops with an error, read the message: nothing after
#   that point was changed. Ctrl+Z in the diagram undoes the rest.
# =============================================================================

# ----------------------------- settings --------------------------------------
set REPO    [file normalize [file join [file dirname [info script]] .. ..]]
set RTL_DIR [file join $REPO hw rtl vision tracker]
set FILES   {vision_tracker.v vision_regs.v ball_detect.v ball_track.v}

set ADDRESS 0xB0030000  ;# where Linux finds the registers (vision.py --base)

set BUILD 0             ;# 1 = also build the bitstream and make cam_track.bit.bin
# -----------------------------------------------------------------------------

proc say  {msg} { puts "### add_vision_tracker: $msg" }
proc fail {msg} { puts "### add_vision_tracker: ERROR: $msg"; error $msg }

# connect pin "from" to pin "to", reusing the net "from" is already on
proc hook {from to} {
    set fp [get_bd_pins -quiet $from]
    set tp [get_bd_pins -quiet $to]
    if {$fp eq ""} { fail "pin $from not found" }
    if {$tp eq ""} { fail "pin $to not found" }
    set n [get_bd_nets -quiet -of_objects $fp]
    if {$n eq ""} { connect_bd_net $fp $tp } else { connect_bd_net -net $n $tp }
}

# disconnect whatever net is on pin p (if any)
proc unhook {p} {
    set pin [get_bd_pins -quiet $p]
    if {$pin eq ""} { return }
    set n [get_bd_nets -quiet -of_objects $pin]
    if {$n ne ""} { disconnect_bd_net $n $pin }
}

# ---------------------------------------------------------------------------
# 0. Checks
# ---------------------------------------------------------------------------
foreach f $FILES {
    if {![file exists [file join $RTL_DIR $f]]} {
        fail "can't find [file join $RTL_DIR $f] -- copy the new .v files there first"
    }
}
if {[current_bd_design -quiet] eq ""} { fail "no block design is open" }
if {[llength [get_bd_cells -quiet vision_tracker_0]]} {
    fail "vision_tracker_0 is already in the design -- this script has been run before"
}

set zynq [get_bd_cells -quiet -filter {VLNV =~ "*zynq_ultra_ps_e*"}]
if {$zynq eq ""} { fail "couldn't find the Zynq MPSoC block" }

# capture_top: the block whose pix_eof is an OUTPUT
set cap ""
foreach c [get_bd_cells] {
    set p [get_bd_pins -quiet $c/pix_eof]
    if {$p ne "" && [get_property DIR $p] eq "O"} { set cap $c }
}
if {$cap eq ""} { fail "couldn't find capture_top (no block with a pix_eof output)" }
say "pixel source: $cap"

# ---------------------------------------------------------------------------
# 1. Remove the old blocks
# ---------------------------------------------------------------------------
set old {}
foreach name {ball_detect_0 ball_gpio ball_predict_0 pred_gpio track_to_display_0} {
    if {[llength [get_bd_cells -quiet $name]]} { lappend old [get_bd_cells $name] }
}
if {[llength $old]} {
    delete_bd_objs $old
    say "removed: [join $old {, }]"
} else {
    say "no old ball blocks found (fine)"
}

foreach f {ball_predict.v track_to_display.v} {
    set pf [get_files -quiet */$f]
    if {[llength $pf]} {
        remove_files $pf
        say "removed $f from the project (still on disk)"
    }
}

# ---------------------------------------------------------------------------
# 2. Add the Verilog files (linked, not copied)
# ---------------------------------------------------------------------------
foreach f $FILES {
    set p [file normalize [file join $RTL_DIR $f]]
    if {[llength [get_files -quiet $p]] == 0} { add_files -norecurse -fileset sources_1 $p }
}
update_compile_order -fileset sources_1
say "added [join $FILES {, }]"

# ---------------------------------------------------------------------------
# 3. vision_tracker_0: clock, reset, pixels
# ---------------------------------------------------------------------------
set vt [create_bd_cell -type module -reference vision_tracker vision_tracker_0]

hook $cap/clk    $vt/clk
hook $cap/resetn $vt/resetn
foreach p {pix_valid pix_data pix_x pix_y pix_sof pix_eof} { hook $cap/$p $vt/$p }
say "vision_tracker_0 connected to $cap"

set pix_clk_net [get_bd_nets -of_objects [get_bd_pins $cap/clk]]

# ---------------------------------------------------------------------------
# 4. AXI: a SmartConnect port + a second clock on the SmartConnect
# ---------------------------------------------------------------------------
# the SmartConnect: the one the remaining AXI GPIO (frame handshake) hangs off
set gp [lindex [get_bd_cells -quiet -filter {VLNV =~ "*:axi_gpio:*"}] 0]
if {$gp eq ""} { fail "couldn't find the frame-handshake AXI GPIO (axi_gpio_0)" }
set smc ""
foreach p [get_bd_intf_pins -of_objects [get_bd_intf_nets -of_objects [get_bd_intf_pins $gp/S_AXI]]] {
    set owner [get_bd_cells -of_objects $p]
    if {$owner ne $gp} { set smc $owner }
}
if {$smc eq ""} { fail "couldn't find the SmartConnect that $gp is on" }
say "SmartConnect: $smc"

# master ports left empty by the deleted GPIOs
set nmi [get_property CONFIG.NUM_MI $smc]
set free {}
for {set i 0} {$i < $nmi} {incr i} {
    set mp [get_bd_intf_pins $smc/[format M%02d_AXI $i]]
    if {[llength [get_bd_intf_nets -quiet -of_objects $mp]] == 0} { lappend free $i }
}
if {[llength $free] == 0} {
    set_property CONFIG.NUM_MI [expr {$nmi + 1}] $smc      ;# none free: add one
    set port $nmi
    set nmi [expr {$nmi + 1}]
} else {
    set port [lindex $free 0]                              ;# reuse the first free one
    set free [lrange $free 1 end]
}
connect_bd_intf_net [get_bd_intf_pins $smc/[format M%02d_AXI $port]] [get_bd_intf_pins $vt/s_axi]
say "vision_tracker_0/s_axi on $smc/[format M%02d_AXI $port]"

# drop empty ports at the end (an unconnected SmartConnect port is an error)
while {[llength $free] && [lindex $free end] == $nmi - 1} {
    set nmi [expr {$nmi - 1}]
    set free [lrange $free 0 end-1]
    set_property CONFIG.NUM_MI $nmi $smc
}
if {[llength $free]} {
    fail "$smc still has empty ports in the middle ($free). Connect or remove them by hand, then run the rest."
}

# a clock input on the SmartConnect for the pixel clock (if it hasn't got one)
set has_pix_clk 0
foreach p [get_bd_pins -quiet -of_objects $smc -filter {TYPE == clk}] {
    if {[get_bd_nets -quiet -of_objects $p] eq $pix_clk_net} { set has_pix_clk 1 }
}
if {!$has_pix_clk} {
    set nclk [get_property CONFIG.NUM_CLKS $smc]
    set_property CONFIG.NUM_CLKS [expr {$nclk + 1}] $smc
    connect_bd_net -net $pix_clk_net [get_bd_pins $smc/aclk$nclk]
    say "$smc: added aclk$nclk = pixel clock (the SmartConnect crosses clocks for us)"
}

# address
set seg [get_bd_addr_segs -quiet $vt/s_axi/*]
if {$seg eq ""} { fail "vision_tracker_0/s_axi has no address block -- did Vivado see it as AXI4-Lite?" }
if {[catch {
    assign_bd_address -offset $ADDRESS -range 64K \
        -target_address_space [get_bd_addr_spaces $zynq/Data] $seg -force
}]} {
    say "couldn't place it at $ADDRESS, letting Vivado pick"
    assign_bd_address $seg
}
foreach s [get_bd_addr_segs -of_objects [get_bd_addr_spaces $zynq/Data]] {
    if {[string match "*vision_tracker*" $s]} {
        say "vision_tracker_0 address = [get_property OFFSET $s]   <- vision.py --base"
    }
}

# ---------------------------------------------------------------------------
# 5. Display: tracker outputs -> tracking_display_cdc, rod_x -> display_pipeline
# ---------------------------------------------------------------------------
set cdc [get_bd_cells -quiet tracking_display_cdc_0]
if {$cdc eq ""} {
    say "no tracking_display_cdc_0 (display not added yet) -- skipping the display"
} else {
    foreach {from to} {
        trk_valid src_trk_valid     trk_state src_trk_state   trk_x src_trk_x   trk_y src_trk_y
        trk_vx src_trk_vx           trk_vy src_trk_vy         pred_valid src_pred_valid
        pred_y src_pred_y           pred_frames src_pred_frames
        evt_bounce src_evt_bounce   evt_hit src_evt_hit       trk_frame src_trk_frame
        win_x0 src_win_x0  win_x1 src_win_x1  win_y0 src_win_y0  win_y1 src_win_y1  win_all src_win_all
    } {
        unhook $cdc/$to
        hook $vt/$from $cdc/$to
    }
    say "tracker -> $cdc connected"

    set dp [get_bd_cells -quiet display_pipeline_0]
    if {$dp ne ""} {
        unhook $dp/rod_x
        hook $vt/rod_x $dp/rod_x
        set c [get_bd_cells -quiet disp_rod_x]
        if {$c ne ""} { delete_bd_objs $c }
        say "display rod line now follows the TRK_ROD register"
    }
}

# ---------------------------------------------------------------------------
# 6. Validate and save
# ---------------------------------------------------------------------------
regenerate_bd_layout
validate_bd_design
save_bd_design
say "block design updated and saved"

# ---------------------------------------------------------------------------
# 7. (optional) build the bitstream and make cam_track.bit.bin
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
    set bit [lindex [glob *.bit] 0]
    file delete -force cam_track.bit.bin ${bit}.bin
    set f [open cam_track.bif w]
    puts $f "all: { $bit }"
    close $f
    exec bootgen -image cam_track.bif -arch zynqmp -process_bitstream bin -w
    file rename -force ${bit}.bin cam_track.bit.bin
    cd $old_dir
    say "done: $impl_dir/cam_track.bit.bin"
    say "check the utilization report: URAM should be 8 (the background memory)"
} else {
    say "BUILD = 0: run Generate Bitstream yourself, then make cam_track.bit.bin as before"
}
