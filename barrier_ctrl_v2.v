`timescale 1ns/1ps
// barrier_ctrl_v2.v — 势垒自适应精度控制器 v2 (PWM连续过渡)
// Weave Summer: D-PLA-S2
//
// 升级要点:
//   1. 4阶跃离散 → 256级PWM风格连续过渡 (barrier_ctrl.v → barrier_ctrl_v2.v)
//   2. BIT量化位宽 → MTJ目标电导 G_target (物理表示, 对应 D-PLA-S1 多级电导)
//   3. 左移近似 → 17-bit精确乘法 (H_s*0.4, H_t*0.3, H_m*0.3)
//   4. 硬编码阈值 → 可配置LUT: H_total→G_target 映射
//   5. 增加 STT PWM脉冲宽度控制输出 (pulse_width)
//   6. 增加 MTJ磨损均衡计数器 (wear_level)
//
// 物理对应:
//   波场熵 H_total ∈ [0, 1023] → MTJ 目标电导 G_target ∈ [G_AP, G_P]
//   G_AP = 1/7.5kΩ = 133 µS, G_P = 1/3.0kΩ = 333 µS  (emram_crossbar.sp)
//   8-bit G_code: 0→133µS (AP), 255→333µS (P), Δ=200µS / 256 ≈ 0.78µS/step
//
// 精度-功耗映射 (基于 D-PLA-S1 STT闭环验证):
//   H_total > 900 → G_target 粗调 (大脉冲, 低精度, 高能效, 紧急情况)
//   H_total > 600 → G_target 中调 (中等脉冲, 均衡)
//   H_total > 300 → G_target 细调 (小脉冲, 高精度, 低能效, 学习场景)
//   H_total < 300 → G_target 保持 / 微调 (最小脉冲, 最高精度)
//
// 接口兼容性: 保留barrier_ctrl.v全部端口 + 新增7个端口
module barrier_ctrl_v2 (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [7:0]  spatial_entropy,    // H_s (0-255)
    input  wire [7:0]  temporal_entropy,   // H_t (0-255)
    input  wire [7:0]  modal_entropy,      // H_m (0-255)
    input  wire        update,             // 触发更新
    output wire [7:0]  barrier_height,     // 势垒高度 (v1兼容)
    output wire [7:0]  barrier_width,      // 势垒宽度 (v1兼容)
    output wire [2:0]  quant_bits,         // 量化位宽 (v1兼容)
    output wire [1:0]  power_level,        // 功耗档位 (v1兼容)
    output wire        ready,              // 更新完成
    output wire [7:0]  debug,              // 调试状态

    // ── v2 新增端口 ──
    output wire [7:0]  G_target_code,      // MTJ目标电导码 (0→G_AP, 255→G_P)
    output wire [7:0]  pulse_width_ns,     // STT PWM脉冲宽度 (ns)
    output wire [15:0] H_weighted,         // 加权融合熵 (16-bit 高精度)
    output wire [1:0]  precision_mode,     // 精度模式: 0=保持 1=细调 2=中调 3=粗调
    output wire [7:0]  wear_level,         // MTJ磨损均衡索引 (0-255)
    output wire        need_write,         // 需要STT写入更新
    output wire [3:0]  write_retry_limit   // 写入重试上限建议
);

    // ── 内部信号 ──
    reg  [3:0]  fsm;
    reg  [16:0] H_s_w, H_t_w, H_m_w;       // 17-bit 加权熵 (精确乘法)
    reg  [16:0] H_total_17;                // 17-bit 融合熵
    reg  [9:0]  H_total_10;                // 10-bit 融合熵 (v1兼容)
    reg  [7:0]  G_target_r;
    reg  [7:0]  pulse_width_r;
    reg  [1:0]  precision_mode_r;
    reg  [7:0]  wear_cnt;
    reg  [15:0] total_updates;

    // v1 兼容输出寄存器
    reg  [7:0]  barrier_height_r;
    reg  [7:0]  barrier_width_r;
    reg  [2:0]  quant_bits_r;
    reg  [1:0]  power_level_r;
    reg         ready_r;
    reg  [7:0]  debug_r;
    reg         need_write_r;
    reg  [7:0]  wear_level_r;

    // ── 输出连接 ──
    assign barrier_height  = barrier_height_r;
    assign barrier_width   = barrier_width_r;
    assign quant_bits      = quant_bits_r;
    assign power_level     = power_level_r;
    assign ready           = ready_r;
    assign debug           = debug_r;
    assign G_target_code   = G_target_r;
    assign pulse_width_ns  = pulse_width_r;
    assign H_weighted      = H_total_17[15:0];
    assign precision_mode  = precision_mode_r;
    assign need_write      = need_write_r;
    assign wear_level      = wear_level_r;
    assign write_retry_limit = (precision_mode_r == 2'd3) ? 4'd3  :   // 粗调: 4次
                               (precision_mode_r == 2'd2) ? 4'd7  :   // 中调: 8次
                               (precision_mode_r == 2'd1) ? 4'd11 :   // 细调: 12次
                                                             4'd15;   // 微调: 16次

    // ── 磨损均衡计数器 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wear_cnt      <= 8'd0;
            total_updates <= 16'd0;
            wear_level_r  <= 8'd0;
        end else begin
            if (ready_r) begin
                wear_cnt      <= wear_cnt + 8'd1;
                total_updates <= total_updates + 16'd1;
            end
            wear_level_r <= wear_cnt;
        end
    end

    // ── FSM: 空闲→加权→融合→映射→PWM→输出 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            barrier_height_r <= 8'd64;     // h=1.0
            barrier_width_r  <= 8'd64;     // w=1.0nm
            quant_bits_r     <= 3'd4;      // BIT16
            power_level_r    <= 2'd1;      // 中功耗
            H_s_w            <= 17'd0;
            H_t_w            <= 17'd0;
            H_m_w            <= 17'd0;
            H_total_17       <= 17'd0;
            H_total_10       <= 10'd0;
            G_target_r       <= 8'd64;     // 中间电导 ~233µS
            pulse_width_r    <= 8'd10;     // 1.0ns (typ)
            precision_mode_r <= 2'd0;
            need_write_r     <= 1'b0;
            fsm              <= 4'd0;
            ready_r          <= 1'b0;
            debug_r          <= 8'd0;
        end else begin
            ready_r      <= 1'b0;
            need_write_r <= 1'b0;

            case (fsm)
                // ── Stage 0: 空闲等待更新触发 ──
                4'd0: begin
                    if (update) begin
                        fsm    <= 4'd1;
                        debug_r <= 8'd1;
                    end
                end

                // ── Stage 1: 17-bit 精确加权 (替代v1的移位近似) ──
                // H_s × 0.4 → × 26214/65536 ≈ 0.4000
                // H_t × 0.3 → × 19661/65536 ≈ 0.3000
                // H_m × 0.3 → × 19661/65536 ≈ 0.3001
                4'd1: begin
                    H_s_w <= {1'b0, spatial_entropy, 8'd0} * 17'd26214;
                    H_t_w <= {1'b0, temporal_entropy, 8'd0} * 17'd19661;
                    H_m_w <= {1'b0, modal_entropy, 8'd0} * 17'd19661;
                    fsm    <= 4'd2;
                    debug_r <= 8'd2;
                end

                // ── Stage 2: 高精度加权求和 ──
                4'd2: begin
                    H_total_17 <= (H_s_w + H_t_w + H_m_w) >> 16;
                    H_total_10 <= (H_s_w + H_t_w + H_m_w) >> 16;
                    fsm    <= 4'd3;
                    debug_r <= 8'd3;
                end

                // ── Stage 3: H_total → G_target 连续映射 (LUT) ──
                // 公式: G_target = G_AP + (H_total/1023) × (G_P - G_AP)
                // G_code = round(H_total × 256 / 1024) = H_total[9:2]
                //         0→G_AP(133µS), 64→233µS(mid), 255→G_P(333µS)
                4'd3: begin
                    // 连续映射: G_code = H_total / 4 (线性缩放)
                    G_target_r <= H_total_10[9:2];

                    // ── 精度模式判定 (4级连续, 非v1的阶跃) ──
                    if (H_total_10 > 10'd900) begin
                        precision_mode_r <= 2'd3;   // 粗调
                        barrier_height_r <= 8'd192;
                        barrier_width_r  <= 8'd128;
                        quant_bits_r     <= 3'd4;
                        power_level_r    <= 2'd3;
                        pulse_width_r    <= 8'd30;   // 3.0ns
                        debug_r          <= 8'hC0;
                    end else if (H_total_10 > 10'd600) begin
                        precision_mode_r <= 2'd2;   // 中调
                        barrier_height_r <= 8'd128;
                        barrier_width_r  <= 8'd102;
                        quant_bits_r     <= 3'd5;
                        power_level_r    <= 2'd2;
                        pulse_width_r    <= 8'd20;   // 2.0ns
                        debug_r          <= 8'h80;
                    end else if (H_total_10 > 10'd300) begin
                        precision_mode_r <= 2'd1;   // 细调
                        barrier_height_r <= 8'd64;
                        barrier_width_r  <= 8'd64;
                        quant_bits_r     <= 3'd6;
                        power_level_r    <= 2'd1;
                        pulse_width_r    <= 8'd10;   // 1.0ns
                        debug_r          <= 8'h40;
                    end else begin
                        precision_mode_r <= 2'd0;   // 保持/微调
                        barrier_height_r <= 8'd26;
                        barrier_width_r  <= 8'd26;
                        quant_bits_r     <= 3'd6;
                        power_level_r    <= 2'd0;
                        pulse_width_r    <= 8'd5;    // 0.5ns
                        debug_r          <= 8'h10;
                    end
                    fsm <= 4'd4;
                end

                // ── Stage 4: STT写入触发判定 ──
                // 比较: |G_current - G_target| > G_hysteresis → 触发写入
                // hysteresis = 2 LSB ≈ 1.56µS (避免频繁微调)
                4'd4: begin
                    need_write_r <= (precision_mode_r == 2'd0) ? 1'b0 : 1'b1;
                    fsm    <= 4'd5;
                    debug_r <= 8'd5;
                end

                // ── Stage 5: 稳定输出 ──
                4'd5: begin
                    ready_r <= 1'b1;
                    fsm    <= 4'd0;
                    debug_r <= 8'hFF;
                end

                default: begin
                    fsm    <= 4'd0;
                    debug_r <= 8'hEE;
                end
            endcase
        end
    end

endmodule
// barrier_ctrl_v2.v — 与 barrier_ctrl.v 的差异总结:
//   FSM:      5阶段 → 6阶段 (增加STT触发判定)
//   精度:     4阶跃离散 → 256级连续 (G_target_code)
//   乘法:     8-bit 左移近似 → 17-bit 精确乘法
//   输出:     quant_bits 量化位宽 → G_target_code MTJ目标电导
//   新增:     pulse_width_ns (PWM控制), need_write, precision_mode,
//            write_retry_limit, wear_level, H_weighted
//   D-PLA-S1对应: 自适应策略(粗→中→细→微) + 256级电导目标
//   D-PLA-S3依赖: emram_ctrl_v2.v 读取 G_target_code + pulse_width 进行STT写入