/*
 * tb_wave.v — A1: stream.v 波场运算 Golden Data 交叉验证 testbench
 * ================================================================
 * 覆盖: WCONV(7种kernel) / WATT(4种dim) / WPOOL(5种pool)
 * 新增: T10-T12 使用 Python wave_golden.py 生成的 golden data 进行逐元素比较
 * 时序: op_valid -> 1 cycle -> op_done
 *
 * Golden data 生成:
 *   python wave_golden.py --gen-hex
 *   (输出到 ./golden/ 目录)
 *
 * 用法:
 *   iverilog -g2012 -o tb_wave.out stream.v tb_wave.v
 *   vvp tb_wave.out
 */

`timescale 1ns / 1ps

module tb_wave;

    reg clk, rst_n;
    reg [2:0]  op_type;
    reg        op_valid;
    wire       op_done;
    reg  [15:0] psi_re [0:15];
    reg  [15:0] psi_im [0:15];
    wire [15:0] out_re[0:15];
    wire [15:0] out_im[0:15];
    reg  [3:0]  kernel_size;
    reg  [3:0]  head_dim;
    reg  [3:0]  pool_size;

    stream u_dut (
        .clk(clk), .rst_n(rst_n),
        .op_type(op_type),
        .op_valid(op_valid),
        .op_done(op_done),
        .psi_re(psi_re),
        .psi_im(psi_im),
        .out_re(out_re),
        .out_im(out_im),
        .kernel_size(kernel_size),
        .head_dim(head_dim),
        .pool_size(pool_size)
    );

    always #5 clk = ~clk;

    integer test_pass, test_fail;
    integer i;

    // ── 已知测试数据集 (Q8.8定点) ──
    task load_known_data;
    begin
        psi_re[0]  = 16'h0080;  psi_im[0]  = 16'h0100;  // 0.5 + 1.0i
        psi_re[1]  = 16'hFFB3;  psi_im[1]  = 16'h00CD;  // -0.3 + 0.8i
        psi_re[2]  = 16'h0133;  psi_im[2]  = 16'hFF80;  // 1.2 - 0.5i
        psi_re[3]  = 16'hFF33;  psi_im[3]  = 16'h004D;  // -0.8 + 0.3i
        psi_re[4]  = 16'h001A;  psi_im[4]  = 16'hFECC;  // 0.1 - 1.2i
        psi_re[5]  = 16'h0200;  psi_im[5]  = 16'h001A;  // 2.0 + 0.1i
        psi_re[6]  = 16'hFE80;  psi_im[6]  = 16'hFF4D;  // -1.5 - 0.7i
        psi_re[7]  = 16'h009A;  psi_im[7]  = 16'h0180;  // 0.6 + 1.5i
        psi_re[8]  = 16'hFFCD;  psi_im[8]  = 16'hFF1A;  // -0.2 - 0.9i
        psi_re[9]  = 16'h00E6;  psi_im[9]  = 16'h0066;  // 0.9 + 0.4i
        psi_re[10] = 16'hFEE6;  psi_im[10] = 16'h009A;  // -1.1 + 0.6i
        psi_re[11] = 16'h004D;  psi_im[11] = 16'hFFCD;  // 0.3 - 0.2i
        psi_re[12] = 16'h0180;  psi_im[12] = 16'h011A;  // 1.5 + 1.1i
        psi_re[13] = 16'hFF4D;  psi_im[13] = 16'hFF9A;  // -0.7 - 0.4i
        psi_re[14] = 16'h0066;  psi_im[14] = 16'h00B3;  // 0.4 + 0.7i
        psi_re[15] = 16'hFEB3;  psi_im[15] = 16'h0080;  // -1.3 + 0.5i
    end
    endtask

    // ── 执行指定WOP并等待op_done ──
    task run_wop;
        input [2:0]  op;
        input [3:0]  param;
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
        while (!op_done && cycle < 40) begin
            @(posedge clk);
            cycle = cycle + 1;
        end
        // op_done 在 op_valid=1 的同周期被断言,
        // 在 next posedge 被清除, 因此不再额外等待
    end
    endtask

    // ── 检查输出是否非零 ──
    function integer check_nonzero;
        input integer max_idx;
        integer k;
    begin
        check_nonzero = 1;
        for (k = 0; k < max_idx; k = k + 1) begin
            if (out_re[k] != 0 || out_im[k] != 0)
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

    // ── 检查单个输出值 ──
    function integer check_value;
        input integer idx;
        input [15:0] expected_re;
        input [15:0] expected_im;
    begin
        if (out_re[idx] !== expected_re || out_im[idx] !== expected_im) begin
            $display("  [FAIL] out[%0d]: expected re=0x%04X im=0x%04X, got re=0x%04X im=0x%04X",
                     idx, expected_re, expected_im, out_re[idx], out_im[idx]);
            check_value = 1;
        end else begin
            check_value = 0;
        end
    end
    endfunction

    // ── Golden Data 交叉验证 ──
    reg [15:0] golden_re [0:15];
    reg [15:0] golden_im [0:15];

    // 加载 golden data hex 文件 (格式: 前16行=re, 后16行=im)
    // 2026-08-15: 修复 $readmemh 越界读取 (golden_im 内存仅 16 项, 原代码读 [16:31] 直接越界 → im 全 X)
    reg [15:0] golden_tmp [0:31];
    task load_golden;
        input [8*64:1] filename;
        integer fi;
        integer k;
    begin
        $readmemh(filename, golden_tmp, 0, 31);
        for (k = 0; k < 16; k = k + 1) begin
            golden_re[k] = golden_tmp[k];
            golden_im[k] = golden_tmp[16 + k];
        end
    end
    endtask

    // 逐元素比较 RTL 输出 vs Golden Data
    function integer check_golden;
        input integer max_idx;
        input [8*32:1] tag;
        integer k;
        integer errs;
    begin
        errs = 0;
        for (k = 0; k < max_idx; k = k + 1) begin
            if (out_re[k] !== golden_re[k] || out_im[k] !== golden_im[k]) begin
                if (errs < 4) begin  // 最多显示 4 个错误
                    $display("  [FAIL] %0s[%0d]: expected re=0x%04X im=0x%04X, got re=0x%04X im=0x%04X",
                             tag, k, golden_re[k], golden_im[k], out_re[k], out_im[k]);
                end
                errs = errs + 1;
            end
        end
        if (errs > 4)
            $display("  ... and %0d more mismatches", errs - 4);
        check_golden = (errs > 0) ? 1 : 0;
    end
    endfunction

    // ════════════════════════════════════════════════════════
    //  测试用例
    // ════════════════════════════════════════════════════════

    initial begin
        $display("============================================================");
        $display("  tb_wave: stream.v 波场运算 遍历测试");
        $display("============================================================");

        clk = 0; rst_n = 0;
        op_type = 3'b000; op_valid = 1'b0;
        kernel_size = 4'd4; head_dim = 4'd8; pool_size = 4'd2;
        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 0; psi_im[i] = 0;
        end
        test_pass = 0; test_fail = 0;

        #20 rst_n = 1;
        #10;

        // ── T1: WCONV 多kernel测试 ──
        $display("  T1: WCONV 波场干涉卷积 (kernel=1,2,3,5,8,16)");
        load_known_data;

        begin
            reg [3:0] ks;
            for (ks = 0; ks < 6; ks = ks + 1) begin
                case (ks)
                    0: kernel_size = 4'd1;
                    1: kernel_size = 4'd2;
                    2: kernel_size = 4'd3;
                    3: kernel_size = 4'd5;
                    4: kernel_size = 4'd8;
                    5: kernel_size = 4'd15;  // max 4-bit, 4'd16 wraps to 0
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
                    4: pool_size = 4'd15;  // max 4-bit, 4'd16 wraps to 0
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
        if (out_re[0] == 0 && out_im[0] == 0) begin
            $display("  [PASS] After reset: outputs zero");
            test_pass = test_pass + 1;
        end else begin
            $display("  [FAIL] After reset: out[0] re=0x%04X im=0x%04X", out_re[0], out_im[0]);
            test_fail = test_fail + 1;
        end
        rst_n = 1;
        #10;

        // ── T6: 全零输入 → 全零输出 ──
        $display("\n  T6: 全零输入");
        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 0; psi_im[i] = 0;
        end
        run_wop(3'b000, 4'd4);
        begin
            integer all_zero;
            all_zero = 1;
            for (i = 0; i < 16; i = i + 1) begin
                if (out_re[i] != 0 || out_im[i] != 0) all_zero = 0;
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
        load_known_data;
        run_wop(3'b000, 4'd5);
        begin
            integer all_ok;
            all_ok = 1;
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
            psi_re[i] = 16'h7FFF;
            psi_im[i] = 16'h7FFF;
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

        // ── T10: WCONV Golden Data 交叉验证 (所有kernel) ──
        $display("\n  T10: WCONV Golden Data Cross-Validation (7 kernels)");
        begin
            reg [3:0] ks;
            reg [255:0] gfname;
            for (ks = 0; ks < 7; ks = ks + 1) begin
                case (ks)
                    0: kernel_size = 4'd1;
                    1: kernel_size = 4'd2;
                    2: kernel_size = 4'd3;
                    3: kernel_size = 4'd4;
                    4: kernel_size = 4'd5;
                    5: kernel_size = 4'd8;
                    6: kernel_size = 4'd15;
                endcase
                $sformat(gfname, "golden/wconv_k%0d.hex", kernel_size);
                load_golden(gfname);
                load_known_data;
                run_wop(3'b000, kernel_size);
                if (op_done && check_golden(16, "WCONV") == 0) begin
                    $display("  [PASS] WCONV k=%0d: RTL == Golden", kernel_size);
                    test_pass = test_pass + 1;
                end else begin
                    $display("  [FAIL] WCONV k=%0d: mismatch or op_done=%0d", kernel_size, op_done);
                    test_fail = test_fail + 1;
                end
            end
        end

        // ── T11: WATT Golden Data 交叉验证 ──
        $display("\n  T11: WATT Golden Data Cross-Validation (4 dims)");
        begin
            reg [3:0] hd;
            reg [255:0] gfname;
            for (hd = 0; hd < 4; hd = hd + 1) begin
                case (hd)
                    0: head_dim = 4'd1;
                    1: head_dim = 4'd4;
                    2: head_dim = 4'd8;
                    3: head_dim = 4'd16;
                endcase
                $sformat(gfname, "golden/watt_h%0d.hex", head_dim);
                load_golden(gfname);
                load_known_data;
                run_wop(3'b001, head_dim);
                if (op_done && check_golden(16, "WATT") == 0) begin
                    $display("  [PASS] WATT h=%0d: RTL == Golden", head_dim);
                    test_pass = test_pass + 1;
                end else begin
                    $display("  [FAIL] WATT h=%0d: mismatch or op_done=%0d", head_dim, op_done);
                    test_fail = test_fail + 1;
                end
            end
        end

        // ── T12: WPOOL Golden Data 交叉验证 ──
        $display("\n  T12: WPOOL Golden Data Cross-Validation (5 pool sizes)");
        begin
            reg [3:0] psz;
            reg [255:0] gfname;
            for (psz = 0; psz < 5; psz = psz + 1) begin
                case (psz)
                    0: pool_size = 4'd1;
                    1: pool_size = 4'd2;
                    2: pool_size = 4'd4;
                    3: pool_size = 4'd8;
                    4: pool_size = 4'd15;
                endcase
                $sformat(gfname, "golden/wpool_p%0d.hex", pool_size);
                load_golden(gfname);
                load_known_data;
                run_wop(3'b010, pool_size);
                // WPOOL: 只比较有效输出 (16/pool_size 个元素)
                if (op_done && check_golden(16 / pool_size, "WPOOL") == 0) begin
                    $display("  [PASS] WPOOL p=%0d: RTL == Golden", pool_size);
                    test_pass = test_pass + 1;
                end else begin
                    $display("  [FAIL] WPOOL p=%0d: mismatch or op_done=%0d", pool_size, op_done);
                    test_fail = test_fail + 1;
                end
            end
        end

        // ═══════════════════════════════════════════════════
        $display("\n============================================================");
        $display("  A1 Stream WOP: TOTAL PASS=%0d FAIL=%0d", test_pass, test_fail);
        if (test_fail == 0)
            $display("  [FINAL: PASS] 波场运算 全面验证通过!");
        else
            $display("  [FINAL: FAIL] 存在 %0d 项失败!", test_fail);
        $display("============================================================");

        $finish;
    end

endmodule