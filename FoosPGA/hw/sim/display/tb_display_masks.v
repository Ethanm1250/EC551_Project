// =============================================================================
// tb_display_masks.v  --  check the display draws the rod masks
//
//   One camera frame (a grey gradient) goes into the framebuffer, then the
//   display pipeline draws a 1080p frame with fixed tracking values and three
//   masks: 110..130 (on, leaning -32 px per 256 rows), 270..290 (on, straight),
//   430..450 (OFF).
//   Checks: dashed cyan at the edges of the ON masks only, the camera picture
//   inside the masks, and the crosshair / rod line still drawn.
//   Writes the frame to display_masks.ppm.
//
//   (from hw/sim/display)
//   iverilog -g2012 -o tb_dm tb_display_masks.v ../../rtl/display/display_v2.v \
//            ../../rtl/display/display_overlay.v ../../rtl/display/hud_path.v \
//            ../../rtl/display/hud_text.v ../../rtl/display/hud_font.v \
//            ../../rtl/display/display.v ../../rtl/display/display_framebuffer.v && vvp tb_dm
// =============================================================================
`timescale 1ns / 1ps

module tb_display_masks;

    reg pclk = 0, dclk = 0;
    always #2.5 pclk = ~pclk;        // 200 MHz camera side
    always #3.367 dclk = ~dclk;      // 148.5 MHz display side
    reg drst = 1;

    // ---- one camera frame into the framebuffer ----
    reg        pix_valid = 0;
    reg  [7:0] pix_data  = 0;
    reg [10:0] pix_x = 0, pix_y = 0;
    integer x, y;
    initial begin
        repeat (5) @(negedge pclk);
        for (y = 0; y < 400; y = y + 1)
            for (x = 0; x < 640; x = x + 1) begin
                @(negedge pclk);
                pix_valid = 1;  pix_x = x;  pix_y = y;  pix_data = 40 + x / 8;
            end
        @(negedge pclk);
        pix_valid = 0;
    end

    wire [17:0] fb_addr;
    wire        fb_en;
    wire  [7:0] fb_data;
    display_framebuffer fb (
        .wr_clk(pclk), .pix_valid(pix_valid), .pix_data(pix_data), .pix_x(pix_x), .pix_y(pix_y),
        .clk(dclk), .rd_en(fb_en), .rd_addr(fb_addr), .rd_data(fb_data)
    );

    // ---- 1080p timing ----
    reg [11:0] hc = 0, vc = 0;
    always @(posedge dclk) begin
        if (drst) begin hc <= 0; vc <= 0; end
        else if (hc == 2199) begin hc <= 0; vc <= (vc == 1124) ? 0 : vc + 1; end
        else hc <= hc + 1;
    end
    wire vtc_de    = (hc < 1920) && (vc < 1080);
    wire vtc_hsync = (hc >= 2008) && (hc < 2052);
    wire vtc_vsync = (vc >= 1084) && (vc < 1089);

    // ---- masks: {on, 5'd0, x1, 6'd0, x0} ----
    function [31:0] mask_word(input on, input integer x0, input integer x1);
        mask_word = {on, 5'd0, x1[9:0], 6'd0, x0[9:0]};
    endfunction
    wire [255:0] masks = {32'd0, 32'd0, 32'd0, 32'd0, 32'd0,
                          mask_word(0, 430, 450), mask_word(1, 270, 290), mask_word(1, 110, 130)};

    wire [35:0] dp_pixel;
    wire        dp_de, dp_hsync, dp_vsync;
    display_pipeline disp (
        .clk(dclk), .rst(drst),
        .fb_rd_addr(fb_addr), .fb_rd_en(fb_en), .fb_rd_data(fb_data),
        .track_update(1'b0), .trk_state(2'd1), .trk_x(14'd200 * 16), .trk_y(14'd150 * 16),
        .pred_valid(1'b1), .pred_y(14'd250 * 16),
        .win_x0(10'd176), .win_x1(10'd224), .win_y0(10'd126), .win_y1(10'd174), .win_all(1'b0),
        .rod_x(10'd600), .overlay_en(5'b11111),
        .mask_lines(masks), .mask_slopes({48'd0, 8'd0, 8'hE0}), .show_masks(1'b1),   // mask 0 leans -32 px / 256 rows
        .trk_vx(16'sd0), .trk_vy(16'sd0), .wall_lines(32'd0), .disp_ctrl(32'd0),       // v6 extras off
        .hud_wclk(pclk), .hud_we(1'b0), .hud_waddr(12'd0), .hud_wdata(16'd0),
        .vtc_active_video(vtc_de), .vtc_hsync(vtc_hsync), .vtc_vsync(vtc_vsync),
        .dp_pixel(dp_pixel), .dp_de(dp_de), .dp_hsync(dp_hsync), .dp_vsync(dp_vsync)
    );

    // ---- capture display frame 2 ----
    function [23:0] rgb(input [35:0] p);
        rgb = {p[35:28], p[23:16], p[11:4]};
    endfunction

    // display pixel of image (ix, iy): (320 + 2 ix, 140 + 2 iy)
    reg [23:0] img [0:399][0:639];      // display output sampled at each image pixel
    integer disp_frame = 0, col = 0, row = 0, file = 0, errors = 0;
    reg dp_vsync_d = 0, dp_de_d = 0;
    reg [23:0] px;

    always @(posedge dclk) begin
        dp_vsync_d <= dp_vsync;
        dp_de_d    <= dp_de;
        if (dp_vsync && !dp_vsync_d) begin
            disp_frame = disp_frame + 1;
            row = 0; col = 0;
            if (disp_frame == 2) begin
                file = $fopen("display_masks.ppm", "w");
                $fwrite(file, "P3\n1920 1080\n255\n");
            end
            if (disp_frame == 3) begin
                $fclose(file);
                check;
                $finish;
            end
        end
        if (dp_de) begin
            px = rgb(dp_pixel);
            if (disp_frame == 2) begin
                $fwrite(file, "%0d %0d %0d\n", px[23:16], px[15:8], px[7:0]);
                if (col >= 320 && col < 1600 && row >= 140 && row < 940 && col[0] == 0 && row[0] == 0)
                    img[(row - 140) / 2][(col - 320) / 2] = px;
            end
            col = col + 1;
        end
        else if (dp_de_d) begin
            col = 0;
            row = row + 1;
        end
    end

    task check_px(input [8*40-1:0] what, input integer ix, input integer iy, input [23:0] want);
        begin
            $display("  %0s (%0d,%0d): got %06h want %06h%0s", what, ix, iy, img[iy][ix], want,
                     img[iy][ix] === want ? "" : "   <-- ERROR");
            if (img[iy][ix] !== want) errors = errors + 1;
        end
    endtask

    function [23:0] grey(input integer ix);
        grey = {3{8'(40 + ix / 8)}};
    endfunction

    task check;
        begin
            $display("\nChecks (display_masks.ppm):");
            check_px("mask 0 left edge, row 0    ", 110,  0, 24'h00FFFF);
            check_px("mask 0 right edge, row 0   ", 130,  0, 24'h00FFFF);
            check_px("mask 0 dash gap (row 4..7) ", 109,  5, grey(109));
            check_px("mask 0 right edge, row 128 ", 114, 128, 24'h00FFFF);   // 130 - 16
            check_px("inside mask 0 (camera)     ", 120,  1, grey(120));
            check_px("mask 0 leans: row 256 at 78", 78, 256, 24'h00FFFF);   // 110 - 32
            check_px("mask 0 leans: not at 110   ", 110, 256, grey(110));
            check_px("mask 1 left edge           ", 270, 66, 24'h00FFFF);
            check_px("mask 2 is OFF: no line     ", 430,  1, grey(430));
            check_px("crosshair (green)          ", 200, 150, 24'h00FF00);
            check_px("rod line (blue)            ", 600,  9, 24'h0080FF);
            if (errors == 0) $display("\nPASS");
            else             $display("\n%0d ERROR(S)", errors);
        end
    endtask

    initial begin
        repeat (20) @(negedge dclk);
        drst = 0;
        #60_000_000;
        $display("timeout");
        $finish;
    end
endmodule
