`timescale 1ns/1ps
module tb_qext_wb;
  reg is_qext = 0;
  reg wb_we_psi_in = 1, wb_we_gpr_in = 0;
  reg [255:0] wb_re = 0, wb_im = 0;
  reg [31:0] wb_gpr = 0;
  reg q_we_psi = 0, q_we_gpr = 0;
  reg [255:0] q_re = 0, q_im = 0;
  reg [31:0] q_gpr = 0;
  wire we_psi, we_gpr; wire [255:0] re, im; wire [31:0] gpr;
  integer fails = 0;
  qext_wb_adapter u (.is_qext(is_qext), .wb_we_psi_in(wb_we_psi_in), .wb_psi_re_in(wb_re), .wb_psi_im_in(wb_im),
                    .wb_we_gpr_in(wb_we_gpr_in), .wb_gpr_in(wb_gpr), .q_we_psi(q_we_psi), .q_psi_re(q_re),
                    .q_psi_im(q_im), .q_we_gpr(q_we_gpr), .q_gpr(q_gpr), .wb_we_psi_out(we_psi),
                    .wb_we_gpr_out(we_gpr), .wb_psi_re_out(re), .wb_psi_im_out(im), .wb_gpr_out(gpr));
  task chk(input [31:0] got, input [31:0] exp, input [127:0] nm);
    begin if (got !== exp) begin fails = fails + 1; $display("FAIL %0s", nm); end else $display("PASS %0s", nm); end endtask
  initial begin
    // 1) 无 qext: 原写回透明通过
    wb_re = 256'h1; wb_gpr = 32'd7; wb_we_gpr_in = 1;
    #1; chk(re[31:0], 32'h1, "transparent_psi"); chk(gpr, 32'd7, "transparent_gpr"); chk({31'd0,we_psi}, 32'd1, "transparent_we");
    // 2) qext 写 psi: 覆盖原数据且合并使能
    is_qext = 1; q_we_psi = 1; q_re = 256'h2;
    #1; chk(re[31:0], 32'h2, "qext_overrides_psi"); chk({31'd0,we_psi}, 32'd1, "qext_we_merged");
    // 3) qext 写 gpr
    q_we_psi = 0; q_we_gpr = 1; q_gpr = 32'd9;
    #1; chk(gpr, 32'd9, "qext_gpr"); chk({31'd0,we_gpr}, 32'd1, "qext_gpr_we");
    // 4) 两者同时使能: 各自数据不串扰
    q_we_psi = 1; q_re = 256'h3; q_we_gpr = 1; q_gpr = 32'd11; wb_gpr = 32'd12;
    #1; chk(re[31:0], 32'h3, "both_psi"); chk(gpr, 32'd11, "both_gpr");
    $display("FAILS=%0d", fails);
    if (fails == 0) $display("QEXT_WB_TB_PASS"); else $display("QEXT_WB_TB_FAIL");
    $finish;
  end
endmodule
