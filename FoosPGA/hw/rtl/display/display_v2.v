`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/08/2026 03:11:49 PM
// Design Name: 
// Module Name: display_v2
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



// Receive video timing signals from the AMD VTC
// Generate display coordinates
// Read the appropriate grayscale pixel from the 640×400 framebuffer
// Scale and center the image using your existing display_reader.v
// Convert grayscale to RGB888 and pack it into the Zynq PS's 36-bit live-video input format
// Delay HSYNC, VSYNC, and DE to align with the framebuffer output
module display_pipeline (
    input  wire        clk,
    input  wire        rst,
    
    // External framebuffer read interface
    output wire [17:0] fb_rd_addr,
    output wire        fb_rd_en,
    input  wire [7:0]  fb_rd_data,

    // Tracking information (I4)
    input wire        track_update,
    input wire [1:0]  trk_state,
    input wire [13:0] trk_x,
    input wire [13:0] trk_y,
    input wire        pred_valid,
    input wire [13:0] pred_y,
    
    // Search window (I3)
    input wire [9:0] win_x0,
    input wire [9:0] win_x1,
    input wire [9:0] win_y0,
    input wire [9:0] win_y1,
    input wire       win_all,
    
    // Overlay configuration
    input wire [9:0] rod_x,
    input wire [4:0] overlay_en,

    // Rod masks (from vision_tracker): 8 x {[31] on, [25:16] x1, [9:0] x0}
    input wire [255:0] mask_lines,
    input wire [63:0]  mask_slopes,
    input wire         show_masks,

    // v6: predicted path, text overlay (from vision_tracker; tracking_display_cdc
    // for the speeds). wall_lines / disp_ctrl change only when Linux writes them.
    input wire signed [15:0] trk_vx,         // tracking_display_cdc dst_trk_vx
    input wire signed [15:0] trk_vy,         // tracking_display_cdc dst_trk_vy
    input wire [31:0]  wall_lines,           // [9:0] top, [25:16] bottom
    input wire [31:0]  disp_ctrl,            // [0] path [1] text [2] blend the path
    input wire         hud_wclk,             // the vision tracker's clock
    input wire         hud_we,               // text writes (in the hud_wclk domain)
    input wire [11:0]  hud_waddr,
    input wire [15:0]  hud_wdata,

    // Timing signals from AMD VTC
    input  wire        vtc_active_video,
    input  wire        vtc_hsync,
    input  wire        vtc_vsync,

    // Native live-video outputs to Zynq PS
    output wire [35:0] dp_pixel,
    output wire        dp_de,
    output wire        dp_hsync,
    output wire        dp_vsync
);

    // ============================================================
    // 1. Display coordinates from VTC timing
    // ============================================================

    wire [11:0] disp_x;
    wire [11:0] disp_y;
    wire        disp_valid;

    video_coordinate_gen #(
        .H_ACTIVE(1920),
        .V_ACTIVE(1080)
    ) coord_inst (
        .clk(clk),
        .rst(rst),

        .active_video(vtc_active_video),
        .vsync(vtc_vsync),

        .disp_x(disp_x),
        .disp_y(disp_y),
        .disp_valid(disp_valid)
    );

    // ============================================================
    // 2. Display reader
    // ============================================================

    wire [7:0]  gray_out;
    wire [11:0] out_x;
    wire [11:0] out_y;
    wire        out_valid;
    wire        out_inside;

    display_reader reader_inst (
        .clk(clk),
        .rst(rst),

        .disp_x(disp_x),
        .disp_y(disp_y),
        .disp_valid(disp_valid),

        .fb_rd_addr(fb_rd_addr),
        .fb_rd_data(fb_rd_data),
        .fb_rd_en(fb_rd_en),

        .gray_out(gray_out),
        .out_x(out_x),
        .out_y(out_y),
        .out_valid(out_valid),
        .out_inside(out_inside)
    );


    // overlay stuff

    wire overlay_valid;
    wire overlay_blend;
    wire [7:0] overlay_r;
    wire [7:0] overlay_g;
    wire [7:0] overlay_b;
    
    display_overlay overlay_inst (
        .clk(clk),
        .rst(rst),
    
        .disp_x(disp_x),
        .disp_y(disp_y),
        .disp_valid(disp_valid),
    
        .track_update(track_update),
    
        .trk_state(trk_state),
        .trk_x(trk_x),
        .trk_y(trk_y),
    
        .pred_valid(pred_valid),
        .pred_y(pred_y),
    
        .win_x0(win_x0),
        .win_x1(win_x1),
        .win_y0(win_y0),
        .win_y1(win_y1),
        .win_all(win_all),
    
        .rod_x(rod_x),
        .overlay_en(overlay_en),
        .mask_lines(mask_lines),
        .mask_slopes(mask_slopes),
        .show_masks(show_masks),

        .trk_vx(trk_vx),
        .trk_vy(trk_vy),
        .wall_top(wall_lines[9:0]),
        .wall_bot(wall_lines[25:16]),
        .path_enable(disp_ctrl[0]),
        .path_blend(disp_ctrl[2]),
    
        .overlay_valid(overlay_valid),
        .overlay_blend(overlay_blend),
        .overlay_r(overlay_r),
        .overlay_g(overlay_g),
        .overlay_b(overlay_b)
    );


    reg [1:0] overlay_valid_pipe;
    reg [1:0] overlay_blend_pipe;
    reg [7:0] overlay_r_pipe [0:1];
    reg [7:0] overlay_g_pipe [0:1];
    reg [7:0] overlay_b_pipe [0:1];
    
    always @(posedge clk) begin
        if (rst) begin
            overlay_valid_pipe <= 2'b00;
            overlay_blend_pipe <= 2'b00;
    
            overlay_r_pipe[0] <= 8'd0;
            overlay_r_pipe[1] <= 8'd0;
    
            overlay_g_pipe[0] <= 8'd0;
            overlay_g_pipe[1] <= 8'd0;
    
            overlay_b_pipe[0] <= 8'd0;
            overlay_b_pipe[1] <= 8'd0;
        end
        else begin
            overlay_valid_pipe <= {
                overlay_valid_pipe[0],
                overlay_valid
            };
            overlay_blend_pipe <= {overlay_blend_pipe[0], overlay_blend};
    
            overlay_r_pipe[0] <= overlay_r;
            overlay_r_pipe[1] <= overlay_r_pipe[0];
    
            overlay_g_pipe[0] <= overlay_g;
            overlay_g_pipe[1] <= overlay_g_pipe[0];
    
            overlay_b_pipe[0] <= overlay_b;
            overlay_b_pipe[1] <= overlay_b_pipe[0];
        end
    end



    // ============================================================
    // v6: text overlay (3 clocks behind disp_x/disp_y, like gray_out)
    // ============================================================

    wire       text_valid;
    wire [7:0] text_r, text_g, text_b;

    hud_text text_inst (
        .clk(clk), .rst(rst),
        .disp_x(disp_x), .disp_y(disp_y), .disp_valid(disp_valid),
        .hud_wclk(hud_wclk), .hud_we(hud_we), .hud_waddr(hud_waddr), .hud_wdata(hud_wdata),
        .enable(disp_ctrl[1]),
        .text_valid(text_valid), .text_r(text_r), .text_g(text_g), .text_b(text_b)
    );

    // ============================================================
    // 3. Timing pipeline
    //
    // Delay VTC synchronization signals by 3 clock cycles
    // to align with the registered grayscale output.
    // ============================================================

    reg [2:0] hsync_pipe;
    reg [2:0] vsync_pipe;
    reg [2:0] de_pipe;

    always @(posedge clk) begin
        if (rst) begin
            hsync_pipe <= 3'b000;
            vsync_pipe <= 3'b000;
            de_pipe    <= 3'b000;
        end
        else begin
            hsync_pipe <= {hsync_pipe[1:0], vtc_hsync};
            vsync_pipe <= {vsync_pipe[1:0], vtc_vsync};
            de_pipe    <= {de_pipe[1:0], vtc_active_video};
        end
    end

    assign dp_hsync = hsync_pipe[2];
    assign dp_vsync = vsync_pipe[2];
    assign dp_de    = de_pipe[2];

    // ============================================================
    // 4. Grayscale to RGB888
    //
    // Zynq PS uses a 36-bit live-video pixel interface:
    // R[11:0], G[11:0], B[11:0].
    //
    // For RGB888, each 8-bit component occupies the upper
    // 8 bits of its 12-bit field.
    // ============================================================

    wire [7:0] red;
    wire [7:0] green;
    wire [7:0] blue;

    assign red   = gray_out;
    assign green = gray_out;
    assign blue  = gray_out;

    // v6: text on top of everything; the path can be mixed 50/50 with the
    // camera pixel (so the ball still shows through it)
    wire [7:0] ovl_r = overlay_blend_pipe[1] ? ({1'b0, gray_out[7:1]} + {1'b0, overlay_r_pipe[1][7:1]})
                                             : overlay_r_pipe[1];
    wire [7:0] ovl_g = overlay_blend_pipe[1] ? ({1'b0, gray_out[7:1]} + {1'b0, overlay_g_pipe[1][7:1]})
                                             : overlay_g_pipe[1];
    wire [7:0] ovl_b = overlay_blend_pipe[1] ? ({1'b0, gray_out[7:1]} + {1'b0, overlay_b_pipe[1][7:1]})
                                             : overlay_b_pipe[1];

    wire [7:0] final_r =
        text_valid ? text_r : overlay_valid_pipe[1] ? ovl_r : gray_out;

    wire [7:0] final_g =
        text_valid ? text_g : overlay_valid_pipe[1] ? ovl_g : gray_out;
    
    wire [7:0] final_b =
        text_valid ? text_b : overlay_valid_pipe[1] ? ovl_b : gray_out;
    
    assign dp_pixel = {
        final_r, 4'b0000,
        final_g, 4'b0000,
        final_b, 4'b0000
    };
    
endmodule





// generate output display coordinates accordinging to VTC timing
module video_coordinate_gen #(
    parameter H_ACTIVE = 1920,
    parameter V_ACTIVE = 1080
)(
    input wire clk,
    input wire rst,

    input wire active_video,
    input wire vsync,

    output wire [11:0] disp_x,
    output wire [11:0] disp_y,
    output wire        disp_valid
);

    reg [11:0] x_count;
    reg [11:0] y_count;

    reg active_video_d;
    reg vsync_d;
    reg first_line_pending;
    reg frame_synced;

    wire line_start = active_video && !active_video_d;
    wire vsync_rise = vsync && !vsync_d;

    assign disp_x = line_start ? 12'd0 : x_count;
    assign disp_y = first_line_pending ? 12'd0 :
        line_start ? ((y_count == V_ACTIVE - 1) ? 
        12'd0 : y_count + 12'd1) : y_count;
    assign disp_valid = active_video && frame_synced;

    always @(posedge clk) begin
        if (rst) begin
            x_count <= 0;
            y_count <= 0;

            active_video_d <= 0;
            vsync_d <= 0;

            first_line_pending <= 1;
            frame_synced <= 0;
        end
        else begin
            active_video_d <= active_video;
            vsync_d <= vsync;

            if (vsync_rise) begin
                x_count <= 0;
                y_count <= 0;
                first_line_pending <= 1;
                frame_synced <= 1;
            end
            else if (line_start) begin
                x_count <= 1;

                if (first_line_pending) begin
                    y_count <= 0;
                    first_line_pending <= 0;
                end
                else if (y_count == V_ACTIVE - 1)
                    y_count <= 0;
                else
                    y_count <= y_count + 1;
            end
            else if (active_video) begin
                if (x_count == H_ACTIVE - 1)
                    x_count <= 0;
                else
                    x_count <= x_count + 1;
            end
        end
    end
endmodule

