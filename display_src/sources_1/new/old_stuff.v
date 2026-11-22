`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/18/2026 04:52:08 PM
// Design Name: 
// Module Name: old_stuff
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


// top level display module
module display_top_v1 (
    input wire clk,
    input wire rst,

    // output for simulation/debugging
    output wire [7:0] gray_out,
    output wire [11:0] out_x,
    output wire [11:0] out_y,
    output wire out_valid,
    output wire out_inside
);
    // internal signals
    wire [11:0] disp_x;
    wire [11:0] disp_y;
    wire disp_valid;
    wire [17:0] fb_rd_addr;
    wire [7:0] fb_rd_data;

    video_timing timing_inst (
        .clk(clk),
        .rst(rst),

        .disp_x(disp_x),
        .disp_y(disp_y),
        .disp_valid(disp_valid)
    );

    display_reader reader_inst (
        .clk(clk),
        .rst(rst),

        .disp_x(disp_x),
        .disp_y(disp_y),
        .disp_valid(disp_valid),

        .fb_rd_addr(fb_rd_addr),
        .fb_rd_data(fb_rd_data),

        .gray_out(gray_out),
        .out_x(out_x),
        .out_y(out_y),
        .out_valid(out_valid),
        .out_inside(out_inside)
    );

    framebuffer #(
        .MEM_FILE("test_image.mem")
    ) framebuffer_inst (
        .clk(clk),

        .rd_addr(fb_rd_addr),
        .rd_data(fb_rd_data)
    );

endmodule





// generates the 1920 × 1080 active display coordinates, 
// including standard 1080p60 blanking intervals
// blanking interal = total - active, used to sync image lines + frames
module video_timing (
    input wire clk,
    input wire rst,

    output wire [11:0] disp_x,
    output wire [11:0] disp_y,
    output wire disp_valid
);

    localparam H_ACTIVE = 1920;
    localparam H_TOTAL  = 2200;
    localparam V_ACTIVE = 1080;
    localparam V_TOTAL  = 1125;

    reg [11:0] h_count;
    reg [11:0] v_count;

    always @(posedge clk) begin
        if(rst) begin
            h_count <= 0;
            v_count <= 0;
        end else begin
            if(h_count == H_TOTAL - 1) begin
                h_count <= 0;

                if(v_count == V_TOTAL - 1)
                    v_count <= 0;
                else
                    v_count <= v_count + 1;
            end else begin
                h_count <= h_count + 1;
            end
        end
    end

    assign disp_x = h_count;
    assign disp_y = v_count;
    assign disp_valid = (h_count < H_ACTIVE) && (v_count < V_ACTIVE);
endmodule
