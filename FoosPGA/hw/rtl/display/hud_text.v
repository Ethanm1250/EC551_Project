// =============================================================================
// hud_text.v  --  text on top of the whole 1920 x 1080 screen (stats panels)
// =============================================================================
//
// The screen is a grid of 120 columns x 33 rows of characters. Each character
// is the 8 x 16 font drawn twice as big: 16 x 32 screen pixels. Linux writes
// the characters (vision.py hud) through the vision_tracker registers
// (HUD_ADDR / HUD_DATA); they arrive here as hud_we / hud_waddr / hud_wdata.
//
//   cell number = row x 120 + column          (row 0 = top, column 0 = left)
//   cell value  = [7:0] character (0 or 32 = nothing drawn)
//                 [11:8] colour (see the palette below)
//                 [12] dark box: fill the whole cell with near-black, so text
//                      stays readable on top of the camera picture
//
// The camera picture is in the middle (columns 20..99, rows 4..29 roughly);
// the free bands around it are where the stats go.
//
// TWO CLOCKS: the text memory is written on the vision clock (hud_wclk) and
// read on the display clock (clk). A block RAM with two clocks is the normal
// way to pass data between clock domains; at worst a character changes
// halfway down the screen for one frame.
//
// LATENCY: text_* come out 3 clocks after disp_x / disp_y, the same as the
// camera picture (display_reader), so display_v2 can just put them on top.
// =============================================================================

`timescale 1ns / 1ps

module hud_text (
    input             clk,          // display clock
    input             rst,

    input      [11:0] disp_x,       // 0..1919
    input      [11:0] disp_y,       // 0..1079
    input             disp_valid,

    // writes from Linux (vision clock domain)
    input             hud_wclk,
    input             hud_we,
    input      [11:0] hud_waddr,
    input      [15:0] hud_wdata,

    input             enable,       // DISP_CTRL[1]

    output reg        text_valid,   // 1 = this pixel is text (or a dark box)
    output reg  [7:0] text_r,
    output reg  [7:0] text_g,
    output reg  [7:0] text_b
);

    localparam COLS = 120;
    localparam ROWS = 33;

    // ---- the text memory (4096 cells, 3960 used) ----
    (* ram_style = "block" *)
    reg [15:0] cells [0:4095];

    integer i;
    initial begin
        for (i = 0; i < 4096; i = i + 1) cells[i] = 16'd0;    // blank at power-up
    end

    always @(posedge hud_wclk) begin
        if (hud_we) cells[hud_waddr] <= hud_wdata;
    end

    // ---- which cell, and where inside it, is this screen pixel ----
    wire [7:0]  col  = disp_x[11:4];                   // 16 px per column
    wire [5:0]  row  = disp_y[10:5];                   // 32 px per row
    wire [11:0] cell_n = {row, 7'd0} - {row, 3'd0} + col;   // row x 120 + col
    wire        in_grid = disp_valid && (col < COLS) && (row < ROWS);

    // clock 1: read the cell
    reg [15:0] cell_q;
    reg  [3:0] fy1;                 // font row (0..15): every font row is 2 screen rows
    reg  [2:0] fx1;                 // font column (0..7): every font column is 2 screen px
    reg        in1;
    always @(posedge clk) begin
        cell_q <= cells[cell_n];
        fy1    <= disp_y[4:1];
        fx1    <= disp_x[3:1];
        in1    <= in_grid && enable;
    end

    // clock 2: read the font (hud_font has 1 clock of latency)
    wire [7:0] font_bits;
    hud_font font (.clk(clk), .ch(cell_q[7:0]), .row(fy1), .bits(font_bits));

    reg  [3:0] colour2;
    reg        box2, in2;
    reg  [2:0] fx2;
    always @(posedge clk) begin
        colour2 <= cell_q[11:8];
        box2    <= cell_q[12];
        fx2     <= fx1;
        in2     <= in1;
    end

    // ---- 16 colours ----
    function [23:0] palette;
        input [3:0] c;
        begin
            case (c)
                4'd0:  palette = 24'hFFFFFF;   // white
                4'd1:  palette = 24'hA0A0A0;   // grey
                4'd2:  palette = 24'hFF4040;   // red
                4'd3:  palette = 24'h40FF40;   // green
                4'd4:  palette = 24'h4080FF;   // blue
                4'd5:  palette = 24'hFFFF40;   // yellow
                4'd6:  palette = 24'h40FFFF;   // cyan
                4'd7:  palette = 24'hFF40FF;   // magenta
                4'd8:  palette = 24'hFF9020;   // orange
                4'd9:  palette = 24'hA0FFA0;   // light green
                4'd10: palette = 24'hA0C8FF;   // light blue
                4'd11: palette = 24'hFFA0C8;   // pink
                4'd12: palette = 24'h606060;   // dark grey
                4'd13: palette = 24'hFFFFA0;   // light yellow
                4'd14: palette = 24'hB070FF;   // purple
                default: palette = 24'h000000; // black
            endcase
        end
    endfunction

    // clock 3: pixel on or off, colour
    wire        pixel_on = font_bits[3'd7 - fx2];      // bit 7 = left pixel
    wire [23:0] rgb      = palette(colour2);
    always @(posedge clk) begin
        if (rst) begin
            text_valid <= 1'b0;
            text_r <= 8'd0; text_g <= 8'd0; text_b <= 8'd0;
        end
        else begin
            text_valid <= in2 && (pixel_on || box2);
            if (pixel_on) begin
                text_r <= rgb[23:16];
                text_g <= rgb[15:8];
                text_b <= rgb[7:0];
            end
            else begin                                   // dark box
                text_r <= 8'd16; text_g <= 8'd16; text_b <= 8'd16;
            end
        end
    end

endmodule
