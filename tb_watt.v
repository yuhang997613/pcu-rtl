`timescale 1ns/1ps
// tb_watt.v — WATT 复域自注意力运算 Testbench
//
// 覆盖:
//   S1: 零输入 (psi_re=psi_im=0)
//   S2: 归一化基准 (psi[0]=0x7FFF, rest=0)
//   S3: 均匀输入 (全1)
//   S4: 最大输入 (全0x7FFF)
//   S5: 混合相位 (不同实/虚部组合)
//   S6: 负值输入 (符号位)
//   S7: kernel_size/head_dim 边界
//
// 用法:
//   iverilog -g2012 -o tb_watt.out stream.v tb_watt.v
//   vvp tb_watt.out
module tb_watt;

    reg clk, rst_n;
    reg [2:0]  op_type;
    reg        op_valid;
    wire       op_done;
    reg [15:0] psi_re [0:15];
    reg [15:0] psi_im [0:15];
    wire [15:0] out_re [0:15];
    wire [15:0] out_im [0:15];
    reg [3:0]  kernel_size;
    reg [3:0]  head_dim;
    reg [3:0]  pool_size;

    stream dut (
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

    integer pass_cnt, fail_cnt, i, j;

    task init_inputs;
        begin
            for (i = 0; i < 16; i = i + 1) begin
                psi_re[i] = 16'd0;
                psi_im[i] = 16'd0;
            end
            kernel_size = 4'd4;
            head_dim    = 4'd4;
            pool_size   = 4'd0;
            op_valid    = 0;
            op_type     = 3'b001;
        end
    endtask

    task run_watt;
        begin
            @(posedge clk);
            op_valid = 1;
            @(posedge clk);
            op_valid = 0;
            @(posedge clk);
        end
    endtask

    task check_nonzero;
        input [255:0] tag;
        begin
            if (op_done) begin
                for (i = 0; i < 16; i = i + 1) begin
                    if (out_re[i] !== 16'd0 || out_im[i] !== 16'd0) begin
                        $display("  [PASS] %s: out[%0d] = (0x%04X, 0x%04X)", tag, i, out_re[i], out_im[i]);
                        pass_cnt = pass_cnt + 1;
                        return;
                    end
                end
                $display("  [FAIL] %s: all outputs zero after non-zero input", tag);
                fail_cnt = fail_cnt + 1;
            end else begin
                $display("  [FAIL] %s: op_done not asserted", tag);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    initial begin
        clk = 0; rst_n = 0;
        pass_cnt = 0; fail_cnt = 0;
        init_inputs();

        repeat (4) @(posedge clk);
        rst_n = 1;
        repeat (4) @(posedge clk);

        $display("============================================================");
        $display("  WATT: 复域自注意力运算 Testbench");
        $display("  op_type=001, stream.v 组合逻辑 + 寄存器输出");
        $display("============================================================");

        // S1: 零输入
        $display("\n--- S1: Zero Input ---");
        init_inputs();
        run_watt();
        #1;
        if (op_done) begin
            for (i = 0; i < 16; i = i + 1) begin
                if (out_re[i] !== 16'd0 || out_im[i] !== 16'd0) begin
                    $display("  [FAIL] S1: out[%0d]=(0x%04X,0x%04X) expected (0,0)", i, out_re[i], out_im[i]);
                    fail_cnt = fail_cnt + 1;
                end
            end
            $display("  [PASS] S1: zero input produces zero output");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  [FAIL] S1: op_done not asserted");
            fail_cnt = fail_cnt + 1;
        end

        // S2: 单峰值输入
        $display("\n--- S2: Single Peak (psi[0]=0x7FFF) ---");
        init_inputs();
        psi_re[0] = 16'h7FFF;
        psi_im[0] = 16'h7FFF;
        run_watt();
        #1;
        check_nonzero("S2");

        // S3: 均匀输入
        $display("\n--- S3: Uniform Input (all 1) ---");
        init_inputs();
        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 16'd1;
            psi_im[i] = 16'd1;
        end
        run_watt();
        #1;
        check_nonzero("S3");

        // S4: 最大输入
        $display("\n--- S4: Max Input (all 0x7FFF) ---");
        init_inputs();
        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 16'h7FFF;
            psi_im[i] = 16'h7FFF;
        end
        run_watt();
        #1;
        check_nonzero("S4");

        // S5: 混合相位
        $display("\n--- S5: Mixed Phase ---");
        init_inputs();
        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 16'd100 * (i + 1);
            psi_im[i] = 16'd50 * (16 - i);
        end
        run_watt();
        #1;
        check_nonzero("S5");

        // S6: 负值输入
        $display("\n--- S6: Negative Values ---");
        init_inputs();
        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 16'hFFFF;  // -1
            psi_im[i] = 16'hFF00;  // -256
        end
        run_watt();
        #1;
        check_nonzero("S6");

        // S7: kernel_size/head_dim 边界
        $display("\n--- S7: kernel/head boundary ---");
        init_inputs();
        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 16'd10 * (i & 4'd7);
            psi_im[i] = 16'd5 * (i & 4'd7);
        end
        kernel_size = 4'd8;
        head_dim    = 4'd8;
        run_watt();
        #1;
        check_nonzero("S7");

        // Summary
        $display("");
        $display("============================================================");
        $display("  WATT Testbench Results: PASS=%0d FAIL=%0d", pass_cnt, fail_cnt);
        if (fail_cnt == 0)
            $display("  [FINAL: PASS]");
        else
            $display("  [FINAL: FAIL]");
        $display("============================================================");
        $finish;
    end

endmodule