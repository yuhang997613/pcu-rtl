`timescale 1ns/1ps
// qtx_channel.v - Single quantum channel with latency/error_rate/bandwidth tracking
//
// Per-channel state tracking for the QTX controller.
// Maintains latency (cycles), error_rate (Q8 fixed-point), and bandwidth (Mbps).
// Supports measurement updates and aging of metrics.
//
// Parameters:
//   latency[7:0]     - Round-trip latency in clock cycles
//   error_rate[7:0]  - Q8 fixed-point error probability (0-255 → 0-100%)
//   bandwidth[7:0]   - Available bandwidth in Mbps
//
// Score output (used by load balancer):
//   score[15:0] = latency + 100*error_rate - 10*bandwidth (16-bit fixed-point)
//
// Channel states:
//   IDLE    - Ready to accept transmission
//   BUSY    - Active transmission in progress
//   ERROR   - Error condition detected
//   MAINT   - Under maintenance/recalibration
module qtx_channel (
    input         clk,
    input         rst_n,

    // Channel ID (0-7)
    input  [2:0]  ch_id,

    // Control signals
    input         ch_start,       // Start transmission on this channel
    input         ch_done_ext,    // External completion signal
    input         ch_error,       // Error detected on channel
    input         ch_maint_req,   // Maintenance request
    input         ch_maint_done,  // Maintenance complete

    // Measurement inputs (updated periodically)
    input         meas_valid,     // New measurement valid
    input  [7:0]  meas_latency,   // Measured latency (cycles)
    input  [7:0]  meas_error_rate,// Measured error rate (Q8)
    input  [7:0]  meas_bandwidth, // Measured bandwidth (Mbps)

    // Protocol assignment
    input  [1:0]  assigned_proto, // Assigned protocol for this channel

    // TX data interface
    input  [31:0] tx_data_in,
    input         tx_valid,
    output reg    tx_ready,
    output reg [31:0] tx_data_out,
    output reg    tx_done,

    // Channel status outputs
    output reg [1:0]  ch_state,       // Current channel state
    output reg [7:0]  ch_latency,     // Current latency
    output reg [7:0]  ch_error_rate,  // Current error rate (Q8)
    output reg [7:0]  ch_bandwidth,   // Current bandwidth
    output reg [15:0] ch_score,       // Channel score (for load balancer)
    output reg        ch_available,   // Channel available for scheduling
    output reg [3:0]  ch_tx_count,    // Transmission count
    output reg [3:0]  ch_err_count,   // Error count
    output reg [7:0]  ch_debug
);

    // ── State encoding ──
    localparam ST_IDLE    = 2'b00;
    localparam ST_BUSY    = 2'b01;
    localparam ST_ERROR   = 2'b10;
    localparam ST_MAINT   = 2'b11;

    // ── Internal counters ──
    reg [3:0] tx_cnt;
    reg [3:0] err_cnt;
    reg [7:0] tx_cycles;

    // ── Score calculation: latency + 100*error_rate - 10*bandwidth ──
    // All operands treated as unsigned; result saturates at 0 if negative
    wire [15:0] score_latency    = {8'd0, ch_latency};
    wire [15:0] score_err_term   = {8'd0, ch_error_rate} * 8'd100;
    wire [15:0] score_bw_term    = {8'd0, ch_bandwidth} * 8'd10;
    wire [16:0] score_raw        = score_latency + score_err_term;
    wire [16:0] score_diff       = score_raw - score_bw_term;
    wire [15:0] score_calc       = score_diff[16] ? 16'd0 : score_diff[15:0];

    // ── TX pipeline registers ──
    reg [31:0] tx_pipe_data;
    reg        tx_pipe_valid;

    // ── Main FSM + state update ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ch_state      <= ST_IDLE;
            ch_latency    <= 8'd10;     // Default latency
            ch_error_rate <= 8'd5;      // Default ~2% error
            ch_bandwidth  <= 8'd50;     // Default 50 Mbps
            ch_score      <= 16'd0;
            ch_available  <= 1'b0;
            tx_cnt        <= 4'd0;
            err_cnt       <= 4'd0;
            tx_cycles     <= 8'd0;
            tx_ready      <= 1'b0;
            tx_data_out   <= 32'd0;
            tx_done       <= 1'b0;
            tx_pipe_data  <= 32'd0;
            tx_pipe_valid <= 1'b0;
            ch_debug      <= 8'd0;
        end else begin
            tx_done <= 1'b0;

            case (ch_state)
                // ── IDLE: ready for new transmission ──
                ST_IDLE: begin
                    tx_ready <= 1'b1;
                    tx_cycles <= 8'd0;
                    ch_available <= 1'b1;

                    if (ch_error) begin
                        ch_state <= ST_ERROR;
                        err_cnt <= err_cnt + 1'b1;
                        ch_debug <= 8'h01;
                    end else if (ch_maint_req) begin
                        ch_state <= ST_MAINT;
                        ch_debug <= 8'h02;
                    end else if (ch_start) begin
                        ch_state     <= ST_BUSY;
                        tx_ready     <= 1'b0;
                        tx_pipe_data <= tx_data_in;
                        tx_pipe_valid<= 1'b1;
                        tx_cnt       <= tx_cnt + 1'b1;
                        ch_debug     <= 8'h03;
                    end

                    // Update measurements if valid
                    if (meas_valid) begin
                        ch_latency    <= meas_latency;
                        ch_error_rate <= meas_error_rate;
                        ch_bandwidth  <= meas_bandwidth;
                    end
                end

                // ── BUSY: active transmission ──
                ST_BUSY: begin
                    tx_ready <= 1'b0;
                    tx_cycles <= tx_cycles + 1'b1;

                    if (ch_error) begin
                        ch_state <= ST_ERROR;
                        err_cnt <= err_cnt + 1'b1;
                        ch_debug <= 8'h04;
                    end else if (ch_done_ext) begin
                        tx_data_out <= tx_pipe_data;
                        tx_done     <= 1'b1;
                        ch_state    <= ST_IDLE;
                        tx_pipe_valid <= 1'b0;
                        ch_debug    <= 8'h05;
                    end else if (tx_cycles >= 8'd250) begin
                        // Timeout protection
                        ch_state <= ST_ERROR;
                        err_cnt <= err_cnt + 1'b1;
                        ch_debug <= 8'h06;
                    end
                end

                // ── ERROR: error recovery ──
                ST_ERROR: begin
                    tx_ready <= 1'b0;
                    ch_available <= 1'b0;

                    if (ch_maint_req || (err_cnt >= 4'd10)) begin
                        ch_state <= ST_MAINT;
                        ch_debug <= 8'h07;
                    end else begin
                        // Auto-recover after brief pause
                        if (tx_cycles < 8'd5) begin
                            tx_cycles <= tx_cycles + 1'b1;
                        end else begin
                            ch_state <= ST_IDLE;
                            tx_cycles <= 8'd0;
                            ch_debug <= 8'h08;
                        end
                    end
                end

                // ── MAINT: maintenance/recalibration ──
                ST_MAINT: begin
                    tx_ready <= 1'b0;
                    ch_available <= 1'b0;

                    if (ch_maint_done) begin
                        ch_state      <= ST_IDLE;
                        ch_error_rate <= 8'd0;  // Reset error after maintenance
                        err_cnt       <= 4'd0;
                        ch_debug      <= 8'h09;
                    end
                end

                default: begin
                    ch_state <= ST_IDLE;
                    ch_debug <= 8'hFF;
                end
            endcase

            // Continuous score update
            ch_score <= score_calc;
        end
    end

endmodule
