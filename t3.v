module t3;
reg clk, rst, pv; reg [1:0] pi; wire pr, iv; wire [1:0] f; wire [2:0] s; wire [5:0] ta; wire td; integer pc, fc;
cru_decoder u(.clk(clk),.rst_n(rst),.prefix_in(pi),.prefix_valid(pv),.inst_valid(iv),.inst_family(f),.inst_subclass(s),.inst_t_addr(ta),.inst_t_dir(td));
always #5 clk=~clk;

task ti;
input [7:0] id; input [1:0] ef; input [2:0] es;
begin
@(posedge iv); #1;
if (f===ef && s===es) begin $display("  PASS T%0d: family=%b sub=%b",id,f,s); pc=pc+1; end
else begin $display("  FAIL T%0d: exp=%b/%b got=%b/%b",id,ef,es,f,s); fc=fc+1; end
@(negedge iv);
end
endtask

initial begin
clk=0; rst=0; pv=0; pi=0; pc=0; fc=0; #12 rst=1; #10;
// T1: QOP 00 00 01 00
pv=1;pi=0;#10 pi=0;#10 pi=1;#10 pi=0;#10 pv=0; ti(1,2'b00,3'b000);
// T2: QOP QRD 00 10 00 00
pv=1;pi=0;#10 pi=2;#10 pi=0;#10 pi=0;#10 pv=0; ti(2,2'b00,3'b010);
// T3: WOP 01 00 00 00 00 11
pv=1;pi=1;#10 pi=0;#10 pi=0;#10 pi=0;#10 pi=0;#10 pi=3;#10 pv=0; ti(3,2'b01,3'b000);
// T4: MOP MRT 10 000 001010 000011
pv=1;pi=2;#10 pi=0;#10 pi=0;#10 pi=2;#10 pi=2;#10 pi=0;#10 pi=0;#10 pi=3;#10 pv=0; ti(4,2'b10,3'b000);
// T5: TOP TTC 11 00 00 00 00
pv=1;pi=3;#10 pi=0;#10 pi=0;#10 pi=0;#10 pi=0;#10 pv=0; ti(5,2'b11,3'b000);
// T6: TOP TMR 11 01 00 10 10
pv=1;pi=3;#10 pi=1;#10 pi=0;#10 pi=2;#10 pi=2;#10 pv=0; ti(6,2'b11,3'b001);
// T7: TOP TQC 11 10 00 00 11 00 01 00
pv=1;pi=3;#10 pi=2;#10 pi=0;#10 pi=0;#10 pi=3;#10 pi=0;#10 pi=1;#10 pi=0;#10 pv=0; ti(7,2'b11,3'b010);
// T8: TOP SYS 11 11
pv=1;pi=3;#10 pi=3;#10 pv=0; ti(8,2'b11,3'b011);
#20;
$display("=== CRUEL SUMMER v3.0: PASS=%0d FAIL=%0d ===",pc,fc);
$finish;
end
endmodule
