// ═══════════════════════════════════════════════════════════════
//  tb_bram_inference.v — BRAM 推断验证 testbench
//  ────────────────────────────────────────────────
//  测试目标:
//    ① 验证同步读 1 周期延迟
//    ② 验证读写冲突 (同时读写同一地址)
//    ③ 验证背靠背读写
//    ④ 验证数据一致性
//    ⑤ 验证 dump 端口组合读出
//  工具: iverilog + vvp
//
//  时序约定 (避免竞争):
//    1. 在 @negedge clk 上设置数据 (在 clk=0 时)
//    2. 在 @posedge clk 上锁存数据 (在 clk=1 时)
//  这样能保证 always @(posedge clk) 块在数据稳定后才采样
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module tb_bram_inference;

    // ── 时钟与复位 ──
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;     // 100 MHz

    // ── GPR BRAM 信号 ──
    reg                       gpr_we;
    reg [3:0]                 gpr_waddr;
    reg [`QIS_GPR_W-1:0]      gpr_wdata;
    reg [3:0]                 gpr_raddr1, gpr_raddr2, gpr_raddr3;
    wire [`QIS_GPR_W-1:0]     gpr_rdata1, gpr_rdata2, gpr_rdata3;
    wire [`QIS_GPR_W*16-1:0]  gpr_dump;

    qis_bram_gpr u_gpr (
        .clk    (clk),
        .we     (gpr_we),
        .waddr  (gpr_waddr),
        .wdata  (gpr_wdata),
        .raddr1 (gpr_raddr1),
        .raddr2 (gpr_raddr2),
        .raddr3 (gpr_raddr3),
        .rdata1 (gpr_rdata1),
        .rdata2 (gpr_rdata2),
        .rdata3 (gpr_rdata3),
        .dump   (gpr_dump)
    );

    // ── PSI BRAM 信号 ──
    reg                       psi_we;
    reg [3:0]                 psi_waddr;
    reg [`QIS_PSI_W-1:0]      psi_wdata;
    reg [3:0]                 psi_raddr1, psi_raddr2;
    wire [`QIS_PSI_W-1:0]     psi_rdata1, psi_rdata2;
    wire [`QIS_PSI_W*16-1:0]  psi_dump;

    qis_bram_psi u_psi (
        .clk    (clk),
        .we     (psi_we),
        .waddr  (psi_waddr),
        .wdata  (psi_wdata),
        .raddr1 (psi_raddr1),
        .raddr2 (psi_raddr2),
        .rdata1 (psi_rdata1),
        .rdata2 (psi_rdata2),
        .dump   (psi_dump)
    );

    // ── 任务: 在 negedge 设置数据 (无竞争) ──
    task gpr_write;
        input [3:0] addr;
        input [`QIS_GPR_W-1:0] data;
        begin
            @(negedge clk);
            gpr_we    = 1'b1;
            gpr_waddr = addr;
            gpr_wdata = data;
            @(posedge clk);   // 数据在 posedge 锁存
            @(negedge clk);
            gpr_we    = 1'b0;
        end
    endtask

    task psi_write;
        input [3:0] addr;
        input [`QIS_PSI_W-1:0] data;
        begin
            @(negedge clk);
            psi_we    = 1'b1;
            psi_waddr = addr;
            psi_wdata = data;
            @(posedge clk);
            @(negedge clk);
            psi_we    = 1'b0;
        end
    endtask

    // 设置读地址, 等 2 周期后采样 rdata
    task gpr_read_check;
        input [3:0] addr1;
        input [3:0] addr2;
        input [3:0] addr3;
        begin
            @(negedge clk);
            gpr_raddr1 = addr1;
            gpr_raddr2 = addr2;
            gpr_raddr3 = addr3;
            @(posedge clk);   // raddr_reg 锁存
            @(posedge clk);   // rdata 有效
        end
    endtask

    task psi_read_check;
        input [3:0] addr1;
        input [3:0] addr2;
        begin
            @(negedge clk);
            psi_raddr1 = addr1;
            psi_raddr2 = addr2;
            @(posedge clk);
            @(posedge clk);
        end
    endtask

    // ── 统计 ──
    integer test_pass_count = 0;
    integer test_fail_count = 0;
    integer total_tests     = 0;

    // ── 任务: 检查并报告 ──
    task check;
        input [255:0] msg;
        input         cond;
        begin
            total_tests = total_tests + 1;
            if (cond) begin
                $display("  [PASS] %0s", msg);
                test_pass_count = test_pass_count + 1;
            end else begin
                $display("  [FAIL] %0s", msg);
                test_fail_count = test_fail_count + 1;
            end
        end
    endtask

    // ═══════════════════════════════════════════════════════════
    // 主测试序列
    // ═══════════════════════════════════════════════════════════
    initial begin
        $display("================================================================");
        $display("  WeaveSummer - qis_bram 推断验证 testbench");
        $display("================================================================");

        // 初始化
        gpr_we = 0; gpr_waddr = 0; gpr_wdata = 0;
        gpr_raddr1 = 0; gpr_raddr2 = 0; gpr_raddr3 = 0;
        psi_we = 0; psi_waddr = 0; psi_wdata = 0;
        psi_raddr1 = 0; psi_raddr2 = 0;

        #20 rst_n = 1;
        @(posedge clk);

        // ════════════════════════════════════════════════════════
        // Test 1: 单次写入, 1 周期延迟读出
        // ════════════════════════════════════════════════════════
        $display("\n[Test 1] GPR 写入 + 1 周期延迟读");
        gpr_write(4'd5, 32'hDEAD_BEEF);
        gpr_read_check(4'd5, 4'd0, 4'd0);
        check("GPR[5] rdata1 = 0xDEADBEEF", gpr_rdata1 === 32'hDEAD_BEEF);
        check("GPR[5] dump = 0xDEADBEEF", gpr_dump[`QIS_GPR_W*5 +: `QIS_GPR_W] === 32'hDEAD_BEEF);

        // ════════════════════════════════════════════════════════
        // Test 2: 多个地址顺序写读
        // ════════════════════════════════════════════════════════
        $display("\n[Test 2] 多地址顺序写读");
        gpr_write(4'd0, 32'h1111_1111);
        gpr_write(4'd1, 32'h2222_2222);
        gpr_write(4'd2, 32'h3333_3333);
        gpr_write(4'd3, 32'h4444_4444);
        gpr_read_check(4'd0, 4'd3, 4'd2);
        check("GPR[0] = 0x11111111", gpr_rdata1 === 32'h1111_1111);
        check("GPR[3] = 0x44444444", gpr_rdata2 === 32'h4444_4444);
        check("GPR[2] = 0x33333333", gpr_rdata3 === 32'h3333_3333);

        // ════════════════════════════════════════════════════════
        // Test 3: 读写冲突 (同时读写同一地址, BRAM 读新值)
        // ════════════════════════════════════════════════════════
        $display("\n[Test 3] 读写冲突 (同一地址)");
        @(negedge clk);
        gpr_we    = 1'b1;
        gpr_waddr = 4'd7;
        gpr_wdata = 32'hAAAA_5555;
        gpr_raddr1 = 4'd7;
        gpr_raddr2 = 4'd0;
        gpr_raddr3 = 4'd0;
        @(posedge clk);     // 写发生, raddr1_reg <= 7
        @(negedge clk);
        gpr_we = 1'b0;
        @(posedge clk);     // rdata1 = mem[7] = 新值
        check("读写冲突: rdata1 = 新值 0xAAAA5555", gpr_rdata1 === 32'hAAAA_5555);

        // ════════════════════════════════════════════════════════
        // Test 4: 背靠背写读
        // ════════════════════════════════════════════════════════
        $display("\n[Test 4] 背靠背写读");
        gpr_write(4'd10, 32'hCAFE_F00D);
        gpr_write(4'd11, 32'hBABE_BABE);
        gpr_write(4'd12, 32'hDEAD_C0DE);
        gpr_read_check(4'd10, 4'd11, 4'd12);
        check("背靠背 GPR[10] = 0xCAFEF00D", gpr_rdata1 === 32'hCAFE_F00D);
        check("背靠背 GPR[11] = 0xBABEBABE", gpr_rdata2 === 32'hBABE_BABE);
        check("背靠背 GPR[12] = 0xDEADC0DE", gpr_rdata3 === 32'hDEAD_C0DE);

        // ════════════════════════════════════════════════════════
        // Test 5: PSI BRAM 16-bit 读写
        // ════════════════════════════════════════════════════════
        $display("\n[Test 5] PSI BRAM 读写 (16-bit)");
        psi_write(4'd8, 16'hCAFE);
        psi_write(4'd9, 16'hBABE);
        psi_read_check(4'd8, 4'd9);
        check("PSI[8] = 0xCAFE", psi_rdata1 === 16'hCAFE);
        check("PSI[9] = 0xBABE", psi_rdata2 === 16'hBABE);
        check("PSI dump[8] = 0xCAFE", psi_dump[`QIS_PSI_W*8 +: `QIS_PSI_W] === 16'hCAFE);

        // ════════════════════════════════════════════════════════
        // Test 6: 读地址变化时 1 周期延迟
        // ════════════════════════════════════════════════════════
        $display("\n[Test 6] 读地址变化时延迟 (1 周期)");
        gpr_read_check(4'd0, 4'd0, 4'd0);   // 读 GPR[0]
        check("addr=0 -> 读 0x11111111", gpr_rdata1 === 32'h1111_1111);
        gpr_read_check(4'd3, 4'd0, 4'd0);   // 切换到 GPR[3]
        check("addr=3 -> 读 0x44444444", gpr_rdata1 === 32'h4444_4444);

        // ════════════════════════════════════════════════════════
        // Test 7: 数据一致性 (dump vs rdata)
        // ════════════════════════════════════════════════════════
        $display("\n[Test 7] 数据一致性 dump == rdata");
        check("dump[0] == 0x11111111", gpr_dump[`QIS_GPR_W*0 +: `QIS_GPR_W] === 32'h1111_1111);
        check("dump[5] == 0xDEADBEEF", gpr_dump[`QIS_GPR_W*5 +: `QIS_GPR_W] === 32'hDEAD_BEEF);
        check("dump[7] == 0xAAAA5555", gpr_dump[`QIS_GPR_W*7 +: `QIS_GPR_W] === 32'hAAAA_5555);
        check("dump[10] == 0xCAFEF00D", gpr_dump[`QIS_GPR_W*10 +: `QIS_GPR_W] === 32'hCAFE_F00D);
        check("dump[11] == 0xBABEBABE", gpr_dump[`QIS_GPR_W*11 +: `QIS_GPR_W] === 32'hBABE_BABE);
        check("dump[12] == 0xDEADC0DE", gpr_dump[`QIS_GPR_W*12 +: `QIS_GPR_W] === 32'hDEAD_C0DE);

        // ════════════════════════════════════════════════════════
        // Test 8: 复位 / 初始值
        // ════════════════════════════════════════════════════════
        $display("\n[Test 8] 未写入的地址初始为 0");
        check("未写入 GPR[15] = 0", gpr_dump[`QIS_GPR_W*15 +: `QIS_GPR_W] === 32'h0000_0000);
        check("未写入 PSI[0] = 0", psi_dump[`QIS_PSI_W*0 +: `QIS_PSI_W] === 16'h0000);

        // ════════════════════════════════════════════════════════
        // 总结
        // ════════════════════════════════════════════════════════
        $display("\n================================================================");
        $display("  BRAM 推断验证 testbench 报告");
        $display("================================================================");
        $display("  总测试数: %d", total_tests);
        $display("  [PASS]   %d", test_pass_count);
        $display("  [FAIL]   %d", test_fail_count);
        $display("================================================================");
        if (test_fail_count == 0)
            $display("  [OK] 全部通过 - BRAM 同步读 1 周期延迟 验证成功");
        else
            $display("  [FAIL] 存在失败 - 请检查");
        $display("================================================================");

        $finish;
    end

    // 超时保护
    initial begin
        #100000 $display("[TIMEOUT] 仿真超时 100us"); $finish;
    end

endmodule
