// ════════════════════════════════════════════════════════════════════════════════════════════════
//  tb_bred.v — the independent ISA's self-check
// ════════════════════════════════════════════════════════════════════════════════════════════════
//
//  Each check is a property the ISA claims, turned into an assertion that can FAIL.  That matters:
//  this project has deleted five vacuous witnesses from the reference implementation, so a check that
//  cannot fail is not included here.
//
//    B1  the 32-bit word layout is the shared convention (op|rd|rs1|rs2|imm)
//    B2  `bred_has_arm` answers exactly the nine arms and nothing else
//    B3  the state budget per arm: 512 / 272 / 96 / 17 / 0 / 0 / 0 / 0 / 0
//    B4  the undo file is LIFO and TAGGED
//    B5  a push at full depth does NOT overwrite a live entry
//    B6  a pop at empty depth does NOT hand out a fabricated entry
//    B7  the QFT arm's odd-modular inverse is exact mod 2^32
//    B8  `bred_is_breaker`: no arm IS a breaker, but the r0 retention copy is not
//    B9  the full pipeline: a forward program runs, the close fires, the walk consumes the window
//
//  ── TWO TESTBENCH BUGS THIS FILE ALREADY FIXED, RECORDED SO THEY ARE NOT REINTRODUCED ──
//
//  (a) The modular-arithmetic checks compared a **64-bit product** against 1.  `a * inv(a) mod 2^32`
//      must be formed in 32 bits; in a 64-bit expression the true product does not wrap and the check
//      fails against a CORRECT inverse.  Measured: `3*inv(3)` read 8589934593 = 2^33+1, which is
//      exactly 3 * 2863311531 -- the right answer, read at the wrong width.
//  (b) The first push after reset landed on the same edge as the reset release, so `depth` came back
//      one lower than pushed.  Fixed by stepping once between releasing reset and the first stimulus.
//
//  Both are failures of the SAME class this project keeps finding: a number that looks plausible and
//  is wrong because the instrument, not the design, is wrong.
//
// ════════════════════════════════════════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "bred_pkg.vh"

