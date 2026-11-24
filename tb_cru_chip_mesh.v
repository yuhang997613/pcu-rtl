/*
 * tb_cru_chip_mesh.v — A6: 多 PCU + NoC 协同仿真
 * 4 芯片 2x2 Mesh 同时运算并通过 NoC 路由结果
 *
 * Mesh 拓扑:
 *   (0,0) ──── (1,0)
 *     │           │
 *   (0,1) ──── (1,1)
 *
 * 测试场景:
 *   M1: 独立并行计算 —— 4芯片同时QOP, 验证独立完成
 *   M2: 单播路由 —— (0,0)→(1,1) 2跳XY, 验证跨芯片flit路由
 *   M3: 东西并行 —— (0,0)→(1,0) + (0,1)→(1,1) 同时路由
 *   M4: 南北并行 —— (0,0)→(0,1) + (1,0)→(1,1) 同时路由
 *   M5: 对角交叉 —— (0,0)→(1,1) + (1,1)→(0,0) 同时路由
 *   M6: 汇聚收集 —— 4芯片→(0,0) All-to-One
 *
 * 用法:
 *   iverilog -g2012 -o tb_cru_chip_mesh.out *.v tb_cru_chip_mesh.v
 *   vvp tb_cru_chip_mesh.out
 */

`timescale 1ns / 1ps

module tb_cru_chip_mesh;

    reg clk, rst_n;

    localparam PORT_LOCAL = 3'd0;
    localparam PORT_NORTH = 3'd1;
    localparam PORT_SOUTH = 3'd2;
    localparam PORT_EAST  = 3'd3;
    localparam PORT_WEST  = 3'd4;
    localparam FLIT_HEADTAIL = 2'b11;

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
    // cru_chip instances
    // ═══════════════════════════════════════════
    cru_chip u00 (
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
        .chip_status(c00_chip_status)
    );

    cru_chip u10 (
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
        .chip_status(c10_chip_status)
    );

    cru_chip u01 (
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
        .chip_status(c01_chip_status)
    );

    cru_chip u11 (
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
        .chip_status(c11_chip_status)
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
    integer cyc, k;

    task load_psi_chip;
        input [1:0] chip_id;
        begin
            case (chip_id)
                2'd0: begin
                    for (k = 0; k < 16; k = k + 1) begin
                        c00_psi_re_in[k] = 16'h0080 + (k * 16);
                        c00_psi_im_in[k] = 16'h0100 - (k * 8);
                    end
                end
                2'd1: begin
                    for (k = 0; k < 16; k = k + 1) begin
                        c10_psi_re_in[k] = 16'h0080 + (k * 16);
                        c10_psi_im_in[k] = 16'h0100 - (k * 8);
                    end
                end
                2'd2: begin
                    for (k = 0; k < 16; k = k + 1) begin
                        c01_psi_re_in[k] = 16'h0080 + (k * 16);
                        c01_psi_im_in[k] = 16'h0100 - (k * 8);
                    end
                end
                2'd3: begin
                    for (k = 0; k < 16; k = k + 1) begin
                        c11_psi_re_in[k] = 16'h0080 + (k * 16);
                        c11_psi_im_in[k] = 16'h0100 - (k * 8);
                    end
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
            send_inst_chip(chip_id, 2'd0, subclass, 8'h00, 8'h00, 8'h00);
        end
    endtask

    task send_wop_chip;
        input [1:0] chip_id;
        input [2:0] subclass;
        begin
            send_inst_chip(chip_id, 2'd1, subclass, 8'h03, 8'h04, 8'h02);
        end
    endtask

    task send_top_chip;
        input [1:0] chip_id;
        input [2:0] subclass;
        begin
            send_inst_chip(chip_id, 2'd3, subclass, 8'h00, 8'h00, 8'h00);
        end
    endtask

    task wait_done_chip;
        input [1:0] chip_id;
        begin
            cyc = 0;
            case (chip_id)
                2'd0: begin
                    while (!c00_chip_done && cyc < 120) begin @(posedge clk); cyc = cyc + 1; end
                    while (u00.pipeline_st != 0 && cyc < 160) begin @(posedge clk); cyc = cyc + 1; end
                end
                2'd1: begin
                    while (!c10_chip_done && cyc < 120) begin @(posedge clk); cyc = cyc + 1; end
                    while (u10.pipeline_st != 0 && cyc < 160) begin @(posedge clk); cyc = cyc + 1; end
                end
                2'd2: begin
                    while (!c01_chip_done && cyc < 120) begin @(posedge clk); cyc = cyc + 1; end
                    while (u01.pipeline_st != 0 && cyc < 160) begin @(posedge clk); cyc = cyc + 1; end
                end
                2'd3: begin
                    while (!c11_chip_done && cyc < 120) begin @(posedge clk); cyc = cyc + 1; end
                    while (u11.pipeline_st != 0 && cyc < 160) begin @(posedge clk); cyc = cyc + 1; end
                end
            endcase
        end
    endtask

    function check_done_chip;
        input [1:0] chip_id;
        input [8*20:1] tag;
        begin
            case (chip_id)
                2'd0: check_done_chip = (cyc < 160);
                2'd1: check_done_chip = (cyc < 160);
                2'd2: check_done_chip = (cyc < 160);
                2'd3: check_done_chip = (cyc < 160);
            endcase
        end
    endfunction

    task drain_noc;
        input [4:0] cycs;
        integer d;
        begin
            for (d = 0; d < cycs; d = d + 1) @(posedge clk);
        end
    endtask

    // ═══════════════════════════════════════════
    // Main test sequence
    // ═══════════════════════════════════════════
    initial begin
        clk = 0; rst_n = 0;
        pass_cnt = 0; fail_cnt = 0;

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
        $display("  A6: Multi-PCU + NoC Co-Simulation");
        $display("  4-Chip 2x2 Mesh: Simultaneous Compute + NoC Result Routing");
        $display("=================================================================");

        // ═══════════════════════════════════════════════════════
        // M1: 独立并行计算 —— 4芯片同时 QOP(0)
        // ═══════════════════════════════════════════════════════
        begin
            reg m1_ok;
            integer m1c00, m1c10, m1c01, m1c11;
            $display("");
            $display("=== M1: Independent Parallel Compute — 4 chips QOP(0) ===");

            load_psi_chip(2'd0); load_psi_chip(2'd1);
            load_psi_chip(2'd2); load_psi_chip(2'd3);

            fork
                send_qop_chip(2'd0, 3'd0);
                send_qop_chip(2'd1, 3'd0);
                send_qop_chip(2'd2, 3'd0);
                send_qop_chip(2'd3, 3'd0);
            join

            m1c00 = 0; m1c10 = 0; m1c01 = 0; m1c11 = 0;
            fork
                begin
                    while (!c00_chip_done && m1c00 < 120) begin @(posedge clk); m1c00 = m1c00 + 1; end
                    while (u00.pipeline_st != 0 && m1c00 < 160) begin @(posedge clk); m1c00 = m1c00 + 1; end
                end
                begin
                    while (!c10_chip_done && m1c10 < 120) begin @(posedge clk); m1c10 = m1c10 + 1; end
                    while (u10.pipeline_st != 0 && m1c10 < 160) begin @(posedge clk); m1c10 = m1c10 + 1; end
                end
                begin
                    while (!c01_chip_done && m1c01 < 120) begin @(posedge clk); m1c01 = m1c01 + 1; end
                    while (u01.pipeline_st != 0 && m1c01 < 160) begin @(posedge clk); m1c01 = m1c01 + 1; end
                end
                begin
                    while (!c11_chip_done && m1c11 < 120) begin @(posedge clk); m1c11 = m1c11 + 1; end
                    while (u11.pipeline_st != 0 && m1c11 < 160) begin @(posedge clk); m1c11 = m1c11 + 1; end
                end
            join

            m1_ok = 1;
            if (m1c00 >= 160) begin $display("  [FAIL] M1: (0,0) timeout cyc=%0d", m1c00); m1_ok = 0; end
            else $display("  [OK]   (0,0) result=0x%016X status=0x%02X cyc=%0d", c00_chip_result, c00_chip_status, m1c00);

            if (m1c10 >= 160) begin $display("  [FAIL] M1: (1,0) timeout cyc=%0d", m1c10); m1_ok = 0; end
            else $display("  [OK]   (1,0) result=0x%016X status=0x%02X cyc=%0d", c10_chip_result, c10_chip_status, m1c10);

            if (m1c01 >= 160) begin $display("  [FAIL] M1: (0,1) timeout cyc=%0d", m1c01); m1_ok = 0; end
            else $display("  [OK]   (0,1) result=0x%016X status=0x%02X cyc=%0d", c01_chip_result, c01_chip_status, m1c01);

            if (m1c11 >= 160) begin $display("  [FAIL] M1: (1,1) timeout cyc=%0d", m1c11); m1_ok = 0; end
            else $display("  [OK]   (1,1) result=0x%016X status=0x%02X cyc=%0d", c11_chip_result, c11_chip_status, m1c11);

            if (m1_ok) begin
                $display("  [PASS] M1: 4-chip parallel compute OK");
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // M2: 单播路由 (0,0)→(1,1) 2-hop XY
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] flit_captured;
            reg        captured;
            integer    t;
            $display("");
            $display("=== M2: Unicast Route (0,0)→(1,1) 2-hop XY ===");

            c00_noc_send_en = 1;
            c00_noc_dest_x  = 6'd1;
            c00_noc_dest_y  = 6'd1;
            load_psi_chip(2'd0);
            send_qop_chip(2'd0, 3'd0);
            wait_done_chip(2'd0);
            c00_noc_send_en = 0;

            captured = 0;
            for (t = 0; t < 80; t = t + 1) begin
                if (c11_nov[PORT_LOCAL]) begin
                    flit_captured = c11_no[PORT_LOCAL];
                    captured = 1;
                    $display("  NOC_DBG: (1,1) LOCAL RX flit=0x%04X cyc=%0t", flit_captured, $time);
                    @(posedge clk); t = 80;
                end else if (c10_nov[PORT_WEST]) begin
                    $display("  NOC_DBG: (1,0) WEST RX flit=0x%04X (intermediate)", c10_no[PORT_WEST], $time);
                    @(posedge clk);
                end else begin
                    @(posedge clk);
                end
            end

            if (captured && flit_captured[15:14] == FLIT_HEADTAIL) begin
                $display("  [PASS] M2: (0,0)→(1,1) 2-hop flit=0x%04X", flit_captured);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M2: route timeout or bad flit=0x%04X", flit_captured);
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // M3: 东西并行路由 (0,0)→(1,0) + (0,1)→(1,1)
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f00, f01;
            reg        ok00, ok01;
            integer    t;
            $display("");
            $display("=== M3: Parallel E-W routes ===");

            c00_noc_send_en = 1;
            c00_noc_dest_x  = 6'd1;
            c00_noc_dest_y  = 6'd0;
            c01_noc_send_en = 1;
            c01_noc_dest_x  = 6'd1;
            c01_noc_dest_y  = 6'd1;

            load_psi_chip(2'd0); load_psi_chip(2'd2);
            fork
                begin send_qop_chip(2'd0, 3'd0); wait_done_chip(2'd0); end
                begin send_qop_chip(2'd2, 3'd0); wait_done_chip(2'd2); end
            join
            c00_noc_send_en = 0; c01_noc_send_en = 0;

            ok00 = 0; ok01 = 0;
            for (t = 0; t < 80; t = t + 1) begin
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
                if (ok00 && ok01) t = 80;
                @(posedge clk);
            end

            if (ok00 && ok01) begin
                $display("  [PASS] M3: Parallel E-W OK  f00=0x%04X f01=0x%04X", f00, f01);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M3: E-W parallel fail ok00=%0d ok01=%0d", ok00, ok01);
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // M4: 南北并行路由 (0,0)→(0,1) + (1,0)→(1,1)
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f00, f10;
            reg        ok00, ok10;
            integer    t;
            $display("");
            $display("=== M4: Parallel N-S routes ===");

            c00_noc_send_en = 1;
            c00_noc_dest_x  = 6'd0;
            c00_noc_dest_y  = 6'd1;
            c10_noc_send_en = 1;
            c10_noc_dest_x  = 6'd1;
            c10_noc_dest_y  = 6'd1;

            load_psi_chip(2'd0); load_psi_chip(2'd1);
            fork
                begin send_qop_chip(2'd0, 3'd0); wait_done_chip(2'd0); end
                begin send_qop_chip(2'd1, 3'd0); wait_done_chip(2'd1); end
            join
            c00_noc_send_en = 0; c10_noc_send_en = 0;

            ok00 = 0; ok10 = 0;
            for (t = 0; t < 80; t = t + 1) begin
                if (!ok00 && c01_nov[PORT_LOCAL]) begin
                    f00 = c01_no[PORT_LOCAL];
                    ok00 = 1;
                    $display("  NOC_DBG: (0,1) LOCAL RX flit=0x%04X", f00);
                end
                if (!ok10 && c11_nov[PORT_LOCAL]) begin
                    f10 = c11_no[PORT_LOCAL];
                    ok10 = 1;
                    $display("  NOC_DBG: (1,1) LOCAL RX flit=0x%04X", f10);
                end
                if (ok00 && ok10) t = 80;
                @(posedge clk);
            end

            if (ok00 && ok10) begin
                $display("  [PASS] M4: Parallel N-S OK  f00=0x%04X f10=0x%04X", f00, f10);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M4: N-S parallel fail ok00=%0d ok10=%0d", ok00, ok10);
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // M5: 对角交叉路由 (0,0)→(1,1) + (1,1)→(0,0)
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f11, f00_out;
            reg        ok11, ok00_out;
            integer    t;
            $display("");
            $display("=== M5: Diagonal Cross routes ===");

            c00_noc_send_en = 1;
            c00_noc_dest_x  = 6'd1;
            c00_noc_dest_y  = 6'd1;
            c11_noc_send_en = 1;
            c11_noc_dest_x  = 6'd0;
            c11_noc_dest_y  = 6'd0;

            load_psi_chip(2'd0); load_psi_chip(2'd3);
            fork
                begin send_qop_chip(2'd0, 3'd0); wait_done_chip(2'd0); end
                begin send_qop_chip(2'd3, 3'd0); wait_done_chip(2'd3); end
            join
            c00_noc_send_en = 0; c11_noc_send_en = 0;

            ok11 = 0; ok00_out = 0;
            for (t = 0; t < 80; t = t + 1) begin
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
                if (ok11 && ok00_out) t = 80;
                @(posedge clk);
            end

            if (ok11 && ok00_out) begin
                $display("  [PASS] M5: Diagonal cross OK f11=0x%04X f00=0x%04X", f11, f00_out);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M5: Diagonal cross fail ok11=%0d ok00=%0d", ok11, ok00_out);
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(10);
        end

        // ═══════════════════════════════════════════════════════
        // M6: 汇聚收集 —— 4芯片→(0,0) All-to-One
        // ═══════════════════════════════════════════════════════
        begin
            reg [3:0] rx_mask;
            reg [15:0] f_arr [0:3];
            integer    t;
            $display("");
            $display("=== M6: All-to-One Gather → (0,0) ===");

            c00_noc_send_en = 1; c00_noc_dest_x = 6'd0; c00_noc_dest_y = 6'd0;
            c10_noc_send_en = 1; c10_noc_dest_x = 6'd0; c10_noc_dest_y = 6'd0;
            c01_noc_send_en = 1; c01_noc_dest_x = 6'd0; c01_noc_dest_y = 6'd0;
            c11_noc_send_en = 1; c11_noc_dest_x = 6'd0; c11_noc_dest_y = 6'd0;

            load_psi_chip(2'd0); load_psi_chip(2'd1);
            load_psi_chip(2'd2); load_psi_chip(2'd3);

            fork
                begin send_qop_chip(2'd0, 3'd0); wait_done_chip(2'd0); end
                begin send_qop_chip(2'd1, 3'd0); wait_done_chip(2'd1); end
                begin send_qop_chip(2'd2, 3'd0); wait_done_chip(2'd2); end
                begin send_qop_chip(2'd3, 3'd0); wait_done_chip(2'd3); end
            join

            c00_noc_send_en = 0; c10_noc_send_en = 0;
            c01_noc_send_en = 0; c11_noc_send_en = 0;

            rx_mask = 0;
            for (t = 0; t < 500; t = t + 1) begin
                if (c00_nov[PORT_LOCAL]) begin
                    if (!rx_mask[0]) begin
                        f_arr[0] = c00_no[PORT_LOCAL];
                        $display("  NOC_DBG: (0,0) LOCAL RX[0] flit=0x%04X t=%0d cyc=%0t", f_arr[0], t, $time);
                        rx_mask[0] = 1;
                    end else if (!rx_mask[1]) begin
                        f_arr[1] = c00_no[PORT_LOCAL];
                        $display("  NOC_DBG: (0,0) LOCAL RX[1] flit=0x%04X t=%0d cyc=%0t", f_arr[1], t, $time);
                        rx_mask[1] = 1;
                    end else if (!rx_mask[2]) begin
                        f_arr[2] = c00_no[PORT_LOCAL];
                        $display("  NOC_DBG: (0,0) LOCAL RX[2] flit=0x%04X t=%0d cyc=%0t", f_arr[2], t, $time);
                        rx_mask[2] = 1;
                    end else if (!rx_mask[3]) begin
                        f_arr[3] = c00_no[PORT_LOCAL];
                        $display("  NOC_DBG: (0,0) LOCAL RX[3] flit=0x%04X t=%0d cyc=%0t", f_arr[3], t, $time);
                        rx_mask[3] = 1;
                    end
                end
                if (c00_niv[PORT_EAST]) $display("  TRC: (0,0) EAST_IN  flit=0x%04X t=%0d", c00_ni[PORT_EAST], t);
                if (c00_niv[PORT_SOUTH]) $display("  TRC: (0,0) SOUTH_IN flit=0x%04X t=%0d", c00_ni[PORT_SOUTH], t);
                if (c00_nov[PORT_EAST]) $display("  TRC: (0,0) EAST_OUT flit=0x%04X t=%0d", c00_no[PORT_EAST], t);
                if (c00_nov[PORT_SOUTH]) $display("  TRC: (0,0) SOUTH_OUT flit=0x%04X t=%0d", c00_no[PORT_SOUTH], t);
                if (c01_niv[PORT_EAST]) $display("  TRC: (0,1) EAST_IN  flit=0x%04X t=%0d", c01_ni[PORT_EAST], t);
                if (c01_nov[PORT_EAST]) $display("  TRC: (0,1) EAST_OUT flit=0x%04X t=%0d", c01_no[PORT_EAST], t);
                if (c01_nov[PORT_NORTH]) $display("  TRC: (0,1) NORTH_OUT flit=0x%04X t=%0d", c01_no[PORT_NORTH], t);
                if (c11_nov[PORT_WEST]) $display("  TRC: (1,1) WEST_OUT flit=0x%04X t=%0d", c11_no[PORT_WEST], t);
                if (rx_mask == 4'b1111) t = 500;
                @(posedge clk);
            end

            if (rx_mask == 4'b1111) begin
                $display("  [PASS] M6: All-to-One gather OK: received %0d flits", 4);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M6: Gather incomplete rx_mask=%b", rx_mask);
                fail_cnt = fail_cnt + 1;
            end
            drain_noc(20);
        end

        // ═══════════════════════════════════════════════════════
        // Final Report
        // ═══════════════════════════════════════════════════════
        $display("");
        $display("=================================================================");
        $display("  A6: Multi-PCU + NoC Co-Simulation Results");
        $display("  PASS=%0d  FAIL=%0d", pass_cnt, fail_cnt);
        if (fail_cnt == 0)
            $display("  [FINAL: PASS] 4-Chip Mesh compute + NoC route verified!");
        else
            $display("  [FINAL: FAIL] %0d tests failed", fail_cnt);
        $display("=================================================================");

        $finish;
    end

endmodule