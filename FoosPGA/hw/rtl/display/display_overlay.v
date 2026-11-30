`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/20/2026 01:18:16 PM
// Design Name: 
// Module Name: display_overlay
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////


// Draws tracking information over the scaled camera image.
//
// Input coordinates:  1920x1080 display space
// Tracking positions: 640x400 image space, Q10.4
//
// All tracking and configuration inputs must already be
// synchronized to the display clock and held stable for
// the entire displayed frame.
//
// The overlay output is registered (1 clock latency).
//
// overlay_en:
//   [0] Crosshair
//   [1] Position trail
//   [2] Search window
//   [3] Predicted crossing
//   [4] Defending rod line
//
// v6: the predicted path (hud_path.v), drawn from the ball to the rod
// crossing, blended with the picture so the ball still shows through, and a
// target box at the crossing (where the goalie has to be). Turned on and off
// with DISP_CTRL (path_enable, path_blend) from Linux.

module display_overlay #(
    parameter IMG_W = 640,
    parameter IMG_H = 400,
    parameter DISP_W = 1920,
    parameter DISP_H = 1080,
    parameter SCALE = 2,
    parameter X_OFFSET = (DISP_W - IMG_W*SCALE)/2,
    parameter Y_OFFSET = (DISP_H - IMG_H*SCALE)/2,
    parameter TRAIL_LEN = 32
)(
    input wire clk,
    input wire rst,

    // Display coordinates before output-pipeline delay
    input wire [11:0] disp_x,
    input wire [11:0] disp_y,
    input wire        disp_valid,

    // One-cycle pulse in the display clock domain.
    // Assert once for each newly received tracking result.
    input wire        track_update,

    // Tracking state, already synchronized to display clock
    input wire [1:0]  trk_state,
    input wire [13:0] trk_x,
    input wire [13:0] trk_y,

    input wire        pred_valid,
    input wire [13:0] pred_y,

    // I3 search window
    input wire [9:0] win_x0,
    input wire [9:0] win_x1,
    input wire [9:0] win_y0,
    input wire [9:0] win_y1,
    input wire       win_all,

    // I6 settings
    input wire [9:0] rod_x,
    input wire [4:0] overlay_en,

    // Rod masks: 8 x 32 bits, each {[31] on, [25:16] x1, [9:0] x0} (edges at row 0)
    input wire [255:0] mask_lines,
    input wire [63:0]  mask_slopes,   // 8 x signed 8 bits: px the edges move per 256 rows
    input wire         show_masks,

    // v6: predicted path
    input wire signed [15:0] trk_vx,     // px/frame x 256
    input wire signed [15:0] trk_vy,
    input wire [9:0]  wall_top,           // ball-centre limits (TRK_WALL)
    input wire [9:0]  wall_bot,
    input wire        path_enable,        // DISP_CTRL[0]
    input wire        path_blend,         // DISP_CTRL[2]: mix with the picture

    // Registered overlay output
    output reg        overlay_valid,
    output reg        overlay_blend,      // 1 = mix 50/50 with the camera pixel
    output reg [7:0]  overlay_r,
    output reg [7:0]  overlay_g,
    output reg [7:0]  overlay_b
);

    // --------------------------------------------------
    // Display-to-image coordinate mapping
    // --------------------------------------------------

    wire inside_image =
        disp_valid &&
        (disp_x >= X_OFFSET) &&
        (disp_x < X_OFFSET + IMG_W*SCALE) &&
        (disp_y >= Y_OFFSET) &&
        (disp_y < Y_OFFSET + IMG_H*SCALE);

    // Subtract offsets only when inside_image is true.
    // Values outside the image are ignored by all drawing logic.
    wire [11:0] local_x = disp_x - X_OFFSET;
    wire [11:0] local_y = disp_y - Y_OFFSET;

    wire [9:0] img_x = local_x / SCALE;
    wire [9:0] img_y = local_y / SCALE;

    // --------------------------------------------------
    // Fixed-point tracking coordinate conversion
    // --------------------------------------------------

    // I4 positions are pixels multiplied by 16.
    wire [9:0] ball_x = trk_x[13:4];
    wire [9:0] ball_y = trk_y[13:4];
    wire [9:0] prediction_y = pred_y[13:4];

    // --------------------------------------------------
    // Crosshair
    // --------------------------------------------------

    localparam CROSS_RADIUS = 8;

    wire cross_horizontal =
        (img_y == ball_y) &&
        (img_x + CROSS_RADIUS >= ball_x) &&
        (img_x <= ball_x + CROSS_RADIUS);

    wire cross_vertical =
        (img_x == ball_x) &&
        (img_y + CROSS_RADIUS >= ball_y) &&
        (img_y <= ball_y + CROSS_RADIUS);

    wire crosshair_pixel =
        inside_image &&
        (trk_state != 2'd0) &&
        (cross_horizontal || cross_vertical);

    // --------------------------------------------------
    // Search window rectangle
    // --------------------------------------------------

    wire inside_window_x =
        (img_x >= win_x0) &&
        (img_x <= win_x1);

    wire inside_window_y =
        (img_y >= win_y0) &&
        (img_y <= win_y1);

    wire search_box_pixel =
        inside_image &&
        !win_all &&
        (
            ((img_x == win_x0 || img_x == win_x1) &&
             inside_window_y)
            ||
            ((img_y == win_y0 || img_y == win_y1) &&
             inside_window_x)
        );

    // --------------------------------------------------
    // Defending rod line
    // --------------------------------------------------

    wire rod_pixel =
        inside_image &&
        (img_x == rod_x);

    // --------------------------------------------------
    // Predicted crossing marker
    // --------------------------------------------------

    localparam PRED_RADIUS = 6;

    wire pred_horizontal =
        (img_y == prediction_y) &&
        (img_x + PRED_RADIUS >= rod_x) &&
        (img_x <= rod_x + PRED_RADIUS);

    wire pred_vertical =
        (img_x == rod_x) &&
        (img_y + PRED_RADIUS >= prediction_y) &&
        (img_y <= prediction_y + PRED_RADIUS);

    // v6: a box around the crossing, about the ball's size (where the goalie
    // has to be): the outline of a 17 x 17 image-pixel square
    localparam TARGET_R = 8;

    wire target_in_x = (img_x + TARGET_R >= rod_x) && (img_x <= rod_x + TARGET_R);
    wire target_in_y = (img_y + TARGET_R >= prediction_y) && (img_y <= prediction_y + TARGET_R);
    wire target_edge_x = (img_x + TARGET_R == rod_x) || (img_x == rod_x + TARGET_R);
    wire target_edge_y = (img_y + TARGET_R == prediction_y) || (img_y == prediction_y + TARGET_R);

    wire prediction_pixel =
        inside_image &&
        pred_valid &&
        (pred_horizontal || pred_vertical ||
         (target_in_x && target_in_y && (target_edge_x || target_edge_y)));

    // --------------------------------------------------
    // v6: predicted path
    // --------------------------------------------------

    wire path_on;

    hud_path path_inst (
        .clk(clk), .rst(rst),
        .track_update(track_update),
        .trk_state(trk_state), .trk_x(trk_x), .trk_y(trk_y),
        .trk_vx(trk_vx), .trk_vy(trk_vy), .pred_valid(pred_valid),
        .rod_x(rod_x), .wall_top(wall_top), .wall_bot(wall_bot),
        .img_x(img_x), .img_y(img_y),
        .path_on(path_on)
    );

    wire path_pixel = inside_image && path_enable && path_on;

    // --------------------------------------------------
    // Rod masks
    // --------------------------------------------------

    // A dashed cyan line at both edges (x0 and x1) of every mask that is on.
    // Dashed (4 image rows on, 4 off) so it's easy to tell from the rod line.
    //
    // Masks lean like the rods: at image row y the edges are shifted by
    // slope * y / 256 pixels. The row only changes once per display line, so
    // the shifts are worked out in registers (one clock behind -- invisible).
    reg signed [17:0] mask_shift [0:7];      // slope * row
    integer n;

    always @(posedge clk) begin
        for (n = 0; n < 8; n = n + 1)
            mask_shift[n] <= $signed(mask_slopes[8*n +: 8]) * $signed({1'b0, img_y});
    end

    wire signed [11:0] img_xs = {2'b00, img_x};
    reg     mask_edge;
    integer m;

    always @(*) begin
        mask_edge = 1'b0;

        for (m = 0; m < 8; m = m + 1) begin
            // (mask_shift[m] >>> 8 = whole pixels of the shift, sign kept)
            if (mask_lines[32*m + 31] &&
                (img_xs == $signed({2'b00, mask_lines[32*m      +: 10]}) + $signed(mask_shift[m][17:8]) ||
                 img_xs == $signed({2'b00, mask_lines[32*m + 16 +: 10]}) + $signed(mask_shift[m][17:8])))
            begin
                mask_edge = 1'b1;
            end
        end
    end

    wire mask_pixel =
        inside_image &&
        show_masks &&
        mask_edge &&
        (img_y[2] == 1'b0);

    // --------------------------------------------------
    // Trail history
    // --------------------------------------------------

    reg [9:0] trail_x [0:TRAIL_LEN-1];
    reg [9:0] trail_y [0:TRAIL_LEN-1];
    reg [TRAIL_LEN-1:0] trail_valid;

    integer i;

    // Shift the history once per tracking result.
    // Do not add a new point while searching.
    always @(posedge clk) begin
        if (rst) begin
            trail_valid <= {TRAIL_LEN{1'b0}};

            for (i = 0; i < TRAIL_LEN; i = i + 1) begin
                trail_x[i] <= 10'd0;
                trail_y[i] <= 10'd0;
            end
        end
        else if (track_update) begin
            for (i = TRAIL_LEN-1; i > 0; i = i - 1) begin
                trail_x[i] <= trail_x[i-1];
                trail_y[i] <= trail_y[i-1];
                trail_valid[i] <= trail_valid[i-1];
            end

            trail_x[0] <= ball_x;
            trail_y[0] <= ball_y;
            trail_valid[0] <= (trk_state != 2'd0);
        end
    end

    // Draw each trail point as a small 3x3 square.
    reg trail_pixel;
    integer j;

    always @(*) begin
        trail_pixel = 1'b0;

        for (j = 0; j < TRAIL_LEN; j = j + 1) begin
            if (trail_valid[j] &&
                (img_x + 1 >= trail_x[j]) &&
                (img_x <= trail_x[j] + 1) &&
                (img_y + 1 >= trail_y[j]) &&
                (img_y <= trail_y[j] + 1))
            begin
                trail_pixel = 1'b1;
            end
        end
    end

    // --------------------------------------------------
    // Color selection
    // --------------------------------------------------

    // Priority:
    // 1. Prediction (magenta)
    // 2. Crosshair (green)
    // 3. Trail (orange)
    // 4. Predicted path (magenta, blended)       (v6)
    // 5. Search box (yellow)
    // 6. Rod line (blue)
    // 7. Rod masks (cyan, dashed)

    reg       next_valid;
    reg       next_blend;
    reg [7:0] next_r;
    reg [7:0] next_g;
    reg [7:0] next_b;

    always @(*) begin
        next_valid = 1'b0;
        next_blend = 1'b0;
        next_r = 8'd0;
        next_g = 8'd0;
        next_b = 8'd0;

        if (overlay_en[3] && prediction_pixel) begin
            next_valid = 1'b1;
            next_r = 8'hFF;
            next_g = 8'h00;
            next_b = 8'hFF;
        end
        else if (overlay_en[0] && crosshair_pixel) begin
            next_valid = 1'b1;
            next_r = 8'h00;
            next_g = 8'hFF;
            next_b = 8'h00;
        end
        else if (overlay_en[1] && inside_image &&
                 trail_pixel) begin
            next_valid = 1'b1;
            next_r = 8'hFF;
            next_g = 8'h80;
            next_b = 8'h00;
        end
        else if (path_pixel) begin
            next_valid = 1'b1;
            next_blend = path_blend;
            next_r = 8'hFF;
            next_g = 8'h30;
            next_b = 8'hFF;
        end
        else if (overlay_en[2] && search_box_pixel) begin
            next_valid = 1'b1;
            next_r = 8'hFF;
            next_g = 8'hFF;
            next_b = 8'h00;
        end
        else if (overlay_en[4] && rod_pixel) begin
            next_valid = 1'b1;
            next_r = 8'h00;
            next_g = 8'h80;
            next_b = 8'hFF;
        end
        else if (mask_pixel) begin
            next_valid = 1'b1;
            next_r = 8'h00;
            next_g = 8'hFF;
            next_b = 8'hFF;
        end
    end

    // --------------------------------------------------
    // Register overlay output
    // --------------------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            overlay_valid <= 1'b0;
            overlay_blend <= 1'b0;
            overlay_r <= 8'd0;
            overlay_g <= 8'd0;
            overlay_b <= 8'd0;
        end
        else begin
            overlay_valid <= next_valid;
            overlay_blend <= next_blend;
            overlay_r <= next_r;
            overlay_g <= next_g;
            overlay_b <= next_b;
        end
    end

endmodule











// Dynamic tracking source for testing the display overlay.
//
// Generates a moving ball, search window, prediction,
// and track_update pulses.
//
// All coordinates are in 640x400 image space.
// Tracking positions use Q10.4 fixed-point.
//
// This module operates in the DISPLAY clock domain.
// It does not implement clock-domain crossing.

module display_test_data #(
    parameter IMG_W = 640,
    parameter IMG_H = 400,

    // Clock cycles between tracking updates.
    // 2,475,000 cycles = 60 updates/sec at 148.5 MHz.
    //
    // Use a smaller value for simulation.
    parameter integer UPDATE_INTERVAL = 2475000,

    parameter integer STEP_X = 10,
    parameter integer STEP_Y = 3,

    parameter integer WIN_HALF = 24
)(
    input wire clk,
    input wire rst,

    // Tracking update pulse
    output reg track_update,

    // Tracking state
    output wire [1:0] trk_state,
    output wire [13:0] trk_x,
    output wire [13:0] trk_y,

    // Prediction
    output wire pred_valid,
    output wire [13:0] pred_y,

    // Search window
    output wire [9:0] win_x0,
    output wire [9:0] win_x1,
    output wire [9:0] win_y0,
    output wire [9:0] win_y1,
    output wire win_all,

    // Overlay configuration
    output wire [9:0] rod_x,
    output wire [4:0] overlay_en
);

    localparam integer ROD_X = 600;

    // --------------------------------------------------
    // Ball position and direction
    // --------------------------------------------------

    reg [9:0] ball_x;
    reg [9:0] ball_y;

    reg dir_x;
    reg dir_y;

    // dir = 1: positive direction
    // dir = 0: negative direction

    // --------------------------------------------------
    // Tracking update timer
    // --------------------------------------------------

    reg [31:0] update_counter;

    wire update_tick =
        (update_counter == UPDATE_INTERVAL - 1);

    always @(posedge clk) begin
        if (rst) begin
            update_counter <= 32'd0;
        end
        else if (update_tick) begin
            update_counter <= 32'd0;
        end
        else begin
            update_counter <= update_counter + 1'b1;
        end
    end

    // --------------------------------------------------
    // Ball movement
    // --------------------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            ball_x <= 10'd100;
            ball_y <= 10'd200;

            dir_x <= 1'b1;
            dir_y <= 1'b1;

            track_update <= 1'b0;
        end
        else begin
            track_update <= 1'b0;

            if (update_tick) begin

                // Horizontal movement
                if (dir_x) begin
                    if (ball_x + STEP_X >= IMG_W - 1) begin
                        ball_x <= IMG_W - 1;
                        dir_x <= 1'b0;
                    end
                    else begin
                        ball_x <= ball_x + STEP_X;
                    end
                end
                else begin
                    if (ball_x <= STEP_X) begin
                        ball_x <= 10'd0;
                        dir_x <= 1'b1;
                    end
                    else begin
                        ball_x <= ball_x - STEP_X;
                    end
                end

                // Vertical movement
                if (dir_y) begin
                    if (ball_y + STEP_Y >= IMG_H - 1) begin
                        ball_y <= IMG_H - 1;
                        dir_y <= 1'b0;
                    end
                    else begin
                        ball_y <= ball_y + STEP_Y;
                    end
                end
                else begin
                    if (ball_y <= STEP_Y) begin
                        ball_y <= 10'd0;
                        dir_y <= 1'b1;
                    end
                    else begin
                        ball_y <= ball_y - STEP_Y;
                    end
                end

                // Pulse is observed by the overlay on the
                // following rising edge, after coordinates
                // have updated.
                track_update <= 1'b1;
            end
        end
    end

    // --------------------------------------------------
    // Tracking outputs
    // --------------------------------------------------

    assign trk_state = 2'd1; // LOCKED

    // Convert integer pixels to Q10.4
    assign trk_x = {ball_x, 4'b0000};
    assign trk_y = {ball_y, 4'b0000};

    // --------------------------------------------------
    // Moving search window
    // --------------------------------------------------

    assign win_x0 =
        (ball_x > WIN_HALF) ?
        ball_x - WIN_HALF : 10'd0;

    assign win_x1 =
        (ball_x + WIN_HALF < IMG_W) ?
        ball_x + WIN_HALF : IMG_W - 1;

    assign win_y0 =
        (ball_y > WIN_HALF) ?
        ball_y - WIN_HALF : 10'd0;

    assign win_y1 =
        (ball_y + WIN_HALF < IMG_H) ?
        ball_y + WIN_HALF : IMG_H - 1;

    assign win_all = 1'b0;

    // --------------------------------------------------
    // Predicted crossing
    // --------------------------------------------------

    // Simplified test prediction:
    // Estimate vertical position at the rod using
    // the horizontal distance and current direction.
    //
    // This is only a display stimulus, not the actual
    // tracking/prediction algorithm.

    integer distance_to_rod;
    integer frames_to_rod;
    integer predicted_y;
    integer prediction_period;
    integer folded_y;

    always @(*) begin

        distance_to_rod = ROD_X - ball_x;

        if (distance_to_rod < 0)
            distance_to_rod = -distance_to_rod;

        frames_to_rod = distance_to_rod / STEP_X;

        if (dir_y)
            predicted_y = ball_y + frames_to_rod * STEP_Y;
        else
            predicted_y = ball_y - frames_to_rod * STEP_Y;

        // Reflect prediction off top/bottom boundaries.
        // Triangle-wave mapping into [0, IMG_H-1].
        prediction_period = 2 * (IMG_H - 1);

        folded_y = predicted_y % prediction_period;

        if (folded_y < 0)
            folded_y = folded_y + prediction_period;

        if (folded_y > IMG_H - 1)
            folded_y = prediction_period - folded_y;
    end

    assign pred_y = {folded_y[9:0], 4'b0000};

    assign pred_valid = 1'b1;

    // --------------------------------------------------
    // Overlay configuration
    // --------------------------------------------------

    assign rod_x = ROD_X;
    assign overlay_en = 5'b11111;

endmodule
