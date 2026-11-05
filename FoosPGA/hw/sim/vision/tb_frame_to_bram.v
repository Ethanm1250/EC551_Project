// =============================================================================
// tb_frame_to_bram.v  --  testbench for frame_to_bram
// =============================================================================
//
// WHAT IT CHECKS
//   - A fake camera sends frames: 640 pixels per line, a gap, 400 lines, a gap.
//     Every pixel's value depends on (x, y) AND the frame number, so we can
//     tell which frame each stored pixel came from.
//   - We act like Python: raise capture_req in the MIDDLE of a frame, wait for
//     capture_done, check the RAM, drop capture_req, and do it all again.
//   - The RAM must hold exactly ONE complete frame (no mix of two frames),
//     and that frame must start AFTER the request.
//   - Nothing may be written while capture_done = 1.
//
// RUN (Vivado):   set as sim top, then "run all" in the Tcl Console
// RUN (iverilog): iverilog -o tb tb_frame_to_bram.v ../rtl/vision/frame_to_bram.v && vvp tb
// =============================================================================

`timescale 1ns / 1ps

module tb_frame_to_bram;

    localparam W = 640;
    localparam H = 400;
    localparam LINE_GAP  = 50;      // idle clocks after each line (real camera: ~1180)
    localparam FRAME_GAP = 2000;    // idle clocks between frames

    reg clk = 0;
    always #2.5 clk = ~clk;         // 200 MHz

    reg resetn = 0;

    // Pixel stream (what capture_top would give us)
    reg        pix_valid = 0;
    reg  [7:0] pix_data  = 0;
    reg [10:0] pix_x     = 0;
    reg [10:0] pix_y     = 0;
    reg        pix_sof   = 0;

    reg  capture_req = 0;
    wire capture_done;

    wire [31:0] bram_addr, bram_din;
    wire  [3:0] bram_we;
    wire        bram_en, bram_rst;

    frame_to_bram #(.WIDTH(W), .HEIGHT(H)) dut (
        .clk(clk), .resetn(resetn),
        .pix_valid(pix_valid), .pix_data(pix_data),
        .pix_x(pix_x), .pix_y(pix_y), .pix_sof(pix_sof),
        .capture_req(capture_req), .capture_done(capture_done),
        .bram_addr(bram_addr), .bram_din(bram_din), .bram_we(bram_we),
        .bram_en(bram_en), .bram_rst(bram_rst)
    );

    // ---- a simple model of the BRAM (byte address, 32-bit words) ----
    reg [31:0] mem [0:(W*H/4)-1];
    integer writes_while_done = 0;
    reg done_d = 0;                 // capture_done one clock ago
    always @(posedge clk) begin
        if (bram_en && bram_we == 4'b1111)
            mem[bram_addr >> 2] <= bram_din;
        // The frame's LAST word is written one clock after done rises
        // (the write is registered), so only count writes after that.
        done_d <= capture_done;
        if (bram_we != 0 && capture_done && done_d)
            writes_while_done = writes_while_done + 1;
    end

    // ---- pixel value: depends on position AND frame number ----
    function [7:0] pixel_value;
        input integer x, y, f;
        pixel_value = (x + 3 * y + 37 * f) & 8'hFF;
    endfunction

    // ---- the fake camera: runs forever ----
    integer frame_no = 0;           // number of the frame being sent right now
    integer cx, cy, g;
    initial begin
        @(posedge resetn);
        forever begin
            for (cy = 0; cy < H; cy = cy + 1) begin
                for (cx = 0; cx < W; cx = cx + 1) begin
                    @(posedge clk);
                    pix_valid <= 1;
                    pix_x     <= cx;
                    pix_y     <= cy;
                    pix_data  <= pixel_value(cx, cy, frame_no);
                    pix_sof   <= (cx == 0 && cy == 0);
                end
                for (g = 0; g < LINE_GAP; g = g + 1) begin
                    @(posedge clk);
                    pix_valid <= 0;
                    pix_sof   <= 0;
                end
            end
            for (g = 0; g < FRAME_GAP; g = g + 1) @(posedge clk);
            frame_no = frame_no + 1;
        end
    end

    // ---- check that the RAM holds one whole frame, and which one ----
    // Returns the frame number found, or -1 if the RAM is a mix / wrong.
    function integer check_ram;
        input integer dummy;
        integer i, x, y, f, bad, b;
        reg [31:0] word;
        begin
            // which frame is pixel (0,0) from? try the last few frames
            f = -1;
            for (i = 0; i <= frame_no; i = i + 1)
                if (mem[0][7:0] == pixel_value(0, 0, i) &&
                    mem[0][15:8] == pixel_value(1, 0, i))
                    f = i;          // (keeps the newest match)
            bad = 0;
            for (i = 0; i < W * H / 4; i = i + 1) begin
                word = mem[i];
                for (b = 0; b < 4; b = b + 1) begin
                    x = (i * 4 + b) % W;
                    y = (i * 4 + b) / W;
                    if (word[b*8 +: 8] !== pixel_value(x, y, f))
                        bad = bad + 1;
                end
            end
            if (bad != 0) begin
                $display("  %0d pixels don't match frame %0d", bad, f);
                check_ram = -1;
            end else
                check_ram = f;
        end
    endfunction

    // ---- act like Python ----
    integer trial, asked_during, got, errors = 0;
    initial begin
        repeat (10) @(posedge clk);
        resetn = 1;

        for (trial = 0; trial < 3; trial = trial + 1) begin
            // ask in the middle of some frame
            repeat (100000 + trial * 77777) @(posedge clk);
            asked_during = frame_no;
            capture_req = 1;
            $display("trial %0d: request during frame %0d (line %0d)", trial, asked_during, pix_y);

            wait (capture_done == 1);
            $display("  done went high at time %0t", $time);

            // "Python reads the RAM" for a while; the camera keeps going
            repeat (30000) @(posedge clk);
            got = check_ram(0);
            if (got < 0) begin
                $display("  FAIL: RAM is not one clean frame");
                errors = errors + 1;
            end else if (got <= asked_during) begin
                $display("  FAIL: stored frame %0d started before the request", got);
                errors = errors + 1;
            end else
                $display("  OK: RAM holds all of frame %0d", got);

            capture_req = 0;
            wait (capture_done == 0);
            $display("  done went low again");
        end

        if (writes_while_done != 0) begin
            $display("FAIL: %0d writes happened while capture_done was 1", writes_while_done);
            errors = errors + 1;
        end

        if (errors == 0) $display("*** PASS ***");
        else             $display("*** FAIL (%0d errors) ***", errors);
        $finish;
    end

endmodule
