// ═══════════════════════════════════════════════════════════════
//  qis_bram_psi.v — PSI (16 × 16-bit) 同步读双口 BRAM
//  ────────────────────────────────────────────────
//  端口说明:
//    clk       : 时钟 (上升沿)
//    we        : 写使能 (高电平有效)
//    waddr     : 写地址 (4-bit, 0-15)
//    wdata     : 写数据 (16-bit, 打包实部+虚部)
//    raddr1    : 读端口 1 地址 (4-bit)
//    raddr2    : 读端口 2 地址 (4-bit)
//    rdata1    : 读端口 1 数据 (16-bit, 1 周期延迟)
//    rdata2    : 读端口 2 数据 (16-bit, 1 周期延迟)
//    dump      : 调试用, 全 16 寄存器组合读出 (无延迟)
//
//  推断模式: 经典 "时钟化读地址" 模板
//
//  容量: 16 × 16 = 256 bit
//  物理映射: 1 个 256-bit BRAM 块
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_bram_psi (
    input  wire                       clk,
    input  wire                       we,
    input  wire [3:0]                 waddr,
    input  wire [`QIS_PSI_W-1:0]      wdata,

    input  wire [3:0]                 raddr1,
    input  wire [3:0]                 raddr2,
    output wire [`QIS_PSI_W-1:0]      rdata1,
    output wire [`QIS_PSI_W-1:0]      rdata2,

    // 调试用: 全 16 寄存器组合读出
    output wire [`QIS_PSI_W*16-1:0]   dump
);

    // ── 存储阵列 (block RAM 推断属性) ──
    (* ram_style = "block" *)
    (* ramstyle  = "block" *)
    reg [`QIS_PSI_W-1:0] mem [0:15];

    // ── 同步读地址寄存器 (BRAM 推断关键) ──
    reg [3:0] raddr1_reg;
    reg [3:0] raddr2_reg;

    // ── 写端口 (1 周期写) ──
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
    end

    // ── 读端口 (时钟化地址 → 1 周期延迟输出) ──
    always @(posedge clk) begin
        raddr1_reg <= raddr1;
        raddr2_reg <= raddr2;
    end

    assign rdata1 = mem[raddr1_reg];
    assign rdata2 = mem[raddr2_reg];

    // 调试 dump (组合读出 16 寄存器)
    assign dump = {mem[15], mem[14], mem[13], mem[12],
                   mem[11], mem[10], mem[ 9], mem[ 8],
                   mem[ 7], mem[ 6], mem[ 5], mem[ 4],
                   mem[ 3], mem[ 2], mem[ 1], mem[ 0]};

    // ── 初始化 (仿真用, 综合忽略) ──
    initial begin
        integer i;
        for (i = 0; i < 16; i = i + 1)
            mem[i] = {`QIS_PSI_W{1'b0}};
        raddr1_reg = 4'd0;
        raddr2_reg = 4'd0;
    end

endmodule
