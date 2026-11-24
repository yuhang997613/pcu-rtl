// tb_hd_adder.v - high-dimensional carry adder functional test
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module tb_hd_adder;
    reg clk = 0;
    reg rst_n = 0;
    reg valid = 0;
    reg [47:0] a = 0;
    reg [47:0] b = 0;
    wire [47:0] sum;
    wire [5:0] carry_out;
    wire done;

    sd_adder_hd #(.N(8)) u_add (
        .clk(clk), .rst_n(rst_n), .valid(valid),
        .a(a), .b(b), .sum(sum), .carry_out(carry_out), .done(done));

    always #5 clk = ~clk;
    integer errors = 0;
    integer i;
    reg [47:0] ca [0:4];
    reg [47:0] cb [0:4];
    reg [95:0] ex [0:4];

    function [95:0] dec48;
        input [47:0] d;
        begin
            dec48 = d[5:0] + 48*d[11:6] + 48*48*d[17:12] + 48*48*48*d[23:18]
                 + 48*48*48*48*d[29:24] + 48*48*48*48*48*d[35:30]
                 + 48*48*48*48*48*48*d[41:36] + 48*48*48*48*48*48*48*d[47:42];
        end
    endfunction

    initial begin
        ca[0] = 48'd21577; cb[0] = 48'd11093; ex[0] = 19134;
        ca[1] = 0; cb[1] = 0; ex[1] = 0;
        ca[2] = 48'd47; cb[2] = 48'd1; ex[2] = 48;
        ca[3] = 48'd3055; cb[3] = 48'd1; ex[3] = 2304;
        ca[4] = 48'd389085205; cb[4] = 48'd3926512865; ex[4] = 1111111110;
        #20 rst_n = 1;
        for (i = 0; i < 5; i = i + 1) begin
            a = ca[i]; b = cb[i]; valid = 1;
            #20;
            if (dec48(sum) == ex[i])
                $display("  [PASS] HD-ADD case %0d: %0d+%0d=%0d", i, ca[i], cb[i], dec48(sum));
            else begin
                $display("  [FAIL] HD-ADD case %0d: got %0d expect %0d", i, dec48(sum), ex[i]);
                errors = errors + 1;
            end
            valid = 0;
        end
        if (errors == 0) $display("  [TB] HD ADDER ALL TESTS PASSED");
        else $display("  [TB] %0d ERRORS", errors);
        $finish;
    end
endmodule
