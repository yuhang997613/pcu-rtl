// Wave controller, 24-bit datapath, constant-folded control law.
//
// Third step of the scaling study.  The convergent 24-bit version still cost
// 69.1k um^2 because the control law was evaluated as G*(KP*e + KI*int): three
// constant multiplies and two shifts per domain.  But G, KP and KI are all
// compile-time constants, so the whole law folds into two multipliers:
//
//     u_i = -( a_i e_i + b_i int_i ),   a_i = G KP_i,  b_i = G KI_i
//
// which is what a hardware designer would write.  Everything else is unchanged
// from qis_fsm_5d_wave_q24: per-domain state formats over a Q8.16 datapath.

module qis_fsm_5d_wave_q24f #(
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
    // folded gains in Q16.16: a = G*KP, b = G*KI
    localparam signed [31:0] A0 = 32'sd27853, A1 = 32'sd36045, A2 = 32'sd22938,
                             A3 = 32'sd40960, A4 = 32'sd31130;
    localparam signed [31:0] B0 = 32'sd1966,  B1 = 32'sd3277,  B2 = 32'sd1311,
                             B3 = 32'sd3932,  B4 = 32'sd1638;

    reg signed [23:0] i0, i1, i2, i3, i4;
    reg signed [23:0] v0, v1, v2, v3, v4;

    wire signed [23:0] xw0 = {{8{x_ph[15]}}, x_ph} <<< 2;
    wire signed [23:0] xw1 = {{8{x_el[15]}}, x_el} <<< 2;
    wire signed [23:0] xw2 = {{8{x_mg[15]}}, x_mg} <<< 3;
    wire signed [23:0] xw3 = {{8{x_qt[15]}}, x_qt} <<< 2;
    wire signed [23:0] xw4 = {{8{x_th[15]}}, x_th} <<< 2;

    // control in Q8.8, two constant multiplies per domain
    wire signed [23:0] s0 = xw0 >>> 8, s1 = xw1 >>> 8, s2 = xw2 >>> 8,
                       s3 = xw3 >>> 8, s4 = xw4 >>> 8;
    wire signed [23:0] n0_ = i0 >>> 8, n1_ = i1 >>> 8, n2_ = i2 >>> 8,
                       n3_ = i3 >>> 8, n4_ = i4 >>> 8;

    wire signed [23:0] u0 = -((((A0 * s0) >>> 16) + ((B0 * n0_) >>> 16)) <<< 8);
    wire signed [23:0] u1 = -((((A1 * s1) >>> 16) + ((B1 * n1_) >>> 16)) <<< 8);
    wire signed [23:0] u2 = -((((A2 * s2) >>> 16) + ((B2 * n2_) >>> 16)) <<< 8);
    wire signed [23:0] u3 = -((((A3 * s3) >>> 16) + ((B3 * n3_) >>> 16)) <<< 8);
    wire signed [23:0] u4 = -((((A4 * s4) >>> 16) + ((B4 * n4_) >>> 16)) <<< 8);

    // coupling + diagonal decay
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
