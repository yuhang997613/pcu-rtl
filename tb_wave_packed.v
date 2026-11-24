/*
 * tb_wave_packed.v — A1: stream_packed.v 波场运算 遍历 testbench
 * ==================================================================
 * 与 tb_wave.v 同逻辑，但使用 stream_packed (packed 宽总线)
 * 覆盖: WCONV(6种kernel) / WATT(4种dim) / WPOOL(5种pool)
 * 时序: op_valid -> 1 cycle -> op_done
 */

`timescale 1ns / 1ps

module tb_wave_packed;

    reg clk, rst_n;
    reg [2:0]  op_type;
    reg        op_valid;
    wire       op_done;
    reg  [255:0] psi_re_flat;
    reg  [255:0] psi_im_flat;
    wire [255:0] out_re_flat;
    wire [255:0] out_im_flat;
    reg  [3:0]  kernel_size;
    reg  [3:0]  head_dim;
    reg  [3:0]  pool_size;

    // 提取 16-bit 元素
    function [15:0] get_re;
        input [3:0] idx;
    begin
        get_re = out_re_flat[idx*16 +: 16];
    end
    endfunction

    function [15:0] get_im;
        input [3:0] idx;
    begin
        get_im = out_im_flat[idx*16 +: 16];
    end
    endfunction

    stream_packed u_dut (
        .clk(clk), .rst_n(rst_n),
        .op_type(op_type),
        .op_valid(op_valid),
        .op_done(op_done),
        .psi_re_flat(psi_re_flat),
        .psi_im_flat(psi_im_flat),
        .out_re_flat(out_re_flat),
        .out_im_flat(out_im_flat),
        .kernel_size(kernel_size),
        .head_dim(head_dim),
        .pool_size(pool_size)
    );

    always #5 clk = ~clk;

    integer test_pass, test_fail;
    integer i, k;

    // ── 设置单个波场元素 ──
    task set_psi;
        input [3:0] idx;
        input [15:0] re_val;
        input [15:0] im_val;
    begin
        psi_re_flat[idx*16 +: 16] = re_val;
        psi_im_flat[idx*16 +: 16] = im_val;
    end
    endtask

    // ── 已知测试数据集 (Q8.8定点) ──
    task load_known_data;
    begin
        set_psi(0,  16'h0080, 16'h0100);  // 0.5 + 1.0i
        set_psi(1,  16'hFFB3, 16'h00CD);  // -0.3 + 0.8i
        set_psi(2,  16'h0133, 16'hFF80);  // 1.2 - 0.5i
        set_psi(3,  16'hFF33, 16'h004D);  // -0.8 + 0.3i
        set_psi(4,  16'h001A, 16'hFECC);  // 0.1 - 1.2i
        set_psi(5,  16'h0200, 16'h001A);  // 2.0 + 0.1i
        set_psi(6,  16'hFE80, 16'hFF4D);  // -1.5 - 0.7i
        set_psi(7,  16'h009A, 16'h0180);  // 0.6 + 1.5i
        set_psi(8,  16'hFFCD, 16'hFF1A);  // -0.2 - 0.9i
        set_psi(9,  16'h00E6, 16'h0066);  // 0.9 + 0.4i
        set_psi(10, 16'hFEE6, 16'h009A);  // -1.1 + 0.6i
        set_psi(11, 16'h004D, 16'hFFCD);  // 0.3 - 0.2i
        set_psi(12, 16'h0180, 16'h011A);  // 1.5 + 1.1i
        set_psi(13, 16'hFF4D, 16'hFF9A);  // -0.7 - 0.4i
        set_psi(14, 16'h0066, 16'h00B3);  // 0.4 + 0.7i
        set_psi(15, 16'hFEB3, 16'h0080);  // -1.3 + 0.5i
    end
    endtask

    // ── 执行指定WOP并等待op_done ──
    task run_wop;
        input [2:0] op;
        input [3:0] param;
        integer cycle;
    begin
        op_type <= op;
        kernel_size <= (op == 3'b000) ? param : 4'd4;
        head_dim    <= (op == 3'b001) ? param : 4'd8;
        pool_size   <= (op == 3'b010) ? param : 4'd2;
        op_valid <= 1'b1;
        @(posedge clk);
        op_valid <= 1'b0;
        cycle = 0;
        while (!op_done && cycle < 10) begin
            @(posedge clk);
            cycle = cycle + 1;
        end
    end
    endtask

    // ── 检查输出是否非零 ──
    function integer check_nonzero;
        input integer max_idx;
        integer k;
    begin
        check_nonzero = 1;
        for (k = 0; k < max_idx; k = k + 1) begin
            if (get_re(k[3:0]) != 0 || get_im(k[3:0]) != 0)
                check_nonzero = 0;
        end
        if (check_nonzero) begin
            $display("  [FAIL] all %0d outputs are zero", max_idx);
            check_nonzero = 1;
        end else begin
            check_nonzero = 0;
        end
    end
    endfunction

    // ════════════════════════════════════════════════════════
    //  测试用例
    // ════════════════════════════════════════════════════════

    initial begin
        $display("============================================================");
        $display("  tb_wave_packed: stream_packed.v 波场运算 遍历测试");
        $display("============================================================");

        clk = 0; rst_n = 0;
        op_type = 3'b000; op_valid = 1'b0;
        kernel_size = 4'd4; head_dim = 4'd8; pool_size = 4'd2;
        psi_re_flat = 256'd0; psi_im_flat = 256'd0;
        test_pass = 0; test_fail = 0;

        #20 rst_n = 1;
        #10;

        // ── T1: WCONV 多kernel测试 ──
        $display("  T1: WCONV 波场干涉卷积 (kernel=1,2,3,5,8,16)");
        begin
            reg [3:0] ks;
            for (ks = 0; ks < 6; ks = ks + 1) begin
                case (ks)
                    0: kernel_size = 4'd1;
                    1: kernel_size = 4'd2;
                    2: kernel_size = 4'd3;
                    3: kernel_size = 4'd5;
                    4: kernel_size = 4'd8;
                    5: kernel_size = 4'd15;
                endcase
                load_known_data;
                run_wop(3'b000, kernel_size);
                if (op_done && check_nonzero(16) == 0) begin
                    $display("  [PASS] WCONV ks=%0d: outputs non-zero", kernel_size);
                    test_pass = test_pass + 1;
                end else begin
                    $display("  [FAIL] WCONV ks=%0d: op_done=%0d", kernel_size, op_done);
                    test_fail = test_fail + 1;
                end
            end
        end

        // ── T2: WATT 注意力测试 ──
        $display("\n  T2: WATT 复域自注意力 (hd=1,4,8,16)");
        begin
            reg [3:0] hd_idx;
            for (hd_idx = 0; hd_idx < 4; hd_idx = hd_idx + 1) begin
                case (hd_idx)
                    0: head_dim = 4'd1;
                    1: head_dim = 4'd4;
                    2: head_dim = 4'd8;
                    3: head_dim = 4'd16;
                endcase
                load_known_data;
                run_wop(3'b001, head_dim);
                if (op_done && check_nonzero(16) == 0) begin
                    $display("  [PASS] WATT hd=%0d: outputs non-zero", head_dim);
                    test_pass = test_pass + 1;
                end else begin
                    $display("  [FAIL] WATT hd=%0d: op_done=%0d", head_dim, op_done);
                    test_fail = test_fail + 1;
                end
            end
        end

        // ── T3: WPOOL 池化测试 ──
        $display("\n  T3: WPOOL 频域池化 (ps=1,2,4,8,16)");
        begin
            reg [3:0] ps_idx;
            for (ps_idx = 0; ps_idx < 5; ps_idx = ps_idx + 1) begin
                case (ps_idx)
                    0: pool_size = 4'd1;
                    1: pool_size = 4'd2;
                    2: pool_size = 4'd4;
                    3: pool_size = 4'd8;
                    4: pool_size = 4'd15;
                endcase
                load_known_data;
                run_wop(3'b010, pool_size);
                if (op_done && check_nonzero(16 / pool_size) == 0) begin
                    $display("  [PASS] WPOOL ps=%0d: outputs non-zero", pool_size);
                    test_pass = test_pass + 1;
                end else begin
                    $display("  [FAIL] WPOOL ps=%0d: op_done=%0d", pool_size, op_done);
                    test_fail = test_fail + 1;
                end
            end
        end

        // ── T4: 无效op_type行为 ──
        $display("\n  T4: 无效op_type (op=011,100,101,110,111)");
        begin
            reg [2:0] bad_op;
            for (bad_op = 3'b011; bad_op < 3'b111; bad_op = bad_op + 1'b1) begin
                load_known_data;
                run_wop(bad_op, 4'd4);
                if (!op_done) begin
                    $display("  [PASS] Invalid op=%0d: op_done=0 (correct)", bad_op);
                    test_pass = test_pass + 1;
                end else begin
                    $display("  [FAIL] Invalid op=%0d: op_done=1 (unexpected)", bad_op);
                    test_fail = test_fail + 1;
                end
            end
            // 显式处理 3'b111 边界
            load_known_data;
            run_wop(3'b111, 4'd4);
            if (!op_done) begin
                $display("  [PASS] Invalid op=7: op_done=0 (correct)");
                test_pass = test_pass + 1;
            end else begin
                $display("  [FAIL] Invalid op=7: op_done=1 (unexpected)");
                test_fail = test_fail + 1;
            end
        end

        // ── T5: Reset后状态 ──
        $display("\n  T5: Reset 后输出清零");
        load_known_data;
        run_wop(3'b000, 4'd4);
        rst_n = 0;
        #20;
        if (get_re(0) == 0 && get_im(0) == 0) begin
            $display("  [PASS] After reset: outputs zero");
            test_pass = test_pass + 1;
        end else begin
            $display("  [FAIL] After reset: out[0] re=0x%04X im=0x%04X", get_re(0), get_im(0));
            test_fail = test_fail + 1;
        end
        rst_n = 1;
        #10;

        // ── T6: 全零输入 → 全零输出 ──
        $display("\n  T6: 全零输入");
        psi_re_flat = 256'd0; psi_im_flat = 256'd0;
        run_wop(3'b000, 4'd4);
        begin
            integer all_zero;
            all_zero = 1;
            for (i = 0; i < 16; i = i + 1) begin
                if (get_re(i[3:0]) != 0 || get_im(i[3:0]) != 0) all_zero = 0;
            end
            if (all_zero) begin
                $display("  [PASS] All-zero input -> all-zero output");
                test_pass = test_pass + 1;
            end else begin
                $display("  [FAIL] All-zero input produced non-zero output");
                test_fail = test_fail + 1;
            end
        end

        // ── T7: 跨操作时序 (WCONV→WATT→WPOOL) ──
        $display("\n  T7: 跨操作序列 (WCONV→WATT→WPOOL链)");
        begin
            integer all_ok;
            all_ok = 1;
            load_known_data;
            run_wop(3'b000, 4'd5);
            if (!op_done) begin
                $display("  [FAIL] WCONV not done");
                all_ok = 0;
            end
            load_known_data;
            run_wop(3'b001, 4'd4);
            if (!op_done) begin
                $display("  [FAIL] WATT not done");
                all_ok = 0;
            end
            load_known_data;
            run_wop(3'b010, 4'd4);
            if (!op_done) begin
                $display("  [FAIL] WPOOL not done");
                all_ok = 0;
            end
            if (all_ok) begin
                $display("  [PASS] Chain WCONV→WATT→WPOOL executed");
                test_pass = test_pass + 1;
            end else begin
                test_fail = test_fail + 1;
            end
        end

        // ── T8: 极值输入 (max Q8.8 = 127.996) ──
        $display("\n  T8: 极值输入 (±127.996)");
        for (i = 0; i < 16; i = i + 1) begin
            set_psi(i[3:0], 16'h7FFF, 16'h7FFF);
        end
        run_wop(3'b000, 4'd1);
        if (op_done) begin
            $display("  [PASS] Max-value WCONV: op_done=1");
            test_pass = test_pass + 1;
        end else begin
            $display("  [FAIL] Max-value WCONV: op_done=0");
            test_fail = test_fail + 1;
        end

        // ── T9: op_done 时序 (仅1周期) ──
        $display("\n  T9: op_done 单周期脉冲");
        load_known_data;
        op_type <= 3'b000;
        kernel_size <= 4'd4;
        op_valid <= 1'b1;
        @(posedge clk);
        op_valid <= 1'b0;
        @(posedge clk);
        if (op_done) begin
            @(posedge clk);
            if (!op_done) begin
                $display("  [PASS] op_done single-cycle pulse");
                test_pass = test_pass + 1;
            end else begin
                $display("  [FAIL] op_done stayed high > 1 cycle");
                test_fail = test_fail + 1;
            end
        end else begin
            $display("  [FAIL] op_done not asserted after valid");
            test_fail = test_fail + 1;
        end

        // ═══════════════════════════════════════════════════
        $display("\n============================================================");
        $display("  A1 Stream WOP (packed): TOTAL PASS=%0d FAIL=%0d", test_pass, test_fail);
        if (test_fail == 0)
            $display("  [FINAL: PASS] 波场运算 packed 全面验证通过!");
        else
            $display("  [FINAL: FAIL] 存在 %0d 项失败!", test_fail);
        $display("============================================================");

        $finish;
    end

endmodule