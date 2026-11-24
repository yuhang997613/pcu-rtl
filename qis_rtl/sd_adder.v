// sd_adder.v - super-radix adder (single carry chain)
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module sd_adder #(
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
    reg [`HR_SD_W-1:0] cin;
    reg [`HR_SD_W-1:0] digit [0:N-1];
    reg [`HR_SD_W-1:0] cout;

    always @(*) begin
        cin = 0;
        for (k = 0; k < N; k = k + 1) begin
            digit[k] = (a[k*`HR_SD_W +: `HR_SD_W] + b[k*`HR_SD_W +: `HR_SD_W] + cin) % `HR_BASE;
            cout = ((a[k*`HR_SD_W +: `HR_SD_W] + b[k*`HR_SD_W +: `HR_SD_W] + cin) >= `HR_BASE) ? 1'b1 : 1'b0;
            cin = cout;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sum <= 0; carry_out <= 0; done <= 0;
        end else if (valid) begin
            for (k = 0; k < N; k = k + 1) sum[k*`HR_SD_W +: `HR_SD_W] <= digit[k];
            carry_out <= cout;
            done <= 1'b1;
        end else begin
            done <= 1'b0;
        end
    end
endmodule
