`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/20/2026 04:28:38 PM
// Design Name: 
// Module Name: tb_tracking_display_cdc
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


`timescale 1ns / 1ps

// Standalone verification of tracking_display_cdc and display_frame_commit.
// Verilog-2001; suitable for Vivado XSIM.
module tb_tracking_display_cdc;
    localparam integer WIDTH = 2+14+14+16+16+1+14+12+1+1+16+10+10+10+10+1;
    localparam integer COMMIT_PERIOD = 1700; // accelerated vertical frames
    localparam integer VSYNC_HIGH_CYCLES = 12;

    reg src_clk = 0, dst_clk = 0;
    always #3.333333333 src_clk = ~src_clk; // 150 MHz
    always #3.367003367 dst_clk = ~dst_clk; // 148.5 MHz
    reg src_rst = 1, dst_rst = 1;
    reg src_trk_valid = 0;
    reg [1:0] src_trk_state = 0;
    reg [13:0] src_trk_x = 0, src_trk_y = 0, src_pred_y = 0;
    reg signed [15:0] src_trk_vx = 0, src_trk_vy = 0;
    reg src_pred_valid = 0, src_evt_bounce = 0, src_evt_hit = 0;
    reg [11:0] src_pred_frames = 0;
    reg [15:0] src_trk_frame = 0;
    reg [9:0] src_win_x0 = 0, src_win_x1 = 0, src_win_y0 = 0, src_win_y1 = 0;
    reg src_win_all = 0;
    wire dst_track_update;
    wire [1:0] dst_trk_state;
    wire [13:0] dst_trk_x, dst_trk_y, dst_pred_y;
    wire signed [15:0] dst_trk_vx, dst_trk_vy;
    wire dst_pred_valid, dst_evt_bounce, dst_evt_hit;
    wire [11:0] dst_pred_frames;
    wire [15:0] dst_trk_frame;
    wire [9:0] dst_win_x0, dst_win_x1, dst_win_y0, dst_win_y1;
    wire dst_win_all;

    wire [WIDTH-1:0] src_bus = {
        src_trk_state, src_trk_x, src_trk_y, src_trk_vx, src_trk_vy,
        src_pred_valid, src_pred_y, src_pred_frames, src_evt_bounce,
        src_evt_hit, src_trk_frame, src_win_x0, src_win_x1,
        src_win_y0, src_win_y1, src_win_all
    };
    wire [WIDTH-1:0] dst_bus = {
        dst_trk_state, dst_trk_x, dst_trk_y, dst_trk_vx, dst_trk_vy,
        dst_pred_valid, dst_pred_y, dst_pred_frames, dst_evt_bounce,
        dst_evt_hit, dst_trk_frame, dst_win_x0, dst_win_x1,
        dst_win_y0, dst_win_y1, dst_win_all
    };

    // Simulated VTC VSYNC. Rising edge is inside blanking, not active video.
    reg vtc_vsync = 0;
    integer dst_cycle = 0;
    always @(posedge dst_clk) begin
        if (dst_rst) begin
            dst_cycle <= 0;
            vtc_vsync <= 0;
        end else begin
            if (dst_cycle == COMMIT_PERIOD-1) dst_cycle <= 0;
            else dst_cycle <= dst_cycle + 1;
            vtc_vsync <= (dst_cycle < VSYNC_HIGH_CYCLES);
        end
    end
    wire dst_frame_commit;
    display_frame_commit commit_inst (
        .clk(dst_clk), .rst(dst_rst), .vtc_vsync(vtc_vsync),
        .frame_commit(dst_frame_commit)
    );

    tracking_display_cdc dut (
        .src_clk(src_clk), .src_rst(src_rst), .src_trk_valid(src_trk_valid),
        .src_trk_state(src_trk_state), .src_trk_x(src_trk_x),
        .src_trk_y(src_trk_y), .src_trk_vx(src_trk_vx),
        .src_trk_vy(src_trk_vy), .src_pred_valid(src_pred_valid),
        .src_pred_y(src_pred_y), .src_pred_frames(src_pred_frames),
        .src_evt_bounce(src_evt_bounce), .src_evt_hit(src_evt_hit),
        .src_trk_frame(src_trk_frame), .src_win_x0(src_win_x0),
        .src_win_x1(src_win_x1), .src_win_y0(src_win_y0),
        .src_win_y1(src_win_y1), .src_win_all(src_win_all),
        .dst_clk(dst_clk), .dst_rst(dst_rst),
        .dst_frame_commit(dst_frame_commit),
        .dst_track_update(dst_track_update),
        .dst_trk_state(dst_trk_state), .dst_trk_x(dst_trk_x),
        .dst_trk_y(dst_trk_y), .dst_trk_vx(dst_trk_vx),
        .dst_trk_vy(dst_trk_vy), .dst_pred_valid(dst_pred_valid),
        .dst_pred_y(dst_pred_y), .dst_pred_frames(dst_pred_frames),
        .dst_evt_bounce(dst_evt_bounce), .dst_evt_hit(dst_evt_hit),
        .dst_trk_frame(dst_trk_frame), .dst_win_x0(dst_win_x0),
        .dst_win_x1(dst_win_x1), .dst_win_y0(dst_win_y0),
        .dst_win_y1(dst_win_y1), .dst_win_all(dst_win_all)
    );

    // Source stimulus: each field depends on the same sequence number,
    // allowing us to detect torn / inconsistent snapshots.
    integer seq = 0;
    integer src_sent = 0;
    integer src_spacing = 0;
    reg stimulus_enabled = 1;
    task set_source_sample;
        input integer n;
        begin
            src_trk_frame = n;
            src_trk_state = n % 3;
            src_trk_x = (n*17 + 13) % 10240;
            src_trk_y = (n*11 + 7) % 6400;
            src_trk_vx = n*3 - 2000;
            src_trk_vy = 1000 - n*2;
            src_pred_valid = n[0];
            src_pred_y = (n*19 + 31) % 6400;
            src_pred_frames = n % 4096;
            src_evt_bounce = n[1];
            src_evt_hit = n[2];
            src_win_x0 = (n*7) % 500;
            src_win_x1 = src_win_x0 + 30;
            src_win_y0 = (n*5) % 300;
            src_win_y1 = src_win_y0 + 30;
            src_win_all = n[3];
        end
    endtask

    // Drive at falling source edges, ensuring stable inputs at rising edges.
    // Alternate rapid and sparse updates to exercise mailbox coalescing.
    always @(negedge src_clk) begin
        if (src_rst) begin
            src_trk_valid = 0;
            seq = 0;
            src_spacing = 0;
            src_sent = 0;
            set_source_sample(0);
        end else if (stimulus_enabled) begin
            if (src_spacing == 0) begin
                seq = seq + 1;
                set_source_sample(seq);
                src_trk_valid = 1;
                src_sent = src_sent + 1;
                if ((seq % 17) == 0) src_spacing = 220;
                else if ((seq % 5) == 0) src_spacing = 8;
                else src_spacing = 1;
            end else begin
                src_trk_valid = 0;
                src_spacing = src_spacing - 1;
            end
        end else begin
            src_trk_valid = 0;
        end
    end

    // Independent expected-payload model, built from the sequence number.
    function [WIDTH-1:0] expected_sample;
        input integer n;
        reg [9:0] wx0, wy0;
        reg [1:0] state_val;
        reg [13:0] bx, by, py;
        reg [15:0] vx, vy, fid;
        reg [11:0] pf;
        begin
            wx0 = (n*7) % 500;
            wy0 = (n*5) % 300;
            state_val = n % 3;
            bx = (n*17+13)%10240;
            by = (n*11+7)%6400;
            vx = n*3-2000;
            vy = 1000-n*2;
            py = (n*19+31)%6400;
            pf = n%4096;
            fid = n;
            expected_sample = {state_val,bx,by,vx,vy,n[0],py,pf,n[1],n[2],fid,wx0,(wx0+10'd30),wy0,(wy0+10'd30),n[3]};
        end
    endfunction

    integer errors = 0;
    integer commits = 0, updates = 0, captured = 0, held_checks = 0;
    integer simultaneous = 0;
    integer last_frame = -1;
    reg [WIDTH-1:0] model_pending = 0;
    reg model_pending_valid = 0;
    reg [WIDTH-1:0] model_active = 0;
    reg model_update = 0;
    reg [WIDTH-1:0] previous_output = 0;
    reg previous_update = 0;
    reg [WIDTH-1:0] new_arrival;
    reg arrival;
    reg commit;
    integer sample_id;
    integer log_errors = 0;

    task fail;
        input [8*110-1:0] message;
        begin
            errors = errors + 1;
            if (log_errors < 20) $display("ERROR t=%0t: %0s", $time, message);
            log_errors = log_errors + 1;
        end
    endtask

    // At each destination rising edge, predict the state after NBAs.
    // A coincident arrival and commit must commit the *old* pending sample.
    always @(posedge dst_clk) begin
        if (dst_rst) begin
            model_pending = 0;
            model_pending_valid = 0;
            model_active = 0;
            model_update = 0;
            previous_output = 0;
            previous_update = 0;
            commits = 0;
            updates = 0;
            captured = 0;
            held_checks = 0;
            simultaneous = 0;
            last_frame = -1;
        end else begin
            arrival = (dut.req_sync != dut.req_seen);
            commit = dst_frame_commit;
            new_arrival = dut.held_src;
            model_update = 0;
            if (commit) commits = commits + 1;
            if (arrival) begin
                captured = captured + 1;
                // Validate coherence using the frame ID in the captured bus.
                // Extract by shifting the exact packed-field widths to the right.
                sample_id = (new_arrival >> (10+10+10+10+1)) & 16'hffff;
                if (new_arrival !== expected_sample(sample_id))
                    fail("Captured source payload is not coherent");
            end
            if (commit && model_pending_valid) begin
                model_active = model_pending;
                model_update = 1;
                updates = updates + 1;
            end
            if (arrival) begin
                model_pending = new_arrival;
                model_pending_valid = 1;
            end else if (commit && model_update) begin
                model_pending_valid = 0;
            end
            if (arrival && commit) simultaneous = simultaneous + 1;

            // Sample after NBA updates, while still before the next rising edge.
            #0.001;
            if (dst_bus !== model_active)
                fail("Active destination snapshot differs from reference model");
            if (dst_track_update !== model_update)
                fail("dst_track_update pulse mismatch");
            if (!commit && dst_bus !== previous_output)
                fail("Active output changed outside frame commit");
            if (dst_track_update && dst_trk_frame == last_frame)
                fail("Repeated active frame ID");
            if (dst_track_update) last_frame = dst_trk_frame;
            if (!commit) held_checks = held_checks + 1;
            previous_output = dst_bus;
            previous_update = dst_track_update;
        end
    end

    // Check that the frame-commit generator creates exactly one pulse
    // per VSYNC rising edge, never a multi-cycle pulse.
    reg vsync_prev = 0;
    reg commit_prev = 0;
    integer commit_edge_checks = 0;
    always @(posedge dst_clk) begin
        if (dst_rst) begin
            vsync_prev <= 0;
            commit_prev <= 0;
        end else begin
            if (dst_frame_commit !== (vtc_vsync && !vsync_prev))
                fail("Frame commit does not match VSYNC rising edge");
            if (dst_frame_commit && commit_prev)
                fail("Frame commit pulse longer than one cycle");
            if (dst_frame_commit) commit_edge_checks = commit_edge_checks + 1;
            vsync_prev <= vtc_vsync;
            commit_prev <= dst_frame_commit;
        end
    end

    initial begin
        repeat (12) @(negedge src_clk);
        src_rst = 0;
        repeat (12) @(negedge dst_clk);
        dst_rst = 0;
        // Run many accelerated display frames with mixed source rates.
        repeat (COMMIT_PERIOD*45) @(negedge dst_clk);
        stimulus_enabled = 0;
        repeat (COMMIT_PERIOD*3) @(negedge dst_clk);
        $display("\n=== TRACKING CDC + FRAME COMMIT VERIFICATION ===");
        $display("Source samples:          %0d", src_sent);
        $display("Mailbox captures:        %0d", captured);
        $display("Frame commits:           %0d", commits);
        $display("Committed updates:       %0d", updates);
        $display("Output stability checks: %0d", held_checks);
        $display("Coincident arrival/commit: %0d", simultaneous);
        $display("Errors:                  %0d", errors);
        if (src_sent < 100 || captured < 20 || commits < 40 || updates < 20)
            $fatal(1, "Insufficient test coverage");
        if (errors) $fatal(1, "CDC verification FAILED");
        $display("PASS: CDC and frame-commit verification completed");
        $finish;
    end
    initial begin
        #1000000;
        $fatal(1, "CDC test timeout");
    end
endmodule
