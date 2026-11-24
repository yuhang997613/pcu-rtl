// tb_fixed_acc.v - fixed-point accumulator test (3 operands)
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module tb_fixed_acc;
    reg clk = 0;
    reg rst_n = 0;
    reg add_en = 0;
    reg [47:0] operand = 0;
    wire [95:0] acc;

    sd_fixed_acc #(.N(8), .ACC_N(16)) u_acc (
        .clk(clk), .rst_n(rst_n), .add_en(add_en),
        .operand(operand), .acc(acc));

    always #5 clk = ~clk;
    integer errs = 0;

    // digits: digit0 = B^0 ... digit7 = B^-7
    // operand1 = 15 + 35/48 = 15.729 (83496960 / 48^4)
    // operand2 = 10 + 20/48
    // operand3 = 5 + 40/48
    function [95:0] dec48frac;
        input [95:0] d;
        integer k;
        real v;
        begin
            v = 0.0;
            for (k = 0; k < 12; k = k + 1)
                v = v + d[k*6 +: 6] / 48.0**k;
            dec48frac = v;
        end
    endfunction

    initial begin
        #20 rst_n = 1;
        // 15.729 + 10.417 + 5.833 = 31.979
        operand = {8{6'd0}};
        operand[5:0] = 6'd15; operand[11:6] = 6'd35;
        add_en = 1; #10; add_en = 0; #10;
        $display("  acc after 1: %0d.%0d", acc[5:0], acc[11:6]);
        operand = {8{6'd0}};
        operand[5:0] = 6'd10; operand[11:6] = 6'd20;
        add_en = 1; #10; add_en = 0; #10;
        $display("  acc after 2: %0d.%0d", acc[5:0], acc[11:6]);
        operand = {8{6'd0}};
        operand[5:0] = 6'd5; operand[11:6] = 6'd40;
        add_en = 1; #10; add_en = 0; #10;
        $display("  acc after 3: %0d.%0d (expect 31.98)", acc[5:0], acc[11:6]);
        // 15 + 10 + 5 = 30; 35+20+40 = 95 -> carry 1 + 47 => 30+1 = 31, .47
        if (acc[5:0] == 6'd31 && acc[11:6] == 6'd47)
            $display("  [PASS] Fixed-point accumulate 31.979 -> 31.47 (0.979 rounded) OK");
        else begin
            $display("  [FAIL] got %0d.%0d", acc[5:0], acc[11:6]);
            errs = errs + 1;
        end
        if (errs == 0) $display("  [TB] FIXED ACC ALL TESTS PASSED");
        else $display("  [TB] %0d ERRORS", errs);
        $finish;
    end
endmodule
