`timescale 1ns/1ps
// barrier_ctrl.v — 势垒自适应精度控制器 (方案A: DVFS-like)
// M理论落地: 膜振动频率/相位 → 计算精度与任务复杂度 → MQX自适应量化
// 物理等价: 按需调整隧穿势垒 = 物理层DVFS
// 4档精度: BIT8/BIT16/BIT32/BIT64, 由波场熵驱动
//
// B-S4 修复记录 (2026-05-30):
//   - H_s_w/H_t_w/H_m_w 位宽 [9:0]→[15:0] 修复乘法截断bug
//   - H_total [9:0]→[15:0] 确保累加不溢出
//   - 阈值 256/512/768→64/128/192 匹配正确的 8-bit H_total 范围
//   - FSM 合并 Stage 1-3 避免 NBA 流水线陷阱
module barrier_ctrl (
    input clk, rst_n,
    input [7:0] spatial_entropy,    // H_s 空间熵 (0-255)
    input [7:0] temporal_entropy,   // H_t 时间熵 (0-255)
    input [7:0] modal_entropy,      // H_m 模态熵 (0-255)
    input       update,             // 触发更新
    output reg [7:0] barrier_height, // 势垒高度 h (0-255 → 0.1-5.0)
    output reg [7:0] barrier_width,  // 势垒宽度 w (0-255 → 0.1-3.0nm)
    output reg [2:0] quant_bits,     // 量化位宽: 3=8b, 4=16b, 5=32b, 6=64b
    output reg [1:0] power_level,    // 功耗档位: 0=低 1=中 2=高 3=极高
    output reg       ready,
    output reg [7:0] debug
);
    reg [15:0] H_s_w, H_t_w, H_m_w;  // 加权熵中间乘积 (max 26010, need 16-bit)
    reg [15:0] H_total;              // 融合熵累加 (max 65280, need 16-bit)
    reg [3:0]  fsm;

    // ── FSM: 空闲→加权融合+阈值判定→输出 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            barrier_height <= 8'd64;   // 默认 h=1.0
            barrier_width  <= 8'd64;   // 默认 w=1.0
            quant_bits     <= 3'd4;    // 默认 BIT16
            power_level    <= 2'd1;    // 默认中功耗
            H_total        <= 0;
            H_s_w          <= 0;
            H_t_w          <= 0;
            H_m_w          <= 0;
            fsm            <= 0;
            ready          <= 0;
            debug          <= 0;
        end else begin
            ready <= 0;
            case (fsm)
                // Stage 0: 空闲等待更新触发
                0: begin
                    if (update) begin
                        fsm <= 1;
                        debug <= 1;
                    end
                end
                // Stage 1-3 merged: 加权融合+求和+阈值判定 (单周期阻塞赋值)
                // H_total = (H_s*0.4 + H_t*0.3 + H_m*0.3) ∈ [0, 255]
                1, 2, 3: begin
                    H_s_w = spatial_entropy * 102;   // *0.4*256
                    H_t_w = temporal_entropy * 77;   // *0.3*256
                    H_m_w = modal_entropy * 77;      // *0.3*256
                    H_total = (H_s_w + H_t_w + H_m_w) >> 8;
                    if (H_total > 16'd192) begin
                        barrier_height <= 8'd128;
                        barrier_width  <= 8'd102;
                        quant_bits     <= 3'd6;
                        power_level    <= 2'd3;
                    end else if (H_total > 16'd128) begin
                        barrier_height <= 8'd92;
                        barrier_width  <= 8'd77;
                        quant_bits     <= 3'd5;
                        power_level    <= 2'd2;
                    end else if (H_total > 16'd64) begin
                        barrier_height <= 8'd64;
                        barrier_width  <= 8'd64;
                        quant_bits     <= 3'd4;
                        power_level    <= 2'd1;
                    end else begin
                        barrier_height <= 8'd26;
                        barrier_width  <= 8'd26;
                        quant_bits     <= 3'd3;
                        power_level    <= 2'd0;
                    end
                    fsm <= 4;
                    debug <= 3;
                end
                // Stage 4: 稳定输出
                4: begin
                    ready <= 1;
                    fsm <= 0;
                    debug <= 5;
                end
            endcase
        end
    end
endmodule