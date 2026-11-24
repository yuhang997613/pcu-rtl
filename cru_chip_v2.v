/*
 * cru_chip_v2.v — D轨道集成顶层模块
 *
 * 升级 vs cru_chip.v:
 *   1. pcu_scheduler → pn_scheduler (D-PNM: 近内存处理)
 *      · 7域 eMRAM Crossbar + TIA并行读出
 *      · WTA跨域借用搜索
 *      · 能量计量 (~88% vs SRAM)
 *
 *   2. barrier_ctrl → barrier_ctrl_v2 (D-PLA: 动态可塑性)
 *      · 4阶跃离散 → 256级连续 G_target 映射
 *      · 17-bit精确熵融合 (H_s×0.4+H_t×0.3+H_m×0.3)
 *      · PWM脉冲宽度控制 + 精度模式判定
 *
 *   3. emram_ctrl → emram_ctrl_v2 (D-IMC/D-PLA: 模拟存内计算)
 *      · 256级PWM STT写入 (±2/4/8/16步长)
 *      · Write-Verify-Retry 闭环 (hysteresis=2LSB)
 *      · 磨损均衡 + per-pulse能量累积
 *      · VCMA-ready接口
 *
 *   4. 闭环集成:
 *      barrier_ctrl_v2 → G_target/pulse_width/precision → emram_ctrl_v2
 *      波场熵 → MTJ电导 → STT写入验证 → 动态可塑性
 *
 * 流水线 (多周期顺序执行):
 *   ST0 DECODE   → QIS 2bit前缀解码
 *   ST1 BARRIER  → 波场熵驱动势垒/精度/G_target自适应
 *   ST2 TUNNEL   → 量子-经典双域隧穿转换
 *   ST3 COMPUTE  → CU运算 + 波场变换 + 量子门
 *   ST4 SCHEDULE → MoE路由 + PNM近内存PCU调度
 *   ST5 WRITEBACK → eMRAM写回 + NoC注入 + 可选STT权重更新
 *
 * 指令族分发:
 *   QOP(00): DECODE → BARRIER → CU → WAVE → WRITEBACK
 *   WOP(01): DECODE → BARRIER → WAVE → WRITEBACK
 *   MOP(10): DECODE → BARRIER → MoE+PNM_SCHED → WRITEBACK
 *   TOP(11): DECODE → BARRIER → TUNNEL → WRITEBACK
 */
