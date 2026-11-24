// QOP v3.4 extension write path (E9). 场布局 = 16 车道 x 16 位 = 256 位 (与 sim.rs 的 psi 一致)。
// 真实实现 (首批): QLOAD(0) 场装载 / QENERGY(6) 能量归约 -> 标量 / QRN(9) 重整化(浮点前定点除法)。
// 其余 7 条 (QFFT/QIFFT/QSIN/QCOS/QEXP/QPHASE/QRD) 仍无写路径: 不以空操作冒充实现。
module qis_qext (
  input  wire         clk,
  input  wire         rst_n,
  input  wire         is_qext,
  input  wire [3:0]   qext_op,
  input  wire [31:0]  rs1,
  input  wire [11:0]  imm,
  input  wire [255:0] psi_re_in,
  input  wire [255:0] psi_im_in,
  output reg          we_gpr,
  output reg  [31:0]  gpr_data,
  output reg          we_psi,
  output reg  [255:0] psi_re_out,
  output reg  [255:0] psi_im_out
);
  integer k;
  reg [31:0] e;
  reg [7:0]  rate;
  reg [15:0] lane_re, lane_im, lane_scalar;
  always @(*) begin
    e = 32'd0;
    for (k = 0; k < 16; k = k + 1) begin
      lane_re = psi_re_in[k*16 +: 16];
      lane_im = psi_im_in[k*16 +: 16];
      e = e + lane_re*lane_re + lane_im*lane_im;
    end
  end
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      we_gpr <= 1'b0; gpr_data <= 32'd0; we_psi <= 1'b0; psi_re_out <= 256'd0; psi_im_out <= 256'd0;
    end else begin
      we_gpr <= 1'b0; we_psi <= 1'b0;
      rate = (imm[7:0] == 8'd0) ? 8'd1 : imm[7:0];
      lane_scalar = rs1[15:0];
      if (is_qext) begin
        case (qext_op)
          4'd0: begin  // QLOAD: 标量广播到全部 16 个 re 车道, im 清零
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) psi_re_out[k*16 +: 16] <= lane_scalar;
            psi_im_out <= 256'd0;
          end
          4'd6: begin  // QENERGY: 场能量 -> 标量寄存器
            we_gpr <= 1'b1; gpr_data <= e;
          end
          4'd9: begin  // QRN: 每车道整除 rate
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
              psi_re_out[k*16 +: 16] <= psi_re_in[k*16 +: 16] / rate;
              psi_im_out[k*16 +: 16] <= psi_im_in[k*16 +: 16] / rate;
            end
          end
          default: ;
        endcase
      end
    end
  end
endmodule
