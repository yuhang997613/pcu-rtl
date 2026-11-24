// tb4.v — check after #1 delta
`timescale 1ns/10ps
module tb4;
reg clk, rst_n, pv;
reg [1:0] pi;
wire pr, iv;
wire [1:0] f;
wire [2:0] s;
wire [1:0] so;
wire [5:0] ta;
wire td;
wire [5:0] tq, tp;
wire [7:0] ds;
reg [1:0] m[0:15];
integer ii;
cru_decoder u_d (.clk(clk), .rst_n(rst_n), .prefix_in(pi), .prefix_valid(pv), .prefix_ready(pr), .inst_valid(iv), .inst_family(f), .inst_subclass(s), .inst_sys_op(so), .inst_t_addr(ta), .inst_t_dir(td), .inst_t_qubit(tq), .inst_t_pcu(tp), .debug_state(ds));
always #5 clk = ~clk;
integer pc, fc;

task do_test;
input id; input [1:0] ef; input [2:0] es;
input [4:0] np;
begin
for(ii=0;ii<np;ii=ii+1) begin @(posedge clk); pv=1; pi=m[ii]; end
@(posedge clk) pv=0;
#1;
if(iv && f===ef && (s&3'b111)===(es&3'b111)) begin $display("  [PASS] T%0d",id); pc=pc+1; end
else begin $display("  [FAIL] T%0d: f=%b s=%b iv=%b ds=%d",id,f,s,iv,ds); fc=fc+1; end
repeat (3) @(posedge clk);
end
endtask

initial begin
clk=0; rst_n=0; pv=0; pi=0; pc=0; fc=0;
#15 rst_n=1; #10;

m[0]=0;m[1]=0;m[2]=1;m[3]=0; do_test(1,2'b00,3'b000,4);
m[0]=0;m[1]=1;m[2]=2;m[3]=1; do_test(2,2'b00,3'b001,4);
m[0]=1;m[1]=0;m[2]=0;m[3]=0;m[4]=0;m[5]=2;m[6]=0;m[7]=3; do_test(3,2'b01,3'b000,8);
m[0]=2;m[1]=0;m[2]=0;m[3]=0;m[4]=1;m[5]=0;m[6]=1;m[7]=0;m[8]=3; do_test(4,2'b10,3'b000,9);
m[0]=3;m[1]=0;m[2]=0;m[3]=0;m[4]=0; do_test(5,2'b11,3'b000,5);
m[0]=3;m[1]=1;m[2]=0;m[3]=2;m[4]=2; do_test(6,2'b11,3'b001,5);
m[0]=3;m[1]=2;m[2]=0;m[3]=0;m[4]=3;m[5]=0;m[6]=1;m[7]=0; do_test(7,2'b11,3'b010,8);
m[0]=3;m[1]=3; do_test(8,2'b11,3'b011,2);

#20;
$display("\n=== CRUEL: PASS=%0d FAIL=%0d ===", pc, fc);
if(fc==0) $display("[PASS]"); else $display("[FAIL]");
$finish;
end
endmodule
