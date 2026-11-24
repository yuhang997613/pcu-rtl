`timescale 1ns/1ps
// qsql_quantum_gate_unit.v — Hardware quantum gate unit (H/Z/X/RY)
// Applies quantum gates to stored quantum state amplitudes
//
// Design:
//   - Supports Hadamard (H), Pauli-Z, Pauli-X, RY rotation
//   - Operates on 16-bit fixed-point quantum states
//   - Matrix multiplication: |ψ_out⟩ = U_gate × |ψ_in⟩
//   - Pipeline: 3 stages (fetch → multiply → accumulate)
//
// Gate matrices (16-bit Q15):
//   H  = [[1,  1], [1, -1]] × INV_SQRT2
//   Z  = [[1,  0], [0, -1]]
//   X  = [[0,  1], [1,  0]]
//   RY = [[cos, -sin], [sin,  cos]]

module qsql_quantum_gate_unit (
    input         clk, rst_n,

    // Gate control
    input  [1:0]  gate_sel,       // 00=H, 01=Z, 10=X, 11=RY
    input  [7:0]  ry_angle,       // RY rotation angle (if gate_sel=11)
    input  [3:0]  target_dim,     // target dimension (0-7)
    input  [3:0]  row_addr,       // target row (0-15)
    input         gate_valid,

    // Quantum state I/O
    input  [15:0] state_re_in,    // input real part
    input  [15:0] state_im_in,    // input imag part
    output [15:0] state_re_out,   // output real part
    output [15:0] state_im_out,   // output imag part
    output reg    gate_done,
    output reg [7:0] debug
);

    // ── Constants ──
    localparam INV_SQRT2 = 16'd23170;  // 1/sqrt(2) in Q15 ≈ 0.7071
    localparam Q15_ONE   = 16'd32767;  // 1.0 in Q15

    // ── Gate matrix elements (Q15) ──
    reg signed [15:0] m00_re, m00_im, m01_re, m01_im;
    reg signed [15:0] m10_re, m10_im, m11_re, m11_im;

    // ── RY rotation LUT (simplified) ──
    reg signed [15:0] ry_cos, ry_sin;
    integer i;
    reg signed [15:0] ry_lut_cos [0:255];
    reg signed [15:0] ry_lut_sin [0:255];

    initial begin
        for (i = 0; i < 256; i = i + 1) begin
            ry_lut_cos[i] = 16'sd32767;
            ry_lut_sin[i] = 16'sd0;
        end
        // Key values for RY rotation
        ry_lut_cos[8'd0]   =  16'sd32767;  ry_lut_sin[8'd0]   =  16'sd0;
        ry_lut_cos[8'd64]  =  16'sd0;      ry_lut_sin[8'd64]  =  16'sd32767;
        ry_lut_cos[8'd128] = -16'sd32767;  ry_lut_sin[8'd128] =  16'sd0;
        ry_lut_cos[8'd192] =  16'sd0;      ry_lut_sin[8'd192] = -16'sd32767;
        ry_lut_cos[8'd255] =  16'sd804;    ry_lut_sin[8'd255] = -16'sd32754;
    end

    // ── Multiply result registers ──
    reg signed [31:0] mul00_re, mul00_im, mul01_re, mul01_im;
    reg signed [31:0] mul10_re, mul10_im, mul11_re, mul11_im;
    reg signed [31:0] sum_re, sum_im;

    // ── FSM ──
    reg [2:0] fsm;

    // ── Gate matrix setup (combinational) ──
    always @(*) begin
        // Default: identity
        m00_re =  Q15_ONE;  m00_im = 16'sd0;
        m01_re =  16'sd0;   m01_im = 16'sd0;
        m10_re =  16'sd0;   m10_im = 16'sd0;
        m11_re =  Q15_ONE;  m11_im = 16'sd0;

        case (gate_sel)
            2'd0: begin // Hadamard: 1/sqrt(2) * [[1,1],[1,-1]]
                m00_re =  INV_SQRT2;  m00_im = 16'sd0;
                m01_re =  INV_SQRT2;  m01_im = 16'sd0;
                m10_re =  INV_SQRT2;  m10_im = 16'sd0;
                m11_re = -INV_SQRT2;  m11_im = 16'sd0;
            end
            2'd1: begin // Pauli-Z: [[1,0],[0,-1]]
                m00_re =  Q15_ONE;    m00_im = 16'sd0;
                m01_re =  16'sd0;     m01_im = 16'sd0;
                m10_re =  16'sd0;     m10_im = 16'sd0;
                m11_re = -Q15_ONE;    m11_im = 16'sd0;
            end
            2'd2: begin // Pauli-X: [[0,1],[1,0]]
                m00_re =  16'sd0;     m00_im = 16'sd0;
                m01_re =  Q15_ONE;    m01_im = 16'sd0;
                m10_re =  Q15_ONE;    m10_im = 16'sd0;
                m11_re =  16'sd0;     m11_im = 16'sd0;
            end
            2'd3: begin // RY(θ): [[cos(θ/2),-sin(θ/2)],[sin(θ/2),cos(θ/2)]]
                ry_cos = ry_lut_cos[ry_angle];
                ry_sin = ry_lut_sin[ry_angle];
                m00_re =  ry_cos;     m00_im = 16'sd0;
                m01_re = -ry_sin;     m01_im = 16'sd0;
                m10_re =  ry_sin;     m10_im = 16'sd0;
                m11_re =  ry_cos;     m11_im = 16'sd0;
            end
        endcase
    end

    // ── Complex multiplication: (a+bi)(c+di) = (ac-bd) + (ad+bc)i ──
    // For our case, matrix elements are real (im=0), so:
    //   (a+bi)(c) = ac + bci
    function signed [31:0] cmul_re;
        input signed [15:0] a_re, a_im, b_re, b_im;
        begin
            cmul_re = (a_re * b_re) - (a_im * b_im);
        end
    endfunction

    function signed [31:0] cmul_im;
        input signed [15:0] a_re, a_im, b_re, b_im;
        begin
            cmul_im = (a_re * b_im) + (a_im * b_re);
        end
    endfunction

    wire signed [31:0] out0_re = cmul_re(m00_re, m00_im, state_re_in, state_im_in) +
                                 cmul_re(m01_re, m01_im, state_re_in, state_im_in);
    wire signed [31:0] out0_im = cmul_im(m00_re, m00_im, state_re_in, state_im_in) +
                                 cmul_im(m01_re, m01_im, state_re_in, state_im_in);
    wire signed [31:0] out1_re = cmul_re(m10_re, m10_im, state_re_in, state_im_in) +
                                 cmul_re(m11_re, m11_im, state_re_in, state_im_in);
    wire signed [31:0] out1_im = cmul_im(m10_re, m10_im, state_re_in, state_im_in) +
                                 cmul_im(m11_re, m11_im, state_re_in, state_im_in);

    // ── Pipeline registers ──
    reg signed [31:0] out0_re_pipe, out0_im_pipe;
    reg signed [31:0] out1_re_pipe, out1_im_pipe;
    reg signed [15:0] result_re, result_im;

    // ── Simplified gate output (single qubit pair) ──
    // For simplicity, output is the transformed state for the target dimension
    // Complex multiply with scaling back to Q15
    reg signed [31:0] mul_a_re, mul_a_im, mul_b_re, mul_b_im;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            result_re    <= 16'd0;
            result_im    <= 16'd0;
            gate_done    <= 1'b0;
            fsm          <= 3'd0;
            debug        <= 8'd0;
            mul_a_re     <= 32'd0;
            mul_a_im     <= 32'd0;
            mul_b_re     <= 32'd0;
            mul_b_im     <= 32'd0;
            out0_re_pipe <= 32'd0;
            out0_im_pipe <= 32'd0;
        end else begin
            gate_done <= 1'b0;
            case (fsm)
                // Stage 0: idle
                3'd0: begin
                    if (gate_valid) begin
                        // Compute matrix multiplication results
                        mul_a_re <= out0_re;
                        mul_a_im <= out0_im;
                        mul_b_re <= out1_re;
                        mul_b_im <= out1_im;
                        fsm      <= 3'd1;
                        debug    <= 8'd1;
                    end
                end

                // Stage 1: scale back to Q15 (shift right by 15)
                3'd1: begin
                    result_re <= mul_a_re[30:15];
                    result_im <= mul_a_im[30:15];
                    fsm       <= 3'd2;
                    debug     <= 8'd2;
                end

                // Stage 2: output done
                3'd2: begin
                    gate_done <= 1'b1;
                    fsm       <= 3'd0;
                    debug     <= 8'd3;
                end
            endcase
        end
    end

    assign state_re_out = result_re;
    assign state_im_out = result_im;

endmodule
