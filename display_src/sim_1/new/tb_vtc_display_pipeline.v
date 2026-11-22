`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/18/2026 09:28:55 PM
// Design Name: 
// Module Name: tb_vtc_display_pipeline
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

module tb_vtc_display_pipeline;
    localparam integer H_ACTIVE = 1920;
    localparam integer V_ACTIVE = 1080;
    localparam integer FRAME_PIXELS = H_ACTIVE * V_ACTIVE;
    localparam integer UPDATE_INTERVAL = 10000;
    localparam integer TRAIL_LEN = 32;
    localparam integer WRITE_PPM = 1; // Set to 1 to save the full RGB frame.

    reg clk = 1'b0;
    always #3.367003367 clk = ~clk; // 148.5 MHz
    reg rst = 1'b1;

    wire vtc_de, vtc_hsync, vtc_vsync;
    wire [35:0] dp_pixel;
    wire dp_de, dp_hsync, dp_vsync;

    // External framebuffer interface (same clock, two-cycle read latency).
    wire [17:0] fb_rd_addr;
    wire        fb_rd_en;
    wire [7:0]  fb_rd_data;

    temp_framebuffer #(.MEM_FILE("test_image.mem")) fb_inst (
        .clk(clk),
        .rd_en(fb_rd_en),
        .rd_addr(fb_rd_addr),
        .rd_data(fb_rd_data)
    );

    wire track_update;
    wire [1:0] trk_state;
    wire [13:0] trk_x, trk_y, pred_y;
    wire pred_valid;
    wire [9:0] win_x0, win_x1, win_y0, win_y1;
    wire win_all;
    wire [9:0] rod_x;
    wire [4:0] overlay_en;

    display_test_data #(
        .UPDATE_INTERVAL(UPDATE_INTERVAL)
    ) test_data_inst (
        .clk(clk), .rst(rst), .track_update(track_update),
        .trk_state(trk_state), .trk_x(trk_x), .trk_y(trk_y),
        .pred_valid(pred_valid), .pred_y(pred_y),
        .win_x0(win_x0), .win_x1(win_x1),
        .win_y0(win_y0), .win_y1(win_y1),
        .win_all(win_all), .rod_x(rod_x), .overlay_en(overlay_en)
    );

    design_1_v_tc_0_0 vtc_inst (
        .clk(clk), .clken(1'b1), .gen_clken(1'b1), .resetn(~rst),
        .active_video_out(vtc_de),
        .hsync_out(vtc_hsync), .vsync_out(vtc_vsync)
    );

    display_pipeline dut (
        .clk(clk), .rst(rst),
        .vtc_active_video(vtc_de),
        .vtc_hsync(vtc_hsync), .vtc_vsync(vtc_vsync),
        .track_update(track_update),
        .trk_state(trk_state), .trk_x(trk_x), .trk_y(trk_y),
        .pred_valid(pred_valid), .pred_y(pred_y),
        .win_x0(win_x0), .win_x1(win_x1),
        .win_y0(win_y0), .win_y1(win_y1), .win_all(win_all),
        .rod_x(rod_x), .overlay_en(overlay_en),
        .fb_rd_addr(fb_rd_addr),
        .fb_rd_en(fb_rd_en),
        .fb_rd_data(fb_rd_data),
        .dp_pixel(dp_pixel), .dp_de(dp_de),
        .dp_hsync(dp_hsync), .dp_vsync(dp_vsync)
    );

    wire [7:0] red   = dp_pixel[35:28];
    wire [7:0] green = dp_pixel[23:16];
    wire [7:0] blue  = dp_pixel[11:4];
    wire [23:0] rgb = {red, green, blue};

    reg [2:0] expected_hsync, expected_vsync, expected_de;
    always @(posedge clk) begin
        if (rst) begin
            expected_hsync <= 0;
            expected_vsync <= 0;
            expected_de <= 0;
        end else begin
            expected_hsync <= {expected_hsync[1:0], vtc_hsync};
            expected_vsync <= {expected_vsync[1:0], vtc_vsync};
            expected_de <= {expected_de[1:0], vtc_de};
        end
    end

    integer errors = 0;
    integer update_count = 0;
    integer trail_checks = 0;
    integer movement_checks = 0;
    integer pixel_count = 0;
    integer line_pixels = 0;
    integer line_count = 0;
    integer cross_pixels = 0;
    integer trail_pixels = 0;
    integer search_pixels = 0;
    integer prediction_pixels = 0;
    integer rod_pixels = 0;
    integer fd = 0;
    integer fb_enabled_reads = 0;
    integer fb_disabled_cycles = 0;
    integer fb_addr_errors = 0;
    wire expected_fb_enable =
        dut.disp_valid &&
        (dut.disp_x >= 12'd320) && (dut.disp_x < 12'd1600) &&
        (dut.disp_y >= 12'd140) && (dut.disp_y < 12'd940) && !rst;
    integer x, y;
    integer k;
    reg prev_de = 0;
    reg capturing = 0;
    reg completed = 0;
    reg check_enable = 0;

    // Independent reference history: newest position at index 0.
    reg [9:0] ref_x [0:TRAIL_LEN-1];
    reg [9:0] ref_y [0:TRAIL_LEN-1];
    reg [TRAIL_LEN-1:0] ref_valid;
    reg [9:0] previous_x, previous_y;
    reg have_previous;

    task fail;
        input [8*120-1:0] reason;
        begin
            if (errors < 20)
                $display("ERROR t=%0t: %0s", $time, reason);
            errors = errors + 1;
        end
    endtask

    // Scoreboard the trail on every tracking update. The overlay samples
    // track_update on a rising edge; #1 allows its NBA assignments to settle.
    // NOTE: Change 'overlay_inst' if your instance uses a different name.
    always @(posedge clk) begin
        if (rst) begin
            ref_valid = 0;
            have_previous = 0;
            update_count = 0;
            trail_checks = 0;
            movement_checks = 0;
            for (k = 0; k < TRAIL_LEN; k = k + 1) begin
                ref_x[k] = 0;
                ref_y[k] = 0;
            end
        end else if (track_update) begin
            // At this edge, the overlay stores the current Q10.4 position.
            if (have_previous &&
                ((trk_x[13:4] != previous_x) ||
                 (trk_y[13:4] != previous_y)))
                movement_checks = movement_checks + 1;

            previous_x = trk_x[13:4];
            previous_y = trk_y[13:4];
            have_previous = 1;

            for (k = TRAIL_LEN-1; k > 0; k = k - 1) begin
                ref_x[k] = ref_x[k-1];
                ref_y[k] = ref_y[k-1];
                ref_valid[k] = ref_valid[k-1];
            end
            ref_x[0] = trk_x[13:4];
            ref_y[0] = trk_y[13:4];
            ref_valid[0] = (trk_state != 2'd0);
            update_count = update_count + 1;

            #1;
            for (k = 0; k < TRAIL_LEN; k = k + 1) begin
                if (dut.overlay_inst.trail_valid[k] !== ref_valid[k])
                    fail("Trail validity mismatch");
                if (ref_valid[k] &&
                    ((dut.overlay_inst.trail_x[k] !== ref_x[k]) ||
                     (dut.overlay_inst.trail_y[k] !== ref_y[k])))
                    fail("Trail position mismatch");
                trail_checks = trail_checks + 1;
            end
        end
    end

    initial begin
        repeat (30) @(negedge clk);
        rst = 0;
        wait (dut.coord_inst.frame_synced === 1'b1);
        // Wait until the trail has filled before capturing the frame.
        wait (update_count >= 40);
        // Synchronize to a new full display frame.
        wait (dp_de === 1'b0);
        wait (dp_de === 1'b1 && dut.out_x == 12'd0 && dut.out_y == 12'd0);
        check_enable = 1'b1;
        if (WRITE_PPM) begin
            fd = $fopen("vtc_display_dynamic.ppm", "w");
            if (fd == 0) $fatal(1, "Could not create PPM file");
            $fdisplay(fd, "P3\n%0d %0d\n255", H_ACTIVE, V_ACTIVE);
        end
        $display("Starting dynamic overlay frame capture at t=%0t", $time);
    end

    // Sample after NBA updates.
    always @(negedge clk) begin
        if (!rst && !completed && check_enable) begin
            // Read requests are generated using the *undelayed* display
            // coordinates, not the delayed dp_de / out_x / out_y signals.
            if (fb_rd_en !== expected_fb_enable)
                fail("Framebuffer read enable mismatch");
            if (fb_rd_en) begin
                fb_enabled_reads = fb_enabled_reads + 1;
                if (fb_rd_addr >= 18'd256000) begin
                    fb_addr_errors = fb_addr_errors + 1;
                    fail("Framebuffer read address out of range");
                end
            end else begin
                fb_disabled_cycles = fb_disabled_cycles + 1;
            end
            if (dp_hsync !== expected_hsync[2]) fail("HSYNC alignment");
            if (dp_vsync !== expected_vsync[2]) fail("VSYNC alignment");
            if (dp_de !== expected_de[2]) fail("DE alignment");
            if (dp_de !== dut.out_valid) fail("Output valid alignment");

            if (dp_de && !capturing && dut.out_x == 0 && dut.out_y == 0)
                capturing = 1;

            if (capturing) begin
                if (dp_de) begin
                    x = pixel_count % H_ACTIVE;
                    y = pixel_count / H_ACTIVE;
                    if (dut.out_x !== x || dut.out_y !== y)
                        fail("Display coordinate mismatch");
                    if (dp_pixel[27:24] !== 4'b0 ||
                        dp_pixel[15:12] !== 4'b0 ||
                        dp_pixel[3:0] !== 4'b0)
                        fail("RGB 12-bit packing mismatch");

                    // The five distinct overlay colors must all appear.
                    // This is a coverage check, not an exact per-pixel oracle.
                    case (rgb)
                        24'h00FF00: cross_pixels = cross_pixels + 1;
                        24'hFF8000: trail_pixels = trail_pixels + 1;
                        24'hFFFF00: search_pixels = search_pixels + 1;
                        24'hFF00FF: prediction_pixels = prediction_pixels + 1;
                        24'h0080FF: rod_pixels = rod_pixels + 1;
                    endcase

                    if (WRITE_PPM)
                        $fdisplay(fd, "%0d %0d %0d", red, green, blue);
                    pixel_count = pixel_count + 1;
                    line_pixels = line_pixels + 1;
                end
                if (!dp_de && prev_de) begin
                    if (line_pixels != H_ACTIVE)
                        fail("Incorrect active pixels per line");
                    line_count = line_count + 1;
                    line_pixels = 0;
                end
                if (pixel_count == FRAME_PIXELS) begin
                    completed = 1;
                    if (WRITE_PPM) $fclose(fd);
                    if (fb_enabled_reads == 0) fail("No framebuffer reads issued");
                    if (fb_disabled_cycles == 0) fail("Framebuffer enable never deasserted");
                    if (update_count < 40) fail("Insufficient tracking updates");
                    if (movement_checks < 32) fail("Ball did not move enough");
                    if (trail_checks < 40*TRAIL_LEN)
                        fail("Insufficient trail history checks");
                    if (cross_pixels == 0) fail("No crosshair pixels seen");
                    if (trail_pixels == 0) fail("No trail pixels seen");
                    if (search_pixels == 0) fail("No search-box pixels seen");
                    if (prediction_pixels == 0) fail("No prediction pixels seen");
                    if (rod_pixels == 0) fail("No rod pixels seen");
                    $display("\n=== DYNAMIC DISPLAY VERIFICATION ===");
                    $display("Pixels captured:       %0d", pixel_count);
                    $display("Tracking updates:      %0d", update_count);
                    $display("Framebuffer reads:     %0d", fb_enabled_reads);
                    $display("Framebuffer idle cycles:%0d", fb_disabled_cycles);
                    $display("Framebuffer addr errors:%0d", fb_addr_errors);
                    $display("Position changes:      %0d", movement_checks);
                    $display("Trail entries checked: %0d", trail_checks);
                    $display("Crosshair pixels:      %0d", cross_pixels);
                    $display("Trail pixels:          %0d", trail_pixels);
                    $display("Search-box pixels:     %0d", search_pixels);
                    $display("Prediction pixels:     %0d", prediction_pixels);
                    $display("Rod pixels:            %0d", rod_pixels);
                    $display("Errors:                %0d", errors);
                    if (errors != 0) $fatal(1, "Dynamic display test FAILED");
                    $display("PASS: Dynamic display test completed");
                    $finish;
                end
            end
            prev_de = dp_de;
        end
    end

    initial begin
        #60000000; // 60 ms timeout
        $fatal(1, "Timeout waiting for dynamic display test");
    end
endmodule
