`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/07/2026 04:34:09 PM
// Design Name: 
// Module Name: display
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

// Convert a 640x400 image to a centered, 2x-scaled
// image on a 1920x1080 DisplayPort output.
//
// External framebuffer requirements:
// - Synchronous read
// - Two-cycle read latency
// - Read enable sampled with fb_rd_addr
module display_reader (
    input wire clk,
    input wire rst,

    // Display timing inputs (1920x1080 active area)
    input wire [11:0] disp_x,
    input wire [11:0] disp_y,
    input wire disp_valid,

    // External framebuffer read interface (I5)
    output wire [17:0] fb_rd_addr,
    output wire fb_rd_en,
    input wire [7:0] fb_rd_data,

    // Aligned output pixel
    output reg [7:0] gray_out,
    output reg [11:0] out_x,
    output reg [11:0] out_y,
    output reg out_valid,
    output reg out_inside
);

    // Fixed display configuration
    localparam SRC_W = 640;
    localparam SRC_H = 400;
    localparam X_START = 320;
    localparam X_END   = 1600;
    localparam Y_START = 140;
    localparam Y_END   = 940;

    // ------------------------------------------------------------
    // Image boundary detection
    // ------------------------------------------------------------

    wire inside_image;

    assign inside_image =
        disp_valid &&
        (disp_x >= X_START) &&
        (disp_x < X_END) &&
        (disp_y >= Y_START) &&
        (disp_y < Y_END);

    // Read only when the current display pixel belongs
    // to the scaled image region.
    assign fb_rd_en = inside_image && !rst;

    // First pixel of each scaled display row
    wire row_start;

    assign row_start =
        disp_valid &&
        (disp_x == X_START) &&
        (disp_y >= Y_START) &&
        (disp_y < Y_END);

    // First pixel of the entire scaled image
    wire image_start;

    assign image_start =
        disp_valid &&
        (disp_x == X_START) &&
        (disp_y == Y_START);

    // ------------------------------------------------------------
    // Framebuffer address generation
    // ------------------------------------------------------------

    reg [17:0] row_base;
    reg [9:0] col_offset;

    // Horizontal and vertical 2x duplication phases
    reg x_phase;
    reg y_phase;

    wire [17:0] current_addr;

    assign current_addr = row_base + {8'd0, col_offset};

    // Account for row-base updates at the first pixel
    // of a new display row.
    wire [17:0] next_row_base;

    assign next_row_base =
        image_start ? 18'd0 :
        (row_start && y_phase) ? row_base + 18'd640 :
        row_base;

    assign fb_rd_addr =
        !inside_image ? 18'd0 :
        row_start ? next_row_base :
        current_addr;

    // ------------------------------------------------------------
    // Address counter updates
    // ------------------------------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            row_base <= 18'd0;
            col_offset <= 10'd0;
            x_phase <= 1'b0;
            y_phase <= 1'b0;
        end else begin
            if (image_start) begin
                row_base <= 18'd0;
                col_offset <= 10'd0;

                x_phase <= 1'b1;
                y_phase <= 1'b0;
            end else if (row_start) begin
                col_offset <= 10'd0;
                x_phase <= 1'b1;

                // Advance the source row every second
                // display row.
                if (y_phase)
                    row_base <= row_base + 18'd640;

                y_phase <= ~y_phase;
            end else if (inside_image) begin

                // Advance the source column after
                // every two display pixels.
                if (x_phase)
                    col_offset <= col_offset + 10'd1;

                x_phase <= ~x_phase;
            end
        end
    end

    // ------------------------------------------------------------
    // BRAM read latency alignment
    //
    // Edge N:   framebuffer samples address and enable
    // Edge N+1: framebuffer data becomes valid
    // Edge N+2: reader registers grayscale output
    //
    // The coordinate pipeline advances continuously,
    // even when framebuffer reads are disabled.
    // ------------------------------------------------------------

    reg [11:0] x_d1, x_d2;
    reg [11:0] y_d1, y_d2;

    reg valid_d1, valid_d2;
    reg inside_d1, inside_d2;

    always @(posedge clk) begin
        if (rst) begin
            x_d1 <= 12'd0;
            x_d2 <= 12'd0;
            y_d1 <= 12'd0;
            y_d2 <= 12'd0;

            valid_d1 <= 1'b0;
            valid_d2 <= 1'b0;
            inside_d1 <= 1'b0;
            inside_d2 <= 1'b0;

            out_x <= 12'd0;
            out_y <= 12'd0;
            out_valid <= 1'b0;
            out_inside <= 1'b0;
            gray_out <= 8'd0;
        end else begin

            // Pipeline stage 1
            x_d1 <= disp_x;
            y_d1 <= disp_y;
            valid_d1 <= disp_valid;
            inside_d1 <= inside_image;

            // Pipeline stage 2
            x_d2 <= x_d1;
            y_d2 <= y_d1;
            valid_d2 <= valid_d1;
            inside_d2 <= inside_d1;

            // Registered output
            out_x <= x_d2;
            out_y <= y_d2;
            out_valid <= valid_d2;
            out_inside <= inside_d2;

            if (inside_d2)
                gray_out <= fb_rd_data;
            else
                gray_out <= 8'd0;
        end
    end

endmodule






// Temporary framebuffer for display testing.
// Loads a hardcoded 640x400 grayscale image.
// Two-cycle synchronous read latency.
module temp_framebuffer #(
    parameter MEM_FILE = "test_image.mem"
)(
    input wire clk,
    input wire rd_en,
    input wire [17:0] rd_addr,
    output reg [7:0] rd_data
);

    reg [7:0] mem [0:255999];
    reg [7:0] read_stage1;

    initial begin
        $readmemh(MEM_FILE, mem);
    end

    always @(posedge clk) begin
        // Only access memory when a valid pixel is requested.
        if (rd_en)
            read_stage1 <= mem[rd_addr];

        // Always advance the output pipeline.
        rd_data <= read_stage1;
    end

endmodule
