// sd_pack.v - superdigit packer: d = e + 2t + 6m + 12p
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module sd_pack (
    input  wire [`HR_E_W-1:0] e,
    input  wire [`HR_T_W-1:0] t,
    input  wire [`HR_M_W-1:0] m,
    input  wire [`HR_P_W-1:0] p,
    output wire [`HR_SD_W-1:0] d
);
    assign d = e + (`HR_T_OFF * t) + (`HR_M_OFF * m) + (`HR_P_OFF * p);
endmodule
