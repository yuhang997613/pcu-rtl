`timescale 1ns/1ps
module tb_th;
  reg clk=0, rst_n=0;
  wire [7:0] t_out, dt_total, hk, t1, t2;
  wire crit, stable; wire [31:0] id;
  qtm_thermal dut(.clk(clk),.rst_n(rst_n),.delta_t_optical(8'd10),.delta_t_joule(8'd5),
    .delta_t_quench(8'd3),.coolant_flow_rate(4'd6),.microchannel_on(1'b1),.ambient_temp(8'd27),
    .th_trip_crit(8'd105),.temperature_out(t_out),.delta_t_total(dt_total),.th_alarm_crit(crit),
    .th_stable(stable),.hk_temp_factor(hk),.t1_factor(t1),.t2_factor(t2),.pcu_thermal_id(id));
  always #5 clk=~clk;
  initial begin
    repeat(3) @(posedge clk); rst_n=1;
    repeat(10) @(posedge clk);
    $display("TH temp=%0d hk=%0d t1=%0d t2=%0d", t_out, hk, t1, t2);
    $finish;
  end
endmodule