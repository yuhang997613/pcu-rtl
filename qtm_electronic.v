// ═══════════════════════════════════════════════════════════════
//  qtm_electronic.v — 电域 (QTM Electronic Domain) 子模块
//  E: 隧穿电流 + TIA + 漏电流 + 偏压依赖 + 电-磁耦合因子
//  对接 TTC / TTM / TTQ 指令 + 5 域 E→M 耦合
//  面积: 6.0 × 5.0 = 30 μm² @ 7nm (含 G_MTJ 简模型)
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module qtm_electronic (
    input  wire                       clk,
    input  wire                       rst_n,

    // 模拟前端输入
    input  wire [7:0]                 tia_in_p,          // TIA 正端 (mV 折算)
    input  wire [7:0]                 tia_in_n,          // TIA 负端
    input  wire [7:0]                 bias_v,            // 偏置电压 (mV)
    input  wire                       emq_active,        // 电磁域活动 (1=隧穿期间)

    // 输出 (到 M 域 / Q 域 / FSM_5D)
    output reg  [15:0]                read_current,      // 读电流 (pA, 16-bit)
    output reg  [15:0]                tunneling_ua,      // 隧穿电流 (μA, 16-bit)
    output reg  [7:0]                 gate_leakage,      // 栅漏电 (nA, 8-bit)
    output reg  [7:0]                 em_factor,         // 电-磁耦合因子 (×256)

    // 调试
    output wire [31:0]                pcu_e_id
);

    // ── 内部参数: MTJ 电导 G(θ,φ) 简模型 ──
    // G_MTJ(θ) = G_P · (1 + P² cos θ) / 2
    // θ = pi · mx_norm (磁化倾角, 用 8-bit 编码)
    localparam [7:0] G_P_MIN = 8'd64;    // 1/4 满电导
    localparam [7:0] G_P_MAX = 8'd192;   // 3/4 满电导 (TMR ≈ 200%)

    // 内部状态
    reg [7:0]  g_mtj;          // MTJ 电导 (8-bit, 编码 G_P)
    reg [15:0] i_tunnel_acc;   // 隧穿电流累加
    reg [7:0]  mx_angle;       // M 域 mx 倾角 (0-255 = 0-π)
    reg [3:0]  cycle_count;    // 周期计数 (稳定判定)

    assign pcu_e_id = 32'h5154_4D45;  // "QTME" (E 域, ASCII)

    // ── 漏电流模型: I_leak = V_bias · 1pA/mV (简) ──
    wire [7:0] bias_x1 = bias_v;          // 偏压直接 (8-bit)
    wire [7:0] leak_n  = bias_x1 >> 2;    // 1/4 偏压作为漏电 (8-bit)

    // ── G_MTJ 倾角依赖: cos(θ) ≈ (255 - 2·θ) / 256 ──
    // 简化: g_mtj = G_P_MIN + (G_P_MAX - G_P_MIN) · (256 - mx_angle) / 256
    wire [7:0] g_polar = mx_angle ^ 8'hFF;       // 256 - mx_angle (8-bit wrap)
    wire [7:0] g_range = G_P_MAX - G_P_MIN;      // 128
    wire [7:0] g_dyn   = (g_polar * g_range) >> 8;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            read_current   <= 16'd0;
            tunneling_ua   <= 16'd0;
            gate_leakage   <= 8'd0;
            em_factor      <= 8'd128;     // 0.5 (初始)
            g_mtj          <= G_P_MIN;
            i_tunnel_acc   <= 16'd0;
            mx_angle       <= 8'd128;     // π/2 倾角 (垂直)
            cycle_count    <= 4'd0;
        end else begin
            // ── 1. 读电流 (差分 TIA) ──
            // I_read = (tia_in_p - tia_in_n) × K (放大)
            read_current <= {8'd0, (tia_in_p - tia_in_n), 8'd0};

            // ── 2. MTJ 电导动态 (倾角依赖) ──
            g_mtj <= G_P_MIN + g_dyn;

            // ── 3. 隧穿电流: I_t = V_bias · G_MTJ ──
            // 16-bit 结果: bias_v(8) * g_mtj(8) >> 0
            i_tunnel_acc <= {8'd0, bias_v} * {8'd0, g_mtj};
            tunneling_ua <= {8'd0, bias_v} * {8'd0, g_mtj};

            // ── 4. 漏电流 ──
            gate_leakage <= leak_n;

            // ── 5. 电-磁耦合因子 ──
            // em_factor 反映 E 域对 M 域的耦合强度: 与偏压和倾角相关
            // 简化: em_factor = 128 + (bias_v - mx_angle) / 2
            em_factor <= 8'd128 + ((bias_v - mx_angle) >> 1);

            // ── 6. mx_angle 周期更新 (来自 M 域反馈, 这里模拟) ──
            if (emq_active) begin
                mx_angle <= mx_angle + 8'd1;     // 简化: 翻转期倾角连续变化
            end

            // ── 7. 周期计数 ──
            if (cycle_count < 4'hF)
                cycle_count <= cycle_count + 1;
        end
    end

endmodule