module cru_chip_v2 (
    input         clk, rst_n,

    input  [1:0]  qis_prefix,
    input         qis_valid,
    output        qis_ready,

    input         direct_inst_valid,
    input  [1:0]  direct_inst_family,
    input  [2:0]  direct_inst_subclass,
    input  [7:0]  direct_inst_opA,
    input  [7:0]  direct_inst_opB,
    input  [7:0]  direct_inst_opC,

    input  [47:0] emram_addr,
    input  [63:0] emram_wdata,
    output [63:0] emram_rdata,
    input         emram_read,
    // ROUTE A2 (fine-grained domain evaluation): the STT write enable was HARD-WIRED to 1'b0 at the
    // controller's instantiation below, so `cell_wear_cycles` and `energy_accumulated` could never
    // advance through this chip. Measured: with it driven, the same stimulus takes wear 0 -> 79,
    // done=1, verify_pass=1 within 400 cycles; tied low, wear stays 0 through 400 cycles of
    // asserted write_en. It is a port now so the storage domain is a first-class, OBSERVABLE domain
    // rather than an addressable-but-inert one.
    input         stt_write_en,
    input         emram_write,

    input  [7:0]  spatial_entropy,
    input  [7:0]  temporal_entropy,
    input  [7:0]  modal_entropy,

    input  [15:0] psi_re_in [0:15],
    input  [15:0] psi_im_in [0:15],

    input  [4:0]  node_x,
    input  [4:0]  node_y,
    input         noc_send_en,
    input  [5:0]  noc_dest_x,
    input  [5:0]  noc_dest_y,

    input  [15:0] noc_flit_in  [0:4],
    input  [4:0]  noc_flit_valid,
    output [4:0]  noc_flit_ready,
    output [15:0] noc_flit_out [0:4],
    output [4:0]  noc_flit_out_valid,
    input  [4:0]  noc_flit_out_ready,

    output reg [63:0] chip_result,
    output reg        chip_done,
    output reg [7:0]  chip_status,
    output reg [3:0]  pipeline_st,

    // ── D轨道 v2 监控端口 ──
    output [15:0] pnm_energy_pj,
    output [7:0]  barrier_G_target,
    output [7:0]  barrier_pulse_width,
    output [1:0]  barrier_precision_mode,
    output [15:0] barrier_H_weighted,
    output [7:0]  emram_G_current,
    output        emram_verify_pass,
    output        emram_verify_fail,
    output [3:0]  emram_retry_count,
    output [15:0] emram_wear_cycles,
    output [7:0]  emram_energy_accum
);

    // ── Pipeline stage encoding ──
    localparam ST_IDLE     = 4'd0;
    localparam ST_DECODE   = 4'd1;
    localparam ST_BARRIER  = 4'd2;
    localparam ST_TUNNEL   = 4'd3;
    localparam ST_COMPUTE  = 4'd4;
    localparam ST_SCHEDULE = 4'd5;
    localparam ST_WBACK    = 4'd6;

    localparam FAM_QOP = 2'd0;
    localparam FAM_WOP = 2'd1;
    localparam FAM_MOP = 2'd2;
    localparam FAM_TOP = 2'd3;

    reg [1:0] active_family;
    reg [7:0] latched_opA, latched_opB, latched_opC;
    reg [2:0] latched_subclass;

    // ═══════════════════════════════════════════
    // 1. cricket_v2 — QISv2 Decoder
    // ═══════════════════════════════════════════
    wire        dec_valid;
    wire [1:0]  dec_family;
    wire [2:0]  dec_subclass;
    wire [7:0]  dec_opA, dec_opB, dec_opC;
    wire [7:0]  dec_debug;
    wire        dec_ready;

    cricket_v2 u_decoder (
        .clk(clk), .rst_n(rst_n),
        .prefix_in(qis_prefix),
        .prefix_valid(qis_valid),
        .prefix_ready(dec_ready),
        .direct_inst_valid(direct_inst_valid),
        .direct_inst_family(direct_inst_family),
        .direct_inst_subclass(direct_inst_subclass),
        .direct_inst_opA(direct_inst_opA),
        .direct_inst_opB(direct_inst_opB),
        .direct_inst_opC(direct_inst_opC),
        .inst_valid(dec_valid),
        .inst_family(dec_family),
        .inst_subclass(dec_subclass),
        .inst_opA(dec_opA),
        .inst_opB(dec_opB),
        .inst_opC(dec_opC),
        .debug_state(dec_debug)
    );

    assign qis_ready = dec_ready;

    // ═══════════════════════════════════════════
    // 2. barrier_ctrl_v2 — 势垒自适应 v2 (D-PLA)
    // ═══════════════════════════════════════════
    reg         barrier_update;
    wire [7:0]  barrier_h, barrier_w;
    wire [2:0]  barrier_qbits;
    wire [1:0]  barrier_power;
    wire        barrier_ready;
    wire [7:0]  barrier_dbg;

    wire [7:0]  G_target_w;
    wire [7:0]  pulse_width_w;
    wire [15:0] H_weighted_w;
    wire [1:0]  precision_mode_w;
    wire [7:0]  wear_level_w;
    wire        need_write_w;
    wire [3:0]  retry_limit_w;

    barrier_ctrl_v2 u_barrier (
        .clk(clk), .rst_n(rst_n),
        .spatial_entropy(spatial_entropy),
        .temporal_entropy(temporal_entropy),
        .modal_entropy(modal_entropy),
        .update(barrier_update),
        .barrier_height(barrier_h),
        .barrier_width(barrier_w),
        .quant_bits(barrier_qbits),
        .power_level(barrier_power),
        .ready(barrier_ready),
        .debug(barrier_dbg),
        .G_target_code(G_target_w),
        .pulse_width_ns(pulse_width_w),
        .H_weighted(H_weighted_w),
        .precision_mode(precision_mode_w),
        .wear_level(wear_level_w),
        .need_write(need_write_w),
        .write_retry_limit(retry_limit_w)
    );

    assign barrier_G_target       = G_target_w;
    assign barrier_pulse_width    = pulse_width_w;
    assign barrier_precision_mode = precision_mode_w;
    assign barrier_H_weighted     = H_weighted_w;

    // ═══════════════════════════════════════════
    // 3. cru_tunnel — 隧穿层
    // ═══════════════════════════════════════════
    reg         tunnel_op_valid;
    reg  [1:0]  tunnel_op_code;
    reg  [15:0] tunnel_qr_in, tunnel_qi_in;
    wire [15:0] tunnel_qr_out, tunnel_qi_out;
    wire        tunnel_done;
    wire [7:0]  tunnel_current;
    wire [2:0]  tunnel_precision;
    wire [7:0]  tunnel_dbg;

    cru_tunnel u_tunnel (
        .clk(clk), .rst_n(rst_n),
        .op_valid(tunnel_op_valid),
        .op_code(tunnel_op_code),
        .q_in_re(tunnel_qr_in),
        .q_in_im(tunnel_qi_in),
        .q_out_re(tunnel_qr_out),
        .q_out_im(tunnel_qi_out),
        .done(tunnel_done),
        .barrier_h(barrier_h),
        .barrier_w(barrier_w),
        .tunnel_current(tunnel_current),
        .precision(tunnel_precision),
        .debug(tunnel_dbg)
    );

    // ═══════════════════════════════════════════
    // 4. dewdrop — CU 复数量子化运算单元
    // ═══════════════════════════════════════════
    reg         cu_vld;
    reg  [15:0] cu_a_in, cu_phi_in;
    reg  [2:0]  cu_op;
    wire        cu_rdy;
    wire [15:0] cu_a_out, cu_phi_out;
    wire        cu_done;

    dewdrop u_cu (
        .clk(clk), .rst_n(rst_n),
        .a_re(cu_a_in),      // 一元映射: (a_in, phi_in) 视为复数 (re, im)
        .a_im(cu_phi_in),
        .b_re(16'd0),         // 芯片无第二操作数: b=0 (ADD/MUL 退化为直通/清零, 见注释)
        .b_im(16'd0),
        .op(cu_op),
        .vld(cu_vld),
        .rdy(cu_rdy),
        .out_re(cu_a_out),
        .out_im(cu_phi_out),
        .done(cu_done)
    );

    // ═══════════════════════════════════════════
    // 5. stream — 波场运算 WCONV/WATT/WPOOL
    // ═══════════════════════════════════════════
    reg         wave_op_valid;
    reg  [2:0]  wave_op_type;
    wire        wave_op_done;
    wire [15:0] wave_out_re [0:15];
    wire [15:0] wave_out_im [0:15];

    stream u_wave (
        .clk(clk), .rst_n(rst_n),
        .op_type(wave_op_type),
        .op_valid(wave_op_valid),
        .op_done(wave_op_done),
        .psi_re(psi_re_in),
        .psi_im(psi_im_in),
        .out_re(wave_out_re),
        .out_im(wave_out_im),
        .kernel_size(dec_opA[3:0]),
        .head_dim(dec_opB[3:0]),
        .pool_size(dec_opC[3:0])
    );

    // ═══════════════════════════════════════════
    // 6. qtm_gates — 量子门矩阵
    // ═══════════════════════════════════════════
    wire [3:0]  gate_sel;
    wire [7:0]  gate_m00_re, gate_m00_im;
    wire [7:0]  gate_m01_re, gate_m01_im;

    assign gate_sel = dec_subclass;

    qtm_gates u_gates (
        .gate_sel(gate_sel),
        .matrix_00_re(gate_m00_re),
        .matrix_00_im(gate_m00_im),
        .matrix_01_re(gate_m01_re),
        .matrix_01_im(gate_m01_im)
    );

    // ═══════════════════════════════════════════
    // 7. moe_router — Wave-MoE 路由
    // ═══════════════════════════════════════════
    reg         moe_op_valid;
    reg  [1:0]  moe_op_code;
    reg  [63:0] moe_psi;
    reg  [7:0]  moe_entropy;
    wire [2:0]  moe_expert_id;
    wire [7:0]  moe_expert_weight;
    wire [7:0]  moe_partition;
    wire [2:0]  moe_qbits;
    wire [1:0]  moe_cluster;
    wire        moe_done;
    wire [7:0]  moe_dbg;

    moe_router u_moe (
        .clk(clk), .rst_n(rst_n),
        .psi_in(moe_psi),
        .entropy(moe_entropy),
        .op_code(moe_op_code),
        .op_valid(moe_op_valid),
        .expert_id(moe_expert_id),
        .expert_weight(moe_expert_weight),
        .partition_count(moe_partition),
        .quant_bits(moe_qbits),
        .cluster_action(moe_cluster),
        .done(moe_done),
        .debug(moe_dbg)
    );

    // ═══════════════════════════════════════════
    // 8. pn_scheduler — PNM 近内存调度器 (D-PNM)
    // ═══════════════════════════════════════════
    reg         sched_alloc_valid;
    reg  [2:0]  sched_domain;
    reg  [7:0]  sched_demand;
    reg  [1:0]  sched_priority;
    wire [7:0]  sched_start;
    wire [7:0]  sched_count;
    wire [2:0]  sched_util;
    wire [2:0]  sched_power;
    wire        sched_done;
    wire [7:0]  sched_dbg;
    wire [15:0] pnm_energy_w;

    pn_scheduler u_sched (
        .clk(clk), .rst_n(rst_n),
        .domain_req(sched_domain),
        .pcu_demand(sched_demand),
        .task_priority(sched_priority),
        .alloc_valid(sched_alloc_valid),
        .pcu_start(sched_start),
        .pcu_count(sched_count),
        .domain_util(sched_util),
        .power_state(sched_power),
        .alloc_done(sched_done),
        .debug(sched_dbg),
        .energy_pj(pnm_energy_w)
    );

    assign pnm_energy_pj = pnm_energy_w;

    // ═══════════════════════════════════════════
    // 9. emram_ctrl_v2 — eMRAM v2 (D-IMC/D-PLA)
    // ═══════════════════════════════════════════
    wire [63:0] emram_data_out;
    wire [7:0]  emram_region;
    wire [2:0]  emram_storage;
    wire        emram_done;
    wire [7:0]  emram_energy;
    wire [7:0]  emram_dbg;

    wire [7:0]  G_current_w;
    wire [3:0]  retry_count_w;
    wire        verify_pass_w;
    wire        verify_fail_w;
    wire [15:0] wear_cycles_w;
    wire [7:0]  energy_accum_w;
    wire        vcma_en_w;
    wire [7:0]  vcma_voltage_w;

    reg  [47:0] wback_addr;
    reg         wback_write;
    reg  [63:0] wback_data;

    wire [47:0] emram_addr_int = wback_write ? wback_addr  : emram_addr;
    wire [63:0] emram_wdata_int= wback_write ? wback_data  : emram_wdata;
    wire        emram_read_int = wback_write ? 1'b0        : emram_read;
    wire        emram_write_int= wback_write ? 1'b1        : emram_write;

    emram_ctrl_v2 u_emram (
        .clk(clk), .rst_n(rst_n),
        .addr(emram_addr_int),
        .data_in(emram_wdata_int),
        .read_en(emram_read_int),
        .write_en(emram_write_int),
        .stt_write_en(stt_write_en),   // ROUTE A2: was 1'b0 -- see the port declaration
        .region_sel(3'd0),
        .stt_spin(8'd128),
        .data_out(emram_data_out),
        .region_out(emram_region),
        .storage_class(emram_storage),
        .done(emram_done),
        .energy_pj(emram_energy),
        .debug(emram_dbg),
        .G_target_code(G_target_w),
        .pwm_width_ns(pulse_width_w),
        .precision_mode(precision_mode_w),
        .max_retries(retry_limit_w),
        .G_current_out(G_current_w),
        .retry_count(retry_count_w),
        .verify_pass(verify_pass_w),
        .verify_fail(verify_fail_w),
        .cell_wear_cycles(wear_cycles_w),
        .energy_accumulated(energy_accum_w),
        .vcma_write_en(vcma_en_w),
        .vcma_voltage(vcma_voltage_w)
    );

    assign emram_rdata           = emram_data_out;
    assign emram_G_current       = G_current_w;
    assign emram_verify_pass     = verify_pass_w;
    assign emram_verify_fail     = verify_fail_w;
    assign emram_retry_count     = retry_count_w;
    assign emram_wear_cycles     = wear_cycles_w;
    assign emram_energy_accum    = energy_accum_w;

    // ═══════════════════════════════════════════
    // 10. cru_noc — 5端口 2D Mesh NoC
    // ═══════════════════════════════════════════
    reg  [15:0] noc_local_flit;
    reg         noc_local_valid;
    wire        noc_local_ready;
    wire [2:0]  noc_arb_winner;
    wire        noc_conflict;
    wire [2:0]  noc_last_port;
    wire [4:0]  noc_last_valid;
    wire [7:0]  noc_debug;

    wire [15:0] noc_flit_in_int [0:4];
    wire [4:0]  noc_flit_valid_int;
    wire [4:0]  noc_flit_ready_int;

    assign noc_flit_in_int[4] = noc_flit_in[4];
    assign noc_flit_in_int[3] = noc_flit_in[3];
    assign noc_flit_in_int[2] = noc_flit_in[2];
    assign noc_flit_in_int[1] = noc_flit_in[1];
    assign noc_flit_in_int[0] = noc_local_valid ? noc_local_flit : noc_flit_in[0];
    assign noc_flit_valid_int = noc_local_valid ? {noc_flit_valid[4:1], 1'b1} : noc_flit_valid;
    assign noc_flit_ready = noc_flit_ready_int;

    cru_noc u_noc (
        .clk(clk), .rst_n(rst_n),
        .node_x(node_x), .node_y(node_y),
        .flit_in(noc_flit_in_int),
        .flit_valid(noc_flit_valid_int),
        .flit_ready(noc_flit_ready_int),
        .flit_out(noc_flit_out),
        .flit_out_valid(noc_flit_out_valid),
        .flit_out_ready(noc_flit_out_ready),
        .arbitration_winner(noc_arb_winner),
        .conflict_detected(noc_conflict),
        .last_route_port(noc_last_port),
        .last_route_valid(noc_last_valid),
        .debug(noc_debug)
    );

    wire noc_local_ready_actual = noc_flit_ready_int[0];

    reg         noc_inject_pending;
    reg  [15:0] noc_inject_flit;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            noc_local_valid    <= 1'b0;
            noc_local_flit     <= 16'd0;
            noc_inject_pending <= 1'b0;
            noc_inject_flit    <= 16'd0;
        end else begin
            if (noc_inject_pending && noc_local_ready_actual) begin
                noc_local_flit     <= noc_inject_flit;
                noc_local_valid    <= 1'b1;
                noc_inject_pending <= 1'b0;
            end else begin
                noc_local_valid <= 1'b0;
            end
        end
    end

    // ═══════════════════════════════════════════
    // Entropy fusion: spatial + temporal + modal → H_total
    // ═══════════════════════════════════════════
    wire [9:0] H_total = ({spatial_entropy, 2'd0} * 10'd102 >> 8) +
                         (temporal_entropy * 10'd77 >> 8) +
                         (modal_entropy * 10'd77 >> 8);

    wire [7:0] entropy_byte = H_total[9:2];

    // ═══════════════════════════════════════════
    // Main pipeline FSM
    // ═══════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pipeline_st     <= ST_IDLE;
            active_family   <= 2'd0;
            chip_done       <= 1'b0;
            chip_result     <= 64'd0;
            chip_status     <= 8'd0;

            barrier_update  <= 1'b0;
            tunnel_op_valid <= 1'b0;
            tunnel_op_code  <= 2'd0;
            tunnel_qr_in    <= 16'd0;
            tunnel_qi_in    <= 16'd0;

            cu_vld          <= 1'b0;
            cu_a_in         <= 16'd0;
            cu_phi_in       <= 16'd0;
            cu_op           <= 3'd0;

            wave_op_valid   <= 1'b0;
            wave_op_type    <= 3'd0;

            moe_op_valid    <= 1'b0;
            moe_op_code     <= 2'd0;
            moe_psi         <= 64'd0;
            moe_entropy     <= 8'd0;

            sched_alloc_valid <= 1'b0;
            sched_domain    <= 3'd0;
            sched_demand    <= 8'd0;
            sched_priority  <= 2'd1;

            wback_addr      <= 48'h000000000000;
            wback_write     <= 1'b0;
            wback_data      <= 64'd0;
        end else begin
            chip_done <= 1'b0;

            case (pipeline_st)

                ST_IDLE: begin
                    barrier_update   <= 1'b0;
                    tunnel_op_valid  <= 1'b0;
                    cu_vld           <= 1'b0;
                    wave_op_valid    <= 1'b0;
                    moe_op_valid     <= 1'b0;
                    sched_alloc_valid <= 1'b0;
                    chip_status      <= 8'd0;
                    wback_addr       <= 48'h000000000000;

                    if (dec_valid) begin
                        active_family    <= dec_family;
                        latched_subclass <= dec_subclass;
                        latched_opA      <= dec_opA;
                        latched_opB      <= dec_opB;
                        latched_opC      <= dec_opC;
                        pipeline_st      <= ST_BARRIER;
                        chip_status      <= {4'd1, dec_family, 2'd0};
                    end
                end

                ST_BARRIER: begin
                    barrier_update <= 1'b1;
                    chip_status    <= {4'd2, barrier_qbits, 1'b0};

                    if (barrier_ready) begin
                        barrier_update <= 1'b0;

                        case (active_family)
                            FAM_QOP: begin
                                cu_vld    <= 1'b1;
                                cu_a_in   <= psi_re_in[0];
                                cu_phi_in <= psi_im_in[0];
                                cu_op     <= latched_subclass;
                                pipeline_st <= ST_COMPUTE;
                            end
                            FAM_WOP: begin
                                wave_op_valid <= 1'b1;
                                wave_op_type  <= latched_subclass;
                                pipeline_st   <= ST_COMPUTE;
                            end
                            FAM_MOP: begin
                                moe_op_valid <= 1'b1;
                                moe_op_code  <= latched_subclass[2:1];
                                moe_entropy  <= entropy_byte;
                                moe_psi      <= {56'd0, entropy_byte};
                                pipeline_st  <= ST_SCHEDULE;
                            end
                            FAM_TOP: begin
                                tunnel_op_valid <= 1'b1;
                                tunnel_op_code  <= latched_subclass[1:0];
                                tunnel_qr_in    <= {8'd0, latched_opA};
                                tunnel_qi_in    <= {8'd0, latched_opB};
                                pipeline_st     <= ST_TUNNEL;
                            end
                            default: pipeline_st <= ST_IDLE;
                        endcase
                    end
                end

                ST_TUNNEL: begin
                    if (tunnel_done) begin
                        chip_result <= {16'd0, tunnel_qr_out, tunnel_qi_out,
                                        tunnel_current, tunnel_precision, 5'd0};
                        chip_done   <= 1'b1;
                        pipeline_st <= ST_WBACK;
                        chip_status <= {4'd3, tunnel_precision, 1'b0};
                    end
                end

                ST_COMPUTE: begin
                    case (active_family)
                        FAM_QOP: begin
                            if (cu_done) begin
                                chip_result <= {32'd0, cu_a_out, cu_phi_out};
                                chip_done   <= 1'b1;
                                pipeline_st <= ST_WBACK;
                                chip_status <= {4'd4, latched_subclass, cu_a_out[15]};
                            end
                        end
                        FAM_WOP: begin
                            if (wave_op_done) begin
                                chip_result <= {wave_out_re[0], wave_out_im[0],
                                                wave_out_re[1], wave_out_im[1]};
                                chip_done   <= 1'b1;
                                pipeline_st <= ST_WBACK;
                                chip_status <= {4'd5, wave_op_type, wave_op_done};
                            end
                        end
                        default: begin
                            chip_done   <= 1'b1;
                            pipeline_st <= ST_WBACK;
                        end
                    endcase
                end

                ST_SCHEDULE: begin
                    if (moe_done && !sched_alloc_valid) begin
                        sched_alloc_valid <= 1'b1;
                        sched_domain      <= moe_expert_id;
                        sched_demand      <= moe_partition;
                        sched_priority    <= (moe_qbits > 3'd4) ? 2'd0 : 2'd1;
                    end

                    if (sched_done) begin
                        chip_result <= {moe_expert_id, moe_expert_weight,
                                        moe_partition, sched_start, sched_count,
                                        moe_qbits, moe_cluster, sched_util, sched_power};
                        chip_done   <= 1'b1;
                        pipeline_st <= ST_WBACK;
                        chip_status <= {4'd6, sched_util, 1'b0};
                        sched_alloc_valid <= 1'b0;
                    end
                end

                ST_WBACK: begin
                    if (!wback_write) begin
                        wback_addr  <= wback_addr + 48'd8;
                        wback_data  <= chip_result;
                        wback_write <= 1'b1;
                        chip_status <= 8'hFE;
                    end else if (emram_done) begin
                        wback_write <= 1'b0;
                        chip_done   <= 1'b0;
                        if (noc_send_en && !noc_inject_pending) begin
                            noc_inject_flit    <= {2'b11, noc_dest_x, noc_dest_y, 2'b00};
                            noc_inject_pending <= 1'b1;
                        end
                        pipeline_st <= ST_IDLE;
                        chip_status <= 8'hFF;
                    end
                end

                default: pipeline_st <= ST_IDLE;
            endcase
        end
    end

endmodule