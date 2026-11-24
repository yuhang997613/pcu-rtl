// ═══════════════════════════════════════════════════════════════
//  pcu_domain_wrapper.v — QIS 5 域 PCU v3 的 7 域特异化 wrapper
//  ────────────────────────────────────────────────
//  位置: qis_pcu_v3 之上的"配置层"
//  作用:
//    ① 接收 3-bit TASK_DOMAIN 输入 (0=QUANTUM ... 6=SYSTEM)
//    ② 输出 7 组域特异化参数 (FSM 步数/ALU 宽度/eMRAM bank/
//       NoC 优先级/功耗预算/指令位掩码/5 域耦合强度)
//    ③ 实例化 7 个 qis_pcu_v3, 激活者由 TASK_DOMAIN 选中
//    ④ 其余端口透传 (pcu_active / SRAM / NoC / 模拟前端 /
//       P 域 / EM 域 / Th 域 / 5 域 FSM / 状态输出)
//
//  7 域特异化映射 (按 pcu_scheduler.v 的 0~6 编号):
//    0=QUANTUM    量子四元 + 光-电-量纠缠, 精简 ALU, 强耦合
//    1=RENDER     WOP + MOP 4 CU 全开, 大 ALU, 大 eMRAM
//    2=COMPUTE    通用 ALU + MAC, 均衡配置 (默认)
//    3=NETWORK    BARRIER + NOP, 低延迟 NoC, 精简计算
//    4=STORAGE    大 eMRAM 优先, 低 NoC 优先级, 精简 ALU
//    5=TRANSLATE  译码+分支优化, TOP + WCONV/WPOOL
//    6=SYSTEM     BARRIER/NOP/HLT 优先, 极简 FSM (3 步)
//
//  与 pcu_scheduler.v 集成:
//    pcu_scheduler 输出  pcu_start[7:0] + pcu_count[7:0]
//    每片 PCU 的 wrapper 接收  domain_req[2:0] = TASK_DOMAIN
//    wrapper 把 7 域特异化参数暴露给上层编译器 / 运行时调度
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module pcu_domain_wrapper (
    // ── 控制 + 域选择 ──
    input  wire                       clk,
    input  wire                       rst_n,
    input  wire                       pcu_active,
    input  wire [2:0]                 TASK_DOMAIN,   // 0~6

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

    // ── 状态/调试 ──
    output wire                       pcu_halted,
    output wire [`QIS_GPR_W*16-1:0]   gpr_dump,
    output wire [`QIS_PSI_W*16-1:0]   psi_dump,
    output wire [`QIS_ACC_W-1:0]      acc_out,
    output wire [`QIS_PC_W-1:0]       pc_out,
    output wire [7:0]                 pcu_id_out,
    output wire [2:0]                 task_domain_out,

    // ── 7 域特异化配置输出 ──
    output wire [3:0]                 domain_fsm_steps,
    output wire [7:0]                 domain_alu_width,
    output wire [3:0]                 domain_emram_banks,
    output wire [1:0]                 domain_noc_priority,
    output wire [7:0]                 domain_power_budget,
output wire                       domain_budget_violation,   // E7: 预算越界 (声明已存在, 强制为本轮新增)
    output wire [23:0]                domain_instr_mask,
    output wire [7:0]                 domain_coupling_strength
);

    // ═══════════════════════════════════════════════════════════
    // ① 7 域特异化参数表 (combinational)
    // ═══════════════════════════════════════════════════════════
    // 指令位掩码 bit layout (24-bit, 23 指令 + 1 reserved):
    //   bit  0    QQ
    //   bit  1    QFT
    //   bit  2    QWT
    //   bit  3    QENT
    //   bit  4    WCONV
    //   bit  5    WATT
    //   bit  6    WPOOL
    //   bit  7    WNORM
    //   bit  8    MSP
    //   bit  9    MRT
    //   bit 10    MAC
    //   bit 11    MMA
    //   bit 12    TTC
    //   bit 13    TTM
    //   bit 14    TTQ
    //   bit 15    POP_POE
    //   bit 16    POP_PTR
    //   bit 17    POP_PQC
    //   bit 18    EMQ_RABI
    //   bit 19    EMQ_CPMG
    //   bit 20    BARRIER
    //   bit 21    NOP
    //   bit 22    HLT
    //   bit 23    reserved
    // NoC 优先级: 0=RR, 1=HI, 2=LO
    reg [3:0]  r_fsm_steps;
    reg [7:0]  r_alu_width;
    reg [3:0]  r_emram_banks;
    reg [1:0]  r_noc_pri;
    reg [7:0]  r_power;
    reg [23:0] r_instr_mask;
    reg [7:0]  r_coupling;

    always @(*) begin
        case (TASK_DOMAIN)
            3'd0: begin // ═══ 0=QUANTUM 量子四元 ═══
                r_fsm_steps   = 4'd12;        // 完整 12 步 FSM_5D
                r_alu_width   = 8'd8;         // 精简 ALU (Q 态为复数)
                r_emram_banks = 4'd1;         // 低 eMRAM (Q 态小)
                r_noc_pri     = 2'd1;         // HI (Q 态纠缠高速通路)
                r_power       = 8'd80;        // 80 mW
                r_instr_mask  = 24'h0F800F;   // QOP+POP+EMQ
                r_coupling    = 8'd255;       // 强耦合
            end
            3'd1: begin // ═══ 1=RENDER 渲染 ═══
                r_fsm_steps   = 4'd12;        // 完整
                r_alu_width   = 8'd64;        // 大 ALU (MAC/MMA)
                r_emram_banks = 4'd4;         // 大 eMRAM (权重/特征图)
                r_noc_pri     = 2'd0;         // RR (流式吞吐)
                r_power       = 8'd250;       // 250 mW (高功耗档)
                r_instr_mask  = 24'h000FF0;   // WOP+MOP
                r_coupling    = 8'd128;       // 中耦合
            end
            3'd2: begin // ═══ 2=COMPUTE 通用计算 (默认) ═══
                r_fsm_steps   = 4'd12;        // 完整
                r_alu_width   = 8'd32;        // 32-bit 通用
                r_emram_banks = 4'd2;         // 均衡
                r_noc_pri     = 2'd0;         // RR
                r_power       = 8'd150;       // 150 mW
                r_instr_mask  = 24'h707F0F;   // ALU+MAC+WOP+TOP+SYS
                r_coupling    = 8'd128;       // 中耦合
            end
            3'd3: begin // ═══ 3=NETWORK 网络 (低延迟) ═══
                r_fsm_steps   = 4'd6;         // 精简 6 步 (只走前向通路)
                r_alu_width   = 8'd16;        // 16-bit (包头解析)
                r_emram_banks = 4'd1;         // 低 eMRAM
                r_noc_pri     = 2'd1;         // HI (低延迟)
                r_power       = 8'd60;        // 60 mW (低功耗)
                r_instr_mask  = 24'h300000;   // BARRIER+NOP
                r_coupling    = 8'd64;        // 弱耦合
            end
            3'd4: begin // ═══ 4=STORAGE 存储 (大 eMRAM) ═══
                r_fsm_steps   = 4'd6;         // 精简
                r_alu_width   = 8'd16;        // 16-bit (地址/CRC)
                r_emram_banks = 4'd4;         // 大 eMRAM (全 bank)
                r_noc_pri     = 2'd2;         // LO (后台批量)
                r_power       = 8'd100;       // 100 mW
                r_instr_mask  = 24'h0100F0;   // WOP + POP_PTR
                r_coupling    = 8'd32;        // 弱耦合
            end
            3'd5: begin // ═══ 5=TRANSLATE 转译 (译码+分支) ═══
                r_fsm_steps   = 4'd12;        // 完整 (分支需全 FSM)
                r_alu_width   = 8'd32;        // 32-bit (指令字)
                r_emram_banks = 4'd2;         // 均衡 (I-cache + D-cache)
                r_noc_pri     = 2'd0;         // RR
                r_power       = 8'd120;       // 120 mW
                r_instr_mask  = 24'h307050;   // TOP+WCONV+WPOOL+BARRIER+NOP
                r_coupling    = 8'd192;       // 较强耦合
            end
            3'd6: begin // ═══ 6=SYSTEM 系统 (屏障+空操作) ═══
                r_fsm_steps   = 4'd3;         // 极简 3 步 (IDLE/BARRIER/HLT)
                r_alu_width   = 8'd8;         // 8-bit (仅控制)
                r_emram_banks = 4'd1;         // 低 eMRAM
                r_noc_pri     = 2'd1;         // HI (屏障同步)
                r_power       = 8'd40;        // 40 mW (最低档)
                r_instr_mask  = 24'h700000;   // BARRIER+NOP+HLT
                r_coupling    = 8'd96;        // 中弱耦合
            end
            default: begin // 默认 = COMPUTE
                r_fsm_steps   = 4'd12;
                r_alu_width   = 8'd32;
                r_emram_banks = 4'd2;
                r_noc_pri     = 2'd0;
                r_power       = 8'd150;
                r_instr_mask  = 24'h707F0F;
                r_coupling    = 8'd128;
            end
        endcase
    end

    assign domain_fsm_steps        = r_fsm_steps;
    assign domain_alu_width        = r_alu_width;
    assign domain_emram_banks      = r_emram_banks;
    assign domain_noc_priority     = r_noc_pri;
    assign domain_power_budget     = r_power;

