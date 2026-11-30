# =============================================================================
# update_vision_v6.tcl  --  vision tracker v6: track log, predicted path, text
# =============================================================================
#
# Run this on a block design that already has vision_tracker_0, the display
# (display_pipeline_0) and tracking_display_cdc_0. Works from v3, v4 or v5. It:
#   1. refreshes vision_tracker_0 and display_pipeline_0 from their new Verilog
#      (and adds the new display files to the project)
#   2. connects what isn't connected yet:
#        vision_tracker_0 -> display_pipeline_0:  mask_lines mask_slopes show_masks
#                                                 wall_lines disp_ctrl
#                                                 hud_we hud_waddr hud_wdata
#        vision_tracker_0's clock                -> display_pipeline_0/hud_wclk
#        tracking_display_cdc_0 dst_trk_vx/vy    -> display_pipeline_0 trk_vx/vy
#   3. validates and saves (BUILD = 1 also builds cam_track.bit.bin and
#      reports the timing)
#
# BEFORE RUNNING: copy the new files over the old ones
#   hw/rtl/vision/tracker/  ball_detect.v  ball_track.v  vision_regs.v
#                           vision_tracker.v  track_log.v (NEW)
#   hw/rtl/display/         display_overlay.v  display_v2.v
#                           hud_path.v  hud_text.v  hud_font.v (NEW)
# Then in the Tcl Console:
#   source C:/Users/ethan/Desktop/Senior_Design/Vivado/FoosPGA/sw/scripts/update_vision_v6.tcl
# =============================================================================

set BUILD 0      ;# 1 = also build the bitstream and make cam_track.bit.bin

proc say  {msg} { puts "### update_vision_v6: $msg" }
proc fail {msg} { puts "### update_vision_v6: ERROR: $msg"; error $msg }

if {[current_bd_design -quiet] eq ""} { fail "no block design is open" }
foreach c {vision_tracker_0 display_pipeline_0} {
    if {[get_bd_cells -quiet $c] eq ""} { fail "can't find $c in the block design" }
}

# ---------------------------------------------------------------------------
# 1. Add the new files (next to the old ones), refresh the two blocks
# ---------------------------------------------------------------------------
proc add_next_to {old_name new_names} {
    set old [get_files -quiet -of_objects [get_filesets sources_1] */$old_name]
    if {$old eq ""} { fail "can't find $old_name in the project" }
    set dir [file dirname [lindex $old 0]]
    foreach n $new_names {
        set f [file join $dir $n]
        if {![file exists $f]} { fail "$f is missing -- copy the v6 files first" }
        if {[get_files -quiet $f] eq ""} {
            add_files -norecurse -fileset sources_1 $f
            say "added $n"
        }
    }
}
add_next_to vision_tracker.v {track_log.v}
add_next_to display_v2.v {hud_path.v hud_text.v hud_font.v}
update_compile_order -fileset sources_1
foreach c {vision_tracker_0 display_pipeline_0} {
    set ip [get_ips -quiet *_${c}_*]
    if {$ip eq ""} { set ip [get_ips -quiet *${c}*] }
    if {$ip eq ""} { fail "can't find the IP behind $c" }
    update_module_reference $ip
    say "refreshed $c ($ip)"
}

# ---------------------------------------------------------------------------
# 2. Connect the new signals (only the ones not connected yet)
# ---------------------------------------------------------------------------
proc hook_once {from to} {
    set f [get_bd_pins -quiet $from]
    set t [get_bd_pins -quiet $to]
    if {$f eq "" || $t eq ""} { fail "pin $from or $to missing -- are the v6 files in place?" }
    if {[get_bd_nets -quiet -of_objects $t] eq ""} {
        connect_bd_net $f $t
        say "connected $from -> $to"
    } else {
        say "$to already connected"
    }
}
foreach p {mask_lines mask_slopes show_masks wall_lines disp_ctrl hud_we hud_waddr hud_wdata} {
    hook_once vision_tracker_0/$p display_pipeline_0/$p
}
set cdc [get_bd_cells -quiet tracking_display_cdc_0]
if {$cdc eq ""} { set cdc [lindex [get_bd_cells -quiet -hier -filter {REF_NAME == tracking_display_cdc}] 0] }
if {$cdc eq ""} { fail "can't find tracking_display_cdc in the block design" }
hook_once $cdc/dst_trk_vx display_pipeline_0/trk_vx
hook_once $cdc/dst_trk_vy display_pipeline_0/trk_vy

# The text memory is written in the vision tracker's clock domain
set wclk [get_bd_pins display_pipeline_0/hud_wclk]
if {[get_bd_nets -quiet -of_objects $wclk] eq ""} {
    set vnet [get_bd_nets -of_objects [get_bd_pins vision_tracker_0/clk]]
    connect_bd_net -net $vnet $wclk
    say "connected vision_tracker_0's clock -> display_pipeline_0/hud_wclk"
}
# (Vivado may want the clock's frequency on the new pin: copy it over)
catch {
    set hz [get_property CONFIG.FREQ_HZ [get_bd_pins vision_tracker_0/clk]]
    set_property CONFIG.FREQ_HZ $hz $wclk
}

# ---------------------------------------------------------------------------
# 3. Validate, save, (build)
# ---------------------------------------------------------------------------
validate_bd_design
save_bd_design
say "block design updated and saved"

if {$BUILD} {
    foreach r {synth_1 impl_1} {
        set_property AUTO_INCREMENTAL_CHECKPOINT 0 [get_runs $r]
        set_property INCREMENTAL_CHECKPOINT {}    [get_runs $r]
    }
    reset_run synth_1
    launch_runs impl_1 -to_step write_bitstream -jobs 4
    wait_on_run impl_1
    if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { fail "implementation didn't finish" }
    set old_dir [pwd]
    cd [get_property DIRECTORY [get_runs impl_1]]
    set bit [lindex [glob *.bit] 0]
    file delete -force cam_track.bit.bin ${bit}.bin
    set f [open cam_track.bif w]; puts $f "all: { $bit }"; close $f
    exec bootgen -image cam_track.bif -arch zynqmp -process_bitstream bin -w
    file rename -force ${bit}.bin cam_track.bit.bin
    say "done: [pwd]/cam_track.bit.bin"
    set wns [get_property STATS.WNS [get_runs impl_1]]
    if {$wns < 0} {
        say "WARNING: timing NOT met (WNS = $wns ns). Open the timing report before using this bitstream."
    } else {
        say "timing met (WNS = $wns ns)"
    }
    cd $old_dir
} else {
    say "now Generate Bitstream, then make cam_track.bit.bin (README_workflow.md, section 8)"
    say "check the timing summary (WNS >= 0)"
}
