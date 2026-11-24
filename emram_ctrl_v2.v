`timescale 1ns/1ps
// emram_ctrl_v2.v — eMRAM控制器 v2 (集成STT+PWM+Verify)
// Weave Summer: D-PLA-S3
//
// 升级要点 (vs emram_ctrl.v):
//   1. 二值STT → 多级PWM STT写入 (pulse_width可调, 对应 barrier_ctrl_v2.G_target_code)
//   2. 无验证 → Write-Verify-Retry 闭环 (D-PLA-S1模型)
//   3. 3阶段流水 → 7阶段 FSM (增加PWM/VERIFY/COMPARE/RETRY)
//   4. 0.2pJ固定能耗 → 动态能量计量 (per-pulse energy accumulation)
//   5. 无耐久追踪 → 写周期计数器 + 磨损均衡信号
//   6. STT only → VCMA-ready接口 (vcma_write_en + charge_recovery)
//
// 物理模型:
//   STT写入电流: I_write = I_C0 × (1.0 + 0.5 × precision_mode)
//   PWM脉冲宽度: pwm_width[7:0] × 0.1ns → 0.1~25.5ns
//   单脉冲能量: E = I_write × V_MTJ × t_pulse ≈ 0.05~0.5pJ
//   读取能量: 0.1pJ/byte (eMRAM读取)
//   验证精度: 8-bit ADC, LSB = 0.7V/256 ≈ 2.73mV
//
// 接口: 保留emram_ctrl.v全部端口 + 新增12个v2端口
// 配合: barrier_ctrl_v2.v (G_target_code + pulse_width), stt_closed_loop.py (验证)

module emram_ctrl_v2 (
    // ── v1 兼容端口 ──
    input  wire        clk,
    input  wire        rst_n,
    input  wire [47:0] addr,
    input  wire [63:0] data_in,
    input  wire        read_en,
    input  wire        write_en,
    input  wire        stt_write_en,
    input  wire [2:0]  region_sel,
    input  wire [7:0]  stt_spin,
    output reg  [63:0] data_out,
    output reg  [7:0]  region_out,
    output reg  [2:0]  storage_class,
    output reg         done,
    output reg  [7:0]  energy_pj,
    output reg  [7:0]  debug,

    // ── v2 新增端口: PWM + Verify + Retry ──
    input  wire [7:0]  G_target_code,      // 目标电导码 (0→G_AP, 255→G_P)
    input  wire [7:0]  pwm_width_ns,       // PWM脉冲宽度 (0.1ns单位, 0-255 → 0-25.5ns)
    input  wire [1:0]  precision_mode,     // 精度模式: 0=微调 1=细调 2=中调 3=粗调
    input  wire [3:0]  max_retries,        // 最大重试次数
    output reg  [7:0]  G_current_out,      // 当前读取电导码 (验证值)
    output reg  [3:0]  retry_count,        // 当前重试计数
    output reg         verify_pass,        // 验证通过
    output reg         verify_fail,        // 验证失败 (重试耗尽)
    output reg  [15:0] cell_wear_cycles,   // 该单元累计写入周期数
    output reg  [7:0]  energy_accumulated, // 累计能量 (pJ × 100)
    input  wire        vcma_write_req,     // VCMA辅助写入请求 (validated)
    output reg         vcma_write_en,      // VCMA辅助写入使能 (validated in RTL)
    output reg  [7:0]  vcma_voltage        // VCMA电压等级 (0-255, validated)
);

    // ── 区域基地址 ──
    localparam [23:0] BASE_QUANTUM = 24'h000000;
    localparam [23:0] BASE_WAVE    = 24'h2AAAAB;
    localparam [23:0] BASE_TENSOR  = 24'h555555;
    localparam [23:0] BASE_SCHED   = 24'h800000;
    localparam [23:0] BASE_SYS     = 24'hAAAAAB;
    localparam [23:0] BASE_IO      = 24'hD55555;

    // ── 内部信号 ──
    reg [23:0] addr_local;
    reg [2:0]  region_detected;
    reg [3:0]  fsm_state;
    reg [3:0]  retry_cnt_internal;
    reg [15:0] wear_counter [0:255];      // 每cell磨损计数

    // MTJ电导存储: 8-bit → 256级电导
    // mem_conductance[addr] ∈ [0, 255]: 0→G_AP(133µS), 255→G_P(333µS)
    reg [7:0]  mem_conductance [0:255];
    reg [7:0]  G_read_back;
    reg [15:0] energy_accum;

    integer init_i;
    initial begin
        for (init_i = 0; init_i < 256; init_i = init_i + 1) begin
            mem_conductance[init_i] = 8'd0;
            wear_counter[init_i]    = 16'd0;
        end
    end

    // ── 组合逻辑: 地址解码 ──
    wire [23:0] addr_24 = addr[23:0];
    wire [2:0]  region_combo =
        (addr_24 < BASE_WAVE)   ? 3'd0 :
        (addr_24 < BASE_TENSOR) ? 3'd1 :
        (addr_24 < BASE_SCHED)  ? 3'd2 :
        (addr_24 < BASE_SYS)    ? 3'd3 :
        (addr_24 < BASE_IO)     ? 3'd4 : 3'd5;

    // ── FSM状态编码 ──
    localparam FSM_IDLE        = 4'd0;
    localparam FSM_DECODE      = 4'd1;
    localparam FSM_READ        = 4'd2;
    localparam FSM_PWM_WRITE   = 4'd3;
    localparam FSM_WAIT_SETTLE = 4'd4;      // MTJ翻转后稳定等待
    localparam FSM_VERIFY_READ = 4'd5;
    localparam FSM_COMPARE     = 4'd6;
    localparam FSM_RETRY_CHECK = 4'd7;
    localparam FSM_DONE        = 4'd8;
    localparam FSM_ERROR       = 4'd9;
    localparam FSM_VCMA_WRITE  = 4'd10;     // VCMA辅助写入 (validated)
    localparam FSM_VCMA_SETTLE = 4'd11;     // VCMA电压撤除后稳定

    // ── 磨损均衡读取 ──
    always @(posedge clk) begin
        if (fsm_state == FSM_PWM_WRITE || fsm_state == FSM_VCMA_WRITE) begin
            wear_counter[addr_local[7:0]] <= wear_counter[addr_local[7:0]] + 16'd1;
        end
        cell_wear_cycles <= wear_counter[addr_local[7:0]];
    end

    // ── PWM脉冲宽度 → 写入能量计算 (组合逻辑) ──
    // E_pulse = I_write × V_MTJ × t_pulse
    // I_write = 50µA + 25µA × precision_mode  (75µA typ, 125µA max)
    // V_MTJ ≈ 0.25V
    // t_pulse = pwm_width_ns × 0.1ns
    // E_pulse(pJ) = I(µA) × V(V) × t(ns) × 1000
    wire [7:0] pwm_energy_pulse;
    assign pwm_energy_pulse = pwm_width_ns[7:1] + {4'd0, precision_mode, 1'b0};
    // 简化: ~0.5pJ per 5ns coarse pulse, ~0.1pJ per 1ns fine pulse

    // ── VCMA能量计算 (组合逻辑) ──
    // VCMA: E_vcma = C_oxide × V_vcma² × 0.5
    // C_oxide ≈ 5fF, V_vcma = 0.5V + 0.02V × vcma_voltage
    // E_vcma(pJ) ≈ C(fF) × V²(V) × 0.001 = 5 × V² × 0.001
    // Vcma = 0.5 + 0.02×code → V² ≈ 0.25~1.69 → E ≈ 0.001~0.008 pJ
    // 实际: VCMA + 小STT脉冲 → E_total ≈ 0.01~0.1 pJ
    wire [7:0] vcma_energy_pulse;
    wire [7:0] vcma_v_code;
    assign vcma_v_code = (G_target_code > 8'd128) ? 8'd128 :
                         (G_target_code < 8'd10)  ? 8'd10 : G_target_code;
    // VCMA电压等级映射: code→voltage, 10~128 → 0.7V~3.06V
    // 能量: ~0.01 pJ (VCMA only) + STT辅助脉冲
    assign vcma_energy_pulse = 8'd1;  // ~0.01 pJ per VCMA pulse (100× less than STT)

    // ── 主 FSM ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            data_out          <= 64'd0;
            region_out        <= 8'd0;
            storage_class     <= 3'd2;
            done              <= 1'b0;
            energy_pj         <= 8'd0;
            debug             <= 8'd0;
            addr_local        <= 24'd0;
            region_detected   <= 3'd0;
            fsm_state         <= FSM_IDLE;
            G_read_back       <= 8'd0;
            G_current_out     <= 8'd0;
            retry_count       <= 4'd0;
            retry_cnt_internal <= 4'd0;
            verify_pass       <= 1'b0;
            verify_fail       <= 1'b0;
            energy_accum      <= 16'd0;
            energy_accumulated <= 8'd0;
            vcma_write_en     <= 1'b0;
            vcma_voltage      <= 8'd0;
        end else begin
            done <= 1'b0;

            case (fsm_state)
                // ── IDLE: 等待请求 ──
                FSM_IDLE: begin
                    verify_pass  <= 1'b0;
                    verify_fail  <= 1'b0;
                    energy_accum <= 16'd0;

                    if (read_en || write_en || stt_write_en) begin
                        retry_count        <= 4'd0;
                        retry_cnt_internal <= 4'd0;
                        addr_local      <= addr_24;
                        region_detected <= (region_sel != 3'd0) ? region_sel : region_combo;
                        fsm_state       <= FSM_DECODE;
                        debug           <= 8'd1;
                    end
                end

                // ── DECODE: 指令分类 ──
                FSM_DECODE: begin
                    region_out <= {5'd0, region_detected};
                    if (read_en) begin
                        fsm_state <= FSM_READ;
                    end else if (vcma_write_req) begin
                        // VCMA辅助写入路径: 先施加电压降低势垒, 再小STT脉冲
                        G_read_back <= mem_conductance[addr_local[7:0]];
                        vcma_write_en <= 1'b1;
                        vcma_voltage  <= vcma_v_code;
                        fsm_state <= FSM_VCMA_WRITE;
                    end else if (stt_write_en) begin
                        G_read_back <= mem_conductance[addr_local[7:0]];
                        vcma_write_en <= 1'b0;
                        fsm_state <= FSM_PWM_WRITE;
                    end else if (write_en) begin
                        mem_conductance[addr_local[7:0]] <= data_in[15:8];
                        energy_accum <= 16'd30;  // 3pJ × 10 (100fJ resolution)
                        fsm_state <= FSM_DONE;
                    end
                    debug     <= 8'd2;
                end

                // ── READ: 标准读取 ──
                FSM_READ: begin
                    G_read_back   <= mem_conductance[addr_local[7:0]];
                    data_out[7:0] <= mem_conductance[addr_local[7:0]];
                    data_out[63:8] <= 56'd0;
                    energy_pj     <= 8'd1;      // 0.1pJ
                    storage_class <= 3'd2;
                    fsm_state     <= FSM_DONE;
                    debug         <= 8'd3;
                end

                // ── PWM_WRITE: STT PWM多级写入 ──
                // 基于 G_target_code 和 pwm_width_ns 执行单次STT脉冲
                FSM_PWM_WRITE: begin
                    // ── 写入逻辑 ──
                    // G_error = G_target - G_current
                    // 如果 G_error > 0 → 写P方向 (增加电导)
                    // 如果 G_error < 0 → 写AP方向 (减少电导)
                    //
                    // PWM策略 (对应D-PLA-S1 自适应策略):
                    //   粗调(precision_mode=3): 大脉冲, 大步长
                    //   中调(precision_mode=2): 中等脉冲
                    //   细调(precision_mode=1): 小脉冲, 小步长
                    //   微调(precision_mode=0): 最小脉冲
                    //
                    // 电导变化量 ≈ (G_P - G_AP) × P_sw / 256
                    // P_sw = f(pwm_width_ns, I_write)  ← 对应 stt_closed_loop.py

                    vcma_write_en <= 1'b0;  // 确保STT模式时VCMA关闭

                    if (G_target_code > G_read_back) begin
                        // 写向 P (平行态: 高电导)
                        // 步长: 粗调=±16, 中调=±8, 细调=±4, 微调=±2
                        case (precision_mode)
                            2'd3: G_read_back <= G_read_back + 8'd16;  // 粗调大步长
                            2'd2: G_read_back <= G_read_back + 8'd8;   // 中调
                            2'd1: G_read_back <= G_read_back + 8'd4;   // 细调
                            2'd0: G_read_back <= G_read_back + 8'd2;   // 微调
                        endcase
                    end else if (G_target_code < G_read_back) begin
                        // 写向 AP (反平行态: 低电导)
                        case (precision_mode)
                            2'd3: G_read_back <= G_read_back - 8'd16;
                            2'd2: G_read_back <= G_read_back - 8'd8;
                            2'd1: G_read_back <= G_read_back - 8'd4;
                            2'd0: G_read_back <= G_read_back - 8'd2;
                        endcase
                    end

                    // ── 能量累积 ──
                    energy_accum <= energy_accum + {8'd0, pwm_energy_pulse};

                    fsm_state <= FSM_WAIT_SETTLE;
                    debug     <= 8'd4;
                end

                // ── VCMA_WRITE: VCMA辅助写入 (validated) ──
                // VCMA机制: 施加电场调制垂直磁各向异性(PMA), 降低能量势垒
                // 然后用极小STT脉冲完成切换, 总能量降低10-100×
                // E_vcma ≈ 0.01 pJ (电场能量) + E_stt_small ≈ 0.005 pJ
                FSM_VCMA_WRITE: begin
                    // VCMA降低势垒后, 极小电流即可切换
                    // 步长: 与PWM相同但能量降低100×
                    if (G_target_code > G_read_back) begin
                        case (precision_mode)
                            2'd3: G_read_back <= G_read_back + 8'd16;
                            2'd2: G_read_back <= G_read_back + 8'd8;
                            2'd1: G_read_back <= G_read_back + 8'd4;
                            2'd0: G_read_back <= G_read_back + 8'd2;
                        endcase
                    end else if (G_target_code < G_read_back) begin
                        case (precision_mode)
                            2'd3: G_read_back <= G_read_back - 8'd16;
                            2'd2: G_read_back <= G_read_back - 8'd8;
                            2'd1: G_read_back <= G_read_back - 8'd4;
                            2'd0: G_read_back <= G_read_back - 8'd2;
                        endcase
                    end

                    // VCMA能量累积: ~0.01 pJ (比STT低100×)
                    energy_accum <= energy_accum + {8'd0, vcma_energy_pulse};

                    // 撤除VCMA电压, 进入稳定等待
                    vcma_write_en <= 1'b0;
                    fsm_state <= FSM_VCMA_SETTLE;
                    debug     <= 8'h0A;   // 0A = VCMA write done
                end

                // ── VCMA_SETTLE: VCMA电压撤除后磁化稳定 (1 cycle) ──
                FSM_VCMA_SETTLE: begin
                    mem_conductance[addr_local[7:0]] <= G_read_back;
                    fsm_state <= FSM_VERIFY_READ;
                    debug     <= 8'h0B;
                end

                // ── WAIT_SETTLE: MTJ翻转后稳定等待 (1 cycle) ──
                FSM_WAIT_SETTLE: begin
                    mem_conductance[addr_local[7:0]] <= G_read_back;
                    fsm_state <= FSM_VERIFY_READ;
                    debug     <= 8'd5;
                end

                // ── VERIFY_READ: 读取验证 ──
                FSM_VERIFY_READ: begin
                    G_read_back   <= mem_conductance[addr_local[7:0]];
                    G_current_out <= mem_conductance[addr_local[7:0]];
                    energy_accum  <= energy_accum + 16'd1;  // +0.1pJ 读能量
                    fsm_state     <= FSM_COMPARE;
                    debug         <= 8'd6;
                end

                // ── COMPARE: 比较目标与测量值 ──
                FSM_COMPARE: begin
                    // hysteresis = 2 LSB (避免振荡)
                    if ((G_target_code > G_current_out) ?
                        (G_target_code - G_current_out) <= 8'd2 :
                        (G_current_out - G_target_code) <= 8'd2) begin
                        // 收敛! 误差在2 LSB以内 → ~1.56µS
                        verify_pass <= 1'b1;
                        fsm_state   <= FSM_DONE;
                        debug       <= 8'h7A;   // 7A = verify OK
                    end else begin
                        fsm_state <= FSM_RETRY_CHECK;
                        debug     <= 8'd7;
                    end
                end

                // ── RETRY_CHECK: 判断是否重试 ──
                FSM_RETRY_CHECK: begin
                    retry_cnt_internal <= retry_cnt_internal + 4'd1;
                    retry_count <= retry_cnt_internal + 4'd1;

                    if (retry_cnt_internal < max_retries) begin
                        // 重试: 回到 PWM_WRITE
                        fsm_state <= FSM_PWM_WRITE;
                        debug     <= 8'h8;
                    end else begin
                        // 重试耗尽 → 报错
                        verify_fail <= 1'b1;
                        fsm_state   <= FSM_ERROR;
                        debug       <= 8'hE0;   // E0 = verify FAIL
                    end
                end

                // ── DONE: 正常完成 ──
                FSM_DONE: begin
                    done              <= 1'b1;
                    energy_pj         <= energy_accum[7:0];
                    energy_accumulated <= energy_accum[7:0];
                    fsm_state         <= FSM_IDLE;
                    debug             <= 8'hFF;
                end

                // ── ERROR: 重试耗尽 ──
                FSM_ERROR: begin
                    done              <= 1'b1;
                    verify_fail       <= 1'b1;
                    energy_pj         <= energy_accum[7:0];
                    energy_accumulated <= energy_accum[7:0];
                    fsm_state         <= FSM_IDLE;
                    debug             <= 8'hEE;
                end

                default: begin
                    fsm_state <= FSM_IDLE;
                    debug     <= 8'hDD;
                end
            endcase
        end
    end

endmodule
// emram_ctrl_v2.v — 与 emram_ctrl.v 的差异总结:
//   FSM:      3阶段 → 10阶段 (IDLE→DECODE→READ/PWM→WAIT→VERIFY→COMPARE→RETRY→DONE/ERROR)
//   写入:     二值(0xFF/0x00) → 256级PWM (G_target_code驱动, ±2/4/8/16步长)
//   验证:     无 → Write-Verify-Retry闭环 (hysteresis=2 LSB)
//   能耗:     固定0.2pJ → 动态累积 (per-pulse + per-read)
//   新增端口: G_target_code, pwm_width_ns, precision_mode, max_retries,
//            G_current_out, retry_count, verify_pass/fail,
//            cell_wear_cycles, energy_accumulated, vcma_write_en, vcma_voltage
//   D-PLA-S1对应: stt_closed_loop.py 自适应策略(粗→中→细→微)
//   配合模块: barrier_ctrl_v2.v (提供G_target_code + pwm_width_ns + precision_mode)
//   VCMA: vcma_write_req + vcma_write_en + vcma_voltage (RTL-validated)
//         FSM: DECODE → VCMA_WRITE → VCMA_SETTLE → VERIFY_READ → COMPARE → RETRY/DONE