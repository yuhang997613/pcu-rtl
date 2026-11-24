`timescale 1ns/1ps
// tb_tunnel.v — cru_tunnel + barrier_ctrl 联合测试平台
module tb_tunnel;
    reg clk, rst_n;
    reg op_valid;
    reg [1:0] op_code;
    reg [15:0] q_in_re, q_in_im;
    reg [7:0] spatial_entropy, temporal_entropy, modal_entropy;
    reg barrier_update;
    wire [15:0] q_out_re, q_out_im;
    wire done;
    wire [7:0] barrier_height, barrier_width, tunnel_current;
    wire [2:0] precision;
    wire [7:0] tunnel_debug, barrier_debug;
    wire barrier_ready;
    wire [1:0] power_level;

    cru_tunnel u_t (
        .clk(clk), .rst_n(rst_n),
        .op_valid(op_valid), .op_code(op_code),
        .q_in_re(q_in_re), .q_in_im(q_in_im),
        .q_out_re(q_out_re), .q_out_im(q_out_im),
        .done(done),
        .barrier_h(barrier_height), .barrier_w(barrier_width),
        .tunnel_current(tunnel_current),
        .precision(precision),
        .debug(tunnel_debug)
    );

    barrier_ctrl u_b (
        .clk(clk), .rst_n(rst_n),
        .spatial_entropy(spatial_entropy),
        .temporal_entropy(temporal_entropy),
        .modal_entropy(modal_entropy),
        .update(barrier_update),
        .barrier_height(barrier_height),
        .barrier_width(barrier_width),
        .quant_bits(precision),
        .power_level(power_level),
        .ready(barrier_ready),
        .debug(barrier_debug)
    );

    always #5 clk = ~clk;

    reg [7:0] test_phase;
    reg [15:0] test_cnt;

    initial begin
        clk = 0; rst_n = 0;
        op_valid = 0; op_code = 0;
        q_in_re = 0; q_in_im = 0;
        spatial_entropy = 0; temporal_entropy = 0; modal_entropy = 0;
        barrier_update = 0;
        test_phase = 0; test_cnt = 0;

        #20 rst_n = 1;
        #10;

        // ── Test 1: 势垒自适应 ──
        $display("[TB] ── Test 1: 势垒自适应控制 ──");
        test_phase = 1;
        // H=0.8 → BIT64
        spatial_entropy = 8'd200; temporal_entropy = 8'd210; modal_entropy = 8'd205;
        barrier_update = 1; #10; barrier_update = 0;
        #100;
        $display("  H=0.80: h=%d w=%d precision=%d power=%d",
                 barrier_height, barrier_width, precision, power_level);

        // H=0.3 → BIT16
        spatial_entropy = 8'd80; temporal_entropy = 8'd70; modal_entropy = 8'd75;
        barrier_update = 1; #10; barrier_update = 0;
        #100;
        $display("  H=0.30: h=%d w=%d precision=%d power=%d",
                 barrier_height, barrier_width, precision, power_level);

        // ── Test 2: TTC 量子→经典 ──
        $display("\n[TB] ── Test 2: TTC 量子态→隧穿电流 ──");
        test_phase = 2;
        q_in_re = 16'd100; q_in_im = 16'd200;
        op_code = 2'd0; op_valid = 1;
        wait (tunnel_debug == 4); #10; op_valid = 0;
        wait (done);
        $display("  TTC: |psi⟩=(%d,%d) → I_tunnel=%d T=%d q_out=(%d,%d)",
                 q_in_re, q_in_im, tunnel_current, barrier_width, q_out_re, q_out_im);
        #20;

        // ── Test 3: TMR 隧道读写 ──
        $display("\n[TB] ── Test 3: TMR 隧道电流→量子态 ──");
        test_phase = 3;
        q_in_re = 16'd300; q_in_im = 16'd150;
        op_code = 2'd1; op_valid = 1;
        wait (tunnel_debug == 4); #10; op_valid = 0;
        wait (done);
        $display("  TMR: I_in=(%d,%d) → q_recov=(%d,%d) T=%d",
                 q_in_re, q_in_im, q_out_re, q_out_im, barrier_width);
        #20;

        // ── Test 4: TQC 量子耦合 ──
        $display("\n[TB] ── Test 4: TQC 双量子比特隧穿耦合 ──");
        test_phase = 4;
        q_in_re = 16'd200; q_in_im = 16'd100;
        op_code = 2'd2; op_valid = 1;
        wait (tunnel_debug == 4); #10; op_valid = 0;
        wait (done);
        $display("  TQC: q=(%d,%d) → coupled=(%d,%d) I=%d",
                 q_in_re, q_in_im, q_out_re, q_out_im, tunnel_current);
        #20;

        // ── Test 5: 连续隧穿流 ──
        $display("\n[TB] ── Test 5: 连续隧穿流测试 ──");
        test_phase = 5;
        for (test_cnt = 0; test_cnt < 8; test_cnt = test_cnt + 1) begin
            q_in_re = 100 + test_cnt * 20;
            q_in_im = 200 - test_cnt * 15;
            op_code = test_cnt[1:0];
            op_valid = 1;
            wait (tunnel_debug == 4); #10; op_valid = 0;
            wait (done);
            $display("  Stream[%d]: op=%d in=(%d,%d) out=(%d,%d) I=%d prec=%d",
                     test_cnt, op_code, q_in_re, q_in_im,
                     q_out_re, q_out_im, tunnel_current, precision);
            #5;
        end

        $display("\n[TB] 全部测试完成");
        #50;
        $finish;
    end

    initial begin
        $dumpfile("tb_tunnel.vcd");
        $dumpvars(0, tb_tunnel);
    end
endmodule