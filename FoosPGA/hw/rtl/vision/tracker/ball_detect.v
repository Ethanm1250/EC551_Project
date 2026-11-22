// =============================================================================
// ball_detect.v  --  very simple ball finder (version 1)
// =============================================================================
//
// WHAT IT DOES
//   Looks at every pixel of every frame as it streams past (from capture_top /
//   axis_to_pixel) and finds the ball with the simplest method there is:
//
//     1. A pixel is "bright" if its value is above `threshold`.
//     2. During the frame, keep the smallest and largest x and y of all bright
//        pixels. That's a box drawn tightly around everything bright.
//     3. At the end of the frame, the centre of that box is the ball:
//            ball_x = (min_x + max_x) / 2      ball_y = (min_y + max_y) / 2
//        Dividing by 2 is just a shift right by one bit, so no divider needed.
//
//   It also counts the bright pixels. If the count is too small (no ball) or
//   too large (lights, reflections, wrong threshold), ball_found = 0.
//
//   The results are updated once per frame, on the frame's last pixel, and
//   then held steady until the next frame ends. When ball_found = 0, ignore
//   ball_x / ball_y (with no bright pixels the "box" is empty and they read
//   1023).
//
// CROP WINDOW
//   Only pixels with X_MIN <= x <= X_MAX and Y_MIN <= y <= Y_MAX are looked at.
//   Set these to the playfield so the rails, lights etc. are ignored.
//   Default: the whole 640 x 400 picture.
//
// KNOWN WEAKNESS (the thing to improve in version 2)
//   ONE bright pixel anywhere in the window (a reflection, a white line) makes
//   the box much bigger, and the "centre" lands between the ball and that
//   pixel. Ideas for v2: centroid (average) instead of box, only accept
//   pixels near last frame's ball, or look for a ball-sized blob.
//
// RESULT WORD (32 bits, for reading from Linux through an AXI GPIO)
//   bits  9:0   ball_x
//   bits 19:10  ball_y
//   bit  20     ball_found
//   bits 31:21  bright-pixel count (stops at 2047)
// =============================================================================

`timescale 1ns / 1ps    // time units for simulation; ignored when building hardware

module ball_detect #(
    parameter X_MIN     = 0,      // crop window (inclusive)
    parameter X_MAX     = 639,
    parameter Y_MIN     = 0,
    parameter Y_MAX     = 399,
    parameter MIN_COUNT = 20,     // fewer bright pixels than this  -> no ball
    parameter MAX_COUNT = 3000    // more bright pixels than this   -> not a ball
) (
    input             clk,
    input             resetn,     // active-LOW reset (same as the rest of the design)

    // Pixel stream (from capture_top)
    input             pix_valid,
    input       [7:0] pix_data,
    input      [10:0] pix_x,
    input      [10:0] pix_y,
    input             pix_sof,    // first pixel of a frame
    input             pix_eof,    // last pixel of a frame

    // Setting (from an AXI GPIO, so Linux can change it)
    input       [7:0] threshold,  // pixels brighter than this count as "ball"

    // Results (updated once per frame)
    output reg  [9:0] ball_x,
    output reg  [9:0] ball_y,
    output reg        ball_found,
    output reg [17:0] ball_count,   // bright pixels in the last frame
    output reg        result_valid, // 1 for one clock cycle when new results are ready
    output     [31:0] result_word   // all of the above packed into one word
);

    // -------------------------------------------------------------------------
    // Running values for the frame in progress
    // -------------------------------------------------------------------------
    reg [10:0] min_x, max_x, min_y, max_y;   // the box around bright pixels
    reg [17:0] count;                        // bright pixels so far
    reg  [7:0] thresh_frame;                 // threshold used for this frame

    // The threshold is copied at the start of each frame, so it can't change
    // halfway through one. (It comes from a different clock domain, Linux's
    // GPIO, so this also keeps it stable while we use it.)
    wire [7:0] thr = pix_sof ? threshold : thresh_frame;

    // Is this pixel inside the crop window, and bright?
    wire in_window = (pix_x >= X_MIN) && (pix_x <= X_MAX) &&
                     (pix_y >= Y_MIN) && (pix_y <= Y_MAX);
    wire bright    = pix_valid && in_window && (pix_data > thr);

    // -------------------------------------------------------------------------
    // "Starting point" for this pixel's update.
    //   On the first pixel of a frame we start from an empty box
    //   (min = biggest number, max = 0, count = 0). Otherwise we continue from
    //   the values saved so far.
    // -------------------------------------------------------------------------
    wire [10:0] start_min_x = pix_sof ? 11'd2047 : min_x;
    wire [10:0] start_max_x = pix_sof ? 11'd0    : max_x;
    wire [10:0] start_min_y = pix_sof ? 11'd2047 : min_y;
    wire [10:0] start_max_y = pix_sof ? 11'd0    : max_y;
    wire [17:0] start_count = pix_sof ? 18'd0    : count;

    // Values after including this pixel (if it's bright)
    wire [10:0] new_min_x = (bright && pix_x < start_min_x) ? pix_x : start_min_x;
    wire [10:0] new_max_x = (bright && pix_x > start_max_x) ? pix_x : start_max_x;
    wire [10:0] new_min_y = (bright && pix_y < start_min_y) ? pix_y : start_min_y;
    wire [10:0] new_max_y = (bright && pix_y > start_max_y) ? pix_y : start_max_y;
    wire [17:0] new_count = bright ? start_count + 1 : start_count;

    // Box centre (add, then shift right by one = divide by 2).
    // 12 bits so the sum can't overflow.
    wire [11:0] sum_x = new_min_x + new_max_x;
    wire [11:0] sum_y = new_min_y + new_max_y;

    always @(posedge clk) begin
        if (!resetn) begin
            min_x        <= 11'd2047;
            max_x        <= 0;
            min_y        <= 11'd2047;
            max_y        <= 0;
            count        <= 0;
            thresh_frame <= 8'd200;
            ball_x       <= 0;
            ball_y       <= 0;
            ball_found   <= 0;
            ball_count   <= 0;
            result_valid <= 0;
        end
        else begin
            result_valid <= 0;          // a one-cycle pulse, normally 0

            if (pix_valid) begin
                // ---- keep the running values up to date ----
                min_x <= new_min_x;
                max_x <= new_max_x;
                min_y <= new_min_y;
                max_y <= new_max_y;
                count <= new_count;

                if (pix_sof)
                    thresh_frame <= threshold;

                // ---- end of frame: publish the results ----
                if (pix_eof) begin
                    ball_x       <= sum_x[10:1];    // (min + max) / 2
                    ball_y       <= sum_y[10:1];
                    ball_count   <= new_count;
                    ball_found   <= (new_count >= MIN_COUNT) && (new_count <= MAX_COUNT);
                    result_valid <= 1;
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // Pack the results into one 32-bit word for Linux.
    // The count only gets 11 bits, so anything above 2047 shows as 2047.
    // -------------------------------------------------------------------------
    wire [10:0] count_11 = (ball_count > 2047) ? 11'd2047 : ball_count[10:0];

    assign result_word = {count_11, ball_found, ball_y, ball_x};

endmodule
