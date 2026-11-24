// ═══════════════════════════════════════════════════════════════════════════════════
//  qis_rtl_v35/tb_qext2_v35.v — DIRECTED, SELF-CHECKING testbench for the three QOP v3.5
//  corrections.  It drives the real glue (qis_rtl/qext_dispatch.v) rather than the module
//  in isolation, so a fix is only "proved" if it survives the dispatch path as shipped.
//
//  Compile it twice — once against the frozen module and once against the corrected one —
//  to see the tests discriminate:
//
//    iverilog -g2012 -I qis_rtl -o frozen.vvp tb_qext2_v35.v \
//        qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v qis_rtl/qis_qext2.v qis_rtl/qis_alu.v
//    iverilog -g2012 -I qis_rtl -o v35.vvp    tb_qext2_v35.v \
//        qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v qis_rtl_v35/qis_qext2.v qis_rtl/qis_alu.v
//
//  Every expected value below is derived from the CLAUSE, not from another model: the
//  arithmetic that produces it is written out beside it.  Where a value differs from v3.4
//  the v3.4 value is recorded in the comment as the contrast.
//
//  The expected values were computed from the fixed-point definitions as
//      QIFFT : sr = sum_n (re[n]*tw_c((k*n)%16) + im[n]*tw_s((k*n)%16));
//              lane = (sr >> 18) & 0xFFFF            (IEEE 1800-2017 §11.8.2, sr[33:18])
//      QPHASE: octant of the SIGNED 16-lane field sum (qis_qext2.v:2, :7)
//      QRD   : argmax_k (|re[k]| + |im[k]|), |x| = two's-complement magnitude (qis_qext2.v:8)
// ═══════════════════════════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`default_nettype none

