// ═══════════════════════════════════════════════════════════════
//  qis_top.v — QIS 核顶层
//  ── GOLDEN FIX D4 (2026-09-04) ── 屏障计数语义收敛:
//    out_barrier 现仅由"真实译码 BARRIER 在 EX 执行"触发 (pipeline 侧 ex_is_barrier, 见
//    qis_pipeline.v); 本层 all_arrived+global_bc 计数相应只对 executed-BARRIER 累加, 并在
//    halt 后冻结 (不再无界递增). 范围说明: 计数 = 全 PCU all-arrived 完成次数; 在全部演示/验证
//    框架 (各 PCU 载入相同程序、锁步执行) 下等于每 PCU executed-BARRIER 数, 与 golden (qslc sim
//    per-PCU 顺序计数) 一致; 单 PCU 核心语义以 per-PCU executed 计数为准. qis_barrier.v
//    (多 PCU stall-until-arrive 控制器) 未例化 (最小改动优先): 全同步会合/stall 语义为范围外
//    架构决策, 见 anchor8/pack_d4 报告. D4 原件备份: anchor8/originals_backup_d4/qis_top.v
//  集成: QIS_PCU_N 个 PCU + 屏障控制器 + 顶层接口
//  兼容 qis_debugger.py 的内存映射:
//    - PCU 0: PC=0x00..0x3F (64 条指令)
//    - PCU 1: PC=0x40..0x7F
//    - ...
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_top (
    input  wire                       clk,
    input  wire                       rst_n,

    // 程序装载接口 (从 SPI/UART 接收 .qis2 二进制)
    input  wire                       prog_we,
    input  wire [7:0]                 prog_addr,
    input  wire [`QIS_GPR_W-1:0]      prog_wdata,
    input  wire [3:0]                 prog_pcu_id,  // 目标 PCU (0..QIS_PCU_N-1)

    // 屏障到达信号 (每个 PCU 1 bit)
    output wire [`QIS_PCU_N-1:0]      barrier_arrived,
    input  wire [`QIS_BC_W-1:0]       barrier_cnt,

    // 调试: 寄存器访问 (只读)
    input  wire [3:0]                 dbg_pcu_id,
    input  wire [3:0]                 dbg_reg_id,
    output wire [`QIS_GPR_W-1:0]      dbg_reg_val,
    output wire [`QIS_PSI_W-1:0]      dbg_psi_val,
    output wire [`QIS_ACC_W-1:0]      dbg_acc_val,
    output wire [`QIS_PC_W-1:0]       dbg_pc_val,
    output wire [`QIS_PC_W-1:0]       dbg_hlt_pc,
    output wire                       dbg_halted,

    // 顶层状态
    output wire                       halted
);

    // ── PCU 实例化 ──
    wire [`QIS_GPR_W*16-1:0] gpr_dumps [`QIS_PCU_N-1:0];
    wire [`QIS_PSI_W*32-1:0] psi_dumps [`QIS_PCU_N-1:0];   // GOLDEN D6-ALIGN: 512b {im[511:256], re[255:0]}
    wire [`QIS_ACC_W-1:0]    acc_outs  [`QIS_PCU_N-1:0];
    wire [`QIS_PC_W-1:0]     pc_outs   [`QIS_PCU_N-1:0];
    wire [`QIS_PC_W-1:0]     hlt_pc_outs [`QIS_PCU_N-1:0];
    wire                     pcu_barrier_outs [`QIS_PCU_N-1:0];
    wire                     pcu_halted [`QIS_PCU_N-1:0];

    genvar pi;
    generate
        for (pi = 0; pi < `QIS_PCU_N; pi = pi + 1) begin: pcu_array
            wire sram_we;
            wire [`QIS_PC_W-1:0] sram_addr;
            wire [`QIS_GPR_W-1:0] sram_wdata;
            wire [`QIS_GPR_W-1:0] sram_rdata;

            // 程序装载多路复用
            assign sram_we    = (prog_we && prog_pcu_id == pi);
            assign sram_addr  = prog_addr;
            assign sram_wdata = prog_wdata;

            qis_pcu u_pcu (
                .clk             (clk),
                .rst_n           (rst_n),
                .pcu_active      (1'b1),
                .sram_we         (sram_we),
                .sram_waddr      (sram_addr),
                .sram_wdata      (sram_wdata),
                .sram_rdata      (sram_rdata),
                .out_barrier     (pcu_barrier_outs[pi]),
                .pcu_arrived_mask(barrier_arrived),
                .stall_in        (1'b0),
                .pcu_halted      (pcu_halted[pi]),
                .gpr_dump        (gpr_dumps[pi]),
                .psi_dump        (psi_dumps[pi]),
                .acc_out         (acc_outs[pi]),
                .pc_out          (pc_outs[pi]),
                  .hlt_pc_out      (hlt_pc_outs[pi])
            );
        end
    endgenerate

    // ── 屏障信号: 收集所有 PCU 的 barrier_out ──
    genvar bpi;
    generate
        for (bpi = 0; bpi < `QIS_PCU_N; bpi = bpi + 1) begin: barrier_arr
            assign barrier_arrived[bpi] = pcu_barrier_outs[bpi];
        end
    endgenerate

    // ── 屏障计数器 (全局) — GOLDEN FIX D4 ──
    // all_arrived: 各 PCU out_barrier (仅真实 executed-BARRIER 触发) 同拍到达.
    // 仅 all_arrived 且未 halt 时 +1 → 计数 = executed-BARRIER all-arrived 完成数, halt 后冻结.
    reg [`QIS_BC_W-1:0] global_bc;
    wire all_arrived = (barrier_arrived == {`QIS_PCU_N{1'b1}}) && (barrier_arrived != 0);
    always @(posedge clk) begin
        if (rst_n == 1'b0) global_bc <= 0;
        else if (all_arrived && !pcu_halted[0]) global_bc <= global_bc + 1;
    end

    // ── 调试多路复用 ──
    assign dbg_reg_val = gpr_dumps[dbg_pcu_id][dbg_reg_id*`QIS_GPR_W +: `QIS_GPR_W];
    // GOLDEN D6-ALIGN: 512b layout {im[511:256], re[255:0]}; debug slice = re of lane dbg_reg_id
    assign dbg_psi_val = psi_dumps[dbg_pcu_id][dbg_reg_id*`QIS_PSI_W +: `QIS_PSI_W];
    assign dbg_acc_val = acc_outs[dbg_pcu_id];
    assign dbg_pc_val  = pc_outs[dbg_pcu_id];
    assign dbg_hlt_pc  = hlt_pc_outs[dbg_pcu_id];
    assign dbg_halted  = pcu_halted[0];
    assign halted      = pcu_halted[0];

    // 屏蔽未用信号
    assign barrier_cnt = global_bc;

endmodule
