// Smoke test: the wave controller driving the real five-domain datapath.
`timescale 1ns/1ps
module tb_pcu_wave;
    reg clk = 0, rst_n = 0, enable = 0;

    wire [15:0] m_e_h_pair_count;
    wire [7:0]  m_temperature;
    wire [7:0]  m_h_eff;
    wire [15:0] m_read_current;
    wire [15:0] m_mx;
    wire [7:0]  m_switching_prob;
    wire        checkpoint;
    wire [3:0]  round_cnt;
    wire signed [15:0] c_ph, c_el, c_mg, c_qt, c_th;
    wire init_done, fb_active;

    qis_pcu_wave_fb dut (
        .clk(clk), .rst_n(rst_n), .enable(enable),
        .m_e_h_pair_count(m_e_h_pair_count), .m_temperature(m_temperature),
        .m_h_eff(m_h_eff), .m_read_current(m_read_current), .m_mx(m_mx),
        .m_switching_prob(m_switching_prob),
        .checkpoint(checkpoint), .round_cnt(round_cnt),
        .c_ph(c_ph), .c_el(c_el), .c_mg(c_mg), .c_qt(c_qt), .c_th(c_th), .init_done(init_done), .fb_active(fb_active)
    );

    always #5 clk = ~clk;

    integer cycles = 0, checkpoints = 0, f;
    integer temp_moved = 0;
    integer temp_first = -1;

    always @(posedge clk) begin
        if (enable) cycles = cycles + 1;
        if (checkpoint) checkpoints = checkpoints + 1;
        if (enable && m_temperature != 8'd0) begin
            if (temp_first < 0) temp_first = m_temperature;
            else if (m_temperature != temp_first) temp_moved = 1;
        end
    end

    initial begin
        f = $fopen("wave_top_trace.txt", "w");
        repeat (4) @(posedge clk);
        rst_n = 1;
        enable = 1;
        repeat (400) @(posedge clk);
        $fwrite(f, "cycles=%0d checkpoints=%0d temp=%0d eh=%0d heff=%0d read=%0d mx=%0d psw=%0d boot=%0d fb=%0d temp_moved=%0d ctrl=%0d,%0d,%0d,%0d,%0d\n", cycles, checkpoints, m_temperature, m_e_h_pair_count, m_h_eff, m_read_current, m_mx, m_switching_prob, init_done, fb_active, temp_moved, c_ph, c_el, c_mg, c_qt, c_th);
        $fclose(f);
        $display("WAVETOP_END cycles=%0d checkpoints=%0d temp=%0d eh=%0d temp_moved=%0d",
                 cycles, checkpoints, m_temperature, m_e_h_pair_count, temp_moved);
        $finish;
    end
endmodule
