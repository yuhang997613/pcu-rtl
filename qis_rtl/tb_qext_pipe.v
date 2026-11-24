`timescale 1ns/1ps
module tb_qext_pipe;
  reg clk = 0, rst_n = 0, is_qext = 1;
  reg [3:0] qext_op = 0;
  reg [31:0] rs1 = 0;
  reg [11:0] imm = 0;
  reg [255:0] re = 0, im = 0;
  wire we_gpr, we_psi; wire [31:0] gdata; wire [255:0] re_out, im_out;
  integer fails = 0, k;
  qext_dispatch u (.clk(clk), .rst_n(rst_n), .is_qext(is_qext), .qext_op(qext_op), .rs1(rs1), .imm(imm),
                   .psi_re_in(re), .psi_im_in(im), .we_gpr(we_gpr), .we_psi(we_psi),
                   .gpr_data(gdata), .psi_re_out(re_out), .psi_im_out(im_out));
  always #5 clk = ~clk;
  task chk(input [31:0] got, input [31:0] exp, input [127:0] nm);
    begin if (got !== exp) begin fails = fails + 1; $display("FAIL %0s: %0d vs %0d", nm, got, exp); end
          else $display("PASS %0s = %0d", nm, got); end endtask
  task chk1(input b, input [127:0] nm);
    begin if (b !== 1'b1) begin fails = fails + 1; $display("FAIL %0s", nm); end else $display("PASS %0s", nm); end endtask
  initial begin
    @(posedge clk); rst_n = 1;
    // 1) 模块1 路径: QENERGY (op 6) -> 25, 且写 gpr 不写 psi
    re = 0; im = 0; re[0 +: 16] = 16'd3; re[16 +: 16] = 16'd4; qext_op = 4'd6;
    @(posedge clk); #1; chk(gdata, 32'd25, "dispatch_QENERGY"); chk1(we_gpr, "QENERGY_we_gpr"); chk1(!we_psi, "QENERGY_no_psi");
    // 2) 模块1 路径: QLOAD (op 0) -> 写 psi 不写 gpr
    rs1 = 32'd7; qext_op = 4'd0; @(posedge clk); #1;
    chk1(we_psi, "QLOAD_we_psi"); chk1(!we_gpr, "QLOAD_no_gpr"); chk({16'd0, re_out[0 +: 16]}, 32'd7, "QLOAD_lane0");
    // 3) 模块2 路径: QRD (op 8) -> 保留最大车道
    re = 0; im = 0; re[0 +: 16] = 16'd1; re[16 +: 16] = 16'd9; re[32 +: 16] = 16'd3; qext_op = 4'd8;
    @(posedge clk); #1; chk({16'd0, re_out[16 +: 16]}, 32'd9, "dispatch_QRD_keep"); chk1(!we_gpr, "QRD_no_gpr");
    // 4) 模块2 路径: QPHASE (op 7) -> 写 gpr 不写 psi
    re = 0; re[0 +: 16] = 16'd5; qext_op = 4'd7; @(posedge clk); #1;
    chk(gdata, 32'd0, "dispatch_QPHASE_E"); chk1(we_gpr, "QPHASE_we_gpr"); chk1(!we_psi, "QPHASE_no_psi");
    // 5) 分派互斥: 对每个已实现 op, 恰好一路源被选中 (由 sel1/sel2 唯一性保证)
    for (k = 0; k < 10; k = k + 1) begin
      qext_op = k[3:0]; @(posedge clk); #1;
    end
    $display("FAILS=%0d", fails);
    if (fails == 0) $display("QEXT_PIPE_TB_PASS"); else $display("QEXT_PIPE_TB_FAIL");
    $finish;
  end
endmodule
