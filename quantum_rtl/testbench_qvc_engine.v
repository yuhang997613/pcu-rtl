// ═══════════════════════════════════════════════════════════════════
// qvc_engine Smoke Testbench
//
// Drives a single COMMIT + BRANCH + CHECKOUT + PUSH + LOG_PEEK/POP
// sequence and verifies ``done`` toggles for each operation. The DUT's
// internal sub-units (commit/branch/merge/fifo) all have their own
// timing assumptions; this testbench just exercises the top-level FSM
// end-to-end and reports pass/fail counts so ``infra rtl regression``
// has something to assert on.
//
// Exit code:  vvp returns 0 when the simulation ends without $fatal /
// $error. The testbenches in this directory intentionally use $finish
// rather than $stop so the regression harness can rely on exit code.
// ═══════════════════════════════════════════════════════════════════

`timescale 1ns/1ps

module testbench_qvc_engine;
    reg         clk;
    reg         rst_n;

    // Control
    reg  [2:0]  op_code;
    reg         op_valid;
    reg  [3:0]  branch_id;
    reg  [3:0]  merge_src_branch;
    reg  [15:0] counter;
    reg  [31:0] message;
    reg  [15:0] author_id;
    reg  [31:0] timestamp;
    reg  [63:0] external_psi [0:3];

    // Outputs we observe
    wire        done;
    wire        busy;
    wire [7:0]  debug;

    // DUT
    qvc_engine dut (
        .clk(clk), .rst_n(rst_n),
        .op_code(op_code), .op_valid(op_valid),
        .branch_id(branch_id), .merge_src_branch(merge_src_branch),
        .counter(counter), .message(message), .author_id(author_id),
        .timestamp(timestamp), .external_psi(external_psi),
        .remote_ready(1'b1),
        .done(done), .busy(busy), .debug(debug)
    );

    // 100 MHz clock
    initial clk = 0;
    always #5 clk = ~clk;

    // Test accounting
    integer pass_count = 0;
    integer fail_count = 0;
    integer cycles;

    // Sample done continuously so we don't miss a 1-cycle pulse.
    reg done_seen;
    always @(posedge clk) begin
        if (done && rst_n) done_seen <= 1'b1;
    end

    // Drive an op and poll for done. Returns the number of cycles
    // we had to wait, or -1 on timeout.
    task automatic run_op;
        input [2:0]  op;
        input [3:0]  br;
        input [3:0]  msrc;
        input [31:0] msg;
        output integer wait_cycles;
        begin
            // Synchronize to a negedge so all inputs settle before clk.
            @(negedge clk);
            op_code          = op;
            op_valid         = 1'b1;
            branch_id        = br;
            merge_src_branch = msrc;
            message          = msg;
            done_seen        = 1'b0;

            // Hold valid for one full posedge; FSM latches here.
            @(posedge clk);
            // CRITICAL: do NOT clear op_valid yet — the FSM uses non-blocking
            // assignment, so it samples op_valid at the same posedge we're at.
            // Clearing it now races with the FSM's `if (op_valid)` check.
            // Wait one more half-period (until negedge) so the FSM has latched
            // the transition before we drop the input.
            @(negedge clk);
            op_valid = 1'b0;

            // Poll up to 200 cycles for done to assert.
            wait_cycles = 0;
            while (!done_seen && wait_cycles < 200) begin
                @(posedge clk);
                wait_cycles = wait_cycles + 1;
            end
            if (!done_seen) wait_cycles = -1;

            // Let the FSM return to IDLE.
            repeat (4) @(posedge clk);
        end
    endtask

    // Watchdog for the whole sim.
    initial begin
        #200_000;
        $display("GLOBAL TIMEOUT — aborting");
        $fatal;
    end

    integer w;

    initial begin
        $dumpfile("qvc_engine.vcd");
        $dumpvars(0, testbench_qvc_engine);

        // ── Reset ────────────────────────────────────────────────────────
        rst_n             = 0;
        op_code           = 3'b000;   // NOP
        op_valid          = 0;
        branch_id         = 0;
        merge_src_branch  = 0;
        counter           = 0;
        message           = 0;
        author_id         = 0;
        timestamp         = 0;
        external_psi[0]   = 64'h0;
        external_psi[1]   = 64'h0;
        external_psi[2]   = 64'h0;
        external_psi[3]   = 64'h0;

        repeat (4) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        // ── Test 1: COMMIT on branch 0 ───────────────────────────────────
        $display("[Test 1] COMMIT on branch 0");
        run_op(3'b000, 4'd0, 4'd0, 32'hC0FFEE01, w);
        $display("  done_seen after %0d cycles, busy=%0b debug=%h", w, busy, debug);
        if (w > 0 && !busy) begin
            $display("  PASS — done pulsed, engine returned to IDLE");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL — done never asserted (w=%0d, busy=%0b)", w, busy);
            fail_count = fail_count + 1;
        end

        // ── Test 2: BRANCH to branch 3 ───────────────────────────────────
        $display("[Test 2] BRANCH to branch 3");
        run_op(3'b001, 4'd3, 4'd0, 32'h00000000, w);
        $display("  done_seen after %0d cycles, busy=%0b debug=%h", w, busy, debug);
        if (w > 0 && !busy) begin
            $display("  PASS — done pulsed, engine returned to IDLE");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL — done never asserted (w=%0d, busy=%0b)", w, busy);
            fail_count = fail_count + 1;
        end

        // ── Test 3: CHECKOUT back to branch 0 ────────────────────────────
        $display("[Test 3] CHECKOUT back to branch 0");
        run_op(3'b010, 4'd0, 4'd0, 32'h00000000, w);
        $display("  done_seen after %0d cycles, busy=%0b debug=%h", w, busy, debug);
        if (w > 0 && !busy) begin
            $display("  PASS — done pulsed, engine returned to IDLE");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL — done never asserted (w=%0d, busy=%0b)", w, busy);
            fail_count = fail_count + 1;
        end

        // ── Test 4: PUSH branch 0 to remote ──────────────────────────────
        $display("[Test 4] PUSH branch 0");
        run_op(3'b100, 4'd0, 4'd0, 32'h00000000, w);
        $display("  done_seen after %0d cycles, busy=%0b debug=%h", w, busy, debug);
        if (w > 0 && !busy) begin
            $display("  PASS — done pulsed, engine returned to IDLE");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL — done never asserted (w=%0d, busy=%0b)", w, busy);
            fail_count = fail_count + 1;
        end

        // ── Test 5: LOG_PEEK (should be safe on empty FIFO) ──────────────
        $display("[Test 5] LOG_PEEK");
        run_op(3'b101, 4'd0, 4'd0, 32'h00000000, w);
        $display("  done_seen after %0d cycles, busy=%0b debug=%h", w, busy, debug);
        if (w > 0 && !busy) begin
            $display("  PASS — done pulsed, engine returned to IDLE");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL — done never asserted (w=%0d, busy=%0b)", w, busy);
            fail_count = fail_count + 1;
        end

        // ── Summary ──────────────────────────────────────────────────────
        $display("");
        $display("══════════════════════════════════════");
        $display("qvc_engine Smoke Test Summary");
        $display("  Pass: %0d", pass_count);
        $display("  Fail: %0d", fail_count);
        $display("══════════════════════════════════════");
        if (fail_count != 0) $fatal;
        $finish;
    end
endmodule
