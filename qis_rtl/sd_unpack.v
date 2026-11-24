// sd_unpack.v - superdigit unpacker
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module sd_unpack (
    input  wire [`HR_SD_W-1:0] d,
    output wire [`HR_E_W-1:0] e,
    output wire [`HR_T_W-1:0] t,
    output wire [`HR_M_W-1:0] m,
    output wire [`HR_P_W-1:0] p
);
    wire [`HR_SD_W-1:0] d_m;
    assign d_m = d % 6;
    assign e = d_m % 2;
    assign t = d_m / 2;
    assign m = (d / 6) % 2;
    assign p = d / 12;
endmodule
