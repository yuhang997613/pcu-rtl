// sd_align.v - alignment node: 4 domains LSB-aligned to superdigit stream
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module sd_align #(
    parameter N = 8
) (
    input  wire [`HR_E_W*N-1:0] e_dom,
    input  wire [`HR_T_W*N-1:0] t_dom,
    input  wire [`HR_M_W*N-1:0] m_dom,
    input  wire [`HR_P_W*N-1:0] p_dom,
    output wire [`HR_SD_W*N-1:0] stream
);
    genvar k;
    generate
        for (k = 0; k < N; k = k + 1) begin : g_align
            sd_pack u_pack (
                .e(e_dom[k*`HR_E_W +: `HR_E_W]),
                .t(t_dom[k*`HR_T_W +: `HR_T_W]),
                .m(m_dom[k*`HR_M_W +: `HR_M_W]),
                .p(p_dom[k*`HR_P_W +: `HR_P_W]),
                .d(stream[k*`HR_SD_W +: `HR_SD_W])
            );
        end
    endgenerate
endmodule
