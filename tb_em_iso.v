`timescale 1ns/1ps
module tb_em;
  reg clk=0, rst_n=0;
  wire [7:0] h_eff, om, ph; wire act; wire [3:0] pc; wire [31:0] res, id;
  qtm_electromagnetic dut(.clk(clk),.rst_n(rst_n),.pulse_shape(3'd4),.rabi_freq(8'd100),
    .pulse_dur_ns(16'd5000),.drag_alpha(8'd0),.hk_eff_in(8'd255),.hk_factor(8'd255),.pulse_count_in(4'd4),
    .h_eff(h_eff),.omega_rabi(om),.phase_acc(ph),.emq_active(act),.pulse_count_out(pc),
    .emq_result(res),.pcu_em_id(id));
  always #5 clk=~clk;
  initial begin
    repeat(3) @(posedge clk); rst_n=1;
    repeat(10) @(posedge clk);
    $display("EM heff=%0d om=%0d act=%0d", h_eff, om, act);
    $finish;
  end
endmodule