// tb_qsyn_decode.v — v4.0 QSYN 协同族的解码面单元测试
//
// 直接例化 qis_decoder, 逐条验证:
//   1. 10 个 QSYN 子码都译出 is_qsyn=1 且 qsyn_op 正确, 且 is_illegal=0
//   2. 未定义子码 (0x7F) 与保留的 QSYN_PAGE_EXT (0xFF) 必须 is_illegal=1
//      —— 与 v3.4 白名单原则一致: 未定义子码绝不能静默发射成保留字节
//   3. 回归: OP_NOP / OP_HLT 的译码不受 v4 改动影响
//
// 字格式: [0xF4][qsyn_op][rs][rd]  → inst_word[23:16] 是子码
`timescale 1ns/1ps
`include "qis_pkg.vh"

module tb_qsyn_decode;

    reg  [7:0]              opcode = 8'h00;
    reg  [`QIS_GPR_W-1:0]   inst_word = 32'h0000_0000;

    wire [3:0]  family;
    wire [5:0]  alu_op;
    wire [5:0]  latency;
    wire        is_sys, is_halt, is_barrier;
    wire        uses_psi, uses_acc, is_complex;
    wire        is_branch, is_load, is_store, no_alu_wb;
    wire        is_illegal, is_sec;
    wire [2:0]  sec_op;
    wire        is_hybrid;
    wire [2:0]  hyb_op;
    wire        is_qext;  wire [3:0] qext_op;
    wire        is_wopx;  wire [1:0] wopx_op;
    wire        is_ewop;  wire [1:0] ewop_op;
    wire        is_mopx;  wire [1:0] mopx_op;
    wire        is_v4, is_qsyn; wire [3:0] qsyn_op;

    qis_decoder u_d (
        .opcode(opcode), .inst_word(inst_word),
        .family(family), .alu_op(alu_op), .latency(latency),
        .is_sys(is_sys), .is_halt(is_halt), .is_barrier(is_barrier),
        .uses_psi(uses_psi), .uses_acc(uses_acc), .is_complex(is_complex),
        .is_branch(is_branch), .is_load(is_load), .is_store(is_store),
        .no_alu_wb(no_alu_wb), .is_illegal(is_illegal),
        .is_sec(is_sec), .sec_op(sec_op),
        .is_hybrid(is_hybrid), .hyb_op(hyb_op),
        .is_qext(is_qext), .qext_op(qext_op),
        .is_wopx(is_wopx), .wopx_op(wopx_op),
        .is_ewop(is_ewop), .ewop_op(ewop_op),
        .is_mopx(is_mopx), .mopx_op(mopx_op),
        .is_v4(is_v4), .is_qsyn(is_qsyn), .qsyn_op(qsyn_op)
    );

    integer n_bad = 0;

    reg [7:0] qsyn_codes [0:9];
    integer   k;

    initial begin
        qsyn_codes[0] = `QSYN_QMEASZ_B;
        qsyn_codes[1] = `QSYN_QMOV_Q2X;
        qsyn_codes[2] = `QSYN_QMOV_X2Q;
        qsyn_codes[3] = `QSYN_QEPR_ALLOC;
        qsyn_codes[4] = `QSYN_QEPR_FREE;
        qsyn_codes[5] = `QSYN_QEPR_CX;
        qsyn_codes[6] = `QSYN_QCSR_RD;
        qsyn_codes[7] = `QSYN_QCSR_WR;
        qsyn_codes[8] = `QSYN_QDELEG;
        qsyn_codes[9] = `QSYN_QRECV;
    end

    initial begin
        $dumpfile("tb_qsyn_decode.vcd");
        $dumpvars(0, tb_qsyn_decode);

        // ── 1. 十个 QSYN 子码 ──
        for (k = 0; k < 10; k = k + 1) begin
            opcode    = `OP_V4_PREFIX;
            inst_word = {`OP_V4_PREFIX, qsyn_codes[k], 8'h00, 8'h00};
            #1;
            if (!(is_v4 === 1'b1 && is_qsyn === 1'b1 && is_illegal === 1'b0)) begin
                $display("[FAIL] 子码 %0d (0x%02h): is_v4=%b is_qsyn=%b is_illegal=%b",
                         k, qsyn_codes[k], is_v4, is_qsyn, is_illegal);
                n_bad = n_bad + 1;
            end
            if (qsyn_op !== k[3:0]) begin
                $display("[FAIL] 子码 %0d (0x%02h): qsyn_op=%0d 期望 %0d",
                         k, qsyn_codes[k], qsyn_op, k[3:0]);
                n_bad = n_bad + 1;
            end
            if (alu_op !== 4'hF) begin
                $display("[FAIL] 子码 %0d: alu_op=%0h 期望 4'hF (无 ALU 写路径)", k, alu_op);
                n_bad = n_bad + 1;
            end
        end
        $display("[INFO] 10 个 QSYN 子码解码检查完成");

        // ── 2. 未定义子码必须非法 ──
        opcode = `OP_V4_PREFIX; inst_word = {`OP_V4_PREFIX, 8'h7F, 8'h00, 8'h00}; #1;
        if (is_illegal !== 1'b1) begin
            $display("[FAIL] 未定义子码 0x7F 未被判非法 (is_illegal=%b)", is_illegal);
            n_bad = n_bad + 1;
        end

        // ── 3. 保留的 QSYN_PAGE_EXT 必须非法 ──
        opcode = `OP_V4_PREFIX; inst_word = {`OP_V4_PREFIX, `QSYN_PAGE_EXT, 8'h00, 8'h00}; #1;
        if (is_illegal !== 1'b1) begin
            $display("[FAIL] QSYN_PAGE_EXT (0xFF) 未被判非法 (is_illegal=%b)", is_illegal);
            n_bad = n_bad + 1;
        end

        // ── 4. 回归: 既有指令不受影响 ──
        opcode = `OP_NOP; inst_word = {`OP_NOP, 24'h000000}; #1;
        if (!(is_illegal === 1'b0 && is_v4 === 1'b0 && is_qsyn === 1'b0)) begin
            $display("[FAIL] OP_NOP 回归失败: is_illegal=%b is_v4=%b is_qsyn=%b",
                     is_illegal, is_v4, is_qsyn);
            n_bad = n_bad + 1;
        end
        opcode = `OP_HLT; inst_word = {`OP_HLT, 24'h000000}; #1;
        if (!(is_halt === 1'b1 && is_illegal === 1'b0)) begin
            $display("[FAIL] OP_HLT 回归失败: is_halt=%b is_illegal=%b", is_halt, is_illegal);
            n_bad = n_bad + 1;
        end

        #1;
        if (n_bad == 0)
            $display("[PASS] QSYN v4.0 解码面全部通过 (10 子码 + 2 非法 + 2 回归)");
        else
            $display("[FAIL] QSYN v4.0 解码面共 %0d 处错误", n_bad);
        $finish;
    end

endmodule
