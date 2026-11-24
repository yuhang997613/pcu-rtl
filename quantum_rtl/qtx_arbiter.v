`timescale 1ns/1ps
// qtx_arbiter.v - Priority arbiter for channel access
//
// Implements a 10-level priority queue arbiter for 8-channel
// concurrent quantum transmission scheduling.
//
// Features:
//   - 10 priority levels (0=highest, 9=lowest)
//   - Round-robin within same priority level
//   - Starvation prevention via priority aging
//   - Supports up to 8 concurrent channel grants
//
// Request interface:
//   req_valid[7:0]  - Request valid per channel
//   req_priority[7:0][3:0] - Priority level per channel (0-9)
//   req_ch_id[7:0][2:0]   - Channel ID per request
//
// Grant interface:
//   grant[7:0]     - Grant bitmask
//   grant_ch[2:0]  - Highest priority granted channel
//   grant_priority[3:0] - Priority of granted request
module qtx_arbiter (
    input         clk,
    input         rst_n,

    // Arbiter control
    input         arb_valid,      // Arbiter request valid
    input  [7:0]  req_valid,      // Per-channel request valid
    input  [3:0]  req_priority[0:7], // Per-channel priority (0=highest)
    input  [2:0]  req_ch_id[0:7],    // Per-channel ID

    // Channel availability (from load balancer)
    input  [7:0]  ch_available_mask, // Available channels bitmask

    // Output grants
    output reg [7:0]  grant_mask,      // Granted channels bitmask
    output reg [2:0]  grant_ch,        // Primary granted channel
    output reg [3:0]  grant_priority,  // Priority of primary grant
    output reg        arb_done,        // Arbitration complete
    output reg [7:0]  arb_debug
);

    // ── Priority constants ──
    localparam MAX_PRIORITY = 4'd9;
    localparam MIN_PRIORITY = 4'd0;

    // ── Internal state ──
    reg [3:0] stage;
    reg [3:0] scan_pri;
    reg [7:0] pending_req;
    reg [7:0] rr_token;   // Round-robin token

    // ── Priority aging: increment priority of starved requests ──
    // If a request has been pending for too long, boost its priority
    reg [3:0]  age_counter [0:7];
    reg [3:0]  aged_priority [0:7];

    integer age_i;
    always @(*) begin
        for (age_i = 0; age_i < 8; age_i = age_i + 1) begin
            if (age_counter[age_i] > 4'd5)
                // Boost priority by 2 levels (max boost to 0)
                aged_priority[age_i] = (req_priority[age_i] > 4'd2)
                    ? req_priority[age_i] - 4'd2
                    : 4'd0;
            else
                aged_priority[age_i] = req_priority[age_i];
        end
    end

    // ── Find highest priority (lowest number) with valid request ──
    // Scan from priority 0 to 9
    reg [7:0]  pri_mask [0:9];  // Mask of requests at each priority level
    reg        pri_has_req[0:9]; // Whether any request exists at this priority

    integer pri_i, ch_i;
    always @(*) begin
        for (pri_i = 0; pri_i < 10; pri_i = pri_i + 1) begin
            pri_mask[pri_i] = 8'd0;
            for (ch_i = 0; ch_i < 8; ch_i = ch_i + 1) begin
                if (req_valid[ch_i] && (aged_priority[ch_i] == pri_i[3:0]))
                    pri_mask[pri_i] = pri_mask[pri_i] | (8'b1 << ch_i);
            end
            pri_has_req[pri_i] = (pri_mask[pri_i] & ch_available_mask) != 8'd0;
        end
    end

    // ── Find highest priority with available channel ──
    reg [3:0] top_pri;
    reg [7:0] top_mask;

    always @(*) begin
        top_pri  = 4'd10;  // Invalid = none found
        top_mask = 8'd0;
        for (pri_i = 0; pri_i < 10; pri_i = pri_i + 1) begin
            if (pri_has_req[pri_i]) begin
                top_pri  = pri_i[3:0];
                top_mask = pri_mask[pri_i] & ch_available_mask;
                pri_i = 10;  // Break (find highest priority first)
            end
        end
    end

    // ── Round-robin within same priority: select one from mask ──
    // Use token to determine starting point for selection
    reg [2:0] rr_selected;

    function [2:0] select_rr;
        input [7:0] mask;
        input [7:0] token;
        integer i;
        reg [7:0] rotated;
        begin
            // Rotate mask by token position
            rotated = (mask << token[2:0]) | (mask >> (8 - token[2:0]));
            // Find first set bit
            select_rr = 3'd0;
            for (i = 0; i < 8; i = i + 1) begin
                if (rotated[i]) begin
                    select_rr = (i + token[2:0]) % 8;
                    i = 8;  // Break
                end
            end
        end
    endfunction

    // ── Main FSM ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            grant_mask      <= 8'd0;
            grant_ch        <= 3'd0;
            grant_priority  <= 4'd0;
            arb_done        <= 1'b0;
            arb_debug       <= 8'd0;
            stage           <= 4'd0;
            scan_pri        <= 4'd0;
            pending_req     <= 8'd0;
            rr_token        <= 8'd1;

            age_i = 0;
            for (age_i = 0; age_i < 8; age_i = age_i + 1)
                age_counter[age_i] <= 4'd0;
        end else begin
            arb_done <= 1'b0;

            case (stage)
                // Stage 0: idle, wait for arbitration request
                4'd0: begin
                    if (arb_valid) begin
                        pending_req <= req_valid;
                        stage       <= 4'd1;
                        arb_debug   <= 8'h01;
                    end
                end

                // Stage 1: find highest priority
                4'd1: begin
                    scan_pri <= top_pri;
                    pending_req <= top_mask;
                    stage      <= 4'd2;
                    arb_debug  <= {4'd0, top_pri};
                end

                // Stage 2: round-robin selection within priority
                4'd2: begin
                    if (top_pri < 4'd10 && top_mask != 8'd0) begin
                        // Select channel using round-robin
                        grant_ch       <= select_rr(top_mask, rr_token);
                        grant_priority <= top_pri;
                        grant_mask     <= top_mask;

                        // Update round-robin token
                        rr_token <= (rr_token << 1) | (rr_token >> 7);

                        // Reset age for granted channel
                        age_counter[grant_ch] <= 4'd0;
                    end else begin
                        grant_mask     <= 8'd0;
                        grant_ch       <= 3'd0;
                        grant_priority <= 4'd0;
                    end
                    stage <= 4'd3;
                    arb_debug <= 8'h03;
                end

                // Stage 3: done
                4'd3: begin
                    arb_done <= 1'b1;
                    stage    <= 4'd0;
                    arb_debug <= 8'hFF;
                end

                default: stage <= 4'd0;
            endcase

            // Age counter update for pending requests
            for (age_i = 0; age_i < 8; age_i = age_i + 1) begin
                if (req_valid[age_i] && age_counter[age_i] < 4'd15)
                    age_counter[age_i] <= age_counter[age_i] + 1'b1;
                else if (!req_valid[age_i])
                    age_counter[age_i] <= 4'd0;
            end
        end
    end

endmodule
