`timescale 1ns/1ps
// eMRAM 行为模型: 时序精确, 48bit 统一编址, 2-3ns 访问延迟
// v2: 升级到 64-bit 数据宽度, 与 cru_chip emram_ctrl 接口匹配
module ocean #(
    parameter ADDR_W = 48,
    parameter DATA_W = 64,
    parameter SIZE   = 1 << 18  // 256K words (2MB for sim @ 64bit)
)(
    input clk, rst_n,
    input  [ADDR_W-1:0] addr,
    input  [DATA_W-1:0] wdata,
    output reg [DATA_W-1:0] rdata,
    input  we,         // write enable
    input  re,         // read enable
    output reg ready,  // data ready (after 2-3ns delay)
    output reg [7:0] debug_state
);
    (* ram_style = "block" *) reg [DATA_W-1:0] mem [0:SIZE-1];
    reg [2:0] delay_ctr;
    reg [ADDR_W-1:0] addr_q;
    reg [DATA_W-1:0] wdata_q;
    reg we_q, re_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            delay_ctr <= 0; ready <= 0; debug_state <= 0;
        end else begin
            if (delay_ctr == 0) begin
                if (we) begin
                    addr_q <= addr; wdata_q <= wdata;
                    we_q <= 1; re_q <= 0;
                    delay_ctr <= 2;
                    debug_state <= 1;
                end else if (re) begin
                    addr_q <= addr;
                    we_q <= 0; re_q <= 1;
                    delay_ctr <= 3;
                    debug_state <= 2;
                end else begin
                    ready <= 0;
                    debug_state <= 0;
                end
            end else if (delay_ctr == 1) begin
                if (we_q) begin
                    mem[addr_q[31:0] % SIZE] <= wdata_q;
                end else if (re_q) begin
                    rdata <= mem[addr_q[31:0] % SIZE];
                end
                ready <= 1;
                delay_ctr <= 0;
                debug_state <= 3;
            end else begin
                delay_ctr <= delay_ctr - 1;
                ready <= 0;
            end
        end
    end

    integer i;
    initial begin
        for (i = 0; i < 16; i = i + 1)
            mem[i] = {32'hDEAD_BEEF, 32'hCAFE_BABE} + {32'd0, i[31:0]};
    end
endmodule