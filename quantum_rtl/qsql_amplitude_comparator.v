`timescale 1ns/1ps
// qsql_amplitude_comparator.v — Parallel amplitude/phase comparator for SELECT
// CAM-style parallel lookup across 16 rows × 8 dimensions
// Compares query amplitude/phase against stored quantum states
//
// Design:
//   - 16-row × 8-dim parallel comparison
//   - Amplitude matching: |query_re - stored_re| < threshold
//   - Phase matching: |query_im - stored_im| < threshold
//   - Output: match bitmask (16-bit, one per row)
//   - Pipeline: 2 stages (compare → match reduction)

module qsql_amplitude_comparator (
    input         clk, rst_n,

    // Query input
    input  [15:0] query_re [0:7],    // 8-dim query real
    input  [15:0] query_im [0:7],    // 8-dim query imag
    input  [7:0]  threshold,          // comparison threshold
    input         cmp_valid,

    // Stored state (read-only from cache)
    input  [15:0] state_re [0:15][0:7], // 16 rows × 8 dim real
    input  [15:0] state_im [0:15][0:7], // 16 rows × 8 dim imag

    // Output
    output reg [15:0] match_mask,     // 1 bit per row
    output reg [15:0] score_re,       // match score (sum of matches)
    output reg        cmp_done,
    output reg [7:0]  debug
);

    // ── Intermediate comparison results ──
    reg [15:0] row_match;
    reg [3:0]  fsm;
    reg [3:0]  score_cnt;

    // ── Absolute difference calculation ──
    function [15:0] abs_diff;
        input [15:0] a, b;
        reg [16:0] diff;
        begin
            diff = a - b;
            abs_diff = diff[16] ? -diff : diff;
        end
    endfunction

    // ── Per-row parallel comparison ──
    integer r, d;
    reg [15:0] match_pipe [0:15];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            row_match <= 16'd0;
            score_re  <= 16'd0;
            cmp_done  <= 1'b0;
            fsm       <= 4'd0;
            debug     <= 8'd0;
            for (r = 0; r < 16; r = r + 1)
                match_pipe[r] <= 16'd0;
        end else begin
            cmp_done <= 1'b0;
            case (fsm)
                // Stage 0: idle, wait for valid
                4'd0: begin
                    if (cmp_valid) begin
                        // Parallel comparison across all 16 rows × 8 dims
                        for (r = 0; r < 16; r = r + 1) begin
                            match_pipe[r][0] = (abs_diff(query_re[0], state_re[r][0]) < {8'd0, threshold}) &
                                               (abs_diff(query_im[0], state_im[r][0]) < {8'd0, threshold});
                            match_pipe[r][1] = (abs_diff(query_re[1], state_re[r][1]) < {8'd0, threshold}) &
                                               (abs_diff(query_im[1], state_im[r][1]) < {8'd0, threshold});
                            match_pipe[r][2] = (abs_diff(query_re[2], state_re[r][2]) < {8'd0, threshold}) &
                                               (abs_diff(query_im[2], state_im[r][2]) < {8'd0, threshold});
                            match_pipe[r][3] = (abs_diff(query_re[3], state_re[r][3]) < {8'd0, threshold}) &
                                               (abs_diff(query_im[3], state_im[r][3]) < {8'd0, threshold});
                            match_pipe[r][4] = (abs_diff(query_re[4], state_re[r][4]) < {8'd0, threshold}) &
                                               (abs_diff(query_im[4], state_im[r][4]) < {8'd0, threshold});
                            match_pipe[r][5] = (abs_diff(query_re[5], state_re[r][5]) < {8'd0, threshold}) &
                                               (abs_diff(query_im[5], state_im[r][5]) < {8'd0, threshold});
                            match_pipe[r][6] = (abs_diff(query_re[6], state_re[r][6]) < {8'd0, threshold}) &
                                               (abs_diff(query_im[6], state_im[r][6]) < {8'd0, threshold});
                            match_pipe[r][7] = (abs_diff(query_re[7], state_re[r][7]) < {8'd0, threshold}) &
                                               (abs_diff(query_im[7], state_im[r][7]) < {8'd0, threshold});
                        end
                        fsm   <= 4'd1;
                        debug <= 8'd1;
                    end
                end

                // Stage 1: reduce per-row matches (AND across all dims)
                4'd1: begin
                    for (r = 0; r < 16; r = r + 1) begin
                        row_match[r] = match_pipe[r][0] & match_pipe[r][1] &
                                       match_pipe[r][2] & match_pipe[r][3] &
                                       match_pipe[r][4] & match_pipe[r][5] &
                                       match_pipe[r][6] & match_pipe[r][7];
                    end
                    match_mask <= row_match;
                    fsm        <= 4'd2;
                    debug      <= 8'd2;
                end

                // Stage 2: compute match score (popcount via blocking assignment)
                4'd2: begin
                    score_re = 16'd0;
                    for (r = 0; r < 16; r = r + 1) begin
                        score_re = score_re + row_match[r];
                    end
                    cmp_done <= 1'b1;
                    fsm      <= 4'd0;
                    debug    <= 8'd3;
                end
            endcase
        end
    end

endmodule
