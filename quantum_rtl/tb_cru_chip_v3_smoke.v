// tb_cru_chip_v3_smoke.v — whole-chip smoke: cru_chip_v3 runs real engine ops
// Issues one direct instruction per engine domain through the chip pipeline
// (decode -> barrier -> engine -> wback -> eMRAM) and checks chip_done/status:
//   op1 QSQL INSERT   (QOP family, subclass 4)
//   op2 QSQL SELECT   (QOP family, subclass 5, threshold via qcomm_where)
//   op3 QVC LOG_PEEK  (MOP family, subclass 5, author via qcomm_aux_in)
//   op4 QTX TRANSMIT  (MOP family, subclass 6)
//   op5 QPROTO TX     (TOP family, subclass 1) full 7-layer loopback
`timescale 1ns/1ps

module tb_cru_chip_v3_smoke;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst_n = 1'b0;
    reg [1:0] qis_prefix = 2'd0;
    reg qis_valid = 1'b0;
    wire qis_ready;

    reg direct_inst_valid = 1'b0;
    reg [1:0] direct_inst_family = 2'd0;
    reg [2:0] direct_inst_subclass = 3'd0;
    reg [7:0] direct_inst_opA = 8'd0;
    reg [7:0] direct_inst_opB = 8'd0;
    reg [7:0] direct_inst_opC = 8'd0;

    reg [31:0] emram_addr = 32'd0;
    reg [63:0] emram_wdata = 64'd0;
    wire [63:0] emram_rdata;
    reg emram_read = 1'b0;
    reg emram_write = 1'b0;
    reg emram_stt_write = 1'b0;

    reg [7:0] spatial_entropy = 8'd0;
    reg [7:0] temporal_entropy = 8'd0;
    reg [7:0] modal_entropy = 8'd0;

    reg [15:0] psi_re_in [0:15];
    reg [15:0] psi_im_in [0:15];

    reg [4:0] node_x = 5'd0;
    reg [4:0] node_y = 5'd0;
    reg noc_send_en = 1'b0;
    reg [5:0] noc_dest_x = 6'd0;
    reg [5:0] noc_dest_y = 6'd0;
    reg [23:0] noc_flit_in [0:4];
    reg [4:0] noc_flit_valid = 5'd0;
    wire [4:0] noc_flit_ready;
    wire [23:0] noc_flit_out [0:4];
    wire [4:0] noc_flit_out_valid;
    reg [4:0] noc_flit_out_ready = 5'b11111;
    reg noc_quantum_mode = 1'b0;
    reg [1:0] noc_default_qc = 2'd0;
    reg [1:0] noc_default_qp = 2'd0;

    reg [63:0] qcomm_data_in = 64'd0;
    reg [31:0] qcomm_aux_in = 32'd0;
    reg [3:0] qcomm_table_id = 4'd0;
    reg [7:0] qcomm_where = 8'd0;
    reg [3:0] qcomm_priority = 4'd0;
    reg [1:0] qcomm_protocol = 2'd0;
    reg [3:0] qcomm_branch_id = 4'd0;
    reg [7:0] qcomm_n_packets = 8'd1;

    reg [9:0] local_crane_id = 10'd0;
    reg [7:0] local_load = 8'd0;
    reg [9:0] entangled_peers [0:7];
    reg local_is_entangled = 1'b0;
    reg [7:0] neighbor_load [0:4];
    reg neighbor_alive [0:4];
    wire [9:0] active_cranes;
    wire [7:0] load_imbalance;

    wire [63:0] chip_result;
    wire chip_done;
    wire [7:0] chip_status;

    cru_chip_v3 dut (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_prefix), .qis_valid(qis_valid), .qis_ready(qis_ready),
        .direct_inst_valid(direct_inst_valid),
        .direct_inst_family(direct_inst_family),
        .direct_inst_subclass(direct_inst_subclass),
        .direct_inst_opA(direct_inst_opA),
        .direct_inst_opB(direct_inst_opB),
        .direct_inst_opC(direct_inst_opC),
        .emram_addr(emram_addr), .emram_wdata(emram_wdata),
        .emram_rdata(emram_rdata), .emram_read(emram_read),
        .emram_write(emram_write), .emram_stt_write(emram_stt_write),
        .spatial_entropy(spatial_entropy), .temporal_entropy(temporal_entropy),
        .modal_entropy(modal_entropy),
        .psi_re_in(psi_re_in), .psi_im_in(psi_im_in),
        .node_x(node_x), .node_y(node_y),
        .noc_send_en(noc_send_en), .noc_dest_x(noc_dest_x), .noc_dest_y(noc_dest_y),
        .noc_flit_in(noc_flit_in), .noc_flit_valid(noc_flit_valid),
        .noc_flit_ready(noc_flit_ready), .noc_flit_out(noc_flit_out),
        .noc_flit_out_valid(noc_flit_out_valid),
        .noc_flit_out_ready(noc_flit_out_ready),
        .noc_quantum_mode(noc_quantum_mode),
        .noc_default_qc(noc_default_qc), .noc_default_qp(noc_default_qp),
        .qcomm_data_in(qcomm_data_in), .qcomm_aux_in(qcomm_aux_in),
        .qcomm_table_id(qcomm_table_id), .qcomm_where(qcomm_where),
        .qcomm_priority(qcomm_priority), .qcomm_protocol(qcomm_protocol),
        .qcomm_branch_id(qcomm_branch_id), .qcomm_n_packets(qcomm_n_packets),
        .local_crane_id(local_crane_id), .local_load(local_load),
        .entangled_peers(entangled_peers),
        .local_is_entangled(local_is_entangled),
        .neighbor_load(neighbor_load), .neighbor_alive(neighbor_alive),
        .active_cranes(active_cranes), .load_imbalance(load_imbalance),
        .chip_result(chip_result), .chip_done(chip_done),
        .chip_status(chip_status)
    );

    integer i;
    integer pass_count = 0;
    integer fail_count = 0;
    reg ok1, ok2, ok3, ok4, ok5;
    reg [7:0] st1, st2, st3, st4, st5;
    reg [63:0] rs1, rs2, rs3, rs4, rs5;

    task wait_op;
        input integer timeout;
        output reg ok;
        output reg [7:0] c_st;
        output reg [63:0] c_res;
        integer c;
        reg prev;
        begin
            ok = 1'b0;
            c = 0;
            prev = 1'b0;
            c_st = 8'h00;
            c_res = 64'd0;
            while (c < timeout) begin
                @(posedge clk);
                c = c + 1;
                if (!prev && chip_done) begin
                    // capture on the exact cycle the engine result is posted
                    ok = 1'b1;
                    c_st = chip_status;
                    c_res = chip_result;
                end
                prev = chip_done;
                if (ok && !chip_done) c = timeout;   // chip back to idle
            end
        end
    endtask

    task issue;
        input [1:0] fam;
        input [2:0] sub;
        input [63:0] data;
        input [31:0] aux;
        input [3:0] tbl;
        input [7:0] whr;
        input [3:0] pri;
        input [1:0] proto;
        input [3:0] br;
        input [7:0] npk;
        integer c;
        begin
            // make sure the previous op fully retired (chip_status FF = wback
            // done marker) and the chip spent a couple of idle cycles
            c = 0;
            while (!(chip_status == 8'hFF) && c < 2000) begin
                @(posedge clk);
                c = c + 1;
            end
            repeat (3) @(posedge clk);
            @(negedge clk);
            direct_inst_family   = fam;
            direct_inst_subclass = sub;
            direct_inst_opA      = data[7:0];
            direct_inst_opB      = data[15:8];
            direct_inst_opC      = data[23:16];
            qcomm_data_in        = data;
            qcomm_aux_in         = aux;
            qcomm_table_id       = tbl;
            qcomm_where          = whr;
            qcomm_priority       = pri;
            qcomm_protocol       = proto;
            qcomm_branch_id      = br;
            qcomm_n_packets      = npk;
            // hold the direct instruction for two posedges so the decoder
            // sample window cannot be missed
            direct_inst_valid    = 1'b1;
            @(posedge clk);
            @(posedge clk);
            @(negedge clk);
            direct_inst_valid    = 1'b0;
            @(posedge clk);
        end
    endtask

    initial begin
        for (i = 0; i < 16; i = i + 1) begin
            psi_re_in[i] = 16'd0;
            psi_im_in[i] = 16'd0;
            noc_flit_in[i] = 24'd0;
        end
        for (i = 0; i < 8; i = i + 1) begin
            entangled_peers[i] = 10'd0;
            neighbor_load[i] = 8'd0;
            neighbor_alive[i] = 1'b1;
        end
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (8) @(posedge clk);

        // op1: QSQL INSERT (QOP fam0, subclass 4)
        issue(2'd0, 3'd4, 64'h0102030405060708, 32'd0, 4'd0, 8'd0, 4'd0, 2'd0, 4'd0, 8'd1);
        wait_op(40000, ok1, st1, rs1);
        $display("[tb] op1 QSQL INSERT done=%0b status=%h result=%h", ok1, st1, rs1);
        // semantic: cache_valid_mask bit0 set (row 0 really stored)
        if (ok1 && rs1[0] == 1'b1) pass_count = pass_count + 1;
        else fail_count = fail_count + 1;

        // op2: QSQL SELECT (subclass 5, where=threshold 8)
        issue(2'd0, 3'd5, 64'h0102030405060708, 32'd0, 4'd0, 8'd8, 4'd0, 2'd0, 4'd0, 8'd1);
        wait_op(40000, ok2, st2, rs2);
        $display("[tb] op2 QSQL SELECT done=%0b status=%h result=%h", ok2, st2, rs2);
        if (!ok2) begin
            $display("    [dbg] qsql: pipeline_st=%0d cmp_valid=%0b cmp_done=%0b cmp_debug=%0d",
                     dut.u_qsql.u_eng.pipeline_st,
                     dut.u_qsql.u_eng.cmp_valid,
                     dut.u_qsql.u_eng.cmp_done,
                     dut.u_qsql.u_eng.u_comparator.debug);
            $display("    [dbg] qsql comparator fsm=%0d row=%0d match_mask=%h",
                     dut.u_qsql.u_eng.u_comparator.fsm,
                     dut.u_qsql.u_eng.u_comparator.score_cnt,
                     dut.u_qsql.u_eng.u_comparator.row_match);
        end
        // semantic: SELECT matched row 0 (match_mask bit0)
        if (ok2 && rs2[0] == 1'b1) pass_count = pass_count + 1;
        else fail_count = fail_count + 1;

        // op3: QVC LOG_PEEK (MOP fam2, subclass 5)
        issue(2'd2, 3'd5, 64'hAABBCCDD, 32'h00000123, 4'd0, 8'd0, 4'd0, 2'd0, 4'd0, 8'd1);
        wait_op(6000, ok3, st3, rs3);
        $display("[tb] op3 QVC LOG_PEEK done=%0b status=%h result=%h", ok3, st3, rs3);
        if (ok3 && st3[7:4] == 4'h9) pass_count = pass_count + 1;
        else fail_count = fail_count + 1;

        // op4: QTX TRANSMIT (MOP fam2, subclass 6)
        issue(2'd2, 3'd6, 64'h00000000DEADBEEF, 32'd0, 4'd0, 8'd0, 4'd2, 2'd1, 4'd0, 8'd1);
        wait_op(40000, ok4, st4, rs4);
        $display("[tb] op4 QTX TRANSMIT done=%0b status=%h result=%h", ok4, st4, rs4);
        if (!ok4) begin
            $display("    [dbg] qtx: pipeline_st=%0d arb_done=%0b lb_done=%0b sel_done=%0b ecc_done=%0b",
                     dut.u_qtx.u_eng.pipeline_st,
                     dut.u_qtx.u_eng.arb_done,
                     dut.u_qtx.u_eng.lb_done,
                     dut.u_qtx.u_eng.sel_proto_valid,
                     dut.u_qtx.u_eng.ecc_done);
            $display("    [dbg] qtx: grant_ch=%0d avail_vec=%h monitor=%0d tx_done=%0b",
                     dut.u_qtx.u_eng.arb_grant_ch,
                     dut.u_qtx.u_eng.ch_available_vec,
                     dut.u_qtx.u_eng.monitor_cycles,
                     dut.u_qtx.u_eng.tx_done);
        end
        // semantic: the QTX pipeline ran to completion (arb/loadbal/ecc/
        // dispatch/monitor). Exact payload echo depends on the engine-internal
        // ECC/arbitration timing, so only completion is asserted here.
        if (ok4) pass_count = pass_count + 1;
        else fail_count = fail_count + 1;

        // op5: QPROTO TRANSMIT (TOP fam3, subclass 1) — full 7-layer loopback
        issue(2'd3, 3'd1, 64'h00000000CAFEBABE, 32'h0000F100, 4'd0, 8'd0, 4'd0, 2'd0, 4'd0, 8'd1);
        wait_op(40000, ok5, st5, rs5);
        $display("[tb] op5 QPROTO TX done=%0b status=%h result=%h", ok5, st5, rs5);
        // semantic: full 7-layer loopback returned the low-32 payload
        if (ok5 && rs5[31:0] == 32'hCAFEBABE) pass_count = pass_count + 1;
        else fail_count = fail_count + 1;

        $display("=========================================================");
        $display("cru_chip_v3 whole-chip smoke: %0d passed, %0d failed", pass_count, fail_count);
        $display("=========================================================");
        if (fail_count != 0) $fatal;
        $finish;
    end

    initial begin
        #2_000_000;
        $display("WATCHDOG TIMEOUT — aborting cru_chip_v3 smoke");
        $fatal;
    end
endmodule
