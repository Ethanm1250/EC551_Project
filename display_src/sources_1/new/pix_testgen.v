`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 10/28/2026 08:48:19 PM
// Design Name: 
// Module Name: pix_testgen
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


module pix_testgen #(
    parameter IMG_W = 640,
    parameter IMG_H = 400,
    parameter BALL_RADIUS = 7
)(
    input wire clk,
    input wire rst,

    // Configuration
    input wire [31:0] frame_period,
    input wire signed [9:0] velocity_x,
    input wire signed [9:0] velocity_y,

    // I1 Pixel Stream
    output reg pix_valid,
    output reg [7:0] pix_data,
    output reg [9:0] pix_x,
    output reg [9:0] pix_y,
    output reg pix_sof, // start of frame
    output reg pix_eol, // end of line
    output reg pix_eof  // end of frame
);

    // FSM states
    localparam OUTPUT_FRAME = 1'b0;
    localparam FRAME_WAIT   = 1'b1;

    reg state;

    // Internal pixel coordinates (current pixel)
    reg [9:0] x_count;
    reg [9:0] y_count;

    // Frame timing
    reg [31:0] frame_count;

    // Ball position and velocity
    reg signed [11:0] ball_x;
    reg signed [11:0] ball_y;

    reg signed [11:0] ball_vx;
    reg signed [11:0] ball_vy;

    // Pixel distance from ball center
    wire signed [11:0] dx;
    wire signed [11:0] dy;

    // dx = x_pixel - x_ball
    // dy = y_pixel - y_ball
    assign dx = $signed({2'b00, x_count}) - ball_x;
    assign dy = $signed({2'b00, y_count}) - ball_y;

    // Squared distance calculation
    wire signed [23:0] dx_sq;
    wire signed [23:0] dy_sq;

    assign dx_sq = dx * dx;
    assign dy_sq = dy * dy;

    wire ball_pixel;

    // sum of square distances <= square radius --> pixel is part of ball
    assign ball_pixel =
        (dx_sq + dy_sq <= BALL_RADIUS * BALL_RADIUS);

    // FSM and pixel generation
    always @(posedge clk) begin
        if (rst) begin
            state <= OUTPUT_FRAME;

            x_count <= 0;
            y_count <= 0;

            frame_count <= 0;

            ball_x <= IMG_W / 2;
            ball_y <= IMG_H / 2;

            ball_vx <= velocity_x;
            ball_vy <= velocity_y;

            pix_valid <= 0;
            pix_data <= 0;
            pix_x <= 0;
            pix_y <= 0;
            pix_sof <= 0;   
            pix_eol <= 0;
            pix_eof <= 0;
        end
        else begin
            // Default pulse signals
            pix_valid <= 0;
            pix_sof <= 0;
            pix_eol <= 0;
            pix_eof <= 0;

            // Frame timer
            frame_count <= frame_count + 1;

            case (state)
                // Generate one pixel per clock
                OUTPUT_FRAME: begin
                    pix_valid <= 1;
                    pix_x <= x_count;
                    pix_y <= y_count;

                    if (ball_pixel)
                        pix_data <= 8'd255;
                    else
                        pix_data <= 8'd0;

                    // First pixel of frame
                    if (x_count == 0 && y_count == 0)
                        pix_sof <= 1;

                    // Last pixel of row
                    if (x_count == IMG_W - 1) begin
                        pix_eol <= 1;
                        x_count <= 0;

                        // Last row of frame
                        if (y_count == IMG_H - 1) begin
                            pix_eof <= 1;
                            y_count <= 0;
                            state <= FRAME_WAIT;
                        end
                        else begin
                            y_count <= y_count + 1;
                        end
                    end
                    else begin
                        x_count <= x_count + 1;
                    end
                end
                // Wait for next frame and update ball
                FRAME_WAIT: begin
                    if (frame_count >= frame_period - 1) begin
                        frame_count <= 0;
                        state <= OUTPUT_FRAME;

                        // Update ball X position
                        if ((ball_x + ball_vx >= IMG_W - BALL_RADIUS - 1) ||
                            (ball_x + ball_vx <= BALL_RADIUS)) begin
                            ball_vx <= -ball_vx;
                            ball_x <= ball_x - ball_vx;
                        end
                        else begin
                            ball_x <= ball_x + ball_vx;
                        end
                        // Update ball Y position
                        if ((ball_y + ball_vy >= IMG_H - BALL_RADIUS - 1) ||
                            (ball_y + ball_vy <= BALL_RADIUS)) begin
                            ball_vy <= -ball_vy;
                            ball_y <= ball_y - ball_vy;
                        end
                        else begin
                            ball_y <= ball_y + ball_vy;
                        end
                    end
                end
            endcase
        end
    end
endmodule
