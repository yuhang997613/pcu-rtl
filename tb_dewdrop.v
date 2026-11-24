// tb_dewdrop.v — dewdrop (露) CU 复数量子化运算单元测试台 (新复数接口版)
// 接口: (a_re, a_im, b_re, b_im) → op {0=PASS,1=ADD,2=MUL(Q8.8),3=MAX} → (out_re, out_im)
// 2026-08 重写: 匹配 dewdrop.v 复数对语义 (原 tb 使用已废弃的 (a_in,phi_in) 双标量接口)
`timescale 1ns/1ps

module tb_dewdrop;

    reg         clk, rst_n;
    reg  [15:0] a_re, a_im, b_re, b_im;
    reg  [2:0]  op;
    reg         vld;
    wire        rdy;
    wire [15:0] out_re, out_im;
    wire        done;

    // ── 实例化 ──
    dewdrop dut(
        .clk(clk),
        .rst_n(rst_n),
        .a_re(a_re), .a_im(a_im),
        .b_re(b_re), .b_im(b_im),
        .op(op),
        .vld(vld),
        .rdy(rdy),
        .out_re(out_re), .out_im(out_im),
        .done(done)
    );

    // ── 时钟生成: 10ns 周期 ──
    initial clk = 0;
    always #5 clk = ~clk;

    // ── 统计 ──
    integer pass_cnt;
    integer fail_cnt;

    // ── 任务: 等待复位完成 ──
    task wait_reset;
        begin
            @(posedge clk);
            @(posedge clk);
        end
    endtask

    // ── 任务: 发送一次运算并等待 done ──
    task send_op;
        input [15:0] ar_val;
        input [15:0] ai_val;
        input [15:0] br_val;
        input [15:0] bi_val;
        input [2:0]  op_val;
        begin
            wait (rdy == 1);
            @(posedge clk);
            a_re <= ar_val; a_im <= ai_val;
            b_re <= br_val; b_im <= bi_val;
            op   <= op_val;
            vld  <= 1;
            @(posedge clk);
            vld  <= 0;
            wait (done == 1);
            @(posedge clk);
        end
    endtask

    // ── 任务: 检查结果 ──
    task check_result;
        input [15:0] exp_re;
        input [15:0] exp_im;
        input [255:0] desc;
        begin
            if (out_re !== exp_re || out_im !== exp_im) begin
                $display("  [FAIL] %0s  out=(0x%04X,0x%04X) exp (0x%04X,0x%04X)",
                         desc, out_re, out_im, exp_re, exp_im);
                fail_cnt = fail_cnt + 1;
            end else begin
                $display("  [PASS] %0s  out=(0x%04X,0x%04X)", desc, out_re, out_im);
                pass_cnt = pass_cnt + 1;
            end
        end
    endtask

    // ── 主测试流程 ──
    initial begin
        pass_cnt = 0;
        fail_cnt = 0;

        $display("============================================================");
        $display("  dewdrop (露) CU 复数量子化运算单元测试台 (复数接口)");
        $display("  4 种运算: pass / add / mul(Q8.8) / max");
        $display("============================================================");

        // ── 复位 ──
        rst_n = 0;
        a_re = 0; a_im = 0; b_re = 0; b_im = 0;
        op   = 0;
        vld  = 0;
        #50;
        rst_n = 1;
        wait_reset;

        // ════════════════════════════════════════════════════════
        //  Test 1: PASS (op=0) — 直通 out = a
        // ════════════════════════════════════════════════════════
        $display("\n-- Test 1: PASS (op=0) --");
        send_op(16'h0064, 16'h00C8, 16'd0, 16'd0, 3'd0);
        check_result(16'h0064, 16'h00C8, "PASS: (0x0064,0x00C8)");
        send_op(16'h0000, 16'h0000, 16'hFFFF, 16'hFFFF, 3'd0);
        check_result(16'h0000, 16'h0000, "PASS: (0,0) ignores b");
        send_op(16'hFFFF, 16'hABCD, 16'd0, 16'd0, 3'd0);
        check_result(16'hFFFF, 16'hABCD, "PASS: (0xFFFF,0xABCD)");

        // ════════════════════════════════════════════════════════
        //  Test 2: ADD (op=1) — 复数加法 out = a + b
        // ════════════════════════════════════════════════════════
        $display("\n-- Test 2: ADD (op=1) --");
        // (100+200, 200+100) = (300, 300)
        send_op(16'h0064, 16'h00C8, 16'h00C8, 16'h0064, 3'd1);
        check_result(16'h012C, 16'h012C, "ADD: (100,200)+(200,100)=(300,300)");
        send_op(16'h0000, 16'h0000, 16'h0000, 16'h0000, 3'd1);
        check_result(16'h0000, 16'h0000, "ADD: 0+0=0");
        // 有符号: (-1, 1) + (1, 1) = (0, 2)
        send_op(16'hFFFF, 16'h0001, 16'h0001, 16'h0001, 3'd1);
        check_result(16'h0000, 16'h0002, "ADD: (-1,1)+(1,1)=(0,2)");
        // 大数: (0x7FFF, 1) + (1, 2) = (0x8000, 3)
        send_op(16'h7FFF, 16'h0001, 16'h0001, 16'h0002, 3'd1);
        check_result(16'h8000, 16'h0003, "ADD: (32767,1)+(1,2)=(0x8000,3)");

        // ════════════════════════════════════════════════════════
        //  Test 3: MUL (op=2) — 复数乘法 Q8.8: out = (a*b) >>> 8
        // ════════════════════════════════════════════════════════
        $display("\n-- Test 3: MUL (op=2) --");
        // 纯实: 256 * 256 = 65536, >>>8 = 256
        send_op(16'h0100, 16'd0, 16'h0100, 16'd0, 3'd2);
        check_result(16'h0100, 16'h0000, "MUL: (256,0)*(256,0)=(256,0)");
        // 实×虚: (256, 256) * (256, 0) = (256, 256)
        send_op(16'h0100, 16'h0100, 16'h0100, 16'd0, 3'd2);
        check_result(16'h0100, 16'h0100, "MUL: (256,256)*(256,0)=(256,256)");
        // 复数×复数: (256,256)*(256,256): re=(256*256-256*256)>>8=0; im=(256*256+256*256)>>8=512
        send_op(16'h0100, 16'h0100, 16'h0100, 16'h0100, 3'd2);
        check_result(16'h0000, 16'h0200, "MUL: (256,256)^2=(0,512)");
        // 0 * 任意 = 0
        send_op(16'h0000, 16'h0000, 16'h0064, 16'h00C8, 3'd2);
        check_result(16'h0000, 16'h0000, "MUL: 0*any=0");
        // 负数: (-128, 0) * (2, 0) = (-256)>>8 = -1 = 0xFFFF
        send_op(16'hFF80, 16'd0, 16'h0002, 16'd0, 3'd2);
        check_result(16'hFFFF, 16'h0000, "MUL: (-128,0)*(2,0)=(-1,0)");

        // ════════════════════════════════════════════════════════
        //  Test 4: MAX (op=3) — 按模长取大 out = argmax(|a|,|b|)
        // ════════════════════════════════════════════════════════
        $display("\n-- Test 4: MAX (op=3) --");
        // |(100,200)|^2=50000 > |(50,100)|^2=12500 → a
        send_op(16'h0064, 16'h00C8, 16'h0032, 16'h0064, 3'd3);
        check_result(16'h0064, 16'h00C8, "MAX: |(100,200)|>|(50,100)| → a");
        // |(0,0)|=0 < |(10,20)|^2=500 → b
        send_op(16'h0000, 16'h0000, 16'h000A, 16'h0014, 3'd3);
        check_result(16'h000A, 16'h0014, "MAX: |(0,0)|<|(10,20)| → b");
        // 模长相等取 a (>=): |(3,4)|^2 == |(-3,-4)|^2 → a
        send_op(16'h0003, 16'h0004, 16'hFFFD, 16'hFFFC, 3'd3);
        check_result(16'h0003, 16'h0004, "MAX: |(3,4)|==|(-3,-4)| → a (tie)");

        // ── 汇总 ──
        $display("\n============================================================");
        $display("  dewdrop 测试完成: PASS=%0d FAIL=%0d", pass_cnt, fail_cnt);
        $display("============================================================");
        if (fail_cnt == 0) begin
            $display("[FINAL: PASS] 全部测试通过");
            $finish;
        end else begin
            $display("[FINAL: FAIL] %0d 项测试失败", fail_cnt);
            $finish(1);
        end
    end
endmodule
