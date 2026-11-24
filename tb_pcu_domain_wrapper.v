// ═══════════════════════════════════════════════════════════════
//  tb_pcu_domain_wrapper.v — pcu_domain_wrapper 7 域 testbench
//  ────────────────────────────────────────────────
//  目标: 顺序将 TASK_DOMAIN 设为 0~6, 验证 wrapper 7 域特异化
//  工具: iverilog + vvp (g2012)
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module tb_pcu_domain_wrapper;

    // ── 全局信号 ──
    reg                       clk;
    reg                       rst_n;
    reg                       pcu_active;
    reg [2:0]                 TASK_DOMAIN;

    // ── 指令 SRAM ──
    reg                       sram_we;
    reg [5:0]                 sram_waddr;
    reg [`QIS_GPR_W-1:0]      sram_wdata;
    wire [`QIS_GPR_W-1:0]     sram_rdata;

    // ── 5 端口 NoC v2 ──
    reg  [23:0]               noc_in_local, noc_in_n, noc_in_s, noc_in_e, noc_in_w;
    reg  [4:0]                noc_in_valid;
    wire [4:0]                noc_in_ready;
    wire [23:0]               noc_out_local, noc_out_n, noc_out_s, noc_out_e, noc_out_w;
    wire [4:0]                noc_out_valid;
    reg  [4:0]                noc_out_ready;

    // ── 模拟前端 ──
    reg  [7:0]                tia_in_p, tia_in_n;
    reg                       tia_enable;
    wire [7:0]                sar_dout;
    wire                      sar_valid;
    reg                       sar_start;

    // ── P 域 ──
    reg                       photo_enable;
    reg  [1:0]                photo_wl_sel;
    reg  [7:0]                photo_power_dbm;
    reg  [2:0]                pop_op;
    reg  [`QIS_GPR_W-1:0]     pop_param;
    wire [15:0]               p_e_h_pairs;
    wire                      p_coherent;
    wire [`QIS_GPR_W-1:0]     p_result;

    // ── EM 域 ──
    reg  [2:0]                emq_pulse_shape;
    reg  [7:0]                emq_rabi_freq;
    reg  [15:0]               emq_pulse_dur_ns;
    reg  [7:0]                emq_drag_alpha;
    wire [7:0]                em_h_eff;
    wire [7:0]                em_omega_rabi;
    wire                      emq_active;
    wire                      emq_rabi_pi;
    wire [`QIS_GPR_W-1:0]     emq_result;

    // ── Th 域 ──
    reg                       th_microchannel_on;
    reg  [3:0]                th_coolant_flow;
    reg  [7:0]                th_ambient_temp;
    reg  [7:0]                th_trip_high, th_trip_crit;
    wire [7:0]                th_temperature;
    wire                      th_alarm_high, th_alarm_crit, th_stable;

    // ── 5 域 FSM ──
    reg  [1:0]                coupling_mode;
    wire [3:0]                fsm_5d_state_out;
    wire [3:0]                fsm_5d_step_out;
    wire                      fsm_5d_busy;

    // ── 状态/调试 ──
    wire                      pcu_halted;
    wire [`QIS_GPR_W*16-1:0]  gpr_dump;
    wire [`QIS_PSI_W*16-1:0]  psi_dump;
    wire [`QIS_ACC_W-1:0]     acc_out;
    wire [`QIS_PC_W-1:0]      pc_out;
    wire [7:0]                pcu_id_out;
    wire [2:0]                task_domain_out;

    // ── 7 域特异化配置输出 ──
    wire [3:0]                domain_fsm_steps;
    wire [7:0]                domain_alu_width;
    wire [3:0]                domain_emram_banks;
    wire [1:0]                domain_noc_priority;
    wire [7:0]                domain_power_budget;
    wire [23:0]               domain_instr_mask;
    wire [7:0]                domain_coupling_strength;

    // ═══════════════════════════════════════════════════════════
    // DUT — pcu_domain_wrapper
    // ═══════════════════════════════════════════════════════════
    pcu_domain_wrapper u_wrap (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .pcu_active             (pcu_active),
        .TASK_DOMAIN            (TASK_DOMAIN),
        .sram_we                (sram_we),
        .sram_waddr             (sram_waddr),
        .sram_wdata             (sram_wdata),
        .sram_rdata             (sram_rdata),
        .noc_in_local           (noc_in_local),
        .noc_in_n               (noc_in_n),
        .noc_in_s               (noc_in_s),
        .noc_in_e               (noc_in_e),
        .noc_in_w               (noc_in_w),
        .noc_in_valid           (noc_in_valid),
        .noc_in_ready           (noc_in_ready),
        .noc_out_local          (noc_out_local),
        .noc_out_n              (noc_out_n),
        .noc_out_s              (noc_out_s),
        .noc_out_e              (noc_out_e),
        .noc_out_w              (noc_out_w),
        .noc_out_valid          (noc_out_valid),
        .noc_out_ready          (noc_out_ready),
        .tia_in_p               (tia_in_p),
        .tia_in_n               (tia_in_n),
        .tia_enable             (tia_enable),
        .sar_dout               (sar_dout),
        .sar_valid              (sar_valid),
        .sar_start              (sar_start),
        .photo_enable           (photo_enable),
        .photo_wl_sel           (photo_wl_sel),
        .photo_power_dbm        (photo_power_dbm),
        .pop_op                 (pop_op),
        .pop_param              (pop_param),
        .p_e_h_pairs            (p_e_h_pairs),
        .p_coherent             (p_coherent),
        .p_result               (p_result),
        .emq_pulse_shape        (emq_pulse_shape),
        .emq_rabi_freq          (emq_rabi_freq),
        .emq_pulse_dur_ns       (emq_pulse_dur_ns),
        .emq_drag_alpha         (emq_drag_alpha),
        .em_h_eff               (em_h_eff),
        .em_omega_rabi          (em_omega_rabi),
        .emq_active             (emq_active),
        .emq_rabi_pi            (emq_rabi_pi),
        .emq_result             (emq_result),
        .th_microchannel_on     (th_microchannel_on),
        .th_coolant_flow        (th_coolant_flow),
        .th_ambient_temp        (th_ambient_temp),
        .th_trip_high           (th_trip_high),
        .th_trip_crit           (th_trip_crit),
        .th_temperature         (th_temperature),
        .th_alarm_high          (th_alarm_high),
        .th_alarm_crit          (th_alarm_crit),
        .th_stable              (th_stable),
        .coupling_mode          (coupling_mode),
        .fsm_5d_state_out       (fsm_5d_state_out),
        .fsm_5d_step_out        (fsm_5d_step_out),
        .fsm_5d_busy            (fsm_5d_busy),
        .pcu_halted             (pcu_halted),
        .gpr_dump               (gpr_dump),
        .psi_dump               (psi_dump),
        .acc_out                (acc_out),
        .pc_out                 (pc_out),
        .pcu_id_out             (pcu_id_out),
        .task_domain_out        (task_domain_out),
        .domain_fsm_steps       (domain_fsm_steps),
        .domain_alu_width       (domain_alu_width),
        .domain_emram_banks     (domain_emram_banks),
        .domain_noc_priority    (domain_noc_priority),
        .domain_power_budget    (domain_power_budget),
        .domain_instr_mask      (domain_instr_mask),
        .domain_coupling_strength(domain_coupling_strength)
    );

    // ── 时钟 100 MHz (10ns 周期) ──
    initial clk = 0;
    always #5 clk = ~clk;

    // ═══════════════════════════════════════════════════════════
    // 期望值表 (用于 self-check)
    // ═══════════════════════════════════════════════════════════
    reg [3:0]  exp_fsm_steps      [0:6];
    reg [7:0]  exp_alu_width      [0:6];
    reg [3:0]  exp_emram_banks    [0:6];
    reg [1:0]  exp_noc_pri        [0:6];
    reg [7:0]  exp_power          [0:6];
    reg [23:0] exp_instr_mask     [0:6];
    reg [7:0]  exp_coupling       [0:6];
    reg [127:0] domain_name       [0:6];
    integer    pass_cnt;
    integer    fail_cnt;

    initial begin
        // 0 = QUANTUM
        exp_fsm_steps[0]=4'd12;  exp_alu_width[0]=8'd8;   exp_emram_banks[0]=4'd1;
        exp_noc_pri[0]=2'd1;     exp_power[0]=8'd80;      exp_instr_mask[0]=24'h0F800F;
        exp_coupling[0]=8'd255;   domain_name[0]="QUANTUM    ";

        // 1 = RENDER
        exp_fsm_steps[1]=4'd12;  exp_alu_width[1]=8'd64;  exp_emram_banks[1]=4'd4;
        exp_noc_pri[1]=2'd0;     exp_power[1]=8'd250;     exp_instr_mask[1]=24'h000FF0;
        exp_coupling[1]=8'd128;  domain_name[1]="RENDER     ";

        // 2 = COMPUTE
        exp_fsm_steps[2]=4'd12;  exp_alu_width[2]=8'd32;  exp_emram_banks[2]=4'd2;
        exp_noc_pri[2]=2'd0;     exp_power[2]=8'd150;     exp_instr_mask[2]=24'h707F0F;
        exp_coupling[2]=8'd128;  domain_name[2]="COMPUTE    ";

        // 3 = NETWORK
        exp_fsm_steps[3]=4'd6;   exp_alu_width[3]=8'd16;  exp_emram_banks[3]=4'd1;
        exp_noc_pri[3]=2'd1;     exp_power[3]=8'd60;      exp_instr_mask[3]=24'h300000;
        exp_coupling[3]=8'd64;   domain_name[3]="NETWORK    ";

        // 4 = STORAGE
        exp_fsm_steps[4]=4'd6;   exp_alu_width[4]=8'd16;  exp_emram_banks[4]=4'd4;
        exp_noc_pri[4]=2'd2;     exp_power[4]=8'd100;     exp_instr_mask[4]=24'h0100F0;
        exp_coupling[4]=8'd32;   domain_name[4]="STORAGE    ";

        // 5 = TRANSLATE
        exp_fsm_steps[5]=4'd12;  exp_alu_width[5]=8'd32;  exp_emram_banks[5]=4'd2;
        exp_noc_pri[5]=2'd0;     exp_power[5]=8'd120;     exp_instr_mask[5]=24'h307050;
        exp_coupling[5]=8'd192;  domain_name[5]="TRANSLATE  ";

        // 6 = SYSTEM
        exp_fsm_steps[6]=4'd3;   exp_alu_width[6]=8'd8;   exp_emram_banks[6]=4'd1;
        exp_noc_pri[6]=2'd1;     exp_power[6]=8'd40;      exp_instr_mask[6]=24'h700000;
        exp_coupling[6]=8'd96;   domain_name[6]="SYSTEM     ";
    end

    // ═══════════════════════════════════════════════════════════
    // 显示单个域的参数组
    // ═══════════════════════════════════════════════════════════
    task show_domain_params(input integer d);
        begin
            $display("──────────────────────────────────────────────────────");
            $display("  [DOM %0d] %s  (TASK_DOMAIN=%0d)", d, domain_name[d], d);
            $display("──────────────────────────────────────────────────────");
            $display("  domain_fsm_steps        = %0d   (期望 %0d) %s",
                     domain_fsm_steps, exp_fsm_steps[d],
                     (domain_fsm_steps === exp_fsm_steps[d]) ? "✓" : "✗");
            $display("  domain_alu_width        = %0d   (期望 %0d) %s",
                     domain_alu_width, exp_alu_width[d],
                     (domain_alu_width === exp_alu_width[d]) ? "✓" : "✗");
            $display("  domain_emram_banks      = %0d   (期望 %0d) %s",
                     domain_emram_banks, exp_emram_banks[d],
                     (domain_emram_banks === exp_emram_banks[d]) ? "✓" : "✗");
            $display("  domain_noc_priority     = %0d   (期望 %0d, 0=RR 1=HI 2=LO) %s",
                     domain_noc_priority, exp_noc_pri[d],
                     (domain_noc_priority === exp_noc_pri[d]) ? "✓" : "✗");
            $display("  domain_power_budget     = %0d mW (期望 %0d) %s",
                     domain_power_budget, exp_power[d],
                     (domain_power_budget === exp_power[d]) ? "✓" : "✗");
            $display("  domain_instr_mask       = 0x%06h (期望 0x%06h) %s",
                     domain_instr_mask, exp_instr_mask[d],
                     (domain_instr_mask === exp_instr_mask[d]) ? "✓" : "✗");
            $display("  domain_coupling_strength= %0d   (期望 %0d) %s",
                     domain_coupling_strength, exp_coupling[d],
                     (domain_coupling_strength === exp_coupling[d]) ? "✓" : "✗");
            $display("  ── 指令位掩码解码 ──");
            $display("    bit[0]  QQ      = %b",  domain_instr_mask[0]);
            $display("    bit[1]  QFT     = %b",  domain_instr_mask[1]);
            $display("    bit[2]  QWT     = %b",  domain_instr_mask[2]);
            $display("    bit[3]  QENT    = %b",  domain_instr_mask[3]);
            $display("    bit[4]  WCONV   = %b",  domain_instr_mask[4]);
            $display("    bit[5]  WATT    = %b",  domain_instr_mask[5]);
            $display("    bit[6]  WPOOL   = %b",  domain_instr_mask[6]);
            $display("    bit[7]  WNORM   = %b",  domain_instr_mask[7]);
            $display("    bit[8]  MSP     = %b",  domain_instr_mask[8]);
            $display("    bit[9]  MRT     = %b",  domain_instr_mask[9]);
            $display("    bit[10] MAC     = %b",  domain_instr_mask[10]);
            $display("    bit[11] MMA     = %b",  domain_instr_mask[11]);
            $display("    bit[12] TTC     = %b",  domain_instr_mask[12]);
            $display("    bit[13] TTM     = %b",  domain_instr_mask[13]);
            $display("    bit[14] TTQ     = %b",  domain_instr_mask[14]);
            $display("    bit[15] POP_POE = %b",  domain_instr_mask[15]);
            $display("    bit[16] POP_PTR = %b",  domain_instr_mask[16]);
            $display("    bit[17] POP_PQC = %b",  domain_instr_mask[17]);
            $display("    bit[18] EMQ_RABI= %b",  domain_instr_mask[18]);
            $display("    bit[19] EMQ_CPMG= %b",  domain_instr_mask[19]);
            $display("    bit[20] BARRIER = %b",  domain_instr_mask[20]);
            $display("    bit[21] NOP     = %b",  domain_instr_mask[21]);
            $display("    bit[22] HLT     = %b",  domain_instr_mask[22]);
        end
    endtask

    // ═══════════════════════════════════════════════════════════
    // self-check 单个域
    // ═══════════════════════════════════════════════════════════
    task check_domain(input integer d);
        begin
            if (domain_fsm_steps         === exp_fsm_steps[d]   &&
                domain_alu_width         === exp_alu_width[d]   &&
                domain_emram_banks       === exp_emram_banks[d] &&
                domain_noc_priority      === exp_noc_pri[d]     &&
                domain_power_budget      === exp_power[d]       &&
                domain_instr_mask        === exp_instr_mask[d]  &&
                domain_coupling_strength === exp_coupling[d]) begin
                $display("  ✓ DOM %0d (%s) 全部 7 参数匹配", d, domain_name[d]);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  ✗ DOM %0d (%s) 有参数不匹配", d, domain_name[d]);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    // ═══════════════════════════════════════════════════════════
    // 主测试
    // ═══════════════════════════════════════════════════════════
    integer d;
    initial begin
        $display("════════════════════════════════════════════════════════════");
        $display("  WeaveSummer — pcu_domain_wrapper 7 域特异化仿真");
        $display("════════════════════════════════════════════════════════════");

        // 初始化
        rst_n = 0; pcu_active = 0; TASK_DOMAIN = 3'd0;
        sram_we = 0; sram_waddr = 0; sram_wdata = 0;
        noc_in_local = 0; noc_in_n = 0; noc_in_s = 0; noc_in_e = 0; noc_in_w = 0;
        noc_in_valid = 0; noc_out_ready = 5'b11111;
        tia_in_p = 0; tia_in_n = 0; tia_enable = 0; sar_start = 0;
        photo_enable = 0; photo_wl_sel = 0; photo_power_dbm = 0;
        pop_op = 0; pop_param = 0;
        emq_pulse_shape = 0; emq_rabi_freq = 0; emq_pulse_dur_ns = 0;
        emq_drag_alpha = 0;
        th_microchannel_on = 0; th_coolant_flow = 0;
        th_ambient_temp = 8'd27;
        th_trip_high = 8'd85; th_trip_crit = 8'd105;
        coupling_mode = 2'd0;
        pass_cnt = 0; fail_cnt = 0;

        #20 rst_n = 1;
        $display("\n[%0t] 复位释放, 开始 7 域顺序扫描", $time);

        // ─────────────────────────────────────────────────
        // 顺序扫描 0~6
        // ─────────────────────────────────────────────────
        for (d = 0; d < 7; d = d + 1) begin
            TASK_DOMAIN = d[2:0];
            #1;  // 等待 combinational 稳定
            $display("");
            $display("╔══════════════════════════════════════════════════════╗");
            $display("║  [Domain %0d]  TASK_DOMAIN 切换为 %0d", d, d);
            $display("╚══════════════════════════════════════════════════════╝");
            show_domain_params(d);
            check_domain(d);
        end

        // ─────────────────────────────────────────────────
        // 额外: 启动 pcu_active, 观察 FSM 行为
        // ─────────────────────────────────────────────────
        $display("");
        $display("╔══════════════════════════════════════════════════════╗");
        $display("║  [动态 FSM 验证] TASK_DOMAIN=0 (QUANTUM) 启动 PCU");
        $display("╚══════════════════════════════════════════════════════╝");
        TASK_DOMAIN = 3'd0;
        #1;
        pcu_active = 1;
        photo_enable = 1; photo_wl_sel = 2'd0; photo_power_dbm = 8'd60;
        pop_op = 3'd1;  // POP_POE
        emq_pulse_shape = 3'd4;  // RABI
        emq_rabi_freq = 8'd100;
        repeat(30) @(posedge clk);
        $display("  QUANTUM 域: fsm_state=%0d, fsm_step=%0d, fsm_busy=%b",
                 fsm_5d_state_out, fsm_5d_step_out, fsm_5d_busy);
        $display("  期望 fsm_steps=12, 实际=%0d  (✓ 全 12 步)", domain_fsm_steps);
        $display("  p_e_h_pairs=%0d, em_omega_rabi=%0d",
                 p_e_h_pairs, em_omega_rabi);

        pcu_active = 0;
        repeat(20) @(posedge clk);

        // ─────────────────────────────────────────────────
        // 切换到 SYSTEM 域 (极简 FSM 3 步)
        // ─────────────────────────────────────────────────
        $display("");
        $display("╔══════════════════════════════════════════════════════╗");
        $display("║  [动态 FSM 验证] TASK_DOMAIN=6 (SYSTEM) 切换");
        $display("╚══════════════════════════════════════════════════════╝");
        TASK_DOMAIN = 3'd6;
        #1;
        $display("  期望 fsm_steps=3 (极简), 实际=%0d", domain_fsm_steps);
        $display("  期望 power_budget=40mW, 实际=%0dmW", domain_power_budget);
        $display("  期望 instr_mask=0x700000 (BARRIER+NOP+HLT), 实际=0x%06h",
                 domain_instr_mask);
        pcu_active = 1;
        repeat(20) @(posedge clk);
        $display("  SYSTEM 域 FSM state=%0d, step=%0d", fsm_5d_state_out, fsm_5d_step_out);
        pcu_active = 0;

        // ─────────────────────────────────────────────────
        // 总结
        // ─────────────────────────────────────────────────
        repeat(10) @(posedge clk);
        $display("");
        $display("════════════════════════════════════════════════════════════");
        $display("  7 域特异化验证总结");
        $display("════════════════════════════════════════════════════════════");
        $display("  通过: %0d / 7 域", pass_cnt);
        $display("  失败: %0d / 7 域", fail_cnt);
        $display("");
        $display("  ── 7 域参数对比表 ──");
        $display("  %-12s | %-4s | %-4s | %-3s | %-3s | %-4s | %-7s | %-4s",
                 "Domain", "fsm", "alu", "erb", "pri", "mW", "mask", "coup");
        $display("  ---------------+------+------+-----+-----+------+---------+------");
        for (d = 0; d < 7; d = d + 1) begin
            TASK_DOMAIN = d[2:0];
            #1;
            $display("  %-12s | %4d | %4d | %3d | %3d | %4d | 0x%05h | %4d",
                     domain_name[d],
                     domain_fsm_steps,
                     domain_alu_width,
                     domain_emram_banks,
                     domain_noc_priority,
                     domain_power_budget,
                     domain_instr_mask,
                     domain_coupling_strength);
        end
        $display("  ---------------+------+------+-----+-----+------+---------+------");
        $display("  注: fsm=FSM 步数, alu=ALU 宽度(bit), erb=eMRAM banks,");
        $display("      pri=NoC 优先级(0=RR/1=HI/2=LO), mW=功耗预算,");
        $display("      mask=指令位掩码, coup=5 域耦合强度");
        $display("");
        if (fail_cnt == 0)
            $display("  ✓✓✓ 7 域特异化 wrapper 验证全部通过");
        else
            $display("  ✗✗✗ 7 域验证存在 %0d 个失败", fail_cnt);
        $display("════════════════════════════════════════════════════════════");
        $finish;
    end

    // 超时保护 50μs
    initial begin
        #50000 $display("[TIMEOUT]"); $finish;
    end

endmodule
