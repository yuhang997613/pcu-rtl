/*
 * qproto_stack.v — Top-level 7-layer OSI Quantum Protocol Stack
 *
 * Layer Architecture:
 *   L7_APPLICATION: Message type recognition, source/dest crane ID, payload encapsulation
 *   L6_PRESENTATION: Classic data → quantum state encoding, CRC32 checksum
 *   L5_SESSION: Session ID generation, session state management (active/closed/timeout)
 *   L4_TRANSPORT: Reliable transmission with retransmission (max_retries=3), sliding window (size=4)
 *   L3_NETWORK: Route table lookup, TTL decrement, XY routing
 *   L2_DATALINK: Error correction (repetition code + parity), CRC check
 *   L1_PHYSICAL: Quantum state register read/write, timing control
 *
 * Packet Format [127:0]:
 *   [127:64]  payload (64-bit application data)
 *   [63:32]   session_id (32-bit)
 *   [31:16]   flags (16-bit: ACK/SYN/FIN/RST + msg_type)
 *   [15:0]    crc (16-bit checksum)
 *
 * L3 Route Format (internal):
 *   Uses XY routing (reuse NoC pattern from cru_noc.v)
 *   Route decision: compare dest_x/dest_y with current node_x/node_y
 *
 * Configuration Parameters:
 *   L4_TIMEOUT_CYCLES  — 8-bit timeout counter (default: 100)
 *   L4_MAX_RETRIES     — max retransmission count (default: 3)
 *   L5_HB_INTERVAL     — heartbeat interval in cycles (default: 1000)
 *   L3_TTL_DEFAULT     — default TTL value (default: 8)
 *
 * Data Flow (TX):
 *   Application → L67(L7+L6) encode → L5 session → L4 transport → L3 network → L12(L1+L2) → Physical
 *
 * Data Flow (RX):
 *   Physical → L12(L1+L2) decode → L3 network → L4 transport → L5 session → L67(L7+L6) decode → Application
 */

