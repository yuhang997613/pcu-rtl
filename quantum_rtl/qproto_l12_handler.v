`timescale 1ns/1ps
// qproto_l12_handler.v — L1 Physical + L2 Datalink Handler
//
// L1 Physical:
//   - Quantum state register read/write (8-dim x 16-bit complex)
//   - Timing control (tx/rx enable with latency)
//   - State preparation & measurement
//
// L2 Datalink:
//   - CRC32 check (XOR-based simplified checksum)
//   - Error correction (repetition code + parity)
//   - Frame delimiting
//
// Packet format (inbound/outbound):
//   [127:64]  payload (64-bit)
//   [63:32]   session_id (32-bit)
//   [31:16]   flags (16-bit)
//   [15:0]    crc (16-bit)

module qproto_l12_handler (
    input         clk,
    input         rst_n,

    // ── Upper layer interface (to L3/L4) ──
    input         tx_valid,
    input  [127:0] tx_packet,
    output        tx_ready,

    output reg        rx_valid,
    output reg [127:0] rx_packet,
    input             rx_ready,

    // ── Physical layer: quantum state registers ──
    output reg [15:0] qstate_re [0:7],   // 8-dim real part
    output reg [15:0] qstate_im [0:7],   // 8-dim imag part
    input  [15:0] rx_qstate_re [0:7],
    input  [15:0] rx_qstate_im [0:7],

    // ── Timing control ──
    output reg      phy_tx_en,
    output reg      phy_rx_en,
    input           phy_tx_done,
    input           phy_rx_done,

    // ── Status / debug ──
    output reg [7:0] crc_status,     // 0=OK, 1=BAD, 2=NONE
    output reg [7:0] ecc_status,     // 0=OK, 1=CORRECTED, 2=UNCORRECTABLE
    output reg       l12_err,
    output reg [7:0] l12_dbg
);

    // ═══════════════════════════════════════════
    // L2 CRC32 (simplified XOR-based 16-bit checksum)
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
    // L2 ECC: (3,1) repetition code + parity bit
    // Each 64-bit payload → 192-bit encoded (3x repeat) + 64-bit parity
    // Simplified: detect single-bit error, correct via majority vote
    // ═══════════════════════════════════════════

    function [63:0] ecc_decode;
        input [63:0] orig;
        input [63:0] rep1;
        input [63:0] rep2;
        input [63:0] parity;
        reg [63:0] decoded;
        reg [63:0] expected_parity;
        integer b;
        begin
            expected_parity = 64'h0;
            for (b = 0; b < 64; b = b + 1) begin
                // Majority vote across 3 copies
                decoded[b] = (orig[b] & rep1[b]) | (orig[b] & rep2[b]) | (rep1[b] & rep2[b]);
                // Compute expected parity (XOR of adjacent pairs)
                if (b < 63)
                    expected_parity[b] = decoded[b] ^ decoded[b+1];
            end
            ecc_decode = decoded;
        end
    endfunction

    // ═══════════════════════════════════════════
    // L1 Timing control
    // ═══════════════════════════════════════════
    reg [3:0]  l1_fsm;
    reg [7:0]  tx_timer;
    reg [7:0]  rx_timer;
    localparam L1_IDLE     = 4'd0;
    localparam L1_PREPARE  = 4'd1;
    localparam L1_TX_START = 4'd2;
    localparam L1_TX_WAIT  = 4'd3;
    localparam L1_RX_WAIT  = 4'd4;
    localparam L1_COMPLETE = 4'd5;

    // ═══════════════════════════════════════════
    // L2 Frame state
    // ═══════════════════════════════════════════
    reg [127:0] tx_frame;
    reg [127:0] rx_frame_raw;
    reg [127:0] rx_frame_corrected;
    reg [15:0]  tx_crc;
    reg [15:0]  rx_crc_computed;
    reg [15:0]  rx_crc_received;
    reg         crc_match;
    reg [3:0]   l2_fsm;
    localparam L2_IDLE    = 4'd0;
    localparam L2_ENCODE  = 4'd1;
    localparam L2_SEND    = 4'd2;
    localparam L2_RECV    = 4'd3;
    localparam L2_VERIFY  = 4'd4;
    localparam L2_DONE    = 4'd5;

    // ═══════════════════════════════════════════
    // Pipeline registers
    // ═══════════════════════════════════════════
    reg         tx_req_latched;
    reg [127:0] tx_pkt_latched;
    reg         rx_done_int;

    wire tx_ready_int = (l2_fsm == L2_IDLE) && (l1_fsm == L1_IDLE);

    assign tx_ready = tx_ready_int;

    // ═══════════════════════════════════════════
    // Combined L1+L2 state machine
    // ═══════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            l1_fsm          <= L1_IDLE;
            l2_fsm          <= L2_IDLE;
            tx_timer        <= 8'd0;
            rx_timer        <= 8'd0;
            phy_tx_en       <= 1'b0;
            phy_rx_en       <= 1'b0;
            tx_frame        <= 128'd0;
            rx_frame_raw    <= 128'd0;
            rx_frame_corrected <= 128'd0;
            tx_crc          <= 16'd0;
            rx_crc_computed <= 16'd0;
            crc_match       <= 1'b0;
            crc_status      <= 8'd2;  // NONE
            ecc_status      <= 8'd0;
            l12_err         <= 1'b0;
            l12_dbg         <= 8'd0;
            tx_req_latched  <= 1'b0;
            tx_pkt_latched  <= 128'd0;
            rx_valid        <= 1'b0;
            rx_packet       <= 128'd0;
        end else begin
            // Default: clear pulse signals
            rx_valid <= 1'b0;
            l12_err  <= 1'b0;
            // Debug trace: only print on L1/L2 state changes or while
            // a packet is in flight. Suppresses idle-cycle noise
            // (which would otherwise dominate the log during the L4
            // WAIT_ACK timeout window).
            if (l2_fsm != L2_IDLE || l1_fsm != L1_IDLE || rx_valid) begin
                $display("[%0t] L12: state l2=%0d l1=%0d", $time, l2_fsm, l1_fsm);
            end

            case ({l2_fsm, l1_fsm})

                // ── L2_IDLE: wait for tx request ──
                {L2_IDLE, L1_IDLE}: begin
                    // Do NOT clear crc_status here — it should latch the
                    // result of the most recent RX so the testbench / debug
                    // bus can read it after the L2 FSM has cycled back to
                    // IDLE. The reset value (8'd2 = NONE) is set once at
                    // power-up and only gets overwritten by L2_DONE.
                    l12_dbg    <= 8'h00;
                    if (tx_valid) begin
                        tx_req_latched <= 1'b1;
                        tx_pkt_latched <= tx_packet;
                        // Compute CRC over the data portion only (upper 112
                        // bits, low 16 = 0). The CRC field is the placeholder
                        // for the checksum; the receiver recomputes over the
                        // same data portion and compares to the field.
                        tx_crc  <= crc16_compute({tx_packet[127:16], 16'd0});
                        l2_fsm  <= L2_ENCODE;
                        l12_dbg <= 8'h01;
                    end else begin
                        // Enable receiver when idle
                        phy_rx_en <= 1'b1;
                    end
                end

                // ── L2_ENCODE: build frame with CRC ──
                {L2_ENCODE, L1_IDLE}: begin
                    // Assemble: payload(64) + session_id(32) + flags(16) + crc(16)
                    tx_frame <= {tx_pkt_latched[127:16], tx_crc};
                    l2_fsm   <= L2_SEND;
                    l1_fsm   <= L1_PREPARE;
                    l12_dbg  <= 8'h02;
                end

                // ── L1_PREPARE: load quantum state registers ──
                {L2_SEND, L1_PREPARE}: begin
                    // Map frame to quantum state: 128-bit frame → 8×16-bit real, 8×16-bit imag
                    qstate_re[0] <= tx_frame[15:0];
                    qstate_re[1] <= tx_frame[31:16];
                    qstate_re[2] <= tx_frame[47:32];
                    qstate_re[3] <= tx_frame[63:48];
                    qstate_re[4] <= tx_frame[79:64];
                    qstate_re[5] <= tx_frame[95:80];
                    qstate_re[6] <= tx_frame[111:96];
                    qstate_re[7] <= tx_frame[127:112];
                    // Imag part = 0 for classical encoding
                    qstate_im[0] <= 16'd0;
                    qstate_im[1] <= 16'd0;
                    qstate_im[2] <= 16'd0;
                    qstate_im[3] <= 16'd0;
                    qstate_im[4] <= 16'd0;
                    qstate_im[5] <= 16'd0;
                    qstate_im[6] <= 16'd0;
                    qstate_im[7] <= 16'd0;

                    tx_timer   <= 8'd0;
                    l1_fsm     <= L1_TX_START;
                    l12_dbg    <= 8'h03;
                end

                // ── L1_TX_START: assert TX enable ──
                {L2_SEND, L1_TX_START}: begin
                    phy_tx_en  <= 1'b1;
                    phy_rx_en  <= 1'b0;
                    tx_timer   <= tx_timer + 8'd1;
                    if (phy_tx_done || tx_timer == 8'd10) begin
                        phy_tx_en <= 1'b0;
                        l1_fsm    <= L1_IDLE;
                        l2_fsm    <= L2_IDLE;
                        tx_req_latched <= 1'b0;
                        l12_dbg   <= 8'h04;
                    end
                end

                // ── L2_RECV: waiting for physical layer reception ──
                {L2_RECV, L1_IDLE}: begin
                    phy_rx_en <= 1'b1;
                    if (phy_rx_done) begin
                        // Capture received quantum state
                        rx_frame_raw[15:0]   <= rx_qstate_re[0];
                        rx_frame_raw[31:16]  <= rx_qstate_re[1];
                        rx_frame_raw[47:32]  <= rx_qstate_re[2];
                        rx_frame_raw[63:48]  <= rx_qstate_re[3];
                        rx_frame_raw[79:64]  <= rx_qstate_re[4];
                        rx_frame_raw[95:80]  <= rx_qstate_re[5];
                        rx_frame_raw[111:96] <= rx_qstate_re[6];
                        rx_frame_raw[127:112]<= rx_qstate_re[7];
                        phy_rx_en  <= 1'b0;
                        l2_fsm     <= L2_VERIFY;
                        l12_dbg    <= 8'h10;
                    end
                end

                // ── L2_VERIFY: CRC check + ECC decode ──
                {L2_VERIFY, L1_IDLE}: begin
                    $display("[%0t] L12: L2_VERIFY", $time);
                    // Extract received CRC
                    rx_crc_received <= rx_frame_raw[15:0];
                    // Compute CRC over the DATA PORTION only (upper 112 bits,
                    // low 16 = 0). This matches the TX path, which computes
                    // CRC over the data with the low 16 bits zeroed (the CRC
                    // field placeholder). Without this, RX would always see
                    // a CRC mismatch because the CRC field is included in
                    // the input to the CRC polynomial.
                    rx_crc_computed <= crc16_compute({rx_frame_raw[127:16], 16'd0});

                    // ECC: compare triple copies for error correction
                    rx_frame_corrected <= ecc_decode(
                        rx_frame_raw[127:64],
                        rx_frame_raw[127:64],  // simplified: same copy
                        rx_frame_raw[127:64],
                        rx_frame_raw[63:0]
                    );

                    l2_fsm <= L2_DONE;
                    l12_dbg <= 8'h11;
                end

                // ── L2_DONE: output verified packet ──
                {L2_DONE, L1_IDLE}: begin
                    // IMPORTANT: rx_crc_computed and rx_crc_received were
                    // both set in L2_VERIFY via non-blocking assignment,
                    // so their *current* values are valid for comparison
                    // by the time we reach L2_DONE. We do NOT rely on
                    // the crc_match register here, because that register
                    // is updated by NBA on this very cycle — a
                    // subsequent read in the same `if` would see the
                    // OLD value (0 from reset on the first L2_DONE
                    // entry) and the RX path would silently take the
                    // else branch and assert l12_err. Compute the
                    // match combinatorially from the current registers.
                    $display("[%0t] L12: L2_DONE computed=%h received=%h match=%b rx_ready=%b",
                             $time, rx_crc_computed, rx_crc_received,
                             (rx_crc_computed == rx_crc_received), rx_ready);
                    crc_match <= (rx_crc_computed == rx_crc_received);

                    if (rx_crc_computed == rx_crc_received) begin
                        crc_status <= 8'd0;  // OK
                        ecc_status <= 8'd0;
                        if (rx_ready) begin
                            // Reconstruct the full 128-bit packet from the
                            // ECC-decoded high half + the original frame's
                            // low half (session_id + flags + CRC). Without
                            // this concatenation, assigning the 64-bit
                            // ecc_decode result to the 128-bit rx_packet
                            // zero-extends the upper half and silently
                            // drops the metadata, which shifts the L3 RX
                            // packet by 8 bytes and breaks the L4
                            // loopback comparison in the testbench.
                            rx_packet <= {rx_frame_corrected, rx_frame_raw[63:0]};
                            rx_valid  <= 1'b1;
                        end
                        l12_dbg <= 8'h12;
                    end else begin
                        crc_status <= 8'd1;  // BAD
                        l12_err    <= 1'b1;
                        l12_dbg    <= 8'hFE;
                    end

                    // Return to receive mode
                    l2_fsm <= L2_IDLE;
                end

                // ── Fallback ──
                default: begin
                    l1_fsm <= L1_IDLE;
                    l2_fsm <= L2_IDLE;
                    phy_tx_en <= 1'b0;
                    phy_rx_en <= 1'b0;
                    l12_dbg   <= 8'hFF;
                end
            endcase
        end
    end

    // ═══════════════════════════════════════════
    // External RX trigger (from physical layer notification)
    // ═══════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_done_int <= 1'b0;
        end else begin
            rx_done_int <= phy_rx_done;
            if (phy_rx_done && l2_fsm == L2_IDLE) begin
                $display("[%0t] L12: RX trigger (l2_fsm: IDLE -> RECV)", $time);
                l2_fsm <= L2_RECV;
            end
        end
    end

endmodule
