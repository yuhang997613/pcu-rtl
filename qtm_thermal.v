// ═══════════════════════════════════════════════════════════════
//  QTM_TH.v — 热域 (QTM Thermal Domain) 子模块
//  Th: 温度监测 + 微流道控制 + 自适应阈值
//  对接 BARRIER 屏障 + 热-磁-量子反馈
//  面积: 8.0 × 6.0 = 48 μm² @ 7nm
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module qtm_thermal (
    input  wire                       clk,
    input  wire                       rst_n,

    // 5 域输入 (温度源)
    input  wire [7:0]                 delta_t_optical,  // 来自 P 域, 0.1°C/LSB
    input  wire [7:0]                 delta_t_joule,     // 来自 E 域
    input  wire [7:0]                 delta_t_quench,    // 来自 Q 域 (退相干耗散热)

    // 散热控制
    input  wire                       microchannel_on,   // 1=微流道液冷开启
    input  wire [3:0]                 coolant_flow_rate, // 0-15 流量档位
    input  wire [7:0]                 ambient_temp,      // 环境温度

    // 阈值配置
    input  wire [7:0]                 th_trip_high,      // 高温告警 (默认 85°C)
    input  wire [7:0]                 th_trip_crit,      // 临界高温 (默认 105°C)

    // 输出
    output reg  [7:0]                 temperature_out,   // 0.1°C/LSB (300.0K = 27°C)
    output reg  [7:0]                 delta_t_total,     // 总温升
    output reg                        th_alarm_high,     // 高温告警
    output reg                        th_alarm_crit,     // 临界告警
    output reg                        th_stable,         // 温度稳定标志

    // 反馈输出 (到 M 域: 热磁效应 / Q 域: T₁/T₂ 调整)
    output reg  [7:0]                 hk_temp_factor,    // H_k 温度因子 ×256
    output reg  [7:0]                 t1_factor,         // T₁ 温度因子 ×256
    output reg  [7:0]                 t2_factor,         // T₂ 温度因子 ×256

    // 调试
    output wire [31:0]                pcu_thermal_id
);

    // 内部: 8-bit 温升累加
    reg [7:0] delta_t_reg;
    reg [11:0] history_avg;  // 4 周期滑动平均
    reg [3:0]  stable_count;

    assign pcu_thermal_id = 32'h5154_4D54;  // "QTMT" ASCII

    // 温升限幅: 8-bit
    wire [7:0] sum_delta_t = delta_t_optical + delta_t_joule + delta_t_quench;

    // 散热时间常数 (1+flow/16) → 温升除以 (1 + flow/4)
    wire [3:0] cool_div = {1'b0, coolant_flow_rate[3:1]} + 4'd1;

    // [RCM-v4 2026-10-21] 定点饱和：原式 8'hFF - delta_t_reg 在 delta_t_reg > 255
    // 时无符号下溢回绕，温度因子会从最小值跳回大值（非物理）。此处把被减量
    // 饱和到 200，使因子有下限 55，且在当前工况（delta_t 远小于 200）行为不变。
    wire [7:0] dt_half_sat = ((delta_t_reg >> 1) > 8'd200) ? 8'd200 : (delta_t_reg >> 1);
    wire [7:0] dt_full_sat = (delta_t_reg > 8'd200) ? 8'd200 : delta_t_reg;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            temperature_out <= 8'd27;     // 27°C ~ 300K (常量, 适配异步复位)
            delta_t_total   <= 8'd0;
            th_alarm_high   <= 1'b0;
            th_alarm_crit   <= 1'b0;
            th_stable       <= 1'b0;
            delta_t_reg     <= 8'd0;
            hk_temp_factor  <= 8'hFF;  // 1.0
            t1_factor       <= 8'hFF;
            t2_factor       <= 8'hFF;
            history_avg     <= 12'd0;
            stable_count    <= 4'd0;
        end else begin
            // ── 1. 累加温升 ──
            delta_t_reg <= delta_t_reg + sum_delta_t;

            // ── 2. 散热 (每个周期下降 cool_div) ──
            if (microchannel_on) begin
                if (delta_t_reg > cool_div)
                    delta_t_reg <= delta_t_reg - cool_div;
                else
                    delta_t_reg <= 8'd0;
            end else begin
                // 自然散热, 慢
                if (delta_t_reg[7])
                    delta_t_reg <= 8'd0;
                else if (delta_t_reg > 4'd2)
                    delta_t_reg <= delta_t_reg - 4'd2;
            end

            // ── 3. 输出温度 ──
            temperature_out <= ambient_temp + delta_t_reg;
            delta_t_total   <= delta_t_reg;

            // ── 4. 告警 ──
            th_alarm_high <= (temperature_out > th_trip_high);
            th_alarm_crit <= (temperature_out > th_trip_crit);

            // ── 5. 稳定判定 (4 周期内 ΔT 变化 < 4 LSB) ──
            // 4 周期滑动平均: 每次移入 2 bit, 4 周期填满 8 bit
            // [11:4] = 4 周期前的 8-bit 数据, [7:0] = 当前 8-bit 数据
            history_avg <= {history_avg[9:0], delta_t_reg[1:0]};
            if (history_avg[11:4] == history_avg[7:0])
                stable_count <= stable_count + 1;
            else
                stable_count <= 4'd0;
            th_stable <= (stable_count == 4'hF);

            // ── 6. 反馈因子 (温度上升, 因子下降, 饱和减法) ──
            // H_k(T) = H_k(0) × (1 - (T/1200)^1.5)
            hk_temp_factor <= 8'hFF - dt_half_sat;
            t1_factor      <= 8'hFF - dt_full_sat;
            t2_factor      <= 8'hFF - dt_half_sat;
        end
    end

endmodule
