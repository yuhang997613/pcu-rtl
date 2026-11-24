// sd_adder_ppc_ks.v - a REAL Kogge-Stone prefix adder over the superdigit chain.
//
// Why a second module instead of fixing `sd_adder_ppc.v` in place:
//
// The released `sd_adder_ppc.v` implements a *serial* recurrence
//     carry[i] = g[i-1] | (p[i-1] & carry[i-1]);
// while its name and header claim a parallel prefix.  `ltp -noff` measures 50
// levels at N=8 and 43 at N=5 (~8.6 levels per digit), i.e. a ripple chain plus
// the divider that `% HR_BASE` elaborates to -- not a prefix net.
//
// It cannot simply be rewritten in place: an A/B run of the published flow
// (2026-10-18, `_build/ab/ab.sh`) shows that the content of this *uninstantiated*
// module changes the measured cell count of qis_pcu_hybrid_alu:
//     released serial file  -> 5,207 cells / 139 levels
//     this Kogge-Stone file -> 5,240 cells / 140 levels
// so rewriting it in place would silently move the paper's headline numbers.
// The released file is therefore kept byte-identical as evidence, and the real
// prefix implementation ships here, where it is measured on its own.
//
// Depth: ceil(log2 N) doubling stages.  The reduce is constant-division-free
// because a_i + b_i + c <= 127, so the quotient is in {0,1,2} and needs two
// comparators rather than a divider.
//
// Equivalence: `evidence/rtl_ppc/tb_sd_adder_ppc_equiv.v` drives this module and
// the released ripple `sd_adder` with identical stimulus and compares `sum` and
// `carry_out` on every vector (105,301 vectors: every digit position over its
// complete local domain against three carry contexts, plus 50,000 random
// full-width vectors).
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module sd_adder_ppc_ks #(
    parameter N = 8
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire                  valid,
    input  wire [6*N-1:0] a,
    input  wire [6*N-1:0] b,
    output reg  [6*N-1:0] sum,
    output reg  [5:0]     carry_out,
    output reg             done
);
    integer i, d;
    reg [6:0] ab    [0:N-1];   // exact a_i + b_i, 0..126
    reg [5:0] g     [0:N-1];   // generate
    reg [5:0] p     [0:N-1];   // propagate
    reg [5:0] G     [0:N-1];   // prefix generate
    reg [5:0] P     [0:N-1];   // prefix propagate
    reg [5:0] carry [0:N-1];   // carry into digit i
    reg [5:0] digit [0:N-1];

    // constant-division-free reduce of x = a_i + b_i + c <= 127
    function [5:0] mod48;
        input [7:0] x;
        begin
            mod48 = (x >= 8'd96) ? (x - 8'd96)
                  : (x >= 8'd48) ? (x - 8'd48)
                  :                x[5:0];
        end
    endfunction

    always @(*) begin
        // ---- stage 1: generate / propagate -----------------------------
        for (i = 0; i < N; i = i + 1) begin
            ab[i] = {1'b0, a[i*6 +: 6]} + {1'b0, b[i*6 +: 6]};
            g[i]  = (ab[i] >= `HR_BASE)     ? 6'd1 : 6'd0;
            p[i]  = (ab[i] == `HR_BASE - 1) ? 6'd1 : 6'd0;
            G[i]  = g[i];
            P[i]  = p[i];
        end

        // ---- stage 2: Kogge-Stone doubling, ceil(log2 N) stages --------
        // Descending index so G[i-d]/P[i-d] are the previous stage's values.
        for (d = 1; d < N; d = d * 2) begin
            for (i = N-1; i >= d; i = i - 1) begin
                G[i] = G[i] | (P[i] & G[i-d]);
                P[i] = P[i] & P[i-d];
            end
        end

        // ---- stage 3: carry-in = prefix generate of the digit below ----
        carry[0] = 6'd0;
        for (i = 1; i < N; i = i + 1) begin
            carry[i] = G[i-1];
        end

        // ---- stage 4: digit reduce (no divider) -----------------------
        for (i = 0; i < N; i = i + 1) begin
            digit[i] = mod48(ab[i] + {7'b0, (carry[i] != 0)});
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sum <= 0; carry_out <= 0; done <= 0;
        end else if (valid) begin
            for (i = 0; i < N; i = i + 1) sum[i*6 +: 6] <= digit[i];
            carry_out <= G[N-1];
            done <= 1;
        end else begin
            done <= 0;
        end
    end
endmodule
