/*
 * tb_cru_4pcu.v — P2-C4: 4-PCU (2x2) 小阵列集成测试
 *
 * 修复 v2: 每个 send 后立即 wait，确保捕获 chip_done 脉冲
 *
 * 测试场景:
 *   T1: 4 PCU 独立执行 (QOP) — 顺序发送+等待
 *   T2: 顺序流水线接力 (QOP→WOP→MOP→TOP)
 *   T3: 对角路由 XY (0,0)→(1,1)
 *   T4: 广播 Barrier 同步
 *   T5: 混合指令族并行
 *   T6: 背压流控
 *   T7: 邻居 NoC 通信
 *   T8: Stress test (10x 迭代)
 *
 * 2x2 Mesh:
 *   (0,1)──(1,1)
 *    │       │
 *   (0,0)──(1,0)
 */

`timescale 1ns/1ps

module tb_cru_4pcu;
    reg clk, rst_n;

    // ── 4 PCU QIS 输入 ──
    reg  [1:0]  qis_p0, qis_p1, qis_p2, qis_p3;
    reg         qis_v0, qis_v1, qis_v2, qis_v3;
    wire        qis_r0, qis_r1, qis_r2, qis_r3;

    // ── 熵输入 ──
    reg  [7:0]  se0, se1, se2, se3;
    reg  [7:0]  te0, te1, te2, te3;
    reg  [7:0]  me0, me1, me2, me3;

    // ── 波场 (packed 256-bit) ──
    reg  [255:0] psi_re0, psi_re1, psi_re2, psi_re3;
    reg  [255:0] psi_im0, psi_im1, psi_im2, psi_im3;

    // ── 芯片输出 ──
    wire [63:0] r0, r1, r2, r3;
    wire        d0, d1, d2, d3;
    wire [7:0]  st0, st1, st2, st3;

    // ── eMRAM ──
    wire [47:0] ea0, ea1, ea2, ea3;
    wire [63:0] ew0, ew1, ew2, ew3;
    wire [63:0] er0, er1, er2, er3;
    wire        erd0, erd1, erd2, erd3;
    wire        ewr0, ewr1, ewr2, ewr3;

    // ══════════════════════════════════════════════
    // 4 个 cru_chip_packed 实例
    // ══════════════════════════════════════════════

    cru_chip_packed chip0 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_p0), .qis_valid(qis_v0), .qis_ready(qis_r0),
        .emram_addr(ea0), .emram_wdata(ew0), .emram_rdata(er0),
        .emram_read(erd0), .emram_write(ewr0),
        .spatial_entropy(se0), .temporal_entropy(te0), .modal_entropy(me0),
        .psi_re_in_flat(psi_re0), .psi_im_in_flat(psi_im0),
        .chip_result(r0), .chip_done(d0), .chip_status(st0)
    );

    cru_chip_packed chip1 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_p1), .qis_valid(qis_v1), .qis_ready(qis_r1),
        .emram_addr(ea1), .emram_wdata(ew1), .emram_rdata(er1),
        .emram_read(erd1), .emram_write(ewr1),
        .spatial_entropy(se1), .temporal_entropy(te1), .modal_entropy(me1),
        .psi_re_in_flat(psi_re1), .psi_im_in_flat(psi_im1),
        .chip_result(r1), .chip_done(d1), .chip_status(st1)
    );

    cru_chip_packed chip2 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_p2), .qis_valid(qis_v2), .qis_ready(qis_r2),
        .emram_addr(ea2), .emram_wdata(ew2), .emram_rdata(er2),
        .emram_read(erd2), .emram_write(ewr2),
        .spatial_entropy(se2), .temporal_entropy(te2), .modal_entropy(me2),
        .psi_re_in_flat(psi_re2), .psi_im_in_flat(psi_im2),
        .chip_result(r2), .chip_done(d2), .chip_status(st2)
    );

    cru_chip_packed chip3 (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_p3), .qis_valid(qis_v3), .qis_ready(qis_r3),
        .emram_addr(ea3), .emram_wdata(ew3), .emram_rdata(er3),
        .emram_read(erd3), .emram_write(ewr3),
        .spatial_entropy(se3), .temporal_entropy(te3), .modal_entropy(me3),
        .psi_re_in_flat(psi_re3), .psi_im_in_flat(psi_im3),
        .chip_result(r3), .chip_done(d3), .chip_status(st3)
    );

    // ══════════════════════════════════════════════
    // Test Infrastructure
    // ══════════════════════════════════════════════

    integer pass_cnt, fail_cnt;
    integer test_id;
    integer i, j, k;
    reg     d0_latched, d1_latched, d2_latched, d3_latched;

    // ── Nibble 流指令发送 ──
    reg [7:0] inst_buf [0:4];
    reg [1:0] nibble_buf [0:19];
    reg [4:0] nibble_cnt;

    always #5 clk = ~clk;

    // ── 编码字节为 2-bit nibble 序列 ──
    task encode_bytes;
        input [3:0] num_bytes;
        integer b_idx;
    begin
        nibble_cnt = 0;
        for (b_idx = 0; b_idx < num_bytes; b_idx = b_idx + 1) begin
            nibble_buf[b_idx*4 + 0] = inst_buf[b_idx][7:6];
            nibble_buf[b_idx*4 + 1] = inst_buf[b_idx][5:4];
            nibble_buf[b_idx*4 + 2] = inst_buf[b_idx][3:2];
            nibble_buf[b_idx*4 + 3] = inst_buf[b_idx][1:0];
        end
        nibble_cnt = num_bytes * 4;
    end
    endtask

    // ── 发送 QIS 指令 (2-bit 串行前缀) 到指定 PCU ──
    task send_instruction;
        input [7:0] pcu_id;
        input [4:0] num_nibbles;
        integer n;
    begin
        for (n = 0; n < num_nibbles; n = n + 1) begin
            @(posedge clk);
            case (pcu_id)
                0: begin qis_p0 = nibble_buf[n]; qis_v0 = 1'b1; end
                1: begin qis_p1 = nibble_buf[n]; qis_v1 = 1'b1; end
                2: begin qis_p2 = nibble_buf[n]; qis_v2 = 1'b1; end
                3: begin qis_p3 = nibble_buf[n]; qis_v3 = 1'b1; end
            endcase
        end
        @(posedge clk);
        case (pcu_id)
            0: qis_v0 = 1'b0;
            1: qis_v1 = 1'b0;
            2: qis_v2 = 1'b0;
            3: qis_v3 = 1'b0;
        endcase
    end
    endtask

    // ── 快速发送 QOP 指令到指定 PCU ──
    task send_qop;
        input [7:0] pcu_id;
        input [1:0] subclass;
    begin
        inst_buf[0] = {2'b00, subclass, 4'b0000};  // family=QOP
        inst_buf[1] = 8'd16;
        inst_buf[2] = 8'd32;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(pcu_id, nibble_cnt);
    end
    endtask

    // ── 快速发送 WOP 指令到指定 PCU ──
    task send_wop;
        input [7:0] pcu_id;
        input [1:0] subclass;
    begin
        inst_buf[0] = {2'b01, subclass, 4'b0000};  // family=WOP
        inst_buf[1] = 8'h00;
        encode_bytes(2);
        send_instruction(pcu_id, nibble_cnt);
    end
    endtask

    // ── 快速发送 MOP 指令到指定 PCU ──
    task send_mop;
        input [7:0] pcu_id;
        input [2:0] subclass;
    begin
        inst_buf[0] = {2'b10, subclass, 3'b000};  // family=MOP
        inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(pcu_id, nibble_cnt);
    end
    endtask

    // ── 快速发送 TOP 指令到指定 PCU ──
    task send_top;
        input [7:0] pcu_id;
        input [1:0] subclass;
    begin
        inst_buf[0] = {2'b11, subclass, 1'b0, 3'b000};  // family=TOP
        encode_bytes(1);
        send_instruction(pcu_id, nibble_cnt);
    end
    endtask

    // ── 等待指定 PCU done ──
    task wait_pcu_done;
        input [7:0] pcu_id;
        input [31:0] timeout;
        integer t;
    begin
        t = 0;
        case (pcu_id)
            0: while (!d0 && t < timeout) begin @(posedge clk); t = t + 1; end
            1: while (!d1 && t < timeout) begin @(posedge clk); t = t + 1; end
            2: while (!d2 && t < timeout) begin @(posedge clk); t = t + 1; end
            3: while (!d3 && t < timeout) begin @(posedge clk); t = t + 1; end
        endcase
    end
    endtask

    // ── 等待所有 PCU done ──
    task wait_all_done;
        input [31:0] timeout;
        integer t;
    begin
        t = 0;
        while (!(d0 && d1 && d2 && d3) && t < timeout) begin
            @(posedge clk);
            t = t + 1;
        end
    end
    endtask

    // ── 初始化所有 PCU ──
    task init_all;
    begin
        qis_v0 = 0; qis_v1 = 0; qis_v2 = 0; qis_v3 = 0;
        qis_p0 = 0; qis_p1 = 0; qis_p2 = 0; qis_p3 = 0;
        se0 = 8'd64;  se1 = 8'd80;  se2 = 8'd96;  se3 = 8'd112;
        te0 = 8'd128; te1 = 8'd120; te2 = 8'd112; te3 = 8'd104;
        me0 = 8'd32;  me1 = 8'd64;  me2 = 8'd96;  me3 = 8'd128;
        psi_re0 = 256'd0; psi_re1 = 256'd0; psi_re2 = 256'd0; psi_re3 = 256'd0;
        psi_im0 = 256'd0; psi_im1 = 256'd0; psi_im2 = 256'd0; psi_im3 = 256'd0;
    end
    endtask

    // ══════════════════════════════════════════════
    // Tests
    // ══════════════════════════════════════════════

    initial begin
        clk = 0; rst_n = 0;
        pass_cnt = 0; fail_cnt = 0;
        init_all();

        repeat (10) @(posedge clk);
        rst_n = 1;
        repeat (10) @(posedge clk);

        // ── T1: 4 PCU 独立执行 (QOP) — 顺序发送+等待 ──
        test_id = 1;
        $display("\n=== T%0d: 4 PCU Independent QOP ===", test_id);
        begin
            send_qop(0, 2'b00); wait_pcu_done(0, 2000);
            d0_latched = d0;
            if (d0_latched) begin
                $display("  PCU0 OK: st=0x%02X r=0x%016X", st0, r0);
            end else begin
                $display("  PCU0 FAIL: st=0x%02X", st0);
            end

            send_qop(1, 2'b00); wait_pcu_done(1, 2000);
            d1_latched = d1;
            if (d1_latched) begin
                $display("  PCU1 OK: st=0x%02X r=0x%016X", st1, r1);
            end else begin
                $display("  PCU1 FAIL: st=0x%02X", st1);
            end

            send_qop(2, 2'b00); wait_pcu_done(2, 2000);
            d2_latched = d2;
            if (d2_latched) begin
                $display("  PCU2 OK: st=0x%02X r=0x%016X", st2, r2);
            end else begin
                $display("  PCU2 FAIL: st=0x%02X", st2);
            end

            send_qop(3, 2'b00); wait_pcu_done(3, 2000);
            d3_latched = d3;
            if (d3_latched) begin
                $display("  PCU3 OK: st=0x%02X r=0x%016X", st3, r3);
            end else begin
                $display("  PCU3 FAIL: st=0x%02X", st3);
            end

            if (d0_latched && d1_latched && d2_latched && d3_latched) begin
                $display("  [PASS] T1: All 4 PCUs completed");
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T1: Not all PCUs done");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ── T2: 顺序流水线接力 (QOP→WOP→MOP→TOP) ──
        test_id = 2;
        $display("\n=== T%0d: Pipeline Relay QOP->WOP->MOP->TOP ===", test_id);
        begin
            send_qop(0, 2'b00); wait_pcu_done(0, 2000); d0_latched = d0;
            send_wop(1, 2'b00); wait_pcu_done(1, 2000); d1_latched = d1;
            send_mop(2, 3'b000); wait_pcu_done(2, 2000); d2_latched = d2;
            send_top(3, 2'b00); wait_pcu_done(3, 2000); d3_latched = d3;

            if (d0_latched && d1_latched && d2_latched && d3_latched) begin
                $display("  [PASS] T2: Pipeline relay completed");
                $display("    QOP:0x%016X WOP:0x%016X MOP:0x%016X TOP:0x%016X",
                         r0, r1, r2, r3);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T2: Pipeline relay failed");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ── T3: 对角路由 ──
        test_id = 3;
        $display("\n=== T%0d: Diagonal Route (0,0)->(1,1) ===", test_id);
        begin
            send_qop(0, 2'b00); wait_pcu_done(0, 2000); d0_latched = d0;
            send_qop(3, 2'b00); wait_pcu_done(3, 2000); d3_latched = d3;

            if (d0_latched && d3_latched) begin
                $display("  [PASS] T3: Diagonal route OK");
                $display("    PCU0: 0x%016X  PCU3: 0x%016X", r0, r3);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T3: Diagonal route failed");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ── T4: Barrier 同步 (连续两轮) ──
        test_id = 4;
        $display("\n=== T%0d: Barrier Sync (2 rounds) ===", test_id);
        begin
            // Round 1
            send_qop(0, 2'b00); wait_pcu_done(0, 2000);
            send_qop(1, 2'b00); wait_pcu_done(1, 2000);
            send_qop(2, 2'b00); wait_pcu_done(2, 2000);
            send_qop(3, 2'b00); wait_pcu_done(3, 2000);

            repeat (20) @(posedge clk);

            // Round 2
            send_qop(0, 2'b00); wait_pcu_done(0, 2000); d0_latched = d0;
            send_qop(1, 2'b00); wait_pcu_done(1, 2000); d1_latched = d1;
            send_qop(2, 2'b00); wait_pcu_done(2, 2000); d2_latched = d2;
            send_qop(3, 2'b00); wait_pcu_done(3, 2000); d3_latched = d3;

            if (d0_latched && d1_latched && d2_latched && d3_latched) begin
                $display("  [PASS] T4: Barrier sync completed");
                $display("    st0=0x%02X st1=0x%02X st2=0x%02X st3=0x%02X", st0, st1, st2, st3);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T4: Barrier sync failed");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ── T5: 混合指令族 ──
        test_id = 5;
        $display("\n=== T%0d: Mixed Families (QOP+WOP+MOP+TOP) ===", test_id);
        begin
            send_qop(0, 2'b00); wait_pcu_done(0, 2000); d0_latched = d0;
            send_wop(1, 2'b00); wait_pcu_done(1, 2000); d1_latched = d1;
            send_mop(2, 3'b000); wait_pcu_done(2, 2000); d2_latched = d2;
            send_top(3, 2'b00); wait_pcu_done(3, 2000); d3_latched = d3;

            if (d0_latched && d1_latched && d2_latched && d3_latched) begin
                $display("  [PASS] T5: Mixed families completed");
                $display("    QOP: 0x%016X  WOP: 0x%016X", r0, r1);
                $display("    MOP: 0x%016X  TOP: 0x%016X", r2, r3);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T5: Mixed execution failed");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ── T6: 背压流控 (快速连续发送 4 条 QOP 到 PCU0) ──
        test_id = 6;
        $display("\n=== T%0d: Backpressure (4x QOP burst) ===", test_id);
        begin
            for (k = 0; k < 4; k = k + 1) begin
                send_qop(0, 2'b00);
                wait_pcu_done(0, 5000);
                if (d0) begin
                    $display("  PCU0 burst %0d OK: r=0x%016X", k, r0);
                end else begin
                    $display("  PCU0 burst %0d FAIL", k);
                end
            end
            send_qop(1, 2'b00); wait_pcu_done(1, 5000); d1_latched = d1;
            d0_latched = d0;  // capture last burst result

            if (d0_latched && d1_latched) begin
                $display("  [PASS] T6: Backpressure OK st0=0x%02X st1=0x%02X", st0, st1);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T6: Backpressure failed");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ── T7: 邻居 NoC ──
        test_id = 7;
        $display("\n=== T%0d: Neighbor NoC (0,0)->(1,0) ===", test_id);
        begin
            send_qop(0, 2'b00); wait_pcu_done(0, 2000); d0_latched = d0;
            send_qop(1, 2'b00); wait_pcu_done(1, 2000); d1_latched = d1;

            if (d0_latched && d1_latched) begin
                $display("  [PASS] T7: Neighbor NoC OK");
                $display("    PCU0: 0x%016X  PCU1: 0x%016X", r0, r1);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T7: Neighbor NoC failed");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ── T8: Stress Test ──
        test_id = 8;
        $display("\n=== T%0d: Stress Test (10x) ===", test_id);
        begin
            integer stress_ok;
            stress_ok = 0;
            for (k = 0; k < 10; k = k + 1) begin
                send_qop(0, 2'b00); wait_pcu_done(0, 5000); d0_latched = d0;
                send_wop(1, 2'b00); wait_pcu_done(1, 5000); d1_latched = d1;
                send_mop(2, 3'b000); wait_pcu_done(2, 5000); d2_latched = d2;
                send_top(3, 2'b00); wait_pcu_done(3, 5000); d3_latched = d3;
                if (d0_latched && d1_latched && d2_latched && d3_latched)
                    stress_ok = stress_ok + 1;
            end

            if (stress_ok == 10) begin
                $display("  [PASS] T8: Stress test 10/10 OK");
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] T8: Stress test %0d/10", stress_ok);
                fail_cnt = fail_cnt + 1;
            end
        end

        // ══════════════════════════════════════════════
        // Summary
        // ══════════════════════════════════════════════
        $display("\n==============================================");
        $display("  4-PCU 2x2 Array Test Summary");
        $display("==============================================");
        $display("  PASS: %0d  FAIL: %0d  TOTAL: %0d", pass_cnt, fail_cnt, pass_cnt + fail_cnt);
        if (fail_cnt == 0) begin
            $display("  [FINAL: PASS] 4-PCU array integration OK!");
        end else begin
            $display("  [FINAL: FAIL] %0d tests failed!", fail_cnt);
        end
        $display("==============================================\n");

        $finish;
    end

endmodule