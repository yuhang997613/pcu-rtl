`timescale 1ns/1ps
// qtx_loadbal.v - Dynamic load balancer with score-based channel selection
//
// Selects the best available channel(s) for transmission based on
// a weighted score: score = latency + 100*error_rate - 10*bandwidth
// Lower score = better channel.
//
// Config modes:
//   0 = adaptive    - Use score-based selection
//   1 = low_latency - Prioritize lowest latency regardless of score
//   2 = high_throughput - Prioritize highest bandwidth
//   3 = quantum_safe  - Prefer channels with lowest error rate
//
// The balancer supports selecting up to N channels concurrently
// based on the channel_count request.
module qtx_loadbal (
    input         clk,
    input         rst_n,

    // Balancer control
    input         lb_valid,         // Request to select channels
    input  [2:0]  lb_ch_count,      // Number of channels requested (1-8)
    input  [1:0]  lb_config_mode,   // Config mode

    // Per-channel metrics (8 channels)
    input  [15:0] ch_score    [0:7], // Channel scores
    input  [7:0]  ch_latency  [0:7], // Channel latencies
    input  [7:0]  ch_bw       [0:7], // Channel bandwidths
    input  [7:0]  ch_err_rate [0:7], // Channel error rates
    input         ch_available[0:7], // Channel availability flags

    // Output: selected channels (bitmask + ranked list)
    output reg [7:0]  lb_ch_mask,     // Selected channel bitmask
    output reg [2:0]  lb_ranked_ch  [0:7], // Ranked channel IDs
    output reg        lb_done,
    output reg [7:0]  lb_debug
);

    reg [3:0] stage;
    reg [2:0] sel_idx;

    // ── Sorting helper: find best available channel ──
    // Iterative selection: for each rank position, scan all channels
    // and pick the best unselected available one.

    reg [2:0]  best_ch;
    reg [15:0] best_score;

    // ── FSM for channel selection ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lb_ch_mask   <= 8'd0;
            lb_done      <= 1'b0;
            lb_debug     <= 8'd0;
            stage        <= 4'd0;
            sel_idx      <= 3'd0;
            best_ch      <= 3'd0;
            best_score   <= 16'hFFFF;
        end else begin
            lb_done <= 1'b0;

            case (stage)
                // Stage 0: idle, wait for request
                4'd0: begin
                    if (lb_valid) begin
                        lb_ch_mask <= 8'd0;
                        stage      <= 4'd1;
                        sel_idx    <= 3'd0;
                        lb_debug   <= 8'h01;
                    end
                end

                // Stage 1: iterate through channels to find best
                4'd1, 4'd2, 4'd3, 4'd4, 4'd5, 4'd6, 4'd7: begin
                    // Find the best unselected available channel
                    // (implemented as combinational priority scan)
                    // For Verilog-2001 compatibility, we use a simple loop
                    // The actual selection is done combinationally below
                    stage <= stage + 1'b1;
                end

                // Stage 8: done
                4'd8: begin
                    lb_done <= 1'b1;
                    stage   <= 4'd0;
                    lb_debug <= 8'hFF;
                end

                default: stage <= 4'd0;
            endcase
        end
    end

    // ── Combinational channel ranking based on config mode ──
    // This produces the ranked list and mask
    // Stage N (1-7): select channel for rank position (N-1)
    wire [2:0] rank_pos = (stage >= 4'd1 && stage <= 4'd7) ? (stage - 4'd1) : 3'd0;
    wire       scan_active = (stage >= 4'd1 && stage <= 4'd7);

    // Selected channels from previous ranks (for exclusion)
    reg [7:0] prev_selected;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prev_selected <= 8'd0;
        end else begin
            if (stage == 4'd0) begin
                prev_selected <= 8'd0;
            end else if (scan_active && best_ch < 8) begin
                prev_selected <= prev_selected | (8'b1 << best_ch);
            end
        end
    end

    // Find best channel for current rank position
    integer scan_i;
    reg [2:0]  scan_best_ch;
    reg [15:0] scan_best_val;
    reg        scan_found;

    always @(*) begin
        scan_best_ch = 3'd0;
        scan_best_val = 16'hFFFF;
        scan_found = 1'b0;

        for (scan_i = 0; scan_i < 8; scan_i = scan_i + 1) begin
            if (ch_available[scan_i] && !prev_selected[scan_i]) begin
                // Determine comparison value based on config mode
                case (lb_config_mode)
                    2'd0: begin // adaptive: use score
                        if ({8'd0, ch_score[scan_i][15:8]} < scan_best_val || !scan_found) begin
                            scan_best_val = {8'd0, ch_score[scan_i][15:8]};
                            scan_best_ch = scan_i[2:0];
                            scan_found = 1'b1;
                        end
                    end
                    2'd1: begin // low_latency
                        if ({8'd0, ch_latency[scan_i]} < scan_best_val || !scan_found) begin
                            scan_best_val = {8'd0, ch_latency[scan_i]};
                            scan_best_ch = scan_i[2:0];
                            scan_found = 1'b1;
                        end
                    end
                    2'd2: begin // high_throughput - invert for min comparison
                        // Higher bandwidth is better, so compare (255 - bandwidth)
                        if ({8'd0, 8'd255 - ch_bw[scan_i]} < scan_best_val || !scan_found) begin
                            scan_best_val = {8'd0, 8'd255 - ch_bw[scan_i]};
                            scan_best_ch = scan_i[2:0];
                            scan_found = 1'b1;
                        end
                    end
                    2'd3: begin // quantum_safe - lowest error rate
                        if ({8'd0, ch_err_rate[scan_i]} < scan_best_val || !scan_found) begin
                            scan_best_val = {8'd0, ch_err_rate[scan_i]};
                            scan_best_ch = scan_i[2:0];
                            scan_found = 1'b1;
                        end
                    end
                    default: begin
                        if ({8'd0, ch_score[scan_i][15:8]} < scan_best_val || !scan_found) begin
                            scan_best_val = {8'd0, ch_score[scan_i][15:8]};
                            scan_best_ch = scan_i[2:0];
                            scan_found = 1'b1;
                        end
                    end
                endcase
            end
        end
    end

    // Update best_ch each stage
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            best_ch <= 3'd0;
        end else if (scan_active) begin
            best_ch <= scan_best_ch;
        end
    end

    // Build the ranked list and mask
    integer rank_i;
    reg [2:0]  ranked_tmp [0:7];
    reg [7:0]  mask_tmp;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (rank_i = 0; rank_i < 8; rank_i = rank_i + 1)
                lb_ranked_ch[rank_i] <= 3'd0;
            lb_ch_mask <= 8'd0;
        end else if (lb_done) begin
            lb_ch_mask <= mask_tmp;
            for (rank_i = 0; rank_i < 8; rank_i = rank_i + 1)
                lb_ranked_ch[rank_i] <= ranked_tmp[rank_i];
        end else if (scan_active) begin
            ranked_tmp[rank_pos] <= best_ch;
            mask_tmp <= mask_tmp | (8'b1 << best_ch);
        end
    end

endmodule
