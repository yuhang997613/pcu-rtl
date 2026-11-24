// tb3.v
`timescale 1ns/10ps
module tb3;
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

initial begin
clk=0; rst_n=0; pv=0; pi=0; pc=0; fc=0;
#15 rst_n=1; #10;

// T1: QWT 00_00_01_00 = 4pfx
m[0]=0;m[1]=0;m[2]=1;m[3]=0;
for(ii=0;ii<4;ii=ii+1) begin @(posedge clk); pv=1; pi=m[ii]; end
@(posedge clk) pv=0;
if(iv && f===0 && s===0) begin $display("  [PASS] T1"); pc=pc+1; end else begin $display("  [FAIL] T1: f=%b s=%b iv=%b",f,s,iv); fc=fc+1; end

// T2: QQT 00_01_10_01 = 4pfx
m[0]=0;m[1]=1;m[2]=2;m[3]=1;
for(ii=0;ii<4;ii=ii+1) begin @(posedge clk); pv=1; pi=m[ii]; end
@(posedge clk) pv=0;
if(iv && f===0 && s===1) begin $display("  [PASS] T2"); pc=pc+1; end else begin $display("  [FAIL] T2: f=%b s=%b iv=%b",f,s,iv); fc=fc+1; end

// T3: WCONV 8pfx
m[0]=1;m[1]=0;m[2]=0;m[3]=0;m[4]=0;m[5]=2;m[6]=0;m[7]=3;
for(ii=0;ii<8;ii=ii+1) begin @(posedge clk); pv=1; pi=m[ii]; end
@(posedge clk) pv=0;
if(iv && f===1 && s===0) begin $display("  [PASS] T3"); pc=pc+1; end else begin $display("  [FAIL] T3: f=%b s=%b iv=%b",f,s,iv); fc=fc+1; end

// T4: MRT 9pfx
m[0]=2;m[1]=0;m[2]=0;m[3]=0;m[4]=1;m[5]=0;m[6]=1;m[7]=0;m[8]=3;
for(ii=0;ii<9;ii=ii+1) begin @(posedge clk); pv=1; pi=m[ii]; end
@(posedge clk) pv=0;
if(iv && f===2 && s===0) begin $display("  [PASS] T4"); pc=pc+1; end else begin $display("  [FAIL] T4: f=%b s=%b iv=%b",f,s,iv); fc=fc+1; end

// T5: TTC 5pfx
m[0]=3;m[1]=0;m[2]=0;m[3]=0;m[4]=0;
for(ii=0;ii<5;ii=ii+1) begin @(posedge clk); pv=1; pi=m[ii]; end
@(posedge clk) pv=0;
if(iv && f===3 && s===0) begin $display("  [PASS] T5"); pc=pc+1; end else begin $display("  [FAIL] T5: f=%b s=%b iv=%b",f,s,iv); fc=fc+1; end

// T6: TMR 5pfx
m[0]=3;m[1]=1;m[2]=0;m[3]=2;m[4]=2;
for(ii=0;ii<5;ii=ii+1) begin @(posedge clk); pv=1; pi=m[ii]; end
@(posedge clk) pv=0;
if(iv && f===3 && s===1) begin $display("  [PASS] T6"); pc=pc+1; end else begin $display("  [FAIL] T6: f=%b s=%b iv=%b",f,s,iv); fc=fc+1; end

// T7: TQC 8pfx
m[0]=3;m[1]=2;m[2]=0;m[3]=0;m[4]=3;m[5]=0;m[6]=1;m[7]=0;
for(ii=0;ii<8;ii=ii+1) begin @(posedge clk); pv=1; pi=m[ii]; end
@(posedge clk) pv=0;
if(iv && f===3 && s===2) begin $display("  [PASS] T7"); pc=pc+1; end else begin $display("  [FAIL] T7: f=%b s=%b iv=%b",f,s,iv); fc=fc+1; end

// T8: NUKE 2pfx (11_11)
m[0]=3;m[1]=3;
for(ii=0;ii<2;ii=ii+1) begin @(posedge clk); pv=1; pi=m[ii]; end
@(posedge clk) pv=0;
if(iv && f===3 && s===3) begin $display("  [PASS] T8"); pc=pc+1; end else begin $display("  [FAIL] T8: f=%b s=%b iv=%b",f,s,iv); fc=fc+1; end

#20;
$display("\n=== CRUEL: PASS=%0d FAIL=%0d ===", pc, fc);
if(fc==0) $display("[PASS] All"); else $display("[FAIL]");
$finish;
end
endmodule
