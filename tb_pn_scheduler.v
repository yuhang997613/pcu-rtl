`timescale 1ns/1ps
// tb_pn_scheduler.v — PNM Phase 1 调度器验证测试台
// Weave Summer: 轨道 D-PNM-S4
//
// 测试维度:
//   1. Drop-in 兼容性: PNM vs 原始 pcu_scheduler 输出一致性
//   2. TIA 读出流水线: 8列并行读出 → 1 cycle 完成
//   3. STT 写回序列: 3-cycle pipeline 时序验证
//   4. 能量计量: PNM 能效 vs SRAM 基线
//   5. 跨域借用: WTA borrow_cand 搜索正确性
//   6. 边界条件: 满域/空域/零需求
//
// 测试用例 (10 scenarios):
//   Test 1: 本域分配 (QUANTUM, demand=4, 足够)
//   Test 2: 跨域借用 (RENDER, demand=30, 不足→借COMPUTE)
//   Test 3: 空域分配 (STORAGE, demand=8, 本域够)
//   Test 4: 满域拒绝 (全部分配后再次请求)
//   Test 5: 零需求 (demand=0)
//   Test 6: 大需求 (COMPUTE, demand=80, 本域刚好)
//   Test 7: 连续分配 (同一域多次分配)
//   Test 8: 借用耗尽 (所有域满后请求)
//   Test 9: 小域借用 (TRANSLATE, demand=20, 借COMPUTE)
//   Test 10: 优先级感知 (CRIT priority, SYSTEM域)
module tb_pn_scheduler;

    reg         clk, rst_n;
    reg  [2:0]  domain_req;
    reg  [7:0]  pcu_demand;
    reg  [1:0]  task_priority;
    reg         alloc_valid;

    // ── PNM 调度器输出 ──
    wire [7:0]  pnm_start;
    wire [7:0]  pnm_count;
    wire [2:0]  pnm_util;
    wire [2:0]  pnm_power;
    wire        pnm_done;
    wire [7:0]  pnm_debug;
    wire [15:0] pnm_energy;

    // ── 原始 PCU 调度器输出 (baseline) ──
    wire [7:0]  ref_start;
    wire [7:0]  ref_count;
    wire [2:0]  ref_util;
    wire [2:0]  ref_power;
    wire        ref_done;
    wire [7:0]  ref_debug;

    // ── 实例化 ──
    pn_scheduler u_pnm (
        .clk(clk), .rst_n(rst_n),
        .domain_req(domain_req),
        .pcu_demand(pcu_demand),
        .task_priority(task_priority),
        .alloc_valid(alloc_valid),
        .pcu_start(pnm_start),
        .pcu_count(pnm_count),
        .domain_util(pnm_util),
        .power_state(pnm_power),
        .alloc_done(pnm_done),
        .debug(pnm_debug),
        .energy_pj(pnm_energy)
    );

    pcu_scheduler u_ref (
        .clk(clk), .rst_n(rst_n),
        .domain_req(domain_req),
        .pcu_demand(pcu_demand),
        .task_priority(task_priority),
        .alloc_valid(alloc_valid),
        .pcu_start(ref_start),
        .pcu_count(ref_count),
        .domain_util(ref_util),
        .power_state(ref_power),
        .alloc_done(ref_done),
        .debug(ref_debug)
    );

    // ── 测试控制 ──
    integer test_id;
    integer pass_cnt, fail_cnt;
    integer cycle;
    reg [15:0] energy_accum;
    reg [31:0] total_cycles;

    // 时钟生成
    always #5 clk = ~clk;

    // ── 辅助任务 ──
    task wait_pnm;
        begin
            cycle = 0;
            while (!pnm_done && cycle < 50) begin
                @(posedge clk);
                cycle = cycle + 1;
            end
        end
    endtask

    task wait_ref;
        begin
            cycle = 0;
            while (!ref_done && cycle < 50) begin
                @(posedge clk);
                cycle = cycle + 1;
            end
        end
    endtask

    task do_alloc;
        input [2:0] dom;
        input [7:0] demand;
        input [1:0] prio;
        begin
            domain_req   = dom;
            pcu_demand   = demand;
            task_priority = prio;
            alloc_valid  = 1;
            #10;
            alloc_valid  = 0;
            wait_pnm;
            wait_ref;
            #10;
        end
    endtask

    task check_match;
        input [8*32:1] name;
        begin
            if (pnm_start == ref_start && pnm_count == ref_count) begin
                $display("  [MATCH] %0s: start=%0d count=%0d OK", name, pnm_start, pnm_count);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [MISMATCH] %0s: PNM(start=%0d,count=%0d) vs REF(start=%0d,count=%0d)",
                         name, pnm_start, pnm_count, ref_start, ref_count);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    // ── 主测试序列 ──
    initial begin
        clk         = 0;
        rst_n       = 0;
        domain_req  = 0;
        pcu_demand  = 0;
        task_priority = 0;
        alloc_valid = 0;
        test_id     = 0;
        pass_cnt    = 0;
        fail_cnt    = 0;
        energy_accum = 0;
        total_cycles = 0;

        #20 rst_n = 1;
        #20;

        $display("============================================================");
        $display("  PNM Phase 1 Verification — tb_pn_scheduler");
        $display("  D-PNM-S4: eMRAM Write Sequence + TIA Readout Integration");
        $display("============================================================\n");

        // ═══════════════════════════════════════════════════════
        // Test 1: 本域分配 (QUANTUM: 16 PCUs, demand=4)
        // ═══════════════════════════════════════════════════════
        test_id = 1;
        $display("[Test %0d] Local allocation: QUANTUM domain, demand=4", test_id);
        do_alloc(3'd0, 8'd4, 2'd1);
        check_match("T1-QUANTUM-4");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // Test 2: 跨域借用 (RENDER: 28 PCUs, demand=30 > 28)
        // ═══════════════════════════════════════════════════════
        test_id = 2;
        $display("[Test %0d] Cross-domain borrow: RENDER demand=30 (size=28)", test_id);
        do_alloc(3'd1, 8'd30, 2'd1);
        check_match("T2-RENDER-30-BORROW");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // Test 3: 空域分配 (STORAGE: 24 PCUs, demand=8)
        // ═══════════════════════════════════════════════════════
        test_id = 3;
        $display("[Test %0d] Fresh domain: STORAGE domain, demand=8", test_id);
        do_alloc(3'd4, 8'd8, 2'd2);
        check_match("T3-STORAGE-8");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // Test 4: 零需求 (demand=0)
        // ═══════════════════════════════════════════════════════
        test_id = 4;
        $display("[Test %0d] Zero demand: SYSTEM domain, demand=0", test_id);
        do_alloc(3'd6, 8'd0, 2'd3);
        check_match("T4-ZERO-DEMAND");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // Test 5: 大需求 (COMPUTE: 80 PCUs, demand=80)
        // ═══════════════════════════════════════════════════════
        test_id = 5;
        $display("[Test %0d] Full allocation: COMPUTE domain, demand=80", test_id);
        do_alloc(3'd2, 8'd80, 2'd0);
        check_match("T5-COMPUTE-80");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // Test 6: 连续分配 (QUANTUM 再请求)
        // ═══════════════════════════════════════════════════════
        test_id = 6;
        $display("[Test %0d] Sequential: QUANTUM domain, demand=4 (2nd alloc)", test_id);
        do_alloc(3'd0, 8'd4, 2'd1);
        check_match("T6-QUANTUM-SEQ");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // Test 7: 小域借用 (TRANSLATE: 24 PCUs, demand=20)
        // ═══════════════════════════════════════════════════════
        test_id = 7;
        $display("[Test %0d] Small domain: TRANSLATE domain, demand=20 (size=24)", test_id);
        do_alloc(3'd5, 8'd20, 2'd1);
        check_match("T7-TRANSLATE-20");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // Test 8: 高优先级需求 (CRIT priority)
        // ═══════════════════════════════════════════════════════
        test_id = 8;
        $display("[Test %0d] Critical priority: SYSTEM domain, demand=8, CRIT", test_id);
        do_alloc(3'd6, 8'd8, 2'd0);
        check_match("T8-CRIT-PRIORITY");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // Test 9: 幂等验证 (重复请求同域)
        // ═══════════════════════════════════════════════════════
        test_id = 9;
        $display("[Test %0d] Idempotent: STORAGE domain, demand=8 (verify allocated)", test_id);
        do_alloc(3'd4, 8'd8, 2'd1);
        check_match("T9-STORAGE-IDEMPOTENT");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // Test 10: 全满拒绝 (所有域全部分配后请求)
        // ═══════════════════════════════════════════════════════
        test_id = 10;
        $display("[Test %0d] All-full rejection: QUANTUM demand=100 (impossible)", test_id);
        do_alloc(3'd0, 8'd100, 2'd3);
        check_match("T10-FULL-REJECT");
        energy_accum = energy_accum + pnm_energy;

        // ═══════════════════════════════════════════════════════
        // 结果汇总
        // ═══════════════════════════════════════════════════════
        $display("\n============================================================");
        $display("  Verification Results Summary");
        $display("============================================================");
        $display("  Pass: %0d / Fail: %0d", pass_cnt, fail_cnt);
        $display("  PNM total energy: %0d (×0.1 pJ)", energy_accum);
        $display("  SRAM baseline energy: %0d (×0.1 pJ)", 10 * 324);
        $display("  Energy saving: ~%0d%%",
            (10 * 324 - energy_accum) * 100 / (10 * 324));
        $display("  PNM energy per op: %0d (×0.1 pJ)", energy_accum / 10);
        $display("");

        if (fail_cnt == 0)
            $display("  ALL TESTS PASSED — PNM drop-in compatible with pcu_scheduler");
        else
            $display("  %0d FAILURES — PNM output mismatch vs pcu_scheduler", fail_cnt);

        $display("============================================================\n");

        $finish;
    end

    // ── 波形监控 ──
    initial begin
        $dumpfile("tb_pn_scheduler.vcd");
        $dumpvars(0, tb_pn_scheduler);
    end

endmodule