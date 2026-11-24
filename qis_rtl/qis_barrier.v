// ═══════════════════════════════════════════════════════════════
//  qis_barrier.v — 屏障同步控制器
//  - 多 PCU 同步: 当所有活跃 PCU 都到达 barrier 后才推进
//  - 单 PCU 模式: BARRIER 立即推进 PC, barrier_cnt + 1
//  - barrier_cnt 严格递增
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_barrier (
    input  wire                       clk,
    input  wire                       rst_n,

    input  wire                       barrier_in,    // 本 PCU 到达屏障
    input  wire [`QIS_PCU_N-1:0]      pcu_arrived,   // 所有 PCU 到达掩码
    input  wire                       pcu_active,    // 本 PCU 是否活跃

    input  wire [7:0]                 spatial_entropy,   // 空间熵
    input  wire [7:0]                 temporal_entropy,  // 时间熵
    input  wire [7:0]                 modal_entropy,     // 模态熵

    output reg                        barrier_out,   // 屏障已通过
    output wire [`QIS_BC_W-1:0]       barrier_cnt,
    output reg                        stall,         // 流水线暂停

    output reg [7:0]                  barrier_h,     // 势垒高度
    output reg [7:0]                  barrier_w,     // 势垒宽度
    output reg [2:0]                  barrier_qbits, // 量子比特数
    output reg [1:0]                  barrier_power  // 功率等级
);

    reg [`QIS_BC_W-1:0] cnt;
    reg                 pending;

    assign barrier_cnt = cnt;

    wire [9:0] H_total = ({spatial_entropy, 2'd0} * 10'd102 >> 8) +
                         (temporal_entropy * 10'd77 >> 8) +
                         (modal_entropy * 10'd77 >> 8);
    wire [7:0] entropy_byte = H_total[9:2];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt    <= 0;
            pending <= 0;
            barrier_out <= 0;
            stall  <= 0;
            barrier_h   <= 8'd128;
            barrier_w   <= 8'd128;
            barrier_qbits <= 3'd4;
            barrier_power <= 2'd1;
        end else begin
            barrier_out <= 0;
            stall <= 0;

            if (barrier_in) begin
                pending <= 1;
                stall    <= 1;

                if (entropy_byte < 8'd64) begin
                    barrier_h <= 8'd64;
                    barrier_w <= 8'd32;
                    barrier_qbits <= 3'd6;
                    barrier_power <= 2'd0;
                end else if (entropy_byte < 8'd128) begin
                    barrier_h <= 8'd128;
                    barrier_w <= 8'd64;
                    barrier_qbits <= 3'd4;
                    barrier_power <= 2'd1;
                end else if (entropy_byte < 8'd192) begin
                    barrier_h <= 8'd192;
                    barrier_w <= 8'd96;
                    barrier_qbits <= 3'd3;
                    barrier_power <= 2'd2;
                end else begin
                    barrier_h <= 8'd255;
                    barrier_w <= 8'd128;
                    barrier_qbits <= 3'd2;
                    barrier_power <= 2'd3;
                end
            end

            if (pending) begin
                if (pcu_arrived == {`QIS_PCU_N{1'b1}}) begin
                    cnt    <= cnt + 1;
                    pending <= 0;
                    barrier_out <= 1;
                    stall  <= 0;
                end else begin
                    stall <= 1;
                end
            end
        end
    end

endmodule
