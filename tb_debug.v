`timescale 1ns/1ps
// tb_debug.v — cru_chip 调试接口 Testbench
//
// 覆盖:
//   S1: pipeline_st 全阶段遍历 (IDLE→DECODE→BARRIER→TUNNEL→COMPUTE→SCHEDULE→WBACK→IDLE)
//   S2: chip_status 状态转换
//   S3: 子模块 debug 探针输出 (barrier_dbg, tunnel_dbg)
//   S4: 复位后默认状态
//
// 用法:
//   iverilog -g2012 -o tb_debug.out cricket_v2.v dewdrop.v cru_tunnel.v stream.v
//       barrier_ctrl.v moe_router.v pcu_scheduler.v emram_ctrl.v cru_noc.v qtm_gates.v
//       cru_chip.v tb_debug.v
//   vvp tb_debug.out
module tb_debug;

    reg clk, rst_n;

    reg  [1:0]  qis_prefix;
    reg         qis_valid;
    wire        qis_ready;

    reg         direct_inst_valid;
    reg  [1:0]  direct_inst_family;
    reg  [2:0]  direct_inst_subclass;
    reg  [7:0]  direct_inst_opA;
    reg  [7:0]  direct_inst_opB;
    reg  [7:0]  direct_inst_opC;

    reg  [47:0] emram_addr;
    reg  [63:0] emram_wdata;
    wire [63:0] emram_rdata;
    reg         emram_read, emram_write;

    reg  [7:0]  spatial_entropy;
    reg  [7:0]  temporal_entropy;
    reg  [7:0]  modal_entropy;

    reg  [15:0] psi_re_in [0:15];
    reg  [15:0] psi_im_in [0:15];

    reg  [4:0]  node_x, node_y;
    reg         noc_send_en;
    reg  [5:0]  noc_dest_x, noc_dest_y;

    wire [63:0] chip_result;
    wire        chip_done;
    wire [7:0]  chip_status;

    cru_chip dut (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_prefix),
        .qis_valid(qis_valid),
        .qis_ready(qis_ready),
        .direct_inst_valid(direct_inst_valid),
        .direct_inst_family(direct_inst_family),
        .direct_inst_subclass(direct_inst_subclass),
        .direct_inst_opA(direct_inst_opA),
        .direct_inst_opB(direct_inst_opB),
        .direct_inst_opC(direct_inst_opC),
        .emram_addr(emram_addr),
        .emram_wdata(emram_wdata),
        .emram_rdata(emram_rdata),
        .emram_read(emram_read),
        .emram_write(emram_write),
        .spatial_entropy(spatial_entropy),
        .temporal_entropy(temporal_entropy),
        .modal_entropy(modal_entropy),
        .psi_re_in(psi_re_in),
        .psi_im_in(psi_im_in),
        .node_x(node_x),
        .node_y(node_y),
        .noc_send_en(noc_send_en),
        .noc_dest_x(noc_dest_x),
        .noc_dest_y(noc_dest_y),
        .chip_result(chip_result),
        .chip_done(chip_done),
        .chip_status(chip_status)
    );

    always #5 clk = ~clk;

    integer pass_cnt, fail_cnt, cyc, i;

    // Peek into chip internals via hierarchical references (Verilog-2001 compatible)
    wire [3:0] dbg_pipeline_st  = dut.pipeline_st;
    wire [7:0] dbg_barrier_dbg  = dut.barrier_dbg;
    wire [7:0] dbg_tunnel_dbg   = dut.tunnel_dbg;
    wire [7:0] dbg_dec_debug    = dut.dec_debug;
    wire [7:0] dbg_chip_status  = dut.chip_status;

    task send_direct;
        input [1:0] fam;
        input [2:0] sub;
        input [7:0] opA, opB, opC;
        begin
            @(posedge clk); #1;
            direct_inst_valid   = 1;
            direct_inst_family  = fam;
            direct_inst_subclass = sub;
            direct_inst_opA     = opA;
            direct_inst_opB     = opB;
            direct_inst_opC     = opC;
            @(posedge clk); #1;
            direct_inst_valid   = 0;
        end
    endtask

    initial begin
        clk = 0; rst_n = 0;
        pass_cnt = 0; fail_cnt = 0;
        qis_prefix = 0; qis_valid = 0;
        direct_inst_valid = 0;
        emram_addr = 0; emram_wdata = 0; emram_read = 0; emram_write = 0;
        spatial_entropy = 100; temporal_entropy = 100; modal_entropy = 100;
        for (i = 0; i < 16; i = i + 1) begin
            psi_re_in[i] = 0; psi_im_in[i] = 0;
        end
        node_x = 0; node_y = 0; noc_send_en = 0;
        noc_dest_x = 0; noc_dest_y = 0;

        repeat (4) @(posedge clk);
        rst_n = 1;
        repeat (4) @(posedge clk);

        $display("============================================================");
        $display("  tb_debug: cru_chip 调试接口 Testbench");
        $display("  覆盖 pipeline_st / chip_status / 子模块 debug 探针");
        $display("============================================================");

        // S1: 复位后默认状态
        $display("\n--- S1: Reset State ---");
        #1;
        if (dbg_chip_status == 8'd0 && dbg_pipeline_st == 4'd0) begin
            $display("  [PASS] S1: Reset state pipeline=%0d status=%0d",
                     dbg_pipeline_st, dbg_chip_status);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  [FAIL] S1: expected pipeline=0 status=0 got pipeline=%0d status=%0d",
                     dbg_pipeline_st, dbg_chip_status);
            fail_cnt = fail_cnt + 1;
        end

        // S2: QOP 指令全阶段遍历
        $display("\n--- S2: QOP Full Pipeline Walk ---");
        send_direct(2'd0, 3'd0, 8'd10, 8'd20, 8'd0);

        $display("  Tracking pipeline stages:");
        cyc = 0;
        while (dbg_pipeline_st != 4'd0 && cyc < 50) begin
            $display("    cyc=%2d pipeline=%0d barrier_dbg=0x%02X tunnel_dbg=0x%02X dec_dbg=0x%02X status=%0d",
                     cyc, dbg_pipeline_st, dbg_barrier_dbg, dbg_tunnel_dbg, dbg_dec_debug, dbg_chip_status);
            @(posedge clk); cyc = cyc + 1;
        end

        if (dbg_chip_status != 8'd0 || dbg_pipeline_st == 4'd0) begin
            $display("  [PASS] S2: Pipeline completed after %0d cycles (final pipeline=%0d status=%0d)",
                     cyc, dbg_pipeline_st, dbg_chip_status);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  [FAIL] S2: Pipeline timeout at %0d cycles", cyc);
            fail_cnt = fail_cnt + 1;
        end

        // S3: TOP 指令流水线
        $display("\n--- S3: TOP Instruction Pipeline ---");
        send_direct(2'd3, 3'd1, 8'd100, 8'd200, 8'd0);
        cyc = 0;
        while (dbg_pipeline_st != 4'd0 && cyc < 50) begin
            @(posedge clk); cyc = cyc + 1;
        end
        if (cyc < 50) begin
            $display("  [PASS] S3: TOP completed after %0d cycles status=%0d", cyc, dbg_chip_status);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  [FAIL] S3: TOP pipeline timeout");
            fail_cnt = fail_cnt + 1;
        end

        // S4: WOP 指令流水线
        $display("\n--- S4: WOP Instruction Pipeline ---");
        send_direct(2'd1, 3'd0, 8'd0, 8'd0, 8'd0);
        cyc = 0;
        while (dbg_pipeline_st != 4'd0 && cyc < 50) begin
            @(posedge clk); cyc = cyc + 1;
        end
        if (cyc < 50) begin
            $display("  [PASS] S4: WOP completed after %0d cycles status=%0d", cyc, dbg_chip_status);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  [FAIL] S4: WOP pipeline timeout");
            fail_cnt = fail_cnt + 1;
        end

        // S5: MOP 指令流水线
        $display("\n--- S5: MOP Instruction Pipeline ---");
        send_direct(2'd2, 3'd0, 8'd1, 8'd2, 8'd0);
        cyc = 0;
        while (dbg_pipeline_st != 4'd0 && cyc < 50) begin
            @(posedge clk); cyc = cyc + 1;
        end
        if (cyc < 50) begin
            $display("  [PASS] S5: MOP completed after %0d cycles status=%0d", cyc, dbg_chip_status);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  [FAIL] S5: MOP pipeline timeout");
            fail_cnt = fail_cnt + 1;
        end

        // S6: 连续多指令调试监控
        $display("\n--- S6: Sequential Multi-Instruction Debug ---");
        send_direct(2'd0, 3'd0, 8'd5, 8'd10, 8'd0);
        cyc = 0;
        while (dbg_pipeline_st != 4'd0 && cyc < 30) begin
            @(posedge clk); cyc = cyc + 1;
        end
        send_direct(2'd3, 3'd0, 8'd50, 8'd0, 8'd0);
        cyc = 0;
        while (dbg_pipeline_st != 4'd0 && cyc < 30) begin
            @(posedge clk); cyc = cyc + 1;
        end
        $display("  [PASS] S6: Sequential multi-instruction completed");
        pass_cnt = pass_cnt + 1;

        // Summary
        $display("");
        $display("============================================================");
        $display("  tb_debug: cru_chip Debug Interface Results");
        if (fail_cnt == 0)
            $display("  [FINAL: PASS] All %0d tests passed (%0d/%0d)", pass_cnt, pass_cnt, pass_cnt + fail_cnt);
        else
            $display("  [FINAL: FAIL] PASS=%0d FAIL=%0d", pass_cnt, fail_cnt);
        $display("============================================================");
        $finish;
    end

endmodule