// ── E7: 功耗预算强制 (此前 r_power 只是常量输出, 无人比较) ──
// 模型: 每跨一个 FSM 步计一次消耗, 总消耗上限 = 该域预算 x 步数。
reg [3:0]  r_prev_step;
reg [15:0] r_cost;
reg        r_violation;
wire [15:0] w_budget_total = {8'd0, r_power} * {12'd0, r_fsm_steps};
always @(posedge clk or negedge rst_n) begin
  if (!rst_n) begin
    r_prev_step <= 4'd0; r_cost <= 16'd0; r_violation <= 1'b0;
  end else begin
    if (fsm_5d_step_out != r_prev_step) begin
      r_prev_step <= fsm_5d_step_out;
      r_cost      <= r_cost + {8'd0, r_power};
    end
    if (r_cost > w_budget_total) r_violation <= 1'b1;   // 越界: 保持为高直到复位
  end
end
assign domain_budget_violation = r_violation;
    assign domain_instr_mask       = r_instr_mask;
    assign domain_coupling_strength = r_coupling;

    // ═══════════════════════════════════════════════════════════
    // ② 7 路 qis_pcu_v3 实例 (TASK_DOMAIN 参数从 0~6 硬编码)
    //    激活者由 wrapper 输入的 TASK_DOMAIN 选中 (pcu_active gated)
    //    输出通过 7→1 mux 暴露
    // ═══════════════════════════════════════════════════════════
    wire [`QIS_GPR_W-1:0]    sram_rdata_a    [0:6];
    wire [4:0]               noc_in_ready_a  [0:6];
    wire [23:0]              noc_out_local_a [0:6];
    wire [23:0]              noc_out_n_a     [0:6];
    wire [23:0]              noc_out_s_a     [0:6];
    wire [23:0]              noc_out_e_a     [0:6];
    wire [23:0]              noc_out_w_a     [0:6];
    wire [4:0]               noc_out_valid_a [0:6];
    wire [7:0]               sar_dout_a      [0:6];
    wire                     sar_valid_a     [0:6];
    wire [15:0]              p_e_h_pairs_a   [0:6];
    wire                     p_coherent_a    [0:6];
    wire [`QIS_GPR_W-1:0]    p_result_a      [0:6];
    wire [7:0]               em_h_eff_a      [0:6];
    wire [7:0]               em_omega_rabi_a [0:6];
    wire                     emq_active_a    [0:6];
    wire                     emq_rabi_pi_a   [0:6];
    wire [`QIS_GPR_W-1:0]    emq_result_a    [0:6];
    wire [7:0]               th_temperature_a[0:6];
    wire                     th_alarm_high_a [0:6];
    wire                     th_alarm_crit_a [0:6];
    wire                     th_stable_a     [0:6];
    wire [3:0]               fsm_state_a     [0:6];
    wire [3:0]               fsm_step_a      [0:6];
    wire                     fsm_busy_a      [0:6];
    wire                     pcu_halted_a    [0:6];
    wire [`QIS_GPR_W*16-1:0] gpr_dump_a      [0:6];
    wire [`QIS_PSI_W*16-1:0] psi_dump_a      [0:6];
    wire [`QIS_ACC_W-1:0]    acc_out_a       [0:6];
    wire [`QIS_PC_W-1:0]     pc_out_a        [0:6];
    wire [7:0]               pcu_id_out_a    [0:6];
    wire [2:0]               task_dom_out_a  [0:6];

    // 门控信号: 仅激活域 pcu_active=1
    wire [6:0] sel = (TASK_DOMAIN == 3'd0) ? 7'b0000001 :
                     (TASK_DOMAIN == 3'd1) ? 7'b0000010 :
                     (TASK_DOMAIN == 3'd2) ? 7'b0000100 :
                     (TASK_DOMAIN == 3'd3) ? 7'b0001000 :
                     (TASK_DOMAIN == 3'd4) ? 7'b0010000 :
                     (TASK_DOMAIN == 3'd5) ? 7'b0100000 :
                     (TASK_DOMAIN == 3'd6) ? 7'b1000000 :
                                              7'b0000100;  // default=2

    genvar gi;
    generate
        for (gi = 0; gi < 7; gi = gi + 1) begin : pcu_gen
            qis_pcu_v3 #(
                .TASK_DOMAIN(gi[2:0])
            ) u_pcu (
                .clk             (clk),
                .rst_n           (rst_n),
                .pcu_active      (pcu_active & sel[gi]),
                .sram_we         (sram_we   & sel[gi]),
                .sram_waddr      (sram_waddr),
                .sram_wdata      (sram_wdata),
                .sram_rdata      (sram_rdata_a[gi]),
                .noc_in_local    (noc_in_local),
                .noc_in_n        (noc_in_n),
                .noc_in_s        (noc_in_s),
                .noc_in_e        (noc_in_e),
                .noc_in_w        (noc_in_w),
                .noc_in_valid    (noc_in_valid & {5{sel[gi]}}),
                .noc_in_ready    (noc_in_ready_a[gi]),
                .noc_out_local   (noc_out_local_a[gi]),
                .noc_out_n       (noc_out_n_a[gi]),
                .noc_out_s       (noc_out_s_a[gi]),
                .noc_out_e       (noc_out_e_a[gi]),
                .noc_out_w       (noc_out_w_a[gi]),
                .noc_out_valid   (noc_out_valid_a[gi]),
                .noc_out_ready   (noc_out_ready),
                .tia_in_p        (tia_in_p),
                .tia_in_n        (tia_in_n),
                .tia_enable      (tia_enable   & sel[gi]),
                .sar_dout        (sar_dout_a[gi]),
                .sar_valid       (sar_valid_a[gi]),
                .sar_start       (sar_start    & sel[gi]),
                .photo_enable    (photo_enable & sel[gi]),
                .photo_wl_sel    (photo_wl_sel),
                .photo_power_dbm (photo_power_dbm),
                .pop_op          (pop_op),
                .pop_param       (pop_param),
                .p_e_h_pairs     (p_e_h_pairs_a[gi]),
                .p_coherent      (p_coherent_a[gi]),
                .p_result        (p_result_a[gi]),
                .emq_pulse_shape (emq_pulse_shape),
                .emq_rabi_freq   (emq_rabi_freq),
                .emq_pulse_dur_ns(emq_pulse_dur_ns),
                .emq_drag_alpha  (emq_drag_alpha),
                .em_h_eff        (em_h_eff_a[gi]),
                .em_omega_rabi   (em_omega_rabi_a[gi]),
                .emq_active      (emq_active_a[gi]),
                .emq_rabi_pi     (emq_rabi_pi_a[gi]),
                .emq_result      (emq_result_a[gi]),
                .th_microchannel_on(th_microchannel_on & sel[gi]),
                .th_coolant_flow (th_coolant_flow),
                .th_ambient_temp (th_ambient_temp),
                .th_trip_high    (th_trip_high),
                .th_trip_crit    (th_trip_crit),
                .th_temperature  (th_temperature_a[gi]),
                .th_alarm_high   (th_alarm_high_a[gi]),
                .th_alarm_crit   (th_alarm_crit_a[gi]),
                .th_stable       (th_stable_a[gi]),
                .coupling_mode   (coupling_mode),
                .fsm_5d_state_out(fsm_state_a[gi]),
                .fsm_5d_step_out (fsm_step_a[gi]),
                .fsm_5d_busy     (fsm_busy_a[gi]),
                .pcu_halted      (pcu_halted_a[gi]),
                .gpr_dump        (gpr_dump_a[gi]),
                .psi_dump        (psi_dump_a[gi]),
                .acc_out         (acc_out_a[gi]),
                .pc_out          (pc_out_a[gi]),
                .pcu_id_out      (pcu_id_out_a[gi]),
                .task_domain_out (task_dom_out_a[gi])
            );
        end
    endgenerate

    // ═══════════════════════════════════════════════════════════
    // ③ 7→1 输出 mux (基于 sel)
    // ═══════════════════════════════════════════════════════════
    genvar mi;
    generate
        for (mi = 0; mi < 7; mi = mi + 1) begin : mux_gen
            // 默认赋 0, sel[mi]=1 时覆盖
        end
    endgenerate

    // sram_rdata
    reg [`QIS_GPR_W-1:0] r_sram_rdata;
    always @(*) begin
        r_sram_rdata = {`QIS_GPR_W{1'b0}};
        if (sel[0]) r_sram_rdata = r_sram_rdata | sram_rdata_a[0];
        if (sel[1]) r_sram_rdata = r_sram_rdata | sram_rdata_a[1];
        if (sel[2]) r_sram_rdata = r_sram_rdata | sram_rdata_a[2];
        if (sel[3]) r_sram_rdata = r_sram_rdata | sram_rdata_a[3];
        if (sel[4]) r_sram_rdata = r_sram_rdata | sram_rdata_a[4];
        if (sel[5]) r_sram_rdata = r_sram_rdata | sram_rdata_a[5];
        if (sel[6]) r_sram_rdata = r_sram_rdata | sram_rdata_a[6];
    end
    assign sram_rdata = r_sram_rdata;

    // noc_in_ready
    reg [4:0] r_noc_in_ready;
    always @(*) begin
        r_noc_in_ready = 5'b00000;
        if (sel[0]) r_noc_in_ready = r_noc_in_ready | noc_in_ready_a[0];
        if (sel[1]) r_noc_in_ready = r_noc_in_ready | noc_in_ready_a[1];
        if (sel[2]) r_noc_in_ready = r_noc_in_ready | noc_in_ready_a[2];
        if (sel[3]) r_noc_in_ready = r_noc_in_ready | noc_in_ready_a[3];
        if (sel[4]) r_noc_in_ready = r_noc_in_ready | noc_in_ready_a[4];
        if (sel[5]) r_noc_in_ready = r_noc_in_ready | noc_in_ready_a[5];
        if (sel[6]) r_noc_in_ready = r_noc_in_ready | noc_in_ready_a[6];
    end
    assign noc_in_ready = r_noc_in_ready;

    // noc_out_local
    reg [23:0] r_noc_out_local;
    always @(*) begin
        r_noc_out_local = 24'd0;
        if (sel[0]) r_noc_out_local = noc_out_local_a[0];
        else if (sel[1]) r_noc_out_local = noc_out_local_a[1];
        else if (sel[2]) r_noc_out_local = noc_out_local_a[2];
        else if (sel[3]) r_noc_out_local = noc_out_local_a[3];
        else if (sel[4]) r_noc_out_local = noc_out_local_a[4];
        else if (sel[5]) r_noc_out_local = noc_out_local_a[5];
        else if (sel[6]) r_noc_out_local = noc_out_local_a[6];
    end
    assign noc_out_local = r_noc_out_local;

    // noc_out_{n,s,e,w}
    reg [23:0] r_noc_out_n, r_noc_out_s, r_noc_out_e, r_noc_out_w;
    always @(*) begin
        r_noc_out_n = 24'd0; r_noc_out_s = 24'd0;
        r_noc_out_e = 24'd0; r_noc_out_w = 24'd0;
        if (sel[0]) begin
            r_noc_out_n = noc_out_n_a[0]; r_noc_out_s = noc_out_s_a[0];
            r_noc_out_e = noc_out_e_a[0]; r_noc_out_w = noc_out_w_a[0];
        end else if (sel[1]) begin
            r_noc_out_n = noc_out_n_a[1]; r_noc_out_s = noc_out_s_a[1];
            r_noc_out_e = noc_out_e_a[1]; r_noc_out_w = noc_out_w_a[1];
        end else if (sel[2]) begin
            r_noc_out_n = noc_out_n_a[2]; r_noc_out_s = noc_out_s_a[2];
            r_noc_out_e = noc_out_e_a[2]; r_noc_out_w = noc_out_w_a[2];
        end else if (sel[3]) begin
            r_noc_out_n = noc_out_n_a[3]; r_noc_out_s = noc_out_s_a[3];
            r_noc_out_e = noc_out_e_a[3]; r_noc_out_w = noc_out_w_a[3];
        end else if (sel[4]) begin
            r_noc_out_n = noc_out_n_a[4]; r_noc_out_s = noc_out_s_a[4];
            r_noc_out_e = noc_out_e_a[4]; r_noc_out_w = noc_out_w_a[4];
        end else if (sel[5]) begin
            r_noc_out_n = noc_out_n_a[5]; r_noc_out_s = noc_out_s_a[5];
            r_noc_out_e = noc_out_e_a[5]; r_noc_out_w = noc_out_w_a[5];
        end else if (sel[6]) begin
            r_noc_out_n = noc_out_n_a[6]; r_noc_out_s = noc_out_s_a[6];
            r_noc_out_e = noc_out_e_a[6]; r_noc_out_w = noc_out_w_a[6];
        end
    end
    assign noc_out_n = r_noc_out_n;
    assign noc_out_s = r_noc_out_s;
    assign noc_out_e = r_noc_out_e;
    assign noc_out_w = r_noc_out_w;

    // noc_out_valid
    reg [4:0] r_noc_out_valid;
    always @(*) begin
        r_noc_out_valid = 5'b00000;
        if (sel[0]) r_noc_out_valid = r_noc_out_valid | noc_out_valid_a[0];
        if (sel[1]) r_noc_out_valid = r_noc_out_valid | noc_out_valid_a[1];
        if (sel[2]) r_noc_out_valid = r_noc_out_valid | noc_out_valid_a[2];
        if (sel[3]) r_noc_out_valid = r_noc_out_valid | noc_out_valid_a[3];
        if (sel[4]) r_noc_out_valid = r_noc_out_valid | noc_out_valid_a[4];
        if (sel[5]) r_noc_out_valid = r_noc_out_valid | noc_out_valid_a[5];
        if (sel[6]) r_noc_out_valid = r_noc_out_valid | noc_out_valid_a[6];
    end
    assign noc_out_valid = r_noc_out_valid;

    // sar_dout, sar_valid
    reg [7:0]  r_sar_dout;
    reg        r_sar_valid;
    always @(*) begin
        r_sar_dout = 8'd0; r_sar_valid = 1'b0;
        if (sel[0]) begin r_sar_dout = sar_dout_a[0]; r_sar_valid = sar_valid_a[0]; end
        else if (sel[1]) begin r_sar_dout = sar_dout_a[1]; r_sar_valid = sar_valid_a[1]; end
        else if (sel[2]) begin r_sar_dout = sar_dout_a[2]; r_sar_valid = sar_valid_a[2]; end
        else if (sel[3]) begin r_sar_dout = sar_dout_a[3]; r_sar_valid = sar_valid_a[3]; end
        else if (sel[4]) begin r_sar_dout = sar_dout_a[4]; r_sar_valid = sar_valid_a[4]; end
        else if (sel[5]) begin r_sar_dout = sar_dout_a[5]; r_sar_valid = sar_valid_a[5]; end
        else if (sel[6]) begin r_sar_dout = sar_dout_a[6]; r_sar_valid = sar_valid_a[6]; end
    end
    assign sar_dout  = r_sar_dout;
    assign sar_valid = r_sar_valid;

    // P 域输出
    reg [15:0]           r_p_e_h_pairs;
    reg                  r_p_coherent;
    reg [`QIS_GPR_W-1:0] r_p_result;
    always @(*) begin
        r_p_e_h_pairs = 16'd0; r_p_coherent = 1'b0; r_p_result = {`QIS_GPR_W{1'b0}};
        if (sel[0]) begin
            r_p_e_h_pairs = p_e_h_pairs_a[0];
            r_p_coherent  = p_coherent_a[0];
            r_p_result    = p_result_a[0];
        end else if (sel[1]) begin
            r_p_e_h_pairs = p_e_h_pairs_a[1];
            r_p_coherent  = p_coherent_a[1];
            r_p_result    = p_result_a[1];
        end else if (sel[2]) begin
            r_p_e_h_pairs = p_e_h_pairs_a[2];
            r_p_coherent  = p_coherent_a[2];
            r_p_result    = p_result_a[2];
        end else if (sel[3]) begin
            r_p_e_h_pairs = p_e_h_pairs_a[3];
            r_p_coherent  = p_coherent_a[3];
            r_p_result    = p_result_a[3];
        end else if (sel[4]) begin
            r_p_e_h_pairs = p_e_h_pairs_a[4];
            r_p_coherent  = p_coherent_a[4];
            r_p_result    = p_result_a[4];
        end else if (sel[5]) begin
            r_p_e_h_pairs = p_e_h_pairs_a[5];
            r_p_coherent  = p_coherent_a[5];
            r_p_result    = p_result_a[5];
        end else if (sel[6]) begin
            r_p_e_h_pairs = p_e_h_pairs_a[6];
            r_p_coherent  = p_coherent_a[6];
            r_p_result    = p_result_a[6];
        end
    end
    assign p_e_h_pairs = r_p_e_h_pairs;
    assign p_coherent  = r_p_coherent;
    assign p_result    = r_p_result;

    // EM 域输出
    reg [7:0]            r_em_h_eff;
    reg [7:0]            r_em_omega_rabi;
    reg                  r_emq_active;
    reg                  r_emq_rabi_pi;
    reg [`QIS_GPR_W-1:0] r_emq_result;
    always @(*) begin
        r_em_h_eff = 8'd0; r_em_omega_rabi = 8'd0;
        r_emq_active = 1'b0; r_emq_rabi_pi = 1'b0;
        r_emq_result = {`QIS_GPR_W{1'b0}};
        if (sel[0]) begin
            r_em_h_eff = em_h_eff_a[0]; r_em_omega_rabi = em_omega_rabi_a[0];
            r_emq_active = emq_active_a[0]; r_emq_rabi_pi = emq_rabi_pi_a[0];
            r_emq_result = emq_result_a[0];
        end else if (sel[1]) begin
            r_em_h_eff = em_h_eff_a[1]; r_em_omega_rabi = em_omega_rabi_a[1];
            r_emq_active = emq_active_a[1]; r_emq_rabi_pi = emq_rabi_pi_a[1];
            r_emq_result = emq_result_a[1];
        end else if (sel[2]) begin
            r_em_h_eff = em_h_eff_a[2]; r_em_omega_rabi = em_omega_rabi_a[2];
            r_emq_active = emq_active_a[2]; r_emq_rabi_pi = emq_rabi_pi_a[2];
            r_emq_result = emq_result_a[2];
        end else if (sel[3]) begin
            r_em_h_eff = em_h_eff_a[3]; r_em_omega_rabi = em_omega_rabi_a[3];
            r_emq_active = emq_active_a[3]; r_emq_rabi_pi = emq_rabi_pi_a[3];
            r_emq_result = emq_result_a[3];
        end else if (sel[4]) begin
            r_em_h_eff = em_h_eff_a[4]; r_em_omega_rabi = em_omega_rabi_a[4];
            r_emq_active = emq_active_a[4]; r_emq_rabi_pi = emq_rabi_pi_a[4];
            r_emq_result = emq_result_a[4];
        end else if (sel[5]) begin
            r_em_h_eff = em_h_eff_a[5]; r_em_omega_rabi = em_omega_rabi_a[5];
            r_emq_active = emq_active_a[5]; r_emq_rabi_pi = emq_rabi_pi_a[5];
            r_emq_result = emq_result_a[5];
        end else if (sel[6]) begin
            r_em_h_eff = em_h_eff_a[6]; r_em_omega_rabi = em_omega_rabi_a[6];
            r_emq_active = emq_active_a[6]; r_emq_rabi_pi = emq_rabi_pi_a[6];
            r_emq_result = emq_result_a[6];
        end
    end
    assign em_h_eff      = r_em_h_eff;
    assign em_omega_rabi = r_em_omega_rabi;
    assign emq_active    = r_emq_active;
    assign emq_rabi_pi   = r_emq_rabi_pi;
    assign emq_result    = r_emq_result;

    // Th 域输出
    reg [7:0] r_th_temperature;
    reg       r_th_alarm_high;
    reg       r_th_alarm_crit;
    reg       r_th_stable;
    always @(*) begin
        r_th_temperature = 8'd0; r_th_alarm_high = 1'b0;
        r_th_alarm_crit = 1'b0; r_th_stable = 1'b0;
        if (sel[0]) begin
            r_th_temperature = th_temperature_a[0];
            r_th_alarm_high  = th_alarm_high_a[0];
            r_th_alarm_crit  = th_alarm_crit_a[0];
            r_th_stable      = th_stable_a[0];
        end else if (sel[1]) begin
            r_th_temperature = th_temperature_a[1];
            r_th_alarm_high  = th_alarm_high_a[1];
            r_th_alarm_crit  = th_alarm_crit_a[1];
            r_th_stable      = th_stable_a[1];
        end else if (sel[2]) begin
            r_th_temperature = th_temperature_a[2];
            r_th_alarm_high  = th_alarm_high_a[2];
            r_th_alarm_crit  = th_alarm_crit_a[2];
            r_th_stable      = th_stable_a[2];
        end else if (sel[3]) begin
            r_th_temperature = th_temperature_a[3];
            r_th_alarm_high  = th_alarm_high_a[3];
            r_th_alarm_crit  = th_alarm_crit_a[3];
            r_th_stable      = th_stable_a[3];
        end else if (sel[4]) begin
            r_th_temperature = th_temperature_a[4];
            r_th_alarm_high  = th_alarm_high_a[4];
            r_th_alarm_crit  = th_alarm_crit_a[4];
            r_th_stable      = th_stable_a[4];
        end else if (sel[5]) begin
            r_th_temperature = th_temperature_a[5];
            r_th_alarm_high  = th_alarm_high_a[5];
            r_th_alarm_crit  = th_alarm_crit_a[5];
            r_th_stable      = th_stable_a[5];
        end else if (sel[6]) begin
            r_th_temperature = th_temperature_a[6];
            r_th_alarm_high  = th_alarm_high_a[6];
            r_th_alarm_crit  = th_alarm_crit_a[6];
            r_th_stable      = th_stable_a[6];
        end
    end
    assign th_temperature = r_th_temperature;
    assign th_alarm_high  = r_th_alarm_high;
    assign th_alarm_crit  = r_th_alarm_crit;
    assign th_stable      = r_th_stable;

    // FSM_5D 输出
    reg [3:0] r_fsm_state, r_fsm_step;
    reg       r_fsm_busy;
    always @(*) begin
        r_fsm_state = 4'd0; r_fsm_step = 4'd0; r_fsm_busy = 1'b0;
        if (sel[0]) begin
            r_fsm_state = fsm_state_a[0]; r_fsm_step = fsm_step_a[0]; r_fsm_busy = fsm_busy_a[0];
        end else if (sel[1]) begin
            r_fsm_state = fsm_state_a[1]; r_fsm_step = fsm_step_a[1]; r_fsm_busy = fsm_busy_a[1];
        end else if (sel[2]) begin
            r_fsm_state = fsm_state_a[2]; r_fsm_step = fsm_step_a[2]; r_fsm_busy = fsm_busy_a[2];
        end else if (sel[3]) begin
            r_fsm_state = fsm_state_a[3]; r_fsm_step = fsm_step_a[3]; r_fsm_busy = fsm_busy_a[3];
        end else if (sel[4]) begin
            r_fsm_state = fsm_state_a[4]; r_fsm_step = fsm_step_a[4]; r_fsm_busy = fsm_busy_a[4];
        end else if (sel[5]) begin
            r_fsm_state = fsm_state_a[5]; r_fsm_step = fsm_step_a[5]; r_fsm_busy = fsm_busy_a[5];
        end else if (sel[6]) begin
            r_fsm_state = fsm_state_a[6]; r_fsm_step = fsm_step_a[6]; r_fsm_busy = fsm_busy_a[6];
        end
    end
    assign fsm_5d_state_out = r_fsm_state;
    assign fsm_5d_step_out  = r_fsm_step;
    assign fsm_5d_busy      = r_fsm_busy;

    // 状态/调试
    reg                     r_pcu_halted;
    reg [`QIS_GPR_W*16-1:0] r_gpr_dump;
    reg [`QIS_PSI_W*16-1:0] r_psi_dump;
    reg [`QIS_ACC_W-1:0]    r_acc_out;
    reg [`QIS_PC_W-1:0]     r_pc_out;
    reg [7:0]               r_pcu_id_out;
    reg [2:0]               r_task_domain_out;
    always @(*) begin
        r_pcu_halted = 1'b0; r_gpr_dump = {(`QIS_GPR_W*16){1'b0}};
        r_psi_dump = {(`QIS_PSI_W*16){1'b0}}; r_acc_out = {`QIS_ACC_W{1'b0}};
        r_pc_out = {`QIS_PC_W{1'b0}}; r_pcu_id_out = 8'd0; r_task_domain_out = 3'd0;
        if (sel[0]) begin
            r_pcu_halted = pcu_halted_a[0]; r_gpr_dump = gpr_dump_a[0];
            r_psi_dump = psi_dump_a[0]; r_acc_out = acc_out_a[0];
            r_pc_out = pc_out_a[0]; r_pcu_id_out = pcu_id_out_a[0];
            r_task_domain_out = task_dom_out_a[0];
        end else if (sel[1]) begin
            r_pcu_halted = pcu_halted_a[1]; r_gpr_dump = gpr_dump_a[1];
            r_psi_dump = psi_dump_a[1]; r_acc_out = acc_out_a[1];
            r_pc_out = pc_out_a[1]; r_pcu_id_out = pcu_id_out_a[1];
            r_task_domain_out = task_dom_out_a[1];
        end else if (sel[2]) begin
            r_pcu_halted = pcu_halted_a[2]; r_gpr_dump = gpr_dump_a[2];
            r_psi_dump = psi_dump_a[2]; r_acc_out = acc_out_a[2];
            r_pc_out = pc_out_a[2]; r_pcu_id_out = pcu_id_out_a[2];
            r_task_domain_out = task_dom_out_a[2];
        end else if (sel[3]) begin
            r_pcu_halted = pcu_halted_a[3]; r_gpr_dump = gpr_dump_a[3];
            r_psi_dump = psi_dump_a[3]; r_acc_out = acc_out_a[3];
            r_pc_out = pc_out_a[3]; r_pcu_id_out = pcu_id_out_a[3];
            r_task_domain_out = task_dom_out_a[3];
        end else if (sel[4]) begin
            r_pcu_halted = pcu_halted_a[4]; r_gpr_dump = gpr_dump_a[4];
            r_psi_dump = psi_dump_a[4]; r_acc_out = acc_out_a[4];
            r_pc_out = pc_out_a[4]; r_pcu_id_out = pcu_id_out_a[4];
            r_task_domain_out = task_dom_out_a[4];
        end else if (sel[5]) begin
            r_pcu_halted = pcu_halted_a[5]; r_gpr_dump = gpr_dump_a[5];
            r_psi_dump = psi_dump_a[5]; r_acc_out = acc_out_a[5];
            r_pc_out = pc_out_a[5]; r_pcu_id_out = pcu_id_out_a[5];
            r_task_domain_out = task_dom_out_a[5];
        end else if (sel[6]) begin
            r_pcu_halted = pcu_halted_a[6]; r_gpr_dump = gpr_dump_a[6];
            r_psi_dump = psi_dump_a[6]; r_acc_out = acc_out_a[6];
            r_pc_out = pc_out_a[6]; r_pcu_id_out = pcu_id_out_a[6];
            r_task_domain_out = task_dom_out_a[6];
        end
    end
    assign pcu_halted      = r_pcu_halted;
    assign gpr_dump        = r_gpr_dump;
    assign psi_dump        = r_psi_dump;
    assign acc_out         = r_acc_out;
    assign pc_out          = r_pc_out;
    assign pcu_id_out      = r_pcu_id_out;
    assign task_domain_out = r_task_domain_out;

endmodule
