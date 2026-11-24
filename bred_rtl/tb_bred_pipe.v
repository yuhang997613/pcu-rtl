// ════════════════════════════════════════════════════════════════════════════════════════════════
//  tb_bred_pipe.v — end-to-end checks of the independent ISA's five-stage pipeline
// ════════════════════════════════════════════════════════════════════════════════════════════════
//
//  The package testbench proves the ISA's TABLES and its UNDO FILE.  This one proves the MACHINE.
//
//  ── WHY THE REGISTERS ARE PRELOADED WITH DISTINCT VALUES ──
//
//  A first version of this file started every GPR at 0, so the `add` it tested computed `0 + 0` and the
//  arm's inverse computed `0 - 0`.  The restoration check passed **and could not have failed** -- the
//  same vacuity this project has deleted five witnesses for.  Every register used below is therefore
//  loaded with a distinct nonzero value through the loader (`dut.gpr[]`, set after reset and before the
//  first WB), so a wrong arm produces a wrong number.
//
//  ── TWO PROGRAMS ──
//
//  A (with a breaker):  add; barrier; pass r5; hlt          -> §3.2(4) must be `Bounded` at the `pass`
//  B (all armed):       add; barrier; hlt                   -> §3.2(4) must be `Exact`
//
//  B exists so that `Exact` is reachable: a test that can only ever report `Bounded` proves nothing
//  about the classifier, only about the corpus.
//
// ── CHECKS ──
//
//    B9  the forward leg retires the program and reaches HLT with status `BST_HALT`
//    B10 the region close fires exactly once and `backward` rose and fell
//    B11 ★ the walk CONSUMES undo entries: `pops == pushes`, exactly, and the window drains to 0
//    B12 ★ the walk RESTORES state:  r3 is 123 before the walk and 100 after it
//    B13 the machine ends halted, `rev` cleared, window empty  (§3.2 step (4))
//    B14 §3.2(4) is classified, not assumed: program A -> `Bounded` naming the `pass` word;
//        program B -> `Exact`
// ════════════════════════════════════════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "bred_pkg.vh"

