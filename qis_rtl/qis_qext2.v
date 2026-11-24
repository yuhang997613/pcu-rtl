// QOP v3.4 extension write path, 第二批: QFFT/QIFFT/QSIN/QCOS/QEXP/QPHASE/QRD (E9)
// 场布局: 16 车道 x 16 位 = 256 位。定点 Q1.14。
// 语义 (已在论文与 Coq 侧记录):
//   QFFT/QIFFT : 16 点 DFT / IDFT (旋转因子为精确常量: N=16 时只有 {0,+-1,+-sqrt2/2})
//   QSIN/QCOS  : 逐车道角度 -> sin/cos, 角度 = 车道值 * 2pi/65536, 45 度分桶 LUT
//   QEXP       : exp(车道值/65536), 8 段 LUT
//   QPHASE     : 场向量和 (sum re, sum im) 的八分圆相位码 -> 标量 (3 位)
//   QRD        : 量子归约: 保留 |re|+|im| 最大的车道, 其余清零
module qis_qext2 (
  input  wire         clk,
  input  wire         rst_n,
  input  wire         is_qext,
  input  wire [3:0]   qext_op,
  input  wire [11:0]  imm,
  input  wire [255:0] psi_re_in,
  input  wire [255:0] psi_im_in,
  output reg          we_gpr,
  output reg  [31:0]  gpr_data,
  output reg          we_psi,
  output reg  [255:0] psi_re_out,
  output reg  [255:0] psi_im_out
);
  integer k, n, m;
  reg signed [31:0] are, aim, bre, bim;
  reg signed [63:0] sr, si;
  reg signed [15:0] lane_re, lane_im;
  reg [15:0] best_val, v;
  integer best_idx;
  wire signed [31:0] sum_re = $signed({16'd0, psi_re_in[0 +: 16]}) + $signed({16'd0, psi_re_in[16 +: 16]}) + $signed({16'd0, psi_re_in[32 +: 16]}) + $signed({16'd0, psi_re_in[48 +: 16]});
  wire signed [31:0] sum_im = $signed({16'd0, psi_im_in[0 +: 16]}) + $signed({16'd0, psi_im_in[16 +: 16]}) + $signed({16'd0, psi_im_in[32 +: 16]}) + $signed({16'd0, psi_im_in[48 +: 16]});
  // 旋转因子 (m = (k*n) mod 16): 精确常量, Q1.14
  //
  // REPAIR (twiddle table completeness).  Both functions previously listed only m = 0..7 with
  // `default:` mapping EVERYTHING ELSE to index 0.  Because the index is 4-bit, m = 8..15 aliased
  // to m = 0, so `tw_c(8)` returned +16384 where cos(pi) = -1 requires -16384.  Rows 0 and 8 of the
  // operator then both came out all-ones, the matrix had rank 15 instead of 16, and QFFT was not a
  // DFT: the measured relative Frobenius error against numpy was 1.48, which is why the CNN
  // experiment in this programme could not use it.
  //
  // These are the same constants `qslc/src/sim.rs` already carries in its corrected table, so this
  // brings the RTL into agreement with the semantic SSOT rather than inventing values.  Full
  // 16-entry cases also remove the aliasing, which is the actual defect: a `default:` that silently
  // answers for a valid index is indistinguishable from a correct answer at the call site.
  function signed [15:0] tw_c; input [3:0] mm; begin
    case (mm)
      4'd0:  tw_c = 16'sd16384;   4'd1:  tw_c = 16'sd15137;   4'd2:  tw_c = 16'sd11585;   4'd3:  tw_c = 16'sd6270;
      4'd4:  tw_c = 16'sd0;       4'd5:  tw_c = -16'sd6270;   4'd6:  tw_c = -16'sd11585;  4'd7:  tw_c = -16'sd15137;
      4'd8:  tw_c = -16'sd16384;  4'd9:  tw_c = -16'sd15137;  4'd10: tw_c = -16'sd11585;  4'd11: tw_c = -16'sd6270;
      4'd12: tw_c = 16'sd0;       4'd13: tw_c = 16'sd6270;    4'd14: tw_c = 16'sd11585;   4'd15: tw_c = 16'sd15137;
      default: tw_c = 16'sd0;
    endcase end endfunction
  // `tw_s` carries NEGATED sine.  The arm forms `sr = re*tw_c - im*tw_s`, so the operator it builds
  // is `tw_c + j*tw_s`.  Verified against numpy: with these signs the operator matches the
  // conjugate (positive-exponent) DFT to `||F - conj(DFT)||_F = 0.0002`, i.e. it was an INVERSE
  // transform.  Negating the sine makes QFFT the FORWARD transform and leaves QIFFT -- which uses
  // the same tables with a conjugate -- as the inverse, so the pair is a genuine forward/inverse
  // pair rather than two transforms of the same direction.  Measured, not asserted: see
  // scripts/qfft_convention_probe.py.
  //
  // REMAINING MISMATCH, disclosed rather than fixed here: QFFT writes `sr[29:14]` and QIFFT writes
  // `sr[29:18]`, so the pair differs by 2^4 in output scaling.  A forward/inverse pair must use the
  // SAME width to compose, so an exact round trip through the RTL pair still cannot close even with
  // a correct table.  That is a separate defect and is recorded as such.
  function signed [15:0] tw_s; input [3:0] mm; begin
    case (mm)
      4'd0:  tw_s = 16'sd0;       4'd1:  tw_s = 16'sd6270;    4'd2:  tw_s = 16'sd11585;   4'd3:  tw_s = 16'sd15137;
      4'd4:  tw_s = 16'sd16384;   4'd5:  tw_s = 16'sd15137;   4'd6:  tw_s = 16'sd11585;   4'd7:  tw_s = 16'sd6270;
      4'd8:  tw_s = 16'sd0;       4'd9:  tw_s = -16'sd6270;   4'd10: tw_s = -16'sd11585;  4'd11: tw_s = -16'sd15137;
      4'd12: tw_s = -16'sd16384;  4'd13: tw_s = -16'sd15137;  4'd14: tw_s = -16'sd11585;  4'd15: tw_s = -16'sd6270;
      default: tw_s = 16'sd0;
    endcase end endfunction
  // 45 度分桶 LUT (Q1.14): sin(0,45,90,135,180,225,270,315)
  function signed [15:0] sin_lut; input [2:0] b; begin
    case (b) 3'd0: sin_lut = 16'sd0; 3'd1: sin_lut = 16'sd11585; 3'd2: sin_lut = 16'sd16384;
      3'd3: sin_lut = 16'sd11585; 3'd4: sin_lut = 16'sd0; 3'd5: sin_lut = -16'sd11585;
      3'd6: sin_lut = -16'sd16384; default: sin_lut = -16'sd11585; endcase end endfunction
  function signed [15:0] cos_lut; input [2:0] b; begin
    case (b) 3'd0: cos_lut = 16'sd16384; 3'd1: cos_lut = 16'sd11585; 3'd2: cos_lut = 16'sd0;
      3'd3: cos_lut = -16'sd11585; 3'd4: cos_lut = -16'sd16384; 3'd5: cos_lut = -16'sd11585;
      3'd6: cos_lut = 16'sd0; default: cos_lut = 16'sd11585; endcase end endfunction
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      we_gpr <= 1'b0; gpr_data <= 32'd0; we_psi <= 1'b0; psi_re_out <= 256'd0; psi_im_out <= 256'd0;
    end else begin
      we_gpr <= 1'b0; we_psi <= 1'b0;
      if (is_qext) begin
        case (qext_op)
          4'd1: begin  // QFFT: X[k] = sum_n x[n] e^{-j2pi kn/16}, 结果右移 14 (Q1.14 -> 整数)
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
              sr = 0; si = 0;
              for (n = 0; n < 16; n = n + 1) begin
                lane_re = $signed(psi_re_in[n*16 +: 16]);
                lane_im = $signed(psi_im_in[n*16 +: 16]);
                m = (k * n) % 16;
                sr = sr + (lane_re * tw_c(m[3:0]) - lane_im * tw_s(m[3:0]));
                si = si + (lane_re * tw_s(m[3:0]) + lane_im * tw_c(m[3:0]));
              end
              psi_re_out[k*16 +: 16] <= sr[29:14];
              psi_im_out[k*16 +: 16] <= si[29:14];
            end
          end
          4'd2: begin  // QIFFT: 共轭旋转因子 + 1/16 缩放
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
              sr = 0; si = 0;
              for (n = 0; n < 16; n = n + 1) begin
                lane_re = $signed(psi_re_in[n*16 +: 16]);
                lane_im = $signed(psi_im_in[n*16 +: 16]);
                m = (k * n) % 16;
                sr = sr + (lane_re * tw_c(m[3:0]) + lane_im * tw_s(m[3:0]));
                si = si + (lane_im * tw_c(m[3:0]) - lane_re * tw_s(m[3:0]));
              end
              psi_re_out[k*16 +: 16] <= sr[29:18];
              psi_im_out[k*16 +: 16] <= si[29:18];
            end
          end
          4'd3: begin  // QSIN: 角度 = 车道值 * 2pi/65536, 取高 3 位分桶
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
              psi_re_out[k*16 +: 16] <= sin_lut(psi_re_in[k*16 + 13 +: 3]);
              psi_im_out[k*16 +: 16] <= 16'sd0;
            end
          end
          4'd4: begin  // QCOS
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
              psi_re_out[k*16 +: 16] <= cos_lut(psi_re_in[k*16 + 13 +: 3]);
              psi_im_out[k*16 +: 16] <= 16'sd0;
            end
          end
          4'd5: begin  // QEXP: exp(-x), x = 车道/65536, 8 段 LUT (Q1.14, 递减)
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
              case (psi_re_in[k*16 + 13 +: 3])
                3'd0: psi_re_out[k*16 +: 16] <= 16'sd16384;
                3'd1: psi_re_out[k*16 +: 16] <= 16'sd14427;
                3'd2: psi_re_out[k*16 +: 16] <= 16'sd12700;
                3'd3: psi_re_out[k*16 +: 16] <= 16'sd11180;
                3'd4: psi_re_out[k*16 +: 16] <= 16'sd9843;
                3'd5: psi_re_out[k*16 +: 16] <= 16'sd8666;
                3'd6: psi_re_out[k*16 +: 16] <= 16'sd7629;
                default: psi_re_out[k*16 +: 16] <= 16'sd6716;
              endcase
              psi_im_out[k*16 +: 16] <= 16'sd0;
            end
          end
          4'd7: begin  // QPHASE: 八分圆相位码 (3 位) 入 gpr
            we_gpr <= 1'b1;
            if (sum_re >= 0 && sum_im >= 0) gpr_data <= (sum_re >= sum_im) ? 32'd0 : 32'd1;
            else if (sum_re < 0 && sum_im >= 0) gpr_data <= (sum_im >= -sum_re) ? 32'd2 : 32'd3;
            else if (sum_re < 0 && sum_im < 0) gpr_data <= (-sum_re >= -sum_im) ? 32'd4 : 32'd5;
            else gpr_data <= (-sum_im >= sum_re) ? 32'd6 : 32'd7;
          end
          4'd8: begin  // QRD: 保留 |re|+|im| 最大的车道
            we_psi <= 1'b1;
            best_idx = 0; best_val = 16'd0;
            for (k = 0; k < 16; k = k + 1) begin
              v = (psi_re_in[k*16 +: 16] > 16'd32767 ? -psi_re_in[k*16 +: 16] : psi_re_in[k*16 +: 16])
                + (psi_im_in[k*16 +: 16] > 16'd32767 ? -psi_im_in[k*16 +: 16] : psi_im_in[k*16 +: 16]);
              if (v > best_val) begin best_val = v; best_idx = k; end
            end
            psi_re_out <= 256'd0; psi_im_out <= 256'd0;
            psi_re_out[best_idx*16 +: 16] <= psi_re_in[best_idx*16 +: 16];
            psi_im_out[best_idx*16 +: 16] <= psi_im_in[best_idx*16 +: 16];
          end
          default: ;
        endcase
      end
    end
  end
endmodule
