// ═══════════════════════════════════════════════════════════════
//  qis_pcu_v3.v — P2 标准 PCU v3.0 (5 域统一化升级版)
//  ────────────────────────────────────────────────
//  v2 基础: 4 CU + 64KB eMRAM + 5 端口 NoC + TIA_OTA + SAR_ADC
//  v3 升级:
//    ① 新增 QTM_P  光子域 (Ge 探测器 + 3 波长, 168 μm²)
//    ② 新增 QTM_TH 热域  (温度监测 + 散热, 48 μm²)
//    ③ 新增 QTM_EM 电磁域 (Rabi + 5 脉冲整形, 120 μm²)
//    ④ 5 域指令族演进 (v3.0 POP/EMQ/BRH/LSU; v3.1 +SCALAR 4; v3.2 +SEC 6; v3.3 +HYBRID 6)
//       qis_pkg.vh 当前 SSOT 总计 45 条 (12 功能族), 详见 qis_pkg.vh (RTL SSOT) 与 QIS_ISA_SPEC.md
//       本核执行面: HYBRID 无专用数据面 (FSM 落 SCALAR default 透传路径, 记录)
//    ⑤ 新增 12 步 FSM_5D 统一化循环 (1ps 步长)
//    ⑥ 新增 5 域反馈链路 (P→E, E→M, M→Q, Q→Th, Th→M)
//    ⑦ 新增 3 耦合模式 (FINE/COARSE/FASTFEEDBACK)
//
//  本次修改: 在保留 5 域 FSM/NoC/模拟前端的前提下,
//           引入最小 CPU 执行路径 (IRAM + decoder + ALU + FSM),
//           替代原有的 gpr[0] 自增机制。
//
//  P2 基准面积: 197×160 = 31,520 μm² (P2)
//  v3 增量: +336 μm² (P+TH+EM), 总 31,856 μm² (+1.07%)
//  P2 标准频率: 1 GHz, 功耗: 0.5 mW + Δ
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_pcu_v3 #(
    parameter [7:0] PCU_ID     = 8'd0,
    parameter [3:0] X_COORD    = 4'd0,
    parameter [3:0] Y_COORD    = 4'd0,
    parameter [2:0] TASK_DOMAIN = `DOMAIN_COMPUTE  // 7 域特异化
) (
    input  wire                       clk,
    input  wire                       rst_n,
    input  wire                       pcu_active,

    // ── 指令 SRAM 接口 ──
    input  wire                       sram_we,
    input  wire [5:0]                 sram_waddr,
    input  wire [`QIS_GPR_W-1:0]      sram_wdata,
    output wire [`QIS_GPR_W-1:0]      sram_rdata,

    // ── 5 端口 NoC v2 (24-bit flit) ──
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

    // ── 模拟前端 (TIA_OTA + SAR_ADC) ──
    input  wire [7:0]                 tia_in_p,
    input  wire [7:0]                 tia_in_n,
    input  wire                       tia_enable,
    output wire [7:0]                 sar_dout,
    output wire                       sar_valid,
    input  wire                       sar_start,

    // ── v3.0 新增: 光子域接口 (P) ──
    input  wire                       photo_enable,      // 1=接收光子
    input  wire [1:0]                 photo_wl_sel,      // 0=850, 1=1310, 2=1550 nm
    input  wire [7:0]                 photo_power_dbm,   // -128 ~ +63 dBm
    input  wire [2:0]                 pop_op,            // POP 操作码
    input  wire [`QIS_GPR_W-1:0]      pop_param,
    output wire [15:0]                p_e_h_pairs,       // e-h 对数 / 周期
    output wire                       p_coherent,        // 相干性
    output wire [`QIS_GPR_W-1:0]      p_result,

    // ── v3.0 新增: 电磁域接口 (EM) ──
    input  wire [2:0]                 emq_pulse_shape,   // 0=SQ, 1=GAUSS, 2=DRAG, 3=CPMG, 4=RABI
    input  wire [7:0]                 emq_rabi_freq,     // Rabi 频率 (kHz)
    input  wire [15:0]                emq_pulse_dur_ns,
    input  wire [7:0]                 emq_drag_alpha,
    output wire [7:0]                 em_h_eff,
    output wire [7:0]                 em_omega_rabi,
    output wire                       emq_active,
    output wire                       emq_rabi_pi,
    output wire [`QIS_GPR_W-1:0]      emq_result,

    // ── v3.0 新增: 热域接口 (Th) ──
    input  wire                       th_microchannel_on,
    input  wire [3:0]                 th_coolant_flow,
    input  wire [7:0]                 th_ambient_temp,
    input  wire [7:0]                 th_trip_high,
    input  wire [7:0]                 th_trip_crit,
    output wire [7:0]                 th_temperature,
    output wire                       th_alarm_high,
    output wire                       th_alarm_crit,
    output wire                       th_stable,

    // ── v3.0 新增: 5 域 FSM 接口 ──
    input  wire [1:0]                 coupling_mode,     // 0=FINE, 1=COARSE, 2=FASTFEEDBACK
    output wire [3:0]                 fsm_5d_state_out,
    output wire [3:0]                 fsm_5d_step_out,
    output wire                       fsm_5d_busy,

    // -- RCM-v4: observability bus --
    input  wire [3:0]                 obs_sel,
    output wire [63:0]                obs_bus,

    // ── v3.0 新增: 电域接口 (E) — 偏压与自旋力矩 ──
    input  wire [7:0]                 bias_v,            // MTJ 偏置电压 (mV)
    input  wire [7:0]                 spin_torque_x,     // 自旋力矩 X (E→M 反馈)
    input  wire [7:0]                 spin_torque_y,     // 自旋力矩 Y (E→M 反馈)

    // ── 状态输出与调试 ──
    output wire                       pcu_halted,
    output wire [`QIS_GPR_W*16-1:0]   gpr_dump,
    output wire [`QIS_PSI_W*16-1:0]   psi_dump,
    output wire [`QIS_ACC_W-1:0]      acc_out,
    output wire [`QIS_PC_W-1:0]       pc_out,
    output wire [7:0]                 pcu_id_out,
    output wire [2:0]                 task_domain_out
);

    // ═══════════════════════════════════════════════════════════
    // 内部信号
    // ═══════════════════════════════════════════════════════════

    // 5 域状态 (O-02: 由 qis_fsm_5d_pipelined 驱动 delta_t_optical/quench)
    wire [7:0]  delta_t_optical;
    reg  [7:0]  delta_t_joule;       // P→E 反馈驱动, 保持 reg
    wire [7:0]  delta_t_quench;

    // BRAM 实例化 (O-01: 真正同步读 BRAM)
    wire [`QIS_GPR_W-1:0]      gpr_q1, gpr_q2, gpr_q3;
    wire [`QIS_GPR_W*16-1:0]   gpr_dump_int;
    // GOLDEN D6-ALIGN: PSI 存储 = 双 256-bit 全数组寄存器 (16 lane x 16-bit re/im),
    // 替代原 16x16-bit 单写端口 BRAM (WOP 全数组写回单周期不可行)
    reg [255:0] rf_psi_re;
    reg [255:0] rf_psi_im;
    wire [`QIS_PSI_W*16-1:0]   psi_dump_int;
    reg [`QIS_ACC_W-1:0] acc_reg;
    reg [`QIS_PC_W-1:0]  pc_reg;
    reg [`QIS_BC_W-1:0]  bc_reg;

    // FSM_5D (O-02: 由 qis_fsm_5d_pipelined 驱动)
    wire [3:0]  fsm_5d_state;
    wire [3:0]  fsm_5d_step;
    wire        fsm_5d_busy_reg;
    wire        fsm_5d_checkpoint_pulse;

    // 5 域反馈 (Fix-3: h_eff_em/omega_rabi_em 改为 wire, 来自 QTM_M)
    reg [7:0]  hk_temp_factor;     // 来自 Th 域
    reg [7:0]  t1_factor;          // 来自 Th 域
    reg [7:0]  t2_factor;          // 来自 Th 域
    wire [7:0] h_eff_em;           // 来自 QTM_M (LLG 后)
    wire [7:0] omega_rabi_em;      // 来自 QTM_M (LLG 后)
    reg [7:0]  th_temp;
    reg        th_alarm_h;
    reg        th_alarm_c;

    wire [7:0] hk0_t = 8'd192;  // 1.5 T × 128

    // 7 域任务标志
    reg [2:0]  task_domain_reg;

    // TIA_OTA 输出
    reg [31:0] tia_out;

    // SAR_ADC
    reg [7:0]  sar_reg;
    reg [2:0]  sar_state;
    reg [7:0]  sar_target;

    // ═══════════════════════════════════════════════════════════
    // SEC 安全指令族执行单元 (v3.2, 6 条: HMAC/INTENT/FILTER/KEM/SIGN/QKD)
    // 攻防遥测输出接入 NoC 遥测 (thermal 域低优先级)
    // ═══════════════════════════════════════════════════════════
    reg  [3:0]  sec_op_reg;
    wire [31:0] sec_result_w;
    wire [31:0] sec_result_comb_w;
    wire        sec_result_valid_w;
    wire [5:0]  sec_attack_w;
    wire [2:0]  sec_defense_w;
    wire [7:0]  sec_attack_count_w;
    wire [7:0]  sec_qber_w;

    sec_unit u_sec (
        .clk(clk), .rst_n(rst_n),
        .sec_op(sec_op_reg),
        .op_a(op_a), .op_b(op_b),
        .exec_valid(dec_is_sec && (cpu_state == CPU_WAIT)),
        .exec_ready(),
        .result(sec_result_w), .result_valid(sec_result_valid_w),
        .result_comb(sec_result_comb_w),
        .attack_status(sec_attack_w), .defense_action(sec_defense_w),
        .attack_count(sec_attack_count_w), .qber_sample(sec_qber_w)
    );

    // 攻击遥测 → 热域状态 (低优先级安全事件注入)
    reg [5:0] sec_attack_reg;
    reg [2:0] sec_defense_reg;
    reg [7:0] sec_attack_count_reg;
    reg [7:0] sec_qber_reg;

    // 新增: 最小 CPU 执行路径信号
    // ═══════════════════════════════════════════════════════════
    localparam [3:0] CPU_IDLE       = 4'd0;
    localparam [3:0] CPU_FETCH      = 4'd1;
    localparam [3:0] CPU_DECODE     = 4'd2;
    localparam [3:0] CPU_READ       = 4'd3;
    localparam [3:0] CPU_READ2      = 4'd8;   // BRAM 同步读需要额外一拍锁存操作数
    localparam [3:0] CPU_EXEC       = 4'd4;
    localparam [3:0] CPU_WAIT       = 4'd5;
    localparam [3:0] CPU_WRITEBACK  = 4'd6;
    localparam [3:0] CPU_HALTED     = 4'd7;

    reg [3:0]  cpu_state;
    reg        cpu_halted;
    reg        pcu_halted_reg;

    // 指令/数据存储器 (64 字, 与 sram_waddr[5:0] 对齐)
    reg [`QIS_GPR_W-1:0] iram [0:63];
    reg [`QIS_GPR_W-1:0] dmem [0:63];

    // IF/ID 寄存器
    reg [`QIS_GPR_W-1:0] inst_reg;
    reg [7:0]  dec_opcode;
    reg [3:0]  dec_rd, dec_rs1, dec_rs2;
    reg [11:0] dec_imm12;
    reg [`QIS_GPR_W-1:0] dec_imm;

    // 译码结果 (ID 阶段锁存)
    reg [5:0]  dec_alu_op;   // [RCM-v4] 6-bit 对齐 decoder/alu 端口 (bit4=SCALAR 标记, bit5 恒 0)
    reg [2:0]  dec_sec_op;   // SEC 子操作 (decoder sec_op 锁存, v3.2)
    reg [3:0]  dec_family;
    reg        dec_is_halt;
    reg        dec_is_branch;
    reg        dec_is_load;
    reg        dec_is_store;
    reg        dec_uses_psi;
    reg        dec_uses_acc;
    reg        dec_is_sys;
    reg        dec_is_complex;
    reg        dec_is_jal;
    reg        dec_is_sec;    // SEC 安全指令族 (v3.2, family A/B)

    // 读出的源操作数
    reg [`QIS_GPR_W-1:0] op_a, op_b;

    // ALU / 执行结果缓存 (WB 阶段使用)
    // GOLDEN D6-ALIGN: PSI 结果 = 16-lane 全数组 (re/im 各 256-bit), 废除单通道 psi_result
    reg [`QIS_GPR_W-1:0] alu_gpr_res_reg;
    reg [255:0] alu_psi_re_res_reg;
    reg [255:0] alu_psi_im_res_reg;
    reg [`QIS_ACC_W-1:0] alu_acc_inc_reg;
    reg        alu_we_gpr_reg;
    reg        alu_we_psi_reg;
    reg        alu_acc_en_reg;
    reg        alu_acc_clr_reg;
    reg        alu_branch_taken_reg;
    reg [`QIS_PC_W-1:0] branch_target_reg;
    reg        alu_is_jal_reg;

    // 写回 BRAM/ACC 的组合控制信号
    reg        cpu_gpr_we;
    reg        cpu_psi_we;
    reg        cpu_acc_en;
    reg        cpu_acc_clr;
    reg [3:0]  cpu_waddr;
    reg [`QIS_GPR_W-1:0] cpu_wdata_gpr;
    reg [`QIS_ACC_W-1:0] cpu_acc_inc;

    // 译码器输出线
    wire [3:0]  dec_family_w;
    wire [5:0]  dec_alu_op_w;   // [RCM-v4] 6-bit 对齐
    wire [2:0]  dec_sec_op_w;   // PHASE4: SEC 子操作
    wire [5:0]  dec_latency_w;
    wire        dec_is_sys_w;
    wire        dec_is_halt_w;
    wire        dec_uses_psi_w;
    wire        dec_uses_acc_w;
    wire        dec_is_complex_w;
    wire        dec_is_branch_w;
    wire        dec_is_load_w;
    wire        dec_is_store_w;
    wire        dec_is_illegal_w;

    // ALU 输出线
    wire [`QIS_GPR_W-1:0] alu_gpr_result_w;
    wire [255:0] alu_psi_re_result_w;
    wire [255:0] alu_psi_im_result_w;
    wire [`QIS_ACC_W-1:0] alu_acc_inc_w;
    wire        alu_write_gpr_w;
    wire        alu_write_psi_w;
    wire        alu_acc_en_w;
    wire        alu_acc_clr_w;
    wire        alu_branch_taken_w;

    // ALU 内部需要两拍的复杂指令 (Stage1 锁存 → Stage2 组合输出)
    // GOLDEN D2: dec_alu_op 5-bit - 复杂指令判定按低 4 位 (QOP/WOP/MOP/TOP 编码不变)
    wire        alu_two_cycle = (dec_alu_op[3:0] == 4'h0) ||   // QQ
                                (dec_alu_op[3:0] == 4'h2) ||   // QWT
                                (dec_alu_op[3:0] == 4'h5) ||   // WATT
                                (dec_alu_op[3:0] == 4'hA) ||   // MAC
                                (dec_alu_op[3:0] == 4'hC) ||   // TTC
                                (dec_alu_op[3:0] == 4'hD);     // TTM

    // LSU 地址与数据
    wire [`QIS_GPR_W-1:0] lsu_addr_full = op_a + {{20{dec_imm12[11]}}, dec_imm12};
    wire [5:0]  lsu_addr = lsu_addr_full[5:0];
    wire [`QIS_GPR_W-1:0] dmem_rdata = dmem[lsu_addr];

    // ═══════════════════════════════════════════════════════════
    // ① 指令存储器 IRAM (64 × 32-bit)
    //    通过 sram_we/sram_waddr[5:0]/sram_wdata 外部加载指令
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk) begin
        if (sram_we) iram[sram_waddr[5:0]] <= sram_wdata;
    end

    initial begin
        integer i;
        for (i = 0; i < 64; i = i + 1) iram[i] = {`OP_NOP, 24'd0};
        for (i = 0; i < 64; i = i + 1) dmem[i] = 32'd0;
    end

    // ═══════════════════════════════════════════════════════════
    // ② 数据存储器 DMEM (64 × 32-bit, 供 LSU LD/ST 使用)
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk) begin
        if (cpu_state == CPU_WRITEBACK && dec_is_store && !sram_we)
            dmem[lsu_addr] <= op_b;
    end

    // ═══════════════════════════════════════════════════════════
    // ③ 译码器 / 执行单元实例化
    // ═══════════════════════════════════════════════════════════
    qis_decoder u_dec (
        .opcode    (inst_reg[31:24]),
        .inst_word (inst_reg),
        .family    (dec_family_w),
        .alu_op    (dec_alu_op_w),
        .latency   (dec_latency_w),
        .is_sys    (dec_is_sys_w),
        .is_halt   (dec_is_halt_w),
        .uses_psi  (dec_uses_psi_w),
        .uses_acc  (dec_uses_acc_w),
        .is_complex(dec_is_complex_w),
        .is_branch (dec_is_branch_w),
        .is_load   (dec_is_load_w),
        .is_store  (dec_is_store_w),
        .is_illegal(dec_is_illegal_w),
        .sec_op    (dec_sec_op_w)
    );

    qis_alu u_alu (
        .clk          (clk),
        .rst_n        (rst_n),
        .alu_op       (dec_alu_op),
        .a            (op_a),
        .b            (op_b),
        .psi_re_in    (rf_psi_re),       // GOLDEN D6-ALIGN: 16-lane 全数组
        .psi_im_in    (rf_psi_im),
        .imm          (dec_imm),
        .imm4         (dec_imm[3:0]),
        .acc_in       (acc_reg),
        .entropy_s    (8'd64),           // GOLDEN D9: 熵模型 = sim init 64
        .is_branch    (dec_is_branch),
        .gpr_result   (alu_gpr_result_w),
        .psi_re_out   (alu_psi_re_result_w),
        .psi_im_out   (alu_psi_im_result_w),
        .acc_inc      (alu_acc_inc_w),
        .write_gpr    (alu_write_gpr_w),
        .write_psi    (alu_write_psi_w),
        .acc_en       (alu_acc_en_w),
        .acc_clr      (alu_acc_clr_w),
        .branch_taken (alu_branch_taken_w)
    );

    // ═══════════════════════════════════════════════════════════
    // ④ 寄存器堆 — GPR 写端口复用 (PSI 存储为全数组寄存器, 见 CPU_WRITEBACK)
    //    - 外部 sram_we 期间 CPU 停顿, 不操作 GPR/PSI
    //    - 正常执行时由 CPU FSM 控制写回
    // ═══════════════════════════════════════════════════════════
    wire        cpu_rf_read = (cpu_state == CPU_READ)  ||
                              (cpu_state == CPU_READ2) ||
                              (cpu_state == CPU_EXEC)  ||
                              (cpu_state == CPU_WAIT);

    wire [3:0]  gpr_raddr1 = cpu_rf_read ? dec_rs1 : gpr_dump_int[`QIS_GPR_W*1 +: 4];
    wire [3:0]  gpr_raddr2 = cpu_rf_read ? dec_rs2 : gpr_dump_int[`QIS_GPR_W*2 +: 4];

    // GPR 写端口复用: 仅由 CPU 写回控制 (sram_we 用于加载 IRAM)
    wire        gpr_we_mux   = (cpu_state == CPU_WRITEBACK) && !sram_we && cpu_gpr_we;
    wire [3:0]  gpr_waddr_mux = cpu_waddr;
    wire [`QIS_GPR_W-1:0] gpr_wdata_mux = cpu_wdata_gpr;

// GOLDEN D6-ALIGN: PSI 写不再经单通道 BRAM 端口 (见 CPU_WRITEBACK 全数组写回)

    // GPR BRAM 实例 (16 × 32-bit)
    qis_bram_gpr u_gpr_bram (
        .clk    (clk),
        .we     (gpr_we_mux),
        .waddr  (gpr_waddr_mux),
        .wdata  (gpr_wdata_mux),
        .raddr1 (gpr_raddr1),
        .raddr2 (gpr_raddr2),
        .raddr3 (sram_waddr[3:0]),
        .rdata1 (gpr_q1),
        .rdata2 (gpr_q2),
        .rdata3 (gpr_q3),
        .dump   (gpr_dump_int)
    );

    // GOLDEN D6-ALIGN: PSI 存储已换为 rf_psi_re/rf_psi_im 全数组寄存器 (见声明);
    // psi_dump 由文件尾部 assign 驱动 (实部全数组)

    // ═══════════════════════════════════════════════════════════
    // ⑤ CPU 控制 FSM (FETCH → DECODE → READ → READ2 → EXEC → WRITEBACK)
    //    READ2 用于适配同步 BRAM 的 1 周期读延迟
    // ═══════════════════════════════════════════════════════════

    // 组合逻辑: 写回控制信号
    always @(*) begin
        cpu_gpr_we    = 1'b0;
        cpu_psi_we    = 1'b0;
        cpu_acc_en    = 1'b0;
        cpu_acc_clr   = 1'b0;
        cpu_waddr     = 4'd0;
        cpu_wdata_gpr = 32'd0;
        cpu_acc_inc   = 64'd0;

        if (cpu_state == CPU_WRITEBACK && !sram_we) begin
            cpu_waddr = dec_rd;
            if (alu_is_jal_reg) begin
                cpu_wdata_gpr = {16'd0, pc_reg + 16'd1};
                cpu_gpr_we    = (dec_rd != 4'd0);
            end else begin
                cpu_wdata_gpr = alu_gpr_res_reg;
                cpu_gpr_we    = alu_we_gpr_reg && (dec_rd != 4'd0);
            end
            // GOLDEN D6-ALIGN: PSI 写 = 全数组, 不受 rd 门控 (WOP rd 字段无单通道语义)
            cpu_psi_we    = alu_we_psi_reg;
            cpu_acc_inc   = alu_acc_inc_reg;
            cpu_acc_en    = alu_acc_en_reg;
            cpu_acc_clr   = alu_acc_clr_reg;
        end
    end

    // 时序逻辑: FSM + PC + ACC + 结果锁存
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cpu_state        <= CPU_IDLE;
            cpu_halted       <= 1'b0;
            pcu_halted_reg   <= 1'b0;
            acc_reg          <= 0;
            pc_reg           <= 0;
            bc_reg           <= 0;
            task_domain_reg  <= TASK_DOMAIN;

            inst_reg         <= {`OP_NOP, 24'd0};
            dec_opcode       <= `OP_NOP;
            dec_rd           <= 4'd0;
            dec_rs1          <= 4'd0;
            dec_rs2          <= 4'd0;
            dec_imm12        <= 12'd0;
            dec_imm          <= 32'd0;
            dec_alu_op       <= 6'h1F;
            dec_sec_op       <= 3'd0;
            dec_family       <= 4'h7;
            dec_is_halt      <= 1'b0;
            dec_is_branch    <= 1'b0;
            dec_is_load      <= 1'b0;
            dec_is_store     <= 1'b0;
            dec_uses_psi     <= 1'b0;
            dec_uses_acc     <= 1'b0;
            dec_is_sys       <= 1'b0;
            dec_is_complex   <= 1'b0;
            dec_is_jal       <= 1'b0;

            op_a             <= 32'd0;
            op_b             <= 32'd0;

            alu_gpr_res_reg  <= 32'd0;
            alu_psi_re_res_reg <= 256'd0;
            alu_psi_im_res_reg <= 256'd0;
            rf_psi_re        <= 256'd0;
            rf_psi_im        <= 256'd0;
            alu_acc_inc_reg  <= 64'd0;
            alu_we_gpr_reg   <= 1'b0;
            alu_we_psi_reg   <= 1'b0;
            alu_acc_en_reg   <= 1'b0;
            alu_acc_clr_reg  <= 1'b0;
            alu_branch_taken_reg <= 1'b0;
            branch_target_reg    <= 16'd0;
            alu_is_jal_reg       <= 1'b0;
        end else if (!sram_we) begin
            // 外部加载期间 CPU 停顿, IRAM 在独立 always 中写入
            case (cpu_state)
                CPU_IDLE: begin
                    if (pcu_active && !cpu_halted)
                        cpu_state <= CPU_FETCH;
                end

                CPU_FETCH: begin
                    inst_reg  <= iram[pc_reg[5:0]];
                    cpu_state <= CPU_DECODE;
                end

                CPU_DECODE: begin
                    dec_opcode <= inst_reg[31:24];
                    dec_rd     <= inst_reg[23:20];
                    dec_rs1    <= inst_reg[19:16];
                    dec_rs2    <= inst_reg[15:12];
                    dec_imm12  <= inst_reg[11:0];
                    dec_imm    <= {20'b0, inst_reg[11:0]};

                    dec_alu_op    <= dec_alu_op_w;
                    dec_sec_op    <= dec_sec_op_w;
                    dec_family    <= dec_family_w;
                    dec_is_halt   <= dec_is_halt_w;
                    dec_is_branch <= dec_is_branch_w;
                    dec_is_load   <= dec_is_load_w;
                    dec_is_store  <= dec_is_store_w;
                    dec_uses_psi  <= dec_uses_psi_w;
                    dec_uses_acc  <= dec_uses_acc_w;
                    dec_is_sys    <= dec_is_sys_w;
                    dec_is_sec    <= (dec_family_w == 4'hA) || (dec_family_w == 4'hB);

                    dec_is_complex<= dec_is_complex_w;
                    dec_is_jal    <= (dec_family_w == `FAMILY_BRH) && (dec_alu_op_w[3:0] == 4'h3);

                    if (dec_is_halt_w) begin
                        cpu_halted     <= 1'b1;
                        pcu_halted_reg <= 1'b1;
                        cpu_state      <= CPU_HALTED;
                    end else begin
                        cpu_state <= CPU_READ;
                    end
                end

                CPU_READ: begin
                    // 设置 BRAM 读地址 (组合逻辑); 同步 BRAM 需再一拍才能得到数据
                    cpu_state <= CPU_READ2;
                end

                CPU_READ2: begin
                    // 本拍末 BRAM 读数据已稳定, 锁存到操作数寄存器 (PSI 为组合全数组读, 无需锁存)
                    op_a     <= gpr_q1;
                    op_b     <= gpr_q2;
                    cpu_state <= CPU_EXEC;
                end

                CPU_EXEC: begin
                    // 保存分支/跳转信息
                    branch_target_reg <= pc_reg + 16'd1 + {{4{dec_imm12[11]}}, dec_imm12};
                    alu_is_jal_reg    <= dec_is_jal;

                    if (dec_is_load) begin
                        // LD: 从 DMEM 读数, 下一拍写回 GPR[rd]
                        alu_gpr_res_reg <= dmem_rdata;
                        alu_we_gpr_reg  <= 1'b1;
                        alu_we_psi_reg  <= 1'b0;
                        alu_acc_en_reg  <= 1'b0;
                        alu_acc_clr_reg <= 1'b0;
                        alu_branch_taken_reg <= 1'b0;
                        cpu_state <= CPU_WRITEBACK;
                    end
                    else if (dec_is_store) begin
                        // ST: 在 WRITEBACK 阶段把 op_b 写入 DMEM
                        alu_we_gpr_reg  <= 1'b0;
                        alu_we_psi_reg  <= 1'b0;
                        alu_acc_en_reg  <= 1'b0;
                        alu_acc_clr_reg <= 1'b0;
                        alu_branch_taken_reg <= 1'b0;
                        cpu_state <= CPU_WRITEBACK;
                    end
                    else if (dec_family == `FAMILY_POP) begin
                        // POP: 直接取光子域结果
                        alu_gpr_res_reg <= p_result;
                        alu_we_gpr_reg  <= 1'b1;
                        alu_we_psi_reg  <= 1'b0;
                        alu_acc_en_reg  <= 1'b0;
                        alu_acc_clr_reg <= 1'b0;
                        alu_branch_taken_reg <= 1'b0;
                        cpu_state <= CPU_WRITEBACK;
                    end
                    else if (dec_family == `FAMILY_EMQ) begin
                        // EMQ: 直接取电磁域结果
                        alu_gpr_res_reg <= emq_result;
                        alu_we_gpr_reg  <= 1'b1;
                        alu_we_psi_reg  <= 1'b0;
                        alu_acc_en_reg  <= 1'b0;
                        alu_acc_clr_reg <= 1'b0;
                        alu_branch_taken_reg <= 1'b0;
                        cpu_state <= CPU_WRITEBACK;
                    end
                    else if (dec_family == `FAMILY_SCALAR) begin
                        // SCALAR: 由于 qis_alu 缺少 family 输入, 在 FSM 中直接计算
                        // GOLDEN D2: decoder 现发射 5'h10..13 - 低 4 位即 PASS/ADD/MUL/MAX
                        case (dec_alu_op[3:0])
                            4'h0: alu_gpr_res_reg <= op_a;                       // PASS
                            4'h1: alu_gpr_res_reg <= op_a + op_b;                // ADD
                            4'h2: alu_gpr_res_reg <= op_a * op_b;                // MUL
                            4'h3: alu_gpr_res_reg <= ($signed(op_a) > $signed(op_b)) ? op_a : op_b; // MAX
                            default: alu_gpr_res_reg <= op_a;
                        endcase
                        alu_we_gpr_reg  <= 1'b1;
                        alu_we_psi_reg  <= 1'b0;
                        alu_acc_en_reg  <= 1'b0;
                        alu_acc_clr_reg <= 1'b0;
                        alu_branch_taken_reg <= 1'b0;
                        cpu_state <= CPU_WRITEBACK;
                    end
                    else if (dec_is_sec) begin

                        // SEC: EXEC 拍设置 sec_op - GOLDEN D10 后 decoder alu_op=4'hF (不可再作子码),
                        // 直接锁存 decoder sec_op 输出 (0=HMAC 1=INTENT 2=FILTER 3=KEM 4=SIGN 5=QKD)
                        sec_op_reg <= dec_sec_op;
                        alu_we_gpr_reg  <= 1'b1;
                        alu_we_psi_reg  <= 1'b0;
                        alu_acc_en_reg  <= 1'b0;
                        alu_acc_clr_reg <= 1'b0;
                        alu_branch_taken_reg <= 1'b0;
                        cpu_state <= CPU_WAIT;   // sec_unit 计算拍
                    end
                    else if (dec_is_sys) begin
                        // NOP / BARRIER: 不写回
                        alu_we_gpr_reg  <= 1'b0;
                        alu_we_psi_reg  <= 1'b0;
                        alu_acc_en_reg  <= 1'b0;
                        alu_acc_clr_reg <= 1'b0;
                        alu_branch_taken_reg <= 1'b0;
                        cpu_state <= CPU_WRITEBACK;
                    end
                    else if (dec_is_branch) begin
                        // BRH: 跳转结果由 ALU 比较得出, JAL 额外写回 PC+1
                        alu_gpr_res_reg  <= 32'd0;
                        alu_psi_re_res_reg <= 256'd0;
                        alu_psi_im_res_reg <= 256'd0;
                        alu_acc_inc_reg  <= 64'd0;
                        alu_we_gpr_reg   <= dec_is_jal;   // 仅 JAL 写链接地址
                        alu_we_psi_reg   <= 1'b0;
                        alu_acc_en_reg   <= 1'b0;
                        alu_acc_clr_reg  <= 1'b0;
                        alu_branch_taken_reg <= alu_branch_taken_w;
                        cpu_state <= CPU_WRITEBACK;
                    end
                    else begin
                        // QOP / WOP / MOP / TOP: 交给 qis_alu
                        if (alu_two_cycle) begin
                            cpu_state <= CPU_WAIT;
                        end else begin
                            alu_gpr_res_reg <= alu_gpr_result_w;
                            alu_psi_re_res_reg <= alu_psi_re_result_w;
                            alu_psi_im_res_reg <= alu_psi_im_result_w;
                            alu_acc_inc_reg <= alu_acc_inc_w;
                            alu_we_gpr_reg  <= alu_write_gpr_w;
                            alu_we_psi_reg  <= alu_write_psi_w;
                            alu_acc_en_reg  <= alu_acc_en_w;
                            alu_acc_clr_reg <= alu_acc_clr_w;
                            alu_branch_taken_reg <= alu_branch_taken_w;
                            cpu_state <= CPU_WRITEBACK;
                        end
                    end
                end

                CPU_WAIT: begin
                    if (dec_is_sec) begin
                        // SEC 计算拍: sec_op_reg 稳定 + op_a/op_b 仍有效, 捕获组合结果
                        alu_gpr_res_reg <= sec_result_comb_w;
                        alu_psi_re_res_reg <= 256'd0;
                        alu_psi_im_res_reg <= 256'd0;
                        alu_acc_inc_reg <= 64'd0;
                        alu_we_gpr_reg  <= 1'b1;
                        alu_we_psi_reg  <= 1'b0;
                        alu_acc_en_reg  <= 1'b0;
                        alu_acc_clr_reg <= 1'b0;
                        sec_attack_reg   <= sec_attack_w;
                        sec_defense_reg  <= sec_defense_w;
                        sec_attack_count_reg <= sec_attack_count_w;
                        sec_qber_reg     <= sec_qber_w;
                        cpu_state <= CPU_WRITEBACK;
                    end else begin
                    // 复杂指令第二拍: ALU Stage2 组合输出基于 Stage1 寄存器
                    alu_gpr_res_reg <= alu_gpr_result_w;
                    alu_psi_re_res_reg <= alu_psi_re_result_w;
                    alu_psi_im_res_reg <= alu_psi_im_result_w;
                    alu_acc_inc_reg <= alu_acc_inc_w;
                    alu_we_gpr_reg  <= alu_write_gpr_w;
                    alu_we_psi_reg  <= alu_write_psi_w;
                    alu_acc_en_reg  <= alu_acc_en_w;
                    alu_acc_clr_reg <= alu_acc_clr_w;
                    alu_branch_taken_reg <= alu_branch_taken_w;
                    cpu_state <= CPU_WRITEBACK;
                    end
                end

                CPU_WRITEBACK: begin
                    // 寄存器写使能/数据由组合逻辑产生, 本拍上升沿写入 BRAM
                    // GOLDEN D6-ALIGN: PSI 全数组写回 (原单通道 BRAM 写)
                    if (cpu_psi_we) begin
                        rf_psi_re <= alu_psi_re_res_reg;
                        rf_psi_im <= alu_psi_im_res_reg;
                    end
                    // ACC 更新
                    if (cpu_acc_clr)
                        acc_reg <= 64'd0;
                    else if (cpu_acc_en)
                        acc_reg <= acc_reg + cpu_acc_inc;

                    // PC 更新
                    if (alu_branch_taken_reg)
                        pc_reg <= branch_target_reg;
                    else
                        pc_reg <= pc_reg + 16'd1;

                    // 继续取指
                    cpu_state <= CPU_FETCH;
                end

                CPU_HALTED: begin
                    // 停机后保持, 直到复位
                end

                default: cpu_state <= CPU_IDLE;
            endcase
        end
    end

    // 输出分配
    assign sram_rdata = gpr_q3;                    // 1 周期延迟同步读 (保持既有行为)
    assign gpr_dump   = gpr_dump_int;
    assign psi_dump   = psi_dump_int;
    // GOLDEN D6-ALIGN: psi_dump = PSI 实部全数组 (16 lane x 16-bit, lane15 @ MSB 同原 BRAM dump 字序);
    // 存储已扩为 2x256-bit (re/im), 16x16 dump 仅能承载实部
    assign psi_dump_int = rf_psi_re;
    assign acc_out    = acc_reg;
    assign pc_out     = pc_reg;
    assign pcu_id_out = PCU_ID;
    assign task_domain_out = task_domain_reg;
    assign pcu_halted = pcu_halted_reg;

    // ═══════════════════════════════════════════════════════════
    // ② TIA_OTA (与 v2 一致)
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) tia_out <= 32'd0;
        else if (tia_enable)
            tia_out <= {{16'd0}, {tia_in_p} - {tia_in_n}, 16'd0} << 4;
    end

    // ═══════════════════════════════════════════════════════════
    // ③ SAR_ADC (与 v2 一致)
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sar_reg    <= 8'd0;
            sar_state  <= 3'd0;
            sar_target <= 8'd0;
        end else if (sar_start) begin
            sar_target <= tia_out[15:8];
            sar_state  <= 3'd0;
            sar_reg    <= 8'd128;
        end else if (sar_state < 3'd7) begin
            sar_state <= sar_state + 1;
            if (sar_reg < sar_target)
                sar_reg <= sar_reg | (8'd128 >> sar_state);
            else
                sar_reg <= sar_reg & ~(8'd128 >> sar_state);
        end
    end
    assign sar_dout  = sar_reg;
    assign sar_valid = (sar_state == 3'd7);

    // ═══════════════════════════════════════════════════════════
    // ④ v3.0 新增: QTM_P 光子域实例化
    // ═══════════════════════════════════════════════════════════
    wire [15:0] p_e_h_pairs_int;
    wire [7:0]  p_excess;
    wire        p_coherent_int;
    wire [15:0] p_photon_flux;
    wire [31:0] p_result_int;
    wire        p_busy;

    qtm_photonic u_qtm_p (
        .clk             (clk),
        .rst_n           (rst_n),
        .photo_enable    (photo_enable),
        .wl_sel          (photo_wl_sel),
        .power_in_dbm    (photo_power_dbm),
        .pop_op          (pop_op),
        .pop_param       (pop_param),
        .e_h_pair_count  (p_e_h_pairs_int),
        .excess_carrier  (p_excess),
        .coherent_flag   (p_coherent_int),
        .photon_flux     (p_photon_flux),
        .pop_result      (p_result_int),
        .photo_busy      (p_busy)
    );

    assign p_e_h_pairs = p_e_h_pairs_int;
    assign p_coherent  = p_coherent_int;
    assign p_result    = p_result_int;

    // P→E: 光电流 → delta_t_joule
    always @(posedge clk) begin
        delta_t_joule <= p_e_h_pairs_int[7:0] >> 3;  // 简化
    end

    // ═══════════════════════════════════════════════════════════
    // ⑤ v3.0 新增: QTM_EM 电磁域实例化
    // ═══════════════════════════════════════════════════════════
    wire [7:0]  em_h_eff_int;
    wire [7:0]  em_omega_rabi_int;
    wire [7:0]  em_phase_acc;
    wire        emq_active_int;
    wire        emq_pi_int;
    wire [3:0]  emq_pulse_count;
    wire [31:0] emq_result_int;

    qtm_electromagnetic u_qtm_em (
        .clk             (clk),
        .rst_n           (rst_n),
        .pulse_shape     (emq_pulse_shape),
        .rabi_freq       (emq_rabi_freq),
        .pulse_dur_ns    (emq_pulse_dur_ns),
        .drag_alpha      (emq_drag_alpha),
        .hk_eff_in       (hk0_t),
        .hk_factor       (hk_temp_factor),
        .pulse_count_in  (4'd0),
        .h_eff           (em_h_eff_int),
        .omega_rabi      (em_omega_rabi_int),
        .phase_acc       (em_phase_acc),
        .emq_active      (emq_active_int),
        .rabi_pi         (emq_pi_int),
        .pulse_count_out (emq_pulse_count),
        .emq_result      (emq_result_int)
    );

    assign em_h_eff       = em_h_eff_int;
    assign em_omega_rabi  = em_omega_rabi_int;
    assign emq_active     = emq_active_int;
    assign emq_rabi_pi    = emq_pi_int;
    assign emq_result     = emq_result_int;

    // (Fix-3: h_eff_em / omega_rabi_em 改为 wire, 由 QTM_M 驱动)

    // ═══════════════════════════════════════════════════════════
    // ⑥ v3.0 新增: QTM_TH 热域实例化
    // ═══════════════════════════════════════════════════════════
    wire [7:0] th_temp_int;
    wire [7:0] th_delta_t_int;
    wire       th_alarm_h_int;
    wire       th_alarm_c_int;
    wire       th_stable_int;
    wire [7:0] hk_factor_int;
    wire [7:0] t1_factor_int;
    wire [7:0] t2_factor_int;

    qtm_thermal u_qtm_th (
        .clk             (clk),
        .rst_n           (rst_n),
        .delta_t_optical (delta_t_optical),
        .delta_t_joule   (delta_t_joule),
        .delta_t_quench  (delta_t_quench),
        .microchannel_on (th_microchannel_on),
        .coolant_flow_rate(th_coolant_flow),
        .ambient_temp    (th_ambient_temp),
        .th_trip_high    (th_trip_high),
        .th_trip_crit    (th_trip_crit),
        .temperature_out (th_temp_int),
        .delta_t_total   (th_delta_t_int),
        .th_alarm_high   (th_alarm_h_int),
        .th_alarm_crit   (th_alarm_c_int),
        .th_stable       (th_stable_int),
        .hk_temp_factor  (hk_factor_int),
        .t1_factor       (t1_factor_int),
        .t2_factor       (t2_factor_int)
    );

    assign th_temperature = th_temp_int;
    assign th_alarm_high  = th_alarm_h_int;
    assign th_alarm_crit  = th_alarm_c_int;
    assign th_stable      = th_stable_int;

    always @(posedge clk) begin
        th_temp      <= th_temp_int;
        th_alarm_h   <= th_alarm_h_int;
        th_alarm_c   <= th_alarm_c_int;
        hk_temp_factor <= hk_factor_int;
        t1_factor    <= t1_factor_int;
        t2_factor    <= t2_factor_int;
    end

    // ═══════════════════════════════════════════════════════════
    // Fix-3: QTM_E 电域实例化 (隧穿电流 + 漏电流 + 偏压)
    // ═══════════════════════════════════════════════════════════
    wire [15:0] e_read_current;
    wire [15:0] e_tunneling_ua;
    wire [7:0]  e_gate_leakage;
    wire [7:0]  e_em_factor;
    wire [31:0] e_pcu_id;

    qtm_electronic u_qtm_e (
        .clk            (clk),
        .rst_n          (rst_n),
        .tia_in_p       (tia_in_p),
        .tia_in_n       (tia_in_n),
        .bias_v         (bias_v),
        .emq_active     (emq_active_int),
        .read_current   (e_read_current),
        .tunneling_ua   (e_tunneling_ua),
        .gate_leakage   (e_gate_leakage),
        .em_factor      (e_em_factor),
        .pcu_e_id       (e_pcu_id)
    );

    // ═══════════════════════════════════════════════════════════
    // Fix-3: QTM_M 磁域实例化 (LLG 简化 + 各向异性场 + 温度)
    // ═══════════════════════════════════════════════════════════
    wire [15:0] m_mx, m_my, m_mz;
    wire [7:0]  m_hk_eff, m_switching_prob;
    wire [31:0] m_pcu_id;

    qtm_magnetic u_qtm_m (
        .clk              (clk),
        .rst_n            (rst_n),
        .em_h_eff_in      (em_h_eff_int),
        .em_omega_rabi_in (em_omega_rabi_int),
        .hk_temp_factor   (hk_temp_factor),
        .spin_torque_x    (spin_torque_x),
        .spin_torque_y    (spin_torque_y),
        .mx               (m_mx),
        .my               (m_my),
        .mz               (m_mz),
        .hk_eff           (m_hk_eff),
        .switching_prob   (m_switching_prob),
        .h_eff_em         (h_eff_em),        // → FSM_5D M_UPDATE
        .omega_rabi_em    (omega_rabi_em),   // → FSM_5D M_TO_Q
        .pcu_m_id         (m_pcu_id)
    );

    // ═══════════════════════════════════════════════════════════
    // ⑦ O-02 优化: 12 步 FSM_5D 拆分为 (4+8) 两级流水
    //    原 12 步单级 FSM 关键路径 144 ps → Fmax 1 GHz
    //    新 4+8 流水     关键路径  96 ps → Fmax 1.5 GHz (提速 1.5x)
    //    Stage 1 (F0, 4 步): P_ABSORB → E_TUNNEL → M_VCMA → Q_INIT
    //    Stage 2 (F1, 8 步): TH_MEASURE → P_TO_E → E_TO_M → M_TO_Q
    //                       → Q_TO_TH → TH_TO_P → COUPLE → CHECKPOINT
    //    12 步循环总周期 = 4 + 8 = 12 周期 (与原相同)
    // ═══════════════════════════════════════════════════════════

    // 流水线寄存器调试信号
    wire [15:0] pipe_p_e_h;
    wire [7:0]  pipe_p_excess;
    wire [7:0]  pipe_tia_in_p;
    wire [7:0]  pipe_sar_dout;
    wire [7:0]  pipe_em_h_eff;
    wire [7:0]  pipe_h_eff_em;
    wire [7:0]  pipe_omega_rabi_em;
    wire [7:0]  pipe_t1_factor;
    wire [7:0]  pipe_t2_factor;
    wire        pipe_valid;

    qis_fsm_5d_pipelined u_fsm_5d_pipe (
        .clk                (clk),
        .rst_n              (rst_n),
        .pcu_active         (pcu_active),
        .coupling_mode      (coupling_mode),   // G2: 顶层直连

        // Stage 1 输入 (5 域物理量采集)
        .p_e_h_pairs        (p_e_h_pairs_int),
        .p_excess           (p_excess),
        .tia_in_p           (tia_in_p),
        .sar_dout           (sar_dout),
        .em_h_eff_int       (em_h_eff_int),
        .h_eff_em           (h_eff_em),
        .omega_rabi_em      (omega_rabi_em),
        .t1_factor          (t1_factor),
        .t2_factor          (t2_factor),

        // Stage 2 输入
        .th_temp_int        (th_temp_int),
        .bias_v             (bias_v),
        .spin_torque_x      (spin_torque_x),
        .spin_torque_y      (spin_torque_y),

        // 状态/调试输出
        .fsm_5d_state_out   (fsm_5d_state),
        .fsm_5d_step_out    (fsm_5d_step),
        .fsm_5d_busy        (fsm_5d_busy_reg),
        .checkpoint_pulse   (fsm_5d_checkpoint_pulse),

        // 5 域 delta_t 输出
        .delta_t_optical_out(delta_t_optical),
        .delta_t_quench_out (delta_t_quench),

        // 流水线寄存器 (Stage 1 → Stage 2)
        .pipe_p_e_h         (pipe_p_e_h),
        .pipe_p_excess      (pipe_p_excess),
        .pipe_tia_in_p      (pipe_tia_in_p),
        .pipe_sar_dout      (pipe_sar_dout),
        .pipe_em_h_eff      (pipe_em_h_eff),
        .pipe_h_eff_em      (pipe_h_eff_em),
        .pipe_omega_rabi_em (pipe_omega_rabi_em),
        .pipe_t1_factor     (pipe_t1_factor),
        .pipe_t2_factor     (pipe_t2_factor),
        .pipe_valid         (pipe_valid),

        // RCM-v4 observability bus
        .obs_sel            (obs_sel),
        .obs_bus            (obs_bus)
    );

    // ═══════════════════════════════════════════════════════════
    // ⑧ NoC 接口 (与 v2 一致, 24-bit flit)
    // ═══════════════════════════════════════════════════════════
    assign noc_in_ready     = 5'b11111;
    assign noc_out_local    = {8'd0, fsm_5d_state, fsm_5d_step, task_domain_reg, pcu_id_out[3:0]};
    assign noc_out_n        = 24'd0;
    assign noc_out_s        = 24'd0;
    assign noc_out_e        = 24'd0;
    assign noc_out_w        = 24'd0;
    assign noc_out_valid    = {4'd0, fsm_5d_busy_reg | fsm_5d_checkpoint_pulse};

    // ── 顶层 FSM_5D 状态输出 (修复: yosys 警告 "无驱动") ──
    assign fsm_5d_state_out = fsm_5d_state;
    assign fsm_5d_step_out  = fsm_5d_step;
    assign fsm_5d_busy      = fsm_5d_busy_reg;

endmodule
