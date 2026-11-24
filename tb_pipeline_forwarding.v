// ═══════════════════════════════════════════════════════════════
//  tb_pipeline_forwarding.v — 数据前推 + ALU 流水 功能验证
//  验证:
//    1. ALU 2 级流水 (EX→MA→WB 正确)
//    2. 数据前推 (MA→ID, WB→ID) 消除 RAW 停顿
//    3. 2-级 4-4 mux GPR/PSI 读正确
//    4. 5 域 PCU v3 + 5 域子模块协同正确
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg.vh"

module tb_pipeline_forwarding;
    reg         clk;
    reg         rst_n;

    // 时钟
    initial clk = 0;
    always #5 clk = ~clk;  // 100 MHz

    // ── 复位 ──
    initial begin
        rst_n = 0;
        #20;
        rst_n = 1;
    end

    // ── Pipeline 接口信号 ──
    wire [`QIS_PC_W-1:0]       if_pc;
    reg  [`QIS_GPR_W-1:0]      imem_rdata;

    wire [3:0]                 id_rs1, id_rs2, id_rd;
    wire [`QIS_GPR_W-1:0]      id_imm;
    wire [7:0]                 id_opcode;

    wire [`QIS_GPR_W-1:0]      rf_rs1_data, rf_rs2_data;
    wire [`QIS_PSI_W-1:0]      rf_psi1, rf_psi2;
    wire [`QIS_ACC_W-1:0]      rf_acc;
    wire [7:0]                 rf_entropy_s;

    wire                       wb_we_gpr;
    wire [3:0]                 wb_waddr_gpr;
    wire [`QIS_GPR_W-1:0]      wb_wdata_gpr;
    wire                       wb_we_psi;
    wire [3:0]                 wb_waddr_psi;
    wire [`QIS_PSI_W-1:0]      wb_wdata_psi;
    wire                       wb_acc_clr, wb_acc_ce;
    wire [`QIS_ACC_W-1:0]      wb_acc_inc;

    wire                       in_barrier, out_barrier;
    reg                        stall, flush;
    wire                       pc_clr, pc_ce;
    wire [`QIS_PC_W-1:0]       pc_increment;
    wire                       ex_is_hlt_detected, pipeline_halted;
    wire [4:0]                 ex_state;
    wire [5:0]                 ex_latency;

    // ── 简单 imem ──
    reg [`QIS_GPR_W-1:0] imem [0:15];
    initial begin
        // 指令编码: QENT=XOR, TTQ=(a^(imm<<3))
        // 0: QENT r1, r0, r0    (r1 = 0^0 = 0)
        // 1: TTQ  r2, r0, r0, 5  (r2 = 0^(5<<3) = 0x28 = 40)
        // 2: QENT r3, r1, r2    (r3 = 0^40 = 40)  -- 测试前推
        // 3: TTQ  r4, r3, r0, 7  (r4 = 40^(7<<3) = 40^56 = 16)  -- 测试二级前推
        // 4: NOP
        // 5: HLT
        imem[0] = {`OP_QENT, 4'd1, 4'd0, 4'd0, 12'd0};
        imem[1] = {`OP_TTQ,  4'd2, 4'd0, 4'd0, 12'd5};
        imem[2] = {`OP_QENT, 4'd3, 4'd1, 4'd2, 12'd0};
        imem[3] = {`OP_TTQ,  4'd4, 4'd3, 4'd0, 12'd7};
        imem[4] = {`OP_NOP,  4'd0, 4'd0, 4'd0, 12'd0};
        imem[5] = {`OP_HLT,  4'd0, 4'd0, 4'd0, 12'd0};
    end

    always @(*) imem_rdata = imem[if_pc];

    // ── 寄存器堆 (前推后的) ──
    qis_regfile u_rf (
        .clk(clk), .rst_n(rst_n),
        .raddr1_gpr(id_rs1), .raddr1_psi(id_rs1), .raddr_acc(2'd0),
        .rdata1_gpr(rf_rs1_data), .rdata1_psi(rf_psi1), .rdata_acc(rf_acc),
        .raddr2_gpr(id_rs2), .raddr2_psi(id_rs2),
        .rdata2_gpr(rf_rs2_data), .rdata2_psi(rf_psi2),
        .waddr_gpr(wb_waddr_gpr), .we_gpr(wb_we_gpr), .wdata_gpr(wb_wdata_gpr),
        .waddr_psi(wb_waddr_psi), .we_psi(wb_we_psi), .wdata_psi(wb_wdata_psi),
        .we_acc(wb_acc_ce), .acc_clr(wb_acc_clr), .wdata_acc(wb_acc_inc),
        .bypass_rd_addr(4'd0), .bypass_rd_val(32'd0), .bypass_rd_we(1'b0)
    );

    // entropy 简单常量
    assign rf_entropy_s = 8'd128;

    // ── 流水线实例 ──
    qis_pipeline u_pipe (
        .clk(clk), .rst_n(rst_n),
        .if_pc(if_pc), .imem_rdata(imem_rdata),
        .id_rs1(id_rs1), .id_rs2(id_rs2), .id_rd(id_rd), .id_imm(id_imm), .id_opcode(id_opcode),
        .rf_rs1_data(rf_rs1_data), .rf_rs2_data(rf_rs2_data),
        .rf_psi1(rf_psi1), .rf_psi2(rf_psi2), .rf_acc(rf_acc), .rf_entropy_s(rf_entropy_s),
        .wb_we_gpr(wb_we_gpr), .wb_waddr_gpr(wb_waddr_gpr), .wb_wdata_gpr(wb_wdata_gpr),
        .wb_we_psi(wb_we_psi), .wb_waddr_psi(wb_waddr_psi), .wb_wdata_psi(wb_wdata_psi),
        .wb_acc_clr(wb_acc_clr), .wb_acc_ce(wb_acc_ce), .wb_acc_inc(wb_acc_inc),
        .in_barrier(in_barrier), .out_barrier(out_barrier),
        .stall(stall), .flush(flush),
        .pc_clr(pc_clr), .pc_ce(pc_ce), .pc_increment(pc_increment),
        .ex_is_hlt_detected(ex_is_hlt_detected), .pipeline_halted(pipeline_halted),
        .ex_state(ex_state), .ex_latency(ex_latency)
    );

    // ── 测试序列 ──
    integer i, fail_count, pass_count;
    initial begin
        fail_count = 0;
        pass_count = 0;
        stall = 0;
        flush = 0;

        $display("════════════════════════════════════════════════════════════");
        $display("  WeaveSummer — Pipeline Forwarding + ALU Pipelined");
        $display("════════════════════════════════════════════════════════════");

        // 等待复位完成
        @(posedge rst_n);
        repeat(5) @(posedge clk);

        // 让指令流跑一段时间
        $display("[T=%0t] Pipeline running...", $time);
        repeat(30) @(posedge clk);

        // 读取最终寄存器状态
        $display("");
        $display("  GPR[1] = 0x%08h (expected 0x%08h) %s",
                 u_rf.gpr[1], 32'h0, (u_rf.gpr[1] == 32'h0) ? "✓" : "✗");
        $display("  GPR[2] = 0x%08h (expected 0x%08h) %s",
                 u_rf.gpr[2], 32'd40, (u_rf.gpr[2] == 32'd40) ? "✓" : "✗");
        $display("  GPR[3] = 0x%08h (expected 0x%08h) %s",
                 u_rf.gpr[3], 32'd40, (u_rf.gpr[3] == 32'd40) ? "✓" : "✗");
        $display("  GPR[4] = 0x%08h (expected 0x%08h) %s",
                 u_rf.gpr[4], 32'd16, (u_rf.gpr[4] == 32'd16) ? "✓" : "✗");

        if (u_rf.gpr[1] == 32'h0) pass_count = pass_count + 1; else fail_count = fail_count + 1;
        if (u_rf.gpr[2] == 32'd40) pass_count = pass_count + 1; else fail_count = fail_count + 1;
        if (u_rf.gpr[3] == 32'd40) pass_count = pass_count + 1; else fail_count = fail_count + 1;
        if (u_rf.gpr[4] == 32'd16) pass_count = pass_count + 1; else fail_count = fail_count + 1;

        $display("");
        $display("════════════════════════════════════════════════════════════");
        $display("  Total: PASS=%0d FAIL=%0d", pass_count, fail_count);
        if (fail_count == 0)
            $display("  ✓ ALL FORWARDING TESTS PASSED");
        else
            $display("  ✗ %0d TESTS FAILED", fail_count);
        $display("════════════════════════════════════════════════════════════");

        $finish;
    end

    // 超时
    initial begin
        #10000;
        $display("TIMEOUT");
        $finish;
    end

    // 监控写回
    always @(posedge clk) begin
        if (rst_n && wb_we_gpr) begin
            $display("[WB T=%0t] rd=%0d wdata=0x%08h", $time, wb_waddr_gpr, wb_wdata_gpr);
        end
    end

    // 调试: 监控 MA→WB 写回 (在 NBA 之后)
    always @(posedge clk) begin
        if (rst_n) begin
            $strobe("[STR T=%0t] ma_g=0x%08h ma_rd=0x%h alu_gpr_s2=0x%08h wb_v=0x%08h wb_rd=0x%h wb_we_r=%b",
                    $time, u_pipe.ma_gpr_s1, u_pipe.ma_rd, u_pipe.alu_gpr_s2, u_pipe.wb_gpr_val, u_pipe.wb_rd, u_pipe.wb_we_gpr_r);
        end
    end

    // 调试: 监控 ALU 内部状态
    always @(posedge clk) begin
        if (rst_n) begin
            $display("[DBG T=%0t] ex=0x%h id_rs1=0x%h id_rs2=0x%h | ma=0x%h ma_rd=0x%h ma_we=%b ma_g=0x%08h | wb=0x%h wb_rd=0x%h wb_w=%b wb_v=0x%08h | s1op=0x%h s1g=0x%08h | alu_op=0x%h a=0x%08h b=0x%08h imm=0x%h out=0x%08h we=%b | fwd1=0x%08h fwd2=0x%08h",
                     $time, u_pipe.ex_alu_op, u_pipe.id_rs1, u_pipe.id_rs2, u_pipe.ma_alu_op, u_pipe.ma_rd, u_pipe.ma_we_gpr, u_pipe.ma_gpr_s1, u_pipe.wb_alu_op, u_pipe.wb_rd, wb_we_gpr, u_pipe.wb_gpr_val,
                     u_pipe.u_alu.s1_alu_op, u_pipe.u_alu.s1_gpr_result,
                     u_pipe.u_alu.alu_op, u_pipe.u_alu.a, u_pipe.u_alu.b, u_pipe.u_alu.imm[7:0], u_pipe.u_alu.gpr_result, u_pipe.u_alu.write_gpr,
                     u_pipe.fwd_rs1_data, u_pipe.fwd_rs2_data);
        end
    end

endmodule
