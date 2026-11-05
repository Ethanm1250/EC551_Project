`timescale 1ns / 1ps
`default_nettype none
// -----------------------------------------------------------------------------
// tb_capture: self-checking testbench for the capture blocks.
//
//   Test A  ball source -> axis_to_pixel + monitor
//           checks the stream shape, dumps frames as PGM images, and checks a
//           simple centroid against the source's true ball position
//   Test B  ramp source -> axis_to_pixel
//           checks every pixel's value against its (x, y) coordinates
//   Test C  ramp source with random tready backpressure -> monitor
//           checks that line/frame counts survive stalls
//
// Prints PASS/FAIL at the end.
// -----------------------------------------------------------------------------
module tb_capture;
    localparam H = 640, V = 400, HB = 64, VB = 10;
    localparam NFRAMES = 4;

    reg clk = 0, rst = 1;
    always #2.5 clk = ~clk;   // 200 MHz; only cycle counts matter here

    integer errors = 0;

    // ======================= Test A: moving ball ============================
    wire [15:0] a_tdata; wire a_tvalid, a_tready, a_tlast, a_tuser;
    wire signed [12:0] a_bx, a_by;

    axis_video_src #(.H_ACTIVE(H), .V_ACTIVE(V), .H_BLANK(HB), .V_BLANK(VB)) src_a (
        .clk(clk), .rst(rst), .mode(1'b1),
        .m_axis_tdata(a_tdata), .m_axis_tvalid(a_tvalid), .m_axis_tready(a_tready),
        .m_axis_tlast(a_tlast), .m_axis_tuser(a_tuser), .ball_x(a_bx), .ball_y(a_by));

    wire a_pv, a_sof, a_eol, a_eof, a_locked; wire [7:0] a_pd; wire [10:0] a_px, a_py;
    axis_to_pixel #(.V_ACTIVE(V)) adapt_a (
        .clk(clk), .rst(rst),
        .s_axis_tdata(a_tdata), .s_axis_tvalid(a_tvalid), .s_axis_tready(a_tready),
        .s_axis_tlast(a_tlast), .s_axis_tuser(a_tuser),
        .pix_valid(a_pv), .pix_data(a_pd), .pix_x(a_px), .pix_y(a_py),
        .pix_sof(a_sof), .pix_eol(a_eol), .pix_eof(a_eof), .locked(a_locked));

    wire [15:0] a_len, a_lines; wire [31:0] a_period, a_fcnt; wire a_sv, a_elen, a_esof;
    axis_stream_monitor mon_a (
        .clk(clk), .rst(rst), .tvalid(a_tvalid), .tready(a_tready),
        .tlast(a_tlast), .tuser(a_tuser), .clear_err(1'b0),
        .line_len(a_len), .lines_per_frame(a_lines), .frame_period(a_period),
        .frame_count(a_fcnt), .stats_valid(a_sv),
        .err_line_len(a_elen), .err_sof_midline(a_esof));

    // centroid of bright pixels per frame (a 10-line preview of the tracker)
    integer a_frame = 0, sx = 0, sy = 0, n = 0, fd = 0;
    integer cxi, cyi;
    reg [8*32-1:0] fname;
    always @(posedge clk) if (a_pv) begin
        if (a_sof) begin
            sx = 0; sy = 0; n = 0;
            $sformat(fname, "frame%0d.pgm", a_frame);
            fd = $fopen(fname, "w");
            $fwrite(fd, "P2\n%0d %0d\n255\n", H, V);
        end
        if (a_pd > 8'd128) begin sx = sx + a_px; sy = sy + a_py; n = n + 1; end
        $fwrite(fd, "%0d%s", a_pd, a_eol ? "\n" : " ");
        if (a_eof) begin
            $fclose(fd);
            cxi = (n > 0) ? sx / n : -1;
            cyi = (n > 0) ? sy / n : -1;
            $display("[A] frame %0d: %0d ball px, centroid (%0d,%0d), truth (%0d,%0d)",
                     a_frame, n, cxi, cyi, a_bx, a_by);
            if (n == 0 || cxi - a_bx > 1 || a_bx - cxi > 1 || cyi - a_by > 1 || a_by - cyi > 1) begin
                $display("[A] FAIL: centroid off"); errors = errors + 1;
            end
            if (a_py != V - 1 || a_px != H - 1) begin
                $display("[A] FAIL: EOF at (%0d,%0d)", a_px, a_py); errors = errors + 1;
            end
            a_frame = a_frame + 1;
        end
    end

    // ======================= Test B: ramp pixel check =======================
    wire [15:0] b_tdata; wire b_tvalid, b_tready, b_tlast, b_tuser;
    axis_video_src #(.H_ACTIVE(H), .V_ACTIVE(V), .H_BLANK(HB), .V_BLANK(VB)) src_b (
        .clk(clk), .rst(rst), .mode(1'b0),
        .m_axis_tdata(b_tdata), .m_axis_tvalid(b_tvalid), .m_axis_tready(b_tready),
        .m_axis_tlast(b_tlast), .m_axis_tuser(b_tuser), .ball_x(), .ball_y());

    wire b_pv, b_sof, b_eol, b_eof, b_locked; wire [7:0] b_pd; wire [10:0] b_px, b_py;
    axis_to_pixel #(.V_ACTIVE(V)) adapt_b (
        .clk(clk), .rst(rst),
        .s_axis_tdata(b_tdata), .s_axis_tvalid(b_tvalid), .s_axis_tready(b_tready),
        .s_axis_tlast(b_tlast), .s_axis_tuser(b_tuser),
        .pix_valid(b_pv), .pix_data(b_pd), .pix_x(b_px), .pix_y(b_py),
        .pix_sof(b_sof), .pix_eol(b_eol), .pix_eof(b_eof), .locked(b_locked));

    integer b_bad = 0, b_pixels = 0;
    reg [9:0] expect10;
    always @(posedge clk) if (b_pv) begin
        expect10 = b_px[9:0] + b_py[9:0];
        b_pixels = b_pixels + 1;
        if (b_pd !== expect10[9:2]) begin
            if (b_bad < 5) $display("[B] FAIL: (%0d,%0d) got %0d want %0d", b_px, b_py, b_pd, expect10[9:2]);
            b_bad = b_bad + 1;
        end
        if (b_sof !== (b_px == 0 && b_py == 0)) begin
            $display("[B] FAIL: SOF flag wrong at (%0d,%0d)", b_px, b_py); b_bad = b_bad + 1;
        end
    end

    // ================ Test C: monitor under backpressure ====================
    wire [15:0] c_tdata; wire c_tvalid, c_tlast, c_tuser;
    reg c_tready = 0;
    axis_video_src #(.H_ACTIVE(H), .V_ACTIVE(V), .H_BLANK(HB), .V_BLANK(VB)) src_c (
        .clk(clk), .rst(rst), .mode(1'b0),
        .m_axis_tdata(c_tdata), .m_axis_tvalid(c_tvalid), .m_axis_tready(c_tready),
        .m_axis_tlast(c_tlast), .m_axis_tuser(c_tuser), .ball_x(), .ball_y());
    always @(posedge clk) c_tready <= ($random % 4) != 0;   // ~75% ready

    wire [15:0] c_len, c_lines; wire [31:0] c_period, c_fcnt; wire c_sv, c_elen, c_esof;
    axis_stream_monitor mon_c (
        .clk(clk), .rst(rst), .tvalid(c_tvalid), .tready(c_tready),
        .tlast(c_tlast), .tuser(c_tuser), .clear_err(1'b0),
        .line_len(c_len), .lines_per_frame(c_lines), .frame_period(c_period),
        .frame_count(c_fcnt), .stats_valid(c_sv),
        .err_line_len(c_elen), .err_sof_midline(c_esof));

    // ============================== run =====================================
    initial begin
        repeat (10) @(posedge clk);
        rst = 0;
        wait (a_frame == NFRAMES);
        repeat (20) @(posedge clk);

        $display("[A] monitor: line_len=%0d lines=%0d period=%0d cycles frames=%0d valid=%0d errs=%0d/%0d",
                 a_len, a_lines, a_period, a_fcnt, a_sv, a_elen, a_esof);
        if (a_len != H || a_lines != V || a_period != (H + HB) * (V + VB) || !a_sv || a_elen || a_esof) begin
            $display("[A] FAIL: monitor stats"); errors = errors + 1;
        end

        $display("[B] checked %0d pixels, %0d mismatches", b_pixels, b_bad);
        if (b_bad != 0 || b_pixels < NFRAMES * H * V) errors = errors + 1;

        $display("[C] monitor (backpressure): line_len=%0d lines=%0d period=%0d frames=%0d errs=%0d/%0d",
                 c_len, c_lines, c_period, c_fcnt, c_elen, c_esof);
        if (c_fcnt >= 2) begin
            if (c_len != H || c_lines != V || c_elen || c_esof || c_period <= (H + HB) * (V + VB)) begin
                $display("[C] FAIL: monitor stats under backpressure"); errors = errors + 1;
            end
        end else begin
            $display("[C] FAIL: not enough frames"); errors = errors + 1;
        end

        if (errors == 0) $display("\n*** PASS ***");
        else             $display("\n*** FAIL: %0d error(s) ***", errors);
        $finish;
    end

    initial begin
        #(64'd50_000_000);   // 50 ms timeout
        $display("*** FAIL: timeout ***");
        $finish;
    end
endmodule
`default_nettype wire
