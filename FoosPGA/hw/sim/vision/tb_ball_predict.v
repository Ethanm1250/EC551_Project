// =============================================================================
// tb_ball_predict.v  --  testbench for ball_predict.v
// =============================================================================
//
// WHAT IT DOES
//   Pretends to be ball_detect: gives ball_predict one result per "frame"
//   and checks the velocity and prediction (LOOKAHEAD = 4 frames).
//
//   TEST 1  ball moving right/down at (+10, +3) px/frame
//           -> first frame: no prediction yet (only one position)
//           -> after that: vel = (10, 3), pred = pos + 4 * vel
//   TEST 2  ball moving left/up at (-12, -5)   -> negative velocity works
//   TEST 3  ball near the right edge, moving right fast
//           -> prediction is clamped to x = 639
//   TEST 4  ball lost for one frame
//           -> no prediction that frame AND the next (needs 2 in a row)
//
//   Prints PASS or FAIL. Runs in well under a second.
// =============================================================================

`timescale 1ns / 1ps

module tb_ball_predict;

    reg clk = 0;
    always #2.5 clk = ~clk;          // 200 MHz
    reg resetn = 0;

    // what "ball_detect" gives us
    reg       result_valid = 0;
    reg       ball_found   = 0;
    reg [9:0] ball_x       = 0;
    reg [9:0] ball_y       = 0;

    // ball_predict outputs
    wire signed [10:0] vel_x, vel_y;
    wire        [9:0]  pred_x, pred_y;
    wire               pred_valid, pred_ready;
    wire        [31:0] pred_word, vel_word;

    ball_predict #(.LOOKAHEAD(4)) dut (
        .clk(clk), .resetn(resetn),
        .result_valid(result_valid), .ball_found(ball_found),
        .ball_x(ball_x), .ball_y(ball_y),
        .vel_x(vel_x), .vel_y(vel_y), .pred_x(pred_x), .pred_y(pred_y),
        .pred_valid(pred_valid), .pred_ready(pred_ready),
        .pred_word(pred_word), .vel_word(vel_word)
    );

    integer errors = 0;

    // give one detection result (one "frame"), then wait a moment
    // (inputs change on the falling edge, so there's no race)
    task frame(input found, input integer x, input integer y);
        begin
            @(negedge clk);
            ball_found   = found;
            ball_x       = x;
            ball_y       = y;
            result_valid = 1;
            @(negedge clk);
            result_valid = 0;
            repeat (3) @(negedge clk);
        end
    endtask

    // compare with what we expect
    task expect_pred(input integer want_valid, input integer want_vx, input integer want_vy,
                     input integer want_px, input integer want_py);
        begin
            $display("  pos=(%0d,%0d)  vel=(%0d,%0d)  pred=(%0d,%0d) valid=%0d   want vel=(%0d,%0d) pred=(%0d,%0d) valid=%0d",
                     ball_x, ball_y, vel_x, vel_y, pred_x, pred_y, pred_valid,
                     want_vx, want_vy, want_px, want_py, want_valid);
            if (pred_valid != want_valid ||
                (want_valid && (vel_x != want_vx || vel_y != want_vy ||
                                pred_x != want_px || pred_y != want_py))) begin
                $display("    ERROR");
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        repeat (5) @(negedge clk);
        resetn = 1;

        // ===================== TEST 1 =====================
        $display("\nTEST 1: moving right/down at (+10,+3) px/frame");
        frame(1, 100, 100);  expect_pred(0,  0, 0,   0,   0);   // first sighting: no speed yet
        frame(1, 110, 103);  expect_pred(1, 10, 3, 150, 115);
        frame(1, 120, 106);  expect_pred(1, 10, 3, 160, 118);

        // check the packed words
        if (pred_word[9:0] != pred_x || pred_word[19:10] != pred_y || pred_word[20] != pred_valid ||
            $signed(vel_word[15:0]) != vel_x || $signed(vel_word[31:16]) != vel_y) begin
            $display("  ERROR: packed words"); errors = errors + 1;
        end

        // ===================== TEST 2 =====================
        $display("\nTEST 2: moving left/up at (-12,-5) px/frame");
        frame(1, 300, 200);  expect_pred(1, 180, 94, 639, 399); // (jump from test 1, ignore)
        frame(1, 288, 195);  expect_pred(1, -12, -5, 240, 175);
        if ($signed(vel_word[15:0]) != -12 || $signed(vel_word[31:16]) != -5) begin
            $display("  ERROR: negative velocity in vel_word"); errors = errors + 1;
        end

        // ===================== TEST 3 =====================
        $display("\nTEST 3: near the right edge, moving right fast -> clamped");
        frame(1, 600, 50);   expect_pred(1, 312, -145, 639, 0);  // (jump, ignore)
        frame(1, 630, 50);   expect_pred(1,  30,    0, 639, 50);

        // ===================== TEST 4 =====================
        $display("\nTEST 4: ball lost for one frame");
        frame(1, 200, 200);  expect_pred(1, -430, 150, 0, 399);  // (jump, ignore)
        frame(0,   0,   0);  expect_pred(0, 0, 0, 0, 0);    // lost
        frame(1, 210, 200);  expect_pred(0, 0, 0, 0, 0);    // back, but last frame had none
        frame(1, 220, 200);  expect_pred(1, 10, 0, 260, 200);

        if (errors == 0) $display("\n*** PASS ***\n");
        else             $display("\n*** FAIL: %0d errors ***\n", errors);
        $finish;
    end

endmodule
