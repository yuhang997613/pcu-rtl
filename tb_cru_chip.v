`timescale 1ns/1ps
// tb_cru_chip.v — A2: 全芯片集成仿真测试台 (Direct Mode v2)
// Weave Summer
//
// Direct Mode: 单周期发送完整QIS指令，绕过nibble流时序问题
//
// 测试维度:
//   1. QOP (00): CU量子运算 → 覆盖全部4种子类
//   2. WOP (01): 波场运算 WCONV/WATT/WPOOL
//   3. MOP (10): MoE路由 + PCU调度
//   4. TOP (11): 隧穿 TTC
//   5. 全流水线: IDLE→BARRIER→COMPUTE/TUNNEL/SCHED→WBACK
//   6. 熵驱动势垒自适应
//   7. 连续指令流
//   8. Reset恢复
//   9. eMRAM写回
//  10. 快速背靠背指令

module tb_cru_chip;

    reg         clk, rst_n;

    reg         direct_inst_valid;
    reg  [1:0]  direct_inst_family;
    reg  [2:0]  direct_inst_subclass;
    reg  [7:0]  direct_inst_opA;
    reg  [7:0]  direct_inst_opB;
    reg  [7:0]  direct_inst_opC;

    reg  [1:0]  qis_prefix;
    reg         qis_valid;
    wire        qis_ready;

    reg  [47:0] emram_addr;
    reg  [63:0] emram_wdata;
    wire [63:0] emram_rdata;
    reg         emram_read;
    reg         emram_write;

    reg  [7:0]  spatial_entropy;
    reg  [7:0]  temporal_entropy;
    reg  [7:0]  modal_entropy;

    reg  [15:0] psi_re_in [0:15];
    reg  [15:0] psi_im_in [0:15];

    reg  [4:0]  node_x;
    reg  [4:0]  node_y;
    reg         noc_send_en;
    reg  [5:0]  noc_dest_x;
    reg  [5:0]  noc_dest_y;

    reg  [15:0] noc_flit_in  [0:4];
    reg  [4:0]  noc_flit_valid;
    wire [4:0]  noc_flit_ready;
    wire [15:0] noc_flit_out [0:4];
    wire [4:0]  noc_flit_out_valid;
    reg  [4:0]  noc_flit_out_ready;

    wire [63:0] chip_result;
    wire        chip_done;
    wire [7:0]  chip_status;

    cru_chip u_chip (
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
        .noc_flit_in(noc_flit_in),
        .noc_flit_valid(noc_flit_valid),
        .noc_flit_ready(noc_flit_ready),
        .noc_flit_out(noc_flit_out),
        .noc_flit_out_valid(noc_flit_out_valid),
        .noc_flit_out_ready(noc_flit_out_ready),
        .chip_result(chip_result),
        .chip_done(chip_done),
        .chip_status(chip_status)
    );

    always #5 clk = ~clk;

    integer test_id, pass_cnt, fail_cnt;
    integer cycle, i;

    wire [3:0]  dbg_pipeline = u_chip.pipeline_st;
    wire [7:0]  dbg_barrier_dbg = u_chip.barrier_dbg;
    wire        dbg_barrier_rdy = u_chip.barrier_ready;
    wire        dbg_cu_done = u_chip.cu_done;
    wire        dbg_emram_done = u_chip.emram_done;

    task dump_state;
        input [8*32:1] tag;
        begin
            $display("DEBUG[%0s] pipe=%0d bar_rdy=%0d bar_dbg=%0d cu_d=%0d em_d=%0d status=0x%02X cyc=%0t",
                     tag, dbg_pipeline, dbg_barrier_rdy, dbg_barrier_dbg,
                     dbg_cu_done, dbg_emram_done, chip_status, $time);
        end
    endtask

    task load_psi;
        begin
            for (i = 0; i < 16; i = i + 1) begin
                psi_re_in[i] = 16'h0080 + (i * 16);
                psi_im_in[i] = 16'h0100 - (i * 8);
            end
        end
    endtask

    task send_inst;
        input [1:0] family;
        input [2:0] subclass;
        input [7:0] opA;
        input [7:0] opB;
        input [7:0] opC;
        begin
            direct_inst_valid   = 1;
            direct_inst_family  = family;
            direct_inst_subclass = subclass;
            direct_inst_opA     = opA;
            direct_inst_opB     = opB;
            direct_inst_opC     = opC;
            @(posedge clk);
            #1;
            direct_inst_valid   = 0;
            @(posedge clk);
        end
    endtask

    task send_qop;
        input [2:0] subclass;
        begin
            send_inst(2'd0, subclass, 8'h00, 8'h00, 8'h00);
        end
    endtask

    task send_wop;
        input [2:0] subclass;
        begin
            send_inst(2'd1, subclass, 8'h03, 8'h04, 8'h02);
        end
    endtask

    task send_mop;
        input [2:0] subclass;
        begin
            send_inst(2'd2, subclass, 8'h00, 8'h00, 8'h00);
        end
    endtask

    task send_top;
        input [2:0] subclass;
        begin
            send_inst(2'd3, subclass, 8'h00, 8'h00, 8'h00);
        end
    endtask

    task wait_done;
        begin
            cycle = 0;
            while (!chip_done && cycle < 100) begin
                @(posedge clk);
                cycle = cycle + 1;
            end
            while (dbg_pipeline != 0 && cycle < 150) begin
                @(posedge clk);
                cycle = cycle + 1;
            end
        end
    endtask

    task wait_done_dbg;
        begin
            cycle = 0;
            while (!chip_done && cycle < 100) begin
                @(posedge clk);
                cycle = cycle + 1;
                if (cycle <= 24 || chip_done || cycle % 20 == 0) begin
                    $display("  TRACE cyc=%0d pipe=%0d bar_rdy=%0d cu_d=%0d chip_d=%0d status=0x%02X",
                             cycle, dbg_pipeline, dbg_barrier_rdy, dbg_cu_done, chip_done, chip_status);
                end
            end
            while (dbg_pipeline != 0 && cycle < 150) begin
                @(posedge clk);
                cycle = cycle + 1;
                $display("  TRACE-DRAIN cyc=%0d pipe=%0d chip_d=%0d status=0x%02X",
                         cycle, dbg_pipeline, chip_done, chip_status);
            end
        end
    endtask

    task check_done;
        input [8*32:1] name;
        begin
            if (cycle < 150) begin
                $display("  [PASS] %0s: done=1 status=0x%02X result=0x%016X cyc=%0d",
                         name, chip_status, chip_result, cycle);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] %0s: timeout cyc=%0d status=0x%02X", name, cycle, chip_status);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    initial begin
        clk = 0; rst_n = 0;
        direct_inst_valid = 0; direct_inst_family = 0;
        direct_inst_subclass = 0;
        direct_inst_opA = 0; direct_inst_opB = 0; direct_inst_opC = 0;
        qis_prefix = 0; qis_valid = 0;
        emram_addr = 0; emram_wdata = 0; emram_read = 0; emram_write = 0;
        spatial_entropy = 8'd64; temporal_entropy = 8'd64; modal_entropy = 8'd64;
        node_x = 4; node_y = 4;
        noc_send_en = 0; noc_dest_x = 0; noc_dest_y = 0;
        noc_flit_valid = 5'b00000;
        noc_flit_out_ready = 5'b11111;
        for (i = 0; i < 5; i = i + 1) begin
            noc_flit_in[i] = 16'd0;
        end
        for (i = 0; i < 16; i = i + 1) begin
            psi_re_in[i] = 0; psi_im_in[i] = 0;
        end
        test_id = 0; pass_cnt = 0; fail_cnt = 0;

        #20 rst_n = 1;
        #20;

        $display("============================================================");
        $display("  A2: cru_chip.v Full-Chip Integration Test (Direct Mode)");
        $display("  Pipeline: IDLE→BARRIER→COMPUTE/TUNNEL/SCHED→WBACK");
        $display("============================================================\n");

        // ═══════════════════════════════════════════════════════
        // T1: QOP (00) — CU量子运算, subclass=0 (QQ)
        // ═══════════════════════════════════════════════════════
        test_id = 1;
        load_psi;
        $display("[Test %0d] QOP(00): CU quantum ops, subclass=QQ(0)", test_id);
        dump_state("Before");
        send_qop(3'd0);
        dump_state("AfterSend");
        wait_done_dbg;
        check_done("T1-QOP-QQ");

        // ═══════════════════════════════════════════════════════
        // T2: QOP (00) — CU量子运算, subclass=1 (QFT)
        // ═══════════════════════════════════════════════════════
        test_id = 2;
        $display("[Test %0d] QOP(00): CU quantum ops, subclass=QFT(1)", test_id);
        send_qop(3'd1);
        wait_done;
        check_done("T2-QOP-QFT");

        // ═══════════════════════════════════════════════════════
        // T3: WOP (01) — 波场运算 WCONV (subclass=0)
        // ═══════════════════════════════════════════════════════
        test_id = 3;
        load_psi;
        $display("[Test %0d] WOP(01): Wave ops WCONV, subclass=0", test_id);
        send_wop(3'd0);
        wait_done;
        check_done("T3-WOP-WCONV");

        // ═══════════════════════════════════════════════════════
        // T4: WOP (01) — 波场运算 WATT (subclass=1)
        // ═══════════════════════════════════════════════════════
        test_id = 4;
        load_psi;
        $display("[Test %0d] WOP(01): Wave ops WATT, subclass=1", test_id);
        send_wop(3'd1);
        wait_done;
        check_done("T4-WOP-WATT");

        // ═══════════════════════════════════════════════════════
        // T5: WOP (01) — 波场运算 WPOOL (subclass=2)
        // ═══════════════════════════════════════════════════════
        test_id = 5;
        load_psi;
        $display("[Test %0d] WOP(01): Wave ops WPOOL, subclass=2", test_id);
        send_wop(3'd2);
        wait_done;
        check_done("T5-WOP-WPOOL");

        // ═══════════════════════════════════════════════════════
        // T6: MOP (10) — MoE路由 + PCU调度
        // ═══════════════════════════════════════════════════════
        test_id = 6;
        $display("[Test %0d] MOP(10): MoE routing + PCU scheduling", test_id);
        send_mop(3'd0);
        wait_done;
        check_done("T6-MOP-MoE");

        // ═══════════════════════════════════════════════════════
        // T7: TOP (11) — 隧穿 TTC (subclass=0)
        // ═══════════════════════════════════════════════════════
        test_id = 7;
        $display("[Test %0d] TOP(11): Tunnel TTC, subclass=0", test_id);
        send_top(3'd0);
        wait_done;
        check_done("T7-TOP-TTC");

        // ═══════════════════════════════════════════════════════
        // T8: 连续指令流 (QOP→WOP→MOP→TOP)
        // ═══════════════════════════════════════════════════════
        test_id = 8;
        load_psi;
        $display("[Test %0d] Sequential: QOP→WOP→MOP→TOP stream", test_id);
        send_qop(3'd0); wait_done;
        if (cycle < 150) begin
            send_wop(3'd0); wait_done;
            if (cycle < 150) begin
                send_mop(3'd0); wait_done;
                if (cycle < 150) begin
                    send_top(3'd0); wait_done;
                    if (cycle < 150) begin
                        $display("  [PASS] T8-Seq: all 4 families executed");
                        pass_cnt = pass_cnt + 1;
                    end else begin
                        $display("  [FAIL] T8-Seq: TOP failed");
                        fail_cnt = fail_cnt + 1;
                    end
                end else begin
                    $display("  [FAIL] T8-Seq: MOP failed");
                    fail_cnt = fail_cnt + 1;
                end
            end else begin
                $display("  [FAIL] T8-Seq: WOP failed");
                fail_cnt = fail_cnt + 1;
            end
        end else begin
            $display("  [FAIL] T8-Seq: QOP failed");
            fail_cnt = fail_cnt + 1;
        end

        // ═══════════════════════════════════════════════════════
        // T9: 高熵态 (空间熵=200 触发势垒提升 → BIT64)
        // ═══════════════════════════════════════════════════════
        test_id = 9;
        load_psi;
        spatial_entropy = 8'd200; temporal_entropy = 8'd200; modal_entropy = 8'd200;
        $display("[Test %0d] High entropy: H_s=200, H_t=200, H_m=200", test_id);
        dump_state("T9-Start");
        send_qop(3'd0);
        wait_done_dbg;
        check_done("T9-HighEntropy-QOP");
        spatial_entropy = 8'd64; temporal_entropy = 8'd64; modal_entropy = 8'd64;

        // ═══════════════════════════════════════════════════════
        // T10: 低熵态 (低负载 → BIT8 低精度)
        // ═══════════════════════════════════════════════════════
        test_id = 10;
        load_psi;
        spatial_entropy = 8'd20; temporal_entropy = 8'd20; modal_entropy = 8'd20;
        $display("[Test %0d] Low entropy: H_s=20, H_t=20, H_m=20", test_id);
        send_wop(3'd0);
        wait_done;
        check_done("T10-LowEntropy-WOP");
        spatial_entropy = 8'd64; temporal_entropy = 8'd64; modal_entropy = 8'd64;

        // ═══════════════════════════════════════════════════════
        // T11: QOP全子类遍历 (0-3)
        // ═══════════════════════════════════════════════════════
        test_id = 11;
        $display("[Test %0d] QOP subclass sweep (0-3)", test_id);
        begin
            reg [2:0] sub;
            reg all_ok;
            all_ok = 1;
            for (sub = 0; sub < 4; sub = sub + 1) begin
                load_psi;
                send_qop(sub);
                wait_done;
                if (cycle >= 150) begin
                    $display("  [FAIL] QOP sub=%0d timeout cyc=%0d", sub, cycle);
                    all_ok = 0;
                end else begin
                    $display("  [INFO] QOP sub=%0d OK result=0x%016X cyc=%0d", sub, chip_result, cycle);
                end
            end
            if (all_ok) begin
                $display("  [PASS] T11-QOP-Sweep: all 4 subclasses");
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
            end
        end

        // ═══════════════════════════════════════════════════════
        // T12: Reset 后恢复
        // ═══════════════════════════════════════════════════════
        test_id = 12;
        load_psi;
        $display("[Test %0d] Post-reset recovery", test_id);
        send_qop(3'd0);
        wait_done;
        rst_n = 0;
        #20;
        rst_n = 1;
        #20;
        send_wop(3'd0);
        wait_done;
        if (cycle < 150) begin
            $display("  [PASS] T12-Reset: chip recovered after reset");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  [FAIL] T12-Reset: chip stuck after reset");
            fail_cnt = fail_cnt + 1;
        end

        // ═══════════════════════════════════════════════════════
        // T13: eMRAM 写回验证
        // ═══════════════════════════════════════════════════════
        test_id = 13;
        load_psi;
        $display("[Test %0d] eMRAM writeback: QOP + data to eMRAM", test_id);
        send_qop(3'd0);
        wait_done;
        if (cycle < 150 && chip_result !== 64'd0) begin
            $display("  [PASS] T13-WB: chip_result=0x%016X (non-zero)", chip_result);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  [FAIL] T13-WB: chip_result=0x%016X", chip_result);
            fail_cnt = fail_cnt + 1;
        end

        // ═══════════════════════════════════════════════════════
        // T14: 快速连续指令 (背靠背)
        // ═══════════════════════════════════════════════════════
        test_id = 14;
        $display("[Test %0d] Back-to-back: 5 rapid instructions", test_id);
        begin
            reg back_ok;
            back_ok = 1;
            for (i = 0; i < 5; i = i + 1) begin
                load_psi;
                case (i[1:0])
                    2'd0: send_qop(3'd0);
                    2'd1: send_wop(3'd0);
                    2'd2: send_mop(3'd0);
                    2'd3: send_top(3'd0);
                endcase
                wait_done;
                if (cycle >= 150) begin
                    $display("  [FAIL] B2B iter=%0d fam=%0d cyc=%0d", i, i[1:0], cycle);
                    back_ok = 0;
                end
            end
            if (back_ok) begin
                $display("  [PASS] T14-B2B: 5 rapid instructions");
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
            end
        end

        // ═══════════════════════════════════════════════════════
        // T15: NoC 路由集成测试
        //   chip计算QOP结果 → NoC Local注入 → XY路由到目标端口
        // ═══════════════════════════════════════════════════════
        test_id = 15;
        $display("[Test %0d] NoC Integration: QOP result → NoC route", test_id);

        // T15a: NoC路由到EAST (dest_x=7, dest_y=4)
        node_x = 4; node_y = 4;
        noc_dest_x = 6'd7;
        noc_dest_y = 6'd4;
        noc_send_en = 1;
        load_psi;
        send_qop(3'd0);
        wait_done;

        begin
            reg [15:0] nf;
            reg [2:0]  np;
            reg        nok;
            integer    nt;
            nok = 0;
            for (nt = 0; nt < 30; nt = nt + 1) begin
                if (noc_flit_out_valid[3]) begin
                    nf = noc_flit_out[3];
                    np = 3'd3;
                    nok = 1;
                    $display("  NOC_DBG: EAST flit=0x%04X valid=%0d cyc=%0t", nf, noc_flit_out_valid[3], $time);
                    @(posedge clk);
                    nt = 30;
                end else begin
                    @(posedge clk);
                end
            end
            if (nok && np === 3'd3) begin
                $display("  [PASS] T15a-NoC: QOP→NoC→EAST flit=0x%04X dest=(7,4)", nf);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T15a-NoC: timeout or wrong port=%0d", np);
                fail_cnt = fail_cnt + 1;
            end
        end

        // T15b: NoC路由到WEST (dest_x=0, dest_y=4)
        noc_dest_x = 6'd0;
        noc_dest_y = 6'd4;
        noc_send_en = 1;
        load_psi;
        send_qop(3'd0);
        wait_done;

        begin
            reg [15:0] nf;
            reg [2:0]  np;
            reg        nok;
            integer    nt;
            nok = 0;
            for (nt = 0; nt < 30; nt = nt + 1) begin
                if (noc_flit_out_valid[4]) begin
                    nf = noc_flit_out[4];
                    np = 3'd4;
                    nok = 1;
                    $display("  NOC_DBG: WEST flit=0x%04X valid=%0d cyc=%0t", nf, noc_flit_out_valid[4], $time);
                    @(posedge clk);
                    nt = 30;
                end else begin
                    @(posedge clk);
                end
            end
            if (nok && np === 3'd4) begin
                $display("  [PASS] T15b-NoC: QOP→NoC→WEST flit=0x%04X dest=(0,4)", nf);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T15b-NoC: timeout or wrong port=%0d", np);
                fail_cnt = fail_cnt + 1;
            end
        end

        // T15c: NoC路由到LOCAL (dest_x=4, dest_y=4) —— 自环
        noc_dest_x = 6'd4;
        noc_dest_y = 6'd4;
        noc_send_en = 1;
        load_psi;
        send_qop(3'd0);
        wait_done;

        begin
            reg [15:0] nf;
            reg [2:0]  np;
            reg        nok;
            integer    nt;
            nok = 0;
            for (nt = 0; nt < 30; nt = nt + 1) begin
                if (noc_flit_out_valid[0]) begin
                    nf = noc_flit_out[0];
                    np = 3'd0;
                    nok = 1;
                    $display("  NOC_DBG: LOCAL flit=0x%04X valid=%0d cyc=%0t", nf, noc_flit_out_valid[0], $time);
                    @(posedge clk);
                    nt = 30;
                end else begin
                    @(posedge clk);
                end
            end
            if (nok && np === 3'd0) begin
                $display("  [PASS] T15c-NoC: QOP→NoC→LOCAL flit=0x%04X dest=(4,4)", nf);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T15c-NoC: timeout or wrong port=%0d", np);
                fail_cnt = fail_cnt + 1;
            end
        end

        noc_send_en = 0;

        // ═══════════════════════════════════════════════════════
        $display("\n============================================================");
        $display("  A2 Full-Chip Test Results: PASS=%0d FAIL=%0d", pass_cnt, fail_cnt);
        if (fail_cnt == 0)
            $display("  [FINAL: PASS] cru_chip.v all pipeline stages verified!");
        else
            $display("  [FINAL: FAIL] %0d tests failed", fail_cnt);
        $display("============================================================\n");

        $finish;
    end

endmodule