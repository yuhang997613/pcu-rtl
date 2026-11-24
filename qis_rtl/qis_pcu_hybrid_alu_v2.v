// qis_pcu_hybrid_alu_v2.v - hybrid-radix PCU datapath, DEFECT-REPAIRED
//
// Drop-in replacement for qis_pcu_hybrid_alu.v: same port list, same seven
// opcodes, same values for PASS / binary ADD / binary MUL / MAX / HADD / HMAC.
// What changes is the six things the released module got wrong.
//
// WHY A SEPARATE MODULE
// ---------------------
// The released qis_pcu_hybrid_alu.v is kept byte-identical because it is the
// object the paper's §III-A measurements describe.  It also cannot be edited in
// place: an A/B run of the published flow (p024_build/ab/ab.sh) shows that the
// *content of an uninstantiated module* moves the measured cell count of the top
// (5,207 -> 5,240), so an in-place rewrite would silently re-derive the paper's
// whole area table.  The repaired datapath therefore ships alongside, verified on
// its own, and §III-A can quote either.
//
// DEFECTS REPAIRED
// ----------------
//  D1 HMUL was not a multiply.  The released arm computes
//         hmul_exp = a_sd + b_sd;           // a 30-bit BINARY add of packed digits
//         result[11:0]  = mant_prod[11:0];
//         result[29:12] = hmul_exp[29:12] + mant_prod[11:6];
//     which neither adds the exponents in base 48 nor multiplies the mantissas.
//     v2 implements the documented log-domain multiply (see HMUL SPEC below).
//  D2 MAX meant two different things across the released RTL: qis_hybrid_top.v
//     takes the per-digit maximum (12,345 max 6,789 = 13,701, larger than either
//     operand) while qis_pcu_hybrid_alu.v and the Python model take the
//     whole-number maximum.  v2 takes the whole-number maximum.
//  D3 HADD computed c[N] and then never used it, so a five-digit overflow vanished.
//     v2 exposes it as status bit result[31] for ops 4/5/6.
//  D4 Illegal superdigits (48..63) were accepted silently although the alphabet has
//     48 states and a 6-bit field has 64 codes.  v2 raises result[30] when any
//     input digit is outside 0..47.  The arithmetic stays defined (% 48); the flag
//     just makes the aliasing visible instead of silent.
//  D5 Every base-48 reduce was `% HR_BASE` / `/ HR_BASE`, which elaborates into a
//     restoring divider (measured: 150 cells / 31 levels for one reduce, and HMAC
//     chains five).  v2 replaces all of them with comparators and a subtract.
//  D6 HMAC's carry out of digit 0 was dropped.  v2 exposes it as result[31].
//
// STATUS WORD (ops 4, 5, 6 only; ops 0-3 return the plain 32-bit value)
//     result[31]    carry_out   HADD/HMUL: carry out of the top exponent digit;
//                               HMAC: carry out of digit 0
//     result[30]    illegal     at least one input digit was >= 48
//     result[29:0]  the 30-bit superdigit stream
//
// HMUL SPEC
// ---------
//     m  = sd0                     (1..47; a 0 is read as 1)
//     E  = sum(sd[i+1] * 48**i)    (i = 0..3)
//     P  = m_a * m_b               (<= 2209 for legal digits, a 6x6 unsigned product)
//     n  = 1 if P >= 48 else 0
//     m' = P                                  if n == 0
//        = clamp(round_half_up(P/48), 1, 47)  if n == 1     (no divider: see below)
//     E' = E_a + E_b + n           (base-48 digit add, carry out reported)
//     result = (E' << 6) | m'
//     Exact whenever P < 48; otherwise at most 1/3 relative error (at P = 72).
//
// EQUIVALENCE
// -----------
// evidence/rtl_sec/tb_qis_pcu_hybrid_alu_v2_cosim.v drives this module against the
// Python golden model (evidence/hybrid_radix/datapath_v2.py) from the same 40,700
// vector file and requires bit-identical results on every vector, for every
// opcode, including the illegal-digit vectors.
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module qis_pcu_hybrid_alu_v2 #(
    parameter N = 5
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire [4:0]       op,          // 0=PASS 1=ADD 2=MUL 3=MAX 4=HADD 5=HMUL 6=HMAC
    input  wire [31:0]      a,
    input  wire [31:0]      b,
    input  wire [31:0]      acc_in,
    output reg  [31:0]      result,
    output reg              done
);
    localparam SW   = `HR_SD_W;    // 6
    localparam BASE = `HR_BASE;    // 48

    wire [SW*N-1:0] a_sd   = a[SW*N-1:0];
    wire [SW*N-1:0] b_sd   = b[SW*N-1:0];
    wire [SW*N-1:0] acc_sd = acc_in[SW*N-1:0];

    integer i;
    genvar gi;

    // ---------------------------------------------------------------- D5
    // constant-division-free base-48 reduce, exact on 0..127
    //   x mod 48 = x - 48*[x >= 48] - 48*[x >= 96]
    //   x div 48 =      [x >= 48] +      [x >= 96]
    function [SW-1:0] mod48;
        input [7:0] x;
        begin
            mod48 = (x >= 8'd96) ? (x - 8'd96)
                  : (x >= 8'd48) ? (x - 8'd48)
                  :                x[SW-1:0];
        end
    endfunction

    function [1:0] div48;
        input [7:0] x;
        begin
            div48 = (x >= 8'd96) ? 2'd2
                  : (x >= 8'd48) ? 2'd1
                  :                2'd0;
        end
    endfunction

    // ---------------------------------------------------------------- D4
    // sticky "illegal superdigit" flag over every input field
    reg illegal;
    always @(*) begin
        illegal = 1'b0;
        for (i = 0; i < N; i = i + 1) begin
            if ((a_sd[i*SW +: SW]   >= BASE) ||
                (b_sd[i*SW +: SW]   >= BASE) ||
                (acc_sd[i*SW +: SW] >= BASE))
                illegal = 1'b1;
        end
    end

    // ---------------------------------------------------------------- HADD
    wire [7:0]    ab   [0:N-1];
    wire [SW-1:0] hadd_r [0:N-1];
    reg  [1:0]    hc   [0:N];
    reg  [SW*N-1:0] hadd_out;

    generate
        for (gi = 0; gi < N; gi = gi + 1) begin : g_ab
            assign ab[gi]     = {2'b0, a_sd[gi*SW +: SW]} + {2'b0, b_sd[gi*SW +: SW]};
            assign hadd_r[gi] = mod48(ab[gi]);
        end
    endgenerate

    always @(*) begin
        hc[0] = 2'd0;
        for (i = 0; i < N; i = i + 1)
            hc[i+1] = div48(ab[i] + {7'b0, (hc[i] != 0)});
        for (i = 0; i < N; i = i + 1) begin
            if (hc[i] == 2'd0)
                hadd_out[i*SW +: SW] = hadd_r[i];
            else if (hadd_r[i] == BASE - 1)
                hadd_out[i*SW +: SW] = {SW{1'b0}};
            else
                hadd_out[i*SW +: SW] = hadd_r[i] + 6'd1;
        end
    end

    // ---------------------------------------------------------------- HMAC
    // reverse carry (digit 0 = B^0); all reduces divider-free
    reg  [1:0]    hcin [0:N];
    reg  [7:0]    hs   [0:N-1];
    reg  [SW*N-1:0] hmac_out;

    always @(*) begin
        hcin[N] = 2'd0;
        for (i = N-1; i >= 0; i = i - 1) begin
            hs[i] = {2'b0, acc_sd[i*SW +: SW]} + {2'b0, a_sd[i*SW +: SW]}
                    + {6'b0, hcin[i+1]};
            hcin[i] = div48(hs[i]);
            hmac_out[i*SW +: SW] = mod48(hs[i]);
        end
    end

    // ---------------------------------------------------------------- HMUL
    wire [11:0] mant_prod = {6'b0, a_sd[0 +: SW]} * {6'b0, b_sd[0 +: SW]};
    wire        norm      = (mant_prod >= BASE);           // n in {0,1}

    // round_half_up(P/48) without a divider:
    //   48 = 16*3, floor(x/48) == floor(floor(x/16)/3), and floor(y/3) == (y*171)>>9
    //   for every y <= 139.  Proven exhaustively over P = 0..2209 in
    //   datapath_v2.prove_div48_round() and re-proven in hardware by the cosim bench.
    wire [11:0] plus24   = mant_prod + 12'd24;
    wire [7:0]  q16      = plus24[11:4];
    wire [15:0] q48_full = q16 * 16'd171;
    wire [5:0]  q48      = q48_full[15:9];
    wire [SW-1:0] mant_n = (q48 == 6'd0)  ? 6'd1
                         : (q48 > 6'd47) ? 6'd47
                         :                 q48;
    wire [SW-1:0] mant_o = norm ? mant_n : mant_prod[SW-1:0];

    reg  [7:0]    ed [0:3];        // exponent digit sums
    reg  [1:0]    ec [0:3];        // carry out of exponent digit i
    reg  [SW-1:0] he [0:3];        // reduced exponent digits
    reg  [SW*N-1:0] hmul_out;

    always @(*) begin
        for (i = 0; i < 4; i = i + 1) begin
            ed[i] = {2'b0, a_sd[(i+1)*SW +: SW]} + {2'b0, b_sd[(i+1)*SW +: SW]};
            ed[i] = ed[i] + ((i == 0) ? {7'b0, norm} : {7'b0, (ec[i-1] != 0)});
            ec[i] = div48(ed[i]);
            he[i] = mod48(ed[i]);
        end
        hmul_out = {he[3], he[2], he[1], he[0], mant_o};
    end

    // ---------------------------------------------------------------- register stage
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            result <= 0; done <= 0;
        end else begin
            case (op)
                5'd0: result <= a;
                5'd1: result <= a + b;
                5'd2: result <= a * b;
                5'd3: result <= (a > b) ? a : b;                    // D2: whole-number MAX
                5'd4: result <= {(hc[N] != 0), illegal, hadd_out[SW*N-1:0]};   // D3
                5'd5: result <= {(ec[3] != 0),   illegal, hmul_out[SW*N-1:0]}; // D3
                5'd6: result <= {(hcin[0] != 0), illegal, hmac_out[SW*N-1:0]}; // D6
                default: result <= a;
            endcase
            done <= 1;
        end
    end
endmodule
