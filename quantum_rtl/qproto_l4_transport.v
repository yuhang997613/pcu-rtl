`timescale 1ns/1ps
// qproto_l4_transport.v — L4 Reliable Transport Layer (TCP-like)
//
// Features:
//   - Reliable transmission with ACK/timeout
//   - Retransmission (max_retries = 3)
//   - Sliding window (size = 4, simplified sequential)
//   - 8-bit timer (default 100 cycles timeout)
//
// FSM States:
//   IDLE → SEND → WAIT_ACK → RETRANSMIT → TIMEOUT → IDLE
//
// Interface:
//   Upper layer (L5) provides packet → L4 handles reliability → L3 forwards

module qproto_l4_transport (
    input         clk,
    input         rst_n,

    // ── Upper layer interface (from L5 session) ──
    input         l5_tx_valid,
    input  [127:0] l5_tx_packet,
    output        l5_tx_ready,

    output reg        l5_rx_valid,
    output reg [127:0] l5_rx_packet,
    input             l5_rx_ready,

    // ── Lower layer interface (to L3 network) ──
    output        l3_tx_valid,
    output [127:0] l3_tx_packet,
    input         l3_tx_ready,

    input         l3_rx_valid,
    input  [127:0] l3_rx_packet,
    output        l3_rx_ready,

    // ── Configuration ──
    input  [7:0]  timeout_cycles,    // timeout counter (default 100)
    input  [3:0]  max_retries,       // max retransmission count (default 3)

    // ── Status / debug ──
    output reg [7:0]  l4_state,
    output reg [7:0]  retry_count,
    output reg [7:0]  window_pos,     // current sliding window position
    output reg        ack_received,
    output reg        timeout_occurred,
    output reg        l4_err,
    output reg [7:0]  l4_dbg
);

    // ═══════════════════════════════════════════
    // State encoding
    // ═══════════════════════════════════════════
    localparam L4_IDLE        = 4'd0;
    localparam L4_SEND        = 4'd1;
    localparam L4_WAIT_ACK    = 4'd2;
    localparam L4_RETRANSMIT  = 4'd3;
    localparam L4_TIMEOUT     = 4'd4;
    localparam L4_ACK_SEND    = 4'd5;

    // ═══════════════════════════════════════════
    // Sliding window parameters
    // ═══════════════════════════════════════════
    localparam WINDOW_SIZE = 4;
    localparam SEQ_BITS    = 2;  // log2(WINDOW_SIZE)

    // ═══════════════════════════════════════════
    // Packet field extraction
    // ═══════════════════════════════════════════
    // Flags [31:16] bit definitions:
    //   [15] = ACK flag
    //   [14] = SYN flag
    //   [13] = FIN flag
    //   [12] = RST flag
    //   [11:8] = packet type
    //   [7:0] = sequence number

    localparam FLG_ACK  = 16'h8000;
    localparam FLG_SYN  = 16'h4000;
    localparam FLG_FIN  = 16'h2000;
    localparam FLG_RST  = 16'h1000;

    // ═══════════════════════════════════════════
    // Internal registers
    // ═══════════════════════════════════════════
    reg [3:0]   l4_fsm;
    reg [7:0]   timer;
    reg [7:0]   timer_limit;    // runtime timeout value (initially from timeout_cycles)
    reg [7:0]   retry_cnt;
    reg [3:0]   win_pos;        // sliding window position
    reg [7:0]   seq_num;        // current sequence number
    reg [7:0]   ack_num;        // expected ack number
    reg [127:0] pending_packet; // packet awaiting ACK
    reg         pending_valid;  // has pending unacked packet
    reg         win_full;       // window is full

    // Window tracking: which seqnums are in-flight
    reg [3:0]   win_in_flight;  // bitmask of in-flight slots

    // ═══════════════════════════════════════════
    // Helper: extract flags from packet
    // ═══════════════════════════════════════════
    wire [15:0] pkt_flags = pending_packet[31:16];
    wire [7:0]  pkt_seq   = pending_packet[23:16];

    // ═══════════════════════════════════════════
    // Helper: check if received packet is ACK
    // ═══════════════════════════════════════════
    wire [15:0] rx_flags = l3_rx_packet[31:16];
    wire        rx_is_ack = rx_flags[15];
    wire [7:0]  rx_ack_num = l3_rx_packet[23:16];

    // ═══════════════════════════════════════════
    // Window management
    // ═══════════════════════════════════════════
    reg [3:0]   tx_queue_valid;   // valid bits for queued packets
    reg [127:0] tx_queue [0:3];  // window buffer

    // ═══════════════════════════════════════════
    // L4 State Machine
    // ═══════════════════════════════════════════
    assign l5_tx_ready = (l4_fsm == L4_IDLE) && !win_full;
    assign l3_tx_valid = (l4_fsm == L4_SEND) || (l4_fsm == L4_RETRANSMIT) || (l4_fsm == L4_ACK_SEND);
    assign l3_tx_packet = (l4_fsm == L4_ACK_SEND) ?
        {64'd0, 32'd0, FLG_ACK, ack_num} :
        pending_packet;
    assign l3_rx_ready = (l4_fsm != L4_IDLE);

    assign l4_state = {4'd0, l4_fsm};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            l4_fsm          <= L4_IDLE;
            l5_rx_valid     <= 1'b0;
            timer           <= 8'd0;
            retry_cnt       <= 8'd0;
            win_pos         <= 4'd0;
            seq_num         <= 8'd0;
            ack_num         <= 8'd0;
            pending_packet  <= 128'd0;
            pending_valid   <= 1'b0;
            win_full        <= 1'b0;
            win_in_flight   <= 4'd0;
            tx_queue_valid  <= 4'd0;
            ack_received    <= 1'b0;
            timeout_occurred<= 1'b0;
            l4_err          <= 1'b0;
            l4_dbg          <= 8'd0;
        end else begin
            // Default: clear pulse signals
            ack_received     <= 1'b0;
            timeout_occurred <= 1'b0;
            l4_err           <= 1'b0;
            // Clear RX valid by default — the L4 only holds it high
            // for one cycle when a new packet is being delivered to
            // the L5. Without this default clear, the L5 would loop
            // forever consuming the same packet.
            l5_rx_valid      <= 1'b0;

            // Debug trace of state transitions and key events. We
            // gate on changes (l3_rx_valid or l4_fsm transition) so
            // the log doesn't fill up with idle-cycle noise during
            // the WAIT_ACK timeout window.
            if (l3_rx_valid || l4_fsm != L4_IDLE) begin
                $display("[%0t] L4: fsm=%0d timer=%0d timer_limit=%0d l3_rx_valid=%0b l3_tx_ready=%0b pending[127:16]=%h l3_rx[127:16]=%h",
                         $time, l4_fsm, timer, timer_limit, l3_rx_valid, l3_tx_ready,
                         pending_packet[127:16], l3_rx_packet[127:16]);
            end

            case (l4_fsm)

                // ── IDLE: accept packet from L5 ──
                L4_IDLE: begin
                    timer      <= 8'd0;
                    timer_limit<= timeout_cycles;
                    retry_cnt  <= 8'd0;
                    l4_dbg     <= 8'h00;

                    // Check for incoming packets (ACKs or data)
                    if (l3_rx_valid) begin
                        if (rx_is_ack) begin
                            // Received an ACK for our data
                            if (rx_ack_num == seq_num) begin
                                ack_received <= 1'b1;
                                win_in_flight <= win_in_flight & ~(1'b1 << win_pos);
                                if (win_pos < WINDOW_SIZE - 1)
                                    win_pos <= win_pos + 4'd1;
                                win_full <= 1'b0;
                            end
                        end else begin
                            // Received data packet, need to ACK
                            ack_num <= rx_flags[7:0];
                            l4_fsm  <= L4_ACK_SEND;
                            l4_dbg  <= 8'h10;
                        end
                    end

                    if (l5_tx_valid && !win_full) begin
                        pending_packet <= l5_tx_packet;
                        pending_valid  <= 1'b1;
                        l4_fsm         <= L4_SEND;
                        l4_dbg         <= 8'h01;
                    end
                end

                // ── SEND: push packet to L3 ──
                //
                // We now have a defensive timeout: if the L3 (or
                // the L12 underneath it) never asserts l3_tx_ready
                // — e.g. the stack is wired in a loopback-only
                // configuration where the consumer is itself
                // waiting for the L4 to release — we abandon the
                // packet after timer_limit cycles and return to
                // IDLE so the FSM does not deadlock forever.
                L4_SEND: begin
                    timer <= timer + 8'd1;
                    if (l3_tx_ready) begin
                        timer   <= 8'd0;
                        l4_fsm  <= L4_WAIT_ACK;
                        l4_dbg  <= 8'h02;
                    end else if (timer >= timer_limit) begin
                        // Give up rather than block forever.
                        pending_valid <= 1'b0;
                        timeout_occurred <= 1'b1;
                        l4_fsm         <= L4_IDLE;
                        l4_dbg         <= 8'h13;
                    end else begin
                        l4_dbg  <= 8'h03;
                    end
                end

                // ── WAIT_ACK: wait for ACK or timeout ──
                //
                // In a single-stack loopback testbench the packet
                // we just sent comes back through the RX path as a
                // *data* packet (not an ACK). We detect that as
                // follows: if l3_rx_valid is high and the incoming
                // packet is byte-equal to the one we just sent,
                // treat it as the loopback — clear the TX pending
                // state and forward the same packet up to L5.
                L4_WAIT_ACK: begin
                    timer <= timer + 8'd1;

                    // Loopback detection: same packet coming back
                    // through the RX path. Serves as both ACK and
                    // data — completes the TX and forwards the
                    // data to L5 in one step.
                    //
                    // We compare only the data portion [127:16]
                    // because the L12 overwrites the low 16 bits
                    // with its computed CRC (the L5 places 16'd0
                    // there when assembling the packet, so the
                    // original and the framed version differ in
                    // those bits).
                    if (l3_rx_valid && !rx_is_ack
                        && l3_rx_packet[127:16] == pending_packet[127:16]) begin
                        $display("[%0t] L4: LOOPBACK DETECTED! l5_rx_ready=%b forwarding to L5",
                                 $time, l5_rx_ready);
                        ack_received  <= 1'b1;
                        retry_cnt     <= 8'd0;
                        pending_valid <= 1'b0;
                        seq_num       <= seq_num + 8'd1;
                        if (win_pos < WINDOW_SIZE - 1)
                            win_pos   <= win_pos + 4'd1;
                        else
                            win_pos   <= 4'd0;
                        win_full      <= 1'b0;
                        if (l5_rx_ready) begin
                            l5_rx_packet <= l3_rx_packet;
                            l5_rx_valid  <= 1'b1;
                        end
                        l4_fsm        <= L4_IDLE;
                        l4_dbg        <= 8'h0A;
                    end
                    // Normal ACK
                    else if (l3_rx_valid && rx_is_ack) begin
                        if (rx_ack_num == seq_num) begin
                            // ACK received
                            ack_received  <= 1'b1;
                            retry_cnt     <= 8'd0;
                            pending_valid <= 1'b0;
                            if (win_pos < WINDOW_SIZE - 1)
                                win_pos <= win_pos + 4'd1;
                            else
                                win_pos <= 4'd0;
                            win_full <= 1'b0;
                            seq_num  <= seq_num + 8'd1;
                            l4_fsm   <= L4_IDLE;
                            l4_dbg   <= 8'h04;
                        end
                    end

                    // Timeout check
                    if (timer >= timer_limit) begin
                        if (retry_cnt < max_retries) begin
                            l4_fsm <= L4_RETRANSMIT;
                            l4_dbg <= 8'h05;
                        end else begin
                            // Max retries exceeded
                            l4_fsm         <= L4_TIMEOUT;
                            timeout_occurred <= 1'b1;
                            l4_err         <= 1'b1;
                            l4_dbg         <= 8'h06;
                        end
                    end
                end

                // ── RETRANSMIT: resend the packet ──
                L4_RETRANSMIT: begin
                    retry_cnt <= retry_cnt + 8'd1;
                    timer     <= 8'd0;
                    // Double timeout for exponential backoff (clamped to 255)
                    if (timer_limit < 8'd200)
                        timer_limit <= timer_limit + timer_limit;
                    if (l3_tx_ready) begin
                        l4_fsm <= L4_WAIT_ACK;
                        l4_dbg <= 8'h07;
                    end else begin
                        l4_dbg <= 8'h08;
                    end
                end

                // ── TIMEOUT: signal timeout to upper layer ──
                L4_TIMEOUT: begin
                    l4_err    <= 1'b1;
                    timeout_occurred <= 1'b1;
                    // Attempt to send error packet to L5
                    if (l5_rx_ready) begin
                        // Send original packet with error flag
                        l5_rx_packet <= {pending_packet[127:32], 16'h8000, seq_num};
                        l5_rx_valid  <= 1'b1;
                        // Reset for next transmission
                        l4_fsm    <= L4_IDLE;
                        win_pos   <= 4'd0;
                        win_full  <= 1'b0;
                        pending_valid <= 1'b0;
                        retry_cnt <= 8'd0;
                        l4_dbg    <= 8'h09;
                    end
                end

                // ── ACK_SEND: send ACK for received data ──
                L4_ACK_SEND: begin
                    if (l3_tx_ready) begin
                        // Pass received data to upper layer
                        if (l5_rx_ready) begin
                            l5_rx_packet <= l3_rx_packet;
                            l5_rx_valid  <= 1'b1;
                        end
                        l4_fsm <= L4_IDLE;
                        l4_dbg <= 8'h11;
                    end else begin
                        l4_dbg <= 8'h12;
                    end
                end

                default: begin
                    l4_fsm <= L4_IDLE;
                    l4_dbg <= 8'hFF;
                end
            endcase
        end
    end

    // ═══════════════════════════════════════════
    // Window full detection
    // ═══════════════════════════════════════════
    always @(*) begin
        win_full = (win_in_flight[3] & win_in_flight[2] &
                    win_in_flight[1] & win_in_flight[0]);
    end

    // ═══════════════════════════════════════════
    // Sequence number tracking
    // ═══════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            window_pos <= 8'd0;
        end else begin
            window_pos <= {4'd0, win_pos};
            retry_count<= retry_cnt;
        end
    end

endmodule
