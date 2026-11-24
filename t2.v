module t2;
reg clk, rst, pv; reg [1:0] pi; wire pr, iv; wire [1:0] f; wire [2:0] s;
cru_decoder u(.clk(clk),.rst_n(rst),.prefix_in(pi),.prefix_valid(pv),.inst_valid(iv),.inst_family(f),.inst_subclass(s));
always #5 clk=~clk;
initial begin
clk=0; rst=0; pv=0; pi=0; #12 rst=1; #10;
// T1: QOP
#1 pv=1; pi=0; #10 pi=0; #10 pi=1; #10 pi=0; #10 pv=0; #50;
$display("T1 f=%b s=%b iv=%b",f,s,iv);
// T2: WOP
pv=1; pi=1; #10 pi=0; #10 pi=0; #10 pi=0; #10 pi=0; #10 pi=3; #10 pv=0; #50;
$display("T2 f=%b s=%b iv=%b",f,s,iv);
// T3: MOP
pv=1; pi=2; #10 pi=0; #10 pi=0; #10 pi=2; #10 pi=2; #10 pi=0; #10 pi=0; #10 pi=3; #10 pv=0; #50;
$display("T3 f=%b s=%b iv=%b",f,s,iv);
// T4: TOP TTC
pv=1; pi=3; #10 pi=0; #10 pi=0; #10 pi=0; #10 pi=0; #10 pv=0; #50;
$display("T4 f=%b s=%b iv=%b",f,s,iv);
// T5: TOP SYS
pv=1; pi=3; #10 pi=3; #10 pv=0; #50;
$display("T5 f=%b s=%b iv=%b",f,s,iv);
// T6: TOP SYS
pv=1; pi=3; #10 pi=3; #10 pi=0; #10 pv=0; #50;
$display("T6 f=%b s=%b iv=%b",f,s,iv);
#50 $finish;
end
endmodule
