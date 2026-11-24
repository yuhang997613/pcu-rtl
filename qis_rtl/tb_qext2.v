`timescale 1ns/1ps
module tb_qext2;
  reg clk = 0, rst_n = 0, is_qext = 1;
  reg [3:0] qext_op = 0;
  reg [11:0] imm = 0;
  reg [255:0] re = 0, im = 0;
  wire we_gpr, we_psi; wire [31:0] gdata; wire [255:0] re_out, im_out;
  integer fails = 0, k;
  qis_qext2 u (.clk(clk), .rst_n(rst_n), .is_qext(is_qext), .qext_op(qext_op), .imm(imm),
               .psi_re_in(re), .psi_im_in(im), .we_gpr(we_gpr), .gpr_data(gdata),
               .we_psi(we_psi), .psi_re_out(re_out), .psi_im_out(im_out));
  always #5 clk = ~clk;
  task chk(input [31:0] got, input [31:0] exp, input [127:0] nm);
    begin if (got !== exp) begin fails = fails + 1; $display("FAIL %0s: %0d vs %0d", nm, got, exp); end
          else $display("PASS %0s = %0d", nm, got); end endtask
  initial begin
    @(posedge clk); rst_n = 1;
    // QFFT: 冲激 x[0]=(4,0) -> X[k]=(4,0)
    re = 0; im = 0; re[0 +: 16] = 16'sd4; qext_op = 4'd1; @(posedge clk); #1;
    for (k = 0; k < 4; k = k + 1) chk({16'd0, re_out[k*16 +: 16]}, 32'd4, "QFFT_impulse");
    // QIFFT: X[k]=(4,0) 全部 -> x[0]=(4,0)
    re = 0; im = 0;
    for (k = 0; k < 16; k = k + 1) re[k*16 +: 16] = 16'sd4;
    qext_op = 4'd2; @(posedge clk); #1; chk({16'd0, re_out[0 +: 16]}, 32'd4, "QIFFT_dc");
    // QSIN/QCOS: 车道 2 (桶 2 = 90 度) -> sin=16384, cos=0
    re = 0; re[0 +: 16] = 16'd16384; qext_op = 4'd3; @(posedge clk); #1;   // 16384 = 1/4 圈 = 90 度 -> 桶 2
    chk({16'd0, re_out[0 +: 16]}, 32'd16384, "QSIN_90");
    qext_op = 4'd4; @(posedge clk); #1;
    chk({16'd0, re_out[0 +: 16]}, 32'd0, "QCOS_90");
    // QEXP: 桶 0 -> 16384
    re = 0; qext_op = 4'd5; @(posedge clk); #1;
    chk({16'd0, re_out[0 +: 16]}, 32'd16384, "QEXP_0");
    // QPHASE: sum re>0, sum im=0 -> 码 0
    re = 0; re[0 +: 16] = 16'd5; qext_op = 4'd7; @(posedge clk); #1; chk(gdata, 32'd0, "QPHASE_E");
    // QRD: 车道 1 最大 -> 只保留车道 1
    re = 0; im = 0; re[0 +: 16] = 16'd1; re[16 +: 16] = 16'd9; re[32 +: 16] = 16'd3;
    qext_op = 4'd8; @(posedge clk); #1;
    chk({16'd0, re_out[16 +: 16]}, 32'd9, "QRD_keep");
    chk({16'd0, re_out[0 +: 16]}, 32'd0, "QRD_zero");
    $display("FAILS=%0d", fails);
    if (fails == 0) $display("QEXT2_TB_PASS"); else $display("QEXT2_TB_FAIL");
    $finish;
  end
endmodule
