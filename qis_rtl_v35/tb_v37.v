// ═══════════════════════════════════════════════════════════════════════════════════
//  qis_rtl_v35/tb_v37.v — DIRECTED, SELF-CHECKING testbench for the two v3.7 corrections:
//  FIX 5 (WNORM against `sum re'^2 == 2^16`, in qis_rtl_v35/qis_alu.v) and FIX 6 (QEXP
//  computed from its own series, in qis_rtl_v35/qis_qext2_v37.v).
//
//  It drives the modules through their real ports — `qis_alu` on its declared port list and
//  the QOP path through the frozen glue `qis_rtl/qext_dispatch.v` — so a fix is only "proved"
//  if it survives the binding as shipped.
//
//  Compile it twice and the tests must DISCRIMINATE:
//
//    iverilog -g2012 -I qis_rtl -o qis_rtl_v35/v37.vvp tb_v37.v \
//        qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
//        qis_rtl_v35/qis_qext2_v37.v qis_rtl_v35/qis_alu.v      -> TB_V37_VERDICT PASS
//
//    iverilog -g2012 -I qis_rtl -o qis_rtl_v35/v37frozen.vvp tb_v37.v \
//        qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
//        qis_rtl/qis_qext2.v qis_rtl/qis_alu.v                  -> TB_V37_VERDICT FAIL
//
//  Every expected value below is derived from the CLAUSE, with the arithmetic written out
//  beside it, never from a run of the other module.  The v3.4 value is recorded in the
//  comment wherever the two differ, and the checks that must agree on both builds are marked
//  [negative control] — a fix that moved one of those would be over-reaching.
//
//    WCONV (qis_alu.v:89-112, the definition of record settled 2026-10-09):
//        r[k] = ((sum_{j<ks, k+j<16} x[j]x[k+j]) mod 2^32) >> 8 & 0xFFFF
//      a LAGGED AUTOCORRELATION.  The specification's word 自卷积 (self-convolution) is the
//      defect: the rejected reading c[k] = sum_j x[j]x[k-j] gives different lanes on the same
//      input, and those are printed below as the contrast.
//    WNORM (qis_alu.v:156, qis_wave_unit.v:124, docs/QIS_ISA_SPEC.md 2.2):
//        norm = sum_k re_k^2 EXACT;  s = 2^8/sqrt(norm);  lane' = nearest(s*lane) mod 2^16
//    QEXP  (qis_qext2.v:104, sign settled 2026-10-09):
//        lane' = round(2^14 exp(-b/8)), b = lane bits [15:13]
//      The banner at :6 writes exp(+x); that reading is not representable in the module's own
//      Q1.14 lane over its own declared domain (exp(1)*2^14 = 44536 > 32767), so exp(-x) is
//      the definition of record.
// ═══════════════════════════════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`default_nettype none

