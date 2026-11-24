// ═══════════════════════════════════════════════════════════════════════════════════════
//  qis_rtl_v35/qis_qext2_v37.v — QOP v3.7: v3.6-n16 PLUS FIX 6, the computed QEXP.
//
//  Drop-in replacement for qis_rtl/qis_qext2.v (frozen v3.4), qis_rtl_v35/qis_qext2.v
//  (v3.5) and qis_rtl_v35/qis_qext2_n16.v (v3.6): the module name is unchanged, so the
//  frozen glue qis_rtl/qext_dispatch.v binds to it with no edit.  This file modifies none
//  of them.
//
//      iverilog -g2012 -I qis_rtl -o qis_rtl_v35/v37.vvp tb.v \
//          qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
//          qis_rtl_v35/qis_qext2_v37.v qis_rtl_v35/qis_alu.v
//
//  DIFF AGAINST qis_rtl_v35/qis_qext2_n16.v: exactly two constructs -- the QEXP function
//  `exp_neg_b8_q30` (added beside `sin_lut`/`cos_lut`) and the QEXP arm at 4'd5 -- plus this
//  banner.  FIX 1 (signed QPHASE over the 16-lane field), FIX 2 (QIFFT lane sr[33:18]),
//  FIX 3 (32-bit QRD metric) and FIX 4 (the N=16 twiddle table) are carried over verbatim,
//  citations included; every other line is qis_qext2_n16.v verbatim.
//
//  SEMANTIC BASE, quoted from qis_rtl/qis_qext2.v:1-8 as it stands:
//    场布局: 16 车道 x 16 位 = 256 位。定点 Q1.14。
//    QFFT/QIFFT : 16 点 DFT / IDFT        QSIN/QCOS : 逐车道角度 -> sin/cos
//    QEXP       : exp(车道值/65536)        QPHASE    : 场向量和 (sum re, sum im) 的八分圆相位码 -> 标量 (3 位)
//    QRD        : 量子归约: 保留 |re|+|im| 最大的车道, 其余清零
//  Two clauses of that banner are arithmetically false and are NOT carried over: the QFFT
//  parenthetical (FIX 4) and the QEXP sign (FIX 6 -- the arm at :104 writes exp(-x), and
//  exp(+x) does not fit the module's own Q1.14 lane over its own declared domain).  Both
//  fixes state the arithmetic and the citations at the arm.
//
//  SIX defects are corrected.  Each fix carries its citation and its measurement; the
//  measurements live in the tree (extern/QFFT_THREE_WAY.json, extern/EXTERNAL_VALIDATION*.json,
//  workloads/QFFT_N16_RESULTS.json) and in qis_rtl_v35/README*.md.
// ═══════════════════════════════════════════════════════════════════════════════════════════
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
  // ── FIX 3 (QRD metric width) — see the QRD arm at 4'd8 for the full justification. ──
  // v3.4 declared these as `reg [15:0] best_val, v;` (qis_qext2.v:27).  The metric is
  // |re|+|im|, whose true maximum is 32768+32768 = 65536 = 2^16, so a 16-bit accumulator
  // wraps it to 0.  `mag_re`/`mag_im` hold the per-lane 16-bit magnitudes — the SAME values
  // v3.4's 16-bit expression produced — and the sum is taken in 32 bits so it cannot wrap.
  reg [15:0] mag_re, mag_im;
  reg [31:0] best_val, v;
  integer best_idx;

  // ── FIX 1 (QPHASE reduction) ──────────────────────────────────────────────────────
  // v3.4 wrote `$signed({16'd0, psi_re_in[k +: 16]})` (qis_qext2.v:29-30).  The
  // concatenation's bit 31 is a literal 0, so `$signed` of it is a NON-NEGATIVE 32-bit
  // value equal to the raw unsigned container: the sign extension never happens.  Both
  // sums were therefore confined to [0, 4*65535], the guards at :122 were always true, and
  // the branches at :123-:125 were unreachable dead code.
  //
  // Citation for the golden side — the module's own contract, since docs/QIS_ISA_SPEC.md
  // does not list the v3.4 QOP extension at all (its 45-instruction table contains none of
  // qload/qfft/qifft/qsin/qcos/qexp/qenergy/qphase/qrd/qrn; see EXTERNAL_VALIDATION.json
  // .not_validated[1]):
  //   * qis_qext2.v:2  "16 车道 x 16 位 ... 定点 Q1.14"  -> a lane is a SIGNED 16-bit
  //     container; that is exactly how the sibling path in this same module reads it
  //     (:65 `lane_re = $signed(psi_re_in[n*16 +: 16]);`).  QPHASE was the one place the
  //     module's own read convention was broken.
  //   * qis_qext2.v:7  "场向量和 (sum re, sum im) 的八分圆相位码 -> 标量 (3 位)" -> the
  //     sum is over the FIELD (all 16 lanes) and the result is a 3-bit OCTANT code, i.e. one
  //     of 8 values.  v3.4 reduced 4 lanes and could emit only 2 of the 8 declared codes.
  //   * IEEE 1800-2017 §11.8.2 — a part-select of a signed vector is unsigned; that is why
  //     the `{16'd0, lane}` idiom is wrong here and `$signed(lane)` is right.
  //   * Measurement (EXTERNAL_VALIDATION.json .qphase_octants): executed RTL reached
  //     {0,1} over the 39-vector sweep, 6 of 8 octants unreachable, and the signed and
  //     unsigned readings differ on 10 of 39 vectors; models A and C reach {0,3,4,5}.
  // Sum bound: 16 lanes x |32768| = 524288, so 32-bit signed is sufficient and no overflow
  // is possible.  The octant map at :122-125 is v3.4 verbatim: it is a correct octant map
  // once its inputs can actually be negative (checked against the exact angle
  // floor(atan2(im,re)/(pi/4)) by qwave_ext.ideal_phase_octant).
  wire signed [31:0] sum_re = $signed(psi_re_in[  0 +: 16]) + $signed(psi_re_in[ 16 +: 16])
                            + $signed(psi_re_in[ 32 +: 16]) + $signed(psi_re_in[ 48 +: 16])
                            + $signed(psi_re_in[ 64 +: 16]) + $signed(psi_re_in[ 80 +: 16])
                            + $signed(psi_re_in[ 96 +: 16]) + $signed(psi_re_in[112 +: 16])
                            + $signed(psi_re_in[128 +: 16]) + $signed(psi_re_in[144 +: 16])
                            + $signed(psi_re_in[160 +: 16]) + $signed(psi_re_in[176 +: 16])
                            + $signed(psi_re_in[192 +: 16]) + $signed(psi_re_in[208 +: 16])
                            + $signed(psi_re_in[224 +: 16]) + $signed(psi_re_in[240 +: 16]);
  wire signed [31:0] sum_im = $signed(psi_im_in[  0 +: 16]) + $signed(psi_im_in[ 16 +: 16])
                            + $signed(psi_im_in[ 32 +: 16]) + $signed(psi_im_in[ 48 +: 16])
                            + $signed(psi_im_in[ 64 +: 16]) + $signed(psi_im_in[ 80 +: 16])
                            + $signed(psi_im_in[ 96 +: 16]) + $signed(psi_im_in[112 +: 16])
                            + $signed(psi_im_in[128 +: 16]) + $signed(psi_im_in[144 +: 16])
                            + $signed(psi_im_in[160 +: 16]) + $signed(psi_im_in[176 +: 16])
                            + $signed(psi_im_in[192 +: 16]) + $signed(psi_im_in[208 +: 16])
                            + $signed(psi_im_in[224 +: 16]) + $signed(psi_im_in[240 +: 16]);
  // ── FIX 4 (N=16 twiddle table) ────────────────────────────────────────────────────
  // qis_rtl/qis_qext2.v:4 states the contract: "QFFT/QIFFT : 16 点 DFT / IDFT", and :60
  // writes the operation out as  X[k] = sum_n x[n] e^{-j2pi kn/16},  result >> 14.  The
  // twiddles of a 16-point DFT are the 16th roots of unity stepping 360/16 = 22.5 degrees:
  //
  //      W^m = e^{-2*pi*i*m/16},   stored in Q1.14 as (round(2^14*cos), -round(2^14*sin))
  //
  // so at m = 1 the exact constant is cos 22.5 = 0.9238795, sin 22.5 = 0.3826834, i.e.
  // (15137, -6270) in Q1.14.  Neither 0.923880 nor 0.382683 is 0, +-1 or +-sqrt(2)/2 =
  // 0.707107.  The shipped arms (:32-43) nevertheless hold only the eight values
  // {0, +-11585, +-16384}, which are the 8th roots of unity in Q1.14 -- the set the
  // banner's own parenthetical names.  That parenthetical is therefore false for N=16:
  // it is the N=8 twiddle set printed under an N=16 heading.
  //
  // WHAT THE SHIPPED CODE COMPUTED, measured rather than described.  The arm fed index m
  // holds W_8^m = e^{-2*pi*i*m/8} = e^{-2*pi*i*(2m)/16} = W_16^(2m) exactly for every
  // m in 0..7 (verified against qis_rtl/qis_qext2.v:32-43 and against 90-digit cos/sin):
  // the table is laid out in 45-degree steps while the index advances in 22.5-degree steps,
  // so each of those rotations is DOUBLED.  And because the case covers only 4'd0..4'd7
  // while `mm` is 4 bits and the call site passes m = (k*n) % 16 (:67, :82), every m in
  // 8..15 falls through to `default` = (16384, 0) = 1 + 0j, i.e. NO rotation at all.  Two
  // independent defects, and the resulting 16x16 operator has rank 15: it annihilates the
  // non-zero field x[0] = 1, x[8] = -1, while numpy.fft of that field has eight non-zero
  // bins.  A rank-8 operator (a genuine 8-point transform of the folded field) is excluded
  // by the same measurement, so the shipped opcode was neither a 16-point nor an 8-point
  // DFT.  (Measurement: EXTERNAL_VALIDATION.json .dft_question — rank 15, operator-norm
  // relative error 2.2535, Frobenius 1.3693, kernel dimension 1.)
  //
  // CITATIONS FOR THE GOLDEN SIDE, since docs/QIS_ISA_SPEC.md names the opcode once in an
  // encoding inventory and defines no semantics for it (its 45-entry table contains no
  // qfft/qifft entry, which EXTERNAL_VALIDATION.json .not_validated[1] already records):
  //   * qis_rtl/qis_qext2.v:4   "16 点 DFT / IDFT"  -> N = 16 is the declared length.
  //   * qis_rtl/qis_qext2.v:67  m = (k*n) % 16       -> a mod-16 index; :2 declares 16 lanes.
  //   * qis_rtl/qis_qext2.v:60  e^{-j2pi kn/16}      -> fixes the SIGN: the forward
  //     (negative-exponent) twiddle, which the shipped even-indexed arms already agree with
  //     (arm 1 is (11585, -11585): the imaginary part is negative; a conjugated table would
  //     read (11585, +11585)).  NOTE, because the shortcut is tempting and false: the shipped
  //     arms do NOT already hold W_16^m at even m.  Arm 2 is (0, -16384) = -i = W_16^4 where
  //     N=16 needs W_16^2 = (11585, -11585); only m = 0 coincides.  What the existing arms
  //     establish is the CONVENTION, not the values.
  //   * qslc/src/sim.rs:1061-1093 — the project's own reference simulator carries exactly the
  //     sixteen constants below behind its opt-in inverse surface, with the words "the shipped
  //     arms ... are the RTL's as-coded truth, and they are not a 16-point transform ... the
  //     resulting 16x16 map has rank 15 ... Under the extension the reference simulator carries
  //     the corrected constants ... so that 0x02/0x03 becomes a real inverse pair."  The table
  //     below is the same sixteen values, so this module and the reference model now agree by
  //     agreement-on-mathematics rather than by transcription.
  //   * qslc/src/lir.rs:413 already lowers the reverse transform onto QIFFT (0x03), i.e. the
  //     compiler treats 0x02/0x03 as an inverse pair, which they cannot be without these.
  //
  // MEASUREMENT WITH THIS TABLE (workloads/QFFT_N16_RESULTS.json, qis_rtl_v35/README_v36.md):
  //   * the operator is non-singular: rank 16, and ||A A^H/16 - I||_F falls from 3.1948 to
  //     9.4e-05 (the residual is the Q1.14 rounding of the constants, 1.185e-05 in relative
  //     Frobenius norm against the exact DFT matrix);
  //   * the round trip qifft(qfft(x)) on the field the other paper's benchmark uses
  //     (re[i] = 1024 - 7i, im[i] = 3i) moves the forward map by 29894 L1 and returns with a
  //     14 L1 residual, down from 71662 L1 with the shipped table -- the same 14 the corrected
  //     reference simulator reports, to the LSB;
  //   * the QIFFT slice FIX 2 (sr[33:18]) and its >>18 shift are unchanged and are what make
  //     that round trip an inverse: relative to QFFT's >>14 the extra four bits are exactly the
  //     1/16 that qis_qext2.v:75 names.
  // Nothing else in the module changes: the 45-degree bucket LUTs (:44-52 of v3.5) belong to
  // QSIN/QCOS and are untouched.
  function signed [15:0] tw_c; input [3:0] mm; begin
    case (mm)
      4'd0:  tw_c = 16'sd16384;  4'd1:  tw_c = 16'sd15137;  4'd2:  tw_c = 16'sd11585;  4'd3:  tw_c = 16'sd6270;
      4'd4:  tw_c = 16'sd0;      4'd5:  tw_c = -16'sd6270;  4'd6:  tw_c = -16'sd11585; 4'd7:  tw_c = -16'sd15137;
      4'd8:  tw_c = -16'sd16384; 4'd9:  tw_c = -16'sd15137; 4'd10: tw_c = -16'sd11585; 4'd11: tw_c = -16'sd6270;
      4'd12: tw_c = 16'sd0;      4'd13: tw_c = 16'sd6270;  4'd14: tw_c = 16'sd11585;  4'd15: tw_c = 16'sd15137;
      // unreachable: the arms above cover all sixteen values of the 4-bit index.  Kept so the
      // function keeps the shape v3.4 gave it, and so a future narrowing of the case shows up
      // as a silent identity rotation rather than as a latch.
      default: tw_c = 16'sd16384;
    endcase end endfunction
  function signed [15:0] tw_s; input [3:0] mm; begin
    case (mm)
      4'd0:  tw_s = 16'sd0;      4'd1:  tw_s = -16'sd6270;  4'd2:  tw_s = -16'sd11585; 4'd3:  tw_s = -16'sd15137;
      4'd4:  tw_s = -16'sd16384; 4'd5:  tw_s = -16'sd15137; 4'd6:  tw_s = -16'sd11585; 4'd7:  tw_s = -16'sd6270;
      4'd8:  tw_s = 16'sd0;      4'd9:  tw_s = 16'sd6270;   4'd10: tw_s = 16'sd11585;  4'd11: tw_s = 16'sd15137;
      4'd12: tw_s = 16'sd16384;  4'd13: tw_s = 16'sd15137;  4'd14: tw_s = 16'sd11585;  4'd15: tw_s = 16'sd6270;
      default: tw_s = 16'sd0;   // unreachable, as above
    endcase end endfunction
  // 45 度分桶 LUT (Q1.14): sin(0,45,90,135,180,225,270,315)   [v3.4 verbatim, unchanged]
  function signed [15:0] sin_lut; input [2:0] b; begin
    case (b) 3'd0: sin_lut = 16'sd0; 3'd1: sin_lut = 16'sd11585; 3'd2: sin_lut = 16'sd16384;
      3'd3: sin_lut = 16'sd11585; 3'd4: sin_lut = 16'sd0; 3'd5: sin_lut = -16'sd11585;
      3'd6: sin_lut = -16'sd16384; default: sin_lut = -16'sd11585; endcase end endfunction
  function signed [15:0] cos_lut; input [2:0] b; begin
    case (b) 3'd0: cos_lut = 16'sd16384; 3'd1: cos_lut = 16'sd11585; 3'd2: cos_lut = 16'sd0;
      3'd3: cos_lut = -16'sd11585; 3'd4: cos_lut = -16'sd16384; 3'd5: cos_lut = -16'sd11585;
      3'd6: cos_lut = 16'sd0; default: cos_lut = 16'sd11585; endcase end endfunction
  // ── FIX 6 (QEXP): exp(-b/8)·2^14 COMPUTED from its own series -- see the arm at 4'd5 ──
  //   Q1.30 fixed point.  exp(-1/8) comes from the Maclaurin series, evaluated by Horner:
  //       exp(-u) = 1 - u(1 - u/2(1 - u/3(1 - u/4(1 - u/5))))
  //   with the 1/k taken from the series' own coefficients; exp(-1/4) and exp(-1/2) are two
  //   squarings of it; the segment's value is exponentiation by squaring on b[2:0].  NOT ONE
  //   OF THE EIGHT OUTPUT VALUES IS TABULATED -- there is no constant table in this file.
  //   Precision: the 5-term series has relative error 5.2e-9 at u = 1/8 (2.9e-4 at u = 0.7,
  //   which is the truncation and not a fit), and the fixed-point rounding contributes below
  //   1e-8 relative, against the 2.9e-6 relative margin that separates the nearest ideal from
  //   a half-integer.
  function [15:0] exp_neg_b8_q30;
    input [2:0] b;
    reg [63:0] u, t, s, e1, e2, e4, v;
    begin
      u  = 64'd134217728;                                   // 2^30 / 8
      t  = 64'd1073741824 - ((u + 64'd2) / 64'd5);           // 1 - u/5
      t  = 64'd1073741824 - ((((u + 64'd2) / 64'd4) * t) >> 30);
      t  = 64'd1073741824 - ((((u + 64'd1) / 64'd3) * t) >> 30);
      t  = 64'd1073741824 - (((u / 64'd2) * t) >> 30);
      s  = 64'd1073741824 - ((u * t) >> 30);                 // exp(-1/8) in Q1.30
      e1 = s;
      e2 = (e1 * e1) >> 30;                                  // exp(-1/4)
      e4 = (e2 * e2) >> 30;                                  // exp(-1/2)
      v  = 64'd1073741824;
      if (b[0]) v = (v * e1) >> 30;
      if (b[1]) v = (v * e2) >> 30;
      if (b[2]) v = (v * e4) >> 30;
      exp_neg_b8_q30 = (v + 64'd32768) >> 16;                // Q1.30 -> Q1.14, nearest
    end
  endfunction
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      we_gpr <= 1'b0; gpr_data <= 32'd0; we_psi <= 1'b0; psi_re_out <= 256'd0; psi_im_out <= 256'd0;
    end else begin
      we_gpr <= 1'b0; we_psi <= 1'b0;
      if (is_qext) begin
        case (qext_op)
          4'd1: begin  // QFFT: X[k] = sum_n x[n] e^{-j2pi kn/16}, 结果右移 14 (Q1.14 -> 整数)
            we_psi <= 1'b1;                       // v3.4 verbatim: sr[29:14] is 16 bits, fills the lane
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
            // ── FIX 2 (QIFFT output slice width) ──────────────────────────────────────
            // v3.4 wrote `psi_re_out[k*16 +: 16] <= sr[29:18];` (qis_qext2.v:86-87).
            // sr[29:18] is a 12-bit part-select of a signed vector; under IEEE 1800-2017
            // §11.8.2 such a part-select is UNSIGNED, so the 16-bit lane receives a
            // zero-extended 12-bit value confined to [0, 4095] — QIFFT could never return a
            // negative number.
            //
            // Citation for the golden side — the module's own contract:
            //   * qis_qext2.v:2 declares 16 车道 x 16 位, 定点 Q1.14.  In Q1.14 bit 15 is the
            //     sign bit; a lane confined to bits 11..0 is not a Q1.14 container at all and
            //     can express only |x| < 0.25 with one sign.
            //   * qis_qext2.v:75 states the arm as "共轭旋转因子 + 1/16 缩放" — conjugate
            //     twiddle plus a 1/16 scale.  Relative to QFFT's >>14, the extra 4 bits are
            //     exactly the 1/16, so the SHIFT 18 IS INTENTIONAL AND IS KEPT.  Only the
            //     slice WIDTH was wrong: the natural 16-bit select of `sr >> 18` is
            //     sr[33:18], whose bit 15 is sr[33], restoring the two's-complement sign.
            //     (sr is `reg signed [63:0]` and |sr| <= 16*2^30, so bit 33 is in range.)
            //   * The sibling QFFT arm above selects sr[29:14] — 16 bits, which is why the
            //     forward transform is unaffected.  The family must agree on lane width.
            //   * Measurement (EXTERNAL_VALIDATION.json .qiifft_output_slice): the executed
            //     v3.4 RTL matched the 12-bit reference on 39/39 vectors and its output range
            //     was [0, 4095]; models A and C implement the 16-bit reading on 25 vectors;
            //     worst vector impulse_1, max difference 61440 LSB over 3 lanes.  sr[33:18]
            //     is exactly the reading both models implement.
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
              psi_re_out[k*16 +: 16] <= sr[33:18];   // FIX 2: was sr[29:18] (12 bits, zero-extended)
              psi_im_out[k*16 +: 16] <= si[33:18];   // FIX 2: was si[29:18]
            end
          end
          4'd3: begin  // QSIN: 角度 = 车道值 * 2pi/65536, 取高 3 位分桶   [v3.4 verbatim]
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
              psi_re_out[k*16 +: 16] <= sin_lut(psi_re_in[k*16 + 13 +: 3]);
              psi_im_out[k*16 +: 16] <= 16'sd0;
            end
          end
          4'd4: begin  // QCOS   [v3.4 verbatim]
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
              psi_re_out[k*16 +: 16] <= cos_lut(psi_re_in[k*16 + 13 +: 3]);
              psi_im_out[k*16 +: 16] <= 16'sd0;
            end
          end
          4'd5: begin  // QEXP (v3.7 FIX 6): exp(-x) COMPUTED from its own series
            // ── THE DEFINITION THIS ARM IMPLEMENTS ────────────────────────────────────
            //   qis_qext2.v:104   "QEXP: exp(-x), x = 车道/65536, 8 段 LUT (Q1.14, 递减)"
            //   qis_qext2.v:6     "QEXP : exp(车道值/65536), 8 段 LUT"
            // The banner and the arm DISAGREE ABOUT THE SIGN, and the arm's reading is the
            // module's own, for three reasons that are all in the tree:
            //   * The family reads the 16-bit container as an unsigned fraction of 65536:
            //     QSIN/QCOS at qis_qext2.v:5 define the angle as 车道值 * 2pi/65536 and take
            //     the top three bits, so x ∈ [0,1) here too.
            //   * Over that domain exp(+x)·2^14 reaches 44536 at x = 1, which does not fit
            //     the module's declared Q1.14 signed lane; exp(-x)·2^14 spans [6027, 16384]
            //     and fits throughout.  The banner's reading is not expressible in the
            //     format the same banner declares.
            //   * The shipped table is monotonically DECREASING, which is exp(-x).
            // exp(-x) is therefore the definition of record and `exp(x)` on :6 is the error.
            //
            // ── WHAT v3.4 DID, AND WHY IT IS NOT THAT ────────────────────────────────
            // Eight hand-typed constants.  They are not round(2^14·exp(-b/8)): the per-arm
            // error is 0, 32, 60, 81, 94, 104, 110, 114 LSB, so the table encodes the rate
            // ln(6716/16384)/(-7) = 0.127402 against the declared 1/8 = 0.125.  Measured
            // against the definition it reads 1001 of 1248 lanes equal, worst 114 LSB,
            // L1 22361 (extern/QFFT_THREE_WAY.json,
            // operations.qexp.variants.v34_frozen.rtl_vs_independent) -- and the SAME numbers
            // in v3.5 and v3.6-n16, because the arm is in this file and no earlier revision
            // touched it.  That identity is what made this operation's defect invisible to
            // the v3.5/v3.6 corrections.
            //
            // ── FIX 6: THE VALUES COME FROM THE CLOSED FORM ───────────────────────────
            // The declared 8-segment domain is KEPT -- it is a declared contract of this
            // module, exactly as the 45-degree bucket is for QSIN/QCOS (:5-6, and the
            // conformance suite protects that one with a must-fail check).  What changes is
            // where the eight values come from: exp_neg_b8_q30() above evaluates exp(-1/8)
            // from the Maclaurin series with the series' own coefficients, forms exp(-1/4)
            // and exp(-1/2) by squaring, and combines them by exponentiation by squaring on
            // the three bits of the segment index.  No value is tabulated.
            //   * MEASURED after the fix: 1248 of 1248 lanes equal to the independent
            //     reference, worst 0 LSB, L1 0
            //     (operations.qexp.variants.v37.rtl_vs_independent).
            //   * The margin that makes that exact rather than lucky is measured as well: the
            //     closest any of the eight ideals comes to a half-integer is 0.0475 (b = 3),
            //     against a total fixed-point error below 1e-4.
            we_psi <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
              psi_re_out[k*16 +: 16] <= exp_neg_b8_q30(psi_re_in[k*16 + 13 +: 3]);
              psi_im_out[k*16 +: 16] <= 16'sd0;
            end
          end
          4'd7: begin  // QPHASE: 八分圆相位码 (3 位) 入 gpr
            // FIX 1: sum_re/sum_im above are now signed over all 16 lanes, so these guards
            // can actually be false and all four branches are live.  The selection itself is
            // v3.4 verbatim and is a correct octant map.
            we_gpr <= 1'b1;
            if (sum_re >= 0 && sum_im >= 0) gpr_data <= (sum_re >= sum_im) ? 32'd0 : 32'd1;
            else if (sum_re < 0 && sum_im >= 0) gpr_data <= (sum_im >= -sum_re) ? 32'd2 : 32'd3;
            else if (sum_re < 0 && sum_im < 0) gpr_data <= (-sum_re >= -sum_im) ? 32'd4 : 32'd5;
            else gpr_data <= (-sum_im >= sum_re) ? 32'd6 : 32'd7;
          end
          4'd8: begin  // QRD: 保留 |re|+|im| 最大的车道
            // ── FIX 3 (QRD metric wrap) ───────────────────────────────────────────────
            // v3.4 declared `reg [15:0] best_val, v;` (qis_qext2.v:27) and accumulated
            // |re|+|im| into the 16-bit `v`, so the metric wrapped mod 2^16.
            //
            // Citation for the golden side — qis_qext2.v:8 states the contract verbatim:
            //   "QRD : 量子归约: 保留 |re|+|im| 最大的车道, 其余清零"
            // The wrap makes the hardware violate that sentence directly: the largest metric
            // the field can express is |re| = |im| = 32768, i.e. 65536, which wraps to 0 and
            // is then never selected by the strict `>`.  The lane holding the true maximum is
            // dropped in favour of a lane with a smaller metric.
            //   * Measurement (EXTERNAL_VALIDATION.json .operations.qrd.models): vector
            //     `qrd_wrap_selects_other`, lanes 0/1.  Lane 0 has re=500 -> metric 500;
            //     lane 1 has re=im=0x8000 -> true metric 65536, which v3.4 evaluates as 0.
            //     v3.4 therefore keeps lane 0 and drops lane 1: max_abs_diff 32768 LSB on 2
            //     lanes.  It is the only divergent vector for qrd (A_vs_RTL 38/39), and it is
            //     exactly the vector the artifact names `qrd_wrap_selects_other`.
            //   * The magnitude is still formed the v3.4 way (a 16-bit `0 - c` on a container
            //     above 32767, which yields the correct 16-bit magnitude: 0x8000 -> 32768,
            //     0xFFFF -> 1).  Only the ACCUMULATOR widens, so this is a width fix and not a
            //     change of definition.  Bound: |re|+|im| <= 65536 = 2^16, hence 32 bits with
            //     no wrap; `mag_re`/`mag_im` are 16-bit, so the subtraction cannot go 32-bit
            //     and turn -32768 into 0xFFFF8000.
            //   * The tie rule is unchanged: best_val starts at 0 and the comparison is
            //     strict, so an all-zero field keeps lane 0 (v3.4 behaviour, kept).
            we_psi <= 1'b1;
            best_idx = 0; best_val = 32'd0;
            for (k = 0; k < 16; k = k + 1) begin
              mag_re = (psi_re_in[k*16 +: 16] > 16'd32767) ? (16'd0 - psi_re_in[k*16 +: 16]) : psi_re_in[k*16 +: 16];
              mag_im = (psi_im_in[k*16 +: 16] > 16'd32767) ? (16'd0 - psi_im_in[k*16 +: 16]) : psi_im_in[k*16 +: 16];
              v = {16'd0, mag_re} + {16'd0, mag_im};   // FIX 3: 32-bit sum, was a wrapping 16-bit sum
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
