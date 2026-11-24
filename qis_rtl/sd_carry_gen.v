// sd_carry_gen.v - PARAMETERISED mixed-radix carry engine
//
// One module, any superdigit alphabet: the base is the product of the peer
// physical-domain radices, and nothing here assumes 48 or four domains.
//
//     parameter BASE = 48    // product of the domain radices
//     parameter N    = 5     // superdigits in the datapath
//     parameter SW   = $clog2(BASE)
//
// op = 0  ADD    forward carry over (g, p)
// op = 1  ACC    fixed-point fraction accumulate: digit 0 is B^0 and digit k is
//                B^-k, so the carry runs DOWNWARD.  The same doubling structure
//                serves it, fed with reversed generate/propagate vectors; the
//                carry reported is the carry out of digit 0.
//
// DIVIDER-FREE FOR EVERY BASE
//   Every addend pair plus carry-in is below 3*BASE, so the quotient is in
//   {0,1,2} and needs two comparators, not a divider:
//       q = [x >= BASE] + [x >= 2*BASE]      r = x - q*BASE
//
// THE PREFIX NET IS WRITTEN AS GENERATE/ASSIGN, NOT A LOOP
//   An earlier version built the doubling tree with `for` loops inside
//   `always @(*)`.  It simulated correctly -- 24,000 co-simulation vectors passed
//   -- but synthesis showed depth growing linearly with N (28/42/73/137/265
//   levels at N=2/4/8/16/32, ~8 levels per digit): the prefix net was not being
//   built at all.  A functional test cannot catch that, which is why the carry
//   chain is measured at five widths in the `perf` stage.  The stages are now
//   explicit generate blocks whose span at stage k is exactly 2**k.
//
//   The net is inlined rather than instantiated from sd_prefix_carry.v: Yosys
//   refused to resolve a parameterised instance of it after `chparam` ("Module
//   sd_prefix_carry ... is not part of the design"), so the cross-module
//   dependency is gone for good.  sd_prefix_carry.v is kept as the standalone
//   unit on which the net's own depth was characterised.
`timescale 1ns/1ps

module sd_carry_gen #(
    parameter integer BASE = 48,
    parameter integer N    = 5,
    parameter integer SW   = $clog2(BASE)
) (
    input  wire            clk,
    input  wire            rst_n,
    input  wire            valid,
    input  wire            op,          // 0 = add, 1 = accumulate
    input  wire [N*SW-1:0] a,
    input  wire [N*SW-1:0] b,
    input  wire [N*SW-1:0] acc_in,
    output reg  [N*SW-1:0] y,
    output reg             carry_out,
    output reg             done
);
    localparam integer BASE2 = 2 * BASE;
    localparam integer LOG   = $clog2(N);

    // ---- constant-division-free reduce, exact on 0 .. 3*BASE-1 -----------
    function [SW-1:0] red;
        input [SW+1:0] x;
        begin
            red = (x >= BASE2) ? (x - BASE2)
                : (x >= BASE)  ? (x - BASE)
                :                 x[SW-1:0];
        end
    endfunction

    // ---- per-digit pair sums and generate/propagate ----------------------
    // SW+2 bits: a pair sum reaches 2*BASE-2, and truncating it to SW bits drops
    // the top of every carrying digit.
    wire [SW+1:0] ad [0:N-1];           // a + b
    wire [SW+1:0] ac [0:N-1];           // acc + a
    wire [N-1:0]  gf, pf;               // forward  g/p
    wire [N-1:0]  gr, pr;               // reversed g/p for the accumulator
    wire [N-1:0]  cinf, cinr;           // carry into each position
    wire [N*SW-1:0] y_add, y_acc;
    wire [SW+1:0] af [0:N-1];
    wire [SW+1:0] ar [0:N-1];

    genvar i, k;
    generate
        for (i = 0; i < N; i = i + 1) begin : digit
            assign ad[i] = a[i*SW +: SW] + b[i*SW +: SW];
            assign ac[i] = acc_in[i*SW +: SW] + a[i*SW +: SW];
            assign gf[i] = (ad[i] >= BASE);
            assign pf[i] = (ad[i] == BASE - 1);
            // the accumulator's chain runs the other way, so the operands are
            // presented to the same net in reversed order
            assign gr[i] = (ac[N-1-i] >= BASE);
            assign pr[i] = (ac[N-1-i] == BASE - 1);
        end
    endgenerate

    // ---- doubling tree, forward -----------------------------------------
    wire [N-1:0] gs [0:LOG];
    wire [N-1:0] ps [0:LOG];
    assign gs[0] = gf;
    assign ps[0] = pf;
    generate
        for (k = 0; k < LOG; k = k + 1) begin : fwd
            for (i = 0; i < N; i = i + 1) begin : fbit
                assign gs[k+1][i] = (i >= (1 << k))
                    ? (gs[k][i] | (ps[k][i] & gs[k][i - (1 << k)])) : gs[k][i];
                assign ps[k+1][i] = (i >= (1 << k))
                    ? (ps[k][i] & ps[k][i - (1 << k)]) : ps[k][i];
            end
        end
    endgenerate
    assign cinf[0] = 1'b0;
    generate
        for (i = 1; i < N; i = i + 1) begin : cinf_i
            assign cinf[i] = gs[LOG][i-1];
        end
    endgenerate

    // ---- doubling tree, reversed (accumulator) ---------------------------
    wire [N-1:0] gt [0:LOG];
    wire [N-1:0] pt [0:LOG];
    assign gt[0] = gr;
    assign pt[0] = pr;
    generate
        for (k = 0; k < LOG; k = k + 1) begin : rev
            for (i = 0; i < N; i = i + 1) begin : rbit
                assign gt[k+1][i] = (i >= (1 << k))
                    ? (gt[k][i] | (pt[k][i] & gt[k][i - (1 << k)])) : gt[k][i];
                assign pt[k+1][i] = (i >= (1 << k))
                    ? (pt[k][i] & pt[k][i - (1 << k)]) : pt[k][i];
            end
        end
    endgenerate
    assign cinr[0] = 1'b0;
    generate
        for (i = 1; i < N; i = i + 1) begin : cinr_i
            assign cinr[i] = gt[LOG][i-1];
        end
    endgenerate

    // ---- final digit add and reduce --------------------------------------
    generate
        for (i = 0; i < N; i = i + 1) begin : res
            assign af[i] = ad[i] + {{(SW+1){1'b0}}, cinf[i]};
            // cinr is indexed in reversed order: digit i takes the carry that the
            // digits above it generate, which is position N-1-i of the reversed net
            assign ar[i] = ac[i] + {{(SW+1){1'b0}}, cinr[N-1-i]};
            assign y_add[i*SW +: SW] = red(af[i]);
            assign y_acc[i*SW +: SW] = red(ar[i]);
        end
    endgenerate

    // The accumulator's carry out is the carry out of DIGIT 0, which in the
    // reversed net is the carry out of its top position.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            y <= {N*SW{1'b0}}; carry_out <= 1'b0; done <= 1'b0;
        end else if (valid) begin
            y         <= op ? y_acc : y_add;
            carry_out <= op ? gt[LOG][N-1] : gs[LOG][N-1];
            done      <= 1'b1;
        end else begin
            done <= 1'b0;
        end
    end
endmodule
