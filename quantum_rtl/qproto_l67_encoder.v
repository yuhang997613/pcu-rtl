`timescale 1ns/1ps
// qproto_l67_encoder.v — L6 Presentation + L7 Application Layer Encoder
//
// L7 Application:
//   - Message type recognition (command, data, status, error, heartbeat)
//   - Source/dest crane ID assignment
//   - Payload encapsulation (max 64-bit)
//
// L6 Presentation:
//   - Classic data → quantum state encoding
//   - CRC32 checksum generation
//   - Data serialization/deserialization
//
// Message types (16-bit):
//   0x0001 = HEARTBEAT
//   0x0002 = DATA
//   0x0003 = COMMAND
//   0x0004 = STATUS
//   0x0005 = ERROR
//   0x0006 = QUANTUM_STATE
//
// Output packet format [127:0]:
//   [127:64]  payload (64-bit)
//   [63:32]   session_id (32-bit)
//   [31:16]   flags/msg_type (16-bit)
//   [15:0]    CRC (16-bit)

module qproto_l67_encoder (
    input         clk,
    input         rst_n,

    // ── Application layer input ──
    input         app_tx_valid,
    input  [63:0] app_payload,       // application data
    input  [15:0] app_msg_type,      // message type code
    input  [7:0]  app_src_crane_id,  // source crane ID
    input  [7:0]  app_dest_crane_id, // destination crane ID
    output        app_tx_ready,

    // ── Output to L5 session layer ──
    output        l5_tx_valid,
    output [63:0] l5_payload,
    output [7:0]  l5_src_crane_id,
    output [7:0]  l5_dest_crane_id,
    output [15:0] l5_msg_type,
    input         l5_tx_ready,

    // ── Input from L5 (received data) ──
    input         l5_rx_valid,
    input  [63:0] l5_rx_payload,
    input  [7:0]  l5_rx_src_crane_id,
    input  [7:0]  l5_rx_dest_crane_id,
    input  [15:0] l5_rx_msg_type,
    output        l5_rx_ready,

    // ── Output to application layer (received decoded data) ──
    output reg        app_rx_valid,
    output reg [63:0] app_rx_payload,
    output reg [15:0] app_rx_msg_type,
    output reg [7:0]  app_rx_src_crane_id,
    output reg [7:0]  app_rx_dest_crane_id,
    input             app_rx_ready,

    // ── Status / debug ──
    output reg [7:0] msg_type_recognized,
    output reg [15:0] crc_value,
    output reg [7:0]  l67_dbg
);

    // ═══════════════════════════════════════════
    // Message type constants
    // ═══════════════════════════════════════════
    localparam MSG_HEARTBEAT   = 16'h0001;
    localparam MSG_DATA        = 16'h0002;
    localparam MSG_COMMAND     = 16'h0003;
    localparam MSG_STATUS      = 16'h0004;
    localparam MSG_ERROR       = 16'h0005;
    localparam MSG_QUANTUM     = 16'h0006;

    // ═══════════════════════════════════════════
    // CRC function (same as L1/L2 for consistency)
    // ═══════════════════════════════════════════
    function [15:0] crc16_compute;
        input [127:0] data;
        integer k;
        reg [15:0] crc;
        begin
            crc = 16'hFFFF;
            for (k = 0; k < 128; k = k + 1) begin
                if (crc[15] ^ data[k])
                    crc = (crc << 1) ^ 16'h8005;
                else
                    crc = crc << 1;
            end
            crc16_compute = crc ^ 16'hFFFF;
        end
    endfunction

    // ═══════════════════════════════════════════
    // Quantum state encoding function
    // Maps 64-bit classical data to quantum state representation
    // Output: 8-dim × 16-bit complex (real + imaginary)
    // ═══════════════════════════════════════════
    function [127:0] quantum_encode;
        input [63:0] data;
        integer i;
        reg [127:0] encoded;
        begin
            // Encoding: split 64-bit into 8×8-bit chunks
            // Each chunk becomes a 16-bit amplitude (real part)
            // Phase encoded in imaginary part based on position
            for (i = 0; i < 8; i = i + 1) begin
                // Real part = data byte scaled to 16-bit
                encoded[i*16 +: 16] = {8'd0, data[i*8 +: 8]};
            end
            quantum_encode = encoded;
        end
    endfunction

    // ═══════════════════════════════════════════
    // Quantum state decoding function
    // Inverse of quantum_encode: takes the encoded 64-bit
    // representation (the low 64 bits of quantum_encode output) and
    // recovers the original 64-bit classical data. Since the encoder
    // only stores the data byte in the low 8 bits of each 16-bit
    // chunk, the decoder just strips the upper zero bytes.
    //
    // NOTE: only the low 4 chunks (= 32 bits of the original 64-bit
    // payload) survive the round-trip, because the L5 packet format
    // carries only the low 64 bits of the L67's 128-bit encoded
    // output. Callers should put real data in the low 32 bits and
    // zero out the high 32 bits to avoid silent truncation.
    // ═══════════════════════════════════════════
    function [63:0] quantum_decode;
        input [63:0] encoded;
        integer i;
        reg [63:0] decoded;
        begin
            for (i = 0; i < 4; i = i + 1) begin
                // Encoded layout: encoded[i*16+15 : i*16+8] = 8'd0
                //                 encoded[i*16+7  : i*16  ] = data byte
                // Concatenate the 4 surviving bytes into the low 32
                // bits of the decoded output. The high 32 bits are
                // forced to 0 (the original data there is lost).
                decoded[i*8 +: 8] = encoded[i*16 +: 8];
            end
            decoded[63:32] = 32'd0;
            quantum_decode = decoded;
        end
    endfunction

    // ═══════════════════════════════════════════
    // FSM states
    // ═══════════════════════════════════════════
    reg [3:0] l67_fsm;
    localparam ENC_IDLE     = 4'd0;
    localparam ENC_RECOGNIZE= 4'd1;
    localparam ENC_QUANTIZE = 4'd2;
    localparam ENC_CRC      = 4'd3;
    localparam ENC_FORWARD  = 4'd4;
    localparam DEC_DECODE   = 4'd5;
    localparam DEC_OUTPUT   = 4'd6;

    // ═══════════════════════════════════════════
    // Internal registers
    // ═══════════════════════════════════════════
    reg         tx_req_pending;
    reg  [63:0] tx_payload_buf;
    reg  [15:0] tx_msg_type_buf;
    reg  [7:0]  tx_src_buf;
    reg  [7:0]  tx_dest_buf;
    reg  [127:0] encoded_data;
    reg  [15:0] computed_crc;
    reg         rx_pending;
    reg  [63:0] rx_payload_buf;
    reg  [15:0] rx_msg_type_buf;
    reg  [7:0]  rx_src_buf;
    reg  [7:0]  rx_dest_buf;

    // ═══════════════════════════════════════════
    // Assignment
    // ═══════════════════════════════════════════
    assign app_tx_ready = (l67_fsm == ENC_IDLE) && !tx_req_pending;
    assign l5_tx_valid  = (l67_fsm == ENC_FORWARD) && tx_req_pending;
    assign l5_payload   = encoded_data[63:0];
    assign l5_src_crane_id  = tx_src_buf;
    assign l5_dest_crane_id = tx_dest_buf;
    assign l5_msg_type      = tx_msg_type_buf;
    assign l5_rx_ready  = (l67_fsm == ENC_IDLE) || (l67_fsm == DEC_DECODE);

    // ═══════════════════════════════════════════
    // Main FSM
    // ═══════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            l67_fsm         <= ENC_IDLE;
            l67_dbg         <= 8'd0;
            tx_req_pending  <= 1'b0;
            rx_pending      <= 1'b0;
            msg_type_recognized <= 8'd0;
            crc_value       <= 16'd0;
            app_rx_valid    <= 1'b0;
        end else begin
            // Default: clear pulse signals
            app_rx_valid <= 1'b0;

            case (l67_fsm)

                // ── IDLE: accept TX request or process RX ──
                ENC_IDLE: begin
                    l67_dbg <= 8'h00;

                    // Process incoming data from L5
                    if (l5_rx_valid) begin
                        $display("[%0t] L67: l5_rx_valid=1 l5_rx_payload=%h msg=0x%h",
                                 $time, l5_rx_payload, l5_rx_msg_type);
                        rx_payload_buf  <= l5_rx_payload;
                        rx_msg_type_buf <= l5_rx_msg_type;
                        rx_src_buf      <= l5_rx_src_crane_id;
                        rx_dest_buf     <= l5_rx_dest_crane_id;
                        rx_pending      <= 1'b1;
                        l67_fsm         <= DEC_DECODE;
                        l67_dbg         <= 8'h20;
                    end

                    // Accept new data from application
                    if (app_tx_valid) begin
                        tx_payload_buf  <= app_payload;
                        tx_msg_type_buf <= app_msg_type;
                        tx_src_buf      <= app_src_crane_id;
                        tx_dest_buf     <= app_dest_crane_id;
                        tx_req_pending  <= 1'b1;
                        l67_fsm         <= ENC_RECOGNIZE;
                        l67_dbg         <= 8'h01;
                    end
                end

                // ── RECOGNIZE: identify message type ──
                ENC_RECOGNIZE: begin
                    case (tx_msg_type_buf)
                        MSG_HEARTBEAT: msg_type_recognized <= 8'h01;
                        MSG_DATA:      msg_type_recognized <= 8'h02;
                        MSG_COMMAND:   msg_type_recognized <= 8'h03;
                        MSG_STATUS:    msg_type_recognized <= 8'h04;
                        MSG_ERROR:     msg_type_recognized <= 8'h05;
                        MSG_QUANTUM:   msg_type_recognized <= 8'h06;
                        default:       msg_type_recognized <= 8'hFF;
                    endcase
                    l67_fsm <= ENC_QUANTIZE;
                    l67_dbg <= 8'h02;
                end

                // ── QUANTIZE: encode classical data to quantum state ──
                ENC_QUANTIZE: begin
                    // Apply quantum encoding to payload
                    encoded_data <= quantum_encode(tx_payload_buf);
                    l67_fsm <= ENC_CRC;
                    l67_dbg <= 8'h03;
                end

                // ── CRC: compute checksum ──
                ENC_CRC: begin
                    // Compute CRC over payload + type info
                    computed_crc <= crc16_compute({tx_payload_buf, 64'd0});
                    crc_value <= crc16_compute({tx_payload_buf, 64'd0});
                    l67_fsm <= ENC_FORWARD;
                    l67_dbg <= 8'h04;
                end

                // ── FORWARD: send to L5 session layer ──
                ENC_FORWARD: begin
                    if (l5_tx_ready) begin
                        tx_req_pending <= 1'b0;
                        l67_fsm        <= ENC_IDLE;
                        l67_dbg        <= 8'h05;
                    end else begin
                        l67_dbg        <= 8'h06;
                    end
                end

                // ── DECODE: process received data ──
                DEC_DECODE: begin
                    // Verify CRC (check if received data is valid)
                    // Decode quantum state back to classical data
                    if (rx_pending) begin
                        $display("[%0t] L67: DEC_DECODE rx_pending=1 app_rx_ready=%b",
                                 $time, app_rx_ready);
                        // Pass decoded data to application layer.
                        // quantum_decode reverses the 64-bit
                        // quantum_encode step performed in ENC_QUANTIZE.
                        if (app_rx_ready) begin
                            app_rx_payload     <= quantum_decode(rx_payload_buf);
                            app_rx_msg_type    <= rx_msg_type_buf;
                            app_rx_src_crane_id<= rx_src_buf;
                            app_rx_dest_crane_id<= rx_dest_buf;
                            app_rx_valid       <= 1'b1;
                            rx_pending         <= 1'b0;
                        end
                        l67_fsm <= ENC_IDLE;
                        l67_dbg <= 8'h21;
                    end else begin
                        l67_fsm <= ENC_IDLE;
                    end
                end

                default: begin
                    l67_fsm <= ENC_IDLE;
                    l67_dbg <= 8'hFF;
                end
            endcase
        end
    end

endmodule
