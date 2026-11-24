`timescale 1ns/1ps
// qproto_l5_session.v — L5 Session Management Layer
//
// Features:
//   - Session ID generation (32-bit: packet_id + timestamp)
//   - Session state tracking: 0=IDLE, 1=ACTIVE, 2=CLOSED, 3=TIMEOUT
//   - Heartbeat mechanism for session keepalive
//   - Session multiplexing (up to 4 concurrent sessions)
//
// Session ID format [31:0]:
//   [31:24] = source crane ID (8-bit)
//   [23:16] = dest crane ID (8-bit)
//   [15:0]  = packet_id / sequence counter

module qproto_l5_session (
    input         clk,
    input         rst_n,

    // ── Upper layer interface (from L6/L7 encoder) ──
    input         l6_tx_valid,
    input  [63:0] l6_payload,          // raw application payload
    input  [7:0]  l6_src_crane_id,     // source crane ID
    input  [7:0]  l6_dest_crane_id,    // destination crane ID
    input  [15:0] l6_msg_type,         // message type code
    output        l6_tx_ready,

    output reg        l6_rx_valid,
    output reg [63:0] l6_rx_payload,
    output reg [7:0]  l6_rx_src_crane_id,
    output reg [7:0]  l6_rx_dest_crane_id,
    output reg [15:0] l6_rx_msg_type,
    input             l6_rx_ready,

    // ── Lower layer interface (to L4 transport) ──
    output        l4_tx_valid,
    output [127:0] l4_tx_packet,
    input         l4_tx_ready,

    input         l4_rx_valid,
    input  [127:0] l4_rx_packet,
    output        l4_rx_ready,

    input         l4_timeout,          // timeout notification from L4

    // ── Heartbeat ──
    input  [15:0] heartbeat_interval,  // heartbeat interval in cycles
    output reg    heartbeat_tx,        // pulse to trigger heartbeat send

    // ── Status / debug ──
    output reg [1:0] session_state,    // 0=IDLE, 1=ACTIVE, 2=CLOSED, 3=TIMEOUT
    output reg [31:0] current_session_id,
    output reg [7:0]  active_sessions, // count of active sessions
    output reg [7:0]  l5_dbg
);

    // ═══════════════════════════════════════════
    // Session states
    // ═══════════════════════════════════════════
    localparam SESS_IDLE    = 2'd0;
    localparam SESS_ACTIVE  = 2'd1;
    localparam SESS_CLOSED  = 2'd2;
    localparam SESS_TIMEOUT = 2'd3;

    // ═══════════════════════════════════════════
    // Session table (4 concurrent sessions)
    // ═══════════════════════════════════════════
    localparam MAX_SESSIONS = 4;

    reg  [31:0] session_id_table [0:3];
    reg  [1:0]  session_state_table [0:3];
    reg  [15:0] session_timer [0:3];
    reg  [3:0]  session_valid;     // bitmask of valid sessions

    // ═══════════════════════════════════════════
    // Internal state
    // ═══════════════════════════════════════════
    reg [3:0]   l5_fsm;
    reg [15:0]  hb_counter;
    reg [31:0]  session_id;
    reg [7:0]   pkt_counter;       // packet counter for session_id generation
    reg [127:0] assembled_packet;  // packet to send to L4
    reg         pending_send;

    localparam L5_IDLE    = 4'd0;
    localparam L5_CREATE  = 4'd1;
    localparam L5_ASSEMBLE= 4'd2;
    localparam L5_SEND    = 4'd3;
    localparam L5_RECV    = 4'd4;
    localparam L5_HB_CHECK= 4'd5;
    localparam L5_CLOSE   = 4'd6;

    // ═══════════════════════════════════════════
    // Packet format [127:0]:
    //   [127:64]  payload (64-bit)
    //   [63:32]   session_id (32-bit)
    //   [31:16]   flags (16-bit)
    //   [15:0]    CRC placeholder (filled by L1/L2)
    //
    // Flags [31:16]:
    //   [15:12]  msg_type[3:0]
    //   [11:8]   msg_type[7:4]
    //   [7:0]    src_crane_id (reuse lower byte for routing hint)
    // ═══════════════════════════════════════════

    assign l6_tx_ready = (l5_fsm == L5_IDLE);
    assign l4_tx_valid = (l5_fsm == L5_SEND) && pending_send;
    assign l4_tx_packet = assembled_packet;
    assign l4_rx_ready = 1'b1;

    // ═══════════════════════════════════════════
    // Heartbeat
    // ═══════════════════════════════════════════
    wire heartbeat_pulse = (hb_counter >= heartbeat_interval) && (session_state == SESS_ACTIVE);

    // ═══════════════════════════════════════════
    // Session timer update logic
    // ═══════════════════════════════════════════
    reg session_timer_updated;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            session_timer_updated <= 1'b0;
        end else begin
            session_timer_updated <= 1'b0;
        end
    end

    // ═══════════════════════════════════════════
    // Main FSM
    // ═══════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            l5_fsm          <= L5_IDLE;
            l5_dbg          <= 8'd0;
            session_state   <= SESS_IDLE;
            session_id      <= 32'd0;
            current_session_id <= 32'd0;
            pkt_counter     <= 8'd0;
            hb_counter      <= 16'd0;
            assembled_packet<= 128'd0;
            pending_send    <= 1'b0;
            active_sessions <= 8'd0;
            heartbeat_tx    <= 1'b0;
            l6_rx_valid     <= 1'b0;

            session_valid   <= 4'd0;
        end else begin
            // Default: clear pulse signals
            l6_rx_valid <= 1'b0;
            heartbeat_tx <= 1'b0;

            // Debug trace: print on state transitions or when L4
            // reports a new incoming packet. Suppresses per-cycle
            // idle noise.
            if (l5_fsm != L5_IDLE || l4_rx_valid || heartbeat_tx) begin
                $display("[%0t] L5: fsm=%0d l4_rx_valid=%b l5_state=%b l4_tx_ready=%b l5_tx_valid=%b",
                         $time, l5_fsm, l4_rx_valid, session_state,
                         l4_tx_ready, l4_tx_valid);
            end

            case (l5_fsm)

                // ── IDLE: wait for data or heartbeat ──
                L5_IDLE: begin
                    // Check for incoming packets from L4
                    if (l4_rx_valid) begin
                        $display("[%0t] L5: l4_rx_valid=1 l4_rx_packet[127:64]=%h [63:32]=%h [31:16]=%h [15:0]=%h l6_rx_ready=%b",
                                 $time, l4_rx_packet[127:64], l4_rx_packet[63:32],
                                 l4_rx_packet[31:16], l4_rx_packet[15:0], l6_rx_ready);
                        session_id <= l4_rx_packet[63:32];

                        // Decode and forward to upper layer
                        if (l6_rx_ready) begin
                            l6_rx_payload      <= l4_rx_packet[127:64];
                            l6_rx_src_crane_id <= l4_rx_packet[63:56];
                            l6_rx_dest_crane_id<= l4_rx_packet[55:48];
                            l6_rx_msg_type     <= l4_rx_packet[31:16];
                            l6_rx_valid        <= 1'b1;
                        end

                        // Update session timers: reset matched, increment others
                        if (session_valid[0]) begin
                            if (session_id_table[0] == l4_rx_packet[63:32])
                                session_timer[0] <= 16'd0;
                            else
                                session_timer[0] <= session_timer[0] + 16'd1;
                        end
                        if (session_valid[1]) begin
                            if (session_id_table[1] == l4_rx_packet[63:32])
                                session_timer[1] <= 16'd0;
                            else
                                session_timer[1] <= session_timer[1] + 16'd1;
                        end
                        if (session_valid[2]) begin
                            if (session_id_table[2] == l4_rx_packet[63:32])
                                session_timer[2] <= 16'd0;
                            else
                                session_timer[2] <= session_timer[2] + 16'd1;
                        end
                        if (session_valid[3]) begin
                            if (session_id_table[3] == l4_rx_packet[63:32])
                                session_timer[3] <= 16'd0;
                            else
                                session_timer[3] <= session_timer[3] + 16'd1;
                        end
                        l5_fsm <= L5_IDLE;
                        l5_dbg <= 8'h20;
                    end

                    // Check for timeout notification from L4
                    if (l4_timeout) begin
                        session_state <= SESS_TIMEOUT;
                        l5_fsm        <= L5_CLOSE;
                        l5_dbg        <= 8'h30;
                    end

                    // Accept new data from L6
                    if (l6_tx_valid) begin
                        // Generate session ID: {src_id, dest_id, 16'h0}
                        // The 16-bit zero-pad is appended at the LOW end so the
                        // source/dest bytes line up with packet[63:48], which
                        // is exactly where the RX side reads them from. Using
                        // {src, dest, pkt_counter} (a 24-bit value) would
                        // zero-extend into the high byte of session_id and
                        // push src/dest down to packet[55:40] instead.
                        session_id <= {l6_src_crane_id, l6_dest_crane_id, 16'd0};
                        pkt_counter <= pkt_counter + 8'd1;
                        session_state <= SESS_ACTIVE;
                        l5_fsm        <= L5_CREATE;
                        l5_dbg        <= 8'h01;
                    end

                    // Heartbeat check
                    if (heartbeat_pulse) begin
                        hb_counter <= 16'd0;
                        // Send heartbeat (minimal packet)
                        assembled_packet <= {64'd0, session_id, 16'h0001, 16'd0};
                        pending_send     <= 1'b1;
                        l5_fsm           <= L5_SEND;
                        heartbeat_tx     <= 1'b1;
                        l5_dbg           <= 8'h40;
                    end else if (session_state == SESS_ACTIVE) begin
                        hb_counter <= hb_counter + 16'd1;
                    end
                end

                // ── CREATE: register new session ──
                L5_CREATE: begin
                    // Find free session slot and register (simplified: use slot 0 if free, else 1)
                    if (!session_valid[0]) begin
                        session_id_table[0]  <= session_id;
                        session_state_table[0] <= SESS_ACTIVE;
                        session_timer[0]     <= 16'd0;
                        session_valid        <= session_valid | 4'd1;
                    end else if (!session_valid[1]) begin
                        session_id_table[1]  <= session_id;
                        session_state_table[1] <= SESS_ACTIVE;
                        session_timer[1]     <= 16'd0;
                        session_valid        <= session_valid | 4'd2;
                    end else if (!session_valid[2]) begin
                        session_id_table[2]  <= session_id;
                        session_state_table[2] <= SESS_ACTIVE;
                        session_timer[2]     <= 16'd0;
                        session_valid        <= session_valid | 4'd4;
                    end else if (!session_valid[3]) begin
                        session_id_table[3]  <= session_id;
                        session_state_table[3] <= SESS_ACTIVE;
                        session_timer[3]     <= 16'd0;
                        session_valid        <= session_valid | 4'd8;
                    end
                    active_sessions  <= active_sessions + 8'd1;
                    current_session_id <= session_id;

                    l5_fsm <= L5_ASSEMBLE;
                    l5_dbg <= 8'h02;
                end

                // ── ASSEMBLE: build packet for L4 ──
                L5_ASSEMBLE: begin
                    // Assemble: payload(64) + session_id(32) + flags(16) + crc(16)
                    assembled_packet <= {l6_payload, session_id, l6_msg_type, 16'd0};
                    pending_send     <= 1'b1;
                    l5_fsm           <= L5_SEND;
                    l5_dbg           <= 8'h03;
                end

                // ── SEND: push packet to L4 ──
                //
                // The L5 also drops out of SEND if the L4 reports
                // an incoming packet (l4_rx_valid=1) — typically a
                // loopback that has just been self-acknowledged by
                // the L4 transport. Without this, the L5 would stay
                // parked in SEND until the L4 returns to IDLE,
                // which never happens because the L4 is also
                // waiting for the L5 to consume the RX. The
                // consumed RX is then processed in L5_IDLE on the
                // next cycle.
                L5_SEND: begin
                    if (l4_tx_ready) begin
                        pending_send   <= 1'b0;
                        l5_fsm         <= L5_IDLE;
                        l5_dbg         <= 8'h04;
                    end else if (l4_rx_valid) begin
                        $display("[%0t] L5: SEND->IDLE (rx_valid=1 during SEND, packet=0x%h)",
                                 $time, l4_rx_packet[127:64]);
                        l5_fsm <= L5_IDLE;
                        l5_dbg <= 8'h06;
                    end else begin
                        l5_dbg         <= 8'h05;
                    end
                end

                // ── CLOSE: terminate session ──
                L5_CLOSE: begin
                    // Mark session as closed
                    session_state <= SESS_CLOSED;
                    if (session_valid[0])
                        session_valid <= session_valid & ~4'd1;
                    else if (session_valid[1])
                        session_valid <= session_valid & ~4'd2;
                    else if (session_valid[2])
                        session_valid <= session_valid & ~4'd4;
                    else if (session_valid[3])
                        session_valid <= session_valid & ~4'd8;
                    if (active_sessions > 8'd0)
                        active_sessions <= active_sessions - 8'd1;
                    current_session_id <= 32'd0;

                    // Return to idle
                    session_state <= SESS_IDLE;
                    l5_fsm        <= L5_IDLE;
                    l5_dbg        <= 8'h31;
                end

                default: begin
                    l5_fsm <= L5_IDLE;
                    l5_dbg <= 8'hFF;
                end
            endcase
        end
    end

endmodule