module tb_v37;
  reg clk = 0, rst_n = 0;
  reg [255:0] re = 0, im = 0;
  reg [31:0]  rs1 = 0, imm32 = 0;
  reg         is_qext = 0;
  reg  [3:0]  qext_op = 0;

  // ── the QOP path, through the frozen dispatch glue ──────────────────────────────────
  wire        we_gpr, we_psi;
  wire [31:0] gdata;
  wire [255:0] rout, iout;
  qext_dispatch u_qext (
    .clk(clk), .rst_n(rst_n), .is_qext(is_qext), .qext_op(qext_op), .rs1(rs1),
    .imm(imm32[11:0]), .psi_re_in(re), .psi_im_in(im),
    .we_gpr(we_gpr), .we_psi(we_psi), .gpr_data(gdata),
    .psi_re_out(rout), .psi_im_out(iout));

  // ── the ALU, on its own declared port list: alu_op 4'h4 = WCONV, 4'h7 = WNORM ──────
  reg  [5:0]  alu_op = 0;
  wire [31:0] agpr;
  wire [63:0] aacc;
  wire [255:0] are, aim;
  wire        awg, awp, aae, aac, abt;
  qis_alu u_alu (
    .clk(clk), .rst_n(rst_n), .alu_op(alu_op), .a(32'd0), .b(32'd0),
    .psi_re_in(re), .psi_im_in(im), .imm(imm32), .imm4(imm32[3:0]), .acc_in(64'd0),
    .entropy_s(8'd64), .is_branch(1'b0),
    .gpr_result(agpr), .psi_re_out(are), .psi_im_out(aim), .acc_inc(aacc),
    .write_gpr(awg), .write_psi(awp), .acc_en(aae), .acc_clr(aac), .branch_taken(abt));

  always #5 clk = ~clk;

  integer checks = 0, fails = 0, k;
  reg [255:0] ore, oim;
  reg [15:0]  wsum, wsq;

  task step; begin
    @(posedge clk); #1;
    ore = rout; oim = iout;
  end endtask

  // the ALU's WOP arms are combinational, so one settle is enough
  task asettle; begin
    #1; ore = are; oim = aim;
  end endtask

`define CHK(nm, got, want) begin \
    checks = checks + 1; \
    if ((got) !== (want)) begin fails = fails + 1; \
      $display("FAIL %0s: got=%0d (0x%04h) want=%0d (0x%04h)", nm, (got), (got), (want), (want)); \
    end else begin \
      $display("ok   %0s = %0d (0x%04h)", nm, (got), (got)); \
    end \
  end

  initial begin
    @(posedge clk); rst_n = 1; @(posedge clk);

    // ═══ TEST 1 — WCONV is the lagged AUTOCORRELATION (qis_alu.v:96-108) ══════════════
    // x = (1000, 500, 250, 0, ...), im = 0, ks = min(imm,16) with imm = 4 -> ks = 4.
    //   r[0] = x0²+x1²+x2² = 1000000+250000+62500 = 1312500 ; >>8 = 5126
    //   r[1] = x0x1+x1x2+x2x3 = 500000+125000+0   = 625000  ; >>8 = 2441
    //   r[2] = x0x2+x1x3+x2x4 = 250000+0+0        = 250000  ; >>8 = 976
    //   r[3] = x0x3+x1x4+x2x5 = 0                 ; >>8 = 0
    // The rejected self-convolution on the same input would give
    //   c[0] = x0² = 1000000 ; >>8 = 3906      c[1] = 2*x0x1 = 1000000 ; >>8 = 3906
    // so lanes 0 and 1 separate the two readings, and lane 3 does not.
    re = 0; im = 0;
    re[0*16 +: 16] = 16'd1000; re[1*16 +: 16] = 16'd500; re[2*16 +: 16] = 16'd250;
    alu_op = 5'h04; imm32 = 32'd4;
    asettle;
    `CHK("WCONV r[0] = energy(ks=4) >> 8", ore[0*16 +: 16], 16'd5126);
    `CHK("WCONV r[1] = (x0x1+x1x2) >> 8", ore[1*16 +: 16], 16'd2441);
    `CHK("WCONV r[2] = (x0x2) >> 8", ore[2*16 +: 16], 16'd976);
    `CHK("WCONV r[3] = 0 [negative control]", ore[3*16 +: 16], 16'd0);
    // ks default: imm = 0 -> ks = 4 (qis_alu.v:95)
    imm32 = 32'd0;
    asettle;
    `CHK("WCONV imm=0 -> ks=4, r[0] unchanged [negative control]",
         ore[0*16 +: 16], 16'd5126);
    // ks = 1: r[0] = x0² = 1000000 ; >>8 = 3906 ; r[1] = x0x1 = 500000 ; >>8 = 1953
    // (under ks = 4 the same lanes are 5126 and 2441, so one tap count separates them)
    imm32 = 32'd1;
    asettle;
    `CHK("WCONV ks=1 r[0] = x0² >> 8", ore[0*16 +: 16], 16'd3906);
    `CHK("WCONV ks=1 r[1] = (x0x1) >> 8", ore[1*16 +: 16], 16'd1953);

    // ═══ TEST 2 — WNORM reaches sum re'^2 == 2^16 (qis_alu.v:156) ═════════════════════
    alu_op = 5'h07; imm32 = 32'd0;
    // (a) re = (128, 0...): norm = 16384 ; s = 256/128 = 2 EXACTLY ; lane0 = 256
    //     -> sum re'^2 = 65536 = 2^16 exactly.
    //     v3.4 contrast: wscale = 65536/16384 = 4 -> lane0 = 512, sum = 262144 (4x the target).
    re = 0; im = 0; re[0*16 +: 16] = 16'd128;
    asettle;
    `CHK("WNORM norm=16384 -> s=2, lane0 = 256", ore[0*16 +: 16], 16'd256);
    // (b) re = (256, 0...): norm = 65536 ; s = 1 ; lane0 = 256
    //     v3.4 contrast: wscale = 1 -> lane0 = 256.  SAME ANSWER -- this is the fixed point
    //     of the frozen formula, so it must not move. [negative control]
    re = 0; im = 0; re[0*16 +: 16] = 16'd256;
    asettle;
    `CHK("WNORM norm=65536 -> s=1, lane0 = 256 [negative control]",
         ore[0*16 +: 16], 16'd256);
    // (c) re = (64, 64, 0...), im[0] = 64: norm = 8192 ; s = 256/sqrt(8192) = 2.8284271
    //     lane = nearest(64*2.8284271) = nearest(181.019) = 181, on BOTH parts (one scale
    //     for the whole field).  Achieved sum = 2*181^2 = 65522, i.e. 14 below the target --
    //     the 16-bit rounding of the lanes and nothing else.
    //     v3.4 contrast: wscale = 65536/8192 = 8 -> lanes = 512, sum = 524288 (8x).
    re = 0; im = 0; re[0*16 +: 16] = 16'd64; re[1*16 +: 16] = 16'd64; im[0*16 +: 16] = 16'd64;
    asettle;
    `CHK("WNORM norm=8192 -> s=2.8284271, re[0] = 181", ore[0*16 +: 16], 16'd181);
    `CHK("WNORM same scale on im, im[0] = 181", oim[0*16 +: 16], 16'd181);
    // (d) the 32-bit accumulator: re = (50000, ... x16) gives an EXACT norm of 40000000000,
    //     which is 1345294336 mod 2^32.  s = 256/200000 = 0.00128 ; 50000*0.00128 = 64
    //     EXACTLY, so every lane is 64 and sum re'^2 = 16*4096 = 65536 = 2^16 exactly.
    //     v3.4 contrast: wnorm wraps to 1345294336, wscale = 65536/1345294336 = 0, and the
    //     whole field is ZEROED -- the field is not normalised, it is annihilated.
    for (k = 0; k < 16; k = k + 1) begin re[k*16 +: 16] = 16'd50000; im[k*16 +: 16] = 0; end
    asettle;
    `CHK("WNORM exact norm 4.0e10 (32-bit overflow) -> lane = 64", ore[0*16 +: 16], 16'd64);
    `CHK("WNORM lane 15 of the same field = 64", ore[15*16 +: 16], 16'd64);
    // (e) the zero field is the identity (qis_alu.v:170-175, unchanged) [negative control]
    re = 0; im = 0; re[5*16 +: 16] = 16'd0;
    asettle;
    `CHK("WNORM zero field is the identity [negative control]", ore[5*16 +: 16], 16'd0);

    // ═══ TEST 3 — QEXP computes exp(-b/8) (qis_qext2.v:104) ═══════════════════════════
    // b = lane[15:13]; lane' = round(2^14 exp(-b/8)) = 16384, 14459, 12760, 11261, 9937,
    // 8770, 7739, 6830.  v3.4 shipped 16384, 14427, 12700, 11180, 9843, 8666, 7629, 6716 --
    // 0, 32, 60, 81, 94, 104, 110 and 114 LSB low, a rate of 0.127402 against the declared 1/8.
    re = 0; im = 0;
    re[0*16 +: 16] = 16'd0;        // bucket 0 : exp(0) = 1        -> 16384
    re[1*16 +: 16] = 16'd8192;     // bucket 1 : exp(-1/8)         -> 14459
    re[2*16 +: 16] = 16'd16384;    // bucket 2 : exp(-1/4)         -> 12760
    re[3*16 +: 16] = 16'd24576;    // bucket 3 : exp(-3/8)         -> 11261
    re[4*16 +: 16] = 16'd32768;    // bucket 4 : exp(-1/2)         -> 9937
    re[5*16 +: 16] = 16'd40960;    // bucket 5 : exp(-5/8)         -> 8770
    re[6*16 +: 16] = 16'd49152;    // bucket 6 : exp(-3/4)         -> 7739
    re[7*16 +: 16] = 16'd65535;    // bucket 7 : exp(-7/8)         -> 6830
    qext_op = 4'd5; is_qext = 1'b1;
    step;
    `CHK("QEXP b=0 exp(0)      -> 16384 [negative control]", ore[0*16 +: 16], 16'd16384);
    `CHK("QEXP b=1 exp(-1/8)   -> 14459", ore[1*16 +: 16], 16'd14459);
    `CHK("QEXP b=2 exp(-1/4)   -> 12760", ore[2*16 +: 16], 16'd12760);
    `CHK("QEXP b=3 exp(-3/8)   -> 11261", ore[3*16 +: 16], 16'd11261);
    `CHK("QEXP b=4 exp(-1/2)   -> 9937",  ore[4*16 +: 16], 16'd9937);
    `CHK("QEXP b=5 exp(-5/8)   -> 8770",  ore[5*16 +: 16], 16'd8770);
    `CHK("QEXP b=6 exp(-3/4)   -> 7739",  ore[6*16 +: 16], 16'd7739);
    `CHK("QEXP b=7 exp(-7/8)   -> 6830",  ore[7*16 +: 16], 16'd6830);
    `CHK("QEXP clears the im lane [negative control]", oim[7*16 +: 16], 16'd0);
    // the table is monotonically decreasing on both builds, so monotonicity is NOT evidence:
    // only the eight values above separate them.
    if (!(ore[1*16 +: 16] > ore[7*16 +: 16])) begin
      fails = fails + 1; checks = checks + 1;
      $display("FAIL QEXP monotone decreasing: b=1 %0d <= b=7 %0d", ore[1*16 +: 16],
               ore[7*16 +: 16]);
    end else begin
      checks = checks + 1;
      $display("ok   QEXP monotone decreasing (holds on both builds)");
    end

    $display("TB_V37_RESULT %0d checks, %0d failed", checks, fails);
    $display("TB_V37_VERDICT %0s", (fails == 0) ? "PASS" : "FAIL");
    $finish;
  end
endmodule

`default_nettype wire
