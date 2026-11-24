// ═══════════════════════════════════════════════════════════════
//  qis_bram_gpr.v — GPR (16 × 32-bit) 同步读三端口 BRAM
//  ────────────────────────────────────────────────
//  端口说明:
//    clk       : 时钟 (上升沿)
//    we        : 写使能 (高电平有效)
//    waddr     : 写地址 (4-bit, 0-15)
//    wdata     : 写数据 (32-bit)
//    raddr1    : 读端口 1 地址 (4-bit) - PCU 主读
//    raddr2    : 读端口 2 地址 (4-bit) - PCU 副读
//    raddr3    : 读端口 3 地址 (4-bit) - SRAM 接口读
//    rdata1    : 读端口 1 数据 (32-bit, 1 周期延迟)
//    rdata2    : 读端口 2 数据 (32-bit, 1 周期延迟)
//    rdata3    : 读端口 3 数据 (32-bit, 1 周期延迟) → sram_rdata
//    dump      : 调试用, 全 16 寄存器组合读出 (无延迟)
//
//  推断模式: 经典 "时钟化读地址" 模板
//    1. raddr 写入 reg (时钟化)
//    2. mem[raddr_reg] 读出 (产生 1 周期延迟)
//    3. yosys Vivado Quartus Synplify 都能识别
//
//  容量: 16 × 32 = 512 bit
//  物理映射: 1 个 512-bit BRAM 块 (3 个读端口共享存储)
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_bram_gpr (
    input  wire                       clk,
    input  wire                       we,
    input  wire [3:0]                 waddr,
    input  wire [`QIS_GPR_W-1:0]      wdata,

    input  wire [3:0]                 raddr1,
    input  wire [3:0]                 raddr2,
    input  wire [3:0]                 raddr3,
    output wire [`QIS_GPR_W-1:0]      rdata1,
    output wire [`QIS_GPR_W-1:0]      rdata2,
    output wire [`QIS_GPR_W-1:0]      rdata3,

    // 调试用: 全 16 寄存器组合读出
    output wire [`QIS_GPR_W*16-1:0]   dump
);

    // ── 存储阵列 (block RAM 推断属性) ──
    (* ram_style = "block" *)
    (* ramstyle  = "block" *)
    reg [`QIS_GPR_W-1:0] mem [0:15];

    // ── 同步读地址寄存器 (BRAM 推断关键) ──
    reg [3:0] raddr1_reg;
    reg [3:0] raddr2_reg;
    reg [3:0] raddr3_reg;

    // ── 写端口 (1 周期写) ──
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
    end

    // ── 读端口 (时钟化地址 → 1 周期延迟输出) ──
    always @(posedge clk) begin
        raddr1_reg <= raddr1;
        raddr2_reg <= raddr2;
        raddr3_reg <= raddr3;
    end

    assign rdata1 = mem[raddr1_reg];
    assign rdata2 = mem[raddr2_reg];
    assign rdata3 = mem[raddr3_reg];

    // 调试 dump (组合读出 16 寄存器)
    assign dump = {mem[15], mem[14], mem[13], mem[12],
                   mem[11], mem[10], mem[ 9], mem[ 8],
                   mem[ 7], mem[ 6], mem[ 5], mem[ 4],
                   mem[ 3], mem[ 2], mem[ 1], mem[ 0]};

    // ── 初始化 (仿真用, 综合忽略) ──
    initial begin
        integer i;
        for (i = 0; i < 16; i = i + 1)
            mem[i] = {`QIS_GPR_W{1'b0}};
        raddr1_reg = 4'd0;
        raddr2_reg = 4'd0;
        raddr3_reg = 4'd0;
    end

endmodule
