// ═══════════════════════════════════════════════════════════════
//  bram_inference_template.v — BRAM 推断参考模板
//  ────────────────────────────────────────────────
//  本文件不是项目功能代码, 而是作为 BRAM 推断的教学参考.
//
//  BRAM 推断三要素:
//    ① 同步写: 写操作在 clk 边沿进行
//    ② 同步读: 读地址在 clk 边沿采样, 输出延迟 1 周期
//    ③ 单写多读: 写端口单一时钟; 读端口可多个, 各自地址独立
//
//  推断工具支持:
//    yosys   : synth -mem 自动识别
//    Vivado  : 透明推断 (BRAM 推断属性)
//    Quartus : 透明推断 (altsyncram 模板)
//    Synplify: ram_style = "block" 提示
//    Diamond : ramstyle = "block" 提示
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps

// ═══════════════════════════════════════════════════════════════
// 模板 1: 单口 BRAM (16 × 8-bit, 1 写 1 读, 同步读 1 周期)
// ═══════════════════════════════════════════════════════════════
module bram_template_singleport #(
    parameter ADDR_W = 4,
    parameter DATA_W = 8
) (
    input  wire                    clk,
    input  wire                    we,
    input  wire [ADDR_W-1:0]       waddr,
    input  wire [DATA_W-1:0]       wdata,
    input  wire [ADDR_W-1:0]       raddr,
    output reg  [DATA_W-1:0]       rdata
);

    (* ram_style = "block" *)
    reg [DATA_W-1:0] mem [0:(1<<ADDR_W)-1];

    reg [ADDR_W-1:0] raddr_reg;

    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        raddr_reg <= raddr;
    end

    always @(*) rdata = mem[raddr_reg];

endmodule

// ═══════════════════════════════════════════════════════════════
// 模板 2: 简单双口 BRAM (1 写 2 读, 同步读 1 周期)
//   - 写端口 A: 时钟化写
//   - 读端口 B/C: 各自时钟化地址, 1 周期延迟
// ═══════════════════════════════════════════════════════════════
module bram_template_dualport #(
    parameter ADDR_W = 4,
    parameter DATA_W = 32
) (
    input  wire                    clk,
    input  wire                    we,
    input  wire [ADDR_W-1:0]       waddr,
    input  wire [DATA_W-1:0]       wdata,
    input  wire [ADDR_W-1:0]       raddr1,
    input  wire [ADDR_W-1:0]       raddr2,
    output reg  [DATA_W-1:0]       rdata1,
    output reg  [DATA_W-1:0]       rdata2
);

    (* ram_style = "block" *)
    reg [DATA_W-1:0] mem [0:(1<<ADDR_W)-1];

    reg [ADDR_W-1:0] raddr1_reg;
    reg [ADDR_W-1:0] raddr2_reg;

    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        raddr1_reg <= raddr1;
        raddr2_reg <= raddr2;
    end

    always @(*) begin
        rdata1 = mem[raddr1_reg];
        rdata2 = mem[raddr2_reg];
    end

endmodule

// ═══════════════════════════════════════════════════════════════
// 模板 3: 真双口 BRAM (2 写 2 读, 同步读 1 周期)
//   - 每个端口有独立时钟, 独立写使能
//   - 写冲突由用户逻辑保证不会发生
// ═══════════════════════════════════════════════════════════════
module bram_template_truedualport #(
    parameter ADDR_W = 4,
    parameter DATA_W = 16
) (
    input  wire                    clka,
    input  wire                    wea,
    input  wire [ADDR_W-1:0]       addra,
    input  wire [DATA_W-1:0]       dina,
    output reg  [DATA_W-1:0]       douta,

    input  wire                    clkb,
    input  wire                    web,
    input  wire [ADDR_W-1:0]       addrb,
    input  wire [DATA_W-1:0]       dinb,
    output reg  [DATA_W-1:0]       doutb
);

    (* ram_style = "block" *)
    reg [DATA_W-1:0] mem [0:(1<<ADDR_W)-1];

    reg [ADDR_W-1:0] addra_reg;
    reg [ADDR_W-1:0] addrb_reg;

    always @(posedge clka) begin
        if (wea) mem[addra] <= dina;
        addra_reg <= addra;
    end
    always @(*) douta = mem[addra_reg];

    always @(posedge clkb) begin
        if (web) mem[addrb] <= dinb;
        addrb_reg <= addrb;
    end
    always @(*) doutb = mem[addrb_reg];

endmodule
