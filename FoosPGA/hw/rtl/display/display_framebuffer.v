// =============================================================================
// display_framebuffer.v  --  live camera picture for the display
// =============================================================================
//
// WHAT IT DOES
//   Replaces temp_framebuffer (which showed a fixed test image from a .mem
//   file) with the LIVE camera picture.
//
//   It is one 640 x 400 x 8-bit memory with two sides, each on its own clock:
//
//     write side (camera clock, 200 MHz): every camera pixel from capture_top
//         is written to address  y * 640 + x
//     read side  (display clock, 148.5 MHz): exactly the same ports and timing
//         as temp_framebuffer, so display_pipeline doesn't change at all:
//         rd_en + rd_addr in, rd_data out two clocks later
//
//   A memory with two clocks is a normal FPGA block RAM feature, so no extra
//   clock-crossing logic is needed for the pixels.
//
// KNOWN SIMPLIFICATION
//   The display reads while the camera writes, so when the ball moves fast
//   you may see a "tear" (top part from the new frame, bottom from the old
//   one). Fine for now. Fix later with two buffers (double buffering).
//
// SIZE
//   256,000 bytes = about 60 of the chip's 144 block RAMs. The Stage 3
//   frame_to_bram memory uses about 64 more, so this is a tight fit. If
//   implementation runs out of block RAM, see the note in add_display.tcl.
// =============================================================================

`timescale 1ns / 1ps    // time units for simulation; ignored when building hardware

module display_framebuffer #(
    parameter WIDTH  = 640,
    parameter HEIGHT = 400
) (
    // ---- write side: camera pixels (capture_top, 200 MHz) ----
    input             wr_clk,
    input             pix_valid,
    input       [7:0] pix_data,
    input      [10:0] pix_x,
    input      [10:0] pix_y,

    // ---- read side: display_pipeline (148.5 MHz), same as temp_framebuffer ----
    input             clk,
    input             rd_en,
    input      [17:0] rd_addr,
    output reg  [7:0] rd_data
);

    // The memory itself. Vivado turns this into block RAM.
    reg [7:0] mem [0:WIDTH*HEIGHT-1];

    // -------------------------------------------------------------------------
    // Write side
    //   address = y * 640 + x.  640 = 512 + 128, so y*640 is two shifts and an
    //   add (Vivado does this for us from the * with a constant).
    // -------------------------------------------------------------------------
    wire        in_picture = (pix_x < WIDTH) && (pix_y < HEIGHT);
    wire [17:0] wr_addr    = pix_y * WIDTH + pix_x;

    always @(posedge wr_clk) begin
        if (pix_valid && in_picture)
            mem[wr_addr] <= pix_data;
    end

    // -------------------------------------------------------------------------
    // Read side: two clocks of latency, exactly like temp_framebuffer
    //   edge 1: read the memory   edge 2: register the output
    // -------------------------------------------------------------------------
    reg [7:0] read_stage1;

    always @(posedge clk) begin
        if (rd_en)
            read_stage1 <= mem[rd_addr];
        rd_data <= read_stage1;
    end

endmodule
