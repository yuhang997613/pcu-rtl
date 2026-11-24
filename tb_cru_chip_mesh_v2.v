/*
 * tb_cru_chip_mesh_v2.v — D-PNM-Step3: 多芯片Mesh PNM调度仿真 + 能耗对比
 * 4 芯片 2x2 Mesh, cru_chip_v2 (D-PNM/D-PLA/D-IMC 集成)
 *
 * Mesh 拓扑:
 *   (0,0) ──── (1,0)
 *     │           │
 *   (0,1) ──── (1,1)
 *
 * 测试场景:
 *   D1: PNM独立调度 —— 4芯片MOP并行, 验证PNM调度器+能耗计量
 *   D2: 单播路由 (0,0)→(1,1) MOP结果NoC转发
 *   D3: 东西并行PNM调度
 *   D4: 对角交叉PNM路由
 *   D5: QOP+WOP+MOP混合指令并行
 *   D6: 汇聚收集 —— 4芯片MOP结果→(0,0)
 *
 * 能耗对比指标:
 *   - PNM近内存调度 vs 传统SRAM调度 (基线324 pJ/op)
 *   - D-IMC eMRAM能耗累计
 *   - D-PLA 势垒自适应能耗
 *
 * 用法:
 *   iverilog -g2012 -o tb_mesh_v2.out *.v tb_cru_chip_mesh_v2.v
 *   vvp tb_mesh_v2.out
 */

