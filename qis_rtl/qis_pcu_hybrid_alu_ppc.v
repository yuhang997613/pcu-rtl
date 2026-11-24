// qis_pcu_hybrid_alu_ppc.v - the INTENDED hybrid-radix PCU ALU datapath.
//
// WHY THIS FILE EXISTS
// --------------------
// The released `qis_pcu_hybrid_alu.v` writes every superdigit reduce as
//
//     hadd_out[..] = (a + b + c) % `HR_BASE;      // base-48 digit
//     s_w[i]       = (acc + a + c) % `HR_BASE;    // base-48 digit
//     c_in[i]      = (acc + a + c) / `HR_BASE;    // base-48 carry
//
// and the released prefix adder `sd_adder_ppc.v` reduces its digits the same
// way.  `HR_BASE` is an unsized decimal constant, so the Verilog expression is
// context-determined to 32 bits even though every operand is 6 bits; Yosys
// 0.33 keeps a 32x32 `$mod`/`$div` cell and techmaps it to a restoring
// divider.  Measured through the paper's flow one such reduce is 151 cells /
// 31 gate levels, and HMAC chains five of them, which is why the released
// datapath measures 135 levels against 40 for a plain 32-bit binary ALU.
//
// NO DIVIDER IS NEEDED.  The operands are superdigits, so with
//
//     x = acc_i + a_i + c     (a_i, acc_i in 0..63, c a base-48 carry in 0..2)
//
// we have x <= 128 and therefore x div 48 in {0,1,2}:
//
//     x mod 48 = x - 48*[x >= 48] - 48*[x >= 96]
//     x div 48 =     [x >= 48]    + [x >= 96]
//
// two comparators, one subtract and one 3-way mux - the constant-division-free
// form.  `sd_mod48` / `sd_div48` below are that function; they are exact on the
// whole operand range 0..128 (checked against `% 48` / `/ 48` exhaustively by
// `tb_qis_pcu_hybrid_alu_ppc.v`).
//
// TWO FURTHER DEPTH FIXES, both provably value-preserving:
//
//  * HADD's carry chain is written as the Kogge-Stone doubling recurrence
//    instead of the released serial `c[i] = g[i-1] | (p[i-1] & c[i-1])` loop.
//    Both solve the same recurrence, so c[] is identical; the prefix form gets
//    there in log2(K) steps.
//
//  * HMAC's five reduce/carry stages are genuinely serial - digit i consumes
//    the carry out of digit i+1, exactly as in the released code (whose carry
//    walks from the most significant superdigit down to digit 0).  Instead of
//    chaining five adds and five reduces, each digit precomputes its reduced
//    digit and carry for all three possible incoming carries, and the chain
//    propagates a 2-bit select through 3:1 muxes.  The precomputation uses one
//    `sd_mod48` per digit plus a two-comparator correction on the reduced
//    digit: with s0 = acc_i + a_i, r0 = s0 mod 48, q0 = s0 div 48,
//
//        (s0+1) mod 48 = (r0 == 47) ? 0     : r0+1
//        (s0+2) mod 48 = (r0 >= 46) ? r0-46 : r0+2
//        (s0+j) div 48 = q0 + [the same test as the mod case]
//
//    which holds because r0 <= 47 and so r0 + j <= 49 < 96.
//
// The opcode set, the port list, the reset, the register stage and every
// opcode's value are unchanged: for all (op, a, b, acc_in, reset history) this
// module returns exactly what `qis_pcu_hybrid_alu` returns.  The equivalence is
// evidence, not an assertion - see `tb_qis_pcu_hybrid_alu_ppc.v` and
// `qis_pcu_hybrid_alu_ppc_mutant.v` (the mutation control that must fail).
//
// Released side by side with the original: `qis_rtl/qis_pcu_hybrid_alu.v` is
// untouched evidence for the two companion submissions.
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module qis_pcu_hybrid_alu_ppc #(
    parameter N = 5   // superdigits in 32-bit datapath
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire [4:0]       op,          // 0=PASS 1=ADD 2=MUL 3=MAX 4=HADD 5=HMUL 6=HMAC
    input  wire [31:0]      a,
    input  wire [31:0]      b,
    input  wire [31:0]      acc_in,      // HMAC accumulator
    output reg  [31:0]      result,
    output reg              done
);
    localparam SW   = `HR_SD_W;      // 6 bits per superdigit
    localparam BASE = `HR_BASE;      // 48

    // superdigit stream view: 32-bit = 5 x 6-bit (top 2 bits spare)
    wire [SW*N-1:0] a_sd   = a[SW*N-1:0];
    wire [SW*N-1:0] b_sd   = b[SW*N-1:0];
    wire [SW*N-1:0] acc_sd = acc_in[SW*N-1:0];

    // ------------------------------------------------------------------
    // sd_mod48 / sd_div48 - constant-division-free base-48 reduce, exact on
    // 0..128.  Two comparators, one subtract, one 3-way mux.  No `%`, no `/`,
    // so no `$mod`/`$div` cell survives elaboration.
    // ------------------------------------------------------------------
    function [SW-1:0] sd_mod48;
        input [7:0] x;
        begin
            sd_mod48 = (x >= 8'd96) ? (x - 8'd96)
                     : (x >= 8'd48) ? (x - 8'd48)
                     :                 x;
        end
    endfunction

    function [1:0] sd_div48;
        input [7:0] x;
        begin
            sd_div48 = (x >= 8'd96) ? 2'd2
                     : (x >= 8'd48) ? 2'd1
                     :                2'd0;
        end
    endfunction

    // ------------------------------------------------------------------
    // HADD: parallel-prefix carry over the superdigit chain.
    // g_i = [a_i + b_i >= 48], p_i = [a_i + b_i == 47] - the standard
    // generate/propagate pair for base 48 - then Kogge-Stone doubling,
    //   (G,P) <- (G | (P & G'), P & P').
    // c[i] is the carry into digit i, c[0] = 0, and c[i] = G[i-1] is the same
    // value the released serial recurrence produces.
    // ------------------------------------------------------------------
    wire [SW:0]   ab      [0:N-1];   // 7-bit exact a_i + b_i (0..126)
    wire [SW-1:0] hadd_r0 [0:N-1];   // (a_i + b_i) mod 48
    wire [SW*N-1:0] hadd_out;
    reg  [SW-1:0] g [0:N-1];
    reg  [SW-1:0] p [0:N-1];
    reg  [SW-1:0] G [0:N-1];
    reg  [SW-1:0] P [0:N-1];
    reg  [SW-1:0] c [0:N];
    integer i, d;

    genvar gi;
    generate
        for (gi = 0; gi < N; gi = gi + 1) begin : g_hadd
            assign ab[gi]      = {1'b0, a_sd[gi*SW +: SW]} + {1'b0, b_sd[gi*SW +: SW]};
            assign hadd_r0[gi] = sd_mod48(ab[gi]);
            // One conditional increment on the already-reduced digit.  Exact:
            // (a_i + b_i + 1) mod 48 differs from r0 only when r0 = 47, and
            // then it is 0.
            assign hadd_out[gi*SW +: SW] =
                c[gi] ? ((hadd_r0[gi] == 6'd47) ? 6'd0 : (hadd_r0[gi] + 6'd1))
                      : hadd_r0[gi];
        end
    endgenerate

    always @(*) begin
        for (i = 0; i < N; i = i + 1) begin
            g[i] = (ab[i] >= BASE)     ? 1 : 0;
            p[i] = (ab[i] == BASE - 1) ? 1 : 0;
            G[i] = g[i];
            P[i] = p[i];
        end
        // Kogge-Stone over N digits, doubling distance 2^d
        for (d = 1; d < N; d = d * 2) begin
            for (i = N-1; i >= d; i = i - 1) begin
                G[i] = G[i] | (P[i] & G[i-d]);
                P[i] = P[i] & P[i-d];
            end
        end
        c[0] = 0;
        for (i = 1; i <= N; i = i + 1)
            c[i] = G[i-1];
    end

    // ------------------------------------------------------------------
    // HMUL: log-domain exponent add = superdigit add of upper slices
    // (unchanged from the released arm - no reduce is involved)
    // ------------------------------------------------------------------
    wire [SW*N-1:0] hmul_exp = a_sd + b_sd;  // exponent add (30-bit, as released)
    wire [SW-1:0] mant_a = a_sd[SW-1:0];
    wire [SW-1:0] mant_b = b_sd[SW-1:0];
    reg [SW*2-1:0] mant_prod;
    always @(*) mant_prod = mant_a * mant_b;

    // ------------------------------------------------------------------
    // HMAC: digit-wise accumulate.  The released carry walks from the most
    // significant superdigit (c_in[N] = 0) down to digit 0, and digit i needs
    // c_in[i+1]; that dependency is real and is preserved.  What changes is
    // that the chain now carries a 2-bit select through 3:1 muxes while every
    // add and every reduce happens once, in parallel.
    // ------------------------------------------------------------------
    wire [SW:0]   h0    [0:N-1];   // s0 = acc_i + a_i, 0..126
    wire [SW-1:0] hr0   [0:N-1];   // s0 mod 48
    wire [1:0]    hq0   [0:N-1];   // s0 div 48
    wire [SW-1:0] hr1   [0:N-1], hr2 [0:N-1];
    wire [1:0]    hq1   [0:N-1], hq2 [0:N-1];
    wire [1:0]    spill1[0:N-1];   // [r0 == 47] as a 2-bit carry increment
    wire          spill2[0:N-1];   // [r0 >= 46]
    reg  [1:0]    c_in [0:N];
    reg  [SW-1:0] s_w [0:N-1];
    reg  [SW*N-1:0] hmac_sum;

    generate
        for (gi = 0; gi < N; gi = gi + 1) begin : g_hmac
            assign h0[gi]    = {1'b0, acc_sd[gi*SW +: SW]} + {1'b0, a_sd[gi*SW +: SW]};
            assign hr0[gi]   = sd_mod48(h0[gi]);
            assign hq0[gi]   = sd_div48(h0[gi]);
            assign spill1[gi] = (hr0[gi] == 6'd47) ? 2'd1 : 2'd0;
            assign spill2[gi] = (hr0[gi] >= 6'd46);
            assign hr1[gi]   = (hr0[gi] == 6'd47) ? 6'd0 : (hr0[gi] + 6'd1);
            assign hr2[gi]   = spill2[gi] ? (hr0[gi] - 6'd46) : (hr0[gi] + 6'd2);
            assign hq1[gi]   = hq0[gi] + spill1[gi];
            assign hq2[gi]   = hq0[gi] + {1'b0, spill2[gi]};
        end
    endgenerate

    always @(*) begin
        c_in[N] = 2'd0;
        for (i = N-1; i >= 0; i = i - 1) begin
            // carry-select: 3:1 mux on the resolved incoming carry, which is
            // exactly (s0_i + c_in[i+1]) mod/div 48 for the three carries a
            // base-48 digit can receive.
            c_in[i] = (c_in[i+1] == 2'd0) ? hq0[i]
                    : (c_in[i+1] == 2'd1) ? hq1[i]
                    :                       hq2[i];
            s_w[i]  = (c_in[i+1] == 2'd0) ? hr0[i]
                    : (c_in[i+1] == 2'd1) ? hr1[i]
                    :                       hr2[i];
        end
        hmac_sum = {SW*N{1'b0}};
        for (i = 0; i < N; i = i + 1)
            hmac_sum[i*SW +: SW] = s_w[i];
    end

    // ------------------------------------------------------------------
    // register stage - unchanged from the released module
    // ------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            result <= 0; done <= 0;
        end else begin
            case (op)
                4'd0: result <= a;                        // PASS
                4'd1: result <= a + b;                    // binary ADD (compat)
                4'd2: result <= a * b;                    // binary MUL (compat)
                4'd3: result <= (a > b) ? a : b;          // MAX
                4'd4: result <= {{(32-SW*N){1'b0}}, hadd_out};  // HADD (PPC)
                4'd5: begin                               // HMUL (log-domain)
                    result[SW*2-1:0] <= mant_prod[SW*2-1:0];
                    result[SW*N-1:SW*2] <= hmul_exp[SW*N-1:SW*2] + mant_prod[SW*2-1:SW];
                end
                4'd6: result <= {{(32-SW*N){1'b0}}, hmac_sum};      // HMAC (flat)
                default: result <= a;
            endcase
            done <= 1;
        end
    end
endmodule
