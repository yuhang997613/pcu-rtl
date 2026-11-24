// sd_adder_hd.v - high-dimensional carry adder
// D0 (domain-internal) carry absorbed in superdigit packing;
// D2 (log-exponent) carry precomputed; D1 propagates net carry only.
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module sd_adder_hd #(
    parameter N = 8
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire                  valid,
    input  wire [`HR_SD_W*N-1:0] a,
    input  wire [`HR_SD_W*N-1:0] b,
    output reg  [`HR_SD_W*N-1:0] sum,
    output reg  [`HR_SD_W-1:0]   carry_out,
    output reg                  done
);
    integer k;
    // D0/D2 carry absorbed in parallel (combinational), D1 net carry propagates
    reg [`HR_SD_W-1:0] d1_carry [0:N];
    reg [`HR_SD_W-1:0] digit [0:N-1];

    always @(*) begin
        d1_carry[0] = 0;
        for (k = 0; k < N; k = k + 1) begin
            // D1 net carry only (D0/D2 absorbed inside superdigit)
            digit[k] = (a[k*`HR_SD_W +: `HR_SD_W] + b[k*`HR_SD_W +: `HR_SD_W] + d1_carry[k]) % `HR_BASE;
            d1_carry[k+1] = ((a[k*`HR_SD_W +: `HR_SD_W] + b[k*`HR_SD_W +: `HR_SD_W] + d1_carry[k]) >= `HR_BASE) ? 1'b1 : 1'b0;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sum <= 0; carry_out <= 0; done <= 0;
        end else if (valid) begin
            for (k = 0; k < N; k = k + 1) sum[k*`HR_SD_W +: `HR_SD_W] <= digit[k];
            carry_out <= d1_carry[N];
            done <= 1'b1;
        end else begin
            done <= 1'b0;
        end
    end
endmodule