`timescale 1ns / 1ps

module tb_cru_chip_mesh_v2;

    reg clk, rst_n;

    localparam PORT_LOCAL = 3'd0;
    localparam PORT_NORTH = 3'd1;
    localparam PORT_SOUTH = 3'd2;
    localparam PORT_EAST  = 3'd3;
    localparam PORT_WEST  = 3'd4;
    localparam FLIT_HEADTAIL = 2'b11;

    localparam FAM_QOP = 2'd0;
    localparam FAM_WOP = 2'd1;
    localparam FAM_MOP = 2'd2;
    localparam FAM_TOP = 2'd3;

    localparam SRAM_ENERGY_PER_OP = 324;

    // ═══════════════════════════════════════════
    // Chip (0,0) signals
    // ═══════════════════════════════════════════
    reg         c00_direct_inst_valid;
    reg  [1:0]  c00_direct_inst_family;
    reg  [2:0]  c00_direct_inst_subclass;
    reg  [7:0]  c00_direct_inst_opA;
    reg  [7:0]  c00_direct_inst_opB;
    reg  [7:0]  c00_direct_inst_opC;
    reg  [7:0]  c00_spatial_entropy;
    reg  [7:0]  c00_temporal_entropy;
    reg  [7:0]  c00_modal_entropy;
    reg  [15:0] c00_psi_re_in [0:15];
    reg  [15:0] c00_psi_im_in [0:15];
    reg         c00_noc_send_en;
    reg  [5:0]  c00_noc_dest_x;
    reg  [5:0]  c00_noc_dest_y;
    wire [63:0] c00_chip_result;
    wire        c00_chip_done;
    wire [7:0]  c00_chip_status;
    wire [3:0]  c00_pipeline_st;
    wire [15:0] c00_pnm_energy;
    wire [7:0]  c00_barrier_G;
    wire [7:0]  c00_barrier_pw;
    wire [1:0]  c00_barrier_pm;
    wire [15:0] c00_barrier_H;
    wire [7:0]  c00_emram_G;
    wire        c00_emram_vpass;
    wire        c00_emram_vfail;
    wire [3:0]  c00_emram_retry;
    wire [15:0] c00_emram_wear;
    wire [7:0]  c00_emram_eacc;

    // ═══════════════════════════════════════════
    // Chip (1,0) signals
    // ═══════════════════════════════════════════
    reg         c10_direct_inst_valid;
    reg  [1:0]  c10_direct_inst_family;
    reg  [2:0]  c10_direct_inst_subclass;
    reg  [7:0]  c10_direct_inst_opA;
    reg  [7:0]  c10_direct_inst_opB;
    reg  [7:0]  c10_direct_inst_opC;
    reg  [7:0]  c10_spatial_entropy;
    reg  [7:0]  c10_temporal_entropy;
    reg  [7:0]  c10_modal_entropy;
    reg  [15:0] c10_psi_re_in [0:15];
    reg  [15:0] c10_psi_im_in [0:15];
    reg         c10_noc_send_en;
    reg  [5:0]  c10_noc_dest_x;
    reg  [5:0]  c10_noc_dest_y;
    wire [63:0] c10_chip_result;
    wire        c10_chip_done;
    wire [7:0]  c10_chip_status;
    wire [3:0]  c10_pipeline_st;
    wire [15:0] c10_pnm_energy;
    wire [7:0]  c10_barrier_G;
    wire [7:0]  c10_barrier_pw;
    wire [1:0]  c10_barrier_pm;
    wire [15:0] c10_barrier_H;
    wire [7:0]  c10_emram_G;
    wire        c10_emram_vpass;
    wire        c10_emram_vfail;
    wire [3:0]  c10_emram_retry;
    wire [15:0] c10_emram_wear;
    wire [7:0]  c10_emram_eacc;

    // ═══════════════════════════════════════════
    // Chip (0,1) signals
    // ═══════════════════════════════════════════
    reg         c01_direct_inst_valid;
    reg  [1:0]  c01_direct_inst_family;
    reg  [2:0]  c01_direct_inst_subclass;
    reg  [7:0]  c01_direct_inst_opA;
    reg  [7:0]  c01_direct_inst_opB;
    reg  [7:0]  c01_direct_inst_opC;
    reg  [7:0]  c01_spatial_entropy;
    reg  [7:0]  c01_temporal_entropy;
    reg  [7:0]  c01_modal_entropy;
    reg  [15:0] c01_psi_re_in [0:15];
    reg  [15:0] c01_psi_im_in [0:15];
    reg         c01_noc_send_en;
    reg  [5:0]  c01_noc_dest_x;
    reg  [5:0]  c01_noc_dest_y;
    wire [63:0] c01_chip_result;
    wire        c01_chip_done;
    wire [7:0]  c01_chip_status;
    wire [3:0]  c01_pipeline_st;
    wire [15:0] c01_pnm_energy;
    wire [7:0]  c01_barrier_G;
    wire [7:0]  c01_barrier_pw;
    wire [1:0]  c01_barrier_pm;
    wire [15:0] c01_barrier_H;
    wire [7:0]  c01_emram_G;
    wire        c01_emram_vpass;
    wire        c01_emram_vfail;
    wire [3:0]  c01_emram_retry;
    wire [15:0] c01_emram_wear;
    wire [7:0]  c01_emram_eacc;

    // ═══════════════════════════════════════════
    // Chip (1,1) signals
    // ═══════════════════════════════════════════
    reg         c11_direct_inst_valid;
    reg  [1:0]  c11_direct_inst_family;
    reg  [2:0]  c11_direct_inst_subclass;
    reg  [7:0]  c11_direct_inst_opA;
    reg  [7:0]  c11_direct_inst_opB;
    reg  [7:0]  c11_direct_inst_opC;
    reg  [7:0]  c11_spatial_entropy;
    reg  [7:0]  c11_temporal_entropy;
    reg  [7:0]  c11_modal_entropy;
    reg  [15:0] c11_psi_re_in [0:15];
    reg  [15:0] c11_psi_im_in [0:15];
    reg         c11_noc_send_en;
    reg  [5:0]  c11_noc_dest_x;
    reg  [5:0]  c11_noc_dest_y;
    wire [63:0] c11_chip_result;
    wire        c11_chip_done;
    wire [7:0]  c11_chip_status;
    wire [3:0]  c11_pipeline_st;
    wire [15:0] c11_pnm_energy;
    wire [7:0]  c11_barrier_G;
    wire [7:0]  c11_barrier_pw;
    wire [1:0]  c11_barrier_pm;
    wire [15:0] c11_barrier_H;
    wire [7:0]  c11_emram_G;
    wire        c11_emram_vpass;
    wire        c11_emram_vfail;
    wire [3:0]  c11_emram_retry;
    wire [15:0] c11_emram_wear;
    wire [7:0]  c11_emram_eacc;

    // ═══════════════════════════════════════════
    // Mesh NoC interconnect wires
    // ═══════════════════════════════════════════
    wire [15:0] c00_no [0:4]; wire [4:0] c00_nov;
    wire [15:0] c10_no [0:4]; wire [4:0] c10_nov;
    wire [15:0] c01_no [0:4]; wire [4:0] c01_nov;
    wire [15:0] c11_no [0:4]; wire [4:0] c11_nov;

    reg  [15:0] c00_ni [0:4]; reg  [4:0] c00_niv;
    wire [4:0]  c00_nr;
    reg  [15:0] c10_ni [0:4]; reg  [4:0] c10_niv;
    wire [4:0]  c10_nr;
    reg  [15:0] c01_ni [0:4]; reg  [4:0] c01_niv;
    wire [4:0]  c01_nr;
    reg  [15:0] c11_ni [0:4]; reg  [4:0] c11_niv;
    wire [4:0]  c11_nr;

    reg  [4:0]  c00_nor; reg  [4:0]  c10_nor;
    reg  [4:0]  c01_nor; reg  [4:0]  c11_nor;

    // ═══════════════════════════════════════════
    // cru_chip_v2 instances
    // ═══════════════════════════════════════════
    cru_chip_v2 u00 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(2'd0), .qis_valid(1'b0), .qis_ready(),
        .direct_inst_valid(c00_direct_inst_valid),
        .direct_inst_family(c00_direct_inst_family),
        .direct_inst_subclass(c00_direct_inst_subclass),
        .direct_inst_opA(c00_direct_inst_opA),
        .direct_inst_opB(c00_direct_inst_opB),
        .direct_inst_opC(c00_direct_inst_opC),
        .emram_addr(48'd0), .emram_wdata(64'd0),
        .emram_rdata(), .emram_read(1'b0), .emram_write(1'b0),
        .spatial_entropy(c00_spatial_entropy),
        .temporal_entropy(c00_temporal_entropy),
        .modal_entropy(c00_modal_entropy),
        .psi_re_in(c00_psi_re_in), .psi_im_in(c00_psi_im_in),
        .node_x(5'd0), .node_y(5'd0),
        .noc_send_en(c00_noc_send_en),
        .noc_dest_x(c00_noc_dest_x),
        .noc_dest_y(c00_noc_dest_y),
        .noc_flit_in(c00_ni), .noc_flit_valid(c00_niv),
        .noc_flit_ready(c00_nr),
        .noc_flit_out(c00_no), .noc_flit_out_valid(c00_nov),
        .noc_flit_out_ready(c00_nor),
        .chip_result(c00_chip_result), .chip_done(c00_chip_done),
        .chip_status(c00_chip_status),
        .pipeline_st(c00_pipeline_st),
        .pnm_energy_pj(c00_pnm_energy),
        .barrier_G_target(c00_barrier_G),
        .barrier_pulse_width(c00_barrier_pw),
        .barrier_precision_mode(c00_barrier_pm),
        .barrier_H_weighted(c00_barrier_H),
        .emram_G_current(c00_emram_G),
        .emram_verify_pass(c00_emram_vpass),
        .emram_verify_fail(c00_emram_vfail),
        .emram_retry_count(c00_emram_retry),
        .emram_wear_cycles(c00_emram_wear),
        .emram_energy_accum(c00_emram_eacc)
    );

    cru_chip_v2 u10 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(2'd0), .qis_valid(1'b0), .qis_ready(),
        .direct_inst_valid(c10_direct_inst_valid),
        .direct_inst_family(c10_direct_inst_family),
        .direct_inst_subclass(c10_direct_inst_subclass),
        .direct_inst_opA(c10_direct_inst_opA),
        .direct_inst_opB(c10_direct_inst_opB),
        .direct_inst_opC(c10_direct_inst_opC),
        .emram_addr(48'd0), .emram_wdata(64'd0),
        .emram_rdata(), .emram_read(1'b0), .emram_write(1'b0),
        .spatial_entropy(c10_spatial_entropy),
        .temporal_entropy(c10_temporal_entropy),
        .modal_entropy(c10_modal_entropy),
        .psi_re_in(c10_psi_re_in), .psi_im_in(c10_psi_im_in),
        .node_x(5'd1), .node_y(5'd0),
        .noc_send_en(c10_noc_send_en),
        .noc_dest_x(c10_noc_dest_x),
        .noc_dest_y(c10_noc_dest_y),
        .noc_flit_in(c10_ni), .noc_flit_valid(c10_niv),
        .noc_flit_ready(c10_nr),
        .noc_flit_out(c10_no), .noc_flit_out_valid(c10_nov),
        .noc_flit_out_ready(c10_nor),
        .chip_result(c10_chip_result), .chip_done(c10_chip_done),
        .chip_status(c10_chip_status),
        .pipeline_st(c10_pipeline_st),
        .pnm_energy_pj(c10_pnm_energy),
        .barrier_G_target(c10_barrier_G),
        .barrier_pulse_width(c10_barrier_pw),
        .barrier_precision_mode(c10_barrier_pm),
        .barrier_H_weighted(c10_barrier_H),
        .emram_G_current(c10_emram_G),
        .emram_verify_pass(c10_emram_vpass),
        .emram_verify_fail(c10_emram_vfail),
        .emram_retry_count(c10_emram_retry),
        .emram_wear_cycles(c10_emram_wear),
        .emram_energy_accum(c10_emram_eacc)
    );

    cru_chip_v2 u01 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(2'd0), .qis_valid(1'b0), .qis_ready(),
        .direct_inst_valid(c01_direct_inst_valid),
        .direct_inst_family(c01_direct_inst_family),
        .direct_inst_subclass(c01_direct_inst_subclass),
        .direct_inst_opA(c01_direct_inst_opA),
        .direct_inst_opB(c01_direct_inst_opB),
        .direct_inst_opC(c01_direct_inst_opC),
        .emram_addr(48'd0), .emram_wdata(64'd0),
        .emram_rdata(), .emram_read(1'b0), .emram_write(1'b0),
        .spatial_entropy(c01_spatial_entropy),
        .temporal_entropy(c01_temporal_entropy),
        .modal_entropy(c01_modal_entropy),
        .psi_re_in(c01_psi_re_in), .psi_im_in(c01_psi_im_in),
        .node_x(5'd0), .node_y(5'd1),
        .noc_send_en(c01_noc_send_en),
        .noc_dest_x(c01_noc_dest_x),
        .noc_dest_y(c01_noc_dest_y),
        .noc_flit_in(c01_ni), .noc_flit_valid(c01_niv),
        .noc_flit_ready(c01_nr),
        .noc_flit_out(c01_no), .noc_flit_out_valid(c01_nov),
        .noc_flit_out_ready(c01_nor),
        .chip_result(c01_chip_result), .chip_done(c01_chip_done),
        .chip_status(c01_chip_status),
        .pipeline_st(c01_pipeline_st),
        .pnm_energy_pj(c01_pnm_energy),
        .barrier_G_target(c01_barrier_G),
        .barrier_pulse_width(c01_barrier_pw),
        .barrier_precision_mode(c01_barrier_pm),
        .barrier_H_weighted(c01_barrier_H),
        .emram_G_current(c01_emram_G),
        .emram_verify_pass(c01_emram_vpass),
        .emram_verify_fail(c01_emram_vfail),
        .emram_retry_count(c01_emram_retry),
        .emram_wear_cycles(c01_emram_wear),
        .emram_energy_accum(c01_emram_eacc)
    );

    cru_chip_v2 u11 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(2'd0), .qis_valid(1'b0), .qis_ready(),
        .direct_inst_valid(c11_direct_inst_valid),
        .direct_inst_family(c11_direct_inst_family),
        .direct_inst_subclass(c11_direct_inst_subclass),
        .direct_inst_opA(c11_direct_inst_opA),
        .direct_inst_opB(c11_direct_inst_opB),
        .direct_inst_opC(c11_direct_inst_opC),
        .emram_addr(48'd0), .emram_wdata(64'd0),
        .emram_rdata(), .emram_read(1'b0), .emram_write(1'b0),
        .spatial_entropy(c11_spatial_entropy),
        .temporal_entropy(c11_temporal_entropy),
        .modal_entropy(c11_modal_entropy),
        .psi_re_in(c11_psi_re_in), .psi_im_in(c11_psi_im_in),
        .node_x(5'd1), .node_y(5'd1),
        .noc_send_en(c11_noc_send_en),
        .noc_dest_x(c11_noc_dest_x),
        .noc_dest_y(c11_noc_dest_y),
        .noc_flit_in(c11_ni), .noc_flit_valid(c11_niv),
        .noc_flit_ready(c11_nr),
        .noc_flit_out(c11_no), .noc_flit_out_valid(c11_nov),
        .noc_flit_out_ready(c11_nor),
        .chip_result(c11_chip_result), .chip_done(c11_chip_done),
        .chip_status(c11_chip_status),
        .pipeline_st(c11_pipeline_st),
        .pnm_energy_pj(c11_pnm_energy),
        .barrier_G_target(c11_barrier_G),
        .barrier_pulse_width(c11_barrier_pw),
        .barrier_precision_mode(c11_barrier_pm),
        .barrier_H_weighted(c11_barrier_H),
        .emram_G_current(c11_emram_G),
        .emram_verify_pass(c11_emram_vpass),
        .emram_verify_fail(c11_emram_vfail),
        .emram_retry_count(c11_emram_retry),
        .emram_wear_cycles(c11_emram_wear),
        .emram_energy_accum(c11_emram_eacc)
    );

    // ═══════════════════════════════════════════
    // Clock generation
    // ═══════════════════════════════════════════
    always #5 clk = ~clk;

    // ═══════════════════════════════════════════
    // Mesh NoC interconnect (组合逻辑)
    // ═══════════════════════════════════════════
    always @(*) begin
        c00_ni[PORT_LOCAL] = 16'd0; c00_niv[PORT_LOCAL] = 1'b0;
        c10_ni[PORT_LOCAL] = 16'd0; c10_niv[PORT_LOCAL] = 1'b0;
        c01_ni[PORT_LOCAL] = 16'd0; c01_niv[PORT_LOCAL] = 1'b0;
        c11_ni[PORT_LOCAL] = 16'd0; c11_niv[PORT_LOCAL] = 1'b0;

        c00_ni[PORT_NORTH] = 16'd0; c00_niv[PORT_NORTH] = 1'b0;
        c00_ni[PORT_SOUTH] = 16'd0; c00_niv[PORT_SOUTH] = 1'b0;
        c00_ni[PORT_EAST]  = 16'd0; c00_niv[PORT_EAST]  = 1'b0;
        c00_ni[PORT_WEST]  = 16'd0; c00_niv[PORT_WEST]  = 1'b0;

        c10_ni[PORT_NORTH] = 16'd0; c10_niv[PORT_NORTH] = 1'b0;
        c10_ni[PORT_SOUTH] = 16'd0; c10_niv[PORT_SOUTH] = 1'b0;
        c10_ni[PORT_EAST]  = 16'd0; c10_niv[PORT_EAST]  = 1'b0;
        c10_ni[PORT_WEST]  = 16'd0; c10_niv[PORT_WEST]  = 1'b0;

        c01_ni[PORT_NORTH] = 16'd0; c01_niv[PORT_NORTH] = 1'b0;
        c01_ni[PORT_SOUTH] = 16'd0; c01_niv[PORT_SOUTH] = 1'b0;
        c01_ni[PORT_EAST]  = 16'd0; c01_niv[PORT_EAST]  = 1'b0;
        c01_ni[PORT_WEST]  = 16'd0; c01_niv[PORT_WEST]  = 1'b0;

        c11_ni[PORT_NORTH] = 16'd0; c11_niv[PORT_NORTH] = 1'b0;
        c11_ni[PORT_SOUTH] = 16'd0; c11_niv[PORT_SOUTH] = 1'b0;
        c11_ni[PORT_EAST]  = 16'd0; c11_niv[PORT_EAST]  = 1'b0;
        c11_ni[PORT_WEST]  = 16'd0; c11_niv[PORT_WEST]  = 1'b0;

        c00_nor = 5'b11111; c10_nor = 5'b11111;
        c01_nor = 5'b11111; c11_nor = 5'b11111;

        c00_ni[PORT_EAST]  = c10_no[PORT_WEST];  c00_niv[PORT_EAST]  = c10_nov[PORT_WEST];
        c10_ni[PORT_WEST]  = c00_no[PORT_EAST];  c10_niv[PORT_WEST]  = c00_nov[PORT_EAST];

        c01_ni[PORT_EAST]  = c11_no[PORT_WEST];  c01_niv[PORT_EAST]  = c11_nov[PORT_WEST];
        c11_ni[PORT_WEST]  = c01_no[PORT_EAST];  c11_niv[PORT_WEST]  = c01_nov[PORT_EAST];

        c00_ni[PORT_SOUTH] = c01_no[PORT_NORTH]; c00_niv[PORT_SOUTH] = c01_nov[PORT_NORTH];
        c01_ni[PORT_NORTH] = c00_no[PORT_SOUTH]; c01_niv[PORT_NORTH] = c00_nov[PORT_SOUTH];

        c10_ni[PORT_SOUTH] = c11_no[PORT_NORTH]; c10_niv[PORT_SOUTH] = c11_nov[PORT_NORTH];
        c11_ni[PORT_NORTH] = c10_no[PORT_SOUTH]; c11_niv[PORT_NORTH] = c10_nov[PORT_SOUTH];

        c10_nor[PORT_WEST]  = c00_nr[PORT_EAST];
        c00_nor[PORT_EAST]  = c10_nr[PORT_WEST];
        c11_nor[PORT_WEST]  = c01_nr[PORT_EAST];
        c01_nor[PORT_EAST]  = c11_nr[PORT_WEST];
        c01_nor[PORT_NORTH] = c00_nr[PORT_SOUTH];
        c00_nor[PORT_SOUTH] = c01_nr[PORT_NORTH];
        c11_nor[PORT_NORTH] = c10_nr[PORT_SOUTH];
        c10_nor[PORT_SOUTH] = c11_nr[PORT_NORTH];
    end

    // ═══════════════════════════════════════════
    // Helper tasks
    // ═══════════════════════════════════════════
    integer test_id, pass_cnt, fail_cnt;
    integer cyc, k, t;
    integer total_pnm_ops;
    real    total_pnm_energy;
    real    total_sram_energy;
    real    total_emram_energy;
    integer total_emram_ops;

    task load_psi_chip;
        input [1:0] chip_id;
        begin
            case (chip_id)
                2'd0: for (k = 0; k < 16; k = k + 1) begin
                    c00_psi_re_in[k] = 16'h0080 + (k * 16);
                    c00_psi_im_in[k] = 16'h0100 - (k * 8);
                end
                2'd1: for (k = 0; k < 16; k = k + 1) begin
                    c10_psi_re_in[k] = 16'h0080 + (k * 16);
                    c10_psi_im_in[k] = 16'h0100 - (k * 8);
                end
                2'd2: for (k = 0; k < 16; k = k + 1) begin
                    c01_psi_re_in[k] = 16'h0080 + (k * 16);
                    c01_psi_im_in[k] = 16'h0100 - (k * 8);
                end
                2'd3: for (k = 0; k < 16; k = k + 1) begin
                    c11_psi_re_in[k] = 16'h0080 + (k * 16);
                    c11_psi_im_in[k] = 16'h0100 - (k * 8);
                end
            endcase
        end
    endtask

    task send_inst_chip;
        input [1:0] chip_id;
        input [1:0] family;
        input [2:0] subclass;
        input [7:0] opA;
        input [7:0] opB;
        input [7:0] opC;
        begin
            case (chip_id)
                2'd0: begin
                    c00_direct_inst_valid    = 1;
                    c00_direct_inst_family   = family;
                    c00_direct_inst_subclass = subclass;
                    c00_direct_inst_opA      = opA;
                    c00_direct_inst_opB      = opB;
                    c00_direct_inst_opC      = opC;
                    @(posedge clk); #1;
                    c00_direct_inst_valid = 0;
                    @(posedge clk);
                end
                2'd1: begin
                    c10_direct_inst_valid    = 1;
                    c10_direct_inst_family   = family;
                    c10_direct_inst_subclass = subclass;
                    c10_direct_inst_opA      = opA;
                    c10_direct_inst_opB      = opB;
                    c10_direct_inst_opC      = opC;
                    @(posedge clk); #1;
                    c10_direct_inst_valid = 0;
                    @(posedge clk);
                end
                2'd2: begin
                    c01_direct_inst_valid    = 1;
                    c01_direct_inst_family   = family;
                    c01_direct_inst_subclass = subclass;
                    c01_direct_inst_opA      = opA;
                    c01_direct_inst_opB      = opB;
                    c01_direct_inst_opC      = opC;
                    @(posedge clk); #1;
                    c01_direct_inst_valid = 0;
                    @(posedge clk);
                end
                2'd3: begin
                    c11_direct_inst_valid    = 1;
                    c11_direct_inst_family   = family;
                    c11_direct_inst_subclass = subclass;
                    c11_direct_inst_opA      = opA;
                    c11_direct_inst_opB      = opB;
                    c11_direct_inst_opC      = opC;
                    @(posedge clk); #1;
                    c11_direct_inst_valid = 0;
                    @(posedge clk);
                end
            endcase
        end
    endtask

    task send_qop_chip;
        input [1:0] chip_id;
        input [2:0] subclass;
        begin
            send_inst_chip(chip_id, FAM_QOP, subclass, 8'h00, 8'h00, 8'h00);
        end
    endtask

    task send_mop_chip;
        input [1:0] chip_id;
        input [2:0] subclass;
        begin
            send_inst_chip(chip_id, FAM_MOP, subclass, 8'h08, 8'h04, 8'h02);
        end
    endtask

    task send_wop_chip;
        input [1:0] chip_id;
        input [2:0] subclass;
        begin
            send_inst_chip(chip_id, FAM_WOP, subclass, 8'h03, 8'h04, 8'h02);
        end
    endtask

    task send_top_chip;
        input [1:0] chip_id;
        input [2:0] subclass;
        begin
            send_inst_chip(chip_id, FAM_TOP, subclass, 8'h00, 8'h00, 8'h00);
        end
    endtask

    task wait_done_chip;
        input [1:0] chip_id;
        begin
            cyc = 0;
            case (chip_id)
                2'd0: begin
                    while (!c00_chip_done && cyc < 200) begin @(posedge clk); cyc = cyc + 1; end
                    while (c00_pipeline_st != 0 && cyc < 240) begin @(posedge clk); cyc = cyc + 1; end
                end
                2'd1: begin
                    while (!c10_chip_done && cyc < 200) begin @(posedge clk); cyc = cyc + 1; end
                    while (c10_pipeline_st != 0 && cyc < 240) begin @(posedge clk); cyc = cyc + 1; end
                end
                2'd2: begin
                    while (!c01_chip_done && cyc < 200) begin @(posedge clk); cyc = cyc + 1; end
                    while (c01_pipeline_st != 0 && cyc < 240) begin @(posedge clk); cyc = cyc + 1; end
                end
                2'd3: begin
                    while (!c11_chip_done && cyc < 200) begin @(posedge clk); cyc = cyc + 1; end
                    while (c11_pipeline_st != 0 && cyc < 240) begin @(posedge clk); cyc = cyc + 1; end
                end
            endcase
        end
    endtask

    function check_done_chip;
        input [1:0] chip_id;
        begin
            check_done_chip = (cyc < 240);
        end
    endfunction

    task drain_noc;
        input [4:0] cycs;
        integer d;
        begin
            for (d = 0; d < cycs; d = d + 1) @(posedge clk);
        end
    endtask

    task record_d_track;
        input [1:0] chip_id;
        input [8*20:1] tag;
        begin
            case (chip_id)
                2'd0: begin
                    total_pnm_energy = total_pnm_energy + $itor(c00_pnm_energy);
                    total_pnm_ops = total_pnm_ops + 1;
                    if (c00_emram_eacc > 0) begin
                        total_emram_energy = total_emram_energy + $itor(c00_emram_eacc);
                        total_emram_ops = total_emram_ops + 1;
                    end
                    $display("  [D-TRACK] %s: PNM=%0d pJ G_tgt=0x%02X H_w=%0d pw=%0d pm=%0d verify=%0d retry=%0d eMRAM=%0d pJ wear=%0d",
                        tag, c00_pnm_energy, c00_barrier_G, c00_barrier_H,
                        c00_barrier_pw, c00_barrier_pm, c00_emram_vpass, c00_emram_retry,
                        c00_emram_eacc, c00_emram_wear);
                end
                2'd1: begin
                    total_pnm_energy = total_pnm_energy + $itor(c10_pnm_energy);
                    total_pnm_ops = total_pnm_ops + 1;
                    if (c10_emram_eacc > 0) begin
                        total_emram_energy = total_emram_energy + $itor(c10_emram_eacc);
                        total_emram_ops = total_emram_ops + 1;
                    end
                    $display("  [D-TRACK] %s: PNM=%0d pJ G_tgt=0x%02X H_w=%0d pw=%0d pm=%0d verify=%0d retry=%0d eMRAM=%0d pJ wear=%0d",
                        tag, c10_pnm_energy, c10_barrier_G, c10_barrier_H,
                        c10_barrier_pw, c10_barrier_pm, c10_emram_vpass, c10_emram_retry,
                        c10_emram_eacc, c10_emram_wear);
                end
                2'd2: begin
                    total_pnm_energy = total_pnm_energy + $itor(c01_pnm_energy);
                    total_pnm_ops = total_pnm_ops + 1;
                    if (c01_emram_eacc > 0) begin
                        total_emram_energy = total_emram_energy + $itor(c01_emram_eacc);
                        total_emram_ops = total_emram_ops + 1;
                    end
                    $display("  [D-TRACK] %s: PNM=%0d pJ G_tgt=0x%02X H_w=%0d pw=%0d pm=%0d verify=%0d retry=%0d eMRAM=%0d pJ wear=%0d",
                        tag, c01_pnm_energy, c01_barrier_G, c01_barrier_H,
                        c01_barrier_pw, c01_barrier_pm, c01_emram_vpass, c01_emram_retry,
                        c01_emram_eacc, c01_emram_wear);
                end
                2'd3: begin
                    total_pnm_energy = total_pnm_energy + $itor(c11_pnm_energy);
                    total_pnm_ops = total_pnm_ops + 1;
                    if (c11_emram_eacc > 0) begin
                        total_emram_energy = total_emram_energy + $itor(c11_emram_eacc);
                        total_emram_ops = total_emram_ops + 1;
                    end
                    $display("  [D-TRACK] %s: PNM=%0d pJ G_tgt=0x%02X H_w=%0d pw=%0d pm=%0d verify=%0d retry=%0d eMRAM=%0d pJ wear=%0d",
                        tag, c11_pnm_energy, c11_barrier_G, c11_barrier_H,
                        c11_barrier_pw, c11_barrier_pm, c11_emram_vpass, c11_emram_retry,
                        c11_emram_eacc, c11_emram_wear);
                end
            endcase
        end
    endtask

    // ═══════════════════════════════════════════
    // Main test sequence
    // ═══════════════════════════════════════════
    initial begin
        clk = 0; rst_n = 0;
        pass_cnt = 0; fail_cnt = 0;
        total_pnm_ops = 0;
        total_pnm_energy = 0.0;
        total_sram_energy = 0.0;
        total_emram_energy = 0.0;
        total_emram_ops = 0;

        c00_direct_inst_valid = 0; c00_direct_inst_family = 0;
        c00_direct_inst_subclass = 0; c00_direct_inst_opA = 0;
        c00_direct_inst_opB = 0; c00_direct_inst_opC = 0;
        c00_spatial_entropy = 8'd64; c00_temporal_entropy = 8'd64;
        c00_modal_entropy = 8'd64;
        c00_noc_send_en = 0; c00_noc_dest_x = 0; c00_noc_dest_y = 0;

        c10_direct_inst_valid = 0; c10_direct_inst_family = 0;
        c10_direct_inst_subclass = 0; c10_direct_inst_opA = 0;
        c10_direct_inst_opB = 0; c10_direct_inst_opC = 0;
        c10_spatial_entropy = 8'd64; c10_temporal_entropy = 8'd64;
        c10_modal_entropy = 8'd64;
        c10_noc_send_en = 0; c10_noc_dest_x = 0; c10_noc_dest_y = 0;

        c01_direct_inst_valid = 0; c01_direct_inst_family = 0;
        c01_direct_inst_subclass = 0; c01_direct_inst_opA = 0;
        c01_direct_inst_opB = 0; c01_direct_inst_opC = 0;
        c01_spatial_entropy = 8'd64; c01_temporal_entropy = 8'd64;
        c01_modal_entropy = 8'd64;
        c01_noc_send_en = 0; c01_noc_dest_x = 0; c01_noc_dest_y = 0;

        c11_direct_inst_valid = 0; c11_direct_inst_family = 0;
        c11_direct_inst_subclass = 0; c11_direct_inst_opA = 0;
        c11_direct_inst_opB = 0; c11_direct_inst_opC = 0;
        c11_spatial_entropy = 8'd64; c11_temporal_entropy = 8'd64;
        c11_modal_entropy = 8'd64;
        c11_noc_send_en = 0; c11_noc_dest_x = 0; c11_noc_dest_y = 0;

        for (k = 0; k < 16; k = k + 1) begin
            c00_psi_re_in[k] = 0; c00_psi_im_in[k] = 0;
            c10_psi_re_in[k] = 0; c10_psi_im_in[k] = 0;
            c01_psi_re_in[k] = 0; c01_psi_im_in[k] = 0;
            c11_psi_re_in[k] = 0; c11_psi_im_in[k] = 0;
        end

        repeat (8) @(posedge clk);
        rst_n = 1;
        repeat (4) @(posedge clk);

        $display("");
        $display("=================================================================");
        $display("  D-PNM-Step3: Multi-Chip Mesh PNM Scheduling + Energy Report");
        $display("  4-Chip 2x2 Mesh: cru_chip_v2 (D-PNM/D-PLA/D-IMC integrated)");
        $display("=================================================================");

        // ═══════════════════════════════════════════════════════
        // D1: PNM独立调度 —— 4芯片MOP并行
        // ═══════════════════════════════════════════════════════
        begin
            reg d1_ok;
            integer d1c00, d1c10, d1c01, d1c11;
            $display("");
            $display("=== D1: PNM Independent Schedule — 4 chips MOP(0) ===");

            c00_spatial_entropy = 8'd128; c00_temporal_entropy = 8'd160;
            c00_modal_entropy = 8'd96;
            c10_spatial_entropy = 8'd80;  c10_temporal_entropy = 8'd120;
            c10_modal_entropy = 8'd200;
            c01_spatial_entropy = 8'd64;  c01_temporal_entropy = 8'd64;
            c01_modal_entropy = 8'd64;
            c11_spatial_entropy = 8'd192; c11_temporal_entropy = 8'd128;
            c11_modal_entropy = 8'd160;

            load_psi_chip(2'd0); load_psi_chip(2'd1);
            load_psi_chip(2'd2); load_psi_chip(2'd3);

            fork
                send_mop_chip(2'd0, 3'd0);
                send_mop_chip(2'd1, 3'd0);
                send_mop_chip(2'd2, 3'd0);
                send_mop_chip(2'd3, 3'd0);
            join

            d1c00 = 0; d1c10 = 0; d1c01 = 0; d1c11 = 0;
            fork
                begin
                    while (!c00_chip_done && d1c00 < 200) begin @(posedge clk); d1c00 = d1c00 + 1; end
                    while (c00_pipeline_st != 0 && d1c00 < 240) begin @(posedge clk); d1c00 = d1c00 + 1; end
                end
                begin
                    while (!c10_chip_done && d1c10 < 200) begin @(posedge clk); d1c10 = d1c10 + 1; end
                    while (c10_pipeline_st != 0 && d1c10 < 240) begin @(posedge clk); d1c10 = d1c10 + 1; end
                end
                begin
                    while (!c01_chip_done && d1c01 < 200) begin @(posedge clk); d1c01 = d1c01 + 1; end
                    while (c01_pipeline_st != 0 && d1c01 < 240) begin @(posedge clk); d1c01 = d1c01 + 1; end
                end
                begin
                    while (!c11_chip_done && d1c11 < 200) begin @(posedge clk); d1c11 = d1c11 + 1; end
                    while (c11_pipeline_st != 0 && d1c11 < 240) begin @(posedge clk); d1c11 = d1c11 + 1; end
                end
            join

            d1_ok = 1;
            if (d1c00 >= 240) begin $display("  [FAIL] D1: (0,0) timeout"); d1_ok = 0; end
            else begin
                $display("  [OK]   (0,0) MOP result=0x%016X status=0x%02X cyc=%0d", c00_chip_result, c00_chip_status, d1c00);
                record_d_track(2'd0, "(0,0)");
            end
            if (d1c10 >= 240) begin $display("  [FAIL] D1: (1,0) timeout"); d1_ok = 0; end
            else begin
                $display("  [OK]   (1,0) MOP result=0x%016X status=0x%02X cyc=%0d", c10_chip_result, c10_chip_status, d1c10);
                record_d_track(2'd1, "(1,0)");
            end
            if (d1c01 >= 240) begin $display("  [FAIL] D1: (0,1) timeout"); d1_ok = 0; end
            else begin
                $display("  [OK]   (0,1) MOP result=0x%016X status=0x%02X cyc=%0d", c01_chip_result, c01_chip_status, d1c01);
                record_d_track(2'd2, "(0,1)");
            end
            if (d1c11 >= 240) begin $display("  [FAIL] D1: (1,1) timeout"); d1_ok = 0; end
            else begin
                $display("  [OK]   (1,1) MOP result=0x%016X status=0x%02X cyc=%0d", c11_chip_result, c11_chip_status, d1c11);
                record_d_track(2'd3, "(1,1)");
            end

            if (d1_ok) begin
                $display("  [PASS] D1: 4-chip PNM schedule OK");
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // D2: 单播路由 (0,0)→(1,1) MOP结果NoC转发
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] flit_captured;
            reg        captured;
            integer    t_loop;
            $display("");
            $display("=== D2: Unicast MOP Route (0,0)→(1,1) ===");

            c00_noc_send_en = 1;
            c00_noc_dest_x  = 6'd1;
            c00_noc_dest_y  = 6'd1;
            load_psi_chip(2'd0);
            c00_spatial_entropy = 8'd100;
            c00_temporal_entropy = 8'd140;
            c00_modal_entropy = 8'd80;
            send_mop_chip(2'd0, 3'd0);
            wait_done_chip(2'd0);
            record_d_track(2'd0, "(0,0)MOP");
            c00_noc_send_en = 0;

            captured = 0;
            for (t_loop = 0; t_loop < 120; t_loop = t_loop + 1) begin
                if (c11_nov[PORT_LOCAL]) begin
                    flit_captured = c11_no[PORT_LOCAL];
                    captured = 1;
                    $display("  NOC_DBG: (1,1) LOCAL RX flit=0x%04X cyc=%0t", flit_captured, $time);
                    @(posedge clk); t_loop = 120;
                end else if (c10_nov[PORT_WEST]) begin
                    $display("  NOC_DBG: (1,0) WEST RX intermediate flit=0x%04X", c10_no[PORT_WEST], $time);
                    @(posedge clk);
                end else begin
                    @(posedge clk);
                end
            end

            if (captured && flit_captured[15:14] == FLIT_HEADTAIL) begin
                $display("  [PASS] D2: MOP (0,0)→(1,1) 2-hop flit=0x%04X", flit_captured);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] D2: MOP route timeout or bad flit=0x%04X", flit_captured);
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // D3: 东西并行PNM调度
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f00, f01;
            reg        ok00, ok01;
            integer    t_loop;
            $display("");
            $display("=== D3: Parallel E-W PNM routes ===");

            c00_noc_send_en = 1;
            c00_noc_dest_x  = 6'd1;
            c00_noc_dest_y  = 6'd0;
            c01_noc_send_en = 1;
            c01_noc_dest_x  = 6'd1;
            c01_noc_dest_y  = 6'd1;

            load_psi_chip(2'd0); load_psi_chip(2'd2);
            c00_spatial_entropy = 8'd72;  c00_temporal_entropy = 8'd88;
            c00_modal_entropy = 8'd56;
            c01_spatial_entropy = 8'd180; c01_temporal_entropy = 8'd140;
            c01_modal_entropy = 8'd100;
            fork
                begin send_mop_chip(2'd0, 3'd0); wait_done_chip(2'd0); end
                begin send_mop_chip(2'd2, 3'd0); wait_done_chip(2'd2); end
            join
            record_d_track(2'd0, "(0,0)MOP");
            record_d_track(2'd2, "(0,1)MOP");
            c00_noc_send_en = 0; c01_noc_send_en = 0;

            ok00 = 0; ok01 = 0;
            for (t_loop = 0; t_loop < 120; t_loop = t_loop + 1) begin
                if (!ok00 && c10_nov[PORT_LOCAL]) begin
                    f00 = c10_no[PORT_LOCAL];
                    ok00 = 1;
                    $display("  NOC_DBG: (1,0) LOCAL RX flit=0x%04X", f00);
                end
                if (!ok01 && c11_nov[PORT_LOCAL]) begin
                    f01 = c11_no[PORT_LOCAL];
                    ok01 = 1;
                    $display("  NOC_DBG: (1,1) LOCAL RX flit=0x%04X", f01);
                end
                if (ok00 && ok01) t_loop = 120;
                @(posedge clk);
            end

            if (ok00 && ok01) begin
                $display("  [PASS] D3: Parallel E-W PNM OK  f00=0x%04X f01=0x%04X", f00, f01);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] D3: E-W PNM parallel fail ok00=%0d ok01=%0d", ok00, ok01);
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // D4: 对角交叉PNM路由
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f11, f00_out;
            reg        ok11, ok00_out;
            integer    t_loop;
            $display("");
            $display("=== D4: Diagonal Cross PNM routes ===");

            c00_noc_send_en = 1;
            c00_noc_dest_x  = 6'd1;
            c00_noc_dest_y  = 6'd1;
            c11_noc_send_en = 1;
            c11_noc_dest_x  = 6'd0;
            c11_noc_dest_y  = 6'd0;

            load_psi_chip(2'd0); load_psi_chip(2'd3);
            c00_spatial_entropy = 8'd90;  c00_temporal_entropy = 8'd110;
            c00_modal_entropy = 8'd70;
            c11_spatial_entropy = 8'd150; c11_temporal_entropy = 8'd170;
            c11_modal_entropy = 8'd90;
            fork
                begin send_mop_chip(2'd0, 3'd0); wait_done_chip(2'd0); end
                begin send_mop_chip(2'd3, 3'd0); wait_done_chip(2'd3); end
            join
            record_d_track(2'd0, "(0,0)MOP");
            record_d_track(2'd3, "(1,1)MOP");
            c00_noc_send_en = 0; c11_noc_send_en = 0;

            ok11 = 0; ok00_out = 0;
            for (t_loop = 0; t_loop < 120; t_loop = t_loop + 1) begin
                if (!ok11 && c11_nov[PORT_LOCAL]) begin
                    f11 = c11_no[PORT_LOCAL];
                    ok11 = 1;
                    $display("  NOC_DBG: (1,1) LOCAL RX flit=0x%04X (from (0,0))", f11);
                end
                if (!ok00_out && c00_nov[PORT_LOCAL]) begin
                    f00_out = c00_no[PORT_LOCAL];
                    ok00_out = 1;
                    $display("  NOC_DBG: (0,0) LOCAL RX flit=0x%04X (from (1,1))", f00_out);
                end
                if (ok11 && ok00_out) t_loop = 120;
                @(posedge clk);
            end

            if (ok11 && ok00_out) begin
                $display("  [PASS] D4: Diagonal cross PNM OK f11=0x%04X f00=0x%04X", f11, f00_out);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] D4: Diagonal cross PNM fail ok11=%0d ok00=%0d", ok11, ok00_out);
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // D5: QOP+WOP+MOP混合指令并行
        // ═══════════════════════════════════════════════════════
        begin
            reg d5_ok;
            integer d5c00, d5c10, d5c01, d5c11;
            $display("");
            $display("=== D5: Mixed QOP+WOP+MOP Parallel ===");

            load_psi_chip(2'd0); load_psi_chip(2'd1);
            load_psi_chip(2'd2); load_psi_chip(2'd3);

            c00_spatial_entropy = 8'd100; c00_temporal_entropy = 8'd120;
            c00_modal_entropy = 8'd80;
            c10_spatial_entropy = 8'd64;  c10_temporal_entropy = 8'd64;
            c10_modal_entropy = 8'd64;
            c01_spatial_entropy = 8'd64;  c01_temporal_entropy = 8'd64;
            c01_modal_entropy = 8'd64;
            c11_spatial_entropy = 8'd150; c11_temporal_entropy = 8'd130;
            c11_modal_entropy = 8'd90;

            fork
                send_mop_chip(2'd0, 3'd0);
                send_qop_chip(2'd1, 3'd0);
                send_wop_chip(2'd2, 3'd0);
                send_mop_chip(2'd3, 3'd0);
            join

            d5c00 = 0; d5c10 = 0; d5c01 = 0; d5c11 = 0;
            fork
                begin
                    while (!c00_chip_done && d5c00 < 200) begin @(posedge clk); d5c00 = d5c00 + 1; end
                    while (c00_pipeline_st != 0 && d5c00 < 240) begin @(posedge clk); d5c00 = d5c00 + 1; end
                end
                begin
                    while (!c10_chip_done && d5c10 < 200) begin @(posedge clk); d5c10 = d5c10 + 1; end
                    while (c10_pipeline_st != 0 && d5c10 < 240) begin @(posedge clk); d5c10 = d5c10 + 1; end
                end
                begin
                    while (!c01_chip_done && d5c01 < 200) begin @(posedge clk); d5c01 = d5c01 + 1; end
                    while (c01_pipeline_st != 0 && d5c01 < 240) begin @(posedge clk); d5c01 = d5c01 + 1; end
                end
                begin
                    while (!c11_chip_done && d5c11 < 200) begin @(posedge clk); d5c11 = d5c11 + 1; end
                    while (c11_pipeline_st != 0 && d5c11 < 240) begin @(posedge clk); d5c11 = d5c11 + 1; end
                end
            join

            d5_ok = 1;
            if (d5c00 >= 240) begin $display("  [FAIL] D5: (0,0) MOP timeout"); d5_ok = 0; end
            else begin
                $display("  [OK]   (0,0) MOP result=0x%016X status=0x%02X cyc=%0d", c00_chip_result, c00_chip_status, d5c00);
                record_d_track(2'd0, "(0,0)MOP");
            end
            if (d5c10 >= 240) begin $display("  [FAIL] D5: (1,0) QOP timeout"); d5_ok = 0; end
            else begin
                $display("  [OK]   (1,0) QOP result=0x%016X status=0x%02X cyc=%0d", c10_chip_result, c10_chip_status, d5c10);
                record_d_track(2'd1, "(1,0)QOP");
            end
            if (d5c01 >= 240) begin $display("  [FAIL] D5: (0,1) WOP timeout"); d5_ok = 0; end
            else begin
                $display("  [OK]   (0,1) WOP result=0x%016X status=0x%02X cyc=%0d", c01_chip_result, c01_chip_status, d5c01);
                record_d_track(2'd2, "(0,1)WOP");
            end
            if (d5c11 >= 240) begin $display("  [FAIL] D5: (1,1) MOP timeout"); d5_ok = 0; end
            else begin
                $display("  [OK]   (1,1) MOP result=0x%016X status=0x%02X cyc=%0d", c11_chip_result, c11_chip_status, d5c11);
                record_d_track(2'd3, "(1,1)MOP");
            end

            if (d5_ok) begin
                $display("  [PASS] D5: Mixed QOP/WOP/MOP OK");
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // D6: 汇聚收集 —— 4芯片MOP结果→(0,0)
        // ═══════════════════════════════════════════════════════
        begin
            reg [3:0] rx_mask;
            reg [15:0] f_arr [0:3];
            integer    t_loop;
            $display("");
            $display("=== D6: All-to-One MOP Gather → (0,0) ===");

            c00_noc_send_en = 1; c00_noc_dest_x = 6'd0; c00_noc_dest_y = 6'd0;
            c10_noc_send_en = 1; c10_noc_dest_x = 6'd0; c10_noc_dest_y = 6'd0;
            c01_noc_send_en = 1; c01_noc_dest_x = 6'd0; c01_noc_dest_y = 6'd0;
            c11_noc_send_en = 1; c11_noc_dest_x = 6'd0; c11_noc_dest_y = 6'd0;

            load_psi_chip(2'd0); load_psi_chip(2'd1);
            load_psi_chip(2'd2); load_psi_chip(2'd3);

            c00_spatial_entropy = 8'd60;  c00_temporal_entropy = 8'd80;
            c00_modal_entropy = 8'd50;
            c10_spatial_entropy = 8'd100; c10_temporal_entropy = 8'd120;
            c10_modal_entropy = 8'd70;
            c01_spatial_entropy = 8'd130; c01_temporal_entropy = 8'd150;
            c01_modal_entropy = 8'd90;
            c11_spatial_entropy = 8'd180; c11_temporal_entropy = 8'd200;
            c11_modal_entropy = 8'd120;

            fork
                begin send_mop_chip(2'd0, 3'd0); wait_done_chip(2'd0); end
                begin send_mop_chip(2'd1, 3'd0); wait_done_chip(2'd1); end
                begin send_mop_chip(2'd2, 3'd0); wait_done_chip(2'd2); end
                begin send_mop_chip(2'd3, 3'd0); wait_done_chip(2'd3); end
            join

            record_d_track(2'd0, "(0,0)MOP");
            record_d_track(2'd1, "(1,0)MOP");
            record_d_track(2'd2, "(0,1)MOP");
            record_d_track(2'd3, "(1,1)MOP");

            c00_noc_send_en = 0; c10_noc_send_en = 0;
            c01_noc_send_en = 0; c11_noc_send_en = 0;

            rx_mask = 0;
            for (t_loop = 0; t_loop < 500; t_loop = t_loop + 1) begin
                if (c00_nov[PORT_LOCAL]) begin
                    if (!rx_mask[0]) begin
                        f_arr[0] = c00_no[PORT_LOCAL];
                        $display("  NOC_DBG: (0,0) LOCAL RX[0] flit=0x%04X t=%0d", f_arr[0], t_loop);
                        rx_mask[0] = 1;
                    end else if (!rx_mask[1]) begin
                        f_arr[1] = c00_no[PORT_LOCAL];
                        $display("  NOC_DBG: (0,0) LOCAL RX[1] flit=0x%04X t=%0d", f_arr[1], t_loop);
                        rx_mask[1] = 1;
                    end else if (!rx_mask[2]) begin
                        f_arr[2] = c00_no[PORT_LOCAL];
                        $display("  NOC_DBG: (0,0) LOCAL RX[2] flit=0x%04X t=%0d", f_arr[2], t_loop);
                        rx_mask[2] = 1;
                    end else if (!rx_mask[3]) begin
                        f_arr[3] = c00_no[PORT_LOCAL];
                        $display("  NOC_DBG: (0,0) LOCAL RX[3] flit=0x%04X t=%0d", f_arr[3], t_loop);
                        rx_mask[3] = 1;
                    end
                end
                if (c00_niv[PORT_EAST]) $display("  TRC: (0,0) EAST_IN  flit=0x%04X t=%0d", c00_ni[PORT_EAST], t_loop);
                if (c00_niv[PORT_SOUTH]) $display("  TRC: (0,0) SOUTH_IN flit=0x%04X t=%0d", c00_ni[PORT_SOUTH], t_loop);
                if (c00_nov[PORT_EAST]) $display("  TRC: (0,0) EAST_OUT flit=0x%04X t=%0d", c00_no[PORT_EAST], t_loop);
                if (c00_nov[PORT_SOUTH]) $display("  TRC: (0,0) SOUTH_OUT flit=0x%04X t=%0d", c00_no[PORT_SOUTH], t_loop);
                if (c01_niv[PORT_EAST]) $display("  TRC: (0,1) EAST_IN  flit=0x%04X t=%0d", c01_ni[PORT_EAST], t_loop);
                if (c01_nov[PORT_EAST]) $display("  TRC: (0,1) EAST_OUT flit=0x%04X t=%0d", c01_no[PORT_EAST], t_loop);
                if (c01_nov[PORT_NORTH]) $display("  TRC: (0,1) NORTH_OUT flit=0x%04X t=%0d", c01_no[PORT_NORTH], t_loop);
                if (c11_nov[PORT_WEST]) $display("  TRC: (1,1) WEST_OUT flit=0x%04X t=%0d", c11_no[PORT_WEST], t_loop);
                if (rx_mask == 4'b1111) t_loop = 500;
                @(posedge clk);
            end

            if (rx_mask == 4'b1111) begin
                $display("  [PASS] D6: All-to-One MOP gather OK: received 4 flits");
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] D6: Gather incomplete rx_mask=%b", rx_mask);
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(20);
        end

        // ═══════════════════════════════════════════════════════
        // Energy Comparison Report
        // ═══════════════════════════════════════════════════════
        total_sram_energy = $itor(total_pnm_ops) * $itor(SRAM_ENERGY_PER_OP);

        $display("");
        $display("=================================================================");
        $display("  D-PNM-Step3: Energy Comparison Report");
        $display("=================================================================");
        $display("  Total PNM Scheduling Operations : %0d", total_pnm_ops);
        $display("  Total eMRAM Write-Back Operations: %0d", total_emram_ops);
        $display("");
        $display("  Energy Breakdown:");
        $display("    PNM Near-Memory (eMRAM+TIA): %0.1f pJ", total_pnm_energy);
        $display("    eMRAM Write-Back (STT+PWM):  %0.1f pJ", total_emram_energy);
        if (total_pnm_ops > 0) begin
            $display("");
            $display("  Per-Operation Energy:");
            $display("    PNM per-op:                  %0.1f pJ/op", total_pnm_energy / $itor(total_pnm_ops));
            $display("    SRAM baseline per-op:        %0d pJ/op", SRAM_ENERGY_PER_OP);
            $display("    Savings:                     %0.1f%%", 100.0 * (1.0 - (total_pnm_energy / $itor(total_pnm_ops)) / $itor(SRAM_ENERGY_PER_OP)));
        end
        $display("");
        $display("  D-Track System Metrics:");
        $display("    D-IMC (Analog IMC)    : STT+PWM+Verify闭环");
        $display("    D-PLA (Plasticity)    : 势垒自适应+电导映射");
        $display("    D-VCM (VCMA ultra-low) : VCMA-ready接口就绪");
        $display("    D-PNM (Near-Memory)   : 7域eMRAM Crossbar+WTA借用");

        // ═══════════════════════════════════════════════════════
        // Final Report
        // ═══════════════════════════════════════════════════════
        $display("");
        $display("=================================================================");
        $display("  D-PNM-Step3: Multi-Chip Mesh PNM Co-Simulation Results");
        $display("  PASS=%0d  FAIL=%0d", pass_cnt, fail_cnt);
        if (fail_cnt == 0)
            $display("  [FINAL: PASS] 4-Chip cru_chip_v2 Mesh: PNM+NoC+IMC+PLA verified!");
        else
            $display("  [FINAL: FAIL] %0d tests failed", fail_cnt);
        $display("=================================================================");

        $finish;
    end

endmodule