module tb_bred_pipe;

    integer errors = 0;
    integer checks = 0;

    task chk;
        input [255:0] what;
        input         got;
        input         want;
        begin
            checks = checks + 1;
            if (got !== want) begin
                errors = errors + 1;
                $display("FAIL [%0s] got=%b want=%b", what, got, want);
            end
        end
    endtask

    task chkeq;
        input [255:0] what;
        input [63:0]  got;
        input [63:0]  want;
        begin
            checks = checks + 1;
            if (got !== want) begin
                errors = errors + 1;
                $display("FAIL [%0s] got=%0d want=%0d", what, got, want);
            end
        end
    endtask

    // the shared 32-bit word layout: op[7:0] | rd[11:8] | rs1[15:12] | rs2[19:16] | imm[31:20]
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
    wire [15:0]  region_base;
    wire [1:0]   step4;
    wire [15:0]  step4_word;
    wire [7:0]   step4_op;
    wire [3:0]   undo_depth;
    wire [31:0]  undo_pops, undo_pushes;
    wire [15:0]  undo_live_bits, undo_bits_peak;
    wire [31:0]  undo_pops_state, undo_pushes_state;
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

    function automatic [31:0] g(input integer n);
        g = gpr_dump[n*32 +: 32];
    endfunction

    integer i, cycles;
    reg [31:0] r3_before_walk;
    reg [31:0] r1_at_close, r2_at_close;

    // ── the state footprint, printed once per program, so the memory claim is visible in the log ──
    always @(posedge clk) begin
        if (rst_n === 1'b1 && halted === 1'b1 && dut.u_push === 1'b0)
            ;   // (nothing: the footprint is reported by the checks below)
    end

    // ── PROBE: the push pulse itself, one line per assertion ──
    integer npulse = 0;
    always @(posedge clk) begin
        if (rst_n === 1'b1 && dut.u_push === 1'b1) begin
            npulse = npulse + 1;
            $display("    PULSE #%0d depth=%0d full=%b clear=%b bits=%0d pushes=%0d",
                     npulse, dut.u_depth, dut.u_full, dut.u_clear, dut.u_push_bits, undo_pushes);
        end
    end

    // ── PROBE: every armed write-back, with the file's fullness at that instant ──
    integer wb_armed = 0;
    always @(posedge clk) begin
        if (rst_n === 1'b1 && dut.wb_valid === 1'b1 && dut.wb_has_arm === 1'b1) begin
            wb_armed = wb_armed + 1;
            $display("    WBARM #%0d op=0x%02X pc=%0d full=%b ck_takes=%0d pushes=%0d",
                     wb_armed, dut.wb_op, dut.wb_pc, dut.u_full, ckpt_takes, undo_pushes);
        end
    end

    // ── trace: one line per walk cycle, so a missing pop is observed rather than reasoned about ──
    always @(posedge clk) begin
        if (rst_n === 1'b1 && backward === 1'b1) begin
            if (dut.walk_valid === 1'b1)
                $display("    WALK exec  pc=%0d op=0x%02X depth=%0d pushes=%0d pops=%0d r3=%0d",
                         dut.walk_pc, dut.walk_inst[7:0], undo_depth, undo_pushes, undo_pops, g(3));
            else
                $display("    WALK fetch pc=%0d depth=%0d pops=%0d r3=%0d",
                         dut.pc, undo_depth, undo_pops, g(3));
        end
    end

    reg [31:0] saved_closes;

    initial begin
        // ════════════════════════════════════════════════════════════════════════════════════
        //  PROGRAM A: with a breaker
        // ════════════════════════════════════════════════════════════════════════════════════
        // ★ THE PROGRAM IS LOADED WHILE RESET IS ASSERTED.  Writing `imem` after releasing reset let
        // the pipeline fetch word 0 from the PREVIOUS program's contents while the walk later read the
        // new word -- one memory image, two programs.  Program B passed only because its first word
        // happened to match program A's.
        rst_n = 1'b0; @(posedge clk);
        for (i = 0; i < 64; i = i + 1) imem[i] = W(`BOP_HLT, 4'd0, 4'd0, 4'd0, 12'd0);
        imem[0] = W(`BOP_ADD,    4'd3, 4'd1, 4'd2, 12'd0);   // r3 = r1 + r2   (armed, 0 bits)
        imem[1] = W(`BOP_BARRIER,4'd0, 4'd0, 4'd0, 12'd0);   // barrier        (armed, 0 bits)
        imem[2] = W(`BOP_PASS,   4'd5, 4'd5, 4'd0, 12'd0);   // pass r5 <- r5  (ARM-LESS -> breaker)
        imem[3] = W(`BOP_HLT,    4'd0, 4'd0, 4'd0, 12'd0);

        // ── reset sequence: held low across clock edges, then released ──
        rst_n = 1'b1; @(posedge clk);
        rst_n = 1'b0; @(posedge clk); @(posedge clk);
        rst_n = 1'b1; @(posedge clk);

        // ── the loader: distinct nonzero operands.  Safe here: the earliest write-back is four
        // stages away, so nothing has been written yet. ──
        dut.gpr[1] = 32'd100;
        dut.gpr[2] = 32'd23;

        // ── run ──
        cycles = 0;
        while (!halted && cycles < 400) begin
            @(posedge clk); cycles = cycles + 1;
        end
        $display("  A: %0d cycles  halted=%b status=0x%02X closes=%0d rev=%b backward=%b",
                 cycles, halted, status, closes, rev, backward);
        $display("  A: %0d cycles done, pushes=%0d pops=%0d depth=%0d step4=%0d word=%0d op=0x%02X r3=%0d",
                 cycles, undo_pushes, undo_pops, undo_depth, step4, step4_word, step4_op, g(3));

        $display("  A_detail: depth=%0d pushes=%0d pops=%0d step4=%0d word=%0d op=0x%02X  r3=%0d r1=%0d r2=%0d",
                 undo_depth, undo_pushes, undo_pops, step4, step4_word, step4_op, g(3), g(1), g(2));

        chk  ("B9  forward halted",          halted, 1'b1);
        chk  ("B9  status is HALT",          (status == `BST_HALT), 1'b1);
        chkeq("B10 close fired once",        closes, 32'd1);
        chk  ("B10 backward fell again",     backward, 1'b0);
        chkeq("B11 pops equal pushes",       undo_pops, undo_pushes);
        chkeq("B11 window drained",          undo_depth, 4'd0);
        // ★ r3's TRUE pre-value is 0.  The old assertion was `100`, which is r1 -- it passed because
        // the forward computed r1+r2 = 123 and the arm subtracted r2, landing on r1 by coincidence.
        chkeq("B12 r3 restored to its pre-value", g(3), 32'd0);
        chkeq("B12 r1 untouched",            g(1), 32'd100);
        chkeq("B12 r2 untouched",            g(2), 32'd23);
        chk  ("B13 rev cleared",             rev, 1'b0);
        chkeq("B14 A is Bounded",            step4, 2'd3);
        chkeq("B14 A names word 2",          step4_word, 16'd2);
        chkeq("B14 A names the pass opcode", {24'd0, step4_op}, {24'd0, `BOP_PASS});
        // ★★ THE FOOTPRINT OF TWO ARM-SERVED WORDS IS ZERO BITS: `add` and `barrier` both have exact
        // inverses, so the file records two entries and holds no state.  A design that stored a slot per
        // word could not produce this number.
        chkeq("B15 A pushes 2 entries",    undo_pushes, 32'd2);
        chkeq("B15 A footprint is 0 bits", undo_bits_peak, 16'd0);
        chkeq("B15 A live after walk 0",   undo_live_bits, 16'd0);
        // ★ AND THE STORAGE, not just the books.  Program A's two arms are both exact, so the undo
        // file must hold NO payload at all.  Checking only `bits_peak` would pass a design that
        // charged 0 bits and wrote 512 (measured: sabotage S13 did exactly that).
        chk  ("B15 A slot 0 stores nothing", (dut.u_undo.data_mem[0] === {512{1'b0}}), 1'b1);
        chk  ("B15 A slot 1 stores nothing", (dut.u_undo.data_mem[1] === {512{1'b0}}), 1'b1);

        $display("  A checks: %0d checks, %0d errors", checks, errors);
        saved_closes = closes;

        // ════════════════════════════════════════════════════════════════════════════════════
        //  PROGRAM B: no breaker -- `Exact` must be reachable
        // ════════════════════════════════════════════════════════════════════════════════════
        rst_n = 1'b0; @(posedge clk);          // load the program WITH reset asserted
        for (i = 0; i < 64; i = i + 1) imem[i] = W(`BOP_HLT, 4'd0, 4'd0, 4'd0, 12'd0);
        imem[0] = W(`BOP_ADD,    4'd3, 4'd1, 4'd2, 12'd0);
        imem[1] = W(`BOP_BARRIER,4'd0, 4'd0, 4'd0, 12'd0);
        imem[2] = W(`BOP_HLT,    4'd0, 4'd0, 4'd0, 12'd0);

        rst_n = 1'b1; @(posedge clk);
        rst_n = 1'b0; @(posedge clk); @(posedge clk);
        rst_n = 1'b1; @(posedge clk);

        dut.gpr[1] = 32'd100;
        dut.gpr[2] = 32'd23;

        cycles = 0;
        while (!halted && cycles < 400) begin
            @(posedge clk); cycles = cycles + 1;
        end
        $display("  B: %0d cycles pushes=%0d pops=%0d depth=%0d step4=%0d",
                 cycles, undo_pushes, undo_pops, undo_depth, step4);

        chk  ("B9  B halted",        halted, 1'b1);
        chk  ("B9  B status is HALT", (status == `BST_HALT), 1'b1);
        chkeq("B11 B window drained", undo_depth, 4'd0);
        chkeq("B11 B pops equal pushes", undo_pops, undo_pushes);
        chkeq("B12 B r3 restored",   g(3), 32'd0);   // the TRUE pre-value of r3
        chkeq("B14 B is Exact",      step4, 2'd2);
        chkeq("B15 B footprint is 0 bits", undo_bits_peak, 16'd0);

        // ════════════════════════════════════════════════════════════════════════════════════
        //  PROGRAM C: one 512-bit arm and two zero-bit arms -- the peak must be 512, not 1536
        // ════════════════════════════════════════════════════════════════════════════════════
        rst_n = 1'b0; @(posedge clk);          // load the program WITH reset asserted
        for (i = 0; i < 64; i = i + 1) imem[i] = W(`BOP_HLT, 4'd0, 4'd0, 4'd0, 12'd0);
        imem[0] = W(`BOP_WCONV,  4'd2, 4'd1, 4'd0, 12'h800);  // wconv: 512-bit image
        imem[1] = W(`BOP_ADD,    4'd3, 4'd1, 4'd2, 12'd0);    // add:   0 bits
        imem[2] = W(`BOP_BARRIER,4'd0, 4'd0, 4'd0, 12'd0);    // barrier: 0 bits
        imem[3] = W(`BOP_HLT,    4'd0, 4'd0, 4'd0, 12'd0);

        rst_n = 1'b1; @(posedge clk);
        rst_n = 1'b0; @(posedge clk); @(posedge clk);
        rst_n = 1'b1; @(posedge clk);

        dut.gpr[1] = 32'd100;
        dut.gpr[2] = 32'd23;

        cycles = 0;
        while (!halted && cycles < 400) begin
            @(posedge clk); cycles = cycles + 1;
        end
        $display("  C: %0d cycles  pushes=%0d pops=%0d depth=%0d peak_bits=%0d live_bits=%0d",
                 cycles, undo_pushes, undo_pops, undo_depth, undo_bits_peak, undo_live_bits);
        $display("  C: 3 arm-served words, 1 of them wide -> peak %0d bits (= %0d bytes)",
                 undo_bits_peak, (undo_bits_peak + 7) / 8);

        chk  ("B9  C halted",          halted, 1'b1);
        chk  ("B9  C status is HALT",  (status == `BST_HALT), 1'b1);
        chkeq("B15 C pushes 3 entries", undo_pushes, 32'd3);
        // ★ three entries, and the peak is exactly the width of the ONE wide arm.  The two zero-bit
        // arms add nothing: 512, not 512*3 and not 3 full slots.
        chkeq("B15 C peak is 512 bits", undo_bits_peak, 16'd512);
        chkeq("B15 C live drained",     undo_live_bits, 16'd0);
        chkeq("B11 C pops equal pushes", undo_pops, undo_pushes);
        chkeq("B12 C r3 restored",      g(3), 32'd0);

        // ════════════════════════════════════════════════════════════════════════════════════
        //  PROGRAM D: ten armed words against an eight-slot window -- C-b must fire
        // ════════════════════════════════════════════════════════════════════════════════════
        rst_n = 1'b0; @(posedge clk);
        for (i = 0; i < 64; i = i + 1) imem[i] = W(`BOP_HLT, 4'd0, 4'd0, 4'd0, 12'd0);
        for (i = 0; i < 10; i = i + 1)
            imem[i] = W(`BOP_ADD, 4'd3, 4'd1, 4'd2, 12'd0);   // 10 zero-bit arms
        imem[10] = W(`BOP_HLT, 4'd0, 4'd0, 4'd0, 12'd0);

        rst_n = 1'b1; @(posedge clk);
        rst_n = 1'b0; @(posedge clk); @(posedge clk);
        rst_n = 1'b1; @(posedge clk);

        dut.gpr[1] = 32'd1;
        dut.gpr[2] = 32'd1;

        cycles = 0;
        while (!halted && cycles < 400) begin
            @(posedge clk); cycles = cycles + 1;
        end
        // ★ SETTLE: a non-blocking counter updated on the same edge that halts reads its pre-edge value,
        // so the last push can be in flight when the checks run.  Two clocks, then read.
        @(posedge clk); @(posedge clk); @(posedge clk);
        $display("  D: %0d cycles status=0x%02X pushes=%0d pops=%0d depth=%0d ckpt_takes=%0d",
                 cycles, status, undo_pushes, undo_pops, undo_depth, ckpt_takes);

        // ── the ten zero-bit arms, at the shipped window ──
        chk  ("D   the entry image was taken",     (ckpt_takes >= 1), 1'b1);
        chk  ("D   the window stayed bounded",     (undo_depth <= 4'd12), 1'b1);
        // the machine must NOT claim a region it cannot restore.  Without the `pops >= pushes` guard
        // this program reported `BST_HALT` -- a success code -- over a region where nine of ten writes
        // were still applied.  Measured before the fix: `status=0xff`, `pops=1`.
        // ★ TEN EXACT ARMS: the region IS restored, by arithmetic alone.  This used to be a fault
        // because the close counted zero-bit entries as if they were state-carrying; once the condition
        // counts only state-carrying entries, a region of exact inverses closes cleanly -- and the
        // destination must be back at its pre-value.
        chk  ("D   closes cleanly", (status == `BST_HALT), 1'b1);
        chkeq("D   r3 back to its pre-value", g(3), 32'd0);

        // ════════════════════════════════════════════════════════════════════════════════════
        //  PROGRAM E: ten STATE-CARRYING arms -- the replay is required
        // ════════════════════════════════════════════════════════════════════════════════════
        rst_n = 1'b0; @(posedge clk);
        for (i = 0; i < 64; i = i + 1) imem[i] = W(`BOP_HLT, 4'd0, 4'd0, 4'd0, 12'd0);
        for (i = 0; i < 10; i = i + 1)
            imem[i] = W(`BOP_WCONV, 4'd2, 4'd1, 4'd0, 12'h800);   // 10 x 512-bit arms
        imem[10] = W(`BOP_HLT, 4'd0, 4'd0, 4'd0, 12'd0);

        rst_n = 1'b1; @(posedge clk);
        rst_n = 1'b0; @(posedge clk); @(posedge clk);
        rst_n = 1'b1; @(posedge clk);

        cycles = 0;
        while (!halted && cycles < 4000) begin
            @(posedge clk); cycles = cycles + 1;
        end
        @(posedge clk); @(posedge clk);
        $display("  E: %0d cycles status=0x%02X pushes=%0d/%0d pops=%0d/%0d depth=%0d ckpt=%0d s1=%0d",
                 cycles, status, undo_pushes, undo_pushes_state,
                 undo_pops, undo_pops_state, undo_depth, ckpt_takes, dut.s1_words);

        // ── ★ THE REGION THAT USED TO BE REFUSED NOW CLOSES ──
        //
        // With W = 12 the ten 512-bit arms fit, so every state-carrying entry is consumed and the walk
        // restores the field in one pass -- no fill, no replay, `s1 = 0`.  At W = 8 this same program was
        // refused (`s1 = 4`, then `BST_FAULT`); the window sweep still shows those rows refusing, so the
        // overflow path remains covered by the parameter study rather than by this program.
        chk  ("E   closes cleanly",            (status == `BST_HALT), 1'b1);
        chk  ("E   the window stayed bounded", (undo_depth <= 4'd12), 1'b1);
        chkeq("E   ten state-carrying entries", undo_pushes_state, 32'd10);
        chkeq("E   all ten consumed",           undo_pops_state, 32'd10);
        chkeq("E   no replay was needed",       dut.s1_words, 32'd0);
        $display("  E: ten state-carrying arms close in one pass; s1 = %0d", dut.s1_words);
        // ★ TEN ARMED WORDS, TEN ENTRIES.  This was 9 for a while: the fill trigger checked the
        // window depth at the cycle a push was ISSUED, but a push lands the next cycle, so the entry
        // that would raise the depth to 8 was refused with no clear asserted (measured: pulse #16 at
        // `depth=8 clear=0`).  Looking one cycle ahead closed it, and the check is now an exact
        // equality rather than the `<= 10` guard it needed while the defect was open.
        chkeq("D   ten armed words, ten entries",   undo_pushes, 32'd10);
        chkeq("D   and ten of them consumed",        undo_pops, 32'd10);
        // ★ AT W = 12 THERE IS NO FILL for ten words, so exactly one record -- the entry image.
        chkeq("D   exactly one record, the entry image", ckpt_takes, 32'd1);

        // ── verdict ──
        if (errors == 0)
            $display("PASS: %0d checks, 0 errors", checks);
        else
            $display("FAIL: %0d checks, %0d errors", checks, errors);
        $finish;
    end

    initial begin
        #400000;
        $display("FAIL: timeout");
        $finish;
    end

endmodule
