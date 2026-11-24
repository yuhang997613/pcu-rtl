// tb_hybrid_alu.v - hybrid PCU ALU test
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module tb_hybrid_alu;
    reg clk = 0;
    reg rst_n = 0;
    reg [4:0] op = 0;
    reg [31:0] a = 0;
    reg [31:0] b = 0;
    reg [31:0] acc_in = 0;
    wire [31:0] result;
    wire done;

    qis_pcu_hybrid_alu #(.N(5)) u_alu (
        .clk(clk), .rst_n(rst_n), .op(op),
        .a(a), .b(b), .acc_in(acc_in),
        .result(result), .done(done));

    always #5 clk = ~clk;
    integer errs = 0;
    integer i;

    function [95:0] dec48_5;
        input [47:0] d;
        begin
            dec48_5 = d[5:0] + 48*d[11:6] + 48*48*d[17:12] + 48*48*48*d[23:18] + 48*48*48*48*d[29:24];
        end
    endfunction

    initial begin
        #20 rst_n = 1;
        // HADD: 12345 + 6789 (base-48 packed 5 digits)
        // 12345 = [9,17,5,0,0]; 6789 = [21,45,2,0,0]
        op = 5'd4;
        a = 32'd0; a[5:0]=9; a[11:6]=17; a[17:12]=5;
        b = 32'd0; b[5:0]=21; b[11:6]=45; b[17:12]=2;
        #20;
        if (dec48_5(result) == 19134)
            $display("  [PASS] HADD 12345+6789=19134");
        else begin $display("  [FAIL] HADD got %0d", dec48_5(result)); errs = errs + 1; end

        // PASS compat
        op = 5'd0; a = 32'd42;
        #20;
        if (result == 42) $display("  [PASS] PASS 42");
        else begin $display("  [FAIL] PASS"); errs = errs + 1; end

        // binary ADD compat
        op = 5'd1; a = 32'd100; b = 32'd23;
        #20;
        if (result == 123) $display("  [PASS] binary ADD 100+23=123");
        else begin $display("  [FAIL] ADD"); errs = errs + 1; end

        // HMAC: acc += a (fixed-point digit-wise)
        op = 5'd6; a = 32'd0; a[5:0]=6; a[11:6]=9;  // 6.1875
        acc_in = 32'd0; acc_in[5:0]=10; acc_in[11:6]=20; // 10.417
        #20;
        // 10.417 + 6.1875 = 16.604: digit0=16, digit1=29 (16+29/48=16.604)
        if (result[5:0] == 16 && result[11:6] == 29)
            $display("  [PASS] HMAC 10.417+6.1875=16.60");
        else begin $display("  [FAIL] HMAC got %0d.%0d", result[5:0], result[11:6]); errs = errs + 1; end

        if (errs == 0) $display("  [TB] HYBRID ALU ALL TESTS PASSED");
        else $display("  [TB] %0d ERRORS", errs);
        $finish;
    end
endmodule
