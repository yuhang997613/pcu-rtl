`timescale 1ns/1ps
module tb_mag;
  reg clk=0, rst_n=0;
  wire [15:0] mx,my,mz; wire [7:0] hk_eff, psw, h_eff_em, om_em; wire [31:0] id;
  qtm_magnetic dut(.clk(clk),.rst_n(rst_n),.em_h_eff_in(8'd40),.em_omega_rabi_in(8'd50),
    .hk_temp_factor(8'd128),.spin_torque_x(8'd10),.spin_torque_y(8'd10),.mx(mx),.my(my),.mz(mz),.hk_eff(hk_eff),
    .switching_prob(psw),.h_eff_em(h_eff_em),.omega_rabi_em(om_em),.pcu_m_id(id));
  always #5 clk=~clk;
  initial begin
    repeat(3) @(posedge clk); rst_n=1;
    repeat(10) @(posedge clk);
    $display("MAG mx=%0d my=%0d mz=%0d hk=%0d psw=%0d", mx,my,mz,hk_eff,psw);
    $finish;
  end
endmodule