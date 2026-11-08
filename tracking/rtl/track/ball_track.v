`timescale 1ns / 1ps
// ball_track.v - FoosPGA block 3: ball tracking and prediction (Kevin Zhang)
//
// Takes one I2 ball measurement per frame and produces the I4 track state
// plus the I3 search window for the next frame. Bit-exact with
// model/track_int.py; number formats are in docs/track_fixed_point.md.
//
// Internal formats: positions px x 256 (19-bit signed), velocity
// px/frame x 256 (16-bit signed). Positions on the ports are px x 16.
//
// One frame is a walk through the state machine below, started by
// meas_valid and ended by a 1-clock trk_valid pulse (about 40-70 clocks,
// the contract allows 500). A meas_valid that arrives while busy is ignored.

module ball_track #(
    parameter IMG_W           = 640,  // image width, pixels
    parameter IMG_H           = 400,  // image height, pixels
    parameter COAST_GROW      = 4,    // window grows this many px per coasted frame
    parameter PRED_MAX_FRAMES = 255   // no prediction if the crossing is further away (max 4095)
) (
    input  wire               pix_clk,
    input  wire               rst,

    // I2: ball measurement from detection
    input  wire               meas_valid,
    input  wire               meas_found,
    input  wire        [13:0] meas_x,
    input  wire        [13:0] meas_y,
    input  wire        [11:0] meas_n,       // not used yet
    input  wire        [15:0] meas_frame,

    // I6: settings from the register bank
    input  wire         [7:0] trk_alpha,
    input  wire         [7:0] trk_beta,
    input  wire         [9:0] trk_rod_x,
    input  wire         [9:0] trk_wall_top,
    input  wire         [9:0] trk_wall_bot,
    input  wire         [7:0] trk_win_half,
    input  wire         [7:0] trk_coast_max,
    input  wire         [7:0] trk_hit_thresh,

    // I3: search window for the next frame
    output reg          [9:0] win_x0,
    output reg          [9:0] win_x1,
    output reg          [9:0] win_y0,
    output reg          [9:0] win_y1,
    output reg                win_all,

    // I4: track state
    output reg                trk_valid,
    output reg          [1:0] trk_state,
    output reg         [13:0] trk_x,
    output reg         [13:0] trk_y,
    output reg  signed [15:0] trk_vx,
    output reg  signed [15:0] trk_vy,
    output reg                pred_valid,
    output reg         [13:0] pred_y,
    output reg         [11:0] pred_frames,
    output reg                evt_bounce,
    output reg                evt_hit,
    output reg         [15:0] trk_frame
);

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------
    localparam [1:0] SEARCHING = 2'd0, LOCKED = 2'd1, COASTING = 2'd2;

    localparam FOLD_ITERS = 16;   // fold loop limit, one iteration per clock
    localparam DIV_BITS   = 24;   // divider numerator width

    // State machine states, in the order a frame walks through them
    localparam [4:0]
        S_IDLE    = 5'd0,   // wait for meas_valid, latch inputs and settings
        S_PREDICT = 5'd1,   // step 1: predict one frame ahead (or first sighting)
        S_BOUNCE  = 5'd2,   // step 5: mirror the prediction off a wall
        S_RESID   = 5'd3,   // residual if found, coast if not
        S_ABS     = 5'd4,   // |residual| and the alpha/beta products
        S_DECIDE  = 5'd5,   // acquisition, hit, or alpha-beta update
        S_CLAMPY  = 5'd6,   // keep y inside the walls
        S_POST    = 5'd7,   // remember this measurement
        S_PRED0   = 5'd8,   // step 6: distance to the rod
        S_PRED1   = 5'd9,   // moving toward the rod? start the divider
        S_DIV     = 5'd10,  // t = rod_dist / vx, one quotient bit per clock
        S_PMUL    = 5'd11,  // vy x t
        S_PUNF    = 5'd12,  // straight-line y at the rod
        S_FOLD0   = 5'd13,  // start folding between the walls
        S_FOLD    = 5'd14,  // add/subtract the period until in range
        S_FLIP    = 5'd15,  // mirror if in a reflected copy
        S_WIN     = 5'd16,  // step 7: next window center and half-size
        S_WIN2    = 5'd17,  // window edges, clamped to the image
        S_OUT     = 5'd18;  // drive I3/I4 and pulse trk_valid

    // ------------------------------------------------------------------
    // Saturation helpers
    // ------------------------------------------------------------------
    // Saturate to the 19-bit signed position range
    function signed [18:0] sat_pos;
        input signed [35:0] v;
        begin
            if (v > 36'sd262143)       sat_pos = {1'b0, {18{1'b1}}};
            else if (v < -36'sd262144) sat_pos = {1'b1, {18{1'b0}}};
            else                       sat_pos = v[18:0];
        end
    endfunction

    // Saturate to the 16-bit signed velocity range
    function signed [15:0] sat_vel;
        input signed [35:0] v;
        begin
            if (v > 36'sd32767)       sat_vel = {1'b0, {15{1'b1}}};
            else if (v < -36'sd32768) sat_vel = {1'b1, {15{1'b0}}};
            else                      sat_vel = v[15:0];
        end
    endfunction

    // ------------------------------------------------------------------
    // Registers
    // ------------------------------------------------------------------
    reg         [4:0] fsm;

    // Inputs and settings latched on meas_valid, held for the whole frame
    reg               found_r;
    reg signed [18:0] mx, my;            // measurement, px x 256
    reg        [15:0] frame_r;
    reg signed  [8:0] alpha_s, beta_s;   // gains, zero-extended to signed
    reg signed [18:0] top, bot, rod;     // walls and rod, px x 256
    reg signed [19:0] span, period;      // bot - top, 2 x span
    reg        [15:0] hit_thr;           // hit threshold, px x 256
    reg         [7:0] win_half_r, coast_max_r;

    // Tracker state, kept from frame to frame
    reg         [1:0] state;
    reg signed [18:0] x, y;
    reg signed [15:0] vx, vy;
    reg         [8:0] coast;             // frames coasted since the last sighting
    reg               acquiring;         // one sighting so far, velocity unknown
    reg               prev_found;
    reg signed [18:0] prev_mx, prev_my;

    // Per-frame working registers
    reg signed [18:0] xp, yp;            // one-frame prediction
    reg signed [19:0] rx, ry;            // residual = measurement - prediction
    reg        [19:0] arx, ary;          // |rx|, |ry|
    reg signed [29:0] p_ax, p_ay;        // alpha x residual
    reg signed [29:0] p_bx, p_by;        // beta x residual
    reg               ev_bounce, ev_hit;
    reg signed [20:0] rod_dist;          // rod - x ("dist" is a SystemVerilog keyword)
    reg        [16:0] div_rem;
    reg        [23:0] div_quo;           // numerator in, quotient out (frames x 16)
    reg        [15:0] div_den;
    reg         [4:0] div_cnt;
    reg        [11:0] pf;                // whole frames to the rod
    reg signed [33:0] p_vt;              // vy x t
    reg signed [29:0] y_unf;             // straight-line y at the rod
    reg signed [30:0] fu;                // fold working value, relative to top
    reg         [4:0] fold_it;
    reg               pred_ok;
    reg        [13:0] pred_y_n;
    reg        [11:0] pred_f_n;
    reg signed [19:0] cx;                // next window center x, px x 256
    reg signed [18:0] cy;                // next window center y, px x 256
    reg        [15:0] half;              // window half-size, px
    reg         [9:0] wx0, wx1, wy0, wy1;

    // ------------------------------------------------------------------
    // Arithmetic on the registered values (all wide enough not to overflow)
    // ------------------------------------------------------------------
    wire signed [35:0] x_plus_vx  = x + vx;
    wire signed [35:0] y_plus_vy  = y + vy;
    wire signed [35:0] yp_mir_top = top + top - yp;
    wire signed [35:0] yp_mir_bot = bot + bot - yp;
    wire signed [35:0] neg_vy     = -vy;
    wire signed [35:0] dvx_meas   = mx - prev_mx;     // velocity from two measurements
    wire signed [35:0] dvy_meas   = my - prev_my;
    wire signed [35:0] filt_x     = xp + (p_ax >>> 8);
    wire signed [35:0] filt_y     = yp + (p_ay >>> 8);
    wire signed [35:0] filt_vx    = vx + (p_bx >>> 8);
    wire signed [35:0] filt_vy    = vy + (p_by >>> 8);
    wire       [19:0] miss       = (arx > ary) ? arx : ary;   // Chebyshev distance

    // y clamped to [top, bot]: min with bot first, then max with top
    wire signed [18:0] y_min_bot  = (y > bot) ? bot : y;
    wire signed [18:0] y_clamped  = (y_min_bot < top) ? top : y_min_bot;

    // Divider inputs
    wire        [20:0] abs_dist   = rod_dist[20] ? -rod_dist : rod_dist;
    wire        [15:0] avx        = vx[15] ? (~vx + 16'd1) : vx;
    // One restoring-divider step
    wire        [16:0] rem_sh     = {div_rem[15:0], div_quo[23]};
    wire               rem_ge     = rem_sh >= {1'b0, div_den};
    wire        [16:0] rem_sub    = rem_sh - {1'b0, div_den};

    // Fold result
    wire signed [30:0] fu_flip    = (fu > span) ? (period - fu) : fu;
    wire signed [30:0] y_fold     = top + fu_flip;

    // Window center y, mirrored off a wall at most once
    wire signed [35:0] cy_mir_top = top + top - y_plus_vy;
    wire signed [35:0] cy_mir_bot = bot + bot - y_plus_vy;

    // Window edges in whole pixels: floor(c) - half .. ceil(c) + half
    wire signed [35:0] half_s     = $signed({1'b0, half});
    wire signed [35:0] ex0        = (cx >>> 8) - half_s;
    wire signed [35:0] ex1        = ((cx + 255) >>> 8) + half_s;
    wire signed [35:0] ey0        = (cy >>> 8) - half_s;
    wire signed [35:0] ey1        = ((cy + 255) >>> 8) + half_s;

    // I4 position outputs: px x 256 -> px x 16, clamped to the image
    wire signed [18:0] x_q4       = x >>> 4;
    wire signed [18:0] y_q4       = y >>> 4;

    // Clamp a value to [0, max]
    function [13:0] clamp_u;
        input signed [35:0] v;
        input        [13:0] max;
        begin
            if (v < 0)                         clamp_u = 14'd0;
            else if (v > $signed({22'd0, max})) clamp_u = max;
            else                               clamp_u = v[13:0];
        end
    endfunction

    // ------------------------------------------------------------------
    // State machine
    // ------------------------------------------------------------------
    always @(posedge pix_clk) begin
        if (rst) begin
            fsm         <= S_IDLE;
            state       <= SEARCHING;
            x           <= 19'sd0;
            y           <= 19'sd0;
            vx          <= 16'sd0;
            vy          <= 16'sd0;
            coast       <= 9'd0;
            acquiring   <= 1'b0;
            prev_found  <= 1'b0;
            prev_mx     <= 19'sd0;
            prev_my     <= 19'sd0;
            // Outputs: no ball, search the whole frame
            trk_valid   <= 1'b0;
            trk_state   <= SEARCHING;
            trk_x       <= 14'd0;
            trk_y       <= 14'd0;
            trk_vx      <= 16'sd0;
            trk_vy      <= 16'sd0;
            pred_valid  <= 1'b0;
            pred_y      <= 14'd0;
            pred_frames <= 12'd0;
            evt_bounce  <= 1'b0;
            evt_hit     <= 1'b0;
            trk_frame   <= 16'd0;
            win_all     <= 1'b1;
            win_x0      <= 10'd0;
            win_x1      <= IMG_W - 1;
            win_y0      <= 10'd0;
            win_y1      <= IMG_H - 1;
        end else begin
            trk_valid <= 1'b0;

            case (fsm)
            // Wait for a measurement; latch it and the settings for this frame
            S_IDLE: if (meas_valid) begin
                found_r     <= meas_found;
                mx          <= $signed({1'b0, meas_x, 4'b0});
                my          <= $signed({1'b0, meas_y, 4'b0});
                frame_r     <= meas_frame;
                alpha_s     <= $signed({1'b0, trk_alpha});
                beta_s      <= $signed({1'b0, trk_beta});
                top         <= $signed({1'b0, trk_wall_top, 8'b0});
                bot         <= $signed({1'b0, trk_wall_bot, 8'b0});
                rod         <= $signed({1'b0, trk_rod_x, 8'b0});
                span        <= $signed({2'b0, trk_wall_bot, 8'b0}) - $signed({2'b0, trk_wall_top, 8'b0});
                period      <= $signed({1'b0, trk_wall_bot, 9'b0}) - $signed({1'b0, trk_wall_top, 9'b0});
                hit_thr     <= {trk_hit_thresh, 8'b0};
                win_half_r  <= trk_win_half;
                coast_max_r <= trk_coast_max;
                ev_bounce   <= 1'b0;
                ev_hit      <= 1'b0;
                pred_ok     <= 1'b0;
                fsm         <= S_PREDICT;
            end

            // Step 1: predict one frame ahead. While SEARCHING, a found ball
            // is a first sighting: start there with zero velocity (step 8).
            S_PREDICT: begin
                if (state == SEARCHING) begin
                    if (found_r) begin
                        x         <= mx;
                        y         <= my;
                        vx        <= 16'sd0;
                        vy        <= 16'sd0;
                        state     <= LOCKED;
                        acquiring <= 1'b1;
                        coast     <= 9'd0;
                    end
                    fsm <= S_POST;
                end else begin
                    xp  <= sat_pos(x_plus_vx);
                    yp  <= sat_pos(y_plus_vy);
                    fsm <= S_BOUNCE;
                end
            end

            // Step 5: wall bounce on the prediction, so the residual compares
            // like with like
            S_BOUNCE: begin
                if (yp < top) begin
                    yp        <= sat_pos(yp_mir_top);
                    vy        <= sat_vel(neg_vy);
                    ev_bounce <= 1'b1;
                end else if (yp > bot) begin
                    yp        <= sat_pos(yp_mir_bot);
                    vy        <= sat_vel(neg_vy);
                    ev_bounce <= 1'b1;
                end
                fsm <= S_RESID;
            end

            // Found: residual. Not found: coast on the prediction (step 4),
            // and give up after COAST_MAX frames.
            S_RESID: begin
                if (found_r) begin
                    rx  <= mx - xp;
                    ry  <= my - yp;
                    fsm <= S_ABS;
                end else begin
                    x     <= xp;
                    y     <= yp;
                    coast <= coast + 9'd1;
                    state <= COASTING;
                    if (coast + 9'd1 > {1'b0, coast_max_r}) begin
                        state      <= SEARCHING;
                        x          <= 19'sd0;
                        y          <= 19'sd0;
                        vx         <= 16'sd0;
                        vy         <= 16'sd0;
                        coast      <= 9'd0;
                        acquiring  <= 1'b0;
                        prev_mx    <= 19'sd0;
                        prev_my    <= 19'sd0;
                    end
                    fsm <= S_POST;
                end
            end

            // Residual magnitudes for the hit test, and the filter products
            // (alpha/beta x residual, mapped to DSP blocks)
            S_ABS: begin
                arx  <= rx[19] ? -rx : rx;
                ary  <= ry[19] ? -ry : ry;
                p_ax <= alpha_s * rx;
                p_ay <= alpha_s * ry;
                p_bx <= beta_s * rx;
                p_by <= beta_s * ry;
                fsm  <= S_DECIDE;
            end

            // Second sighting, hit (step 3), or alpha-beta filter (step 2)
            S_DECIDE: begin
                if (acquiring) begin
                    // Second sighting: velocity from the last two measurements
                    if (prev_found) begin
                        vx        <= sat_vel(dvx_meas);
                        vy        <= sat_vel(dvy_meas);
                        acquiring <= 1'b0;
                    end
                    x <= mx;
                    y <= my;
                end else if (miss > {4'd0, hit_thr}) begin
                    // Hit: jump to the measurement, restart velocity
                    ev_hit <= 1'b1;
                    x      <= mx;
                    y      <= my;
                    if (prev_found) begin
                        vx <= sat_vel(dvx_meas);
                        vy <= sat_vel(dvy_meas);
                    end else begin
                        acquiring <= 1'b1;
                    end
                end else begin
                    // Alpha-beta filter: gains are x 256, so shift right by 8
                    x  <= sat_pos(filt_x);
                    y  <= sat_pos(filt_y);
                    vx <= sat_vel(filt_vx);
                    vy <= sat_vel(filt_vy);
                end
                fsm <= S_CLAMPY;
            end

            // Keep the filtered position inside the walls
            S_CLAMPY: begin
                y     <= y_clamped;
                state <= LOCKED;
                coast <= 9'd0;
                fsm   <= S_POST;
            end

            // Remember this measurement for the next hit / acquisition
            S_POST: begin
                prev_found <= found_r;
                if (found_r) begin
                    prev_mx <= mx;
                    prev_my <= my;
                end
                fsm <= S_PRED0;
            end

            // Step 6: prediction at the defending rod
            S_PRED0: begin
                rod_dist <= rod - x;
                fsm  <= S_PRED1;
            end

            // Only if tracking, velocity known, and moving toward the rod
            S_PRED1: begin
                if (state != SEARCHING && !acquiring && vx != 0 && rod_dist != 0 &&
                    ((rod_dist > 0) == (vx > 0))) begin
                    div_rem <= 17'd0;
                    div_quo <= {abs_dist[19:0], 4'b0};   // |rod_dist| x 16 -> t in frames x 16
                    div_den <= avx;
                    div_cnt <= DIV_BITS;
                    fsm     <= S_DIV;
                end else begin
                    fsm <= S_WIN;
                end
            end

            // Unsigned restoring divider: one quotient bit per clock
            S_DIV: begin
                if (rem_ge) begin
                    div_rem <= rem_sub;
                    div_quo <= {div_quo[22:0], 1'b1};
                end else begin
                    div_rem <= rem_sh;
                    div_quo <= {div_quo[22:0], 1'b0};
                end
                div_cnt <= div_cnt - 5'd1;
                if (div_cnt == 5'd1) fsm <= S_PMUL;
            end

            // Crossing too far away -> no prediction; else vy x t
            S_PMUL: begin
                if (div_quo[23:4] <= PRED_MAX_FRAMES) begin
                    pf   <= div_quo[15:4];
                    p_vt <= vy * $signed({1'b0, div_quo[15:0]});
                    fsm  <= S_PUNF;
                end else begin
                    fsm <= S_WIN;
                end
            end

            // Straight-line y where the ball reaches the rod (t has 4 fraction bits)
            S_PUNF: begin
                y_unf <= y + (p_vt >>> 4);
                fsm   <= S_FOLD0;
            end

            S_FOLD0: begin
                fu      <= y_unf - top;
                fold_it <= 5'd0;
                fsm     <= S_FOLD;
            end

            // Fold back between the walls: add or subtract the period until
            // 0 <= fu < period, at most FOLD_ITERS times
            S_FOLD: begin
                if (span <= 0) begin
                    // Walls set wrong (bot <= top): crossing at the top wall
                    pred_ok  <= 1'b1;
                    pred_y_n <= top[17:4];
                    pred_f_n <= pf;
                    fsm      <= S_WIN;
                end else if (fu >= 0 && fu < period) begin
                    fsm <= S_FLIP;
                end else if (fold_it == FOLD_ITERS) begin
                    fsm <= S_WIN;                       // too many bounces: no prediction
                end else begin
                    fu      <= (fu < 0) ? fu + period : fu - period;
                    fold_it <= fold_it + 5'd1;
                end
            end

            // In a mirrored copy of the table: reflect back
            S_FLIP: begin
                pred_ok  <= 1'b1;
                pred_y_n <= y_fold[17:4];
                pred_f_n <= pf;
                fsm      <= S_WIN;
            end

            // Step 7: next window, centered on next frame's prediction
            S_WIN: begin
                cx   <= x_plus_vx[19:0];
                if (y_plus_vy < top)      cy <= sat_pos(cy_mir_top);
                else if (y_plus_vy > bot) cy <= sat_pos(cy_mir_bot);
                else                      cy <= y_plus_vy[18:0];
                half <= win_half_r + COAST_GROW * coast;
                fsm  <= S_WIN2;
            end

            S_WIN2: begin
                wx0 <= clamp_u(ex0, IMG_W - 1);
                wx1 <= clamp_u(ex1, IMG_W - 1);
                wy0 <= clamp_u(ey0, IMG_H - 1);
                wy1 <= clamp_u(ey1, IMG_H - 1);
                fsm <= S_OUT;
            end

            // Drive I3 and I4 together and pulse trk_valid
            S_OUT: begin
                trk_valid   <= 1'b1;
                trk_state   <= state;
                trk_x       <= clamp_u(x_q4, (IMG_W - 1) * 16);
                trk_y       <= clamp_u(y_q4, (IMG_H - 1) * 16);
                trk_vx      <= vx;
                trk_vy      <= vy;
                pred_valid  <= pred_ok;
                pred_y      <= pred_ok ? pred_y_n : 14'd0;
                pred_frames <= pred_ok ? pred_f_n : 12'd0;
                evt_bounce  <= ev_bounce;
                evt_hit     <= ev_hit;
                trk_frame   <= frame_r;
                win_all     <= (state == SEARCHING);
                if (state == SEARCHING) begin
                    win_x0 <= 10'd0;
                    win_x1 <= IMG_W - 1;
                    win_y0 <= 10'd0;
                    win_y1 <= IMG_H - 1;
                end else begin
                    win_x0 <= wx0;
                    win_x1 <= wx1;
                    win_y0 <= wy0;
                    win_y1 <= wy1;
                end
                fsm <= S_IDLE;
            end

            default: fsm <= S_IDLE;
            endcase
        end
    end

endmodule
