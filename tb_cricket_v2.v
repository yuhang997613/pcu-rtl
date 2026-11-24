/*
 * tb_cricket_v2.v — QISv2 前缀解码器测试平台 (v2.1)
 * 
 * 测试向量与编码器 qsl_compiler_v2.py 保持一致
 * 字节喂入顺序: MSB-first (每个字节 bit7→bit0)
 *
 * 用法 (需要 iverilog):
 *   iverilog -o tb_cricket_v2 cricket_v2.v tb_cricket_v2.v
 *   vvp tb_cricket_v2
 */

`timescale 1ns / 1ps

module tb_cricket_v2;

    reg        clk;
    reg        rst_n;
    reg  [1:0] prefix_in;
    reg        prefix_valid;
    wire       prefix_ready;
    wire       inst_valid;
    wire [1:0] inst_family;
    wire [2:0] inst_subclass;
    wire [7:0] inst_opA;
    wire [7:0] inst_opB;
    wire [7:0] inst_opC;
    wire [7:0] debug_state;

    integer    test_num;
    integer    inst_count;
    integer    pass_cnt;
    integer    fail_cnt;
    reg  [7:0] expected_family;
    reg  [7:0] expected_subclass;
    reg  [7:0] expected_opA;
    reg  [7:0] expected_opB;
    reg  [7:0] expected_opC;

    cricket_v2 dut (
        .clk(clk),
        .rst_n(rst_n),
        .prefix_in(prefix_in),
        .prefix_valid(prefix_valid),
        .prefix_ready(prefix_ready),
        .inst_valid(inst_valid),
        .inst_family(inst_family),
        .inst_subclass(inst_subclass),
        .inst_opA(inst_opA),
        .inst_opB(inst_opB),
        .inst_opC(inst_opC),
        .debug_state(debug_state)
    );

    always #5 clk = ~clk;

    task feed_2bit;
        input [1:0] bits;
        begin
            @(negedge clk);
            prefix_in = bits;
            prefix_valid = 1'b1;
            @(posedge clk);
            while (!prefix_ready) @(posedge clk);
        end
    endtask

    task feed_byte;
        input [7:0] byte_val;
        begin
            feed_2bit(byte_val[7:6]);
            feed_2bit(byte_val[5:4]);
            feed_2bit(byte_val[3:2]);
            feed_2bit(byte_val[1:0]);
        end
    endtask

    task wait_inst;
        begin
            while (!inst_valid) @(posedge clk);
            inst_count = inst_count + 1;
        end
    endtask

    task check_inst;
        input [7:0] exp_family;
        input [7:0] exp_subclass;
        input [7:0] exp_opA;
        input [7:0] exp_opB;
        input [7:0] exp_opC;
        begin
            if (inst_family != exp_family[1:0] ||
                inst_subclass != exp_subclass[2:0] ||
                inst_opA != exp_opA ||
                inst_opB != exp_opB ||
                inst_opC != exp_opC) begin
                $display("    [FAIL] family=%0d sub=%0d opA=0x%02x opB=0x%02x opC=0x%02x (exp f=%0d s=%0d A=0x%02x B=0x%02x C=0x%02x)",
                    inst_family, inst_subclass, inst_opA, inst_opB, inst_opC,
                    exp_family, exp_subclass, exp_opA, exp_opB, exp_opC);
                fail_cnt = fail_cnt + 1;
            end else begin
                $display("    [PASS] f=%0d s=%0d opA=0x%02x opB=0x%02x opC=0x%02x",
                    inst_family, inst_subclass, inst_opA, inst_opB, inst_opC);
                pass_cnt = pass_cnt + 1;
            end
        end
    endtask

    task test_qop;
        input [1:0] subclass;
        input [1:0] quant;
        input [1:0] poff;
        input [15:0] dim;
        begin
            $display("  TEST QOP sub=%0d q=%0d p=%0d dim=%0d", subclass, quant, poff, dim);
            feed_byte({2'b00, subclass, quant, poff});
            feed_byte(dim[15:8]);
            feed_byte(dim[7:0]);
            feed_byte(8'h00);
            wait_inst;
            check_inst(0, {1'b0, subclass}, dim[15:8], dim[7:0], 0);
        end
    endtask

    task test_wop;
        input [1:0] subclass;
        input [3:0] head;
        input [3:0] tail;
        input [3:0] param;
        begin
            $display("  TEST WOP sub=%0d h=%0d t=%0d p=%0d", subclass, head, tail, param);
            feed_byte({2'b01, subclass, head});
            feed_byte({tail, param});
            wait_inst;
            check_inst(1, {1'b0, subclass}, {tail, param}, 0, 0);
        end
    endtask

    task test_mop;
        input [2:0] subclass;
        input [2:0] src_hi;
        input [2:0] src_lo;
        input [2:0] dst;
        input [15:0] extra;
        input [7:0] kps;
        begin
            $display("  TEST MOP sub=%0d extra=0x%04x kps=%0d", subclass, extra, kps);
            feed_byte({2'b10, subclass, src_hi});
            feed_byte({src_lo, dst, 2'b00});
            feed_byte(extra[15:8]);
            feed_byte(extra[7:0]);
            if (subclass >= 4)
                feed_byte(kps);
            wait_inst;
            check_inst(2, subclass, extra[15:8], extra[7:0],
                       (subclass >= 4) ? kps : 0);
        end
    endtask

    task test_ttc;
        input        direction;
        input [2:0]  qubit;
        begin
            $display("  TEST TTC dir=%0d q=%0d", direction, qubit);
            feed_byte({2'b11, 2'b00, direction, qubit});
            wait_inst;
            check_inst(3, 0, 0, 0, 0);
        end
    endtask

    task test_tmr;
        input [11:0] addr;
        input [15:0] dim;
        begin
            $display("  TEST TMR addr=0x%03x dim=%0d", addr, dim);
            feed_byte({2'b11, 2'b01, addr[11:8]});
            feed_byte(addr[7:0]);
            feed_byte(dim[15:8]);
            feed_byte(dim[7:0]);
            wait_inst;
            check_inst(3, 1, addr[7:0], dim[15:8], dim[7:0]);
        end
    endtask

    task test_tqc;
        input [5:0] qubit;
        begin
            $display("  TEST TQC q=%0d", qubit);
            feed_byte({2'b11, 2'b10, qubit[3:0]});
            wait_inst;
            check_inst(3, 2, 0, 0, 0);
        end
    endtask

    task test_sys;
        input [3:0] sys_op;
        begin
            $display("  TEST SYS op=%0d", sys_op);
            feed_byte({2'b11, 2'b11, sys_op});
            wait_inst;
            check_inst(3, 3, sys_op, 0, 0);
        end
    endtask

    initial begin
        $display("\n=== Cricket v2 RTL Decoder Testbench v2.1 ===\n");

        clk = 0;
        rst_n = 0;
        prefix_in = 2'b00;
        prefix_valid = 1'b0;
        test_num = 0;
        inst_count = 0;
        pass_cnt = 0;
        fail_cnt = 0;

        #20 rst_n = 1;
        #10;

        // ── QOP tests (4 bytes each) ──
        test_qop(2'd0, 2'd1, 2'd0, 16'd64);     // LOAD/QWT dim=64
        test_qop(2'd1, 2'd1, 2'd0, 16'd256);    // QQT dim=256
        test_qop(2'd2, 2'd1, 2'd0, 16'd128);    // QFT dim=128
        test_qop(2'd3, 2'd0, 2'd0, 16'd32);     // ENERGY dim=32
        test_qop(2'd3, 2'd1, 2'd0, 16'd128);    // SIN dim=128
        test_qop(2'd3, 2'd1, 2'd1, 16'd128);    // COS dim=128
        test_qop(2'd1, 2'd2, 2'd1, 16'd64);     // FFT dim=64
        test_qop(2'd2, 2'd2, 2'd2, 16'd64);     // IFFT dim=64

        // ── WOP tests (2 bytes each) ──
        test_wop(2'd0, 4'd8, 4'd8, 4'd3);       // WCONV head=8 tail=8 k=3
        test_wop(2'd1, 4'd4, 4'd4, 4'd4);       // WATT head=4 tail=4 hd=4
        test_wop(2'd2, 4'd0, 4'd0, 4'd2);       // WPOOL ps=2
        test_wop(2'd3, 4'd2, 4'd2, 4'd0);       // WMIX

        // ── MOP tests ──
        test_mop(3'd0, 3'd0, 3'd0, 3'd0, 16'd0, 8'd0);     // MRT
        test_mop(3'd1, 3'd0, 3'd0, 3'd0, 16'd0, 8'd0);     // MQX
        test_mop(3'd2, 3'd0, 3'd0, 3'd0, 16'd256, 8'd0);   // MMV extra=256
        test_mop(3'd3, 3'd0, 3'd0, 3'd0, 16'd0, 8'd0);     // MCL
        test_mop(3'd4, 3'd0, 3'd0, 3'd0, 16'h0808, 8'd3);  // WCONV2D 8x8 k=3
        test_mop(3'd5, 3'd0, 3'd0, 3'd0, 16'h0606, 8'd2);  // WPOOL2D 6x6 ps=2
        test_mop(3'd6, 3'd0, 3'd0, 3'd0, 16'h0303, 8'd0);  // WNORM2D 3x3

        // ── TOP tests ──
        test_ttc(1'b1, 3'd3);                  // TTC dir=1 q=3
        test_ttc(1'b0, 3'd0);                  // TTC dir=0 q=0
        test_tmr(12'h800, 16'd64);             // TMR addr=0x800 dim=64
        test_tmr(12'h860, 16'd9);              // TMR addr=0x860 dim=9
        test_tqc(6'd7);                        // TQC q=7

        // ── SYS tests ──
        test_sys(4'd0);                        // NOOP
        test_sys(4'd1);                        // SYNC
        test_sys(4'd2);                        // NUKE
        test_sys(4'd5);                        // PROBE
        test_sys(4'd6);                        // CHECK

        #20;

        $display("\n=== Results: %0d tests, %0d pass, %0d fail ===",
                 pass_cnt + fail_cnt, pass_cnt, fail_cnt);

        if (fail_cnt == 0)
            $display("  [PASS] All tests passed!\n");
        else
            $display("  [FAIL] %0d tests failed\n", fail_cnt);

        $finish;
    end

    initial begin
        $dumpfile("tb_cricket_v2.vcd");
        $dumpvars(0, tb_cricket_v2);
    end

endmodule