`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/07/2026 05:20:39 PM
// Design Name: 
// Module Name: display_tb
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


module display_top_tb;

    reg clk = 0;
    reg rst = 1;

    wire [7:0] gray_out;
    wire [11:0] out_x;
    wire [11:0] out_y;
    wire out_valid;
    wire out_inside;

    integer image_file;
    integer pixel_count;
    integer row_count;

    // Approximately 150 MHz
    always #3.333 clk = ~clk;

    display_top_v1 dut (
        .clk(clk),
        .rst(rst),

        .gray_out(gray_out),
        .out_x(out_x),
        .out_y(out_y),
        .out_valid(out_valid),
        .out_inside(out_inside)
    );

    initial begin
        image_file = $fopen("display_output.pgm", "w");

        if (image_file == 0) begin
            $display("ERROR: Could not open output image.");
            $finish;
        end

        // PGM ASCII header
        $fdisplay(image_file, "P2");
        $fdisplay(image_file, "1920 1080");
        $fdisplay(image_file, "255");

        pixel_count = 0;
        row_count = 0;

        repeat (10) @(negedge clk);
        rst = 0;
    end

    // Capture output pixels after nonblocking assignments settle
    always @(negedge clk) begin
        if (!rst && out_valid && pixel_count < 1920*1080) begin

            $fwrite(image_file, "%0d ", gray_out);

            pixel_count = pixel_count + 1;
            row_count = row_count + 1;

            if (row_count == 1920) begin
                $fwrite(image_file, "\n");
                row_count = 0;
            end

            if (pixel_count == 1920*1080) begin
                $fclose(image_file);

                $display("Image generated successfully.");
                $display("Pixels written: %0d", pixel_count);
                $display("File: display_output.pgm");

                $finish;
            end
        end
    end

    // Simulation timeout
    initial begin
        repeat (2200*1125 + 100) @(posedge clk);

        $display("ERROR: Simulation timed out.");
        $finish;
    end

endmodule
