// Wave controller, 24-bit internal datapath with per-domain state formats.
//
// Scaling study, step 2: the convergent version used 32-bit Q16.16 accumulators
// and paid 85.1k um^2.  The integrators and momentum terms never leave a few
// units of magnitude, so Q8.16 in 24 bits is enough for them, while the five
// states keep their own formats at the boundary:
//
//   x_ph, x_el, x_qt, x_th : Q1.14
//   x_mg                   : Q2.13
//   internal               : Q8.16 (24-bit), control path in Q8.8
//
//   xw_i = x_i << (16 - f_i)
//   u_i  = -( G (KP_i e_i + KI_i int_i) )        (Q8.8, shifted back to Q8.16)
//   c_i  = sum_j (m_ij xw_j) >> 6 + (diag_i xw_i) >> 6
//   d_i  = c_i + u_i ;  xw_i += d_i + (v_i >> 2) ;  v_i = d_i ;  int_i += xw_i
//   x_i  = saturate(xw_i >> (16 - f_i))
//
// One round is one cycle.

module qis_fsm_5d_wave_q24 #(
    parameter integer ROUNDS = 12
) (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               enable,
    output reg  signed [15:0] x_ph,
    output reg  signed [15:0] x_el,
    output reg  signed [15:0] x_mg,
    output reg  signed [15:0] x_qt,
    output reg  signed [15:0] x_th,
    output reg         checkpoint,
    output reg  [3:0]  round_cnt
);
    // Q16.16 constants (they stay 32-bit; they are multipliers, not state)
    localparam signed [31:0] G   = 32'sd32768;
    localparam signed [31:0] KP0 = 32'sd55706, KP1 = 32'sd72090, KP2 = 32'sd45875,
                             KP3 = 32'sd81920, KP4 = 32'sd62259;
    localparam signed [31:0] KI0 = 32'sd3932,  KI1 = 32'sd6554,  KI2 = 32'sd2621,
                             KI3 = 32'sd7864,  KI4 = 32'sd3277;

    reg signed [23:0] i0, i1, i2, i3, i4;      // integrators, Q8.16
    reg signed [23:0] v0, v1, v2, v3, v4;      // momentum,    Q8.16

    wire signed [23:0] xw0 = {{8{x_ph[15]}}, x_ph} <<< 2;
    wire signed [23:0] xw1 = {{8{x_el[15]}}, x_el} <<< 2;
    wire signed [23:0] xw2 = {{8{x_mg[15]}}, x_mg} <<< 3;
    wire signed [23:0] xw3 = {{8{x_qt[15]}}, x_qt} <<< 2;
    wire signed [23:0] xw4 = {{8{x_th[15]}}, x_th} <<< 2;

    // control in Q8.8
    wire signed [23:0] s0 = xw0 >>> 8, s1 = xw1 >>> 8, s2 = xw2 >>> 8,
                       s3 = xw3 >>> 8, s4 = xw4 >>> 8;
    wire signed [23:0] n0_ = i0 >>> 8, n1_ = i1 >>> 8, n2_ = i2 >>> 8,
                       n3_ = i3 >>> 8, n4_ = i4 >>> 8;
    wire signed [31:0] p0 = (KP0 * s0) >>> 16, p1 = (KP1 * s1) >>> 16,
                       p2 = (KP2 * s2) >>> 16, p3 = (KP3 * s3) >>> 16,
                       p4 = (KP4 * s4) >>> 16;
    wire signed [31:0] q0 = (KI0 * n0_) >>> 16, q1 = (KI1 * n1_) >>> 16,
                       q2 = (KI2 * n2_) >>> 16, q3 = (KI3 * n3_) >>> 16,
                       q4 = (KI4 * n4_) >>> 16;
    wire signed [23:0] u0 = -((G * (p0 + q0)) >>> 16) <<< 8;
    wire signed [23:0] u1 = -((G * (p1 + q1)) >>> 16) <<< 8;
    wire signed [23:0] u2 = -((G * (p2 + q2)) >>> 16) <<< 8;
    wire signed [23:0] u3 = -((G * (p3 + q3)) >>> 16) <<< 8;
    wire signed [23:0] u4 = -((G * (p4 + q4)) >>> 16) <<< 8;

    // coupling + diagonal decay (diag x 64: -35, -38, -22, -32, -19)
    wire signed [23:0] c0 = ((-35 * xw0) >>> 6) + ((16 * xw4) >>> 6) + ((18 * xw1) >>> 6);
    wire signed [23:0] c1 = ((-38 * xw1) >>> 6) + ((22 * xw2) >>> 6) + ((22 * xw3) >>> 6);
    wire signed [23:0] c2 = ((-22 * xw2) >>> 6) + ((22 * xw1) >>> 6) + ((14 * xw4) >>> 6);
    wire signed [23:0] c3 = ((-32 * xw3) >>> 6) + ((6  * xw2) >>> 6);
    wire signed [23:0] c4 = ((-19 * xw4) >>> 6) + ((27 * xw0) >>> 6) + ((19 * xw1) >>> 6) + ((6 * xw2) >>> 6);

    wire signed [23:0] d0 = c0 + u0;
    wire signed [23:0] d1 = c1 + u1;
    wire signed [23:0] d2 = c2 + u2;
    wire signed [23:0] d3 = c3 + u3;
    wire signed [23:0] d4 = c4 + u4;

    wire signed [23:0] nx0 = xw0 + d0 + (v0 >>> 2);
    wire signed [23:0] nx1 = xw1 + d1 + (v1 >>> 2);
    wire signed [23:0] nx2 = xw2 + d2 + (v2 >>> 2);
    wire signed [23:0] nx3 = xw3 + d3 + (v3 >>> 2);
    wire signed [23:0] nx4 = xw4 + d4 + (v4 >>> 2);

    function signed [15:0] sat16;
        input signed [23:0] a;
        begin
            if (a > 24'sd32767) sat16 = 16'sd32767;
            else if (a < -24'sd32768) sat16 = -16'sd32768;
            else sat16 = a[15:0];
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x_ph <= 0; x_el <= 0; x_mg <= 0; x_qt <= 0; x_th <= 0;
            i0 <= 0; i1 <= 0; i2 <= 0; i3 <= 0; i4 <= 0;
            v0 <= 0; v1 <= 0; v2 <= 0; v3 <= 0; v4 <= 0;
            checkpoint <= 1'b0;
            round_cnt <= 4'd0;
        end else if (enable) begin
            x_ph <= sat16(nx0 >>> 2);
            x_el <= sat16(nx1 >>> 2);
            x_mg <= sat16(nx2 >>> 3);
            x_qt <= sat16(nx3 >>> 2);
            x_th <= sat16(nx4 >>> 2);

            v0 <= d0; v1 <= d1; v2 <= d2; v3 <= d3; v4 <= d4;
            i0 <= i0 + xw0; i1 <= i1 + xw1; i2 <= i2 + xw2;
            i3 <= i3 + xw3; i4 <= i4 + xw4;

            round_cnt <= round_cnt + 4'd1;
            checkpoint <= (round_cnt == ROUNDS[3:0] - 4'd1);
        end else begin
            checkpoint <= 1'b0;
        end
    end

endmodule
