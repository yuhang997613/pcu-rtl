// tb_qsyn_v4.v — 验证 v4.0 QSYN 指令 ([0xF4][qsyn_op][rs][rd] + imm32, 8B)
// 在 IF 阶段确实 PC+2
//
// 背景: QSYN 是 8B 变长指令, 与 EWOP 同一取指机制。若 qis_pipeline 的 IF
//   仍按 4B 取指 (PC+1), 第 2 个字 (imm32) 会被当成下一条指令译码 ——
//   那是"看起来跑通了但语义全错"的故障, 扫描器查不出, 只能靠 PC 轨迹实测。
//
// 判据: 程序
//   word0 = 0xF4010000 (QSYN QMOV_Q2X, 8B → 占 word0+word1)
//   word1 = 0x00000000 (imm32 载荷字, 必须被跳过, 不得当作指令执行)
//   word2 = 0xF1000000 (NOP)
//   word3 = 0xFF000000 (HLT)
// 期望 PC 轨迹含 0 → 2 (跳过 1) → 3; 若出现 PC=1 即判定失败。
`timescale 1ns/1ps
`include "qis_pkg.vh"

module tb_qsyn_v4;

    reg clk = 0;
    reg rst_n = 0;

    reg                    prog_we = 0;
    reg  [7:0]             prog_addr = 0;
    reg  [`QIS_GPR_W-1:0]  prog_wdata = 0;
    reg  [3:0]             prog_pcu_id = 0;

    wire [`QIS_PCU_N-1:0] barrier_arrived;
    wire [7:0]             barrier_cnt;
    wire [`QIS_GPR_W-1:0]  dbg_reg_val;
    wire [15:0]            dbg_psi_val;
    wire [63:0]            dbg_acc_val;
    wire [15:0]            dbg_pc_val;
    wire                   dbg_halted;
    wire                   halted;

    qis_top u_dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .prog_we        (prog_we),
        .prog_addr      (prog_addr),
        .prog_wdata     (prog_wdata),
        .prog_pcu_id    (prog_pcu_id),
        .barrier_arrived(barrier_arrived),
        .barrier_cnt    (barrier_cnt),
        .dbg_pcu_id     (4'd0),
        .dbg_reg_id     (4'd0),
        .dbg_reg_val    (dbg_reg_val),
        .dbg_psi_val    (dbg_psi_val),
        .dbg_acc_val    (dbg_acc_val),
        .dbg_pc_val     (dbg_pc_val),
        .dbg_halted     (dbg_halted),
        .halted         (halted)
    );

    always #5 clk = ~clk;

    integer i;
    integer cycle_count = 0;
    integer n_bad = 0;
    reg [15:0] prev_pc;
    reg        prev_valid = 0;

    // 程序: {QSYN QMOV_Q2X, imm32 载荷, NOP, HLT}
    reg [31:0] prog [0:3];
    initial begin
        prog[0] = {`OP_V4_PREFIX, `QSYN_QMOV_Q2X, 8'h00, 8'h00};
        prog[1] = 32'h0000_0000;          // 必须被跳过
        prog[2] = {`OP_NOP,       24'h000000};
        prog[3] = {`OP_HLT,       24'h000000};
    end

    // PC 轨迹采样: 每次 PC 变化打印; 出现 PC==1 即报错
    always @(posedge clk) begin
        if (rst_n) begin
            cycle_count <= cycle_count + 1;
            if (!prev_valid || dbg_pc_val !== prev_pc) begin
                $display("[PC] t=%0t pc=0x%02h", $time, dbg_pc_val);
                if (dbg_pc_val === 16'h0001) begin
                    $display("[FAIL] PC 到达 0x01 —— QSYN 的第 2 个字被当成指令取指, PC+2 未生效");
                    n_bad = n_bad + 1;
                end
                prev_pc    <= dbg_pc_val;
                prev_valid <= 1'b1;
            end
        end
        if (cycle_count > 400) begin
            $display("[TIMEOUT] 未在 400 周期内停机, pc=0x%02h halted=%b", dbg_pc_val, halted);
            $finish;
        end
    end

    initial begin
        $dumpfile("tb_qsyn_v4.vcd");
        $dumpvars(0, tb_qsyn_v4);
        rst_n = 0; prog_we = 0; prog_addr = 0; prog_wdata = 0; prog_pcu_id = 0;
        #20;
        for (i = 0; i < 4; i = i + 1) begin
            @(posedge clk);
            prog_we    <= 1;
            prog_addr  <= i[7:0];
            prog_wdata <= prog[i];
            @(posedge clk);
            prog_we    <= 0;
        end
        #20;
        rst_n = 1;
        $display("[RTL] QSYN v4.0 变长取指测试开始 (期望 PC 轨迹 0 -> 2 -> 3, 不得出现 1)");
        wait (halted);
        #10;
        if (n_bad == 0)
            $display("[PASS] QSYN 8B 变长取指正确: PC 跳过第 2 个字, halted=%b cycles=%0d",
                     halted, cycle_count);
        else
            $display("[FAIL] 发现 %0d 次错误取指", n_bad);
        $finish;
    end

endmodule
