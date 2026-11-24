/*
 * cru_chip_packed.v — cru_chip.v 的 Yosys 综合友好版本
 * 所有 unpacked array 替换为 packed 宽总线
 */

module cru_chip_packed (
    input         clk, rst_n,

    input  [1:0]  qis_prefix,
    input         qis_valid,
    output        qis_ready,

    input  [47:0] emram_addr,
    input  [63:0] emram_wdata,
    output [63:0] emram_rdata,
    input         emram_read,
    input         emram_write,

    input  [7:0]  spatial_entropy,
    input  [7:0]  temporal_entropy,
    input  [7:0]  modal_entropy,

    input  [255:0] psi_re_in_flat,
    input  [255:0] psi_im_in_flat,

    output reg [63:0] chip_result,
    output reg        chip_done,
    output reg [7:0]  chip_status
);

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

    reg [3:0] pipeline_st, next_st;
    reg [1:0] active_family;
    reg [7:0] latched_opA, latched_opB, latched_opC;
    reg [2:0] latched_subclass;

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
        .direct_inst_valid(1'b0),
        .direct_inst_family(2'd0),
        .direct_inst_subclass(3'd0),
        .direct_inst_opA(8'd0),
        .direct_inst_opB(8'd0),
        .direct_inst_opC(8'd0),
        .inst_valid(dec_valid),
        .inst_family(dec_family),
        .inst_subclass(dec_subclass),
        .inst_opA(dec_opA),
        .inst_opB(dec_opB),
        .inst_opC(dec_opC),
        .debug_state(dec_debug)
    );

    assign qis_ready = dec_ready;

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

    reg         wave_op_valid;
    reg  [2:0]  wave_op_type;
    wire        wave_op_done;
    wire [255:0] wave_out_re_flat;
    wire [255:0] wave_out_im_flat;

    stream_packed u_wave (
        .clk(clk), .rst_n(rst_n),
        .op_type(wave_op_type),
        .op_valid(wave_op_valid),
        .op_done(wave_op_done),
        .psi_re_flat(psi_re_in_flat),
        .psi_im_flat(psi_im_in_flat),
        .out_re_flat(wave_out_re_flat),
        .out_im_flat(wave_out_im_flat),
        .kernel_size(dec_opA[3:0]),
        .head_dim(dec_opB[3:0]),
        .pool_size(dec_opC[3:0])
    );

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

    emram_ctrl_packed u_emram (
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

    wire [9:0] H_total = ({spatial_entropy, 2'd0} * 10'd102 >> 8) +
                         (temporal_entropy * 10'd77 >> 8) +
                         (modal_entropy * 10'd77 >> 8);

    wire [7:0] entropy_byte = H_total[9:2];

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

            case (pipeline_st)

                ST_IDLE: begin
                    barrier_update  <= 1'b0;
                    tunnel_op_valid <= 1'b0;
                    cu_vld          <= 1'b0;
                    wave_op_valid   <= 1'b0;
                    moe_op_valid    <= 1'b0;
                    sched_alloc_valid <= 1'b0;
                    chip_status     <= 8'd0;

                    if (dec_valid) begin
                        $display("PIPELINE_DBG: dec_valid=1 fam=%0d sub=%0d opA=0x%02X opB=0x%02X cyc=%0t",
                                 dec_family, dec_subclass, dec_opA, dec_opB, $time);
                        chip_done       <= 1'b0;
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
                                cu_a_in   <= psi_re_in_flat[15:0];
                                cu_phi_in <= psi_im_in_flat[15:0];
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
                                chip_result <= {wave_out_re_flat[15:0], wave_out_im_flat[15:0],
                                                wave_out_re_flat[31:16], wave_out_im_flat[31:16]};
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
                        wback_write  <= 1'b0;
                        pipeline_st  <= ST_IDLE;
                        chip_status  <= 8'hFF;
                    end
                end

                default: pipeline_st <= ST_IDLE;
            endcase
        end
    end

endmodule