module qproto_stack (
    input         clk,
    input         rst_n,

    // ═══════════════════════════════════════════
    // Application Layer Interface
    // ═══════════════════════════════════════════
    // TX: application sends data into the stack
    input         app_tx_valid,
    input  [63:0] app_tx_payload,
    input  [15:0] app_tx_msg_type,
    input  [7:0]  app_tx_src_crane_id,
    input  [7:0]  app_tx_dest_crane_id,
    output        app_tx_ready,

    // RX: application receives decoded data
    output        app_rx_valid,
    output [63:0] app_rx_payload,
    output [15:0] app_rx_msg_type,
    output [7:0]  app_rx_src_crane_id,
    output [7:0]  app_rx_dest_crane_id,
    input         app_rx_ready,

    // ═══════════════════════════════════════════
    // Network Layer Interface (NoC integration)
    // ═══════════════════════════════════════════
    input  [4:0]  node_x,             // current node X coordinate
    input  [4:0]  node_y,             // current node Y coordinate
    input  [5:0]  noc_dest_x,         // NoC destination X (for route hint)
    input  [5:0]  noc_dest_y,         // NoC destination Y (for route hint)

    // NoC flit interface (16-bit, compatible with cru_noc.v)
    input  [15:0] noc_flit_in,
    input         noc_flit_valid,
    output        noc_flit_ready,
    output reg [15:0] noc_flit_out,
    output reg        noc_flit_out_valid,
    input         noc_flit_out_ready,

    // ═══════════════════════════════════════════
    // Physical Layer: Quantum State Registers
    // ═══════════════════════════════════════════
    output [15:0] qstate_re [0:7],    // 8-dim quantum state real part
    output [15:0] qstate_im [0:7],    // 8-dim quantum state imag part
    input  [15:0] rx_qstate_re [0:7],
    input  [15:0] rx_qstate_im [0:7],

    // Physical layer timing
    input         phy_tx_done,
    input         phy_rx_done,

    // ═══════════════════════════════════════════
    // Configuration
    // ═══════════════════════════════════════════
    input  [7:0]  l4_timeout_cycles,     // L4 timeout (default 100)
    input  [3:0]  l4_max_retries,        // L4 max retries (default 3)
    input  [15:0] l5_heartbeat_interval, // L5 heartbeat interval
    input  [7:0]  l3_ttl_default,        // L3 default TTL (default 8)

    // ═══════════════════════════════════════════
    // Status / Debug Outputs
    // ═══════════════════════════════════════════
    output [7:0]  stack_l12_crc_status,
    output [7:0]  stack_l12_ecc_status,
    output [7:0]  stack_l4_state,
    output [7:0]  stack_l4_retry_count,
    output [7:0]  stack_l4_window_pos,
    output [1:0]  stack_l5_session_state,
    output [31:0] stack_l5_session_id,
    output [7:0]  stack_l5_active_sessions,
    output [7:0]  stack_l67_msg_type,
    output [15:0] stack_l67_crc,
    output [7:0]  stack_l3_ttl,
    output reg [7:0]  stack_status,     // overall stack status byte
    output [7:0]  stack_dbg
);

    // ═══════════════════════════════════════════
    // Configuration defaults
    // ═══════════════════════════════════════════
    localparam L4_TIMEOUT_DEFAULT  = 8'd100;
    localparam L4_MAX_RETRY_DEFAULT= 4'd3;
    localparam L5_HB_DEFAULT       = 16'd1000;
    localparam L3_TTL_DEFAULT      = 8'd8;
    localparam WINDOW_SIZE         = 4;

    // ═══════════════════════════════════════════
    // Internal signals: L67 ↔ L5
    // ═══════════════════════════════════════════
    wire        l67_to_l5_valid;
    wire [63:0] l67_to_l5_payload;
    wire [7:0]  l67_to_l5_src;
    wire [7:0]  l67_to_l5_dest;
    wire [15:0] l67_to_l5_msg_type;
    wire        l5_to_l67_ready;     // L5 ready to accept TX from L67

    wire        l5_to_l67_valid;
    wire [63:0] l5_to_l67_payload;
    wire [7:0]  l5_to_l67_src;
    wire [7:0]  l5_to_l67_dest;
    wire [15:0] l5_to_l67_msg_type;

    // ═══════════════════════════════════════════
    // Internal signals: L5 ↔ L4
    // ═══════════════════════════════════════════
    wire        l5_to_l4_valid;
    wire [127:0] l5_to_l4_packet;
    wire        l4_to_l5_tx_ready;   // L4 → L5: ready to accept TX packet

    wire        l4_to_l5_valid;
    wire [127:0] l4_to_l5_packet;
    wire        l5_to_l4_rx_ready;   // L5 → L4: ready to accept RX packet

    wire        l4_timeout_sig;

    // ═══════════════════════════════════════════
    // Internal signals: L4 ↔ L3
    // ═══════════════════════════════════════════
    wire        l4_to_l3_valid;
    wire [127:0] l4_to_l3_packet;

    reg         l3_to_l4_valid;
    reg [127:0] l3_to_l4_packet;

    // ═══════════════════════════════════════════
    // Internal signals: L3 ↔ L12
    // ═══════════════════════════════════════════
    wire        l3_to_l12_valid;
    wire [127:0] l3_to_l12_packet;

    wire        l12_to_l3_valid;
    wire [127:0] l12_to_l3_packet;

    // ═══════════════════════════════════════════
    // Heartbeat signal
    // ═══════════════════════════════════════════
    wire        heartbeat_tx;

    // ═══════════════════════════════════════════
    // Physical layer signals
    // ═══════════════════════════════════════════
    wire        phy_tx_en;
    wire        phy_rx_en;

    // ═══════════════════════════════════════════
    // L3 internal route signals
    // ═══════════════════════════════════════════
    reg  [5:0] route_dest_x;
    reg  [5:0] route_dest_y;
    reg  [7:0] current_ttl;
    reg  [2:0] route_port;       // output port: 0=Local, 1=North, 2=South, 3=East, 4=West
    reg  [1:0] rx_noc_state;     // NoC flit receive state machine

    localparam PORT_LOCAL = 3'd0;
    localparam PORT_NORTH = 3'd1;
    localparam PORT_SOUTH = 3'd2;
    localparam PORT_EAST  = 3'd3;
    localparam PORT_WEST  = 3'd4;

    localparam NOC_RX_IDLE   = 2'd0;
    localparam NOC_RX_FLIT   = 2'd1;
    localparam NOC_RX_ROUTE  = 2'd2;
    localparam NOC_RX_FWD    = 2'd3;

    // ═══════════════════════════════════════════
    // Stack status encoding
    // ═══════════════════════════════════════════
    localparam STK_OK      = 8'h00;
    localparam STK_L12_ERR = 8'h01;
    localparam STK_L4_ERR  = 8'h02;
    localparam STK_L5_ERR  = 8'h03;
    localparam STK_L3_ERR  = 8'h04;

    // L5 session state value used to flag a timed-out session. The
    // encoding matches qproto_l5_session.v (SESS_TIMEOUT = 2'd3).
    localparam SESS_TIMEOUT = 2'd3;

    // ═══════════════════════════════════════════
    // L7_APPLICATION + L6_PRESENTATION: qproto_l67_encoder
    // ═══════════════════════════════════════════
    qproto_l67_encoder u_l67 (
        .clk(clk),
        .rst_n(rst_n),

        // Application input
        .app_tx_valid(app_tx_valid),
        .app_payload(app_tx_payload),
        .app_msg_type(app_tx_msg_type),
        .app_src_crane_id(app_tx_src_crane_id),
        .app_dest_crane_id(app_tx_dest_crane_id),
        .app_tx_ready(app_tx_ready),

        // Output to L5
        .l5_tx_valid(l67_to_l5_valid),
        .l5_payload(l67_to_l5_payload),
        .l5_src_crane_id(l67_to_l5_src),
        .l5_dest_crane_id(l67_to_l5_dest),
        .l5_msg_type(l67_to_l5_msg_type),
        .l5_tx_ready(l5_to_l67_ready),  // wired to L5's l6_tx_ready

        // Input from L5 (received data)
        .l5_rx_valid(l5_to_l67_valid),
        .l5_rx_payload(l5_to_l67_payload),
        .l5_rx_src_crane_id(l5_to_l67_src),
        .l5_rx_dest_crane_id(l5_to_l67_dest),
        .l5_rx_msg_type(l5_to_l67_msg_type),
        .l5_rx_ready(),

        // Output to application
        .app_rx_valid(app_rx_valid),
        .app_rx_payload(app_rx_payload),
        .app_rx_msg_type(app_rx_msg_type),
        .app_rx_src_crane_id(app_rx_src_crane_id),
        .app_rx_dest_crane_id(app_rx_dest_crane_id),
        .app_rx_ready(app_rx_ready),

        // Debug
        .msg_type_recognized(stack_l67_msg_type),
        .crc_value(stack_l67_crc),
        .l67_dbg()  // internal
    );

    // ═══════════════════════════════════════════
    // L5_SESSION: qproto_l5_session
    // ═══════════════════════════════════════════
    qproto_l5_session u_l5 (
        .clk(clk),
        .rst_n(rst_n),

        // From L6/L7
        .l6_tx_valid(l67_to_l5_valid),
        .l6_payload(l67_to_l5_payload),
        .l6_src_crane_id(l67_to_l5_src),
        .l6_dest_crane_id(l67_to_l5_dest),
        .l6_msg_type(l67_to_l5_msg_type),
        .l6_tx_ready(l5_to_l67_ready),

        // To L6/L7 (received)
        .l6_rx_valid(l5_to_l67_valid),
        .l6_rx_payload(l5_to_l67_payload),
        .l6_rx_src_crane_id(l5_to_l67_src),
        .l6_rx_dest_crane_id(l5_to_l67_dest),
        .l6_rx_msg_type(l5_to_l67_msg_type),
        .l6_rx_ready(1'b1),

        // To L4 transport
        .l4_tx_valid(l5_to_l4_valid),
        .l4_tx_packet(l5_to_l4_packet),
        .l4_tx_ready(l4_to_l5_tx_ready),  // L4 → L5: ready to accept TX

        // From L4 transport
        .l4_rx_valid(l4_to_l5_valid),
        .l4_rx_packet(l4_to_l5_packet),
        .l4_rx_ready(l5_to_l4_rx_ready),  // L5 → L4: ready to accept RX

        .l4_timeout(l4_timeout_sig),

        // Heartbeat
        .heartbeat_interval(l5_heartbeat_interval),
        .heartbeat_tx(heartbeat_tx),

        // Debug
        .session_state(stack_l5_session_state),
        .current_session_id(stack_l5_session_id),
        .active_sessions(stack_l5_active_sessions),
        .l5_dbg()
    );

    // ═══════════════════════════════════════════
    // L4_TRANSPORT: qproto_l4_transport
    // ═══════════════════════════════════════════
    //
    // NB: l3_tx_ready is wired to the L12's tx_ready so the L4 only
    //     advances out of SEND when the L12 has actually latched the
    //     packet (otherwise the packet sits in L4 SEND forever — the
    //     pre-P3 deadlock). l3_rx_ready is wired through to gate the
    //     L3→L4 RX path in the always block below.
    wire        l4_l3_rx_ready;
    wire        l12_tx_ready;

    qproto_l4_transport u_l4 (
        .clk(clk),
        .rst_n(rst_n),

        // From L5
        .l5_tx_valid(l5_to_l4_valid),
        .l5_tx_packet(l5_to_l4_packet),
        .l5_tx_ready(l4_to_l5_tx_ready),  // L4 drives this for L5

        // To L5
        .l5_rx_valid(l4_to_l5_valid),
        .l5_rx_packet(l4_to_l5_packet),
        .l5_rx_ready(l5_to_l4_rx_ready),  // L5 drives this for L4

        // To L3 network
        .l3_tx_valid(l4_to_l3_valid),
        .l3_tx_packet(l4_to_l3_packet),
        .l3_tx_ready(l12_tx_ready),       // <-- wired to L12

        // From L3 network
        .l3_rx_valid(l3_to_l4_valid),
        .l3_rx_packet(l3_to_l4_packet),
        .l3_rx_ready(l4_l3_rx_ready),      // <-- wired back to L3 RX gate

        // Configuration
        .timeout_cycles(l4_timeout_cycles),
        .max_retries(l4_max_retries),

        // Debug
        .l4_state(stack_l4_state),
        .retry_count(stack_l4_retry_count),
        .window_pos(stack_l4_window_pos),
        .ack_received(),
        .timeout_occurred(l4_timeout_sig),
        .l4_err(),
        .l4_dbg()
    );

    // ═══════════════════════════════════════════
    // L3_NETWORK: Route table lookup, TTL decrement, XY routing
    // ═══════════════════════════════════════════

    // L3 TX path: packet from L4 → route decision → L12
    assign l3_to_l12_valid = l4_to_l3_valid;

    // Extract route info from packet (dest coords in session_id upper bits)
    wire [7:0] pkt_dest_crane = l4_to_l3_packet[63:56];  // upper byte of session_id

    // Route decision (XY routing pattern, similar to cru_noc.v)
    always @(*) begin
        // Simple XY routing: compare dest with current node
        if (pkt_dest_crane[5:0] > node_x)
            route_port = PORT_EAST;
        else if (pkt_dest_crane[5:0] < node_x)
            route_port = PORT_WEST;
        else if (pkt_dest_crane[5:0] > node_y)
            route_port = PORT_SOUTH;
        else if (pkt_dest_crane[5:0] < node_y)
            route_port = PORT_NORTH;
        else
            route_port = PORT_LOCAL;

        route_dest_x = {6{1'b0}} | noc_dest_x;
        route_dest_y = {6{1'b0}} | noc_dest_y;
    end

    // TTL decrement
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            current_ttl <= l3_ttl_default;
        end else begin
            if (l4_to_l3_valid) begin
                current_ttl <= current_ttl - 8'd1;
            end else begin
                current_ttl <= l3_ttl_default;
            end
        end
    end

    assign stack_l3_ttl = current_ttl;

    // ═══════════════════════════════════════════
    // L3 RX path: L12 → route check → L4
    //
    // The L4 transport gates this with l3_rx_ready (== 1 when the L4
    // is in any non-IDLE state — it accepts the packet during SEND
    // and ACK_SEND, but not while idle-locked). The packet is
    // re-presented until the L4 takes it, eliminating the original
    // single-cycle pulse-and-miss race.
    // ═══════════════════════════════════════════
    reg l3_rx_pending;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            l3_rx_pending   <= 1'b0;
            l3_to_l4_valid  <= 1'b0;
            l3_to_l4_packet <= 128'd0;
        end else begin
            l3_to_l4_valid <= 1'b0;
            if (l12_to_l3_valid && l4_l3_rx_ready) begin
                l3_rx_pending   <= 1'b1;
                l3_to_l4_packet <= l12_to_l3_packet;
                l3_to_l4_valid  <= 1'b1;
                $display("[%0t] L3: l12_to_l3_valid=1 l4_l3_rx_ready=1 -> asserting l3_to_l4_valid", $time);
            end else if (l3_rx_pending && !l12_to_l3_valid) begin
                l3_rx_pending <= 1'b0;
            end
        end
    end

    // ═══════════════════════════════════════════
    // L1_PHYSICAL + L2_DATALINK: qproto_l12_handler
    // ═══════════════════════════════════════════
    qproto_l12_handler u_l12 (
        .clk(clk),
        .rst_n(rst_n),

        // TX from L3
        .tx_valid(l3_to_l12_valid),
        .tx_packet(l4_to_l3_packet),
        .tx_ready(l12_tx_ready),           // <-- exposed to L4

        // RX to L3
        .rx_valid(l12_to_l3_valid),
        .rx_packet(l12_to_l3_packet),
        .rx_ready(1'b1),

        // Physical layer: quantum state
        .qstate_re(qstate_re),
        .qstate_im(qstate_im),
        .rx_qstate_re(rx_qstate_re),
        .rx_qstate_im(rx_qstate_im),

        // Timing control
        .phy_tx_en(phy_tx_en),
        .phy_rx_en(phy_rx_en),
        .phy_tx_done(phy_tx_done),
        .phy_rx_done(phy_rx_done),

        // Status
        .crc_status(stack_l12_crc_status),
        .ecc_status(stack_l12_ecc_status),
        .l12_err(),
        .l12_dbg()
    );

    // ═══════════════════════════════════════════
    // NoC Interface: Convert between 128-bit packets and 16-bit flits
    // ═══════════════════════════════════════════
    // Packet → Flit (TX): split 128-bit into 8 × 16-bit flits
    // Flit → Packet (RX): reassemble 8 × 16-bit into 128-bit packet

    reg [3:0]   noc_tx_cnt;      // flit send counter
    reg [3:0]   noc_rx_cnt;      // flit receive counter
    reg [127:0] noc_rx_acc;      // accumulated receive data
    reg         noc_tx_active;   // currently sending flits
    reg         noc_rx_active;   // currently receiving flits

    assign noc_flit_ready = !noc_rx_active;

    // TX: packet to flits
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            noc_tx_cnt    <= 4'd0;
            noc_tx_active <= 1'b0;
            noc_flit_out  <= 16'd0;
            noc_flit_out_valid <= 1'b0;
        end else begin
            noc_flit_out_valid <= 1'b0;

            if (l3_to_l12_valid && !noc_tx_active) begin
                // Start sending flits
                noc_tx_active <= 1'b1;
                noc_tx_cnt    <= 4'd0;
            end

            if (noc_tx_active) begin
                noc_flit_out <= l4_to_l3_packet[noc_tx_cnt*16 +: 16];
                noc_flit_out_valid <= 1'b1;
                if (noc_flit_out_ready) begin
                    if (noc_tx_cnt == 4'd7) begin
                        noc_tx_active <= 1'b0;
                        noc_tx_cnt    <= 4'd0;
                    end else begin
                        noc_tx_cnt <= noc_tx_cnt + 4'd1;
                    end
                end
            end
        end
    end

    // RX: flits to packet
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            noc_rx_cnt    <= 4'd0;
            noc_rx_active <= 1'b0;
            noc_rx_acc    <= 128'd0;
        end else begin
            if (noc_flit_valid && noc_rx_active) begin
                noc_rx_acc[noc_rx_cnt*16 +: 16] <= noc_flit_in;
                if (noc_rx_cnt == 4'd7) begin
                    // Packet complete, trigger L12 receive
                    noc_rx_active <= 1'b0;
                    noc_rx_cnt    <= 4'd0;
                end else begin
                    noc_rx_cnt <= noc_rx_cnt + 4'd1;
                end
            end

            if (noc_flit_valid && !noc_rx_active) begin
                // Start of new packet reception
                noc_rx_active <= 1'b1;
                noc_rx_cnt    <= 4'd0;
                noc_rx_acc    <= 128'd0;
                noc_rx_acc[15:0] <= noc_flit_in;
            end
        end
    end

    // ═══════════════════════════════════════════
    // Physical layer notification to L12
    // ═══════════════════════════════════════════
    // phy_rx_done triggers L12 to capture quantum state
    // phy_tx_done signals L12 that transmission is complete

    // ═══════════════════════════════════════════
    // Overall stack status
    // ═══════════════════════════════════════════
    always @(*) begin
        stack_status = STK_OK;
        if (stack_l12_crc_status == 8'd1)  // CRC error
            stack_status = STK_L12_ERR;
        else if (stack_l4_state[7:4] == 4'd4)  // L4 timeout
            stack_status = STK_L4_ERR;
        else if (stack_l5_session_state == SESS_TIMEOUT)
            stack_status = STK_L5_ERR;
        else if (current_ttl == 8'd0)
            stack_status = STK_L3_ERR;
    end

    // ═══════════════════════════════════════════
    // Debug bus (multiplexed)
    // ═══════════════════════════════════════════
    assign stack_dbg = {stack_status[7:4], route_port, stack_l12_crc_status[1:0],
                        noc_tx_active, noc_rx_active};

endmodule
