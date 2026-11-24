`timescale 1ns/1ps
module tb_qext;
  reg clk = 0, rst_n = 0, is_qext = 1;
  reg [3:0] qext_op = 0;
  reg [31:0] rs1 = 0;
  reg [11:0] imm = 0;
  reg [255:0] re = 0, im = 0;
  wire we_gpr, we_psi;
  wire [31:0] gdata;
  wire [255:0] re_out, im_out;
  integer fails = 0, k;
  qis_qext u (.clk(clk), .rst_n(rst_n), .is_qext(is_qext), .qext_op(qext_op), .rs1(rs1), .imm(imm),
              .psi_re_in(re), .psi_im_in(im), .we_gpr(we_gpr), .gpr_data(gdata),
              .we_psi(we_psi), .psi_re_out(re_out), .psi_im_out(im_out));
  always #5 clk = ~clk;
  task chk(input [31:0] got, input [31:0] exp, input [127:0] name);
    begin if (got !== exp) begin fails = fails + 1; $display("FAIL %0s: got %0d exp %0d", name, got, exp); end
      else $display("PASS %0s = %0d", name, got); end
  endtask
  initial begin
    @(posedge clk); rst_n = 1;
    // QENERGY: 车道 [3,4,0...] -> 9+16 = 25
    re = 0; im = 0; re[0 +: 16] = 16'd3; re[16 +: 16] = 16'd4;
    qext_op = 4'd6; @(posedge clk); #1; chk(gdata, 32'd25, "QENERGY"); chk({31'd0, we_gpr}, 32'd1, "QENERGY_we");
    // QLOAD: rs1 = 7 -> 全部 16 车道 = 7, im = 0
    rs1 = 32'd7; qext_op = 4'd0; @(posedge clk); #1;
    for (k = 0; k < 16; k = k + 1) chk({16'd0, re_out[k*16 +: 16]}, 32'd7, "QLOAD_lane");
    chk({31'd0, im_out[15:0]}, 32'd0, "QLOAD_im");
    // QRN: rate 2, 车道 [8,6,4,2,...] -> [4,3,2,1,...]
    imm = 12'd2; re = 0; im = 0;
    re[0 +: 16] = 16'd8; re[16 +: 16] = 16'd6; re[32 +: 16] = 16'd4; re[48 +: 16] = 16'd2;
    qext_op = 4'd9; @(posedge clk); #1;
    chk({16'd0, re_out[0 +: 16]}, 32'd4, "QRN_l0");
    chk({16'd0, re_out[16 +: 16]}, 32'd3, "QRN_l1");
    chk({16'd0, re_out[32 +: 16]}, 32'd2, "QRN_l2");
    chk({16'd0, re_out[48 +: 16]}, 32'd1, "QRN_l3");
    // rate 0 -> 1 (无除零)
    imm = 12'd0; re = 0; re[0 +: 16] = 16'd5; qext_op = 4'd9; @(posedge clk); #1;
    chk({16'd0, re_out[0 +: 16]}, 32'd5, "QRN_rate0");
    // 未实现成员必须保持惰性
    qext_op = 4'd1; @(posedge clk); #1;
    if (we_gpr || we_psi) begin fails = fails + 1; $display("FAIL QFFT must stay inert"); end else $display("PASS QFFT inert");
    $display("FAILS=%0d", fails);
    if (fails == 0) $display("QEXT_TB_PASS"); else $display("QEXT_TB_FAIL");
    $finish;
  end
endmodule
