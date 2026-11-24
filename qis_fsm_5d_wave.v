// Five-domain control loop as a single parallel wave with momentum.
//
// Realises the schedule the model study selected on area x delay: every domain
// updates simultaneously in ONE cycle, with a momentum term per domain.
//
//   e_i   = x_i - target
//   u_i   = -g (KP_i e_i + KI_i int_i)
//   d_i   = sum_j A_ij x_j + u_i
//   x_i  <- dec_i x_i + d_i + beta v_i        (dec_i = 1 + diag_i)
//   v_i  <- d_i
//   int_i<- int_i + x_i
//
// Q8.8 fixed point in 16-bit signed; coupling weights are m/64 shift-adds.
// Round = 1 cycle; `checkpoint` pulses every ROUNDS cycles.

module qis_fsm_5d_wave #(
    parameter integer ROUNDS = 12
) (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               enable,
    input  wire signed [15:0] target,
    output reg  signed [15:0] x_ph,
    output reg  signed [15:0] x_el,
    output reg  signed [15:0] x_mg,
    output reg  signed [15:0] x_qt,
    output reg  signed [15:0] x_th,
    output reg         checkpoint,
    output reg  [3:0]  round_cnt
);
    // gains in Q8.8
    localparam signed [15:0] G  = 16'sd128;      // global gain knob (0.5)
    localparam signed [15:0] KP0 = 16'sd218, KP1 = 16'sd282, KP2 = 16'sd179,
                             KP3 = 16'sd320, KP4 = 16'sd243;
    localparam signed [15:0] KI0 = 16'sd15,  KI1 = 16'sd26,  KI2 = 16'sd10,
                             KI3 = 16'sd31,  KI4 = 16'sd13;
    // decay (1 + diag) x 32, rounded: 0.45->14, 0.40->13, 0.65->21, 0.50->16, 0.70->22
    localparam signed [15:0] DEC0 = 16'sd14, DEC1 = 16'sd13, DEC2 = 16'sd21,
                             DEC3 = 16'sd16, DEC4 = 16'sd22;

    reg signed [15:0] i0, i1, i2, i3, i4;
    reg signed [15:0] v0, v1, v2, v3, v4;

    wire signed [15:0] e0 = x_ph - target;
    wire signed [15:0] e1 = x_el - target;
    wire signed [15:0] e2 = x_mg - target;
    wire signed [15:0] e3 = x_qt - target;
    wire signed [15:0] e4 = x_th - target;

    function signed [15:0] sc;
        input signed [15:0] a;
        input integer m;
        begin
            sc = (a * m) >>> 6;
        end
    endfunction

    // coupling: sum_j A_ij x_j
    wire signed [15:0] c0 = sc(x_th, 16) + sc(x_el, 18);                    // heat, electronic
    wire signed [15:0] c1 = sc(x_mg, 22) + sc(x_qt, 22);                    // magnetic, quantum
    wire signed [15:0] c2 = sc(x_el, 22) + sc(x_th, 14);                    // electronic, thermal
    wire signed [15:0] c3 = sc(x_mg, 6);                                    // magnetic
    wire signed [15:0] c4 = sc(x_ph, 27) + sc(x_el, 19) + sc(x_mg, 6);      // photonic, electronic, magnetic

    // control: u_i = -G (KP_i e_i + KI_i int_i), in Q8.8
    wire signed [15:0] u0 = -((G * ((KP0 * e0) >>> 8) + G * ((KI0 * i0) >>> 8)) >>> 8);
    wire signed [15:0] u1 = -((G * ((KP1 * e1) >>> 8) + G * ((KI1 * i1) >>> 8)) >>> 8);
    wire signed [15:0] u2 = -((G * ((KP2 * e2) >>> 8) + G * ((KI2 * i2) >>> 8)) >>> 8);
    wire signed [15:0] u3 = -((G * ((KP3 * e3) >>> 8) + G * ((KI3 * i3) >>> 8)) >>> 8);
    wire signed [15:0] u4 = -((G * ((KP4 * e4) >>> 8) + G * ((KI4 * i4) >>> 8)) >>> 8);

    // d_i = coupling + control
    wire signed [15:0] d0 = c0 + u0;
    wire signed [15:0] d1 = c1 + u1;
    wire signed [15:0] d2 = c2 + u2;
    wire signed [15:0] d3 = c3 + u3;
    wire signed [15:0] d4 = c4 + u4;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x_ph <= 16'sd0; x_el <= 16'sd0; x_mg <= 16'sd0; x_qt <= 16'sd0; x_th <= 16'sd0;
            i0 <= 0; i1 <= 0; i2 <= 0; i3 <= 0; i4 <= 0;
            v0 <= 0; v1 <= 0; v2 <= 0; v3 <= 0; v4 <= 0;
            checkpoint <= 1'b0;
            round_cnt <= 4'd0;
        end else if (enable) begin
            x_ph <= ((x_ph * DEC0) >>> 5) + d0 + (v0 >>> 2);
            x_el <= ((x_el * DEC1) >>> 5) + d1 + (v1 >>> 2);
            x_mg <= ((x_mg * DEC2) >>> 5) + d2 + (v2 >>> 2);
            x_qt <= ((x_qt * DEC3) >>> 5) + d3 + (v3 >>> 2);
            x_th <= ((x_th * DEC4) >>> 5) + d4 + (v4 >>> 2);

            v0 <= d0; v1 <= d1; v2 <= d2; v3 <= d3; v4 <= d4;
            i0 <= i0 + x_ph; i1 <= i1 + x_el; i2 <= i2 + x_mg;
            i3 <= i3 + x_qt; i4 <= i4 + x_th;

            round_cnt <= round_cnt + 4'd1;
            checkpoint <= (round_cnt == ROUNDS[3:0] - 4'd1);
        end else begin
            checkpoint <= 1'b0;
        end
    end

endmodule
