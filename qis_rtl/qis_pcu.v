// ═══════════════════════════════════════════════════════════════
//  qis_pcu.v — 单 PCU (含 32×32-bit 指令存储)  [P1 最小版]
//
//  ⚠️  DEPRECATED (2026-08-09 收口)
//  ─────────────────────────────────────────
//  本文件为 P1 最小验证版, 已被 qis_pcu_v2.v (P2 SSOT) 完全替代.
//  保留仅用于历史回归 (tb_qis.v). 新代码请使用:
//    - qis_pcu_v2.v : P2 基准 SSOT (4 CU + 64KB eMRAM + 5 端口 NoC v2)
//    - qis_pcu_v3.v : P2 v3.0 扩展 (5 域 + POP/EMQ + FSM_5D)
//
//  关键差异 (P1 vs P2):
//    - P1: 32 条指令 SRAM, 无 eMRAM bank, 无 NoC v2, 无 TIA/SAR
//    - P2: 64 条指令 SRAM, 64KB eMRAM (4 bank), 5 端口 NoC v2, TIA_OTA + SAR_ADC
//
//  详见: PCU_DEFINITION.md / pcu_definition.py (Python SSOT)
// ═══════════════════════════════════════════════════════════════
//  原始 P1 头部:
//  qis_pcu.v — 单 PCU (含 32×32-bit 指令存储)
//  1 个 PCU = 1 套 5 级流水线 + 寄存器堆 + 指令 SRAM
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_pcu (
    input  wire                       clk,
    input  wire                       rst_n,
    input  wire                       pcu_active,    // 该 PCU 是否参与屏障

    // 指令 SRAM 接口
    input  wire                       sram_we,       // 外部写程序
    input  wire [`QIS_PC_W-1:0]       sram_waddr,
    input  wire [`QIS_GPR_W-1:0]      sram_wdata,
    output wire [`QIS_GPR_W-1:0]      sram_rdata,    // PC 指向的指令

    // 屏障信号
    output wire                       out_barrier,
    input  wire [`QIS_PCU_N-1:0]      pcu_arrived_mask,
    input  wire                       stall_in,

    // 状态输出
    output wire                       pcu_halted,

    // 中断输入 (v3.0 P2)
    input  wire                       irq_noc,
    input  wire                       irq_timer,
    output wire                       trap_active,

    // 寄存器堆调试访问
    output wire [`QIS_GPR_W*16-1:0]   gpr_dump,
    output wire [`QIS_PSI_W*32-1:0]   psi_dump,   // GOLDEN D6-ALIGN: 512b {im[511:256], re[255:0]}
    output wire [`QIS_ACC_W-1:0]      acc_out,
    output wire [`QIS_PC_W-1:0]       pc_out,
    output wire [`QIS_PC_W-1:0]       hlt_pc_out
);

    // ── 指令 SRAM (4K 条 × 32-bit, v3.0 扩展: 64→4K) ──
    reg [`QIS_GPR_W-1:0] imem [0:4095];
    integer ii;
    always @(posedge clk) begin
        if (sram_we) imem[sram_waddr[11:0]] <= sram_wdata;
    end

    // ── 数据 SRAM (4K × 32-bit, v3.0 P2: LD/ST, 异步读) ──
    reg [`QIS_GPR_W-1:0] dmem [0:4095];
    wire                      dmem_re, dmem_we;
    wire [`QIS_PC_W-1:0]      dmem_addr;
    wire [`QIS_GPR_W-1:0]     dmem_wdata;
    wire [`QIS_GPR_W-1:0]     dmem_rdata;
    always @(posedge clk) begin
        if (dmem_we) dmem[dmem_addr[11:0]] <= dmem_wdata;
    end
    assign dmem_rdata = dmem[dmem_addr[11:0]];

    // ── 内部信号 ──
    wire [3:0]                 id_rs1, id_rs2, id_rd;
    wire [`QIS_GPR_W-1:0]      id_imm;
    wire [7:0]                 id_opcode;
    wire                       wb_we_gpr, wb_we_psi;
    wire [3:0]                 wb_waddr_gpr;
    wire [`QIS_GPR_W-1:0]      wb_wdata_gpr;
    wire [255:0]               wb_wdata_psi_re;   // GOLDEN D6-ALIGN
    wire [255:0]               wb_wdata_psi_im;
    wire                       wb_acc_clr, wb_acc_ce;
    wire [`QIS_ACC_W-1:0]      wb_acc_inc;
    wire                       pc_clr;
    wire                       pc_ce;
    wire [`QIS_PC_W-1:0]       pc_increment;
    wire                       pipeline_halted;
    wire                       ex_is_hlt_detected;
    wire [4:0]                 ex_state;
    wire [5:0]                 ex_latency;
    wire [`QIS_GPR_W-1:0]      rf_rs1_data, rf_rs2_data;
    wire [255:0]               rf_psi_re;   // GOLDEN D6-ALIGN: 全数组
    wire [255:0]               rf_psi_im;
    wire [`QIS_ACC_W-1:0]      rf_acc;
    wire [7:0]                 rf_entropy_s;
    wire [`QIS_GPR_W-1:0]      sram_rdata_nxt;   // GOLDEN WIDE (PHASE3): 变长载荷字读口
    wire [`QIS_GPR_W-1:0]      sram_rdata_nxt2;  // GOLDEN WIDE 3+word: 第二载荷读口
    wire [4:0]                 pay_off;           // GOLDEN WIDE 3 (PHASE4): 动态载荷偏移
    wire [`QIS_GPR_W-1:0]      sram_pay;

    // ── 寄存器堆 ──
    qis_regfile u_rf (
        .clk         (clk),
        .rst_n       (rst_n),
        .raddr1_gpr  (id_rs1),
        .raddr2_gpr  (id_rs2),
        .rdata1_gpr  (rf_rs1_data),
        .rdata2_gpr  (rf_rs2_data),
        .psi_re_out  (rf_psi_re),   // GOLDEN D6-ALIGN: 全数组口
        .psi_im_out  (rf_psi_im),
        .raddr_acc   (4'd0),   // GOLDEN FIX D9: ACC 读口固定 bank0 (仅 acc[0] 被写; 原 id_rs1 语义错乱 OOB X)
        .rdata_acc   (rf_acc),
        .we_gpr      (wb_we_gpr),
        .waddr_gpr   (wb_waddr_gpr),
        .wdata_gpr   (wb_wdata_gpr),
        .we_psi      (wb_we_psi),
        .psi_re_w    (wb_wdata_psi_re),
        .psi_im_w    (wb_wdata_psi_im),
        .we_acc      (wb_acc_ce),
        .acc_clr     (wb_acc_clr),
        .wdata_acc   (wb_acc_inc),
        .bypass_rd_addr(4'h0),
        .bypass_rd_val(32'h0),
        .bypass_rd_we(1'b0),
        .gpr_dump    (gpr_dump),
        .psi_dump    (psi_dump)
    );

    // 熵寄存器 (GOLDEN FIX D9: 对齐 sim init entropy_s=64, sim.rs:266; TOP 族 TTC 公式依赖)
    assign rf_entropy_s = 8'd64;

    // ── 5 级流水线 ──
    qis_pipeline u_pipe (
        .clk          (clk),
        .rst_n        (rst_n),
        .if_pc        (pc_out),  // PC 由 pipeline.if_pc 暴露
        .imem_rdata   (sram_rdata),
        .imem_rdata_nxt (sram_rdata_nxt),   // GOLDEN WIDE (PHASE3): 载荷字 = imem[pc+1]
        .imem_rdata_nxt2 (sram_rdata_nxt2),  // GOLDEN WIDE 3+word: 第二载荷 = imem[pc+2]
        .pay_off   (pay_off),             // GOLDEN WIDE 3 (PHASE4): 动态载荷偏移 (多周期折叠)
        .imem_pay  (sram_pay),
        .id_rs1       (id_rs1),
        .id_rs2       (id_rs2),
        .id_rd        (id_rd),
        .id_imm       (id_imm),
        .id_opcode    (id_opcode),
        .rf_rs1_data  (rf_rs1_data),
        .rf_rs2_data  (rf_rs2_data),
        .rf_psi_re    (rf_psi_re),
        .rf_psi_im    (rf_psi_im),
        .rf_acc       (rf_acc),
        .rf_entropy_s (rf_entropy_s),
        .wb_we_gpr    (wb_we_gpr),
        .wb_waddr_gpr (wb_waddr_gpr),
        .wb_wdata_gpr (wb_wdata_gpr),
        .wb_we_psi      (wb_we_psi),
        .wb_wdata_psi_re (wb_wdata_psi_re),
        .wb_wdata_psi_im (wb_wdata_psi_im),
        .wb_acc_clr   (wb_acc_clr),
        .wb_acc_ce    (wb_acc_ce),
        .wb_acc_inc   (wb_acc_inc),
        .in_barrier   (1'b0),
        .out_barrier  (out_barrier),
        .stall        (stall_in),
        .flush        (1'b0),
        .pc_clr       (pc_clr),
        .pc_ce        (pc_ce),
        .pc_increment (pc_increment),
        .ex_is_hlt_detected(ex_is_hlt_detected),
        .pipeline_halted(pipeline_halted),
        .branch_taken_out(),
        .branch_target_out(),
        .ext_irq_noc  (irq_noc),
        .ext_irq_timer(irq_timer),
        .trap_active  (trap_active),
        .dmem_re      (dmem_re),
        .dmem_we      (dmem_we),
        .dmem_addr    (dmem_addr),
        .dmem_wdata   (dmem_wdata),
        .dmem_rdata   (dmem_rdata),
        .ex_state     (ex_state),
        .ex_latency   (ex_latency),
          .hlt_pc_out   (hlt_pc_out)
    );

    assign pcu_halted = pipeline_halted;

    // 当前 PC 处的指令字
    assign sram_rdata = imem[pc_out[11:0]];
    assign sram_rdata_nxt = imem[(pc_out[11:0]) + 16'd1];   // GOLDEN WIDE (PHASE3): 变长载荷字读口
    assign sram_rdata_nxt2 = imem[(pc_out[11:0]) + 16'd2];   // GOLDEN WIDE 3+word: 第二载荷读口
    assign sram_pay = imem[(pc_out[11:0]) + {11'b0, pay_off}]; // GOLDEN WIDE 3 (PHASE4): 动态载荷 imem[pc+pay_off]

    assign acc_out = rf_acc;

endmodule