// tb_waveform.v - hybrid ALU waveform capture (FPGA-prototype evidence)
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module tb_waveform;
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

    initial begin
        $dumpfile("hybrid_alu_wave.vcd");
        $dumpvars(0, tb_waveform);
        #20 rst_n = 1;
        // HADD: 12345+6789 packed
        op = 5'd4;
        a = 32'd0; a[5:0]=9; a[11:6]=17; a[17:12]=5;
        b = 32'd0; b[5:0]=21; b[11:6]=45; b[17:12]=2;
        #40;
        $display("  HADD result=%%0d (expect 33694)", result);
        // HMAC: acc + a
        op = 5'd6;
        a = 32'd0; a[5:0]=6; a[11:6]=9;
        acc_in = 32'd0; acc_in[5:0]=10; acc_in[11:6]=20;
        #40;
        $display("  HMAC result=%%0d (expect 16.60)", result);
        $finish;
    end
endmodule
