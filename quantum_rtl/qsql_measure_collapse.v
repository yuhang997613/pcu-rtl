`timescale 1ns/1ps
// qsql_measure_collapse.v — Measurement collapse with probability sampling
// Implements quantum measurement: collapse state to basis state based on |amplitude|²
// Uses LFSR for pseudo-random sampling
//
// Design:
//   1. Compute probability = |re|² + |im|² for each dimension (8 dims)
//   2. Normalize to cumulative distribution
//   3. LFSR generates random number ∈ [0, 65535]
//   4. Select basis state via cumulative probability lookup
//   5. Collapse: selected dimension → 1.0, others → 0
//
//   Pipeline: 4 stages

module qsql_measure_collapse (
    input         clk, rst_n,

    // Input quantum state (single row, 8 dims)
    input  [15:0] state_re [0:7],
    input  [15:0] state_im [0:7],
    input         meas_valid,

    // Output collapsed state
    output [15:0] collapsed_re [0:7],
    output [15:0] collapsed_im [0:7],
    output [2:0]  measured_basis,      // collapsed dimension (0-7)
    output reg    meas_done,
    output reg [7:0] debug
);

    // ── Constants ──
    localparam Q15_ONE = 16'd32767;

    // ── LFSR: 16-bit pseudo-random generator ──
    // Polynomial: x^16 + x^14 + x^13 + x^11 + 1
    reg [15:0] lfsr;

    wire lfsr_feedback = lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10];

    function [15:0] lfsr_next;
        input [15:0] lfsr_in;
        begin
            lfsr_next = {lfsr_in[14:0], lfsr_in[15] ^ lfsr_in[13] ^ lfsr_in[12] ^ lfsr_in[10]};
        end
    endfunction

    // ── Probability computation ──
    reg [31:0] prob [0:7];       // |re|² + |im|² (32-bit)
    reg [31:0] prob_total;
    reg [31:0] cum_prob [0:7];   // cumulative probability
    reg [15:0] rand_val;
    reg [2:0]  selected_dim;
    reg [3:0]  fsm;

    // ── Collapsed output registers ──
    reg [15:0] col_re [0:7];
    reg [15:0] col_im [0:7];

    // ── Absolute value ──
    function [15:0] abs_val;
        input signed [15:0] a;
        begin
            abs_val = a[15] ? -a : a;
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lfsr        <= 16'hACE1;  // seed
            meas_done   <= 1'b0;
            fsm         <= 4'd0;
            debug       <= 8'd0;
            selected_dim<= 3'd0;
            prob_total  <= 32'd0;
            rand_val    <= 16'd0;
            for (int i = 0; i < 8; i = i + 1) begin
                prob[i]   <= 32'd0;
                cum_prob[i] <= 32'd0;
                col_re[i] <= 16'd0;
                col_im[i] <= 16'd0;
            end
        end else begin
            meas_done <= 1'b0;
            case (fsm)
                // Stage 0: idle
                4'd0: begin
                    if (meas_valid) begin
                        // Advance LFSR for randomness
                        lfsr <= lfsr_next(lfsr);

                        // Compute probability for each dimension: |re|² + |im|²
                        // Use top 8 bits for magnitude to keep within 16-bit
                        prob[0] <= (abs_val(state_re[0]) * abs_val(state_re[0])) +
                                   (abs_val(state_im[0]) * abs_val(state_im[0]));
                        prob[1] <= (abs_val(state_re[1]) * abs_val(state_re[1])) +
                                   (abs_val(state_im[1]) * abs_val(state_im[1]));
                        prob[2] <= (abs_val(state_re[2]) * abs_val(state_re[2])) +
                                   (abs_val(state_im[2]) * abs_val(state_im[2]));
                        prob[3] <= (abs_val(state_re[3]) * abs_val(state_re[3])) +
                                   (abs_val(state_im[3]) * abs_val(state_im[3]));
                        prob[4] <= (abs_val(state_re[4]) * abs_val(state_re[4])) +
                                   (abs_val(state_im[4]) * abs_val(state_im[4]));
                        prob[5] <= (abs_val(state_re[5]) * abs_val(state_re[5])) +
                                   (abs_val(state_im[5]) * abs_val(state_im[5]));
                        prob[6] <= (abs_val(state_re[6]) * abs_val(state_re[6])) +
                                   (abs_val(state_im[6]) * abs_val(state_im[6]));
                        prob[7] <= (abs_val(state_re[7]) * abs_val(state_re[7])) +
                                   (abs_val(state_im[7]) * abs_val(state_im[7]));
                        fsm   <= 4'd1;
                        debug <= 8'd1;
                    end
                end

                // Stage 1: compute total probability
                4'd1: begin
                    prob_total <= prob[0] + prob[1] + prob[2] + prob[3] +
                                  prob[4] + prob[5] + prob[6] + prob[7];
                    rand_val   <= lfsr;
                    fsm        <= 4'd2;
                    debug      <= 8'd2;
                end

                // Stage 2: compute cumulative probabilities & select dimension
                4'd2: begin
                    cum_prob[0] <= prob[0];
                    cum_prob[1] <= prob[0] + prob[1];
                    cum_prob[2] <= prob[0] + prob[1] + prob[2];
                    cum_prob[3] <= prob[0] + prob[1] + prob[2] + prob[3];
                    cum_prob[4] <= prob[0] + prob[1] + prob[2] + prob[3] + prob[4];
                    cum_prob[5] <= prob[0] + prob[1] + prob[2] + prob[3] + prob[4] + prob[5];
                    cum_prob[6] <= prob[0] + prob[1] + prob[2] + prob[3] + prob[4] + prob[5] + prob[6];
                    cum_prob[7] <= prob_total;

                    fsm <= 4'd3;
                    debug <= 8'd3;
                end

                // Stage 3: select basis state based on random value
                4'd3: begin
                    // Normalize random value to probability range
                    // rand_val ∈ [0, 65535] → compare with cum_prob scaled
                    if (prob_total == 32'd0) begin
                        // Fallback: uniform distribution
                        selected_dim <= rand_val[2:0];
                    end else begin
                        // Scale random value to prob_total range
                        if ({rand_val, 16'd0} <= cum_prob[0])
                            selected_dim <= 3'd0;
                        else if ({rand_val, 16'd0} <= cum_prob[1])
                            selected_dim <= 3'd1;
                        else if ({rand_val, 16'd0} <= cum_prob[2])
                            selected_dim <= 3'd2;
                        else if ({rand_val, 16'd0} <= cum_prob[3])
                            selected_dim <= 3'd3;
                        else if ({rand_val, 16'd0} <= cum_prob[4])
                            selected_dim <= 3'd4;
                        else if ({rand_val, 16'd0} <= cum_prob[5])
                            selected_dim <= 3'd5;
                        else if ({rand_val, 16'd0} <= cum_prob[6])
                            selected_dim <= 3'd6;
                        else
                            selected_dim <= 3'd7;
                    end

                    fsm <= 4'd4;
                    debug <= 8'd4;
                end

                // Stage 4: collapse state & output
                4'd4: begin
                    // Collapse: selected dimension → Q15_ONE, others → 0
                    col_re[0] <= (selected_dim == 3'd0) ? Q15_ONE : 16'd0;
                    col_im[0] <= (selected_dim == 3'd0) ? 16'd0    : 16'd0;
                    col_re[1] <= (selected_dim == 3'd1) ? Q15_ONE : 16'd0;
                    col_im[1] <= (selected_dim == 3'd1) ? 16'd0    : 16'd0;
                    col_re[2] <= (selected_dim == 3'd2) ? Q15_ONE : 16'd0;
                    col_im[2] <= (selected_dim == 3'd2) ? 16'd0    : 16'd0;
                    col_re[3] <= (selected_dim == 3'd3) ? Q15_ONE : 16'd0;
                    col_im[3] <= (selected_dim == 3'd3) ? 16'd0    : 16'd0;
                    col_re[4] <= (selected_dim == 3'd4) ? Q15_ONE : 16'd0;
                    col_im[4] <= (selected_dim == 3'd4) ? 16'd0    : 16'd0;
                    col_re[5] <= (selected_dim == 3'd5) ? Q15_ONE : 16'd0;
                    col_im[5] <= (selected_dim == 3'd5) ? 16'd0    : 16'd0;
                    col_re[6] <= (selected_dim == 3'd6) ? Q15_ONE : 16'd0;
                    col_im[6] <= (selected_dim == 3'd6) ? 16'd0    : 16'd0;
                    col_re[7] <= (selected_dim == 3'd7) ? Q15_ONE : 16'd0;
                    col_im[7] <= (selected_dim == 3'd7) ? 16'd0    : 16'd0;

                    meas_done <= 1'b1;
                    fsm       <= 4'd0;
                    debug     <= 8'd5;
                end
            endcase
        end
    end

    // ── Output assignments ──
    genvar g;
    generate
        for (g = 0; g < 8; g = g + 1) begin : gen_collapsed
            assign collapsed_re[g] = col_re[g];
            assign collapsed_im[g] = col_im[g];
        end
    endgenerate

    assign measured_basis = selected_dim;

endmodule
