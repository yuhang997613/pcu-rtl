`timescale 1ns/1ps
// tb_wave_unit.v — 独立验证 qis_wave_unit 的 7 条波场指令。
//
// 不做"看起来在跑"的验证: 每组用例都喂一组已知 lane, 让 DUT 算出结果后打印,
// 由 tests/ 下的**独立 Python 参考模型**逐 lane 比对。两套实现对不上就是 bug。
`default_nettype none

module tb;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    reg                     exec_valid;
    reg                     is_wopx, is_ewop;
    reg  [1:0]              wopx_op, ewop_op;
    reg  [255:0]            psi_re_in, psi_im_in;
    reg  [31:0]             a, b;
    reg  [3:0]              imm4;

    wire [255:0]            psi_re_out, psi_im_out;
    wire                    write_psi;
    wire [31:0]             gpr_result;
    wire                    write_gpr;

    qis_wave_unit #(.PSI_W(16)) u (
        .clk(clk), .rst_n(rst_n),
        .exec_valid(exec_valid), .is_wopx(is_wopx), .is_ewop(is_ewop),
        .wopx_op(wopx_op), .ewop_op(ewop_op),
        .psi_re_in(psi_re_in), .psi_im_in(psi_im_in),
        .a(a), .b(b), .imm4(imm4),
        .psi_re_out(psi_re_out), .psi_im_out(psi_im_out),
        .write_psi(write_psi), .gpr_result(gpr_result), .write_gpr(write_gpr)
    );

    integer i;
    reg [15:0] lane [0:15];

    task set_lanes;
        begin
            // lane l = 0x0100 * (l+1), im lane l = 0x0020 * (l+1)
            for (i = 0; i < 16; i = i + 1) begin
                psi_re_in[i*16 +: 16] = 16'h0100 * (i + 1);
                psi_im_in[i*16 +: 16] = 16'h0020 * (i + 1);
            end
        end
    endtask

    task dump;
        input [7:0] tag;
        begin
            $write("RESULT %0d re=", tag);
            for (i = 0; i < 16; i = i + 1) $write("%h ", psi_re_out[i*16 +: 16]);
            $write("| im=");
            for (i = 0; i < 16; i = i + 1) $write("%h ", psi_im_out[i*16 +: 16]);
            $write("| we=%b gpr=%h gprwe=%b\n", write_psi, gpr_result, write_gpr);
        end
    endtask

    initial begin
        #20 rst_n = 1;
        a = 0; b = 0; imm4 = 4'h8;
        set_lanes;

        // 1) WCONV2D
        exec_valid = 1; is_wopx = 1; is_ewop = 0; wopx_op = 2'd0; #1 dump(0);
        // 2) WPOOL2D
        wopx_op = 2'd1; #1 dump(1);
        // 3) WNORM2D
        wopx_op = 2'd2; #1 dump(2);
        // 4) WMIX
        wopx_op = 2'd3; #1 dump(3);
        // 5) EWADD
        is_wopx = 0; is_ewop = 1; ewop_op = 2'd0; #1 dump(4);
        // 6) EWMUL
        ewop_op = 2'd1; #1 dump(5);
        // 7) EWSUM
        ewop_op = 2'd2; #1 dump(6);
        // 8) 非波场指令时不得写
        exec_valid = 0; #1 dump(7);
        $finish;
    end
endmodule
`default_nettype wire
