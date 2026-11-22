`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/20/2026 04:20:15 PM
// Design Name: 
// Module Name: tracking_display_cdc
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


// One-deep coherent CDC mailbox with latest-value coalescing.
// Source: 150 MHz processing clock. Destination: 148.5 MHz display clock.
// Resets must be asserted in both domains together; deassert synchronously
// to each domain externally. No independent single-domain resets in flight.
// src_trk_valid: one-cycle pulse; all src_* fields valid on that edge.
// dst_frame_commit: one-cycle pulse in display domain during vertical blanking.
// dst_track_update: one-cycle pulse, active values already registered when
// the downstream overlay samples the pulse on the following rising edge.
// If multiple source results arrive before commit, only latest is displayed.
module tracking_display_cdc (
    input  wire        src_clk,
    input  wire        src_rst,
    input  wire        src_trk_valid,
    input  wire [1:0]  src_trk_state,
    input  wire [13:0] src_trk_x,
    input  wire [13:0] src_trk_y,
    input  wire signed [15:0] src_trk_vx,
    input  wire signed [15:0] src_trk_vy,
    input  wire        src_pred_valid,
    input  wire [13:0] src_pred_y,
    input  wire [11:0] src_pred_frames,
    input  wire        src_evt_bounce,
    input  wire        src_evt_hit,
    input  wire [15:0] src_trk_frame,
    input  wire [9:0]  src_win_x0,
    input  wire [9:0]  src_win_x1,
    input  wire [9:0]  src_win_y0,
    input  wire [9:0]  src_win_y1,
    input  wire        src_win_all,

    input  wire        dst_clk,
    input  wire        dst_rst,
    input  wire        dst_frame_commit,
    output reg         dst_track_update,
    output reg  [1:0]  dst_trk_state,
    output reg  [13:0] dst_trk_x,
    output reg  [13:0] dst_trk_y,
    output reg signed [15:0] dst_trk_vx,
    output reg signed [15:0] dst_trk_vy,
    output reg         dst_pred_valid,
    output reg  [13:0] dst_pred_y,
    output reg  [11:0] dst_pred_frames,
    output reg         dst_evt_bounce,
    output reg         dst_evt_hit,
    output reg  [15:0] dst_trk_frame,
    output reg  [9:0]  dst_win_x0,
    output reg  [9:0]  dst_win_x1,
    output reg  [9:0]  dst_win_y0,
    output reg  [9:0]  dst_win_y1,
    output reg         dst_win_all
);
    localparam integer WIDTH = 2+14+14+16+16+1+14+12+1+1+16+10+10+10+10+1;
    wire [WIDTH-1:0] src_payload = {
        src_trk_state,src_trk_x,src_trk_y,src_trk_vx,src_trk_vy,
        src_pred_valid,src_pred_y,src_pred_frames,src_evt_bounce,
        src_evt_hit,src_trk_frame,src_win_x0,src_win_x1,
        src_win_y0,src_win_y1,src_win_all
    };

    // Source-side pending value is overwritten by newer results while busy.
    reg [WIDTH-1:0] latest_src;
    reg latest_valid;
    reg [WIDTH-1:0] held_src;
    reg req_toggle;
    (* ASYNC_REG = "TRUE" *) reg ack_meta, ack_sync;
    reg ack_toggle;

    always @(posedge src_clk) begin
        if (src_rst) begin
            latest_src   <= {WIDTH{1'b0}};
            latest_valid <= 1'b0;
            held_src     <= {WIDTH{1'b0}};
            req_toggle  <= 1'b0;
            ack_meta    <= 1'b0;
            ack_sync    <= 1'b0;
        end else begin
            ack_meta <= ack_toggle;
            ack_sync <= ack_meta;

            if (src_trk_valid) begin
                latest_src   <= src_payload;
                latest_valid <= 1'b1;
            end
            // When the mailbox is free, send the latest saved snapshot.
            // If a new sample arrives on this edge, it is saved for the
            // following transfer, preserving the latest sample semantics.
            if ((req_toggle == ack_sync) && latest_valid) begin
                held_src     <= latest_src;
                req_toggle  <= ~req_toggle;
                latest_valid <= src_trk_valid; // retain simultaneous new sample
            end
        end
    end

    // Request toggle synchronizer; held_src remains stable until ACK returns.
    (* ASYNC_REG = "TRUE" *) reg req_meta, req_sync;
    reg req_seen;
    reg [WIDTH-1:0] pending_dst;
    reg pending_valid;
    reg [WIDTH-1:0] active_dst;
    reg active_valid;

    always @(posedge dst_clk) begin
        if (dst_rst) begin
            req_meta <= 1'b0;
            req_sync <= 1'b0;
            req_seen <= 1'b0;
            ack_toggle <= 1'b0;
            pending_dst <= {WIDTH{1'b0}};
            pending_valid <= 1'b0;
            active_dst <= {WIDTH{1'b0}};
            active_valid <= 1'b0;
            dst_track_update <= 1'b0;
        end else begin
            req_meta <= req_toggle;
            req_sync <= req_meta;
            dst_track_update <= 1'b0;

            if (req_sync != req_seen) begin
                // Coherent multi-bit capture: source bus is held stable from
                // before synchronized request until after synchronized ACK.
                pending_dst <= held_src;
                pending_valid <= 1'b1;
                req_seen <= req_sync;
                ack_toggle <= req_sync;
            end

            if (dst_frame_commit && pending_valid) begin
                active_dst <= pending_dst;
                active_valid <= 1'b1;
                dst_track_update <= 1'b1;
                // Preserve an arrival coincident with frame_commit for next frame.
                pending_valid <= (req_sync != req_seen);
            end
        end
    end

    always @(*) begin
        {dst_trk_state,dst_trk_x,dst_trk_y,dst_trk_vx,dst_trk_vy,
         dst_pred_valid,dst_pred_y,dst_pred_frames,dst_evt_bounce,
         dst_evt_hit,dst_trk_frame,dst_win_x0,dst_win_x1,
         dst_win_y0,dst_win_y1,dst_win_all} = active_dst;
    end
endmodule




`timescale 1ns / 1ps

module display_frame_commit (
    input wire clk,
    input wire rst,
    input wire vtc_vsync,
    output wire frame_commit
);

    reg vsync_d;

    always @(posedge clk) begin
        if (rst)
            vsync_d <= 1'b0;
        else
            vsync_d <= vtc_vsync;
    end

    assign frame_commit = vtc_vsync && !vsync_d;

endmodule

