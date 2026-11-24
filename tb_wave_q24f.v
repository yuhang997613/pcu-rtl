// Testbench: convergence of the per-domain-format wave controller.
`timescale 1ns/1ps
module tb_wave_q24f;
    reg clk = 0, rst_n = 0, enable = 0;
    wire signed [15:0] x_ph, x_el, x_mg, x_qt, x_th;
    wire checkpoint;
    wire [3:0] round_cnt;

    qis_fsm_5d_wave_q24f #(.ROUNDS(12)) dut (
        .clk(clk), .rst_n(rst_n), .enable(enable),
        .x_ph(x_ph), .x_el(x_el), .x_mg(x_mg), .x_qt(x_qt), .x_th(x_th),
        .checkpoint(checkpoint), .round_cnt(round_cnt)
    );

    always #5 clk = ~clk;

    integer cycles = 0, checkpoints = 0, f, k;
    integer maxabs;

    always @(posedge clk) begin
        if (enable) cycles = cycles + 1;
        if (checkpoint) checkpoints = checkpoints + 1;
    end

    initial begin
        f = $fopen("wave_q24f_trace.txt", "w");
        repeat (3) @(posedge clk);
        rst_n = 1;
        // 2.5 in each domain's own Q format
        force dut.x_ph = 16'sd40960;   // 2.5 in Q1.14
        force dut.x_el = 16'sd40960;
        force dut.x_mg = 16'sd20480;   // 2.5 in Q2.13
        force dut.x_qt = 16'sd40960;
        force dut.x_th = 16'sd40960;
        @(posedge clk);
        release dut.x_ph; release dut.x_el; release dut.x_mg;
        release dut.x_qt; release dut.x_th;
        enable = 1;
        for (k = 0; k < 16; k = k + 1) begin
            repeat (25) @(posedge clk);
            maxabs = (x_ph < 0 ? -x_ph : x_ph);
            if ((x_el<0?-x_el:x_el) > maxabs) maxabs = (x_el<0?-x_el:x_el);
            if ((x_mg<0?-x_mg:x_mg) > maxabs) maxabs = (x_mg<0?-x_mg:x_mg);
            if ((x_qt<0?-x_qt:x_qt) > maxabs) maxabs = (x_qt<0?-x_qt:x_qt);
            if ((x_th<0?-x_th:x_th) > maxabs) maxabs = (x_th<0?-x_th:x_th);
            $fwrite(f, "step=%0d maxabs=%0d x=%0d,%0d,%0d,%0d,%0d\n",
                    (k+1)*25, maxabs, x_ph, x_el, x_mg, x_qt, x_th);
        end
        $fclose(f);
        $display("WAVEQ24F_END cycles=%0d checkpoints=%0d final=%0d,%0d,%0d,%0d,%0d",
                 cycles, checkpoints, x_ph, x_el, x_mg, x_qt, x_th);
        $finish;
    end
endmodule
