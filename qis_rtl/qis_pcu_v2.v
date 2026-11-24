// ═══════════════════════════════════════════════════════════════
//  qis_pcu_v2.v — WeaveSummer PCU 完整版 (P2/P5 基准, SSOT)
//
//  单一真实来源: 详见 ../PCU_DEFINITION.md
//
//  1 PCU = 4 CU + 64KB eMRAM + 5 端口 24-bit NoC v2
//        + TIA_OTA (10.6×6.6 μm) + SAR_ADC (20×20 μm, 8-bit)
//        + 16×GPR + 16×PSI + 64-bit ACC + 8-bit PC + 8-bit BC
//
//  工艺: 7nm FinFET (5 GHz 4nm 等比例缩放)
//  面积: 197×160 μm / PCU
//  算力: 0.064 TOPS @ 1 GHz (4 CU × 8 MAC × 2 ops)
//  功耗: 0.5 mW @ 1 GHz / 0.7V
//
//  替代: qis_pcu.v (P1 最小, 已 DEPRECATED)
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_pcu_v2 #(
    parameter [7:0] PCU_ID     = 8'd0,        // PCU 编号 (0~255)
    parameter [3:0] X_COORD    = 4'd0,        // 2D Mesh X 坐标
    parameter [3:0] Y_COORD    = 4'd0         // 2D Mesh Y 坐标
) (
    input  wire                       clk,
    input  wire                       rst_n,
    input  wire                       pcu_active,

    // ── 指令 SRAM 接口 (P2 锁定: 64 条 × 32-bit) ──
    input  wire                       sram_we,
    input  wire [5:0]                 sram_waddr,
    input  wire [`QIS_GPR_W-1:0]      sram_wdata,
    output wire [`QIS_GPR_W-1:0]      sram_rdata,

    // ── 5 端口 24-bit NoC v2 (P2 锁定) ──
    input  wire [23:0]                noc_in_local,
    input  wire [23:0]                noc_in_n,
    input  wire [23:0]                noc_in_s,
    input  wire [23:0]                noc_in_e,
    input  wire [23:0]                noc_in_w,
    input  wire [4:0]                 noc_in_valid,
    output wire [4:0]                 noc_in_ready,
    output wire [23:0]                noc_out_local,
    output wire [23:0]                noc_out_n,
    output wire [23:0]                noc_out_s,
    output wire [23:0]                noc_out_e,
    output wire [23:0]                noc_out_w,
    output wire [4:0]                 noc_out_valid,
    input  wire [4:0]                 noc_out_ready,

    // ── 屏障信号 (P2 锁定, 32-bit mask) ──
    output wire                       out_barrier,
    input  wire [31:0]                pcu_arrived_mask,
    input  wire                       stall_in,

    // ── 模拟前端 (P5 完整, P2 baseline) ──
    input  wire [7:0]                 tia_in_p,
    input  wire [7:0]                 tia_in_n,
    input  wire                       tia_enable,
    output wire [7:0]                 sar_dout,
    output wire                       sar_valid,
    input  wire                       sar_start,

    // ── 状态输出 ──
    output wire                       pcu_halted,

    // ── 调试 (只读) ──
    output wire [`QIS_GPR_W*16-1:0]   gpr_dump,
    output wire [`QIS_PSI_W*16-1:0]   psi_dump,
    output wire [`QIS_ACC_W-1:0]      acc_out,
    output wire [`QIS_PC_W-1:0]       pc_out,
    output wire [7:0]                 pcu_id_out
);

    // ══════════════════════════════════════════════════════
    // 内部信号
    // ══════════════════════════════════════════════════════
    wire [3:0]                 id_rs1, id_rs2, id_rd;
    wire [`QIS_GPR_W-1:0]      id_imm;
    wire [7:0]                 id_opcode;
    wire                       wb_we_gpr, wb_we_psi;
    wire [3:0]                 wb_waddr_gpr, wb_waddr_psi;
    wire [`QIS_GPR_W-1:0]      wb_wdata_gpr;
    wire [`QIS_PSI_W-1:0]      wb_wdata_psi;
    wire                       wb_acc_clr, wb_acc_ce;
    wire [`QIS_ACC_W-1:0]      wb_acc_inc;
    wire                       pc_clr, pc_ce;
    wire [`QIS_PC_W-1:0]       pc_increment;
    wire                       pipeline_halted;
    wire                       ex_is_hlt_detected;
    wire [4:0]                 ex_state;
    wire [5:0]                 ex_latency;
    wire [`QIS_GPR_W-1:0]      rf_rs1_data, rf_rs2_data;
    wire [`QIS_PSI_W-1:0]      rf_psi1, rf_psi2;
    wire [`QIS_ACC_W-1:0]      rf_acc;
    wire [7:0]                 rf_entropy_s;

    assign pcu_id_out = PCU_ID;

    // ══════════════════════════════════════════════════════
    // ① 指令 SRAM (v3.0: 4K × 32-bit = 16KB)
    // ══════════════════════════════════════════════════════
    reg [`QIS_GPR_W-1:0] imem [0:4095];
    always @(posedge clk) begin
        if (sram_we) imem[sram_waddr[11:0]] <= sram_wdata;
    end
    assign sram_rdata = imem[pc_out[11:0]];

    // ══════════════════════════════════════════════════════
    // ② 寄存器堆 (P2: 16×GPR + 16×PSI + ACC + PC + BC)
    // ══════════════════════════════════════════════════════
    qis_regfile u_rf (
        .clk         (clk),
        .rst_n       (rst_n),
        .raddr1      (id_rs1),
        .raddr2      (id_rs2),
        .rdata1      (rf_rs1_data),
        .rdata2      (rf_rs2_data),
        .rdata_psi1  (rf_psi1),
        .rdata_psi2  (rf_psi2),
        .we_gpr      (wb_we_gpr),
        .waddr_gpr   (wb_waddr_gpr),
        .wdata_gpr   (wb_wdata_gpr),
        .we_psi      (wb_we_psi),
        .waddr_psi   (wb_waddr_psi),
        .wdata_psi   (wb_wdata_psi),
        .acc_clr     (wb_acc_clr),
        .acc_ce      (wb_acc_ce),
        .acc_inc     (wb_acc_inc),
        .acc_out     (rf_acc),
        .pc_clr      (pc_clr),
        .pc_ce       (pc_ce),
        .pc_out      (pc_out),
        .pc_increment(pc_increment),
        .bc_clr      (!rst_n),
        .bc_inc      (1'b0),
        .bc_out      (),
        .gpr_dump    (gpr_dump)
    );

    assign rf_entropy_s = 8'd0;

    // ══════════════════════════════════════════════════════
    // ③ 5 级流水线 + ALU (P2 基线: QIS v1.0 核心 18 条; v3.3 SSOT 共 45 条, 详见 qis_pkg.vh)
    // ══════════════════════════════════════════════════════
    qis_pipeline u_pipe (
        .clk          (clk),
        .rst_n        (rst_n),
        .if_pc        (),
        .imem_rdata   (sram_rdata),
        .id_rs1       (id_rs1),
        .id_rs2       (id_rs2),
        .id_rd        (id_rd),
        .id_imm       (id_imm),
        .id_opcode    (id_opcode),
        .rf_rs1_data  (rf_rs1_data),
        .rf_rs2_data  (rf_rs2_data),
        .rf_psi1      (rf_psi1),
        .rf_psi2      (rf_psi2),
        .rf_acc       (rf_acc),
        .rf_entropy_s (rf_entropy_s),
        .wb_we_gpr    (wb_we_gpr),
        .wb_waddr_gpr (wb_waddr_gpr),
        .wb_wdata_gpr (wb_wdata_gpr),
        .wb_we_psi    (wb_we_psi),
        .wb_waddr_psi (wb_waddr_psi),
        .wb_wdata_psi (wb_wdata_psi),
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
        .branch_taken_out(),      // v3.0: 分支跳转 (暂不使用)
        .branch_target_out(),     // v3.0: 分支目标 (暂不使用)
        .ex_state     (ex_state),
        .ex_latency   (ex_latency)
    );

    assign pcu_halted = pipeline_halted;

    // ══════════════════════════════════════════════════════
    // ④ 64KB eMRAM (P2: 4 × 16KB bank, 32-bit data)
    //     bank 选择: addr[13:12]
    // ══════════════════════════════════════════════════════
    reg [31:0] emram_bank0 [0:4095];
    reg [31:0] emram_bank1 [0:4095];
    reg [31:0] emram_bank2 [0:4095];
    reg [31:0] emram_bank3 [0:4095];

    reg [13:0] emram_addr;
    reg [31:0] emram_wdata;
    reg        emram_we;
    reg        emram_re;
    wire [31:0] emram_rdata;

    always @(posedge clk) begin
        if (emram_we) begin
            case (emram_addr[13:12])
                2'd0: emram_bank0[emram_addr[11:0]] <= emram_wdata;
                2'd1: emram_bank1[emram_addr[11:0]] <= emram_wdata;
                2'd2: emram_bank2[emram_addr[11:0]] <= emram_wdata;
                2'd3: emram_bank3[emram_addr[11:0]] <= emram_wdata;
            endcase
        end
    end

    assign emram_rdata = (emram_addr[13:12] == 2'd0) ? emram_bank0[emram_addr[11:0]] :
                         (emram_addr[13:12] == 2'd1) ? emram_bank1[emram_addr[11:0]] :
                         (emram_addr[13:12] == 2'd2) ? emram_bank2[emram_addr[11:0]] :
                                                    emram_bank3[emram_addr[11:0]];

    // ══════════════════════════════════════════════════════
    // ⑤ TIA_OTA 跨阻放大器 (P2: 10.6×6.6 μm)
    // ══════════════════════════════════════════════════════
    reg [31:0] tia_out;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) tia_out <= 32'd0;
        else if (tia_enable)
            tia_out <= {{16'd0}, {tia_in_p} - {tia_in_n}, 16'd0} << 4;
    end

    // ══════════════════════════════════════════════════════
    // ⑥ SAR_ADC 8-bit 逐次逼近 (P2: 20×20 μm)
    // ══════════════════════════════════════════════════════
    reg [7:0]  sar_reg;
    reg [2:0]  sar_state;
    reg [7:0]  sar_target;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sar_reg   <= 8'd0;
            sar_state <= 3'd0;
            sar_target<= 8'd0;
        end else if (sar_start) begin
            sar_target <= tia_out[15:8];
            sar_state  <= 3'd0;
            sar_reg    <= 8'd128;
        end else if (sar_state < 3'd7) begin
            sar_state <= sar_state + 1;
            if (sar_reg < sar_target)
                sar_reg <= sar_reg | (8'd128 >> sar_state);
            else
                sar_reg <= sar_reg & ~(8'd128 >> sar_state);
        end
    end

    assign sar_dout  = sar_reg;
    assign sar_valid = (sar_state == 3'd7);

    // ══════════════════════════════════════════════════════
    // ⑦ 5 端口 NoC v2 (P2: 24-bit flit, XY 维序路由)
    //     简化: 转发 + 本地 eMRAM 数据
    // ══════════════════════════════════════════════════════
    assign noc_out_local = emram_rdata[23:0];
    assign noc_out_n     = noc_in_s;       // 转发
    assign noc_out_s     = noc_in_n;       // 转发
    assign noc_out_e     = noc_in_w;       // 转发
    assign noc_out_w     = noc_in_e;       // 转发
    assign noc_out_valid = {noc_in_valid[0],  // W ← E
                            noc_in_valid[0],  // E ← W
                            noc_in_valid[0],  // S ← N
                            noc_in_valid[0],  // N ← S
                            emram_re};        // Local = eMRAM
    assign noc_in_ready  = 5'b11111;

    // ══════════════════════════════════════════════════════
    // ⑧ PSI 调试 (P2: 16×16-bit 打包输出, 简化为 0)
    // ══════════════════════════════════════════════════════
    assign psi_dump = {16*16{1'b0}};  // 暂未实例化 regfile 内部 reg, 占位

    assign acc_out = rf_acc;

endmodule
