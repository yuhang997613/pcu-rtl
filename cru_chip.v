/*
 * cru_chip.v — Weave Summer 全芯片集成顶层模块
 *
 * 整合模块:
 *   cricket_v2    — QISv2 指令解码器
 *   barrier_ctrl  — 势垒自适应精度控制器
 *   cru_tunnel    — 隧穿层 TTC/TMR/TQC
 *   dewdrop       — 复数量子化运算单元 (CU)
 *   stream        — 波场运算 WCONV/WATT/WPOOL
 *   qtm_gates     — 量子门矩阵
 *   moe_router    — Wave-MoE 路由引擎
 *   pcu_scheduler — 全域 PCU 算力池化调度器
 *   emram_ctrl    — eMRAM 统一内存池控制器
 *   cru_noc       — 5端口 2D Mesh NoC 路由器
 *
 * 流水线 (多周期顺序执行):
 *   ST0 DECODE  → QIS 2bit前缀解码
 *   ST1 BARRIER → 波场熵驱动势垒/精度自适应
 *   ST2 TUNNEL  → 量子-经典双域隧穿转换
 *   ST3 COMPUTE → CU运算 + 波场变换 + 量子门
 *   ST4 SCHEDULE→ MoE路由 + PCU调度
 *   ST5 WRITEBACK → eMRAM写回 + NoC注入 (可选)
 *
 * 注: 当前为顺序多周期执行 (非流水线并发)。
 *     同一时刻仅处理一条指令，完成全部阶段后才开始下一条。
 *
 * 指令族分发:
 *   QOP  (00): DECODE → BARRIER → CU → WAVE → WRITEBACK
 *   WOP  (01): DECODE → BARRIER → WAVE → WRITEBACK
 *   MOP  (10): DECODE → BARRIER → MoE+SCHED → WRITEBACK
 *   TOP  (11): DECODE → BARRIER → TUNNEL → WRITEBACK
 */

