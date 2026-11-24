/*
 * tb_barrier.v — B-S4: barrier_ctrl.v 独立 Testbench
 *
 * 覆盖三个验证场景:
 *   S1: 4档精度切换正确性 (BIT8/BIT16/BIT32/BIT64)
 *   S2: 阶跃边界抖动 (+-3%  @ H_total 阈值边界 64/128/192)
 *   S3: 加权量化误差 (H_s*0.4 + H_t*0.3 + H_m*0.3)
 *
 * 加权公式: H_total = (H_s*102 + H_t*77 + H_m*77) >> 8 ∈ [0, 255]
 *
 * 用法:
 *   iverilog -g2012 -o tb_barrier.out barrier_ctrl.v tb_barrier.v
 *   vvp tb_barrier.out
 */

`timescale 1ns/1ps

module tb_barrier;

    reg clk, rst_n;
    reg [7:0] spatial_entropy;
    reg [7:0] temporal_entropy;
    reg [7:0] modal_entropy;
    reg       update;
    wire [7:0] barrier_height;
    wire [7:0] barrier_width;
    wire [2:0] quant_bits;
    wire [1:0] power_level;
    wire       ready;
    wire [7:0] debug;

    barrier_ctrl dut (
        .clk(clk), .rst_n(rst_n),
        .spatial_entropy(spatial_entropy),
        .temporal_entropy(temporal_entropy),
        .modal_entropy(modal_entropy),
        .update(update),
        .barrier_height(barrier_height),
        .barrier_width(barrier_width),
        .quant_bits(quant_bits),
        .power_level(power_level),
        .ready(ready),
        .debug(debug)
    );

    always #5 clk = ~clk;

    integer test_id, pass_cnt;
    integer cyc;

    reg [7:0]  exp_height, exp_width;
    reg [2:0]  exp_bits;
    reg [1:0]  exp_power;
    reg [255:0] test_tag;

    task run_update;
        input [7:0] hs, ht, hm;
        begin
            spatial_entropy  = hs;
            temporal_entropy = ht;
            modal_entropy    = hm;
            update = 1;
            @(posedge clk); #1;
            update = 0;
            cyc = 0;
            while (!ready && cyc < 20) begin
                @(posedge clk); cyc = cyc + 1;
            end
        end
    endtask

    task check_result;
        begin
            if (barrier_height == exp_height &&
                barrier_width  == exp_width  &&
                quant_bits     == exp_bits   &&
                power_level    == exp_power) begin
                $display("  [PASS] %0d: %s H_total_est=%0d h=%0d w=%0d bits=%0d power=%0d",
                         pass_cnt + 1, test_tag,
                         (spatial_entropy * 102 + temporal_entropy * 77 + modal_entropy * 77) >> 8,
                         barrier_height, barrier_width, quant_bits, power_level);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] %s: H=(%0d,%0d,%0d) expected h=%0d w=%0d bits=%0d power=%0d got h=%0d w=%0d bits=%0d power=%0d",
                         test_tag,
                         spatial_entropy, temporal_entropy, modal_entropy,
                         exp_height, exp_width, exp_bits, exp_power,
                         barrier_height, barrier_width, quant_bits, power_level);
            end
        end
    endtask

    initial begin
        clk = 0; rst_n = 0;
        pass_cnt = 0;
        update = 0;
        spatial_entropy = 0; temporal_entropy = 0; modal_entropy = 0;

        repeat (8) @(posedge clk);
        rst_n = 1;
        repeat (4) @(posedge clk);

        $display("=================================================================");
        $display("  B-S4: barrier_ctrl.v Independent Testbench");
        $display("  Weight: H = H_s*0.4 + H_t*0.3 + H_m*0.3 in [0,255]");
        $display("  Thresholds: BIT8=64, BIT16=128, BIT32=192");
        $display("=================================================================");

        // ═══════════════════════════════════════════
        // S1: 4档精度切换正确性
        // ═══════════════════════════════════════════
        begin
            test_id = 1;
            $display("");
            $display("=== S1: 4-Tier Precision Switching ===");

            test_tag = "BIT8 low-entropy (50,50,50)";
            exp_height = 8'd26; exp_width = 8'd26;
            exp_bits = 3'd3; exp_power = 2'd0;
            run_update(8'd50, 8'd50, 8'd50);
            check_result();

            test_tag = "BIT16 mid-entropy (100,100,100)";
            exp_height = 8'd64; exp_width = 8'd64;
            exp_bits = 3'd4; exp_power = 2'd1;
            run_update(8'd100, 8'd100, 8'd100);
            check_result();

            test_tag = "BIT32 high-entropy (180,180,180)";
            exp_height = 8'd92; exp_width = 8'd77;
            exp_bits = 3'd5; exp_power = 2'd2;
            run_update(8'd180, 8'd180, 8'd180);
            check_result();

            test_tag = "BIT64 max-entropy (255,255,255)";
            exp_height = 8'd128; exp_width = 8'd102;
            exp_bits = 3'd6; exp_power = 2'd3;
            run_update(8'd255, 8'd255, 8'd255);
            check_result();

            test_tag = "BIT8 zero-entropy (0,0,0)";
            exp_height = 8'd26; exp_width = 8'd26;
            exp_bits = 3'd3; exp_power = 2'd0;
            run_update(8'd0, 8'd0, 8'd0);
            check_result();
        end

        // ═══════════════════════════════════════════
        // S2: 阶跃边界抖动
        // ═══════════════════════════════════════════
        begin
            test_id = 2;
            $display("");
            $display("=== S2: Boundary Jitter @ thresholds 64/128/192 ===");

            test_tag = "BIT8 below-64 (60,60,60)";
            exp_height = 8'd26; exp_width = 8'd26;
            exp_bits = 3'd3; exp_power = 2'd0;
            run_update(8'd60, 8'd60, 8'd60);
            check_result();

            test_tag = "BIT16 just-above-64 (70,70,70)";
            exp_height = 8'd64; exp_width = 8'd64;
            exp_bits = 3'd4; exp_power = 2'd1;
            run_update(8'd70, 8'd70, 8'd70);
            check_result();

            test_tag = "BIT16 just-below-128 (120,120,120)";
            exp_height = 8'd64; exp_width = 8'd64;
            exp_bits = 3'd4; exp_power = 2'd1;
            run_update(8'd120, 8'd120, 8'd120);
            check_result();

            test_tag = "BIT32 just-above-128 (135,135,135)";
            exp_height = 8'd92; exp_width = 8'd77;
            exp_bits = 3'd5; exp_power = 2'd2;
            run_update(8'd135, 8'd135, 8'd135);
            check_result();

            test_tag = "BIT32 just-below-192 (185,185,185)";
            exp_height = 8'd92; exp_width = 8'd77;
            exp_bits = 3'd5; exp_power = 2'd2;
            run_update(8'd185, 8'd185, 8'd185);
            check_result();

            test_tag = "BIT64 just-above-192 (200,200,200)";
            exp_height = 8'd128; exp_width = 8'd102;
            exp_bits = 3'd6; exp_power = 2'd3;
            run_update(8'd200, 8'd200, 8'd200);
            check_result();

            test_tag = "BIT32 mixed (255,100,100)";
            exp_height = 8'd92; exp_width = 8'd77;
            exp_bits = 3'd5; exp_power = 2'd2;
            run_update(8'd255, 8'd100, 8'd100);
            check_result();

            test_tag = "BIT64 mixed (255,255,200)";
            exp_height = 8'd128; exp_width = 8'd102;
            exp_bits = 3'd6; exp_power = 2'd3;
            run_update(8'd255, 8'd255, 8'd200);
            check_result();
        end

        // ═══════════════════════════════════════════
        // S3: 加权量化误差
        // ═══════════════════════════════════════════
        begin
            test_id = 3;
            $display("");
            $display("=== S3: Weighted Quantization (H_s*0.4 + H_t*0.3 + H_m*0.3) ===");

            test_tag = "Space-dominant (200,0,0)";
            exp_height = 8'd64; exp_width = 8'd64;
            exp_bits = 3'd4; exp_power = 2'd1;
            run_update(8'd200, 8'd0, 8'd0);
            check_result();

            test_tag = "Time-dominant (0,200,0)";
            exp_height = 8'd26; exp_width = 8'd26;
            exp_bits = 3'd3; exp_power = 2'd0;
            run_update(8'd0, 8'd200, 8'd0);
            check_result();

            test_tag = "Modal-dominant (0,0,200)";
            exp_height = 8'd26; exp_width = 8'd26;
            exp_bits = 3'd3; exp_power = 2'd0;
            run_update(8'd0, 8'd0, 8'd200);
            check_result();

            test_tag = "Space-vs-Time weight verify (255,0,0)";
            exp_height = 8'd64; exp_width = 8'd64;
            exp_bits = 3'd4; exp_power = 2'd1;
            run_update(8'd255, 8'd0, 8'd0);
            check_result();

            test_tag = "Time+Modal combined (0,255,255)";
            exp_height = 8'd92; exp_width = 8'd77;
            exp_bits = 3'd5; exp_power = 2'd2;
            run_update(8'd0, 8'd255, 8'd255);
            check_result();

            test_tag = "Space+Time + low Modal (255,255,0)";
            exp_height = 8'd92; exp_width = 8'd77;
            exp_bits = 3'd5; exp_power = 2'd2;
            run_update(8'd255, 8'd255, 8'd0);
            check_result();

            test_tag = "Instant upgrade BIT8->BIT64 (0,0,0 then max)";
            exp_height = 8'd26; exp_width = 8'd26;
            exp_bits = 3'd3; exp_power = 2'd0;
            run_update(8'd0, 8'd0, 8'd0);
            check_result();

            test_tag = "FSM reset to BIT64 (255,255,255)";
            exp_height = 8'd128; exp_width = 8'd102;
            exp_bits = 3'd6; exp_power = 2'd3;
            run_update(8'd255, 8'd255, 8'd255);
            check_result();

            test_tag = "Instant downgrade BIT64->BIT8 (10,10,10)";
            exp_height = 8'd26; exp_width = 8'd26;
            exp_bits = 3'd3; exp_power = 2'd0;
            run_update(8'd10, 8'd10, 8'd10);
            check_result();

            test_tag = "Gradual ramp BIT8 (20,20,20)";
            exp_height = 8'd26; exp_width = 8'd26;
            exp_bits = 3'd3; exp_power = 2'd0;
            run_update(8'd20, 8'd20, 8'd20);
            check_result();

            test_tag = "Gradual ramp BIT16 (80,80,80)";
            exp_height = 8'd64; exp_width = 8'd64;
            exp_bits = 3'd4; exp_power = 2'd1;
            run_update(8'd80, 8'd80, 8'd80);
            check_result();

            test_tag = "Gradual ramp BIT32 (160,160,160)";
            exp_height = 8'd92; exp_width = 8'd77;
            exp_bits = 3'd5; exp_power = 2'd2;
            run_update(8'd160, 8'd160, 8'd160);
            check_result();

            test_tag = "Gradual ramp BIT64 (255,255,255)";
            exp_height = 8'd128; exp_width = 8'd102;
            exp_bits = 3'd6; exp_power = 2'd3;
            run_update(8'd255, 8'd255, 8'd255);
            check_result();
        end

        // ═══════════════════════════════════════════
        // Summary
        // ═══════════════════════════════════════════
        $display("");
        $display("=================================================================");
        $display("  B-S4: barrier_ctrl.v Testbench Results");
        if (pass_cnt == 26)
            $display("  [FINAL: PASS] All 26 scenarios verified (26/26)");
        else
            $display("  [FINAL: PARTIAL] %0d/26 passed", pass_cnt);
        $display("=================================================================");

        $finish;
    end

endmodule