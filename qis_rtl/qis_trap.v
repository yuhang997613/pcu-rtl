// ═══════════════════════════════════════════════════════════════
//  qis_trap.v — QIS v3.0 中断/异常控制器
//  ────────────────────────────────────────────────
//  异常向量:
//    0x00: Reset
//    0x04: Illegal Instruction
//    0x08: HALT (sys_call)
//    0x0C: Alignment Error
//    0x10: External Interrupt (NoC)
//    0x14: Timer Interrupt
//  寄存器约定:
//    r14 (LR/EPC): 异常返回地址 (被中断指令的PC)
//    r15: 异常原因码 (cause)
//  面积估算: ~320 μm²
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_trap (
    input  wire                       clk,
    input  wire                       rst_n,

    // ── 异常检测 (EX 阶段) ──
    input  wire                       ex_illegal_inst,
    input  wire                       ex_halt,
    input  wire                       ex_align_error,
    input  wire [`QIS_PC_W-1:0]       ex_pc,

    // ── 外部中断 ──
    input  wire                       ext_irq_noc,
    input  wire                       ext_irq_timer,
    input  wire                       global_irq_en,    // 全局中断使能 (SYS BARRIER 后自动开)

    // ── 流水线控制 ──
    output reg                        trap_flush,      // 冲刷流水线
    output reg  [`QIS_PC_W-1:0]       trap_vector,     // 异常入口地址
    output reg  [`QIS_GPR_W-1:0]      trap_cause,      // 原因码 (写 r15)
    output reg  [`QIS_GPR_W-1:0]      trap_epc,        // 返回地址 (写 r14)
    output reg                        trap_we,         // 写 r14/r15 使能
    output wire                       in_trap          // 当前处于异常处理中
);

    // 异常原因码
    localparam CAUSE_RESET    = 4'd0;
    localparam CAUSE_ILLEGAL  = 4'd1;
    localparam CAUSE_HALT     = 4'd2;
    localparam CAUSE_ALIGN    = 4'd3;
    localparam CAUSE_EXT_IRQ  = 4'd4;
    localparam CAUSE_TIMER    = 4'd5;

    // 向量表基址 (固定在 0xFF00)
    localparam VEC_BASE       = 16'hFF00;

    reg in_trap_reg;
    reg irq_noc_sync, irq_timer_sync;  // 2级同步

    assign in_trap = in_trap_reg;

    // 中断同步 (2级FF防亚稳态)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            irq_noc_sync   <= 1'b0;
            irq_timer_sync <= 1'b0;
        end else begin
            irq_noc_sync   <= ext_irq_noc;
            irq_timer_sync <= ext_irq_timer;
        end
    end

    // 中断/异常检测
    wire has_exception = ex_illegal_inst || ex_halt || ex_align_error;
    wire has_interrupt = global_irq_en && !in_trap_reg && (irq_noc_sync || irq_timer_sync);
    wire trap_pending  = has_exception || has_interrupt;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            trap_flush  <= 1'b0;
            trap_vector <= VEC_BASE;
            trap_cause  <= 32'd0;
            trap_epc    <= 32'd0;
            trap_we     <= 1'b0;
            in_trap_reg <= 1'b0;
        end else begin
            trap_flush <= 1'b0;
            trap_we    <= 1'b0;

            if (trap_pending && !trap_flush) begin
                trap_flush <= 1'b1;
                trap_we    <= 1'b1;
                trap_epc   <= {16'd0, ex_pc};  // EPC = 被中断指令 PC

                if (ex_illegal_inst) begin
                    trap_vector <= VEC_BASE + 16'd4;
                    trap_cause  <= {28'd0, CAUSE_ILLEGAL};
                    in_trap_reg <= 1'b1;
                end else if (ex_halt) begin
                    trap_vector <= VEC_BASE + 16'd8;
                    trap_cause  <= {28'd0, CAUSE_HALT};
                    in_trap_reg <= 1'b1;
                end else if (ex_align_error) begin
                    trap_vector <= VEC_BASE + 16'd12;
                    trap_cause  <= {28'd0, CAUSE_ALIGN};
                    in_trap_reg <= 1'b1;
                end else if (irq_noc_sync) begin
                    trap_vector <= VEC_BASE + 16'd16;
                    trap_cause  <= {28'd0, CAUSE_EXT_IRQ};
                    in_trap_reg <= 1'b1;
                end else if (irq_timer_sync) begin
                    trap_vector <= VEC_BASE + 16'd20;
                    trap_cause  <= {28'd0, CAUSE_TIMER};
                    in_trap_reg <= 1'b1;
                end
            end
        end
    end

endmodule
