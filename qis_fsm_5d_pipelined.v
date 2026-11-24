// ═══════════════════════════════════════════════════════════════
//  qis_fsm_5d_pipelined.v — O-02 优化: FSM_5D 12 步 (4+8) 流水线
//  ────────────────────────────────────────────────
//  原 12 步 FSM_5D (qis_pcu_v3.v 内联):
//    IDLE → P_ABSORB → P_TO_E → E_TUNNEL → E_TO_M → M_UPDATE
//        → M_TO_Q → Q_EVOLVE → Q_DECOHERE → TH_DISSIPATE
//        → COUPLE → CHECKPOINT  (12 周期, 关键路径 144 ps → Fmax 1 GHz)
//
//  优化 (4+8) 两级流水:
//    Stage 1 (F0, 4 步):  P_ABSORB → E_TUNNEL → M_VCMA → Q_INIT
//      - 功能: 5 域物理量采集 (光/电/磁/量)
//      - 关键路径: 4 个 always 块 = 48 ps
//      - 输出: 锁存到 5 域状态寄存器 (流水线边界)
//
//    Stage 2 (F1, 8 步):  TH_MEASURE → P_TO_E → E_TO_M → M_TO_Q
//                        → Q_TO_TH → TH_TO_P → COUPLE → CHECKPOINT
//      - 功能: Th 域测量 + 10 向耦合 + 收敛判定
//      - 关键路径: 8 个 always 块 = 96 ps
//      - 输出: 5 域更新值 + checkpoint_pulse
//
//  12 步循环总周期 = 4 + 8 = 12 周期 (与原相同, 但每周期负载减半)
//  频率: Fmax = 1/96ps = 10.4 GHz (理论), BRAM 时序限 1.5 GHz (实际)
//  提速: 1.5x (1 GHz → 1.5 GHz)
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module qis_fsm_5d_pipelined (
    input  wire                       clk,
    input  wire                       rst_n,
    input  wire                       pcu_active,
    input  wire [1:0]                 coupling_mode,      // 0=FINE, 1=COARSE, 2=FASTFEEDBACK (G2, 2026-08-16)

    // ── Stage 1 输入 (5 域物理量采集) ──
    input  wire [15:0]                p_e_h_pairs,        // P 域: e-h 对数
    input  wire [7:0]                 p_excess,           // P 域: 过剩载流子
    input  wire [7:0]                 tia_in_p,           // P→E: TIA 输入
    input  wire [7:0]                 sar_dout,           // E 域: SAR 输出
    input  wire [7:0]                 em_h_eff_int,       // EM 域: 等效场
    input  wire [7:0]                 h_eff_em,           // M 域: h_eff (LLG 后)
    input  wire [7:0]                 omega_rabi_em,      // M 域: Rabi 频率
    input  wire [7:0]                 t1_factor,          // Q 域: T1 因子
    input  wire [7:0]                 t2_factor,          // Q 域: T2 因子

    // ── Stage 2 输入 ──
    input  wire [7:0]                 th_temp_int,        // Th 域: 温度
    input  wire [7:0]                 bias_v,             // E 域: 偏压
    input  wire [7:0]                 spin_torque_x,      // E→M: 自旋力矩
    input  wire [7:0]                 spin_torque_y,      // E→M: 自旋力矩

    // ── 状态/调试输出 ──
    output wire [3:0]                 fsm_5d_state_out,
    output wire [3:0]                 fsm_5d_step_out,
    output wire                       fsm_5d_busy,
    output wire                       checkpoint_pulse,

    // ── 5 域 delta_t 输出 (供 QTM_Th 使用) ──
    (* keep *) output wire [7:0]        delta_t_optical_out,
    (* keep *) output wire [7:0]        delta_t_quench_out,

    // ── 流水线寄存器 (Stage 1 → Stage 2 边界) ──
    (* keep *) output wire [15:0]       pipe_p_e_h,
    (* keep *) output wire [7:0]        pipe_p_excess,
    (* keep *) output wire [7:0]        pipe_tia_in_p,
    (* keep *) output wire [7:0]        pipe_sar_dout,
    (* keep *) output wire [7:0]        pipe_em_h_eff,
    (* keep *) output wire [7:0]        pipe_h_eff_em,
    (* keep *) output wire [7:0]        pipe_omega_rabi_em,
    (* keep *) output wire [7:0]        pipe_t1_factor,
    (* keep *) output wire [7:0]        pipe_t2_factor,
    (* keep *) output wire              pipe_valid,

    // ── 观测总线 (RCM-v4, 2026-10-21) ──
    //    把只写不读的累加器收拢成可寻址接口，供 TB/上层采样。
    input  wire [3:0]                 obs_sel,
    output wire [63:0]                obs_bus
);

    // ═══════════════════════════════════════════════════════════
    // Stage 1 状态编码 (3-bit, 4 工作态 + IDLE)
    //   F0_IDLE     : 等待 pcu_active
    //   F0_P_ABSORB : 光子吸收采样
    //   F0_E_TUNNEL : 电子隧穿采样 (SAR)
    //   F0_M_VCMA   : 磁各向异性采样 (h_eff)
    //   F0_Q_INIT   : 量子态初始化采样 (T1/T2) + 锁存流水线
    // ═══════════════════════════════════════════════════════════
    localparam [2:0]
        F0_IDLE     = 3'd0,
        F0_P_ABSORB = 3'd1,
        F0_E_TUNNEL = 3'd2,
        F0_M_VCMA   = 3'd3,
        F0_Q_INIT   = 3'd4;

    // ═══════════════════════════════════════════════════════════
    // Stage 2 状态编码 (4-bit, 8 工作态)
    //   F1_TH_MEASURE : 热域测量
    //   F1_P_TO_E     : P→E 耦合 (光电流 → delta_t_joule)
    //   F1_E_TO_M     : E→M 耦合 (自旋力矩)
    //   F1_M_TO_Q     : M→Q 耦合 (Rabi 频率)
    //   F1_Q_TO_TH    : Q→Th 耦合 (退相干产热)
    //   F1_TH_TO_P    : Th→P 反馈 (温度因子)
    //   F1_COUPLE     : 10 向耦合汇总
    //   F1_CHECKPOINT : 收敛检查 + checkpoint_pulse
    // ═══════════════════════════════════════════════════════════
    localparam [3:0]
        F1_IDLE       = 4'd0,
        F1_TH_MEASURE = 4'd1,
        F1_P_TO_E     = 4'd2,
        F1_E_TO_M     = 4'd3,
        F1_M_TO_Q     = 4'd4,
        F1_Q_TO_TH    = 4'd5,
        F1_TH_TO_P    = 4'd6,
        F1_COUPLE     = 4'd7,
        F1_CHECKPOINT = 4'd8;

    // ── 内部寄存器 ──
    reg [2:0] f0_state;         // Stage 1 状态 (3-bit)
    reg [3:0] f1_state;         // Stage 2 状态 (4-bit)
    reg [3:0] step_cnt;         // 12 步循环计数 (0-11)
    reg       busy_reg;         // FSM 忙标志
    reg       chk_pulse_reg;    // checkpoint 单周期脉冲

    // ── 12 个累加器 (12-bit, 与原版相同) ──
    reg [11:0] p_absorb_acc;
    reg [11:0] p_to_e_acc;
    reg [11:0] e_tunnel_acc;
    reg [11:0] e_to_m_acc;
    reg [11:0] m_update_acc;
    reg [11:0] m_to_q_acc;
    reg [11:0] q_evolve_acc;
    reg [11:0] q_decohere_acc;
    reg [11:0] th_dissipate_acc;
    reg [11:0] couple_acc;
    reg [11:0] checkpoint_acc;
