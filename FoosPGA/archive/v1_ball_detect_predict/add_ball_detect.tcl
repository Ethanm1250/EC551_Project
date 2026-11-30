# =============================================================================
# add_ball_detect.tcl  --  adds ball_detect to the cam_track block design
# =============================================================================
#
# WHAT IT DOES
#   1. Adds ball_detect.v to the project as a design source.
#   2. Adds a ball_detect module to the block design and connects it to the
#      same clk, resetn and pix_* signals as capture_top's other users.
#   3. Adds a new AXI GPIO ("ball_gpio") so Linux can talk to it:
#        channel 1 (8-bit output) -> threshold      (starts at 200)
#        channel 2 (32-bit input) <- result_word    (x, y, found, count)
#   4. Adds one more master port to the AXI SmartConnect for ball_gpio and
#      puts it at address 0xB003_0000.
#   5. Validates and saves the block design.
#   6. Optionally (BUILD = 1) builds the bitstream and makes cam_track.bit.bin.
#
# HOW TO RUN
#   1. Open the cam_track project in Vivado and open its block design.
#   2. Save a copy first (File > Project > Save As, e.g. cam_ball) if you want
#      to keep the old design untouched.
#   3. Edit the two settings just below if needed.
#   4. In the Tcl Console:   source C:/path/to/add_ball_detect.tcl
#
#   Run it only ONCE per project. Running it twice would add a second copy.
#   (If that happens: Ctrl+Z in the diagram, or delete ball_detect_0 and
#   ball_gpio and set the SmartConnect's master count back by one.)
# =============================================================================

# ----------------------------- settings --------------------------------------
# Where ball_detect.v is. By default: found relative to this script, i.e.
#   <repo>/sw/scripts/add_ball_detect.tcl  ->  <repo>/hw/rtl/vision/ball_detect.v
# If yours is elsewhere, replace this with the full path (forward slashes).
set REPO      [file normalize [file join [file dirname [info script]] .. ..]]
set BALL_RTL  [file join $REPO hw rtl vision tracker ball_detect.v]

# Crop window (playfield) in pixels. Defaults = whole 640 x 400 picture.
set X_MIN 0
set X_MAX 639
set Y_MIN 0
set Y_MAX 399

# 1 = also build the bitstream (takes a while), 0 = stop after the block design
set BUILD 0

# 1 = also add 4 probes for ball_detect's outputs to the existing System ILA
set ADD_ILA_PROBES 1
# -----------------------------------------------------------------------------


proc say {msg} { puts "### add_ball_detect: $msg" }
proc fail {msg} { puts "### add_ball_detect: ERROR: $msg"; error $msg }

# ---------------------------------------------------------------------------
# 0. Checks
# ---------------------------------------------------------------------------
if {![file exists $BALL_RTL]} {
    fail "can't find $BALL_RTL -- fix BALL_RTL at the top of this script"
}
if {[current_bd_design -quiet] eq ""} {
    fail "no block design is open -- open it (IP INTEGRATOR > Open Block Design) and run again"
}
if {[llength [get_bd_cells -quiet ball_detect_0]]} {
    fail "ball_detect_0 is already in the design -- this script has been run before"
}

# ---------------------------------------------------------------------------
# 1. Add the Verilog file (linked, not copied, so edits in the repo count)
# ---------------------------------------------------------------------------
if {[llength [get_files -quiet $BALL_RTL]] == 0} {
    add_files -norecurse -fileset sources_1 $BALL_RTL
}
update_compile_order -fileset sources_1
say "added $BALL_RTL"

# ---------------------------------------------------------------------------
# 2. Find the existing blocks we connect to (by what they have, not by name)
# ---------------------------------------------------------------------------

# capture_top: the block with a pix_eof output
set cap ""
foreach c [get_bd_cells] {
    if {[llength [get_bd_pins -quiet $c/pix_eof]] && [llength [get_bd_pins -quiet $c/pix_data]]} {
        set cap $c
    }
}
if {$cap eq ""} { fail "couldn't find capture_top (no block with pix_eof and pix_data)" }
say "pixel source: $cap"

# the Zynq processor
set zynq [get_bd_cells -quiet -filter {VLNV =~ "*zynq_ultra_ps_e*"}]
if {$zynq eq ""} { fail "couldn't find the Zynq MPSoC block" }

# the existing AXI GPIO from Stage 3 (frame_to_bram's handshake)
set old_gpio [lindex [get_bd_cells -quiet -filter {VLNV =~ "*:axi_gpio:*"}] 0]
if {$old_gpio eq ""} { fail "couldn't find the Stage 3 AXI GPIO (axi_gpio_0)" }

# the SmartConnect that the old GPIO hangs off
set old_gpio_net [get_bd_intf_nets -of_objects [get_bd_intf_pins $old_gpio/S_AXI]]
set smc ""
foreach p [get_bd_intf_pins -of_objects $old_gpio_net] {
    set owner [get_bd_cells -of_objects $p]
    if {$owner ne $old_gpio} { set smc $owner }
}
if {$smc eq ""} { fail "couldn't find the SmartConnect that $old_gpio is connected to" }
say "AXI SmartConnect: $smc   (existing GPIO: $old_gpio)"

