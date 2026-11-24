// E9: 写回合并适配器 —— 把 qext 结果并入既有写回通路。
// 优先级: is_qext 时 qext 结果优先; 否则原写回原样通过 (对既有流水线完全透明)。
module qext_wb_adapter (
  input  wire         is_qext,
  input  wire         wb_we_psi_in,
  input  wire [255:0] wb_psi_re_in, wb_psi_im_in,
  input  wire         wb_we_gpr_in,
  input  wire [31:0]  wb_gpr_in,
  input  wire         q_we_psi,
  input  wire [255:0] q_psi_re, q_psi_im,
  input  wire         q_we_gpr,
  input  wire [31:0]  q_gpr,
  output wire         wb_we_psi_out, wb_we_gpr_out,
  output wire [255:0] wb_psi_re_out, wb_psi_im_out,
  output wire [31:0]  wb_gpr_out
);
  assign wb_we_psi_out  = wb_we_psi_in | q_we_psi;
  assign wb_psi_re_out  = q_we_psi ? q_psi_re : wb_psi_re_in;
  assign wb_psi_im_out  = q_we_psi ? q_psi_im : wb_psi_im_in;
  assign wb_we_gpr_out  = wb_we_gpr_in | q_we_gpr;
  assign wb_gpr_out     = q_we_gpr ? q_gpr : wb_gpr_in;
endmodule