module tb_qext2_v35;
  reg clk = 0, rst_n = 0;
  reg [255:0] re = 0, im = 0;
  reg [31:0]  rs1 = 0, imm32 = 0;
  reg         is_qext = 0;
  reg  [3:0]  qext_op = 0;

  wire        we_gpr, we_psi;
  wire [31:0] gdata;
  wire [255:0] rout, iout;

  qext_dispatch u_qext (
    .clk(clk), .rst_n(rst_n), .is_qext(is_qext), .qext_op(qext_op), .rs1(rs1),
    .imm(imm32[11:0]),
    .psi_re_in(re), .psi_im_in(im),
    .we_gpr(we_gpr), .we_psi(we_psi), .gpr_data(gdata),
    .psi_re_out(rout), .psi_im_out(iout)
  );

  always #5 clk = ~clk;

  integer checks = 0, fails = 0, k;
  reg [255:0] ore, oim;
  reg [31:0]  og;
  reg [15:0]  oct_re [0:7];
  reg [15:0]  oct_im [0:7];

  task step; begin
    @(posedge clk); #1;
    ore = rout; oim = iout; og = gdata;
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

    // ═══ TEST 1 — QIFFT output slice width (qis_qext2.v:86-87 -> sr[33:18]) ═══════════
    // Input: lane 1 = 1.0 in Q1.14 (re[1] = 16384), all else zero.
    // For output k=3: m = (3*1)%16 = 3 -> tw_c(3) = -11585, tw_s(3) = -11585.
    //   sr = re[1]*tw_c(3) + im[1]*tw_s(3) = 16384*(-11585) = -189808640
    //   lane = (sr >> 18) & 0xFFFF = (-725) & 0xFFFF = 64811   <-- signed value -725
    // v3.4 contrast: sr[29:18] = (sr >> 18) & 0x0FFF = 3371 — a 12-bit zero-extended slice,
    // so v3.4 cannot express the negative value at all.
    re = 0; im = 0;
    re[16 +: 16] = 16'd16384;      // lane 1
    qext_op = 4'd2; is_qext = 1'b1;
    step;
    `CHK("QIFFT lane3 re = (sr>>18)&0xFFFF", ore[3*16 +: 16], 16'd64811);
    // k=4: m = 4 -> tw_c(4) = -16384, tw_s(4) = 0
    //   sr = 16384*(-16384) = -268435456 ; lane = (-1024)&0xFFFF = 64512
    // v3.4 contrast: 3072.
    `CHK("QIFFT lane4 re = (sr>>18)&0xFFFF", ore[4*16 +: 16], 16'd64512);
    // k=1: m = 1 -> tw_c(1) = 11585 ; sr = +189808640 ; lane = 724 — POSITIVE, so both
    // versions must agree.  A fix that changed this lane would be wrong.
    `CHK("QIFFT lane1 re unchanged (positive case)", ore[1*16 +: 16], 16'd724);

    // ═══ TEST 2 — QPHASE reads the lanes as SIGNED Q1.14 (qis_qext2.v:29-30) ══════════
    // All 16 lanes = 0x8000.  Q1.14 lane value = -32768 (qis_qext2.v:2 declares Q1.14, so
    // bit 15 is the sign bit, exactly as the sibling read at :65 has it).
    //   sum_re = 16 * (-32768) = -524288 < 0 ;  sum_im = 0 >= 0
    //   -> branch :123 `sum_re < 0 && sum_im >= 0` -> (sum_im >= -sum_re) ? 2 : 3
    //   -> 0 >= 524288 is FALSE -> code 3
    // v3.4 contrast: `$signed({16'd0, lane})` has bit 31 = 0, so the lane reads +32768,
    //   sum_re = +524288 >= 0, the first guard is taken and the answer is code 0.
    //   Code 3 is one of the six octants v3.4 can never emit.
    re = 0; im = 0;
    for (k = 0; k < 16; k = k + 1) re[k*16 +: 16] = 16'h8000;
    qext_op = 4'd7;
    step;
    `CHK("QPHASE all lanes 0x8000 -> octant 3", og[15:0], 16'd3);

    // ═══ TEST 3 — QPHASE must reach all 8 declared octants (qis_qext2.v:7, "3 位") ════
    // qis_qext2.v:7 declares a 3-bit octant code, i.e. 8 values.  With only lane 0 set,
    // (sum_re, sum_im) = (re[0], im[0]); the eight inputs below are one per octant of the
    // exact angle floor(atan2(im, re)/(pi/4)) — the map qis_qext2.v:122-125 implements.
    // v3.4 contrast: it emits only {0,1}, so six of these eight checks fail there.
    oct_re[0] = 16'd1000;  oct_im[0] = 16'd100;      // +1000,+100    ->  0
    oct_re[1] = 16'd100;   oct_im[1] = 16'd1000;     //  +100,+1000   ->  1
    oct_re[2] = -16'sd100; oct_im[2] = 16'd1000;     //  -100,+1000   ->  2
    oct_re[3] = -16'sd1000;oct_im[3] = 16'd100;      // -1000,+100    ->  3
    oct_re[4] = -16'sd1000;oct_im[4] = -16'sd100;    // -1000,-100    ->  4
    oct_re[5] = -16'sd100; oct_im[5] = -16'sd1000;   //  -100,-1000   ->  5
    oct_re[6] = 16'd100;   oct_im[6] = -16'sd1000;   //  +100,-1000   ->  6
    oct_re[7] = 16'd1000;  oct_im[7] = -16'sd100;    // +1000,-100    ->  7
    for (k = 0; k < 8; k = k + 1) begin
      re = 0; im = 0;
      re[0 +: 16] = oct_re[k];
      im[0 +: 16] = oct_im[k];
      qext_op = 4'd7;
      step;
      checks = checks + 1;
      if (og[15:0] !== k[15:0]) begin
        fails = fails + 1;
        $display("FAIL QPHASE octant %0d unreachable: got %0d", k, og[15:0]);
      end else begin
        $display("ok   QPHASE octant %0d reachable", k);
      end
    end

    // ═══ TEST 4 — QRD metric must not wrap (qis_qext2.v:27, :131-132) ════════════════
    // qis_qext2.v:8 — "保留 |re|+|im| 最大的车道".  Lane 0: re=500, im=0 -> metric 500.
    // Lane 1: re=im=0x8000 -> |re| = |im| = 32768 -> TRUE metric 65536, the largest value
    // the field can express.  Lane 1 must therefore win.
    // v3.4 contrast: `reg [15:0] v` computes 65536 mod 2^16 = 0, lane 1 is never selected
    // and lane 0 (metric 500) is kept instead — the exact vector the artifact records as
    // `qrd_wrap_selects_other`.
    re = 0; im = 0;
    re[0 +: 16] = 16'd500;
    re[16 +: 16] = 16'h8000;
    im[16 +: 16] = 16'h8000;
    qext_op = 4'd8;
    step;
    `CHK("QRD lane0 re zeroed (metric 500 loses)", ore[0 +: 16], 16'd0);
    `CHK("QRD lane1 re = 0x8000 kept (metric 65536)", ore[16 +: 16], 16'h8000);
    `CHK("QRD lane1 im = 0x8000 kept", oim[16 +: 16], 16'h8000);

    $display("TB_QEXT2_V35_RESULT checks=%0d fails=%0d", checks, fails);
    if (fails == 0) $display("TB_QEXT2_V35_VERDICT PASS");
    else            $display("TB_QEXT2_V35_VERDICT FAIL");
    $display("TB_QEXT2_V35_DONE");
    $finish;
  end
endmodule

`default_nettype wire
