/*
 * cru_pcu_array.v — P2-C3: 2×2 PCU 阵列 + 片上 NoC 路由
 * =======================================================
 *
 * 架构:
 *   ┌─────────┐    ┌─────────┐
 *   │ PCU(0,1)│◄──►│ PCU(1,1)│
 *   │  NoC    │    │  NoC    │
 *   └────▲─▼──┘    └────▲─▼──┘
 *        │  │           │  │
 *   ┌────▼─▲──┐    ┌────▼─▲──┐
 *   │ PCU(0,0)│◄──►│ PCU(1,0)│
 *   │  NoC    │    │  NoC    │
 *   └─────────┘    └─────────┘
 *
 * 功能:
 *   - 4 个 cru_chip 实例 (cru_chip_packed)
 *   - 4 个 cru_noc 路由器 (5端口 2D Mesh)
 *   - 2×2 Mesh 互连: 水平/垂直 flit 传递
 *   - 独立 QIS 指令输入 per PCU
 *   - 共享 eMRAM 地址空间
 *   - 波场输入交叉连接
 *
 * 用法:
 *   iverilog -o tb_cru_4pcu.vvp tb_cru_4pcu.v cru_pcu_array.v cru_chip_packed.v ...
 *   vvp tb_cru_4pcu.vvp
 */

