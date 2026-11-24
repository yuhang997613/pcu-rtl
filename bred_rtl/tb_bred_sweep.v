// ════════════════════════════════════════════════════════════════════════════════════════════════
//  tb_bred_sweep.v — a minimal harness the WINDOW-SIZE SWEEP can drive
// ════════════════════════════════════════════════════════════════════════════════════════════════
//
//  The main testbench asserts fixed expectations (peak = 512, ten entries, this status) that are correct
//  for `BRED_MAX_WORK = 8` and wrong for any other window.  A sweep needs a harness that REPORTS rather
//  than asserts: one program, one line of output, no pass/fail.
//
//  Program E is the interesting one -- ten state-carrying (512-bit) arms:
//
//      window 2  : fills five times, refuses
//      window 8  : fills twice, the replay runs, refuses (measured: s1 = 4)
//      window 16 : never fills, no replay, closes cleanly
//
//  That is the architectural tradeoff in one axis: a wider window costs state and removes replays.  This
//  harness measures it instead of arguing it.
//
//  Output format (one line, parsed by the driver):
//      SWEEP max_work=<n> status=0x<hh> s1=<n> cycles=<n> peak=<n> pushes=<n> ckpt=<n>
// ════════════════════════════════════════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "bred_pkg.vh"

module tb_bred_sweep;

    function automatic [31:0] W(input [7:0] op, input [3:0] rd,
                                input [3:0] rs1, input [3:0] rs2, input [11:0] imm);
        W = {imm, rs2, rs1, rd, op};
    endfunction

    reg [31:0] imem [0:63];
    wire [15:0] imem_addr;
    wire [31:0] imem_rdata = imem[imem_addr];

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;

    wire [511:0] gpr_dump;
    wire [255:0] psi_re_dump, psi_im_dump;
    wire [63:0]  acc_dump;
    wire [7:0]   status;
    wire         halted, rev, backward;
    wire [15:0]  region_base, step4_word;
    wire [1:0]   step4;
    wire [7:0]   step4_op;
    wire [3:0]   undo_depth;
    wire [31:0]  undo_pops, undo_pushes, undo_pops_state, undo_pushes_state;
    wire [15:0]  undo_live_bits, undo_bits_peak;
    wire [2:0]   ckpt_depth;
    wire [31:0]  ckpt_takes, closes;
    wire         replay_req;

    bred_pipeline dut (
        .clk(clk), .rst_n(rst_n),
        .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .gpr_dump(gpr_dump), .psi_re_dump(psi_re_dump), .psi_im_dump(psi_im_dump),
        .acc_dump(acc_dump), .status(status), .halted(halted),
        .rev(rev), .backward(backward), .region_base(region_base),
        .step4(step4), .step4_word(step4_word), .step4_op(step4_op),
        .undo_depth(undo_depth), .undo_pops(undo_pops), .undo_pushes(undo_pushes),
        .undo_live_bits(undo_live_bits), .undo_bits_peak(undo_bits_peak),
        .undo_pops_state(undo_pops_state), .undo_pushes_state(undo_pushes_state),
        .ckpt_depth(ckpt_depth), .ckpt_takes(ckpt_takes), .closes(closes),
        .replay_req(replay_req), .replay_ok(1'b1)
    );

    integer i, cycles;
    reg [15:0] peak_seen;

    // track the high-water mark of the window across the whole run
    always @(posedge clk) begin
        if (undo_depth > peak_seen) peak_seen <= undo_depth;
    end

    initial begin
        peak_seen = 0;
        rst_n = 1'b0; @(posedge clk);
        for (i = 0; i < 64; i = i + 1) imem[i] = W(`BOP_HLT, 4'd0, 4'd0, 4'd0, 12'd0);
        for (i = 0; i < 10; i = i + 1)
            imem[i] = W(`BOP_WCONV, 4'd2, 4'd1, 4'd0, 12'h800);   // ten 512-bit arms
        imem[10] = W(`BOP_HLT, 4'd0, 4'd0, 4'd0, 12'd0);

        rst_n = 1'b1; @(posedge clk);
        rst_n = 1'b0; @(posedge clk); @(posedge clk);
        rst_n = 1'b1; @(posedge clk);

        cycles = 0;
        while (!halted && cycles < 20000) begin
            @(posedge clk); cycles = cycles + 1;
        end
        @(posedge clk); @(posedge clk);

        $display("SWEEP max_work=%0d status=0x%02X s1=%0d cycles=%0d peak=%0d pushes=%0d pushes_state=%0d pops_state=%0d ckpt=%0d",
                 `BRED_MAX_WORK, status, dut.s1_words, cycles, peak_seen,
                 undo_pushes, undo_pushes_state, undo_pops_state, ckpt_takes);
        $finish;
    end

endmodule
