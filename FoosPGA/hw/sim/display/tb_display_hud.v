// =============================================================================
// tb_display_hud.v  --  check the v6 display extras: predicted path, target
//                       box at the crossing, and the text overlay
//
//   The real table (photo 3, LED on: table_p3.hex) goes into the framebuffer.
//   The ball in that photo is at (390, 263). The tracker says it moves
//   (+9, +8) px/frame toward the right goalie rod (x = 555), so the path must
//   bounce off the bottom wall (y = 312) at x = 445 and cross the rod at
//   y = 214.4. Some text is written into the left panel and one boxed line on
//   top of the picture.
//   Checks the path at a few columns, the target box, and the text pixels.
//   Writes the frame to display_hud.ppm.
//
//   (from hw/sim/display, where table_p3.hex is)
//   iverilog -g2005 -o tb_dh tb_display_hud.v ../../rtl/display/display_v2.v \
//            ../../rtl/display/display_overlay.v ../../rtl/display/hud_path.v \
//            ../../rtl/display/hud_text.v ../../rtl/display/hud_font.v \
//            ../../rtl/display/display.v ../../rtl/display/display_framebuffer.v
//   vvp tb_dh                                     (a few minutes)
// =============================================================================
`timescale 1ns / 1ps

module tb_display_hud;

    reg pclk = 0, dclk = 0;
    always #2.5 pclk = ~pclk;        // 200 MHz camera / vision side
    always #3.367 dclk = ~dclk;      // 148.5 MHz display side
    reg drst = 1;

    // ---- the table photo into the framebuffer ----
    reg [7:0] photo [0:255999];
    initial $readmemh("table_p3.hex", photo);

    reg        pix_valid = 0;
    reg  [7:0] pix_data  = 0;
    reg [10:0] pix_x = 0, pix_y = 0;
    integer x, y;
    initial begin
        repeat (5) @(negedge pclk);
        for (y = 0; y < 400; y = y + 1)
            for (x = 0; x < 640; x = x + 1) begin
                @(negedge pclk);
                pix_valid = 1;  pix_x = x;  pix_y = y;  pix_data = photo[y * 640 + x];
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

    // ---- the real table's masks (table_from_photos.json) ----
    function [31:0] mask_word(input on, input integer x0, input integer x1);
        mask_word = {on, 5'd0, x1[9:0], 6'd0, x0[9:0]};
    endfunction
    wire [255:0] masks = {mask_word(1, 544, 566), mask_word(1, 488, 510), mask_word(1, 423, 445),
                          mask_word(1, 363, 385), mask_word(1, 305, 327), mask_word(1, 245, 267),
                          mask_word(1, 180, 202), mask_word(1, 118, 140)};
    wire [63:0] slopes = {8'sd0, -8'sd7, -8'sd10, -8'sd13, -8'sd14, -8'sd11, -8'sd10, -8'sd9};

    // ---- tracker result: one update during the first vertical blanking ----
    reg track_update = 0;
    always @(posedge dclk) track_update <= (vc == 1085 && hc == 100);   // every frame, in blanking

    // ---- text writes (vision clock domain) ----
    reg        hud_we = 0;
    reg [11:0] hud_waddr = 0;
    reg [15:0] hud_wdata = 0;
    task put(input integer row, input integer col, input [8*32-1:0] text, input [3:0] colour,
             input box);
        integer k;
        reg [7:0] ch;
        begin
            for (k = 31; k >= 0; k = k - 1) begin
                ch = text[8*k +: 8];
                if (ch != 0) begin
                    @(negedge pclk);
                    hud_we = 1; hud_waddr = row * 120 + col; hud_wdata = {3'd0, box, colour, ch};
                    col = col + 1;
                end
            end
            @(negedge pclk);
            hud_we = 0;
        end
    endtask
    initial begin
        repeat (10) @(negedge pclk);
        put(1, 1, "FoosPGA  live",       4'd0, 0);
        put(3, 1, "speed   12.3 mph",    4'd5, 0);
        put(4, 1, "max     31.0 mph",    4'd8, 0);
        put(5, 1, "shots      7",        4'd3, 0);
        put(2, 2, {8'd127},              4'd3, 0);     // a solid block: exact pixel check
        put(6, 40, "boxed text on the picture", 4'd6, 1);
    end

    wire [35:0] dp_pixel;
    wire        dp_de, dp_hsync, dp_vsync;
    display_pipeline disp (
        .clk(dclk), .rst(drst),
        .fb_rd_addr(fb_addr), .fb_rd_en(fb_en), .fb_rd_data(fb_data),
        .track_update(track_update), .trk_state(2'd1), .trk_x(14'd390 * 16), .trk_y(14'd263 * 16),
        .pred_valid(1'b1), .pred_y(14'd3430),                  // 214.4 x 16
        .win_x0(10'd370), .win_x1(10'd410), .win_y0(10'd243), .win_y1(10'd283), .win_all(1'b0),
        .rod_x(10'd555), .overlay_en(5'b11111),
        .mask_lines(masks), .mask_slopes(slopes), .show_masks(1'b1),
        .trk_vx(16'sd2304), .trk_vy(16'sd2048),                // (+9, +8) px/frame x 256
        .wall_lines({6'd0, 10'd312, 6'd0, 10'd70}), .disp_ctrl(32'd7),
        .hud_wclk(pclk), .hud_we(hud_we), .hud_waddr(hud_waddr), .hud_wdata(hud_wdata),
        .vtc_active_video(vtc_de), .vtc_hsync(vtc_hsync), .vtc_vsync(vtc_vsync),
        .dp_pixel(dp_pixel), .dp_de(dp_de), .dp_hsync(dp_hsync), .dp_vsync(dp_vsync)
    );

    // ---- capture display frame 2 ----
    function [23:0] rgb(input [35:0] p);
        rgb = {p[35:28], p[23:16], p[11:4]};
    endfunction

    reg [23:0] scr [0:1079][0:1919];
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
                file = $fopen("display_hud.ppm", "w");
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
                scr[row][col] = px;
            end
            col = col + 1;
        end
        else if (dp_de_d) begin
            col = 0;
            row = row + 1;
        end
    end

    // image pixel (ix, iy) is screen pixel (320 + 2 ix, 140 + 2 iy)
    function [23:0] at_img(input integer ix, input integer iy);
        at_img = scr[140 + 2 * iy][320 + 2 * ix];
    endfunction

    // the path colour (FF 30 FF) mixed 50/50 with the picture: red and blue
    // well above green
    function is_path(input [23:0] p);
        is_path = (p[23:16] >= 8'h80) && (p[7:0] >= 8'h80) && ({1'b0, p[15:8]} + 9'h040 <= {1'b0, p[23:16]});
    endfunction

    task check_bool(input [8*44-1:0] what, input ok);
        begin
            $display("  %0s %0s", ok ? "PASS" : "FAIL", what);
            if (!ok) errors = errors + 1;
        end
    endtask

    // is there a path pixel in image column ix, rows y0..y1?
    function path_in_col(input integer ix, input integer y0, input integer y1);
        integer yy;
        begin
            path_in_col = 0;
            for (yy = y0; yy <= y1; yy = yy + 1)
                if (is_path(at_img(ix, yy))) path_in_col = 1;
        end
    endfunction

    task check;
        begin
            $display("\nChecks (display_hud.ppm):");
            // y = 263 + 8/9 (x - 390), mirrored at 312
            check_bool("path at x=420 near y=290 (before bounce)", path_in_col(420, 288, 291));
            check_bool("no path at x=420 far from it            ", !path_in_col(420, 200, 280));
            check_bool("path touches the wall at x=445, y=311   ", path_in_col(445, 309, 312));
            check_bool("path at x=500 near y=263 (after bounce) ", path_in_col(500, 261, 265));
            check_bool("path at x=550 near y=219                ", path_in_col(550, 216, 221));
            check_bool("no path past the rod (x=570)            ", !path_in_col(570, 70, 312));
            check_bool("no path behind the ball (x=380)         ", !path_in_col(380, 70, 312));
            check_bool("target box: top edge at (555, 206)      ", at_img(552, 206) == 24'hFF00FF);
            check_bool("target box: left edge at (547, 214)     ", at_img(547, 212) == 24'hFF00FF);
            check_bool("crosshair still on the ball (green)     ", at_img(390, 263) == 24'h00FF00);
            check_bool("text block (row 2, col 2) is green      ", scr[2 * 32 + 10][2 * 16 + 5] == 24'h40FF40);
            check_bool("text: next cell is blank (black panel)  ", scr[2 * 32 + 10][3 * 16 + 5] == 24'h000000);
            check_bool("boxed text: dark box between letters    ", scr[6 * 32 + 1][47 * 16 + 1] == 24'h101010);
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
