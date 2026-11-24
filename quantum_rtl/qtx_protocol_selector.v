`timescale 1ns/1ps
// qtx_protocol_selector.v - Adaptive protocol selection
//
// Selects the optimal quantum transmission protocol based on:
//   - Configuration mode
//   - Data size
//   - Channel conditions (error rate, latency)
//   - Security requirements
//
// Protocol encoding:
//   0 = QED_DIRECT  - Direct quantum entanglement distribution
//   1 = QED         - Standard quantum entanglement distribution
//   2 = QED_BATCH   - Batched entanglement distribution (high throughput)
//   3 = QKD_BB84    - Quantum Key Distribution (BB84 protocol)
//
// Config modes:
//   0 = adaptive       - Auto-select based on conditions
//   1 = low_latency    - Prioritize speed (QED_DIRECT preferred)
//   2 = high_throughput - Maximize bandwidth (QED_BATCH preferred)
//   3 = quantum_safe   - Maximum security (QKD_BB84 preferred)
//
// Selection logic (adaptive mode):
//   - data_size <= 64 bytes AND error_rate < 5% → QED_DIRECT
//   - data_size <= 512 bytes AND error_rate < 15% → QED
//   - data_size > 512 bytes OR throughput priority → QED_BATCH
//   - quantum_safe mode OR security_flag → QKD_BB84
module qtx_protocol_selector (
    input         clk,
    input         rst_n,

    // Selection trigger
    input         sel_valid,

    // Input conditions
    input  [15:0] data_size,      // Data size in bytes
    input  [7:0]  avg_error_rate, // Average channel error rate (Q8)
    input  [7:0]  avg_latency,    // Average channel latency (cycles)
    input  [1:0]  config_mode,    // Config mode
    input         security_flag,  // Security-sensitive data flag

    // Output
    output reg [1:0] selected_proto,  // Selected protocol
    output reg       proto_valid,     // Protocol selection valid
    output reg [7:0] batch_size,      // Recommended batch size (for QED_BATCH)
    output reg [3:0] redundancy,      // Redundancy factor (extra qubits)
    output reg [7:0] sel_debug
);

    // ── Protocol constants ──
    localparam PROTO_QED_DIRECT = 2'd0;
    localparam PROTO_QED        = 2'd1;
    localparam PROTO_QED_BATCH  = 2'd2;
    localparam PROTO_QKD_BB84   = 2'd3;

    // ── Config mode constants ──
    localparam CFG_ADAPTIVE        = 2'd0;
    localparam CFG_LOW_LATENCY     = 2'd1;
    localparam CFG_HIGH_THROUGHPUT = 2'd2;
    localparam CFG_QUANTUM_SAFE    = 2'd3;

    // ── Error rate thresholds (Q8 format) ──
    // 5% ≈ 13/256, 15% ≈ 38/256
    localparam ERR_LOW  = 8'd13;   // ~5%
    localparam ERR_MED  = 8'd38;   // ~15%

    // ── Data size thresholds ──
    localparam SIZE_SMALL = 16'd64;
    localparam SIZE_LARGE = 16'd512;

    reg [1:0] stage;

    // ── Combinational protocol decision ──
    wire [1:0] proto_decision;
    wire [7:0] batch_decision;
    wire [3:0] redund_decision;

    assign proto_decision = (
        (config_mode == CFG_QUANTUM_SAFE) || security_flag
    ) ? PROTO_QKD_BB84 : (
        config_mode == CFG_LOW_LATENCY
    ) ? PROTO_QED_DIRECT : (
        config_mode == CFG_HIGH_THROUGHPUT
    ) ? PROTO_QED_BATCH : (
        // Adaptive mode
        (data_size <= SIZE_SMALL && avg_error_rate <= ERR_LOW)
            ? PROTO_QED_DIRECT
            : (data_size <= SIZE_LARGE && avg_error_rate <= ERR_MED)
                ? PROTO_QED
                : PROTO_QED_BATCH
    );

    assign batch_decision = (proto_decision == PROTO_QED_BATCH)
        ? ((data_size > 16'd1024) ? 8'd64 : 8'd16)
        : 8'd1;

    assign redund_decision = (
        (config_mode == CFG_QUANTUM_SAFE) ? 4'd8 :
        (avg_error_rate > ERR_MED) ? 4'd6 :
        (avg_error_rate > ERR_LOW) ? 4'd4 :
        4'd2
    );

    // ── FSM: 2-cycle pipeline for protocol selection ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            selected_proto <= PROTO_QED;
            proto_valid    <= 1'b0;
            batch_size     <= 8'd16;
            redundancy     <= 4'd4;
            stage          <= 2'd0;
            sel_debug      <= 8'd0;
        end else begin
            proto_valid <= 1'b0;

            case (stage)
                // Stage 0: idle, wait for selection request
                2'd0: begin
                    if (sel_valid) begin
                        stage <= 2'd1;
                        sel_debug <= 8'h01;
                    end
                end

                // Stage 1: compute and latch decision
                2'd1: begin
                    selected_proto <= proto_decision;
                    batch_size     <= batch_decision;
                    redundancy     <= redund_decision;
                    stage          <= 2'd2;
                    sel_debug      <= {4'd0, proto_decision, 2'd0};
                end

                // Stage 2: output valid
                2'd2: begin
                    proto_valid <= 1'b1;
                    stage       <= 2'd0;
                    sel_debug   <= 8'hFF;
                end

                default: stage <= 2'd0;
            endcase
        end
    end

endmodule
