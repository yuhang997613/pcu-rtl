// sd_fixed_acc.v - fixed-point fraction accumulator (flattened MAC)
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module sd_fixed_acc #(
    parameter N = 8,
    parameter ACC_N = 16
) (
    input  wire                      clk,
    input  wire                      rst_n,
    input  wire                      add_en,
    input  wire [`HR_SD_W*N-1:0]     operand,
    output reg  [`HR_SD_W*ACC_N-1:0] acc
);
    genvar g;
    integer gi;
    wire [`HR_SD_W-1:0] c_in [0:N];
    wire [`HR_SD_W-1:0] sum_w [0:N-1];
    // fraction: digit0 = B^0 (integer part), digit k = B^-k (low).
    // carry propagates from k=N-1 (low) up to k=0 (high); overflow to acc upper
    assign c_in[N] = 0;
    generate
        for (g = 0; g < N; g = g + 1) begin : g_add
            assign sum_w[N-1-g] = (acc[(N-1-g)*`HR_SD_W +: `HR_SD_W] + operand[(N-1-g)*`HR_SD_W +: `HR_SD_W] + c_in[N-g]) % `HR_BASE;
            assign c_in[N-1-g] = (acc[(N-1-g)*`HR_SD_W +: `HR_SD_W] + operand[(N-1-g)*`HR_SD_W +: `HR_SD_W] + c_in[N-g]) / `HR_BASE;
        end
    endgenerate

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc <= 0;
        end else if (add_en) begin
            for (gi = 0; gi < N; gi = gi + 1) acc[gi*`HR_SD_W +: `HR_SD_W] <= sum_w[gi];
            acc[N*`HR_SD_W +: `HR_SD_W] <= acc[N*`HR_SD_W +: `HR_SD_W] + c_in[0];
        end
    end
endmodule
