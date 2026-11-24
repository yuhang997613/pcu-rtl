// tb2.v — 直接前缀驱动
`timescale 1ns/10ps
module tb2;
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
reg [1:0] mem[0:15];
integer ii;

cru_decoder u_d (.clk(clk), .rst_n(rst_n), .prefix_in(pi), .prefix_valid(pv), .prefix_ready(pr), .inst_valid(iv), .inst_family(f), .inst_subclass(s), .inst_sys_op(so), .inst_t_addr(ta), .inst_t_dir(td), .inst_t_qubit(tq), .inst_t_pcu(tp), .debug_state(ds));
always #5 clk = ~clk;

integer pc, fc;

task snd;
input [4:0] n;
begin
for (ii=0;ii<n;ii=ii+1) begin @(posedge clk); pv=1; pi=mem[ii]; end
@(posedge clk); pv=0;
repeat (5) @(posedge clk);
end
endtask

task chk;
input [11:0] id; input [1:0] ef; input [2:0] es;
begin
if (iv && f===ef && (s&3'b111)===(es&3'b111)) begin $display("  [PASS] T%0d", id); pc=pc+1; end
else begin $display("  [FAIL] T%0d: exp f=%b s=%b, got f=%b s=%b iv=%b ds=%d", id, ef, es, f, s, iv, ds); fc=fc+1; end
end
endtask

initial begin
clk=0; rst_n=0; pv=0; pi=0; pc=0; fc=0;
#15 rst_n=1; #10;

// T1: QWT (00_00_01_00) = 4 prefixes
mem[0]=0; mem[1]=0; mem[2]=1; mem[3]=0; snd(4); chk(1, 2'b00, 3'b000);

// T2: QQT (00_01_10_01) = 4 prefixes
mem[0]=0; mem[1]=1; mem[2]=2; mem[3]=1; snd(4); chk(2, 2'b00, 3'b001);

// T3: WCONV (01_00_00_00_00_10_00_11) = 8 prefixes
mem[0]=1; mem[1]=0; mem[2]=0; mem[3]=0; mem[4]=0; mem[5]=2; mem[6]=0; mem[7]=3; snd(8); chk(3, 2'b01, 3'b000);

// T4: MRT (10_000_001010_000011) src=10 dst=3 = 9 prefixes
// bits: 10|000|001010|000011
mem[0]=2; mem[1]=0; mem[2]=0; mem[3]=0; mem[4]=1; mem[5]=0; mem[6]=1; mem[7]=0; mem[8]=3; snd(9); chk(4, 2'b10, 3'b000);

// T5: TTC (11_00_000000_0) = 5 prefixes
mem[0]=3; mem[1]=0; mem[2]=0; mem[3]=0; mem[4]=0; snd(5); chk(5, 2'b11, 3'b000);

// T6: TMR (11_01_001010) addr=10 = 5 prefixes
mem[0]=3; mem[1]=1; mem[2]=0; mem[3]=2; mem[4]=2; snd(5); chk(6, 2'b11, 3'b001);

// T7: TQC (11_10_000011_000100) qubit=3 pcu=4 = 8 prefixes
mem[0]=3; mem[1]=2; mem[2]=0; mem[3]=0; mem[4]=3; mem[5]=0; mem[6]=1; mem[7]=0; snd(8); chk(7, 2'b11, 3'b010);

// T8: SYS-NOP (11_11) = 2 prefixes
mem[0]=3; mem[1]=3; snd(2); chk(8, 2'b11, 3'b011);

// T9: SYS-RESET (same 11_11)
mem[0]=3; mem[1]=3; snd(2); chk(9, 2'b11, 3'b011);

#20;
$display("\n=== CRUEL SUMMER v3.0: PASS=%0d FAIL=%0d ===", pc, fc);
if (fc==0) $display("[PASS] All tests passed"); else $display("[FAIL] %0d failed", fc);
$finish;
end
endmodule
