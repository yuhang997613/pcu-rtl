// qis_pcu_hybrid_alu.v - hybrid-radix PCU ALU (deep integration)
// 32-bit GPR compatible; superdigit stream view (5 x 6-bit);
// HADD (PPC prefix), HMUL (log-domain exponent add), HMAC (flat, 0 LUT)
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module qis_pcu_hybrid_alu #(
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
    // superdigit stream view: 32-bit = 5 x 6-bit (top 2 bits spare)
    wire [`HR_SD_W*N-1:0] a_sd = a[`HR_SD_W*N-1:0];
    wire [`HR_SD_W*N-1:0] b_sd = b[`HR_SD_W*N-1:0];
    wire [`HR_SD_W*N-1:0] acc_sd = acc_in[`HR_SD_W*N-1:0];

    // PPC prefix add for HADD (combinational carry prefix, log depth semantics)
    wire [`HR_SD_W*N-1:0] hadd_out;
    reg [`HR_SD_W-1:0] g [0:N-1];
    reg [`HR_SD_W-1:0] p [0:N-1];
    reg [`HR_SD_W-1:0] c [0:N];
    integer i;
    always @(*) begin
        for (i = 0; i < N; i = i + 1) begin
            g[i] = (a_sd[i*`HR_SD_W +: `HR_SD_W] + b_sd[i*`HR_SD_W +: `HR_SD_W] >= `HR_BASE) ? 1 : 0;
            p[i] = (a_sd[i*`HR_SD_W +: `HR_SD_W] + b_sd[i*`HR_SD_W +: `HR_SD_W] == `HR_BASE-1) ? 1 : 0;
        end
        c[0] = 0;
        for (i = 1; i <= N; i = i + 1)
            c[i] = g[i-1] | (p[i-1] & c[i-1]);
    end
    genvar gi;
    generate
        for (gi = 0; gi < N; gi = gi + 1) begin : g_hadd
            assign hadd_out[gi*`HR_SD_W +: `HR_SD_W] =
                (a_sd[gi*`HR_SD_W +: `HR_SD_W] + b_sd[gi*`HR_SD_W +: `HR_SD_W] + c[gi]) % `HR_BASE;
        end
    endgenerate

    // HMUL: log-domain exponent add = superdigit add of upper slices (mantissa view)
    // simplified: exponent parts are upper 3 superdigits of a/b; mantissa lower 2
    wire [`HR_SD_W*N-1:0] hmul_exp = a_sd + b_sd;  // exponent add
    wire [`HR_SD_W-1:0] mant_a = a_sd[`HR_SD_W-1:0];
    wire [`HR_SD_W-1:0] mant_b = b_sd[`HR_SD_W-1:0];
    reg [`HR_SD_W*2-1:0] mant_prod;
    always @(*) mant_prod = mant_a * mant_b;

    // HMAC: fixed-point accumulate (flat, no LUT) - digit-wise add with carry up
    reg [`HR_SD_W*N-1:0] hmac_sum;
    reg [`HR_SD_W-1:0] c_in [0:N];
    reg [`HR_SD_W-1:0] s_w [0:N-1];
    always @(*) begin
        c_in[N] = 0;
        for (i = N-1; i >= 0; i = i - 1) begin
            s_w[i] = (acc_sd[i*`HR_SD_W +: `HR_SD_W] + a_sd[i*`HR_SD_W +: `HR_SD_W] + c_in[i+1]) % `HR_BASE;
            c_in[i] = (acc_sd[i*`HR_SD_W +: `HR_SD_W] + a_sd[i*`HR_SD_W +: `HR_SD_W] + c_in[i+1]) / `HR_BASE;
        end
        for (i = 0; i < N; i = i + 1)
            hmac_sum[i*`HR_SD_W +: `HR_SD_W] = s_w[i];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            result <= 0; done <= 0;
        end else begin
            case (op)
                4'd0: result <= a;                        // PASS
                4'd1: result <= a + b;                    // binary ADD (compat)
                4'd2: result <= a * b;                    // binary MUL (compat)
                4'd3: result <= (a > b) ? a : b;          // MAX
                4'd4: result <= {{(32-`HR_SD_W*N){1'b0}}, hadd_out};  // HADD (PPC)
                4'd5: begin                               // HMUL (log-domain)
                    result[`HR_SD_W*2-1:0] <= mant_prod[`HR_SD_W*2-1:0];
                    result[`HR_SD_W*N-1:`HR_SD_W*2] <= hmul_exp[`HR_SD_W*N-1:`HR_SD_W*2] + mant_prod[`HR_SD_W*2-1:`HR_SD_W];
                end
                4'd6: result <= {{(32-`HR_SD_W*N){1'b0}}, hmac_sum};      // HMAC (flat)
                default: result <= a;
            endcase
            done <= 1;
        end
    end
endmodule
