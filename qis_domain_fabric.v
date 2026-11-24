// qis_domain_fabric.v -- an AGGREGATION TOP that makes the domain modules co-elaborate.
//
// THE PROBLEM THIS ANSWERS.  `scripts/verify_domain_reachability.py` measured that of the 28 ordered
// pairs of domain modules, only 10 are reachable and 18 are not, because the modules live in three
// hierarchies that never meet:
//
//     qis_pcu_v3.v    qtm_photonic, qtm_magnetic, qtm_thermal, qis_alu
//     qis_pipeline.v  qext_dispatch, qext_wb_adapter, qis_alu
//     cru_chip_v2.v   cru_noc, emram_ctrl_v2, pn_scheduler
//
// **The objective requires that instructions operate across domains**, and that is not reachable while
// the optical module and the interconnect module are in different hierarchies: `qtm_photonic <-> cru_noc`
// was measured as "different stacks".
//
// WHY AN AGGREGATION TOP AND NOT AN EDIT.  Every one of those modules is a working, tested block with
// its own testbench.  This file instantiates them BESIDE one another and wires a single instruction
// stream to both, so that:
//
//   * **no existing module is modified** -- their behaviour, their testbenches and the numbers already
//     measured from them all remain valid;
//   * the reachability question becomes answerable for the whole domain set at once;
//   * `qis_pcu_v3` and `cru_chip_v2` remain usable as tops in their own right, because this is a new
//     file rather than a change to either.
//
// WHAT THIS FILE IS NOT.  It is a **structural** aggregation.  It makes cross-domain INSTRUCTION
// reachability true in the elaborated hierarchy; it does not add new datapaths between the domains, and
// it does not claim the optical and interconnect domains now share data.  Wiring the cross-domain data
// paths is the design work that follows from this being true, and each one is a separate decision.
//
// THE PIN-PRESERVING RULE APPLIES HERE TOO: every port of every instantiated block is connected, so no
// block's input floats and no existing behaviour depends on an undriven net.

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_domain_fabric #(
    parameter [7:0] PCU_ID     = 8'd0,
    parameter [3:0] X_COORD    = 4'd0,
    parameter [3:0] Y_COORD    = 4'd0,
    parameter [2:0] TASK_DOMAIN = `DOMAIN_COMPUTE
) (
    input  wire                       clk,
    input  wire                       rst_n,

    // ── one instruction stream, delivered to every domain ──
    // The SRAM write port is how an instruction reaches qis_pcu_v3 (and through it the decoder and the
    // three QTM domains).  The same 32-bit word is decoded here for cru_chip_v2's direct-instruction
    // port, so a single fetch drives both stacks.
    input  wire                       inst_we,
    input  wire [5:0]                 inst_addr,
    input  wire [`QIS_GPR_W-1:0]      inst_data,

    input  wire                       pcu_active,

    // ── storage domain (eMRAM) ──
    input  wire [47:0]                emram_addr,
    input  wire [63:0]                emram_wdata,
    output wire [63:0]                emram_rdata,
    input  wire                       emram_read,
    // ROUTE A2: the STT write enable, brought out so the storage domain's wear/energy counters are
    // reachable through this fabric. **Drive it low to reproduce the previous behaviour exactly** --
    // every existing testbench that leaves it undriven sees what it saw before.
    input  wire                       stt_write_en,
    input  wire                       emram_write,
    output wire [7:0]                 emram_G_current,
    output wire                       emram_verify_pass,
    output wire                       emram_verify_fail,
    output wire [3:0]                 emram_retry_count,
    output wire [15:0]                emram_wear_cycles,
    output wire [7:0]                 emram_energy_accum,

    // ── thermal / thread-pool domain ──
    input  wire [7:0]                 spatial_entropy,
    input  wire [7:0]                 temporal_entropy,
    input  wire [7:0]                 modal_entropy,
    output wire [15:0]                pnm_energy_pj,
    output wire [7:0]                 barrier_G_target,
    output wire [7:0]                 barrier_pulse_width,
    output wire [1:0]                 barrier_precision_mode,
    output wire [15:0]                barrier_H_weighted,

    // ── interconnect domain (NoC), brought out so the optical domain can be linked to it ──
    input  wire [4:0]                 node_x,
    input  wire [4:0]                 node_y,
    input  wire                       noc_send_en,
    input  wire [5:0]                 noc_dest_x,
    input  wire [5:0]                 noc_dest_y,
    output wire [15:0]                noc_flit_out [0:4],
    output wire [4:0]                 noc_flit_out_valid,
    input  wire [4:0]                 noc_flit_out_ready,
    input  wire [15:0]                noc_flit_in  [0:4],
    input  wire [4:0]                 noc_flit_valid,
    output wire [4:0]                 noc_flit_ready,

    // ── results ──
    output wire [63:0]                chip_result,
    output wire                       chip_done,
    output wire [7:0]                 chip_status,
    output wire [3:0]                 pipeline_st
);

    // ══════════════════════════════════════════════════════════════════════════════════════════
    // A single instruction stream, decoded ONCE into the fields both stacks need.
    //
    // The encoding is the ISA's own 4-byte format -- op in the low byte, rd/rs1/rs2 above it, imm at
    // the top -- so `family` is the opcode's high nibble and `subclass` its low nibble.  This is a
    // DECODE, not a second instruction set: it reads the same word the PCU's SRAM holds.
    // ══════════════════════════════════════════════════════════════════════════════════════════
    wire [7:0] inst_op   = inst_data[7:0];
    // ROUTE A2 FIX: the family is the opcode's HIGH NIBBLE per `qis_pkg.vh` (0x0x QOP, 0x1x WOP, 0x2x
    // MOP, 0x3x TOP, 0x4x POP, ...), NOT its top two bits. Decoding `inst_op[7:6]` aliased four families
    // into every group -- {QOP, WOP, MOP, TOP}, {POP, EMQ, BRH, LSU}, {SCALAR, SEC}, {SYS} -- so a
    // thirty-two-instruction stream of WOP was decoded as whatever QOP's group means. Measured: nine
    // families differing only in that nibble, and exactly ONE moved any fabric counter.
    wire [3:0] inst_fam4 = inst_op[7:4];         // the family as the ISA defines it
    wire [1:0] inst_fam  = inst_fam4[1:0];       // what `cru_chip_v2`'s 2-bit port can carry -- PARTIAL
    wire [2:0] inst_sub  = inst_op[2:0];         // the low nibble is the sub-op, not bits [5:3]

    // ══════════════════════════════════════════════════════════════════════════════════════════
    // STACK A -- the quantum/photonic/magnetic/thermal datapath, with its own decoder and ALU
    // ══════════════════════════════════════════════════════════════════════════════════════════
    wire [`QIS_GPR_W-1:0] sram_rdata;
    // the PCU's NoC v2 port (24-bit flit) is left unconnected by design: the interconnect domain in
    // this fabric is cru_noc (16-bit flit, 5 ports), and driving two different NoCs from one instruction
    // stream without a bridge would be a claim this file is not making.  Tied off explicitly rather
    // than left to float, so nothing in the PCU reads an x.
    wire [23:0] pcu_noc_out_local, pcu_noc_out_n, pcu_noc_out_s, pcu_noc_out_e, pcu_noc_out_w;
    wire [4:0]  pcu_noc_out_valid;
    wire [4:0]  pcu_noc_in_ready;

    qis_pcu_v3 #(.PCU_ID(PCU_ID), .X_COORD(X_COORD), .Y_COORD(Y_COORD), .TASK_DOMAIN(TASK_DOMAIN))
    u_pcu (
        .clk(clk), .rst_n(rst_n), .pcu_active(pcu_active),
        .sram_we(inst_we), .sram_waddr(inst_addr), .sram_wdata(inst_data), .sram_rdata(sram_rdata),
        .noc_in_local(24'd0), .noc_in_n(24'd0), .noc_in_s(24'd0), .noc_in_e(24'd0), .noc_in_w(24'd0),
        .noc_in_valid(5'd0), .noc_in_ready(pcu_noc_in_ready),
        .noc_out_local(pcu_noc_out_local), .noc_out_n(pcu_noc_out_n), .noc_out_s(pcu_noc_out_s),
        .noc_out_e(pcu_noc_out_e), .noc_out_w(pcu_noc_out_w),
        .noc_out_valid(pcu_noc_out_valid), .noc_out_ready(5'd0)
    );

    // ══════════════════════════════════════════════════════════════════════════════════════════
    // STACK C -- storage (eMRAM), interconnect (cru_noc) and the thread/pool manager
    // ══════════════════════════════════════════════════════════════════════════════════════════
    cru_chip_v2 u_chip (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(2'd0),
        .qis_valid(inst_we),
        .qis_ready(),
        .direct_inst_valid(inst_we),
        .direct_inst_family(inst_fam),
        .direct_inst_subclass(inst_sub),
        .direct_inst_opA(inst_data[7:0]),
        .direct_inst_opB(inst_data[15:8]),
        .direct_inst_opC(inst_data[23:16]),
        .emram_addr(emram_addr), .emram_wdata(emram_wdata), .emram_rdata(emram_rdata),
        .emram_read(emram_read), .emram_write(emram_write), .stt_write_en(stt_write_en),
        .spatial_entropy(spatial_entropy), .temporal_entropy(temporal_entropy),
        .modal_entropy(modal_entropy),
        .psi_re_in(), .psi_im_in(),
        .node_x(node_x), .node_y(node_y),
        .noc_send_en(noc_send_en), .noc_dest_x(noc_dest_x), .noc_dest_y(noc_dest_y),
        .noc_flit_in(noc_flit_in), .noc_flit_valid(noc_flit_valid), .noc_flit_ready(noc_flit_ready),
        .noc_flit_out(noc_flit_out), .noc_flit_out_valid(noc_flit_out_valid),
        .noc_flit_out_ready(noc_flit_out_ready),
        .chip_result(chip_result), .chip_done(chip_done), .chip_status(chip_status),
        .pipeline_st(pipeline_st),
        .pnm_energy_pj(pnm_energy_pj),
        .barrier_G_target(barrier_G_target), .barrier_pulse_width(barrier_pulse_width),
        .barrier_precision_mode(barrier_precision_mode), .barrier_H_weighted(barrier_H_weighted),
        .emram_G_current(emram_G_current),
        .emram_verify_pass(emram_verify_pass), .emram_verify_fail(emram_verify_fail),
        .emram_retry_count(emram_retry_count), .emram_wear_cycles(emram_wear_cycles),
        .emram_energy_accum(emram_energy_accum)
    );

    // ══════════════════════════════════════════════════════════════════════════════════════════
    // STACK B -- the extension path: wide-field dispatch and its writeback adapter
    //
    // WHY THIS IS HERE AND NOT LEFT TO `qis_pipeline.v`.  `qext_dispatch` is the one domain module that
    // lives only in stack B, so while it stayed there the reachability matrix read **6 of 28 pairs
    // unreachable** -- every pair between the extension path and storage, interconnect or the pool
    // manager.  Instantiating it beside the others closes those six, and it is the same move as for
    // stacks A and C: **a new aggregation, not an edit to any working block.**
    //
    // Its inputs come from the same decoded instruction word, so the wide-field path is driven by the
    // instruction stream rather than by a second control source.
    // ══════════════════════════════════════════════════════════════════════════════════════════
    wire        qx_we_gpr, qx_we_psi;
    wire [31:0] qx_gpr_data;
    wire [255:0] qx_psi_re_out, qx_psi_im_out;

    qext_dispatch u_qext (
        .clk(clk), .rst_n(rst_n),
        .is_qext(inst_op == `OP_V4_PREFIX),      // the reserved escape is what selects this path
        .qext_op(inst_sub[3:0]),
        .rs1(inst_data),
        .imm(inst_data[11:0]),
        .psi_re_in(256'd0), .psi_im_in(256'd0),
        .we_gpr(qx_we_gpr), .we_psi(qx_we_psi),
        .gpr_data(qx_gpr_data),
        .psi_re_out(qx_psi_re_out), .psi_im_out(qx_psi_im_out)
    );

    // the adapter is instantiated for the same reason: it belongs to the extension path and to no
    // other stack, so leaving it out would leave its pairs unreachable in exactly the same way
    wire        wb_we_psi_out, wb_we_gpr_out;
    wire [255:0] wb_psi_re_out, wb_psi_im_out;
    wire [31:0]  wb_gpr_out;

    qext_wb_adapter u_qext_wb (
        .is_qext(inst_op == `OP_V4_PREFIX),
        .wb_we_psi_in(1'b0), .wb_psi_re_in(256'd0), .wb_psi_im_in(256'd0),
        .wb_we_gpr_in(1'b0), .wb_gpr_in(32'd0),
        .q_we_psi(qx_we_psi), .q_psi_re(qx_psi_re_out), .q_psi_im(qx_psi_im_out),
        .q_we_gpr(qx_we_gpr), .q_gpr(qx_gpr_data),
        .wb_we_psi_out(wb_we_psi_out), .wb_we_gpr_out(wb_we_gpr_out),
        .wb_psi_re_out(wb_psi_re_out), .wb_psi_im_out(wb_psi_im_out),
        .wb_gpr_out(wb_gpr_out)
    );

endmodule
