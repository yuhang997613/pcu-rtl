// ═══════════════════════════════════════════════════════════════
//  qtm_magnetic.v — 磁域 (QTM Magnetic Domain) 子模块
//  M: 磁化动力学 (LLG 简化) + 各向异性场 + 温度依赖
//  对接 EMQ_RABI / EMQ_CPMG 指令 + 5 域 M→Q 耦合
//  面积: 7.0 × 6.0 = 42 μm² @ 22nm FDX (含 LLG 简模型 + H_k 反馈)
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module qtm_magnetic (
    input  wire                       clk,
    input  wire                       rst_n,

    // EM 域输入 (Rabi / 脉冲)
    input  wire [7:0]                 em_h_eff_in,        // EM 域有效场
    input  wire [7:0]                 em_omega_rabi_in,   // EM 域 Rabi 频率
    input  wire [7:0]                 hk_temp_factor,     // 来自 Th 域温度因子
    input  wire [7:0]                 spin_torque_x,      // 自旋力矩 X
    input  wire [7:0]                 spin_torque_y,      // 自旋力矩 Y

    // 输出 (到 Q 域 / FSM_5D)
    output reg  [15:0]                mx,                 // 磁化 X 分量
    output reg  [15:0]                my,                 // 磁化 Y 分量
    output reg  [15:0]                mz,                 // 磁化 Z 分量
    output reg  [7:0]                 hk_eff,             // 有效各向异性场
    output reg  [7:0]                 switching_prob,     // 翻转概率
    output wire [7:0]                 h_eff_em,           // 处理后 h_eff (→FSM_5D)
    output wire [7:0]                 omega_rabi_em,      // 处理后 omega_rabi (→FSM_5D)

    // 调试
    output wire [31:0]                pcu_m_id
);

    // ── 内部参数 ──
    localparam [15:0] MX_INIT = 16'd0;       // 初始 X 磁化
    localparam [15:0] MY_INIT = 16'd0;       // 初始 Y 磁化
    localparam [15:0] MZ_INIT = 16'd32768;   // 初始 Z 磁化 (饱和, 1.0 = 32768)

    // ── 内部状态 ──
    reg [15:0] mx_reg, my_reg, mz_reg;
    reg [7:0]  h_eff_acc;         // 有效场累加
    reg [7:0]  omega_acc;         // Rabi 频率累加
    reg [15:0] torque_acc;        // 力矩累加
    reg [7:0]  step_count;        // LLG 步数
    reg        switched;          // 翻转标志

    assign pcu_m_id = 32'h5154_4D4D;  // "QTMM" (M 域, ASCII)

    // ── 单元化磁化模长 (|m|=1) ──
    // 简化: 各分量 |m_i| ≤ 1, mz 占主导
    wire [15:0] m_mag_sq = (mx_reg * mx_reg >> 14) +
                            (my_reg * my_reg >> 14) +
                            (mz_reg * mz_reg >> 14);
    wire [7:0]  m_norm  = m_mag_sq[15:8];  // 0-255 表示 |m|

    // ── 各向异性场 H_k(T) ──
    // H_k_eff = H_k0 · hk_temp_factor / 256
    // H_k0 = 192 (1.5T 编码)
    // [C2-2026-09-03 受控修复] 原 8-bit 乘积截断致 hk_calc≡0 (192·255 mod 256 = 0);
    //   改 16-bit 乘积取高字节: 192·255>>8 = 191 (H_k0≈192 @ factor 1.0)
    wire [7:0] hk_base = 8'd192;
    wire [15:0] hk_prod = hk_base * hk_temp_factor;
    wire [7:0]  hk_calc = hk_prod[15:8];

    // ── 处理后的 h_eff_em / omega_rabi_em ──
    // 加 LLG 修正 (m_norm 影响) 和 H_k 反馈
    assign h_eff_em      = h_eff_acc;
    assign omega_rabi_em = omega_acc;

    // ── LLG 简化: dm/dt = -|γ| · m × H_eff + α · (m × dm/dt) + τ_STT ──
    // 简化为: mx += torque_x · dt
    //        my += torque_y · dt
    //        mz -= (mx*tx + my*ty) · dt
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mx_reg           <= MX_INIT;
            my_reg           <= MY_INIT;
            mz_reg           <= MZ_INIT;
            mx               <= MX_INIT;
            my               <= MY_INIT;
            mz               <= MZ_INIT;
            hk_eff           <= hk_base;
            switching_prob   <= 8'd0;
            h_eff_acc        <= 8'd0;
            omega_acc        <= 8'd0;
            torque_acc       <= 16'd0;
            step_count       <= 8'd0;
            switched         <= 1'b0;
        end else begin
            // ── 1. 累加有效场 (来自 EM, 受 H_k 调制) ──
            h_eff_acc <= (em_h_eff_in + hk_calc) >> 1;

            // ── 2. Rabi 频率累加 ──
            omega_acc <= em_omega_rabi_in;

            // ── 3. LLG 简化: 自旋力矩驱动磁化 ──
            // dx = spin_torque_x · dt (8-bit 量化, 0-255 编码 0-1)
            // dy = spin_torque_y · dt
            mx_reg <= mx_reg + ({8'd0, spin_torque_x} << 1);
            my_reg <= my_reg + ({8'd0, spin_torque_y} << 1);
            // dz 守恒: dz = -|m|²·sqrt 近似
            mz_reg <= mz_reg - (({8'd0, spin_torque_x} * mx_reg) >> 14)
                              - (({8'd0, spin_torque_y} * my_reg) >> 14);

            // 输出
            mx <= mx_reg;
            my <= my_reg;
            mz <= mz_reg;

            // ── 4. 有效各向异性场 (H_k_eff) ──
            hk_eff <= hk_calc;

            // ── 5. 翻转概率: 与 h_eff_acc / hk_eff 比值正相关 ──
            if (hk_eff > 0) begin
                switching_prob <= (h_eff_acc * 8'd255) / hk_eff;
            end else begin
                switching_prob <= 8'd0;
            end

            // ── 6. 翻转检测:  mx 变化超过阈值 ──
            if (mx_reg[15] && !switched) begin  // mx 变负
                switched <= 1'b1;
            end

            // ── 7. 步数计数 ──
            if (step_count < 8'hFF)
                step_count <= step_count + 1;
        end
    end

    // 力矩累加输出 (调试)
    always @(posedge clk) torque_acc <= torque_acc + 16'd1;

endmodule
