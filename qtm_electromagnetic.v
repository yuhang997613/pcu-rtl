// ═══════════════════════════════════════════════════════════════
//  QTM_EM.v — 电磁域 (QTM Electromagnetic Domain) 子模块
//  EM: 微波谐振腔 + Rabi 频率控制 + 脉冲整形
//  对接 EMQ_RABI / EMQ_CPMG 指令
//  面积: 12.0 × 10.0 = 120 μm² @ 7nm (含 LC tank + DRAG 整形)
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module qtm_electromagnetic (
    input  wire                       clk,
    input  wire                       rst_n,

    // EM 谐振腔配置
    input  wire [2:0]                 pulse_shape,       // 0=SQ, 1=GAUSS, 2=DRAG, 3=CPMG, 4=RABI
    input  wire [7:0]                 rabi_freq,         // Rabi 频率 × 100 (kHz, 0-25.5 MHz)
    input  wire [15:0]                pulse_dur_ns,      // 脉冲持续时间 (ns)
    input  wire [7:0]                 drag_alpha,        // DRAG 系数 × 256

    // 5 域输入
    input  wire [7:0]                 hk_eff_in,         // 来自 M 域, 各向异性场
    input  wire [7:0]                 hk_factor,         // 来自 Th 域, 温度因子
    input  wire [3:0]                 pulse_count_in,    // 脉冲计数 (0-15)

    // 输出 (到 M/Q 域)
    output reg  [7:0]                 h_eff,             // 有效场 (mT)
    output reg  [7:0]                 omega_rabi,        // 实际 Rabi 频率 (kHz)
    output reg  [7:0]                 phase_acc,         // 相位累加 (弧度 × 16)
    output reg                        emq_active,        // EMQ 指令激活
    output reg                        rabi_pi,           // π 脉冲完成
    output reg  [3:0]                 pulse_count_out,   // 脉冲计数
    output reg  [`QIS_GPR_W-1:0]      emq_result,

    // 调试
    output wire [31:0]                pcu_em_id
);

    // 内部: 脉冲时序
    reg [15:0] pulse_counter;     // 当前脉冲已持续 ns
    reg [7:0]  phase;             // 0-255 (2π = 256)
    reg        pi_detect;
    reg [3:0]  cpmg_n;            // CPMG 序列 N

    assign pcu_em_id = 32'h5154_4D45;  // "QTME" ASCII

    // π 脉冲: 持续时间 = π / (2π × Rabi) = 1/(2 × Rabi)
    // Rabi in kHz, 简化: π_us = 500 / Rabi_kHz (单位 us)
    wire [15:0] pi_us = (rabi_freq > 0) ? (16'd500 / {8'd0, rabi_freq}) : 16'd0;
    wire [15:0] pi_ns = pi_us * 16'd1000;

    // 实际 omega (Hz 简化, 单位 kHz)
    wire [7:0] omega_actual = rabi_freq;

    // [RCM-v4 2026-10-21] E→M 链缺陷修复：
    //   原式 h_eff <= (hk_eff_in * hk_factor) >> 8 在 Verilog 中按 8-bit
    //   自决定宽度计算，(192*255) mod 256 = 224 → >>8 = 0，h_eff 恒为 0，
    //   导致 E→M 反馈链零传导。改为显式 16-bit 乘积取高字节
    //   （与 qtm_magnetic hk_calc 的修复同一类）。
    
wire [15:0] hk_prod = hk_eff_in * hk_factor;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            h_eff         <= 8'd0;
            omega_rabi    <= 8'd0;
            phase_acc     <= 8'd0;
            emq_active    <= 1'b0;
            rabi_pi       <= 1'b0;
            pulse_count_out <= 4'd0;
            emq_result    <= 32'd0;
            pulse_counter <= 16'd0;
            phase         <= 8'd0;
            cpmg_n        <= 4'd0;
            pi_detect     <= 1'b0;
        end else begin
            emq_active <= 1'b0;
            rabi_pi    <= 1'b0;

            if (pulse_dur_ns > 0) begin
                emq_active <= 1'b1;
                pulse_counter <= pulse_counter + 1;

                // ── 1. 计算有效场 ──
                // H_eff = hk_eff × hk_factor / 256  (16-bit 乘积取高字节)
                h_eff <= hk_prod[15:8];

                // ── 2. 实际 Rabi 频率 (考虑脉冲整形) ──
                case (pulse_shape)
                    3'd0: omega_rabi <= omega_actual;                              // Square
                    3'd1: omega_rabi <= (omega_actual * 8'd200) >> 8;              // Gauss
                    3'd2: omega_rabi <= (omega_actual * 8'd180) >> 8;              // DRAG
                    3'd3: omega_rabi <= (omega_actual * 8'd160) >> 8;              // CPMG
                    3'd4: omega_rabi <= omega_actual;                              // RABI
                    default: omega_rabi <= omega_actual;
                endcase

                // ── 3. 相位累加 (2π / pi_ns 步进) ──
                // 简化: phase += 1 per ns (实际按 2π/T)
                if (pulse_counter[9:0] == 10'd0) begin
                    phase <= phase + 8'd16;  // 每 1024 ns 增 1 圈
                    if (phase > 8'd240) phase <= 8'd0;
                end

                // ── 4. π 脉冲检测 ──
                if ((pulse_counter + 16'd1) >= pi_ns) begin
                    rabi_pi <= 1'b1;
                    pulse_counter <= 16'd0;
                    pulse_count_out <= pulse_count_out + 1;
                end

                // ── 5. 结果输出 ──
                emq_result <= {h_eff, omega_rabi, phase, pulse_count_out, hk_eff_in};
            end
        end
    end

endmodule