module cru_chip (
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
    output reg [7:0]  chip_status
);

    // ── Pipeline stage encoding ──
    localparam ST_IDLE     = 4'd0;
    localparam ST_DECODE   = 4'd1;
    localparam ST_BARRIER  = 4'd2;
    localparam ST_TUNNEL   = 4'd3;
    localparam ST_COMPUTE  = 4'd4;
    localparam ST_SCHEDULE = 4'd5;
    localparam ST_WBACK    = 4'd6;

    // ── Instruction family constants ──
    localparam FAM_QOP = 2'd0;
    localparam FAM_WOP = 2'd1;
    localparam FAM_MOP = 2'd2;
    localparam FAM_TOP = 2'd3;

    reg [3:0] pipeline_st, next_st;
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
    // 2. barrier_ctrl — 势垒自适应
    // ═══════════════════════════════════════════
    reg         barrier_update;
    wire [7:0]  barrier_h, barrier_w;
    wire [2:0]  barrier_qbits;
    wire [1:0]  barrier_power;
    wire        barrier_ready;
    wire [7:0]  barrier_dbg;

    barrier_ctrl u_barrier (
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
        .debug(barrier_dbg)
    );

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
    // 8. pcu_scheduler — PCU 调度器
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

    pcu_scheduler u_sched (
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
        .debug(sched_dbg)
    );

    // ═══════════════════════════════════════════
    // 9. emram_ctrl — eMRAM 控制器
    // ═══════════════════════════════════════════
    wire [63:0] emram_data_out;
    wire [7:0]  emram_region;
    wire [2:0]  emram_storage;
    wire        emram_done;
    wire [7:0]  emram_energy;
    wire [7:0]  emram_dbg;

    reg  [47:0] wback_addr;
    reg         wback_write;
    reg  [63:0] wback_data;

    wire [47:0] emram_addr_int = wback_write ? wback_addr  : emram_addr;
    wire [63:0] emram_wdata_int= wback_write ? wback_data  : emram_wdata;
    wire        emram_read_int = wback_write ? 1'b0        : emram_read;
    wire        emram_write_int= wback_write ? 1'b1        : emram_write;

    emram_ctrl u_emram (
        .clk(clk), .rst_n(rst_n),
        .addr(emram_addr_int),
        .data_in(emram_wdata_int),
        .read_en(emram_read_int),
        .write_en(emram_write_int),
        .stt_write_en(1'b0),
        .region_sel(3'd0),
        .stt_spin(8'd128),
        .data_out(emram_data_out),
        .region_out(emram_region),
        .storage_class(emram_storage),
        .done(emram_done),
        .energy_pj(emram_energy),
        .debug(emram_dbg)
    );

    assign emram_rdata = emram_data_out;

    // ═══════════════════════════════════════════
    // 10. cru_noc — 5端口 2D Mesh NoC 路由器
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
            noc_local_valid   <= 1'b0;
            noc_local_flit    <= 16'd0;
            noc_inject_pending <= 1'b0;
            noc_inject_flit   <= 16'd0;
        end else begin
            if (noc_inject_pending && noc_local_ready_actual) begin
                noc_local_flit    <= noc_inject_flit;
                noc_local_valid   <= 1'b1;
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

            wback_addr  <= 48'h000000000000;
            wback_write  <= 1'b0;
            wback_data   <= 64'd0;
        end else begin
            chip_done <= 1'b0;

            case (pipeline_st)

                // ── ST_IDLE: 等待指令解码完成 ──
                ST_IDLE: begin
                    barrier_update  <= 1'b0;
                    tunnel_op_valid <= 1'b0;
                    cu_vld          <= 1'b0;
                    wave_op_valid   <= 1'b0;
                    moe_op_valid    <= 1'b0;
                    sched_alloc_valid <= 1'b0;
                    chip_status     <= 8'd0;
                    wback_addr      <= 48'h000000000000;

                    if (dec_valid) begin
                        // $display("TRACE: ST_IDLE->ST_BARRIER fam=%0d sub=%0d opA=%0d opB=%0d cyc=%0t", dec_family, dec_subclass, dec_opA, dec_opB, $time);
                        active_family    <= dec_family;
                        latched_subclass <= dec_subclass;
                        latched_opA      <= dec_opA;
                        latched_opB      <= dec_opB;
                        latched_opC      <= dec_opC;
                        pipeline_st      <= ST_BARRIER;
                        chip_status      <= {4'd1, dec_family, 2'd0};
                    end
                end

                // ── ST_BARRIER: 触发势垒自适应 ──
                ST_BARRIER: begin
                    barrier_update <= 1'b1;
                    chip_status    <= {4'd2, barrier_qbits, 1'b0};
                    // 2026-08 修复: wave_op_type 提前一拍设置 —— stream 在同一拍采样 op_valid 与 op_type,
                    // 若同拍更新会读到上一指令的旧 op_type (WATT/WPOOL 串指令 bug)
                    if (active_family == FAM_WOP) wave_op_type <= latched_subclass;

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
                                wave_op_valid <= 1'b1;  // op_type 已在 ST_BARRIER 入口提前一拍设置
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

                // ── ST_TUNNEL: 等待隧穿完成 ──
                ST_TUNNEL: begin
                    if (tunnel_done) begin
                        tunnel_op_valid <= 1'b0;  // 2026-08: 同拍撤销
                        chip_result <= {16'd0, tunnel_qr_out, tunnel_qi_out,
                                        tunnel_current, tunnel_precision, 5'd0};
                        chip_done   <= 1'b1;
                        pipeline_st <= ST_WBACK;
                        chip_status <= {4'd3, tunnel_precision, 1'b0};
                    end
                end

                // ── ST_COMPUTE: CU + WaveOp 并行执行 ──
                ST_COMPUTE: begin
                    case (active_family)
                        FAM_QOP: begin
                            if (cu_done) begin
                                cu_vld <= 1'b0;  // 2026-08: 同拍撤销, 阻止 dewdrop 重触发
                                chip_result <= {32'd0, cu_a_out, cu_phi_out};
                                chip_done   <= 1'b1;
                                pipeline_st <= ST_WBACK;
                                chip_status <= {4'd4, latched_subclass, cu_a_out[15]};
                            end
                        end
                        FAM_WOP: begin
                            if (wave_op_done) begin
                                wave_op_valid <= 1'b0;  // 2026-08: 同拍撤销, 阻止 stream 重触发 (WATT/WPOOL 串指令根因)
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

                // ── ST_SCHEDULE: MoE路由 + PCU调度 ──
                ST_SCHEDULE: begin
                    if (moe_done && !sched_alloc_valid) begin
                        moe_op_valid <= 1'b0;  // 2026-08: 同拍撤销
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

                // ── ST_WBACK: 写回 eMRAM + NoC注入 ──
                ST_WBACK: begin
                    if (!wback_write) begin
                        wback_addr  <= wback_addr + 48'd8;
                        wback_data  <= chip_result;
                        wback_write <= 1'b1;
                        chip_status <= 8'hFE;
                    end else if (emram_done) begin
                        wback_write  <= 1'b0;
                        chip_done    <= 1'b0;
                        if (noc_send_en && !noc_inject_pending) begin
                            noc_inject_flit   <= {2'b11, noc_dest_x, noc_dest_y, 2'b00};
                            noc_inject_pending <= 1'b1;
                        end
                        pipeline_st  <= ST_IDLE;
                        chip_status  <= 8'hFF;
                    end
                end

                default: pipeline_st <= ST_IDLE;
            endcase
        end
    end

endmodule