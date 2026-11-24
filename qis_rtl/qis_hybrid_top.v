// qis_hybrid_top.v - unified super-radix top (QIS SCALAR family compatible)
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module qis_hybrid_top #(
    parameter N = 8
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire [3:0]            op,
    input  wire [`HR_SD_W*N-1:0] a,
    input  wire [`HR_SD_W*N-1:0] b,
    input  wire [`HR_SD_W-1:0]   scalar,
    output reg  [`HR_SD_W*N-1:0] result,
    output reg  [`HR_SD_W-1:0]   carry_out,
    output reg                  done
);
    integer k;
    reg [`HR_SD_W-1:0] acc [0:N-1];
    reg [`HR_SD_W-1:0] carry;

    always @(*) begin
        for (k = 0; k < N; k = k + 1) acc[k] = a[k*`HR_SD_W +: `HR_SD_W];
        carry = 0;
        if (op == 4'd1) begin
            carry = 0;
            for (k = 0; k < N; k = k + 1) begin
                acc[k] = (a[k*`HR_SD_W +: `HR_SD_W] + b[k*`HR_SD_W +: `HR_SD_W] + carry) % `HR_BASE;
                carry  = ((a[k*`HR_SD_W +: `HR_SD_W] + b[k*`HR_SD_W +: `HR_SD_W] + carry) >= `HR_BASE) ? 1'b1 : 1'b0;
            end
        end else if (op == 4'd2) begin
            carry = 0;
            for (k = 0; k < N; k = k + 1) begin
                acc[k] = (a[k*`HR_SD_W +: `HR_SD_W] * scalar + carry) % `HR_BASE;
                carry  = (a[k*`HR_SD_W +: `HR_SD_W] * scalar + carry) / `HR_BASE;
            end
        end else if (op == 4'd3) begin
            // MAX: 数值比较 (高位优先), 结果为较大者完整序列
            for (k = 0; k < N; k = k + 1) begin
                acc[k] = (a[k*`HR_SD_W +: `HR_SD_W] > b[k*`HR_SD_W +: `HR_SD_W])
                         ? a[k*`HR_SD_W +: `HR_SD_W] : b[k*`HR_SD_W +: `HR_SD_W];
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            result <= 0; carry_out <= 0; done <= 0;
        end else begin
            for (k = 0; k < N; k = k + 1) result[k*`HR_SD_W +: `HR_SD_W] <= acc[k];
            carry_out <= carry;
            done <= 1'b1;
        end
    end
endmodule