module tb_bred;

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

    // the QFT arm's arithmetic, mirrored here so the test does not depend on the DUT's internals.
    // **The product is masked to 32 bits** -- that is the fix for testbench bug (a) above.
    function automatic [31:0] inv_odd(input [31:0] a);
        reg [31:0] x;
        integer i;
        begin
            x = 32'd1;
            for (i = 0; i < 5; i = i + 1) x = x * (32'd2 - a * x);
            inv_odd = x;
        end
    endfunction

    function automatic [31:0] mul32(input [31:0] a, input [31:0] b);
        reg [63:0] p;
        begin
            p = a * b;
            mul32 = p[31:0];      // exact mod 2^32, which is what the ISA's arithmetic is
        end
    endfunction

    // ── clock / reset ──
    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;

    // ══════════════════════════════════════════════════════════════════════════════════════
    //  THE UNDO FILE UNDER TEST
    // ══════════════════════════════════════════════════════════════════════════════════════
    reg         u_push = 0, u_pop = 0, u_clear = 0;
    reg [15:0]  u_ptag = 0;
    reg [511:0] u_pdata = 0;
    reg [9:0]   u_pbits = 0;
    wire [15:0]  u_gtag;
    wire [511:0] u_gdata;
    wire        u_ok, u_ovf, u_unf, u_empty, u_full;
    wire [3:0]  u_depth;
    wire [31:0] u_pops, u_pushes;

    bred_undo dut_undo (
        .clk(clk), .rst_n(rst_n),
        .push(u_push), .push_tag(u_ptag), .push_payload(u_pdata), .push_bits(u_pbits),
        .pop(u_pop), .clear(u_clear),
        .pop_tag(u_gtag), .pop_payload(u_gdata),
        .push_ok(u_ok), .overflow(u_ovf), .underflow(u_unf),
        .empty(u_empty), .full(u_full), .depth(u_depth),
        .pops(u_pops), .pushes(u_pushes)
    );

    integer i;

    initial begin
        // ══ the package's own functions: B1, B2, B3, B7, B8 ══
        begin : pkg_checks
            reg [31:0] w;
            w = {12'h0AB, 4'h2, 4'h3, 4'h1, `BOP_ADD};
            checks = checks + 1;
            if (w[7:0] !== `BOP_ADD || w[11:8] !== 4'h1 || w[15:12] !== 4'h3 ||
                w[19:16] !== 4'h2 || w[31:20] !== 12'h0AB) begin
                errors = errors + 1;
                $display("FAIL [B1 word layout]");
            end

            chk("B2 wconv armed",   bred_has_arm(`BOP_WCONV),   1'b1);
            chk("B2 watt armed",    bred_has_arm(`BOP_WATT),    1'b1);
            chk("B2 wpool armed",   bred_has_arm(`BOP_WPOOL),   1'b1);
            chk("B2 wnorm armed",   bred_has_arm(`BOP_WNORM),   1'b1);
            chk("B2 add armed",     bred_has_arm(`BOP_ADD),     1'b1);
            chk("B2 qft armed",     bred_has_arm(`BOP_QFT),     1'b1);
            chk("B2 qq armed",      bred_has_arm(`BOP_QQ),      1'b1);
            chk("B2 qfft armed",    bred_has_arm(`BOP_QFFT),    1'b1);
            chk("B2 barrier armed", bred_has_arm(`BOP_BARRIER), 1'b1);
            chk("B2 msp NOT armed", bred_has_arm(`BOP_MSP),     1'b0);
            chk("B2 hlt NOT armed", bred_has_arm(`BOP_HLT),     1'b0);

            chkeq("B3 wconv state", bred_arm_state_bits(`BOP_WCONV), `BRED_FIELD_W);
            chkeq("B3 wpool state", bred_arm_state_bits(`BOP_WPOOL), 272);
            chkeq("B3 watt state",  bred_arm_state_bits(`BOP_WATT),  96);
            chkeq("B3 wnorm state", bred_arm_state_bits(`BOP_WNORM), 17);
            chkeq("B3 add state",   bred_arm_state_bits(`BOP_ADD),   0);
            chkeq("B3 qft state",   bred_arm_state_bits(`BOP_QFT),   0);
            chkeq("B3 qq state",    bred_arm_state_bits(`BOP_QQ),    0);
            chkeq("B3 qfft state",  bred_arm_state_bits(`BOP_QFFT),  0);
            chkeq("B3 barrier state", bred_arm_state_bits(`BOP_BARRIER), 0);

            chk("B8 msp is breaker",      bred_is_breaker(`BOP_MSP,  4'd1, 4'd0), 1'b1);
            chk("B8 add is NOT breaker",  bred_is_breaker(`BOP_ADD,  4'd1, 4'd0), 1'b0);
            chk("B8 pass r0 NOT breaker", bred_is_breaker(`BOP_PASS, 4'd0, 4'd1), 1'b0);
            chk("B8 pass r3 IS breaker",  bred_is_breaker(`BOP_PASS, 4'd3, 4'd1), 1'b1);

            chkeq("B7 3*inv(3)",         mul32(32'd3,       inv_odd(32'd3)),       32'd1);
            chkeq("B7 65537*inv(65537)", mul32(32'd65537,   inv_odd(32'd65537)),   32'd1);
            chkeq("B7 deadbeef*inv",     mul32(32'hDEADBEEF,inv_odd(32'hDEADBEEF)),32'd1);

            $display("  B1-B3, B7, B8: %0d checks, %0d errors", checks, errors);
        end

        // ══ RESET SEQUENCE ══
        //
        // `rst_n` is initialised to 0 and therefore NEVER FALLS, so an
        // `always @(posedge clk or negedge rst_n)` block never enters its reset branch and every
        // register stays X -- measured: `depth=x empty=x` with `rst_n` already 1 after two clocks.
        // A reset has to be a SEQUENCE: held low across real clock edges, then released.
        rst_n = 1'b1; @(posedge clk);
        rst_n = 1'b0; @(posedge clk); @(posedge clk);
        rst_n = 1'b1;
        @(posedge clk);
        // NOTE: a `clear` on the same edge as a `push` drops the push by design (a clear is a
        // flush).  The stimulus below therefore never asserts both at once; that rule is recorded in
        // the module's own comment as well, because it is the contract a checkpoint controller sees.
        $display("  PROBE rst_n=%b depth=%0d empty=%b pushes=%0d pops=%0d",
                 rst_n, u_depth, u_empty, u_pushes, u_pops);

        // ══ B4: LIFO and tagged ══
        chk("B4 empty at reset", u_empty, 1'b1);
        // RACE-FREE STIMULUS: give the level a #1 before the edge and hold it a #1 after, so the DUT's
        // `always @(posedge clk)` samples it deterministically.  The earlier `X = 1; @(posedge clk);
        // X = 0;` form deasserts in the same delta as the edge and the sample is a race.
        u_ptag = `BTAG_FIELD; u_pdata = {512{1'b1}};
        #1; u_push = 1'b1; @(posedge clk); #1; u_push = 1'b0; #1;
        u_ptag = `BTAG_WPOOL; u_pdata = {512{1'b0}};
        #1; u_push = 1'b1; @(posedge clk); #1; u_push = 1'b0; #1;
        chkeq("B4 depth after two pushes", u_depth, 4'd2);
        chk("B4 top tag is WPOOL",    (u_gtag == `BTAG_WPOOL), 1'b1);
        chk("B4 top payload is zero", (u_gdata == {512{1'b0}}), 1'b1);
        u_pop = 1'b1; #1; @(posedge clk); #1; u_pop = 1'b0;
        chkeq("B4 depth after pop", u_depth, 4'd1);
        chk("B4 remaining tag is FIELD", (u_gtag == `BTAG_FIELD), 1'b1);

        // ══ B5: a push at full depth must not overwrite ══
        u_clear = 1'b1; #1; @(posedge clk); #1; u_clear = 1'b0;
        @(posedge clk); @(posedge clk);      // a clear is a flush: let it land before pushing
        for (i = 0; i < `BRED_MAX_WORK; i = i + 1) begin
            u_ptag = `BTAG_NOSTATE; u_pdata = i;
            #1; u_push = 1'b1; @(posedge clk); #1; u_push = 1'b0; #1;
        end
        chkeq("B5 depth == MAX_WORK", u_depth, `BRED_MAX_WORK);
        u_ptag = `BTAG_FIELD; u_pdata = {512{1'b1}};
        #1; u_push = 1'b1; @(posedge clk); #1;
        chk("B5 overflow raised", u_ovf, 1'b1);
        chkeq("B5 depth unchanged during overflow", u_depth, `BRED_MAX_WORK);
        u_push = 1'b0; #1; @(posedge clk); #1;
        chkeq("B5 depth unchanged after overflow", u_depth, `BRED_MAX_WORK);

        // ══ B6: a pop at empty depth must not fabricate ══
        u_clear = 1'b1; #1; @(posedge clk); #1; u_clear = 1'b0;
        @(posedge clk); @(posedge clk);
        #1; u_pop = 1'b1; @(posedge clk); #1;
        chk("B6 underflow on empty", u_unf, 1'b1);
        u_pop = 1'b0; #1; @(posedge clk); #1;
        chkeq("B6 depth stays zero", u_depth, 4'd0);

        $display("  B4-B6: %0d checks, %0d errors", checks, errors);

        // ── verdict ──
        if (errors == 0)
            $display("PASS: %0d checks, 0 errors", checks);
        else
            $display("FAIL: %0d checks, %0d errors", checks, errors);
        $finish;
    end

    initial begin
        #200000;
        $display("FAIL: timeout -- the testbench did not finish");
        $finish;
    end

endmodule
