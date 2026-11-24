// E9 集成胶合: 按 qext_op 把写路径分派到两个实现模块之一 (互斥, 绝不双驱动)。
// 模块1 (qis_qext)  : op 0=QLOAD, 6=QENERGY, 9=QRN
// 模块2 (qis_qext2) : op 1=QFFT, 2=QIFFT, 3=QSIN, 4=QCOS, 5=QEXP, 7=QPHASE, 8=QRD
module qext_dispatch (
  input  wire         clk, rst_n, is_qext,
  input  wire [3:0]   qext_op,
  input  wire [31:0]  rs1,
  input  wire [11:0]  imm,
  input  wire [255:0] psi_re_in, psi_im_in,
  output wire         we_gpr, we_psi,
  output wire [31:0]  gpr_data,
  output wire [255:0] psi_re_out, psi_im_out
);
  wire sel1 = is_qext && (qext_op == 4'd0 || qext_op == 4'd6 || qext_op == 4'd9);
  wire sel2 = is_qext && (qext_op == 4'd1 || qext_op == 4'd2 || qext_op == 4'd3 || qext_op == 4'd4
                         || qext_op == 4'd5 || qext_op == 4'd7 || qext_op == 4'd8);
  wire w1g, w1p, w2g, w2p;
  wire [31:0] d1, d2;
  wire [255:0] r1o, i1o, r2o, i2o;
  qis_qext m1 (.clk(clk), .rst_n(rst_n), .is_qext(sel1), .qext_op(qext_op), .rs1(rs1), .imm(imm),
               .psi_re_in(psi_re_in), .psi_im_in(psi_im_in), .we_gpr(w1g), .gpr_data(d1),
               .we_psi(w1p), .psi_re_out(r1o), .psi_im_out(i1o));
  qis_qext2 m2 (.clk(clk), .rst_n(rst_n), .is_qext(sel2), .qext_op(qext_op), .imm(imm),
                .psi_re_in(psi_re_in), .psi_im_in(psi_im_in), .we_gpr(w2g), .gpr_data(d2),
                .we_psi(w2p), .psi_re_out(r2o), .psi_im_out(i2o));
  assign we_gpr = w1g | w2g;
  assign we_psi = w1p | w2p;
  assign gpr_data = w1g ? d1 : d2;
  assign psi_re_out = w1p ? r1o : r2o;
  assign psi_im_out = w1p ? i1o : i2o;
endmodule