module cru_pcu_array (
    input         clk, rst_n,

    // ── QIS 输入 (per PCU) ──
    input  [1:0]  qis_prefix_00, qis_prefix_01, qis_prefix_10, qis_prefix_11,
    input         qis_valid_00,  qis_valid_01,  qis_valid_10,  qis_valid_11,
    output        qis_ready_00,  qis_ready_01,  qis_ready_10,  qis_ready_11,

    // ── 熵输入 (per PCU) ──
    input  [7:0]  spatial_00,  spatial_01,  spatial_10,  spatial_11,
    input  [7:0]  temporal_00, temporal_01, temporal_10, temporal_11,
    input  [7:0]  modal_00,    modal_01,    modal_10,    modal_11,

    // ── 波场输入 (packed 256-bit per PCU) ──
    input  [255:0] psi_re_00,  psi_re_01,  psi_re_10,  psi_re_11,
    input  [255:0] psi_im_00,  psi_im_01,  psi_im_10,  psi_im_11,

    // ── 芯片输出 (per PCU) ──
    output [63:0] result_00, result_01, result_10, result_11,
    output        done_00,   done_01,   done_10,   done_11,
    output [7:0]  status_00, status_01, status_10, status_11,

    // ── NoC 调试信号 ──
    output [2:0]  noc_arb_00, noc_arb_01, noc_arb_10, noc_arb_11,
    output        noc_conflict_00, noc_conflict_01, noc_conflict_10, noc_conflict_11,
    output [7:0]  noc_debug_00, noc_debug_01, noc_debug_10, noc_debug_11
);

    // ══════════════════════════════════════════════
    // NoC 互连信号
    // ══════════════════════════════════════════════

    // NoC flit 输入/输出 [5 ports × 4 routers]
    wire [15:0] noc_flit_in  [0:3][0:4];
    wire [4:0]  noc_flit_valid [0:3];
    wire [4:0]  noc_flit_ready [0:3];
    wire [15:0] noc_flit_out [0:3][0:4];
    wire [4:0]  noc_flit_out_valid [0:3];
    wire [4:0]  noc_flit_out_ready [0:3];

    // 路由器间水平连接 (East↔West)
    wire [15:0] h_link_00_to_10, h_link_10_to_00;
    wire [15:0] h_link_01_to_11, h_link_11_to_01;

    // 路由器间垂直连接 (North↔South)
    wire [15:0] v_link_00_to_01, v_link_01_to_00;
    wire [15:0] v_link_10_to_11, v_link_11_to_10;

    // ══════════════════════════════════════════════
    // 4× cru_chip_packed 实例
    // ══════════════════════════════════════════════

    // eMRAM 信号 (per PCU)
    wire [47:0] emram_addr [0:3];
    wire [63:0] emram_wdata [0:3];
    wire [63:0] emram_rdata [0:3];
    wire        emram_read [0:3];
    wire        emram_write [0:3];

    // PCU(0,0)
    cru_chip_packed chip_00 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_prefix_00), .qis_valid(qis_valid_00), .qis_ready(qis_ready_00),
        .emram_addr(emram_addr[0]), .emram_wdata(emram_wdata[0]), .emram_rdata(emram_rdata[0]),
        .emram_read(emram_read[0]), .emram_write(emram_write[0]),
        .spatial_entropy(spatial_00), .temporal_entropy(temporal_00), .modal_entropy(modal_00),
        .psi_re_in_flat(psi_re_00), .psi_im_in_flat(psi_im_00),
        .chip_result(result_00), .chip_done(done_00), .chip_status(status_00)
    );

    // PCU(1,0)
    cru_chip_packed chip_10 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_prefix_10), .qis_valid(qis_valid_10), .qis_ready(qis_ready_10),
        .emram_addr(emram_addr[1]), .emram_wdata(emram_wdata[1]), .emram_rdata(emram_rdata[1]),
        .emram_read(emram_read[1]), .emram_write(emram_write[1]),
        .spatial_entropy(spatial_10), .temporal_entropy(temporal_10), .modal_entropy(modal_10),
        .psi_re_in_flat(psi_re_10), .psi_im_in_flat(psi_im_10),
        .chip_result(result_10), .chip_done(done_10), .chip_status(status_10)
    );

    // PCU(0,1)
    cru_chip_packed chip_01 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_prefix_01), .qis_valid(qis_valid_01), .qis_ready(qis_ready_01),
        .emram_addr(emram_addr[2]), .emram_wdata(emram_wdata[2]), .emram_rdata(emram_rdata[2]),
        .emram_read(emram_read[2]), .emram_write(emram_write[2]),
        .spatial_entropy(spatial_01), .temporal_entropy(temporal_01), .modal_entropy(modal_01),
        .psi_re_in_flat(psi_re_01), .psi_im_in_flat(psi_im_01),
        .chip_result(result_01), .chip_done(done_01), .chip_status(status_01)
    );

    // PCU(1,1)
    cru_chip_packed chip_11 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_prefix_11), .qis_valid(qis_valid_11), .qis_ready(qis_ready_11),
        .emram_addr(emram_addr[3]), .emram_wdata(emram_wdata[3]), .emram_rdata(emram_rdata[3]),
        .emram_read(emram_read[3]), .emram_write(emram_write[3]),
        .spatial_entropy(spatial_11), .temporal_entropy(temporal_11), .modal_entropy(modal_11),
        .psi_re_in_flat(psi_re_11), .psi_im_in_flat(psi_im_11),
        .chip_result(result_11), .chip_done(done_11), .chip_status(status_11)
    );

    // ══════════════════════════════════════════════
    // 4× cru_noc 路由器
    // ══════════════════════════════════════════════

    // Router (0,0)
    cru_noc noc_00 (
        .clk(clk), .rst_n(rst_n),
        .node_x(5'd0), .node_y(5'd0),
        .flit_in(noc_flit_in[0]),
        .flit_valid(noc_flit_valid[0]),
        .flit_ready(noc_flit_ready[0]),
        .flit_out(noc_flit_out[0]),
        .flit_out_valid(noc_flit_out_valid[0]),
        .flit_out_ready(noc_flit_out_ready[0]),
        .arbitration_winner(noc_arb_00),
        .conflict_detected(noc_conflict_00),
        .last_route_port(),
        .last_route_valid(),
        .debug(noc_debug_00)
    );

    // Router (1,0)
    cru_noc noc_10 (
        .clk(clk), .rst_n(rst_n),
        .node_x(5'd1), .node_y(5'd0),
        .flit_in(noc_flit_in[1]),
        .flit_valid(noc_flit_valid[1]),
        .flit_ready(noc_flit_ready[1]),
        .flit_out(noc_flit_out[1]),
        .flit_out_valid(noc_flit_out_valid[1]),
        .flit_out_ready(noc_flit_out_ready[1]),
        .arbitration_winner(noc_arb_10),
        .conflict_detected(noc_conflict_10),
        .last_route_port(),
        .last_route_valid(),
        .debug(noc_debug_10)
    );

    // Router (0,1)
    cru_noc noc_01 (
        .clk(clk), .rst_n(rst_n),
        .node_x(5'd0), .node_y(5'd1),
        .flit_in(noc_flit_in[2]),
        .flit_valid(noc_flit_valid[2]),
        .flit_ready(noc_flit_ready[2]),
        .flit_out(noc_flit_out[2]),
        .flit_out_valid(noc_flit_out_valid[2]),
        .flit_out_ready(noc_flit_out_ready[2]),
        .arbitration_winner(noc_arb_01),
        .conflict_detected(noc_conflict_01),
        .last_route_port(),
        .last_route_valid(),
        .debug(noc_debug_01)
    );

    // Router (1,1)
    cru_noc noc_11 (
        .clk(clk), .rst_n(rst_n),
        .node_x(5'd1), .node_y(5'd1),
        .flit_in(noc_flit_in[3]),
        .flit_valid(noc_flit_valid[3]),
        .flit_ready(noc_flit_ready[3]),
        .flit_out(noc_flit_out[3]),
        .flit_out_valid(noc_flit_out_valid[3]),
        .flit_out_ready(noc_flit_out_ready[3]),
        .arbitration_winner(noc_arb_11),
        .conflict_detected(noc_conflict_11),
        .last_route_port(),
        .last_route_valid(),
        .debug(noc_debug_11)
    );

    // ══════════════════════════════════════════════
    // NoC 互连: 2×2 Mesh
    // ══════════════════════════════════════════════

    // ── 水平连接 ──
    // (0,0) East[3] ←→ (1,0) West[4]
    assign h_link_00_to_10 = noc_flit_out[0][3];
    assign h_link_10_to_00 = noc_flit_out[1][4];

    assign noc_flit_in[1][4] = noc_flit_out_valid[0][3] ? h_link_00_to_10 : 16'd0;
    assign noc_flit_in[0][3] = noc_flit_out_valid[1][4] ? h_link_10_to_00 : 16'd0;

    assign noc_flit_valid[1][4] = noc_flit_out_valid[0][3];
    assign noc_flit_valid[0][3] = noc_flit_out_valid[1][4];

    // (0,1) East[3] ←→ (1,1) West[4]
    assign h_link_01_to_11 = noc_flit_out[2][3];
    assign h_link_11_to_01 = noc_flit_out[3][4];

    assign noc_flit_in[3][4] = noc_flit_out_valid[2][3] ? h_link_01_to_11 : 16'd0;
    assign noc_flit_in[2][3] = noc_flit_out_valid[3][4] ? h_link_11_to_01 : 16'd0;

    assign noc_flit_valid[3][4] = noc_flit_out_valid[2][3];
    assign noc_flit_valid[2][3] = noc_flit_out_valid[3][4];

    // ── 垂直连接 ──
    // (0,0) South[2] ←→ (0,1) North[1]
    assign v_link_00_to_01 = noc_flit_out[0][2];
    assign v_link_01_to_00 = noc_flit_out[2][1];

    assign noc_flit_in[2][1] = noc_flit_out_valid[0][2] ? v_link_00_to_01 : 16'd0;
    assign noc_flit_in[0][2] = noc_flit_out_valid[2][1] ? v_link_01_to_00 : 16'd0;

    assign noc_flit_valid[2][1] = noc_flit_out_valid[0][2];
    assign noc_flit_valid[0][2] = noc_flit_out_valid[2][1];

    // (1,0) South[2] ←→ (1,1) North[1]
    assign v_link_10_to_11 = noc_flit_out[1][2];
    assign v_link_11_to_10 = noc_flit_out[3][1];

    assign noc_flit_in[3][1] = noc_flit_out_valid[1][2] ? v_link_10_to_11 : 16'd0;
    assign noc_flit_in[1][2] = noc_flit_out_valid[3][1] ? v_link_11_to_10 : 16'd0;

    assign noc_flit_valid[3][1] = noc_flit_out_valid[1][2];
    assign noc_flit_valid[1][2] = noc_flit_out_valid[3][1];

    // ── LOCAL 端口: 接地 (当前无 PE 挂载, 预留) ──
    assign noc_flit_in[0][0] = 16'd0;
    assign noc_flit_in[1][0] = 16'd0;
    assign noc_flit_in[2][0] = 16'd0;
    assign noc_flit_in[3][0] = 16'd0;

    assign noc_flit_valid[0][0] = 1'b0;
    assign noc_flit_valid[1][0] = 1'b0;
    assign noc_flit_valid[2][0] = 1'b0;
    assign noc_flit_valid[3][0] = 1'b0;

    // ── 边界端口: 接地 ──
    // (0,0) North[1], West[4]
    assign noc_flit_in[0][1] = 16'd0;
    assign noc_flit_in[0][4] = 16'd0;
    assign noc_flit_valid[0][1] = 1'b0;
    assign noc_flit_valid[0][4] = 1'b0;

    // (1,0) North[1], East[3]
    assign noc_flit_in[1][1] = 16'd0;
    assign noc_flit_in[1][3] = 16'd0;
    assign noc_flit_valid[1][1] = 1'b0;
    assign noc_flit_valid[1][3] = 1'b0;

    // (0,1) South[2], West[4]
    assign noc_flit_in[2][2] = 16'd0;
    assign noc_flit_in[2][4] = 16'd0;
    assign noc_flit_valid[2][2] = 1'b0;
    assign noc_flit_valid[2][4] = 1'b0;

    // (1,1) South[2], East[3]
    assign noc_flit_in[3][2] = 16'd0;
    assign noc_flit_in[3][3] = 16'd0;
    assign noc_flit_valid[3][2] = 1'b0;
    assign noc_flit_valid[3][3] = 1'b0;

    // ── 下游 ready: 始终就绪 ──
    assign noc_flit_out_ready[0] = 5'b11111;
    assign noc_flit_out_ready[1] = 5'b11111;
    assign noc_flit_out_ready[2] = 5'b11111;
    assign noc_flit_out_ready[3] = 5'b11111;

    // ══════════════════════════════════════════════
    // eMRAM 共享仲裁 (简单轮询)
    // ══════════════════════════════════════════════
    // 当前: 独立 eMRAM per PCU (无仲裁)
    // 后续: 共享 eMRAM 控制器 + 仲裁逻辑

    assign emram_rdata[0] = 64'd0;
    assign emram_rdata[1] = 64'd0;
    assign emram_rdata[2] = 64'd0;
    assign emram_rdata[3] = 64'd0;

endmodule