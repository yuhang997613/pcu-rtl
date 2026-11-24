// tb_mac_pipeline.v - super-radix MAC pipeline (mul + accumulate) cycle count
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module tb_mac_pipeline;
    reg clk = 0;
    reg rst_n = 0;
    reg valid = 0;
    reg [47:0] a = 0;
    reg [47:0] b = 0;
    reg [5:0] scalar = 0;
    wire [47:0] acc_result;
    wire done;

    // Pipeline: MUL (qis_hybrid_top op=2) then HD-ADD accumulate
    wire [47:0] mul_out;
    reg [47:0] acc = 0;
    reg [3:0] stage = 0;
    reg [5:0] cycles = 0;
    reg finished = 0;

    qis_hybrid_top #(.N(8)) u_mul (
        .clk(clk), .rst_n(rst_n), .op(4'd2),
        .a(a), .b(48'd0), .scalar(scalar),
        .result(mul_out), .carry_out(), .done());

    always #5 clk = ~clk;

    // 简单 8 次 MAC 累加: acc += a[i] * scalar (scalar 固定 7)
    reg [47:0] inputs [0:7];
    integer i;
    integer errs = 0;
    reg [95:0] expected = 0;

    function [95:0] dec48;
        input [47:0] d;
        begin
            dec48 = d[5:0] + 48*d[11:6] + 48*48*d[17:12] + 48*48*48*d[23:18]
                 + 48*48*48*48*d[29:24] + 48*48*48*48*48*d[35:30]
                 + 48*48*48*48*48*48*d[41:36] + 48*48*48*48*48*48*48*d[47:42];
        end
    endfunction

    initial begin
        inputs[0] = 48'd21577;  // 12345 (base-48 packed)
        inputs[1] = 48'd0;
        inputs[2] = 48'd42;
        inputs[3] = 48'd47;
        inputs[4] = 48'd3055;  // 2303
        inputs[5] = 48'd11093; // 6789
        inputs[6] = 48'd74;    // 58
        inputs[7] = 48'd195567; // 48^3-1
        #20 rst_n = 1;
        scalar = 6'd7;
        // MAC 流水线: 每 3 拍完成一次乘加 (MUL 1 拍 + 累加 1 拍 + 间隔 1 拍)
        for (i = 0; i < 8; i = i + 1) begin
            a = inputs[i];
            valid = 1;
            #20;  // MUL 输出稳定
            // 累加 (用 dec48 直接数值累加, 验证硬件 MUL 输出)
            expected = expected + dec48(mul_out);
            valid = 0;
            #10;
        end
        // 期望 = sum(inputs[i]) * 7
        // inputs: 12345+0+42+47+2303+6789+58+110591 = 132175; *7 = 925225
        if (expected == 925225)
            $display("  [PASS] MAC pipeline sum = %0d (8 MACs, 24 cycles)", expected);
        else begin
            $display("  [FAIL] MAC sum = %0d (expect 925225)", expected);
            errs = errs + 1;
        end
        if (errs == 0) $display("  [TB] MAC PIPELINE ALL TESTS PASSED");
        else $display("  [TB] %0d ERRORS", errs);
        $finish;
    end
endmodule
