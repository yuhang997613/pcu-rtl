// Testbench: run the wave-scheduled control loop and measure cadence.
`timescale 1ns/1ps
module tb_wave_sched;
    reg clk = 0, rst_n = 0, enable = 0;
    reg signed [15:0] target = 16'sd0;
    wire signed [15:0] x_ph, x_el, x_mg, x_qt, x_th;
    wire checkpoint;
    wire [3:0] round_cnt;

    qis_fsm_5d_wave #(.ROUNDS(12)) dut (
        .clk(clk), .rst_n(rst_n), .enable(enable), .target(target),
        .x_ph(x_ph), .x_el(x_el), .x_mg(x_mg), .x_qt(x_qt), .x_th(x_th),
        .checkpoint(checkpoint), .round_cnt(round_cnt)
    );

    always #5 clk = ~clk;

    integer cycles = 0, checkpoints = 0, f;
    integer maxabs = 0;

    always @(posedge clk) begin
        if (enable) cycles = cycles + 1;
        if (checkpoint) checkpoints = checkpoints + 1;
    end

    initial begin
        f = $fopen("wave_sched_trace.txt", "w");
        repeat (3) @(posedge clk);
        rst_n = 1;
        force dut.x_ph = 16'sd640;
        force dut.x_el = 16'sd640;
        force dut.x_mg = 16'sd640;
        force dut.x_qt = 16'sd640;
        force dut.x_th = 16'sd640;
        @(posedge clk);
        release dut.x_ph;
        release dut.x_el;
        release dut.x_mg;
        release dut.x_qt;
        release dut.x_th;
        enable = 1;
        repeat (240) @(posedge clk);
        maxabs = (x_ph < 0 ? -x_ph : x_ph);
        if ((x_el < 0 ? -x_el : x_el) > maxabs) maxabs = (x_el < 0 ? -x_el : x_el);
        if ((x_mg < 0 ? -x_mg : x_mg) > maxabs) maxabs = (x_mg < 0 ? -x_mg : x_mg);
        if ((x_qt < 0 ? -x_qt : x_qt) > maxabs) maxabs = (x_qt < 0 ? -x_qt : x_qt);
        if ((x_th < 0 ? -x_th : x_th) > maxabs) maxabs = (x_th < 0 ? -x_th : x_th);
        $fwrite(f, "cycles=%0d checkpoints=%0d final=%0d,%0d,%0d,%0d,%0d maxabs=%0d\n",
                cycles, checkpoints, x_ph, x_el, x_mg, x_qt, x_th, maxabs);
        $fclose(f);
        $display("WAVE_END cycles=%0d checkpoints=%0d cpr=%0d final=%0d,%0d,%0d,%0d,%0d maxabs=%0d",
                 cycles, checkpoints, checkpoints ? cycles / checkpoints : 0,
                 x_ph, x_el, x_mg, x_qt, x_th, maxabs);
        $finish;
    end
endmodule
