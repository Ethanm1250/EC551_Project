`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 10/28/2026 09:00:14 PM
// Design Name: 
// Module Name: pix_testgen_tb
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


module tb_pix_testgen;

    // ============================================================
    // Parameters
    // ============================================================

    localparam IMG_W = 640;
    localparam IMG_H = 400;
    localparam BALL_RADIUS = 7;

    localparam FRAME_PERIOD = 375000;
    localparam NUM_FRAMES = 100;

    // ============================================================
    // Clock and reset
    // ============================================================

    reg clk = 0;
    reg rst = 1;

    // 150 MHz clock (approximately)
    always #3.333 clk = ~clk;

    // ============================================================
    // Configuration
    // ============================================================

    reg [31:0] frame_period = FRAME_PERIOD;

    reg signed [9:0] velocity_x = 10'sd5;
    reg signed [9:0] velocity_y = 10'sd2;

    // ============================================================
    // DUT outputs
    // ============================================================

    wire pix_valid;
    wire [7:0] pix_data;
    wire [9:0] pix_x;
    wire [9:0] pix_y;
    wire pix_sof;
    wire pix_eol;
    wire pix_eof;

    // ============================================================
    // DUT
    // ============================================================

    pix_testgen #(
        .IMG_W(IMG_W),
        .IMG_H(IMG_H),
        .BALL_RADIUS(BALL_RADIUS)
    ) dut (
        .clk(clk),
        .rst(rst),

        .frame_period(frame_period),
        .velocity_x(velocity_x),
        .velocity_y(velocity_y),

        .pix_valid(pix_valid),
        .pix_data(pix_data),
        .pix_x(pix_x),
        .pix_y(pix_y),
        .pix_sof(pix_sof),
        .pix_eol(pix_eol),
        .pix_eof(pix_eof)
    );

    // ============================================================
    // Testbench variables
    // ============================================================

    integer frame_num = 0;
    integer pixel_count = 0;
    integer bright_count = 0;

    integer sum_x = 0;
    integer sum_y = 0;

    integer expected_x = 0;
    integer expected_y = 0;

    integer errors = 0;
    integer position_errors = 0;
    integer pixel_errors = 0;

    integer cycle_count = 0;
    integer last_eof_cycle = -1;
    integer last_sof_cycle = -1;

    real center_x = 0.0;
    real center_y = 0.0;

    // ============================================================
    // Position reference model
    // ============================================================

    integer ref_x;
    integer ref_y;

    integer ref_vx;
    integer ref_vy;

    integer next_x;
    integer next_y;

    // Pixel comparison variables
    integer dx_ref;
    integer dy_ref;

    reg [7:0] expected_pixel;

    // ============================================================
    // Reference position update
    // ============================================================

    task update_reference_position;
    begin

        // Calculate next horizontal position
        next_x = ref_x + ref_vx;

        if ((next_x >= IMG_W - BALL_RADIUS - 1) ||
            (next_x <= BALL_RADIUS)) begin

            ref_x = ref_x - ref_vx;
            ref_vx = -ref_vx;

        end
        else begin

            ref_x = next_x;

        end

        // Calculate next vertical position
        next_y = ref_y + ref_vy;

        if ((next_y >= IMG_H - BALL_RADIUS - 1) ||
            (next_y <= BALL_RADIUS)) begin

            ref_y = ref_y - ref_vy;
            ref_vy = -ref_vy;

        end
        else begin

            ref_y = next_y;

        end

    end
    endtask

    // ============================================================
    // Test initialization
    // ============================================================

    initial begin

        // Initialize reference model
        ref_x = IMG_W / 2;
        ref_y = IMG_H / 2;

        ref_vx = velocity_x;
        ref_vy = velocity_y;

        $display("======================================");
        $display("       PIX_TESTGEN TESTBENCH");
        $display("======================================");

        repeat (5) @(negedge clk);
        rst = 0;

        // Wait for requested number of frames
        wait (frame_num == NUM_FRAMES);

        $display("\n======================================");
        $display("          TEST COMPLETE");
        $display("======================================");

        $display("Frames tested:   %0d", frame_num);
        $display("Position errors: %0d", position_errors);
        $display("Pixel errors:    %0d", pixel_errors);
        $display("Total errors:    %0d", errors);

        if (errors == 0)
            $display("RESULT: PASS");
        else
            $display("RESULT: FAIL");

        $finish;

    end

    // ============================================================
    // Output monitoring
    // ============================================================

    always @(negedge clk) begin

        if (!rst) begin

            cycle_count = cycle_count + 1;

            // ----------------------------------------------------
            // Valid pixel processing
            // ----------------------------------------------------

            if (pix_valid) begin

                // Check coordinate ordering
                if ((pix_x !== expected_x) ||
                    (pix_y !== expected_y)) begin

                    $display(
                        "ERROR: Frame %0d coordinate mismatch. Expected (%0d,%0d), got (%0d,%0d)",
                        frame_num + 1,
                        expected_x,
                        expected_y,
                        pix_x,
                        pix_y
                    );

                    errors = errors + 1;

                end

                // Check SOF
                if (pix_sof !==
                    ((expected_x == 0) && (expected_y == 0))) begin

                    $display(
                        "ERROR: Frame %0d incorrect pix_sof at (%0d,%0d)",
                        frame_num + 1,
                        pix_x,
                        pix_y
                    );

                    errors = errors + 1;

                end

                // Check EOL
                if (pix_eol !== (expected_x == IMG_W - 1)) begin

                    $display(
                        "ERROR: Frame %0d incorrect pix_eol at (%0d,%0d)",
                        frame_num + 1,
                        pix_x,
                        pix_y
                    );

                    errors = errors + 1;

                end

                // Check EOF
                if (pix_eof !==
                    ((expected_x == IMG_W - 1) &&
                     (expected_y == IMG_H - 1))) begin

                    $display(
                        "ERROR: Frame %0d incorrect pix_eof at (%0d,%0d)",
                        frame_num + 1,
                        pix_x,
                        pix_y
                    );

                    errors = errors + 1;

                end

                // ------------------------------------------------
                // Frame timing checks
                // ------------------------------------------------

                if (pix_sof) begin

                    // Check minimum idle gap
                    if (last_eof_cycle >= 0) begin

                        if ((cycle_count - last_eof_cycle - 1) < 1000) begin

                            $display(
                                "ERROR: Insufficient idle cycles between frames"
                            );

                            errors = errors + 1;

                        end

                    end

                    // Check exact frame period
                    if (last_sof_cycle >= 0) begin

                        if ((cycle_count - last_sof_cycle) != FRAME_PERIOD) begin

                            $display(
                                "ERROR: Incorrect frame period. Expected %0d, got %0d",
                                FRAME_PERIOD,
                                cycle_count - last_sof_cycle
                            );

                            errors = errors + 1;

                        end

                    end

                    last_sof_cycle = cycle_count;

                end

                // ------------------------------------------------
                // Pixel-by-pixel reference comparison
                // ------------------------------------------------

                dx_ref = $signed({1'b0, pix_x}) - ref_x;
                dy_ref = $signed({1'b0, pix_y}) - ref_y;

                if ((dx_ref * dx_ref + dy_ref * dy_ref)
                    <= BALL_RADIUS * BALL_RADIUS) begin

                    expected_pixel = 8'd255;

                end
                else begin

                    expected_pixel = 8'd0;

                end

                if (pix_data !== expected_pixel) begin

                    // Limit error messages
                    if (pixel_errors < 20) begin

                        $display(
                            "ERROR: Frame %0d pixel mismatch at (%0d,%0d). Expected=%0d, Got=%0d",
                            frame_num + 1,
                            pix_x,
                            pix_y,
                            expected_pixel,
                            pix_data
                        );

                    end

                    pixel_errors = pixel_errors + 1;
                    errors = errors + 1;

                end

                // ------------------------------------------------
                // Pixel statistics
                // ------------------------------------------------

                pixel_count = pixel_count + 1;

                if (pix_data == 8'd255) begin

                    bright_count = bright_count + 1;

                    sum_x = sum_x + pix_x;
                    sum_y = sum_y + pix_y;

                end
                else if (pix_data !== 8'd0) begin

                    $display(
                        "ERROR: Unexpected pixel brightness %0d",
                        pix_data
                    );

                    errors = errors + 1;

                end

                // ------------------------------------------------
                // Update expected coordinates
                // ------------------------------------------------

                if (expected_x == IMG_W - 1) begin

                    expected_x = 0;

                    if (expected_y == IMG_H - 1)
                        expected_y = 0;
                    else
                        expected_y = expected_y + 1;

                end
                else begin

                    expected_x = expected_x + 1;

                end

            end

            // ----------------------------------------------------
            // Invalid pixel checks
            // ----------------------------------------------------

            if (!pix_valid) begin

                if (pix_sof || pix_eol || pix_eof) begin

                    $display(
                        "ERROR: Frame control signal asserted while pix_valid=0"
                    );

                    errors = errors + 1;

                end

            end

            // ----------------------------------------------------
            // End-of-frame processing
            // ----------------------------------------------------

            if (pix_valid && pix_eof) begin

                frame_num = frame_num + 1;

                last_eof_cycle = cycle_count;

                // Check total pixels
                if (pixel_count != IMG_W * IMG_H) begin

                    $display(
                        "ERROR: Frame %0d pixel count = %0d, expected %0d",
                        frame_num,
                        pixel_count,
                        IMG_W * IMG_H
                    );

                    errors = errors + 1;

                end

                // --------------------------------------------
                // Calculate centroid BEFORE resetting sums
                // --------------------------------------------

                if (bright_count > 0) begin

                    center_x = $itor(sum_x) / $itor(bright_count);
                    center_y = $itor(sum_y) / $itor(bright_count);

                end
                else begin

                    center_x = -1.0;
                    center_y = -1.0;

                    $display(
                        "ERROR: Frame %0d no ball detected",
                        frame_num
                    );

                    errors = errors + 1;

                end

                // --------------------------------------------
                // Check ball size
                // --------------------------------------------

                if (bright_count != 149) begin

                    $display(
                        "ERROR: Frame %0d unexpected ball size: %0d pixels",
                        frame_num,
                        bright_count
                    );

                    errors = errors + 1;

                end

                // --------------------------------------------
                // Verify ball position
                // --------------------------------------------

                if (bright_count > 0) begin

                    if ((center_x < ref_x - 0.25) ||
                        (center_x > ref_x + 0.25) ||
                        (center_y < ref_y - 0.25) ||
                        (center_y > ref_y + 0.25)) begin

                        $display(
                            "ERROR: Frame %0d position mismatch",
                            frame_num
                        );

                        $display(
                            "  Expected: (%0d, %0d)",
                            ref_x,
                            ref_y
                        );

                        $display(
                            "  Measured: (%0.2f, %0.2f)",
                            center_x,
                            center_y
                        );

                        position_errors = position_errors + 1;
                        errors = errors + 1;

                    end

                end

                // --------------------------------------------
                // Frame summary
                // --------------------------------------------

                $display(
                    "Frame %0d: pixels=%0d, ball_pixels=%0d, expected=(%0d,%0d), measured=(%0.2f,%0.2f)",
                    frame_num,
                    pixel_count,
                    bright_count,
                    ref_x,
                    ref_y,
                    center_x,
                    center_y
                );

                // --------------------------------------------
                // Update reference for NEXT frame
                // --------------------------------------------

                update_reference_position();

                // --------------------------------------------
                // Reset frame statistics
                // --------------------------------------------

                pixel_count = 0;
                bright_count = 0;

                sum_x = 0;
                sum_y = 0;

            end

        end

    end

    // ============================================================
    // Timeout protection
    // ============================================================

    initial begin

        #300000000;

        $display("ERROR: Simulation timeout");
        $finish;

    end

endmodule