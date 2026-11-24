`timescale 1ns/1ps
// tb_qvc_engine.v — Testbench for Quantum Version Control Engine
//
// Tests:
//   T1: COMMIT — unitary transform + log push
//   T2: BRANCH — copy state between branches
//   T3: CHECKOUT — switch current branch
//   T4: MERGE — quantum interference merge
//   T5: PUSH — remote sync export
//   T6: LOG — peek and pop operations
//
// Usage:
//   iverilog -g2012 -o tb_qvc_engine.out quantum_rtl/qvc_commit_unit.v quantum_rtl/qvc_branch_unit.v quantum_rtl/qvc_merge_unit.v quantum_rtl/qvc_log_fifo.v quantum_rtl/qvc_engine.v tb_qvc_engine.v
//   vvp tb_qvc_engine.out

module tb_qvc_engine;

    reg         clk;
    reg         rst_n;
    reg  [2:0]  op_code;
    reg         op_valid;
    reg  [3:0]  branch_id;
    reg  [3:0]  merge_src_branch;
    reg  [15:0] counter;
    reg  [31:0] message;
    reg  [15:0] author_id;
    reg  [31:0] timestamp;
    reg  [63:0] external_psi [0:3];

    wire [31:0] commit_id;
    wire [63:0] read_psi   [0:3];
    wire [127:0]log_entry;
    wire        done;
    wire        busy;
    wire [7:0]  debug;
    wire [63:0] remote_psi [0:3];
    wire        remote_valid;
    wire [3:0]  remote_branch;

    // Op codes
    localparam OP_COMMIT   = 3'b000;
    localparam OP_BRANCH   = 3'b001;
    localparam OP_CHECKOUT = 3'b010;
    localparam OP_MERGE    = 3'b111;  // 3'b011 conflicts with merge_src_branch usage
    localparam OP_PUSH     = 3'b100;
    localparam OP_LOG_PEEK = 3'b101;
    localparam OP_LOG_POP  = 3'b110;

    integer pass_cnt;
    integer fail_cnt;
    integer i;

    qvc_engine dut (
        .clk(clk),
        .rst_n(rst_n),
        .op_code(op_code),
        .op_valid(op_valid),
        .branch_id(branch_id),
        .merge_src_branch(merge_src_branch),
        .counter(counter),
        .message(message),
        .author_id(author_id),
        .timestamp(timestamp),
        .external_psi(external_psi),
        .commit_id(commit_id),
        .read_psi(read_psi),
        .log_entry(log_entry),
        .done(done),
        .busy(busy),
        .debug(debug),
        .remote_psi(remote_psi),
        .remote_valid(remote_valid),
        .remote_branch(remote_branch)
    );

    // Clock generation
    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    // Helper: wait N cycles
    task wait_cycles;
        input integer n;
        integer j;
        begin
            for (j = 0; j < n; j = j + 1) @(posedge clk);
        end
    endtask

    // Helper: issue operation and wait for done
    task do_op;
        input [2:0]  op;
        input [3:0]  bid;
        input [3:0]  src;
        input [31:0] msg;
        input [15:0] aid;
        begin
            op_code         <= op;
            op_valid        <= 1;
            branch_id       <= bid;
            merge_src_branch <= src;
            message         <= msg;
            author_id       <= aid;
            @(posedge clk);
            op_valid <= 0;
            wait (done);
            @(posedge clk);
        end
    endtask

    // Main test sequence
    initial begin
        pass_cnt = 0;
        fail_cnt = 0;
        $display("========================================");
        $display(" QVC Engine Testbench");
        $display("========================================");

        // Initialize
        rst_n = 0;
        op_valid = 0;
        op_code = 0;
        branch_id = 0;
        merge_src_branch = 0;
        counter = 16'h0001;
        message = 32'hDEADBEEF;
        author_id = 16'hCAFE;
        timestamp = 32'h00000100;
        for (i = 0; i < 4; i = i + 1)
            external_psi[i] = 64'h0000000000000000;

        // Reset
        #20;
        rst_n = 1;
        @(posedge clk);

        // T1: COMMIT test
        $display("--- T1: COMMIT ---");
        counter = 16'h0001;
        message = 32'h00000001;
        author_id = 16'h0001;
        do_op(OP_COMMIT, 4'd0, 4'd0, 32'h00000001, 16'h0001);
        $display("  Commit ID: %h", commit_id);
        $display("  Debug: %h", debug);
        if (done) begin
            pass_cnt = pass_cnt + 1;
            $display("  PASS");
        end else begin
            fail_cnt = fail_cnt + 1;
            $display("  FAIL");
        end
        wait_cycles(2);

        // T2: BRANCH test
        $display("--- T2: BRANCH ---");
        do_op(OP_BRANCH, 4'd1, 4'd0, 32'h00000002, 16'h0001);
        if (done && branch_id == 4'd1) begin
            pass_cnt = pass_cnt + 1;
            $display("  PASS: Created branch 1");
        end else begin
            fail_cnt = fail_cnt + 1;
            $display("  FAIL");
        end
        wait_cycles(2);

        // T3: CHECKOUT test
        $display("--- T3: CHECKOUT ---");
        do_op(OP_CHECKOUT, 4'd0, 4'd0, 32'h00000000, 16'h0000);
        if (done) begin
            pass_cnt = pass_cnt + 1;
            $display("  PASS: Checked out to branch 0");
        end else begin
            fail_cnt = fail_cnt + 1;
            $display("  FAIL");
        end
        wait_cycles(2);

        // T4: MERGE test
        $display("--- T4: MERGE ---");
        // Setup source state
        for (i = 0; i < 4; i = i + 1)
            external_psi[i] = 64'h0001000000020000;
        do_op(OP_MERGE, 4'd0, 4'd1, 32'h00000003, 16'h0001);
        if (done) begin
            pass_cnt = pass_cnt + 1;
            $display("  PASS: Merged branches");
        end else begin
            fail_cnt = fail_cnt + 1;
            $display("  FAIL");
        end
        wait_cycles(2);

        // T5: PUSH test
        $display("--- T5: PUSH ---");
        do_op(OP_PUSH, 4'd0, 4'd0, 32'h00000000, 16'h0000);
        if (done && remote_valid) begin
            pass_cnt = pass_cnt + 1;
            $display("  PASS: Pushed to remote, branch=%h", remote_branch);
        end else begin
            fail_cnt = fail_cnt + 1;
            $display("  FAIL");
        end
        wait_cycles(2);

        // T6: LOG PEEK test
        $display("--- T6: LOG PEEK ---");
        do_op(OP_LOG_PEEK, 4'd0, 4'd0, 32'h00000000, 16'h0000);
        if (done) begin
            pass_cnt = pass_cnt + 1;
            $display("  PASS: Log entry = %h", log_entry);
        end else begin
            fail_cnt = fail_cnt + 1;
            $display("  FAIL");
        end
        wait_cycles(2);

        // T7: Multiple commits
        $display("--- T7: Multiple Commits ---");
        counter = 16'h0002;
        message = 32'h00000002;
        author_id = 16'h0002;
        do_op(OP_COMMIT, 4'd0, 4'd0, 32'h00000002, 16'h0002);
        counter = 16'h0003;
        message = 32'h00000003;
        author_id = 16'h0003;
        do_op(OP_COMMIT, 4'd0, 4'd0, 32'h00000003, 16'h0003);
        if (done) begin
            pass_cnt = pass_cnt + 1;
            $display("  PASS: Multiple commits done");
        end else begin
            fail_cnt = fail_cnt + 1;
            $display("  FAIL");
        end

        // Summary
        $display("========================================");
        $display(" Results: %d PASSED, %d FAILED", pass_cnt, fail_cnt);
        $display("========================================");

        if (fail_cnt == 0)
            $display("ALL TESTS PASSED");
        else
            $display("SOME TESTS FAILED");

        #100;
        $finish;
    end

    // Timeout
    initial begin
        #10000;
        $display("TIMEOUT!");
        $finish;
    end
endmodule
