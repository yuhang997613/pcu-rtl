# Generate clean cru_decoder.v
import os
d = "/mnt/c/Users/lenovo/WorkBuddy/Claw/brain/WeaveSummer"
code = """module cru_decoder (input clk, rst_n, input [1:0] prefix_in, input prefix_valid, output reg prefix_ready, output reg inst_valid, output reg [1:0] inst_family, output reg [2:0] inst_subclass, output reg [7:0] debug_state);
reg [3:0] state, ns; reg [15:0] bb; reg [3:0] bp;
assign debug_state = state;
localparam [3:0] SI=0, SF=1, SQ1=2, SQ2=3, SW1=4, SW2=5, SM1=6, SM2=7, SM3=8, SMT=9, SS=10, SD=11;
always @(posedge clk or negedge rst_n) begin
  if (!rst_n) begin state<=SI; bb<=0; bp<=0; inst_valid<=0; prefix_ready<=1; end
  else begin
    state <= ns;
    if (prefix_valid & prefix_ready) begin bb[bp +:2] <= prefix_in; bp <= bp + 2; end
    inst_valid <= 0;
    prefix_ready <= 1;
    if ((ns == SD) & (state != SD)) inst_valid <= 1;
    if (state == SS) inst_valid <= 1;
    if (state == SD) prefix_ready <= 1;
  end
end
always @(*) begin
  ns = state;
  case (state)
    SI: if (prefix_valid) ns=SF;
    SF: if (prefix_valid) case (bb[1:0]) 0:ns=SQ1; 1:ns=SW1; 2:ns=SM1; 3:ns=SS; endcase
    SQ1: if (prefix_valid) ns=SQ2;
    SQ2: if (prefix_valid) ns=SD;
    SW1: if (prefix_valid) ns=SW2;
    SW2: if (prefix_valid) ns=SD;
    SM1: if (prefix_valid) ns=SM2;
    SM2: if (prefix_valid) ns=SM3;
    SM3: if (prefix_valid) case (bb[4:2]) 1:ns=SMT; 2:ns=SMT; 4:ns=SMT; default:ns=SD; endcase
    SMT: if (prefix_valid) ns=SD;
    SS: ns=SD;
    SD: ns=SI;
  endcase
end
always @(*) begin
  inst_family = bb[1:0]; inst_subclass = 0;
  if (state==SD) case (bb[1:0])
    0: inst_subclass = {1'b0,bb[3:2]};
    1: inst_subclass = {1'b0,bb[3:2]};
    2: inst_subclass = bb[4:2];
    3: inst_subclass = {1'b0,bb[3:2]};
  endcase
end
endmodule
"""
with open(d + "/cru_decoder.v", "w", newline="\n") as f:
    f.write(code)
print("DECODER_GENERATED")