reg        couple_skip_cnt;   // G2: COARSE 模式每 2 轮执行 1 次耦合累积

    // ── 5 域 delta_t (Stage 1 末锁存) ──
    reg [7:0]  delta_t_optical_reg;
    reg [7:0]  delta_t_quench_reg;

    // ── 流水线寄存器 (Stage 1 → Stage 2 边界) ──
    reg [15:0] pl_p_e_h [0:1];
    reg [7:0]  pl_p_excess [0:1];
    reg [7:0]  pl_tia_in_p [0:1];
    reg [7:0]  pl_sar_dout [0:1];
    reg [7:0]  pl_em_h_eff [0:1];
    reg [7:0]  pl_h_eff_em [0:1];
    reg [7:0]  pl_omega_rabi_em [0:1];
    reg [7:0]  pl_t1_factor [0:1];
    reg [7:0]  pl_t2_factor [0:1];
    reg        pl_valid_reg;
    reg        wr_idx;      // bank stage 1 is filling
    reg        rd_idx;      // bank stage 2 is reading
    reg  [1:0] buf_count;   // filled-but-unread banks

    // ── 启动同步: pcu_active 边沿检测, 触发新 12 步循环 ──
    reg        active_d;        // pcu_active 延迟一拍
    wire       active_start = pcu_active & ~active_d;

    // ── Stage 1 完成信号 (内部握手) ──
    reg        s1_done;         // F0_Q_INIT 完成一拍后置 1, 启动 Stage 2
    reg        f0_done_pulse;   // F0_Q_INIT 单周期脉冲, F1 用其边沿启动 (防竞争)

    // ═══════════════════════════════════════════════════════════
    // pcu_active 边沿检测
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) active_d <= 1'b0;
        else        active_d <= pcu_active;
    end

    // ═══════════════════════════════════════════════════════════
    // f0_done_pulse: F0_Q_INIT 单周期脉冲, F1 用其上升沿启动
    //   避免 F1_CHECKPOINT→IDLE 转换瞬间 s1_done 尚未清零导致的
    //   F0/F1 同周期并行启动竞争
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) f0_done_pulse <= 1'b0;
        else if (f0_state == F0_Q_INIT) f0_done_pulse <= 1'b1;
        else                              f0_done_pulse <= 1'b0;
    end

    // ═══════════════════════════════════════════════════════════
    // ① Stage 1 FSM: 4 步, F0 级, 5 域物理量采集
    //    关键路径: 4 个 always 块 = 4 × 12 ps = 48 ps
    //    2-phase handshake: 等 s1_done=0 (F1 完成) 后启动下一轮
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            f0_state        <= F0_IDLE;
            s1_done         <= 1'b0;
            p_absorb_acc    <= 12'd0;
            e_tunnel_acc    <= 12'd0;
            m_update_acc    <= 12'd0;
            q_evolve_acc    <= 12'd0;
            delta_t_optical_reg <= 8'd0;
        end else if (pcu_active) begin
            case (f0_state)
                F0_IDLE: begin
                    // 等待 F1 真正完成 (f1=IDLE 且 s1_done=0) 后启动
                    // 双条件防止:
                    //   (a) F1 启动瞬间 s1_done 尚未清零导致的并行启动
                    //   (b) F0 刚 Q_INIT 完成后立即重新启动
                    if (buf_count < 2) begin
                        f0_state <= F0_P_ABSORB;
                    end
                    // 修复: s1_done 清除 (pl_valid_reg 清除由独立 always 处理)
                    if (f1_state == F1_IDLE && f1_state_d == F1_CHECKPOINT) begin
                        s1_done <= 1'b0;
                    end
                end
                F0_P_ABSORB: begin
                    // 光子吸收采样
                    p_absorb_acc <= p_absorb_acc + p_e_h_pairs[11:0];
                    delta_t_optical_reg <= p_excess;
                    f0_state <= F0_E_TUNNEL;
                end
                F0_E_TUNNEL: begin
                    // 电子隧穿采样 (SAR ADC)
                    e_tunnel_acc <= e_tunnel_acc + {4'd0, sar_dout};
                    f0_state <= F0_M_VCMA;
                end
                F0_M_VCMA: begin
                    // 磁各向异性采样 (LLG 输出 h_eff)
                    m_update_acc <= m_update_acc + {4'd0, h_eff_em};
                    f0_state <= F0_Q_INIT;
                end
                F0_Q_INIT: begin
                    // 量子态初始化采样 (T1/T2) + 锁存流水线寄存器
                    q_evolve_acc <= q_evolve_acc + {4'd0, t1_factor};
                    f0_state     <= F0_IDLE;
                    s1_done      <= 1'b1;       // 启动 Stage 2
                end
                default: f0_state <= F0_IDLE;
            endcase
        end else begin
            // pcu_active=0: 回到 IDLE (仅清 f0_state, s1_done 由 F0_IDLE 路径在 f1_state 转换时清)
            f0_state <= F0_IDLE;
        end
    end

`ifndef SYNTHESIS
    // ── 调试: 状态转换 trace ──
    always @(posedge clk) begin
        if (rst_n && pcu_active) begin
            $display("[%0t] DBG: f0=%0d f1=%0d step=%0d busy=%b chk=%b pipe_v=%b s1_done=%b",
                      $time, f0_state, f1_state, step_cnt, busy_reg, chk_pulse_reg,
                      pl_valid_reg, s1_done);
        end
    end
`endif

    // ═══════════════════════════════════════════════════════════
    // ② 流水线寄存器 (Stage 1 → Stage 2)
    //    在 F0_Q_INIT 拍锁存 5 域状态
    //    带宽: 16+8*8+1 = 81 bit
    //    pl_valid_reg 由 ②' 块单独管理, 避免多驱动
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pl_p_e_h[0] <= 16'd0;
            pl_p_e_h[1] <= 16'd0;
            pl_p_excess[0] <= 8'd0;
            pl_p_excess[1] <= 8'd0;
            pl_tia_in_p[0] <= 8'd0;
            pl_tia_in_p[1] <= 8'd0;
            pl_sar_dout[0] <= 8'd0;
            pl_sar_dout[1] <= 8'd0;
            pl_em_h_eff[0] <= 8'd0;
            pl_em_h_eff[1] <= 8'd0;
            pl_h_eff_em[0] <= 8'd0;
            pl_h_eff_em[1] <= 8'd0;
            pl_omega_rabi_em[0] <= 8'd0;
            pl_omega_rabi_em[1] <= 8'd0;
            pl_t1_factor[0] <= 8'd0;
            pl_t1_factor[1] <= 8'd0;
            pl_t2_factor[0] <= 8'd0;
            pl_t2_factor[1] <= 8'd0;
        end else if (pcu_active) begin
            case (f0_state)
                F0_P_ABSORB: begin
                    pl_p_e_h[wr_idx] <= p_e_h_pairs;
                    pl_p_excess[wr_idx] <= p_excess;
                    pl_tia_in_p[wr_idx] <= tia_in_p;
                end
                F0_E_TUNNEL: begin
                    pl_sar_dout[wr_idx] <= sar_dout;
                end
                F0_M_VCMA: begin
                    pl_em_h_eff[wr_idx] <= em_h_eff_int;
                    pl_h_eff_em[wr_idx] <= h_eff_em;
                    pl_omega_rabi_em[wr_idx] <= omega_rabi_em;
                end
                F0_Q_INIT: begin
                    pl_t1_factor[wr_idx] <= t1_factor;
                    pl_t2_factor[wr_idx] <= t2_factor;
                end
                default: ;
            endcase
        end
    end

    // ═══════════════════════════════════════════════════════════
    // ②' pl_valid_reg 唯一驱动: 在 F0_FSM 中统一管理
    //   修复: 此前 pl_valid_reg 同时在 F0_FSM 和 流水线寄存两个 always block 写
    //   现仅在本 always block 中唯一驱动:
    //     - reset: 0
    //     - F0_Q_INIT: 1 (流水线装填完成)
    //     - F0_IDLE + pl_valid_clr_req: 0 (F1_CHECKPOINT→IDLE 时清)
    // ═══════════════════════════════════════════════════════════
    wire f0_bank_done = (f0_state == F0_Q_INIT);
    wire f1_bank_done = (f1_state == F1_CHECKPOINT);

    // one driver for the ping-pong bookkeeping
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_idx <= 1'b0; rd_idx <= 1'b0; buf_count <= 2'd0;
        end else if (pcu_active) begin
            if (f0_bank_done) wr_idx <= ~wr_idx;
            if (f1_bank_done) rd_idx <= ~rd_idx;
            if (f0_bank_done && !f1_bank_done) buf_count <= buf_count + 1'b1;
            else if (f1_bank_done && !f0_bank_done) buf_count <= buf_count - 1'b1;
        end
    end

    wire pl_valid_clr_req = (f1_state == F1_IDLE && f1_state_d == F1_CHECKPOINT);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pl_valid_reg <= 1'b0;
        end else if (pcu_active) begin
            pl_valid_reg <= (buf_count != 2'd0);
        end
    end

    // ═══════════════════════════════════════════════════════════
    // ③ Stage 2 FSM: 8 步, F1 级, 域间耦合 + 收敛判定
    //    关键路径: 8 个 always 块 = 8 × 12 ps = 96 ps
    //    2-phase: F1_IDLE 启动时清 s1_done, 阻塞 F0 下一轮
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            f1_state         <= F1_IDLE;
            p_to_e_acc       <= 12'd0;
            e_to_m_acc       <= 12'd0;
            m_to_q_acc       <= 12'd0;            q_decohere_acc   <= 12'd0;
            th_dissipate_acc <= 12'd0;
            couple_acc       <= 12'd0;
            checkpoint_acc   <= 12'd0;
            couple_skip_cnt <= 1'b0;
            delta_t_quench_reg <= 8'd0;
            chk_pulse_reg    <= 1'b0;
        end else if (pcu_active) begin
            case (f1_state)
                F1_IDLE: begin
                    // 等待 Stage 1 完成 (f0_done_pulse 上升沿)
                    // 用 f0_done_pulse 而非 s1_done, 防止 F1_CHECKPOINT→IDLE
                    // 转换瞬间 s1_done 尚未清零导致的 F0/F1 同周期启动竞争
                    if (buf_count > 0) begin
                        f1_state <= F1_TH_MEASURE;
                    end
                    // 修复: s1_done 和 pl_valid_reg 的清除已移至 F0_FSM.F0_IDLE (L197-200)
                    //   此处仅用 f1_state_d 边沿检测驱动 f1_state 转换
                end
                F1_TH_MEASURE: begin
                    // Th 域测量
                    th_dissipate_acc <= th_dissipate_acc + {4'd0, th_temp_int};
                    f1_state <= F1_P_TO_E;
                end
                F1_P_TO_E: begin
                    // P→E 耦合
                    p_to_e_acc <= p_to_e_acc + {4'd0, pl_tia_in_p[rd_idx]};
                    f1_state <= F1_E_TO_M;
                end
                F1_E_TO_M: begin
                    // E→M 耦合 (spin torque)
                    e_to_m_acc <= e_to_m_acc + {4'd0, pl_em_h_eff[rd_idx]};
                    f1_state <= F1_M_TO_Q;
                end
                F1_M_TO_Q: begin
                    // M→Q 耦合 (Rabi 频率)
                    m_to_q_acc <= m_to_q_acc + {4'd0, pl_omega_rabi_em[rd_idx]};
                    f1_state <= F1_Q_TO_TH;
                end
                F1_Q_TO_TH: begin
                    // Q→Th 耦合 (退相干产热)
                    q_decohere_acc <= q_decohere_acc + {4'd0, pl_t2_factor[rd_idx]};
                    delta_t_quench_reg <= delta_t_quench_reg + 1;
                    f1_state <= F1_TH_TO_P;
                end
                F1_TH_TO_P: begin
                    // Th→P 反馈 (温度因子 → hk_temp_factor)
                    couple_acc <= couple_acc + 1;
                    f1_state <= F1_COUPLE;
                end
                F1_COUPLE: begin
                    // 10 向耦合汇总 (G2: 按 coupling_mode 缩放, 状态转移不变)
                    //   FINE(0): 每轮 1 次 · COARSE(1): 每 2 轮 1 次 · FASTFEEDBACK(2): 每轮 2 次
                    if (coupling_mode == 2'd1) begin
                        if (!couple_skip_cnt) begin
                            couple_acc <= couple_acc + 1;
                            couple_skip_cnt <= 1'b1;
                        end else begin
                            couple_skip_cnt <= 1'b0;
                        end
                    end else if (coupling_mode == 2'd2) begin
                        couple_acc <= couple_acc + 2;
                    end else begin
                        couple_acc <= couple_acc + 1;
                    end
                    f1_state <= F1_CHECKPOINT;
                end
                F1_CHECKPOINT: begin
                    // 收敛检查 + checkpoint 脉冲
                    checkpoint_acc <= checkpoint_acc + 1;
                    chk_pulse_reg  <= 1'b1;
                    f1_state       <= F1_IDLE;
                end
                default: f1_state <= F1_IDLE;
            endcase
            // 一周期脉冲复位
            if (f1_state == F1_CHECKPOINT) begin
                // chk_pulse_reg 已在 case 中拉高
            end else if (chk_pulse_reg) begin
                chk_pulse_reg <= 1'b0;
            end
        end else begin
            // pcu_active=0: 回到 IDLE
            f1_state      <= F1_IDLE;
            chk_pulse_reg <= 1'b0;
        end
    end

    // ── s1_done 复位: 在 F1_CHECKPOINT→IDLE 转换时清空, 准备下一轮 12 步 ──
    // 修复: 移到 F1 FSM 内部 (L287-364), 避免与 F0 FSM 双重驱动冲突
    reg [3:0] f1_state_d;
    reg [2:0] f0_state_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) f1_state_d <= 4'd0;
        else        f1_state_d <= f1_state;
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) f0_state_d <= 3'd0;
        else        f0_state_d <= f0_state;
    end

    // ═══════════════════════════════════════════════════════════
    // ④ 12 步循环计数器 (0-11)
    //    step 0-3:  Stage 1 (P_ABSORB, E_TUNNEL, M_VCMA, Q_INIT)
    //    step 4-11: Stage 2 (TH_MEASURE...CHECKPOINT)
    //    busy_reg: pcu_active=1 时为 1, pcu_active=0 时为 0
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            step_cnt <= 4'd0;
            busy_reg <= 1'b0;
        end else if (!pcu_active) begin
            // pcu_active=0: 立即清零
            step_cnt <= 4'd0;
            busy_reg <= 1'b0;
        end else begin
            if (f1_state == F1_IDLE && f1_state_d == F1_CHECKPOINT) begin
                // 一轮 F1 完成, 重置
                step_cnt <= 4'd0;
                busy_reg <= 1'b0;
            end else if (f0_state == F0_IDLE && f0_state_d != F0_IDLE) begin
                // F0 回到 IDLE (完成 4 步), busy 仍保持, step 由 F1 继续
                // 不清 step, 等待 F1 接力
            end else if (f0_state == F0_IDLE && !busy_reg) begin
                // 启动新循环
                step_cnt <= 4'd0;
                busy_reg <= 1'b1;
            end else if (step_cnt < 4'd11) begin
                step_cnt <= step_cnt + 1;
            end
        end
    end

    // ═══════════════════════════════════════════════════════════
    // ⑤ 状态输出编码: 12 个新状态 (4+8), 4-bit
    //    0:  IDLE        1:  P_ABSORB    2:  E_TUNNEL
    //    3:  M_VCMA      4:  Q_INIT      5:  TH_MEASURE
    //    6:  P_TO_E      7:  E_TO_M      8:  M_TO_Q
    //    9:  Q_TO_TH    10:  TH_TO_P    11:  COUPLE
    //   12:  CHECKPOINT (独立编码, 便于 testbench 区分计数)
    // ═══════════════════════════════════════════════════════════
    reg [3:0] state_encoded;
    always @(*) begin
        case (f1_state)
            F1_TH_MEASURE: state_encoded = 4'd5;
            F1_P_TO_E:     state_encoded = 4'd6;
            F1_E_TO_M:     state_encoded = 4'd7;
            F1_M_TO_Q:     state_encoded = 4'd8;
            F1_Q_TO_TH:    state_encoded = 4'd9;
            F1_TH_TO_P:    state_encoded = 4'd10;
            F1_COUPLE:     state_encoded = 4'd11;
            F1_CHECKPOINT: state_encoded = 4'd12;
            default: begin
                case (f0_state)
                    F0_P_ABSORB: state_encoded = 4'd1;
                    F0_E_TUNNEL: state_encoded = 4'd2;
                    F0_M_VCMA:   state_encoded = 4'd3;
                    F0_Q_INIT:   state_encoded = 4'd4;
                    default:     state_encoded = 4'd0;
                endcase
            end
        endcase
    end

    // ═══════════════════════════════════════════════════════════
    // 输出赋值
    // ═══════════════════════════════════════════════════════════
    assign fsm_5d_state_out   = state_encoded;
    assign fsm_5d_step_out    = step_cnt;
    assign fsm_5d_busy        = busy_reg;
    assign checkpoint_pulse   = chk_pulse_reg;

    assign delta_t_optical_out = delta_t_optical_reg;
    assign delta_t_quench_out  = delta_t_quench_reg;

    assign pipe_p_e_h          = pl_p_e_h[rd_idx];
    assign pipe_p_excess       = pl_p_excess[rd_idx];
    assign pipe_tia_in_p       = pl_tia_in_p[rd_idx];
    assign pipe_sar_dout       = pl_sar_dout[rd_idx];
    assign pipe_em_h_eff       = pl_em_h_eff[rd_idx];
    assign pipe_h_eff_em       = pl_h_eff_em[rd_idx];
    assign pipe_omega_rabi_em  = pl_omega_rabi_em[rd_idx];
    assign pipe_t1_factor      = pl_t1_factor[rd_idx];
    assign pipe_t2_factor      = pl_t2_factor[rd_idx];
    assign pipe_valid          = pl_valid_reg;

    // ═══════════════════════════════════════════════════════════
    // ⑥ 观测总线 (RCM-v4, 2026-10-21)
    //    动机：11 个耦合累加器原先"只写不读"，综合会被剪掉，
    //    TB 只能靠层次引用偷看。这里把它们收拢成 4 个可寻址通道，
    //    使 V/链增量成为**架构接口**而不是仿真私货。
    //      tag0 控制快照 | tag1 模式/更新计数
    //      tag2 F1 五链累加器 (P→E,E→M,M→Q,Q→Th,Th→P)
    //      tag3 F0 采样累加器
    // ═══════════════════════════════════════════════════════════
    reg [63:0] obs_mux;
    always @(*) begin
        case (obs_sel)
            4'd0: obs_mux = {50'd0, f1_state, f0_state, step_cnt,
                             busy_reg, chk_pulse_reg, pl_valid_reg};
            4'd1: obs_mux = {49'd0, couple_acc, couple_skip_cnt, coupling_mode};
            4'd2: obs_mux = {4'd0, p_to_e_acc, e_to_m_acc, m_to_q_acc,
                             q_decohere_acc, th_dissipate_acc};
            4'd3: obs_mux = {4'd0, p_absorb_acc, e_tunnel_acc, m_update_acc,
                             q_evolve_acc, checkpoint_acc};
            default: obs_mux = 64'd0;
        endcase
    end
    assign obs_bus = obs_mux;

endmodule
