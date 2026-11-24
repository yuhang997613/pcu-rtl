// QTM Core — 64 cell x 4 qubit (Verilog-2001, optimized phi)
module chessboard (
    input clk, rst_n, start,
    input [7:0] n_steps,
    input [3:0] moe_gate_sel0, moe_gate_sel1,
    input [5:0] moe_cell_map0, moe_cell_map1,
    input       multi_qubit,
    output reg [31:0] moe_phi_out0, moe_phi_out1,
    output reg done,
    output reg [7:0] debug
);
    reg [15:0] step_cnt; reg running, start_d1;
    reg [15:0] ampl0 [0:63]; reg [15:0] ampl1 [0:63];
    integer i, j;
    reg [3:0] mvm_phase;
    reg [7:0] mac_accum [0:15]; reg [5:0] mvm_cell_base;
    reg [7:0] gate_row [0:15]; reg [7:0] mvm_state [0:15];
    wire [31:0] phi_mux [0:63];
    genvar pi;
    generate for (pi=0; pi<64; pi=pi+1) begin : phi_calc
        wire [15:0] pa = ampl0[pi]; wire [15:0] pb = ampl1[pi];
        assign phi_mux[pi] = (pa==0&&pb==0)?32'h3F000000:(pb>(pa<<2))?32'h3F7D70A4:(pa>(pb<<2))?32'h3F000000:(pa>pb)?32'h3F51EB85:32'h3F6E147B;
    end endgenerate
    always @(*) begin moe_phi_out0=phi_mux[moe_cell_map0]; moe_phi_out1=phi_mux[moe_cell_map1]; end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i=0;i<64;i=i+1) begin ampl0[i]<=16'h0100; ampl1[i]<=16'h0000; end
            step_cnt<=0; done<=0; running<=0; start_d1<=0; mvm_phase<=0; mvm_cell_base<=0;
        end else begin
            start_d1<=start;
            if (start&&!start_d1&&!running) begin running<=1; step_cnt<=0; done<=0; mvm_phase<=0; mvm_cell_base<=0; end
            else if (running) begin
                if (step_cnt<n_steps) begin
                    if (multi_qubit!==1'b1) begin
                        if (moe_gate_sel0==4'd1) for (i=0;i<64;i=i+1) begin ampl0[i]<=((ampl0[i]+ampl1[i])*16'd181)>>>8; ampl1[i]<=((ampl0[i]-ampl1[i])*16'd181)>>>8; end
                        if (moe_gate_sel0==4'd2) for (i=0;i<64;i=i+1) begin ampl0[i]<=ampl1[i]; ampl1[i]<=ampl0[i]; end
                        step_cnt<=step_cnt+1;
                    end else begin
                        case (mvm_phase)
                        0: begin for (j=0;j<16;j=j+1) gate_row[j]<=8'h7F; mvm_phase<=1; for (j=0;j<4;j=j+1) begin mvm_state[j*4]<=ampl0[mvm_cell_base+j][15:8];mvm_state[j*4+1]<=ampl0[mvm_cell_base+j][7:0];mvm_state[j*4+2]<=ampl1[mvm_cell_base+j][15:8];mvm_state[j*4+3]<=ampl1[mvm_cell_base+j][7:0];end end
                        1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16: begin for (j=0;j<16;j=j+1) mac_accum[j]<=mac_accum[j]+mvm_state[mvm_phase-1]*mvm_state[j]; mvm_phase<=mvm_phase+1; end
                        17: begin for (j=0;j<4;j=j+1) begin ampl0[mvm_cell_base+j]<={mac_accum[j*4],mac_accum[j*4+1]};ampl1[mvm_cell_base+j]<={mac_accum[j*4+2],mac_accum[j*4+3]};end for (j=0;j<16;j=j+1) mac_accum[j]<=0; if (mvm_cell_base>=60) begin mvm_cell_base<=0;mvm_phase<=0;step_cnt<=step_cnt+1; end else begin mvm_cell_base<=mvm_cell_base+4;mvm_phase<=0; end end
                        endcase
                    end
                end else begin running<=0; done<=1; end
            end
            debug<=step_cnt[7:0];
        end
    end
endmodule
