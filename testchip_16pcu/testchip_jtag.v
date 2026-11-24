// ═══════════════════════════════════════════════════════════════
//  testchip_jtag.v — JTAG TAP 控制器 (IEEE 1149.1)
//
//  - 标准 TAP 状态机 (16 状态)
//  - 4 条标准指令: EXTEST/SAMPLE/PRELOAD/BYPASS
//  - 1 条自定义 DEBUG 指令: 程序加载 + 调试读
//  - 用于 testchip 调试与程序加载到 IRAM
//
//  IR: 4-bit, DR: 32-bit (DEBUG), 1-bit (BYPASS), 边界扫描链 (简化为 32-bit)
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "testchip_pkg.vh"

module testchip_jtag (
    input  wire                       tck,      // JTAG 时钟
    input  wire                       tms,      // 模式选择
    input  wire                       tdi,      // 数据输入
    output wire                       tdo,      // 数据输出
    input  wire                       trst_n,   // 复位 (低有效)
    input  wire                       clk,      // 系统时钟 (用于 DEBUG 数据同步)
    input  wire                       rst_n,    // 系统复位

    // ── DEBUG 指令: 程序加载到 IRAM ──
    output wire                       jtag_iram_we,
    output wire [3:0]                 jtag_pcu_id,    // 目标 PCU
    output wire [`TC_IRAM_AW-1:0]     jtag_iram_addr,
    output wire [`TC_GPR_W-1:0]       jtag_iram_wdata,

    // ── DEBUG 指令: 读 PCU 状态 ──
    input  wire [`TC_PC_W-1:0]        jtag_pcu_pc [0:`TC_PCU_N-1],
    input  wire [`TC_GPR_W-1:0]       jtag_pcu_gpr0 [0:`TC_PCU_N-1],
    input  wire                       jtag_pcu_halted [0:`TC_PCU_N-1],

    // ── 边界扫描 (EXTEST/SAMPLE/PRELOAD, 简化) ──
    output wire [31:0]                bs_chain_out,   // 边界扫描输出
    input  wire [31:0]                bs_chain_in     // 边界扫描输入
);

    // ═════════════════════════════════════════════════════════════
    // ① TAP 状态机 (16 状态, IEEE 1149.1)
    // ═════════════════════════════════════════════════════════════
    reg [3:0] tap_state, tap_next;

    always @(posedge tck or negedge trst_n) begin
        if (!trst_n) tap_state <= `TC_TAP_TEST_LOGIC_RESET;
        else         tap_state <= tap_next;
    end

    always @(*) begin
        case (tap_state)
            `TC_TAP_TEST_LOGIC_RESET: tap_next = tms ? `TC_TAP_TEST_LOGIC_RESET : `TC_TAP_RUN_TEST_IDLE;
            `TC_TAP_RUN_TEST_IDLE:    tap_next = tms ? `TC_TAP_SELECT_DR_SCAN    : `TC_TAP_RUN_TEST_IDLE;
            `TC_TAP_SELECT_DR_SCAN:   tap_next = tms ? `TC_TAP_SELECT_IR_SCAN    : `TC_TAP_CAPTURE_DR;
            `TC_TAP_CAPTURE_DR:       tap_next = tms ? `TC_TAP_EXIT1_DR          : `TC_TAP_SHIFT_DR;
            `TC_TAP_SHIFT_DR:         tap_next = tms ? `TC_TAP_EXIT1_DR          : `TC_TAP_SHIFT_DR;
            `TC_TAP_EXIT1_DR:         tap_next = tms ? `TC_TAP_UPDATE_DR         : `TC_TAP_PAUSE_DR;
            `TC_TAP_PAUSE_DR:         tap_next = tms ? `TC_TAP_EXIT2_DR          : `TC_TAP_PAUSE_DR;
            `TC_TAP_EXIT2_DR:         tap_next = tms ? `TC_TAP_UPDATE_DR         : `TC_TAP_SHIFT_DR;
            `TC_TAP_UPDATE_DR:        tap_next = tms ? `TC_TAP_SELECT_DR_SCAN    : `TC_TAP_RUN_TEST_IDLE;
            `TC_TAP_SELECT_IR_SCAN:   tap_next = tms ? `TC_TAP_TEST_LOGIC_RESET  : `TC_TAP_CAPTURE_IR;
            `TC_TAP_CAPTURE_IR:       tap_next = tms ? `TC_TAP_EXIT1_IR          : `TC_TAP_SHIFT_IR;
            `TC_TAP_SHIFT_IR:         tap_next = tms ? `TC_TAP_EXIT1_IR          : `TC_TAP_SHIFT_IR;
            `TC_TAP_EXIT1_IR:         tap_next = tms ? `TC_TAP_UPDATE_IR         : `TC_TAP_PAUSE_IR;
            `TC_TAP_PAUSE_IR:         tap_next = tms ? `TC_TAP_EXIT2_IR          : `TC_TAP_PAUSE_IR;
            `TC_TAP_EXIT2_IR:         tap_next = tms ? `TC_TAP_UPDATE_IR         : `TC_TAP_SHIFT_IR;
            `TC_TAP_UPDATE_IR:        tap_next = tms ? `TC_TAP_SELECT_DR_SCAN    : `TC_TAP_RUN_TEST_IDLE;
            default:                  tap_next = `TC_TAP_TEST_LOGIC_RESET;
        endcase
    end

    // ═════════════════════════════════════════════════════════════
    // ② 指令寄存器 (IR, 4-bit)
    // ═════════════════════════════════════════════════════════════
    reg [`TC_JTAG_IR_W-1:0] ir;
    wire shift_ir = (tap_state == `TC_TAP_SHIFT_IR);
    wire capture_ir = (tap_state == `TC_TAP_CAPTURE_IR);
    wire update_ir = (tap_state == `TC_TAP_UPDATE_IR);

    always @(posedge tck or negedge trst_n) begin
        if (!trst_n)
            ir <= `TC_JTAG_BYPASS;  // 复位后默认 BYPASS
        else if (capture_ir)
            ir <= 4'b0101;  // 捕获固定值 (IEEE 1149.1 要求最低 2 位为 "01")
        else if (shift_ir)
            ir <= {tdi, ir[`TC_JTAG_IR_W-1:1]};  // LSB-first 移位
        else if (update_ir)
            ir <= ir;  // 保持 (更新在 shift 完成后)
    end

    // 当前生效的指令 (从 IR 更新)
    reg [`TC_JTAG_IR_W-1:0] ir_active;
    always @(posedge tck or negedge trst_n) begin
        if (!trst_n)             ir_active <= `TC_JTAG_BYPASS;
        else if (update_ir)      ir_active <= ir;
    end

    // ═════════════════════════════════════════════════════════════
    // ③ 数据寄存器 (DR)
    //    - BYPASS: 1-bit
    //    - EXTEST/SAMPLE/PRELOAD: 32-bit 边界扫描链
    //    - DEBUG: 32-bit (写 IRAM / 读 PCU 状态)
    // ═════════════════════════════════════════════════════════════
    reg        bypass_reg;
    reg [31:0] bs_reg;          // 边界扫描链
    reg [31:0] debug_dr;        // DEBUG 数据寄存器

    wire shift_dr = (tap_state == `TC_TAP_SHIFT_DR);
    wire capture_dr = (tap_state == `TC_TAP_CAPTURE_DR);
    wire update_dr = (tap_state == `TC_TAP_UPDATE_DR);

    // DEBUG DR 编码:
    //   写 IRAM: [63:48]=PCU_ID [47:32]=opcode+addr(暂用低 16) [31:0]=wdata
    //   这里 DR 32-bit, 所以分两次: 先写 addr/pcu_id, 再写 wdata
    //   简化: DR[31:28]=PCU_ID(4), DR[27:20]=IRAM_addr(8), DR[19:0]=暂留
    //   第二次 DR 写: DR[31:0]=wdata
    // 为简化, 用 2 个 DR 写完成 1 次装载:
    //   phase 0: DR = {pcu_id[3:0], iram_addr[7:0], 0[19:0]} → 锁存
    //   phase 1: DR = wdata[31:0] → 触发写脉冲

    reg  [3:0]  dbg_pcu_id_r;
    reg  [`TC_IRAM_AW-1:0] dbg_addr_r;
    reg  [`TC_GPR_W-1:0]   dbg_wdata_r;
    reg         dbg_we_pulse;
    reg         dbg_phase;  // 0=addr phase, 1=data phase

    always @(posedge tck or negedge trst_n) begin
        if (!trst_n) begin
            bypass_reg <= 1'b0;
            bs_reg     <= 32'd0;
            debug_dr   <= 32'd0;
            dbg_pcu_id_r <= 4'd0;
            dbg_addr_r   <= 8'd0;
            dbg_wdata_r  <= 32'd0;
            dbg_we_pulse <= 1'b0;
            dbg_phase    <= 1'b0;
        end else begin
            dbg_we_pulse <= 1'b0;  // 默认拉低

            if (capture_dr) begin
                case (ir_active)
                    `TC_JTAG_BYPASS:                                        bypass_reg <= 1'b0;
                    `TC_JTAG_EXTEST, `TC_JTAG_SAMPLE, `TC_JTAG_PRELOAD:     bs_reg <= bs_chain_in;
                    `TC_JTAG_DEBUG: begin
                        // 捕获 PCU 0 的 PC (调试读)
                        debug_dr <= {20'd0, jtag_pcu_pc[0]};
                    end
                    default: bypass_reg <= 1'b0;
                endcase
            end else if (shift_dr) begin
                case (ir_active)
                    `TC_JTAG_BYPASS:    bypass_reg <= tdi;
                    `TC_JTAG_EXTEST, `TC_JTAG_SAMPLE, `TC_JTAG_PRELOAD:
                                        bs_reg     <= {tdi, bs_reg[31:1]};
                    `TC_JTAG_DEBUG:     debug_dr   <= {tdi, debug_dr[31:1]};
                    default:            bypass_reg <= tdi;
                endcase
            end else if (update_dr) begin
                case (ir_active)
                    `TC_JTAG_EXTEST, `TC_JTAG_PRELOAD:
                                        bs_reg <= bs_reg;  // 锁存到输出
                    `TC_JTAG_DEBUG: begin
                        if (dbg_phase == 1'b0) begin
                            // phase 0: 锁存 pcu_id + iram_addr
                            dbg_pcu_id_r <= debug_dr[31:28];
                            dbg_addr_r   <= debug_dr[27:20];
                            dbg_phase    <= 1'b1;
                        end else begin
                            // phase 1: 锁存 wdata, 触发写
                            dbg_wdata_r  <= debug_dr;
                            dbg_we_pulse <= 1'b1;
                            dbg_phase    <= 1'b0;
                        end
                    end
                    default: ; // 无操作
                endcase
            end
        end
    end

    // ═════════════════════════════════════════════════════════════
    // ④ TDO 输出 (三态, 在 SHIFT 状态驱动)
    // ═════════════════════════════════════════════════════════════
    reg tdo_reg;
    always @(posedge tck or negedge trst_n) begin
        if (!trst_n) tdo_reg <= 1'b0;
        else if (shift_ir) tdo_reg <= ir[0];          // IR 移位输出 LSB
        else if (shift_dr) begin
            case (ir_active)
                `TC_JTAG_BYPASS:    tdo_reg <= bypass_reg;
                `TC_JTAG_EXTEST, `TC_JTAG_SAMPLE, `TC_JTAG_PRELOAD:
                                    tdo_reg <= bs_reg[0];
                `TC_JTAG_DEBUG:     tdo_reg <= debug_dr[0];
                default:            tdo_reg <= bypass_reg;
            endcase
        end
    end

    assign tdo = tdo_reg;

    // ═════════════════════════════════════════════════════════════
    // ⑤ 输出到 testchip 内部
    // ═════════════════════════════════════════════════════════════
    // 同步到系统时钟域
    reg dbg_we_sync1, dbg_we_sync2;
    reg [3:0]               pcu_id_sync;
    reg [`TC_IRAM_AW-1:0]   addr_sync;
    reg [`TC_GPR_W-1:0]     wdata_sync;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dbg_we_sync1 <= 1'b0;
            dbg_we_sync2 <= 1'b0;
            pcu_id_sync  <= 4'd0;
            addr_sync    <= 8'd0;
            wdata_sync   <= 32'd0;
        end else begin
            dbg_we_sync1 <= dbg_we_pulse;
            dbg_we_sync2 <= dbg_we_sync1;
            pcu_id_sync  <= dbg_pcu_id_r;
            addr_sync    <= dbg_addr_r;
            wdata_sync   <= dbg_wdata_r;
        end
    end

    assign jtag_iram_we    = dbg_we_sync2;
    assign jtag_pcu_id     = pcu_id_sync;
    assign jtag_iram_addr  = addr_sync;
    assign jtag_iram_wdata = wdata_sync;

    // 边界扫描输出 (EXTEST 时驱动, 其他时候保持)
    assign bs_chain_out = bs_reg;

endmodule
