module tb;
  reg clk = 0, rst_n = 0;
  reg [4:0] node_x = 0, node_y = 0;
  reg [79:0] flit_in_packed = 0;
  reg [4:0] flit_valid = 0;
  wire [4:0] flit_ready;
  wire [15:0] flit_out_0, flit_out_1, flit_out_2, flit_out_3, flit_out_4;
  wire [4:0] flit_out_valid;
  reg [4:0] flit_out_ready = 0;
  cru_noc uut(.clk(clk), .rst_n(rst_n), .node_x(node_x), .node_y(node_y),
              .flit_in_packed(flit_in_packed), .flit_valid(flit_valid), .flit_ready(flit_ready),
              .flit_out_0(flit_out_0), .flit_out_1(flit_out_1), .flit_out_2(flit_out_2),
              .flit_out_3(flit_out_3), .flit_out_4(flit_out_4),
              .flit_out_valid(flit_out_valid), .flit_out_ready(flit_out_ready));
  always #5 clk = ~clk;
  integer i;
  initial begin
    #10 rst_n = 1;
    // inject head flit (dest_x=1, dest_y=0 -> EAST) at port 0
    flit_in_packed[15:0] = 16'b11_000001_000000_00;
    #10 flit_valid = 5'b00001;
    #10 flit_valid = 0;
    for (i = 0; i < 40; i = i + 1) begin
      #10;
      if (flit_out_valid[3]) begin
        $display("TB PASS: EAST (port3) output at cycle %0d, data=%h ready=%b", i, flit_out_3, flit_ready[0]);
        $finish;
      end
      if (flit_out_valid != 0) $display("  cyc%0d valid=%b", i, flit_out_valid);
    end
    $display("TB: EAST not observed; final valid=%b ready=%b", flit_out_valid, flit_ready);
    $finish;
  end
endmodule