# clock / reset nets of the two clock domains
set pix_clk_net   [get_bd_nets -of_objects [get_bd_pins $cap/clk]]
set pix_rst_net   [get_bd_nets -of_objects [get_bd_pins $cap/resetn]]
set axi_clk_net   [get_bd_nets -of_objects [get_bd_pins $old_gpio/s_axi_aclk]]
set axi_rst_net   [get_bd_nets -of_objects [get_bd_pins $old_gpio/s_axi_aresetn]]

# ---------------------------------------------------------------------------
# 3. ball_detect module
# ---------------------------------------------------------------------------
set bd [create_bd_cell -type module -reference ball_detect ball_detect_0]
set_property -dict [list \
    CONFIG.X_MIN $X_MIN CONFIG.X_MAX $X_MAX \
    CONFIG.Y_MIN $Y_MIN CONFIG.Y_MAX $Y_MAX ] $bd

# clock and reset: same as capture_top (pl_clk1, 200 MHz)
connect_bd_net -net $pix_clk_net [get_bd_pins $bd/clk]
connect_bd_net -net $pix_rst_net [get_bd_pins $bd/resetn]

# pixel stream: each capture_top output also feeds ball_detect
foreach p {pix_valid pix_data pix_x pix_y pix_sof pix_eof} {
    set n [get_bd_nets -quiet -of_objects [get_bd_pins $cap/$p]]
    if {$n eq ""} {
        connect_bd_net [get_bd_pins $cap/$p] [get_bd_pins $bd/$p]
    } else {
        connect_bd_net -net $n [get_bd_pins $bd/$p]
    }
}
say "ball_detect_0 connected to $cap"

# ---------------------------------------------------------------------------
# 4. ball_gpio: threshold out (ch1), result in (ch2)
# ---------------------------------------------------------------------------
set gpio [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio ball_gpio]
set_property -dict [list \
    CONFIG.C_ALL_OUTPUTS   {1} \
    CONFIG.C_GPIO_WIDTH    {8} \
    CONFIG.C_DOUT_DEFAULT  {0x000000C8} \
    CONFIG.C_IS_DUAL       {1} \
    CONFIG.C_ALL_INPUTS_2  {1} \
    CONFIG.C_GPIO2_WIDTH   {32} ] $gpio

connect_bd_net [get_bd_pins $gpio/gpio_io_o]  [get_bd_pins $bd/threshold]
connect_bd_net [get_bd_pins $bd/result_word]  [get_bd_pins $gpio/gpio2_io_i]

# AXI side: same clock/reset as the other GPIO (pl_clk0)
connect_bd_net -net $axi_clk_net [get_bd_pins $gpio/s_axi_aclk]
connect_bd_net -net $axi_rst_net [get_bd_pins $gpio/s_axi_aresetn]

# one more master port on the SmartConnect
set nmi [get_property CONFIG.NUM_MI $smc]
set_property CONFIG.NUM_MI [expr {$nmi + 1}] $smc
set new_mi [format "M%02d_AXI" $nmi]
connect_bd_intf_net [get_bd_intf_pins $smc/$new_mi] [get_bd_intf_pins $gpio/S_AXI]
say "ball_gpio on $smc/$new_mi"

# address 0xB003_0000 (next to the Stage 3 GPIO at 0xB002_0000)
set seg [get_bd_addr_segs $gpio/S_AXI/Reg]
if {[catch {
    assign_bd_address -offset 0xB0030000 -range 64K \
        -target_address_space [get_bd_addr_spaces $zynq/Data] $seg -force
}]} {
    say "couldn't force 0xB003_0000, letting Vivado pick an address"
    assign_bd_address $seg
}
foreach s [get_bd_addr_segs -of_objects [get_bd_addr_spaces $zynq/Data]] {
    if {[string match "*ball_gpio*" $s]} {
        say "ball_gpio address = [get_property OFFSET $s]   <- use this in ball_read.py"
    }
}

# ---------------------------------------------------------------------------
# 5. (optional) ILA probes for the results
# ---------------------------------------------------------------------------
if {$ADD_ILA_PROBES} {
    set ila [lindex [get_bd_cells -quiet -filter {VLNV =~ "*system_ila*"}] 0]
    if {$ila eq ""} {
        say "no System ILA found, skipping probes"
    } elseif {[catch {
        set n [get_property CONFIG.C_NUM_OF_PROBES $ila]
        set_property CONFIG.C_NUM_OF_PROBES [expr {$n + 4}] $ila
        set i $n
        foreach p {ball_x ball_y ball_found result_valid} {
            connect_bd_net [get_bd_pins $bd/$p] [get_bd_pins $ila/probe$i]
            incr i
        }
        say "added ILA probes probe$n..probe[expr {$n + 3}] = ball_x, ball_y, ball_found, result_valid"
    } msg]} {
        say "couldn't add ILA probes automatically ($msg) -- add them by hand if you want them"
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
    say "BUILD = 0: run Generate Bitstream yourself, then make cam_track.bit.bin as in Stage 3"
}
