// Used to run tb_ball_track.v on Kevin's v4 ball_track (renamed ball_track_k):
//   sed "s/^module ball_track /module ball_track_k /" old/ball_track.v > k.v
//   iverilog -g2005 -o tb_k sim/vision/tb_ball_track.v sim/vision/tb_ball_track_v4_adapter.v k.v
// adapter: Kevin's v4 ball_track behind the v5 port list (new inputs ignored)
module ball_track #(parameter IMG_W = 640, parameter IMG_H = 400) (
    input pix_clk, input rst,
    input meas_valid, input meas_found, input [13:0] meas_x, input [13:0] meas_y,
    input [11:0] meas_n, input meas_partial, input [15:0] meas_frame,
    input [7:0] trk_alpha, input [7:0] trk_beta, input [9:0] trk_rod_x,
    input [9:0] trk_wall_top, input [9:0] trk_wall_bot, input [9:0] trk_wall_left, input [9:0] trk_wall_right,
    input [7:0] trk_win_half, input [7:0] trk_coast_max, input [7:0] trk_hit_thresh, input [9:0] ball_area,
    output [9:0] win_x0, output [9:0] win_x1, output [9:0] win_y0, output [9:0] win_y1, output win_all,
    output trk_valid, output [1:0] trk_state, output [13:0] trk_x, output [13:0] trk_y,
    output signed [15:0] trk_vx, output signed [15:0] trk_vy, output pred_valid, output [13:0] pred_y,
    output [11:0] pred_frames, output evt_bounce, output evt_hit, output [15:0] trk_frame,
    output [3:0] trk_k, output [4:0] trk_gap);
    assign trk_k = 4'd8, trk_gap = 5'd0;
    ball_track_k #(.IMG_W(IMG_W), .IMG_H(IMG_H)) k (
        .pix_clk(pix_clk), .rst(rst), .meas_valid(meas_valid), .meas_found(meas_found),
        .meas_x(meas_x), .meas_y(meas_y), .meas_n(meas_n), .meas_frame(meas_frame),
        .trk_alpha(trk_alpha), .trk_beta(trk_beta), .trk_rod_x(trk_rod_x),
        .trk_wall_top(trk_wall_top), .trk_wall_bot(trk_wall_bot),
        .trk_win_half(trk_win_half), .trk_coast_max(trk_coast_max), .trk_hit_thresh(trk_hit_thresh),
        .win_x0(win_x0), .win_x1(win_x1), .win_y0(win_y0), .win_y1(win_y1), .win_all(win_all),
        .trk_valid(trk_valid), .trk_state(trk_state), .trk_x(trk_x), .trk_y(trk_y),
        .trk_vx(trk_vx), .trk_vy(trk_vy), .pred_valid(pred_valid), .pred_y(pred_y),
        .pred_frames(pred_frames), .evt_bounce(evt_bounce), .evt_hit(evt_hit), .trk_frame(trk_frame));
endmodule
