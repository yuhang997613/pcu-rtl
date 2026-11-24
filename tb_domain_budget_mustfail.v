`timescale 1ns/1ps
// E7-3: budget enforcement must-fail (unit level; named connections, unused ports omitted)
module tb_domain_budget_mustfail;
  reg clk = 0, rst_n = 0, pcu_active = 0, sram_we = 0;
  reg [2:0]  TASK_DOMAIN = 3'd0;
  reg [5:0]  sram_waddr = 6'd0;
  reg [31:0] sram_wdata = 32'd0;
  wire [31:0] sram_rdata;
  reg  [23:0] noc_in_local=0, noc_in_n=0, noc_in_s=0, noc_in_e=0, noc_in_w=0;
  reg  [4:0]  noc_in_valid = 5'd0, noc_out_ready = 5'd0;
  wire [4:0]  noc_in_ready;
  wire [23:0] noc_out_local, noc_out_n, noc_out_s, noc_out_e, noc_out_w;
  wire [4:0]  noc_out_valid;
  always #5 clk = ~clk;
  pcu_domain_wrapper dut (
    .clk(clk), .rst_n(rst_n), .pcu_active(pcu_active), .TASK_DOMAIN(TASK_DOMAIN),
    .sram_we(sram_we), .sram_waddr(sram_waddr), .sram_wdata(sram_wdata), .sram_rdata(sram_rdata),
    .noc_in_local(noc_in_local), .noc_in_n(noc_in_n), .noc_in_s(noc_in_s), .noc_in_e(noc_in_e), .noc_in_w(noc_in_w),
    .noc_in_valid(noc_in_valid), .noc_in_ready(noc_in_ready),
    .noc_out_local(noc_out_local), .noc_out_n(noc_out_n), .noc_out_s(noc_out_s), .noc_out_e(noc_out_e), .noc_out_w(noc_out_w),
    .noc_out_valid(noc_out_valid), .noc_out_ready(noc_out_ready)
  );
  integer errors = 0;
  initial begin
    repeat (4) @(posedge clk);
    rst_n = 1;
    @(posedge clk);
    force dut.r_power     = 8'd1;
    force dut.r_fsm_steps = 4'd1;
    force dut.r_cost      = 16'd10;
    repeat (3) @(posedge clk);
    if (dut.domain_budget_violation !== 1'b1) begin
      $display("MUST-FAIL: violation not raised -> FAIL"); errors = errors + 1;
    end else $display("MUST-FAIL OK: violation raised (cost=10 > budget=1)");
    force dut.r_cost = 16'd0; force dut.r_violation = 1'b0;
    repeat (2) @(posedge clk);
    if (dut.domain_budget_violation !== 1'b0) begin
      $display("NEGATIVE: raised without overrun -> FAIL"); errors = errors + 1;
    end else $display("NEGATIVE OK: not raised without overrun");
    if (errors == 0) $display("E7-3 RESULT: PASS"); else $display("E7-3 RESULT: FAIL");
    $finish;
  end
endmodule
