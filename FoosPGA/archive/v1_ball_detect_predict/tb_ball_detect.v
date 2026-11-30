// =============================================================================
// tb_ball_detect.v  --  testbench for ball_detect.v
// =============================================================================
//
// WHAT IT DOES
//   Plays fake 640 x 400 frames into ball_detect, one pixel per clock, with a
//   round "ball" (value 230) on a dark background (value 20), and checks the
//   answer at the end of every frame.
//
//   Two copies of ball_detect get the same pixels:
//     dut_full : looks at the whole picture
//     dut_crop : only looks at x <= 500 (a crop window)
//
//   TEST 1  ball at 3 different places, threshold 128
//           -> both must report exactly the ball's centre, ball_found = 1
//   TEST 2  threshold 250 (brighter than the ball)
//           -> ball_found = 0, count = 0
//   TEST 3  ball plus ONE bright "reflection" pixel at (600, 350)
//           -> dut_full gets fooled (its box stretches to the reflection).
//              This is the known weakness of version 1.
//           -> dut_crop ignores x > 500, so it still finds the ball.
//
//   Prints PASS or FAIL at the end. Takes a few seconds.
// =============================================================================

`timescale 1ns / 1ps

module tb_ball_detect;

    parameter WIDTH  = 640;
    parameter HEIGHT = 400;
    parameter RADIUS = 8;           // ball radius in pixels (~16 px wide)

    // ---- clock and reset ----
    reg clk = 0;
    always #2.5 clk = ~clk;         // 200 MHz, like pl_clk1
    reg resetn = 0;

    // ---- pixel stream we drive ----
    reg        pix_valid = 0;
    reg  [7:0] pix_data  = 0;
    reg [10:0] pix_x     = 0;
    reg [10:0] pix_y     = 0;
    reg        pix_sof   = 0;
    reg        pix_eof   = 0;
    reg  [7:0] threshold = 128;

    // ---- outputs of the two copies ----
    wire [9:0]  full_x, full_y, crop_x, crop_y;
    wire        full_found, crop_found, full_valid, crop_valid;
    wire [17:0] full_count, crop_count;
    wire [31:0] full_word, crop_word;

    ball_detect dut_full (
        .clk(clk), .resetn(resetn),
        .pix_valid(pix_valid), .pix_data(pix_data), .pix_x(pix_x), .pix_y(pix_y),
        .pix_sof(pix_sof), .pix_eof(pix_eof), .threshold(threshold),
        .ball_x(full_x), .ball_y(full_y), .ball_found(full_found),
        .ball_count(full_count), .result_valid(full_valid), .result_word(full_word)
    );

    ball_detect #(.X_MAX(500)) dut_crop (
        .clk(clk), .resetn(resetn),
        .pix_valid(pix_valid), .pix_data(pix_data), .pix_x(pix_x), .pix_y(pix_y),
        .pix_sof(pix_sof), .pix_eof(pix_eof), .threshold(threshold),
        .ball_x(crop_x), .ball_y(crop_y), .ball_found(crop_found),
        .ball_count(crop_count), .result_valid(crop_valid), .result_word(crop_word)
    );

    integer errors = 0;

    // -------------------------------------------------------------------------
    // send_frame: play one whole frame, one pixel per clock.
    //   (bx, by)  = ball centre
    //   noise     = 1 to add one bright pixel at (600, 350)
    //   Inputs change on the FALLING edge so the design sees them cleanly on
    //   the rising edge (no race).
    // -------------------------------------------------------------------------
    task send_frame(input integer bx, input integer by, input integer noise);
        integer x, y, dx, dy;
        begin
            for (y = 0; y < HEIGHT; y = y + 1) begin
                for (x = 0; x < WIDTH; x = x + 1) begin
                    @(negedge clk);
                    dx = x - bx;
                    dy = y - by;
                    pix_valid = 1;
                    pix_x     = x;
                    pix_y     = y;
                    pix_sof   = (x == 0) && (y == 0);
                    pix_eof   = (x == WIDTH - 1) && (y == HEIGHT - 1);
                    if (dx*dx + dy*dy <= RADIUS*RADIUS)
                        pix_data = 230;                 // ball
                    else if (noise && x == 600 && y == 350)
                        pix_data = 255;                 // one "reflection"
                    else
                        pix_data = 20;                  // table
                end
                // a short gap between lines, like real blanking
                @(negedge clk);
                pix_valid = 0;
                pix_sof   = 0;
                pix_eof   = 0;
                repeat (4) @(negedge clk);
            end
            // wait until the results are published
            repeat (3) @(negedge clk);
        end
    endtask

    // check: compare one copy's answer with what we expect
    task check(input [79:0] name, input [9:0] got_x, input [9:0] got_y,
               input got_found, input [17:0] got_count,
               input integer want_x, input integer want_y, input integer want_found);
        begin
            $display("  %0s: found=%0d at (%0d,%0d), %0d bright pixels  (want found=%0d at (%0d,%0d))",
                     name, got_found, got_x, got_y, got_count, want_found, want_x, want_y);
            if (got_found != want_found ||
                (want_found && (got_x != want_x || got_y != want_y))) begin
                $display("    ERROR");
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        repeat (5) @(negedge clk);
        resetn = 1;

        // ===================== TEST 1 =====================
        $display("\nTEST 1: ball in three places, threshold 128");
        send_frame(100,  80, 0);
        check("full", full_x, full_y, full_found, full_count, 100,  80, 1);
        send_frame(320, 200, 0);
        check("full", full_x, full_y, full_found, full_count, 320, 200, 1);
        send_frame(450, 396, 0);    // near the bottom edge: rows 397..404 would be off-picture
        check("full", full_x, full_y, full_found, full_count, 450, 393, 1);
        $display("  (last one: the ball's bottom is cut off by the frame edge,");
        $display("   so the box (rows 388..399) is centred at 393, not 396. Expected.)");

        // check the packed word matches the separate outputs
        if (full_word[9:0] != full_x || full_word[19:10] != full_y ||
            full_word[20] != full_found || full_word[31:21] != full_count) begin
            $display("  ERROR: result_word packing");
            errors = errors + 1;
        end

        // ===================== TEST 2 =====================
        $display("\nTEST 2: threshold 250 (above the ball's brightness)");
        @(negedge clk) threshold = 250;
        send_frame(320, 200, 0);
        check("full", full_x, full_y, full_found, full_count, 0, 0, 0);
        if (full_count != 0) begin
            $display("    ERROR: count should be 0"); errors = errors + 1;
        end
        @(negedge clk) threshold = 128;

        // ===================== TEST 3 =====================
        $display("\nTEST 3: ball at (200,100) plus one bright pixel at (600,350)");
        send_frame(200, 100, 1);
        // the whole-picture copy is fooled: box goes from x=192..600, y=92..350
        check("full", full_x, full_y, full_found, full_count, 396, 221, 1);
        $display("    ^ fooled by one pixel: this is the v1 weakness (box, not blob)");
        // the cropped copy never sees x = 600
        check("crop", crop_x, crop_y, crop_found, crop_count, 200, 100, 1);

        if (errors == 0) $display("\n*** PASS ***\n");
        else             $display("\n*** FAIL: %0d errors ***\n", errors);
        $finish;
    end

endmodule
