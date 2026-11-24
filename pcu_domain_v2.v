// ═══════════════════════════════════════════════════════════════
//  pcu_domain_v2.v — O-06 折叠版 7→1 domain wrapper
//  ────────────────────────────────────────────────
//  位置: qis_pcu_v3 之上的"配置层" (替代 pcu_domain_wrapper.v)
//
//  优化要点 (O-06):
//    ① 7 个 qis_pcu_v3 折叠为 1 个 + 7 张 ROM 配置表
//    ② 运行时由 3-bit DOMAIN_REG 切换 7 域参数
//    ③ 切换延迟: 1-2 周期 (寄存表查询)
//    ④ 面积节省: 7×PCU → 1×PCU + 406 FF, 减 ~85.7% cell
//
//  与 pcu_domain_wrapper.v 区别:
//    - 旧版: 7 个 PCU 同时实例化, sel 信号 7 选 1, 6 路空跑
//    - 新版: 1 个 PCU, 通过 DOMAIN_REG 索引 7 张 ROM 查表
//    - 外部接口保持兼容 (TASK_DOMAIN 仍为 3-bit 输入)
//
//  7 域特异化参数 (与旧版严格一致):
//    0=QUANTUM    12步 FSM, 8-bit ALU, 1 eMRAM, HI 优先级,  80mW
//    1=RENDER     12步 FSM, 64-bit ALU, 4 eMRAM, RR 优先级, 250mW
//    2=COMPUTE    12步 FSM, 32-bit ALU, 2 eMRAM, RR 优先级, 150mW
//    3=NETWORK     6步 FSM, 16-bit ALU, 1 eMRAM, HI 优先级,  60mW
//    4=STORAGE     6步 FSM, 16-bit ALU, 4 eMRAM, LO 优先级, 100mW
//    5=TRANSLATE  12步 FSM, 32-bit ALU, 2 eMRAM, RR 优先级, 120mW
//    6=SYSTEM      3步 FSM,  8-bit ALU, 1 eMRAM, HI 优先级,  40mW
//
//  与 pcu_scheduler.v 集成:
//    - pcu_runtime_switch 接受 scheduler 派发的 target_domain
//    - switch_done 后 domain_xxx 输出立即更新 (1 周期)
//    - 多 PCU 共享同一 DOMAIN_CFG (1 份表多份副本广播)
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module pcu_domain_v2 #(
    parameter [2:0] DEFAULT_DOMAIN = `DOMAIN_COMPUTE  // 默认域 (2)
) (
    // ── 控制 + 域选择 ──
    input  wire                       clk,
    input  wire                       rst_n,
    input  wire                       pcu_active,
    input  wire [2:0]                 TASK_DOMAIN,    // 0~6 运行时域选择

    // ── 运行时切换接口 (pcu_runtime_switch) ──
    input  wire                       switch_valid,   // 1=发起切换
    output wire                       switch_done,    // 1=切换完成
    output wire [2:0]                 cur_domain,     // 当前活跃域

    // ── 指令 SRAM ──
    input  wire                       sram_we,
    input  wire [5:0]                 sram_waddr,
    input  wire [`QIS_GPR_W-1:0]      sram_wdata,
    output wire [`QIS_GPR_W-1:0]      sram_rdata,

    // ── 5 端口 NoC v2 ──
    input  wire [23:0]                noc_in_local,
    input  wire [23:0]                noc_in_n,
    input  wire [23:0]                noc_in_s,
    input  wire [23:0]                noc_in_e,
    input  wire [23:0]                noc_in_w,
    input  wire [4:0]                 noc_in_valid,
    output wire [4:0]                 noc_in_ready,
    output wire [23:0]                noc_out_local,
    output wire [23:0]                noc_out_n,
    output wire [23:0]                noc_out_s,
    output wire [23:0]                noc_out_e,
    output wire [23:0]                noc_out_w,
    output wire [4:0]                 noc_out_valid,
    input  wire [4:0]                 noc_out_ready,

    // ── 模拟前端 ──
    input  wire [7:0]                 tia_in_p,
    input  wire [7:0]                 tia_in_n,
    input  wire                       tia_enable,
    output wire [7:0]                 sar_dout,
    output wire                       sar_valid,
    input  wire                       sar_start,

    // ── P 域 (光子) ──
    input  wire                       photo_enable,
    input  wire [1:0]                 photo_wl_sel,
    input  wire [7:0]                 photo_power_dbm,
    input  wire [2:0]                 pop_op,
    input  wire [`QIS_GPR_W-1:0]      pop_param,
    output wire [15:0]                p_e_h_pairs,
    output wire                       p_coherent,
    output wire [`QIS_GPR_W-1:0]      p_result,

    // ── EM 域 (电磁) ──
    input  wire [2:0]                 emq_pulse_shape,
    input  wire [7:0]                 emq_rabi_freq,
    input  wire [15:0]                emq_pulse_dur_ns,
    input  wire [7:0]                 emq_drag_alpha,
    output wire [7:0]                 em_h_eff,
    output wire [7:0]                 em_omega_rabi,
    output wire                       emq_active,
    output wire                       emq_rabi_pi,
    output wire [`QIS_GPR_W-1:0]      emq_result,

    // ── Th 域 (热) ──
    input  wire                       th_microchannel_on,
    input  wire [3:0]                 th_coolant_flow,
    input  wire [7:0]                 th_ambient_temp,
    input  wire [7:0]                 th_trip_high,
    input  wire [7:0]                 th_trip_crit,
    output wire [7:0]                 th_temperature,
    output wire                       th_alarm_high,
    output wire                       th_alarm_crit,
    output wire                       th_stable,

    // ── 5 域 FSM ──
    input  wire [1:0]                 coupling_mode,
    output wire [3:0]                 fsm_5d_state_out,
    output wire [3:0]                 fsm_5d_step_out,
    output wire                       fsm_5d_busy,

    // ── 电域接口 (E) — 偏压与自旋力矩 ──
    input  wire [7:0]                 bias_v,            // MTJ 偏置电压 (mV)
    input  wire [7:0]                 spin_torque_x,     // 自旋力矩 X
    input  wire [7:0]                 spin_torque_y,     // 自旋力矩 Y

    // ── 状态/调试 ──
    output wire                       pcu_halted,
    output wire [`QIS_GPR_W*16-1:0]   gpr_dump,
    output wire [`QIS_PSI_W*16-1:0]   psi_dump,
    output wire [`QIS_ACC_W-1:0]      acc_out,
    output wire [`QIS_PC_W-1:0]       pc_out,
    output wire [7:0]                 pcu_id_out,
    output wire [2:0]                 task_domain_out,

    // ── 7 域特异化配置输出 (与 pcu_domain_wrapper 兼容) ──
    output wire [3:0]                 domain_fsm_steps,
    output wire [7:0]                 domain_alu_width,
    output wire [3:0]                 domain_emram_banks,
    output wire [1:0]                 domain_noc_priority,
    output wire [7:0]                 domain_power_budget,
    output wire [23:0]                domain_instr_mask,
    output wire [7:0]                 domain_coupling_strength
);

    // ═══════════════════════════════════════════════════════════
    // ① 7 张 ROM 配置表 (综合后映射为 LUT/ROM, 合计 ~406 FF)
    //    与 pcu_domain_wrapper.v case 语句数据严格一致
    // ═══════════════════════════════════════════════════════════
    // 索引: 0=QUANTUM, 1=RENDER, 2=COMPUTE, 3=NETWORK,
    //       4=STORAGE, 5=TRANSLATE, 6=SYSTEM
    reg [3:0]  fsm_steps_table   [0:6];
    reg [7:0]  alu_width_table   [0:6];
    reg [3:0]  emram_banks_table [0:6];
    reg [1:0]  noc_pri_table     [0:6];
    reg [7:0]  power_table       [0:6];
    reg [23:0] instr_mask_table  [0:6];
    reg [7:0]  coupling_table    [0:6];

    initial begin
        // 0=QUANTUM
        fsm_steps_table[0]   = 4'd12;
        alu_width_table[0]   = 8'd8;
        emram_banks_table[0] = 4'd1;
        noc_pri_table[0]     = 2'd1;  // HI
        power_table[0]       = 8'd80;
        instr_mask_table[0]  = 24'h0F800F;  // QOP+POP+EMQ
        coupling_table[0]    = 8'd255;
        // 1=RENDER
        fsm_steps_table[1]   = 4'd12;
        alu_width_table[1]   = 8'd64;
        emram_banks_table[1] = 4'd4;
        noc_pri_table[1]     = 2'd0;  // RR
        power_table[1]       = 8'd250;
        instr_mask_table[1]  = 24'h000FF0;  // WOP+MOP
        coupling_table[1]    = 8'd128;
        // 2=COMPUTE (默认)
        fsm_steps_table[2]   = 4'd12;
        alu_width_table[2]   = 8'd32;
        emram_banks_table[2] = 4'd2;
        noc_pri_table[2]     = 2'd0;  // RR
        power_table[2]       = 8'd150;
        instr_mask_table[2]  = 24'h707F0F;  // ALU+MAC+WOP+TOP+SYS
        coupling_table[2]    = 8'd128;
        // 3=NETWORK
        fsm_steps_table[3]   = 4'd6;
        alu_width_table[3]   = 8'd16;
        emram_banks_table[3] = 4'd1;
        noc_pri_table[3]     = 2'd1;  // HI
        power_table[3]       = 8'd60;
        instr_mask_table[3]  = 24'h300000;  // BARRIER+NOP
        coupling_table[3]    = 8'd64;
        // 4=STORAGE
        fsm_steps_table[4]   = 4'd6;
        alu_width_table[4]   = 8'd16;
        emram_banks_table[4] = 4'd4;
        noc_pri_table[4]     = 2'd2;  // LO
        power_table[4]       = 8'd100;
        instr_mask_table[4]  = 24'h0100F0;  // WOP + POP_PTR
        coupling_table[4]    = 8'd32;
        // 5=TRANSLATE
        fsm_steps_table[5]   = 4'd12;
        alu_width_table[5]   = 8'd32;
        emram_banks_table[5] = 4'd2;
        noc_pri_table[5]     = 2'd0;  // RR
        power_table[5]       = 8'd120;
        instr_mask_table[5]  = 24'h307050;  // TOP+WCONV+WPOOL+BARRIER+NOP
        coupling_table[5]    = 8'd192;
        // 6=SYSTEM
        fsm_steps_table[6]   = 4'd3;
        alu_width_table[6]   = 8'd8;
        emram_banks_table[6] = 4'd1;
        noc_pri_table[6]     = 2'd1;  // HI
        power_table[6]       = 8'd40;
        instr_mask_table[6]  = 24'h700000;  // BARRIER+NOP+HLT
        coupling_table[6]    = 8'd96;
    end

    // ═══════════════════════════════════════════════════════════
    // ② DOMAIN_REG — 32-bit 域配置寄存器
    //    运行时由 pcu_runtime_switch 写入, 1 周期后输出
    //    位布局: [2:0] domain_id, [6:3] fsm_steps,
    //            [14:7] alu_width, [18:15] emram_banks,
    //            [20:19] noc_pri, [28:21] power, [31:29] reserved
    // ═══════════════════════════════════════════════════════════
    reg [2:0]  r_domain_id;
    reg [3:0]  r_fsm_steps;
    reg [7:0]  r_alu_width;
    reg [3:0]  r_emram_banks;
    reg [1:0]  r_noc_pri;
    reg [7:0]  r_power;
    reg [23:0] r_instr_mask;
    reg [7:0]  r_coupling;

    // 域切换状态机 (轻量级, 内置 2 周期切换延迟)
    localparam SW_IDLE = 2'd0, SW_LATCH = 2'd1, SW_DONE = 2'd2;
    reg [1:0]  sw_state;
    reg [2:0]  sw_target;
    reg        sw_done_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            // 复位 → 默认域 (COMPUTE)
            r_domain_id    <= DEFAULT_DOMAIN;
            r_fsm_steps    <= fsm_steps_table[DEFAULT_DOMAIN];
            r_alu_width    <= alu_width_table[DEFAULT_DOMAIN];
            r_emram_banks  <= emram_banks_table[DEFAULT_DOMAIN];
            r_noc_pri      <= noc_pri_table[DEFAULT_DOMAIN];
            r_power        <= power_table[DEFAULT_DOMAIN];
            r_instr_mask   <= instr_mask_table[DEFAULT_DOMAIN];
            r_coupling     <= coupling_table[DEFAULT_DOMAIN];
            sw_state       <= SW_IDLE;
            sw_target      <= DEFAULT_DOMAIN;
            sw_done_r      <= 1'b0;  // 修复: reset 后 switch_done=0, 强制首次切换走完整 FSM
        end else begin
            case (sw_state)
                SW_IDLE: begin
                    if (switch_valid) begin
                        sw_target <= TASK_DOMAIN;
                        sw_state  <= SW_LATCH;
                        sw_done_r <= 1'b0;
                    end else begin
                        sw_done_r <= 1'b0;  // 无新切换
                    end
                end
                SW_LATCH: begin
                    // 1 周期: 查表 + 锁存
                    r_domain_id    <= sw_target;
                    r_fsm_steps    <= fsm_steps_table[sw_target];
                    r_alu_width    <= alu_width_table[sw_target];
                    r_emram_banks  <= emram_banks_table[sw_target];
                    r_noc_pri      <= noc_pri_table[sw_target];
                    r_power        <= power_table[sw_target];
                    r_instr_mask   <= instr_mask_table[sw_target];
                    r_coupling     <= coupling_table[sw_target];
                    sw_state       <= SW_DONE;
                end
                SW_DONE: begin
                    sw_done_r <= 1'b1;
                    sw_state  <= SW_IDLE;
                end
                default: sw_state <= SW_IDLE;
            endcase
        end
    end

    // ── 修复: 移除组合旁路, 强制所有切换走 FSM 锁存 (1-2 周期延迟) ──
    // 原 bypass 模式导致 0 周期延迟, 多 PCU 同步会失效
    assign cur_domain               = r_domain_id;
    assign domain_fsm_steps         = r_fsm_steps;
    assign domain_alu_width         = r_alu_width;
    assign domain_emram_banks       = r_emram_banks;
    assign domain_noc_priority      = r_noc_pri;
    assign domain_power_budget      = r_power;
    assign domain_instr_mask        = r_instr_mask;
    assign domain_coupling_strength = r_coupling;
    assign switch_done              = sw_done_r;
    assign task_domain_out          = r_domain_id;

    // ═══════════════════════════════════════════════════════════
    // ③ 1 个 qis_pcu_v3 实例 (单 PCU, 由 DOMAIN_REG 配置)
    //    相对 pcu_domain_wrapper.v 的 7 路实例化, 减少 6 个 PCU
    //    注: TASK_DOMAIN 参数固定为 DEFAULT (在 qis_pcu_v3 内部
    //        只作为 task_domain_reg 的复位初值; 实际域行为由本
    //        wrapper 输出的 domain_xxx ROM 表控制)
    // ═══════════════════════════════════════════════════════════
    qis_pcu_v3 #(
        .TASK_DOMAIN(DEFAULT_DOMAIN)
    ) u_pcu (
        .clk             (clk),
        .rst_n           (rst_n),
        .pcu_active      (pcu_active),
        .sram_we         (sram_we),
        .sram_waddr      (sram_waddr),
        .sram_wdata      (sram_wdata),
        .sram_rdata      (sram_rdata),
        .noc_in_local    (noc_in_local),
        .noc_in_n        (noc_in_n),
        .noc_in_s        (noc_in_s),
        .noc_in_e        (noc_in_e),
        .noc_in_w        (noc_in_w),
        .noc_in_valid    (noc_in_valid),
        .noc_in_ready    (noc_in_ready),
        .noc_out_local   (noc_out_local),
        .noc_out_n       (noc_out_n),
        .noc_out_s       (noc_out_s),
        .noc_out_e       (noc_out_e),
        .noc_out_w       (noc_out_w),
        .noc_out_valid   (noc_out_valid),
        .noc_out_ready   (noc_out_ready),
        .tia_in_p        (tia_in_p),
        .tia_in_n        (tia_in_n),
        .tia_enable      (tia_enable),
        .sar_dout        (sar_dout),
        .sar_valid       (sar_valid),
        .sar_start       (sar_start),
        .photo_enable    (photo_enable),
        .photo_wl_sel    (photo_wl_sel),
        .photo_power_dbm (photo_power_dbm),
        .pop_op          (pop_op),
        .pop_param       (pop_param),
        .p_e_h_pairs     (p_e_h_pairs),
        .p_coherent      (p_coherent),
        .p_result        (p_result),
        .emq_pulse_shape (emq_pulse_shape),
        .emq_rabi_freq   (emq_rabi_freq),
        .emq_pulse_dur_ns(emq_pulse_dur_ns),
        .emq_drag_alpha  (emq_drag_alpha),
        .em_h_eff        (em_h_eff),
        .em_omega_rabi   (em_omega_rabi),
        .emq_active      (emq_active),
        .emq_rabi_pi     (emq_rabi_pi),
        .emq_result      (emq_result),
        .th_microchannel_on(th_microchannel_on),
        .th_coolant_flow (th_coolant_flow),
        .th_ambient_temp (th_ambient_temp),
        .th_trip_high    (th_trip_high),
        .th_trip_crit    (th_trip_crit),
        .th_temperature  (th_temperature),
        .th_alarm_high   (th_alarm_high),
        .th_alarm_crit   (th_alarm_crit),
        .th_stable       (th_stable),
        .coupling_mode   (coupling_mode),
        .bias_v          (bias_v),
        .spin_torque_x   (spin_torque_x),
        .spin_torque_y   (spin_torque_y),
        .fsm_5d_state_out(fsm_5d_state_out),
        .fsm_5d_step_out (fsm_5d_step_out),
        .fsm_5d_busy     (fsm_5d_busy),
        .pcu_halted      (pcu_halted),
        .gpr_dump        (gpr_dump),
        .psi_dump        (psi_dump),
        .acc_out         (acc_out),
        .pc_out          (pc_out),
        .pcu_id_out      (pcu_id_out),
        .task_domain_out ()  // 由本 wrapper 自身的 cur_domain 输出
    );

endmodule
