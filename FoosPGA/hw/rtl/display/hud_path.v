// =============================================================================
// hud_path.v  --  the ball's predicted path, from the ball to the goalie rod
// =============================================================================
//
// The path is a straight line that bounces off the side walls, the same
// thing ball_track's prediction works out. Drawing a bouncing line pixel by
// pixel while the screen is drawn would need a lot of maths per pixel, so
// instead:
//
//   1. When a new tracker result arrives (track_update, during vertical
//      blanking), the slope dy/dx = vy / vx is worked out with a small divider.
//   2. Then a little state machine walks the path ONE IMAGE COLUMN PER CLOCK,
//      from the ball's column to the rod's column: y += slope, mirrored off
//      a wall when it goes past one. For every column it writes down which
//      rows the path covers there (lo..hi) in a 640-entry table.
//   3. While the screen is drawn, path_on just looks up the current column
//      in the table: on if the pixel's row is between lo and hi.
//
//   That takes at most ~670 clocks; vertical blanking is ~99,000 clocks, so
//   the table is always finished before the picture starts.
//
// Only drawn when the tracker has a prediction (pred_valid) -- i.e. the ball
// is coming at the defended rod with a known speed.
// =============================================================================

`timescale 1ns / 1ps

module hud_path (
    input             clk,          // display clock
    input             rst,

    // tracker result (already in the display clock domain)
    input             track_update, // 1 clock: new values below
    input       [1:0] trk_state,
    input      [13:0] trk_x,        // px x 16
    input      [13:0] trk_y,
    input signed [15:0] trk_vx,     // px/frame x 256
    input signed [15:0] trk_vy,
    input             pred_valid,

    // settings
    input       [9:0] rod_x,
    input       [9:0] wall_top,     // ball-centre limits (TRK_WALL)
    input       [9:0] wall_bot,

    // drawing: the image pixel being drawn now
    input       [9:0] img_x,
    input       [9:0] img_y,
    output            path_on       // this pixel is on the path
);

    localparam [1:0] S_IDLE  = 2'd0,    // wait for a new tracker result
                     S_DIV   = 2'd1,    // slope = |vy| / |vx|
                     S_SLOPE = 2'd2,    // give the slope its sign, limit it
                     S_WALK  = 2'd3;    // fill the table, one column per clock
    localparam signed [18:0] SLOPE_MAX = 19'sd16384;   // 64 px per column (x 256)

    reg  [1:0] fsm;

    // the table: rows covered by the path in each image column
    (* ram_style = "distributed" *)
    reg  [8:0] path_lo [0:639];
    (* ram_style = "distributed" *)
    reg  [8:0] path_hi [0:639];

    // what's on screen now
    reg        active;              // a path is in the table
    reg  [9:0] x_first, x_last;     // its columns (x_first <= x_last)

    // working values while walking
    reg  [9:0] x;                   // column being written
    reg  [9:0] x_end;               // the rod's column
    reg        right;               // walking to the right (+1) or left (-1)
    reg signed [18:0] y;            // path row at this column, px x 256
    reg signed [18:0] step;         // slope, px x 256 per column
    reg signed [18:0] top, bot;     // walls, px x 256
    reg        down;                // the ball is moving down (vy > 0)
    reg  [9:0] x0;                  // the ball's column

    // divider: slope = |vy| x 256 / |vx|
    reg [23:0] div_quo;             // numerator in, quotient out
    reg [16:0] div_rem;
    reg [15:0] div_den;
    reg  [4:0] div_cnt;
    wire [16:0] rem_sh  = {div_rem[15:0], div_quo[23]};
    wire        rem_ge  = rem_sh >= {1'b0, div_den};
    wire [16:0] rem_sub = rem_sh - {1'b0, div_den};

    wire [15:0] avx = trk_vx[15] ? -trk_vx : trk_vx;
    wire [15:0] avy = trk_vy[15] ? -trk_vy : trk_vy;

    // one walking step: the next row, mirrored off a wall if needed
    wire signed [18:0] y_next  = y + step;
    wire        over_bot = (y_next > bot);
    wire        over_top = (y_next < top);
    wire signed [18:0] y_bounced = over_bot ? (bot + bot - y_next) :
                                   over_top ? (top + top - y_next) : y_next;
    // rows this column covers: from y to y_next (to the wall, if it bounced)
    wire signed [18:0] cov_lo = over_top ? top : ((y < y_next) ? y : y_next);
    wire signed [18:0] cov_hi = over_bot ? bot : ((y > y_next) ? y : y_next);

    always @(posedge clk) begin
        if (rst) begin
            fsm    <= S_IDLE;
            active <= 1'b0;
        end
        else begin
            case (fsm)
            // wait for a new tracker result
            S_IDLE: if (track_update) begin
                if (pred_valid && trk_state != 2'd0 && trk_vx != 0) begin
                    x0      <= trk_x[13:4];
                    x_end   <= rod_x;
                    right   <= (rod_x > trk_x[13:4]);
                    y       <= $signed({1'b0, trk_y, 4'd0});        // px x 16 -> px x 256
                    down    <= !trk_vy[15];
                    top     <= $signed({1'b0, wall_top, 8'd0});
                    bot     <= $signed({1'b0, wall_bot, 8'd0});
                    div_quo <= {avy, 8'd0};
                    div_rem <= 17'd0;
                    div_den <= avx;
                    div_cnt <= 5'd24;
                    active  <= 1'b0;          // (the table is being rewritten)
                    fsm     <= S_DIV;
                end
                else begin
                    active <= 1'b0;           // no prediction: no path
                end
            end

            // restoring divider, one quotient bit per clock
            S_DIV: begin
                if (rem_ge) begin
                    div_rem <= rem_sub;
                    div_quo <= {div_quo[22:0], 1'b1};
                end
                else begin
                    div_rem <= rem_sh;
                    div_quo <= {div_quo[22:0], 1'b0};
                end
                div_cnt <= div_cnt - 5'd1;
                if (div_cnt == 5'd1)
                    fsm <= S_SLOPE;
            end

            // the slope with its sign (very steep paths are drawn at 64 px per
            // column); start at the ball's column, inside the walls
            S_SLOPE: begin
                if (div_quo > 24'd16384) step <= down ? SLOPE_MAX : -SLOPE_MAX;
                else                     step <= down ?  $signed({1'b0, div_quo[17:0]})
                                                      : -$signed({1'b0, div_quo[17:0]});
                x <= x0;
                if (y < top) y <= top;
                if (y > bot) y <= bot;
                fsm <= S_WALK;
            end

            // one column per clock, from the ball to the rod
            S_WALK: begin
                path_lo[x] <= cov_lo[16:8];
                path_hi[x] <= cov_hi[16:8];
                y <= y_bounced;
                if (over_bot || over_top) step <= -step;
                if (x == x_end) begin
                    x_first <= right ? x0 : x_end;
                    x_last  <= right ? x_end : x0;
                    active  <= 1'b1;
                    fsm     <= S_IDLE;
                end
                else begin
                    x <= right ? x + 10'd1 : x - 10'd1;
                end
            end

            default: fsm <= S_IDLE;
            endcase
        end
    end

    // ---- drawing: 1 image pixel above and below the path (3 px thick) ----
    wire [8:0] lo = path_lo[img_x];
    wire [8:0] hi = path_hi[img_x];
    assign path_on = active && (img_x >= x_first) && (img_x <= x_last) &&
                     ({1'b0, lo} <= img_y + 10'd1) && (img_y <= {1'b0, hi} + 10'd1);

endmodule
