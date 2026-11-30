// =============================================================================
// ball_predict.v  --  very simple ball predictor (version 1)
// =============================================================================
//
// WHAT IT DOES
//   Takes ball_detect's answer once per frame and guesses where the ball will
//   be LOOKAHEAD frames from now, assuming it keeps moving in a straight line
//   at the same speed:
//
//     velocity  = this frame's position - last frame's position   (pixels/frame)
//     predicted = this frame's position + velocity * LOOKAHEAD
//
//   The prediction is clamped to the picture (0..WIDTH-1, 0..HEIGHT-1).
//
//   A prediction needs the ball in TWO frames in a row (one position isn't
//   enough to know the speed). If the ball was missing in this frame or the
//   last one, pred_valid = 0.
//
//   LOOKAHEAD example: at ~210 frames/s one frame is ~4.8 ms, so
//   LOOKAHEAD = 4 predicts ~19 ms ahead.
//
// KNOWN WEAKNESSES (things to improve in version 2)
//   - No smoothing: one noisy position from ball_detect gives a wrong speed.
//     (Average a few frames, or a simple alpha-beta / Kalman filter.)
//   - No bounces: a ball heading into a wall is predicted to go through it
//     and then gets clamped to the edge. (Reflect off the walls instead.)
//   - Predicts a fixed time ahead. What the goalie really needs is "where
//     (y) will the ball cross my rod's x?" That needs a divide:
//         y_cross = y + vel_y * (ROD_X - x) / vel_x
//   - Assumes the frame rate is steady (it is, the camera sets it).
//
// RESULT WORDS (for reading from Linux through an AXI GPIO, two channels)
//   pred_word  bits  9:0   pred_x
//              bits 19:10  pred_y
//              bit  20     pred_valid
//              bits 31:21  0
//   vel_word   bits 15:0   vel_x  (signed, pixels per frame, + = right)
//              bits 31:16  vel_y  (signed, pixels per frame, + = down)
// =============================================================================

`timescale 1ns / 1ps    // time units for simulation; ignored when building hardware

module ball_predict #(
    parameter WIDTH     = 640,    // picture size, for clamping
    parameter HEIGHT    = 400,
    parameter LOOKAHEAD = 4       // how many frames ahead to predict
) (
    input             clk,
    input             resetn,      // active-LOW reset

    // From ball_detect (updated once per frame)
    input             result_valid, // 1 for one clock when a new result is ready
    input             ball_found,
    input       [9:0] ball_x,
    input       [9:0] ball_y,

    // Results (updated once per frame)
    output reg signed [10:0] vel_x,       // pixels per frame
    output reg signed [10:0] vel_y,
    output reg        [9:0]  pred_x,
    output reg        [9:0]  pred_y,
    output reg               pred_valid,
    output reg               pred_ready,  // 1 for one clock when new results are ready
    output            [31:0] pred_word,   // packed for Linux (see above)
    output            [31:0] vel_word
);

    // -------------------------------------------------------------------------
    // Last frame's ball position (and whether there was a ball at all)
    // -------------------------------------------------------------------------
    reg [9:0] last_x, last_y;
    reg       last_found;

    // -------------------------------------------------------------------------
    // The maths. Positions are unsigned (0..639), but velocity can be negative,
    // so we do it with SIGNED numbers. $signed({1'b0, x}) means "treat x as a
    // positive signed number" (the extra 0 on top is the sign bit).
    //   13 bits is plenty: positions < 1024, velocity * LOOKAHEAD stays small.
    // -------------------------------------------------------------------------
    wire signed [12:0] x_now  = $signed({3'b000, ball_x});
    wire signed [12:0] y_now  = $signed({3'b000, ball_y});
    wire signed [12:0] x_last = $signed({3'b000, last_x});
    wire signed [12:0] y_last = $signed({3'b000, last_y});

    wire signed [12:0] dx = x_now - x_last;        // velocity, pixels per frame
    wire signed [12:0] dy = y_now - y_last;

    wire signed [15:0] guess_x = x_now + dx * LOOKAHEAD;   // straight-line guess
    wire signed [15:0] guess_y = y_now + dy * LOOKAHEAD;

    // Clamp the guess to the picture
    wire [9:0] clamp_x = (guess_x < 0)          ? 10'd0 :
                         (guess_x > WIDTH - 1)  ? WIDTH - 1  : guess_x[9:0];
    wire [9:0] clamp_y = (guess_y < 0)          ? 10'd0 :
                         (guess_y > HEIGHT - 1) ? HEIGHT - 1 : guess_y[9:0];

    // -------------------------------------------------------------------------
    // Once per frame (when ball_detect has a new result)
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (!resetn) begin
            last_x     <= 0;
            last_y     <= 0;
            last_found <= 0;
            vel_x      <= 0;
            vel_y      <= 0;
            pred_x     <= 0;
            pred_y     <= 0;
            pred_valid <= 0;
            pred_ready <= 0;
        end
        else begin
            pred_ready <= 0;                    // one-cycle pulse, normally 0

            if (result_valid) begin
                if (ball_found && last_found) begin
                    // ball seen in this frame AND the last one: we can predict
                    vel_x      <= dx[10:0];
                    vel_y      <= dy[10:0];
                    pred_x     <= clamp_x;
                    pred_y     <= clamp_y;
                    pred_valid <= 1;
                end
                else begin
                    // not enough information: say so, keep the old numbers
                    vel_x      <= 0;
                    vel_y      <= 0;
                    pred_valid <= 0;
                end

                // remember this frame for next time
                last_x     <= ball_x;
                last_y     <= ball_y;
                last_found <= ball_found;
                pred_ready <= 1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Pack for Linux. {{5{vel_x[10]}}, vel_x} copies the sign bit to fill 16
    // bits, so Python can read it as a normal signed 16-bit number.
    // -------------------------------------------------------------------------
    assign pred_word = {11'd0, pred_valid, pred_y, pred_x};
    assign vel_word  = {{5{vel_y[10]}}, vel_y, {5{vel_x[10]}}, vel_x};

endmodule
