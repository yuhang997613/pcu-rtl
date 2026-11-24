// tb_perf_compare.v - super-radix adder vs integer addition (10 cases)
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module tb_perf_compare;
    reg clk = 0;
    reg rst_n = 0;
    reg [3:0] op = 0;
    reg [47:0] a = 0;
    reg [47:0] b = 0;
    reg [5:0] scalar = 0;
    wire [47:0] result;
    wire [5:0] carry_out;
    wire done;

    qis_hybrid_top #(.N(8)) u_top (
        .clk(clk), .rst_n(rst_n), .op(op),
        .a(a), .b(b), .scalar(scalar),
        .result(result), .carry_out(carry_out), .done(done));

    always #5 clk = ~clk;
    integer errors = 0;
    integer i;

    reg [47:0] cases_a [0:9];
    reg [47:0] cases_b [0:9];
    reg [95:0] expect [0:9];

    function [95:0] dec48;
        input [47:0] d;
        begin
            dec48 = d[5:0] + 48*d[11:6] + 48*48*d[17:12] + 48*48*48*d[23:18]
                 + 48*48*48*48*d[29:24] + 48*48*48*48*48*d[35:30]
                 + 48*48*48*48*48*48*d[41:36] + 48*48*48*48*48*48*48*d[47:42];
        end
    endfunction

    initial begin
        cases_a[0] = 48'd21577; cases_b[0] = 48'd11093; expect[0] = 19134;
        cases_a[1] = 0; cases_b[1] = 0; expect[1] = 0;
        cases_a[2] = 48'd47; cases_b[2] = 48'd1; expect[2] = 48;
        cases_a[3] = 48'd3055; cases_b[3] = 48'd1; expect[3] = 2304;
        cases_a[4] = 48'd389085205; cases_b[4] = 48'd3926512865; expect[4] = 1111111110;
        cases_a[5] = 48'd195567; cases_b[5] = 48'd1; expect[5] = 110592;
        cases_a[6] = 48'd2367568; cases_b[6] = 48'd4735136; expect[6] = 3000000;
        cases_a[7] = 48'd42; cases_b[7] = 48'd74; expect[7] = 100;
        cases_a[8] = 48'd17868812623; cases_b[8] = 48'd1; expect[8] = 4294967296;
        cases_a[9] = 48'd2914823; cases_b[9] = 48'd22323777; expect[9] = 8888888;

        #20 rst_n = 1;
        op = 4'd1;
        for (i = 0; i < 10; i = i + 1) begin
            a = cases_a[i];
            b = cases_b[i];
            #30;
            if (dec48(result) == expect[i])
                $display("  [PASS] ADD case %0d: %0d+%0d=%0d", i, cases_a[i], cases_b[i], dec48(result));
            else begin
                $display("  [FAIL] ADD case %0d: %0d+%0d -> %0d (expect %0d)", i, cases_a[i], cases_b[i], dec48(result), expect[i]);
                errors = errors + 1;
            end
        end

        if (errors == 0) $display("  [TB] ALL EQUIVALENCE TESTS PASSED");
        else $display("  [TB] %0d ERRORS", errors);
        $finish;
    end
endmodule
