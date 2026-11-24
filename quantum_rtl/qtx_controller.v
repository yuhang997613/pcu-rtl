/*
 * qtx_controller.v - Top-level Adaptive Concurrent TX Controller
 *
 * WeaveSummer Quantum Communication TX Controller
 * Integrates 8 parallel quantum channels with adaptive protocol selection,
 * dynamic load balancing, priority arbitration, and ECC encoding.
 *
 * Architecture:
 *   ┌──────────────────────────────────────────────────────────┐
 *   │                    qtx_controller                        │
 *   │  ┌──────────┐  ┌──────────┐  ┌──────────────────────┐   │
 *   │  │ Arbiter  │→ │ Protocol │→ │     ECC Encoder      │   │
 *   │  │(10-level)│  │ Selector │  │ (3Q/Shor/Surface)    │   │
 *   │  └──────────┘  └──────────┘  └──────────────────────┘   │
 *   │       ↑              ↑                  │                │
 *   │  ┌──────────┐  ┌──────────┐            │                │
 *   │  │ LoadBal  │← │ Channels │←───────────┘                │
 *   │  │(score)   │  │  (x8)   │                               │
 *   │  └──────────┘  └──────────┘                               │
 *   └──────────────────────────────────────────────────────────┘
 *
 * Pipeline stages:
 *   ST0: IDLE       - Wait for TX request
 *   ST1: ARBITRATE  - Priority-based channel selection
 *   ST2: LOADBAL    - Load balancer selects optimal channels
 *   ST3: PROTOCOL   - Adaptive protocol selection
 *   ST4: ECC        - Error correction encoding
 *   ST5: DISPATCH   - Dispatch to selected channels
 *   ST6: MONITOR    - Monitor channel progress
 *   ST7: STATS      - Update transmission statistics
 *
 * Config modes:
 *   0 = adaptive        - Auto-optimize all parameters
 *   1 = low_latency     - Minimize latency
 *   2 = high_throughput - Maximize throughput
 *   3 = quantum_safe    - Maximum security
 *
 * Protocol encoding:
 *   0 = QED_DIRECT  - Direct entanglement distribution
 *   1 = QED         - Standard entanglement distribution
 *   2 = QED_BATCH   - Batched distribution
 *   3 = QKD_BB84    - BB84 quantum key distribution
 *
 * ECC types:
 *   0 = 3QUBIT  - 3-qubit bit-flip code (1→3)
 *   1 = SHOR    - Shor 9-qubit code (1→9)
 *   2 = SURFACE - Simplified surface code (1→9)
 */

module qtx_controller (
    input         clk,
    input         rst_n,

    // ── Global config ──
    input  [1:0]  cfg_mode,           // Global config mode
    input  [1:0]  cfg_ecc_type,       // Default ECC type

    // ── TX request interface ──
    input         tx_req_valid,       // TX request valid
    input  [31:0] tx_req_data,        // TX payload data
    input  [15:0] tx_req_size,        // Data size in bytes
    input  [3:0]  tx_req_priority,    // Priority level (0-9)
    input         tx_req_security,    // Security-sensitive flag
    output reg    tx_req_ready,       // Ready to accept request

    // ── Channel measurement inputs ──
    input         meas_update_valid,  // Measurement update valid
    input  [2:0]  meas_ch_id,         // Channel ID for measurement
    input  [7:0]  meas_latency,       // Measured latency
    input  [7:0]  meas_error_rate,    // Measured error rate (Q8)
    input  [7:0]  meas_bandwidth,     // Measured bandwidth

    // ── TX completion interface ──
    output reg    tx_done,            // Transmission complete
    output reg [31:0] tx_result_data, // Result data
    output reg [7:0]  tx_status,      // TX status code

    // ── Statistics outputs ──
    output reg [15:0] stat_total_tx,      // Total transmissions
    output reg [15:0] stat_success_tx,    // Successful transmissions
    output reg [15:0] stat_error_tx,      // Error transmissions
    output reg [15:0] stat_active_ch,     // Currently active channels
    output reg [7:0]  stat_avg_latency,   // Average latency
    output reg [7:0]  stat_avg_err_rate,  // Average error rate
    output reg [7:0]  stat_throughput,    // Current throughput

    // ── Channel status outputs (for external monitoring) ──
    output reg [7:0]  ch_state_vec,       // Channel states (2 bits per channel → 16 bits, packed to 8 for compatibility)
    output reg [7:0]  ch_available_vec,   // Channel availability bitmask
    output reg [15:0] ch_score_out  [0:7],// Channel scores

    // ── Debug ──
    output reg [7:0]  ctrl_debug
);

    // ═══════════════════════════════════════════════════════
    // Local parameters
    // ═══════════════════════════════════════════════════════
    localparam ST_IDLE      = 4'd0;
    localparam ST_ARBITRATE = 4'd1;
    localparam ST_LOADBAL   = 4'd2;
    localparam ST_PROTOCOL  = 4'd3;
    localparam ST_ECC       = 4'd4;
    localparam ST_DISPATCH  = 4'd5;
    localparam ST_MONITOR   = 4'd6;
    localparam ST_STATS     = 4'd7;

    localparam NUM_CHANNELS = 4'd8;

    // ═══════════════════════════════════════════════════════
    // Internal signals
    // ═══════════════════════════════════════════════════════
    reg [3:0] pipeline_st;

    // ── Arbiter signals ──
    wire [7:0]  arb_req_valid;
    reg  [3:0]  arb_req_priority [0:7];   // reg: driven by the priority fan-out always @*
    reg  [2:0]  arb_req_ch_id [0:7];
    wire [7:0]  arb_ch_available_mask;
    wire [7:0]  arb_grant_mask;
    wire [2:0]  arb_grant_ch;
    wire [3:0]  arb_grant_priority;
    wire        arb_done;
    wire [7:0]  arb_debug;
    reg         arb_valid;

    // ── Load balancer signals ──
    wire [15:0] lb_ch_score    [0:7];
    wire [7:0]  lb_ch_latency  [0:7];
    wire [7:0]  lb_ch_bw       [0:7];
    wire [7:0]  lb_ch_err_rate [0:7];
    wire        lb_ch_available[0:7];
    wire [7:0]  lb_ch_mask;
    wire [2:0]  lb_ranked_ch   [0:7];
    wire        lb_done;
    wire [7:0]  lb_debug;
    reg         lb_valid;
    reg [2:0]   lb_ch_count;

    // ── Protocol selector signals ──
    wire [1:0]  sel_proto;
    wire        sel_proto_valid;
    wire [7:0]  sel_batch_size;
    wire [3:0]  sel_redundancy;
    wire [7:0]  sel_debug;
    reg         sel_valid;
    reg [15:0]  sel_data_size;
    reg [7:0]   sel_avg_err;
    reg [7:0]   sel_avg_lat;
    reg         sel_security;

    // ── ECC encoder signals ──
    wire [35:0] ecc_data_out;
    wire        ecc_done;
    wire [3:0]  ecc_encoded_count;
    wire [7:0]  ecc_parity_bits;
    wire [7:0]  ecc_debug;
    reg         ecc_valid;
    reg [3:0]   ecc_data_in;
    reg [1:0]   ecc_type;

    // ── Channel signals ──
    wire [1:0]  ch_state     [0:7];
    wire [7:0]  ch_latency   [0:7];
    wire [7:0]  ch_error_rate[0:7];
    wire [7:0]  ch_bandwidth [0:7];
    wire [15:0] ch_score     [0:7];
    wire        ch_available [0:7];
    wire [3:0]  ch_tx_count  [0:7];
    wire [3:0]  ch_err_count [0:7];
    wire [7:0]  ch_debug     [0:7];

    wire [31:0] ch_tx_data_out [0:7];
    wire        ch_tx_done     [0:7];
    wire        ch_tx_ready    [0:7];
    reg  [31:0] ch_tx_data_in  [0:7];
    reg         ch_tx_valid    [0:7];
    reg  [1:0]  ch_assigned_proto [0:7];

    reg         ch_start       [0:7];
    wire        ch_done_ext    [0:7];
    wire        ch_error       [0:7];
    reg         ch_maint_req   [0:7];
    wire        ch_maint_done  [0:7];

    // ── Measurement routing ──
    reg         meas_routed_valid;
    reg  [7:0]  meas_routed_latency;
    reg  [7:0]  meas_routed_err;
    reg  [7:0]  meas_routed_bw;

    // ═══════════════════════════════════════════════════════
    // Channel instantiation (generate block)
    // ═══════════════════════════════════════════════════════
    genvar gi;
    generate
        for (gi = 0; gi < 8; gi = gi + 1) begin : gen_channels
            qtx_channel u_channel (
                .clk(clk),
                .rst_n(rst_n),
                .ch_id(gi[2:0]),
                .ch_start(ch_start[gi]),
                .ch_done_ext(ch_done_ext[gi]),
                .ch_error(ch_error[gi]),
                .ch_maint_req(ch_maint_req[gi]),
                .ch_maint_done(ch_maint_done[gi]),
                .meas_valid(meas_routed_valid && (meas_ch_id == gi[2:0])),
                .meas_latency(meas_routed_latency),
                .meas_error_rate(meas_routed_err),
                .meas_bandwidth(meas_routed_bw),
                .assigned_proto(ch_assigned_proto[gi]),
                .tx_data_in(ch_tx_data_in[gi]),
                .tx_valid(ch_tx_valid[gi]),
                .tx_ready(ch_tx_ready[gi]),
                .tx_data_out(ch_tx_data_out[gi]),
                .tx_done(ch_tx_done[gi]),
                .ch_state(ch_state[gi]),
                .ch_latency(ch_latency[gi]),
                .ch_error_rate(ch_error_rate[gi]),
                .ch_bandwidth(ch_bandwidth[gi]),
                .ch_score(ch_score[gi]),
                .ch_available(ch_available[gi]),
                .ch_tx_count(ch_tx_count[gi]),
                .ch_err_count(ch_err_count[gi]),
                .ch_debug(ch_debug[gi])
            );
        end
    endgenerate

    // ═══════════════════════════════════════════════════════
    // Arbiter instantiation
    // ═══════════════════════════════════════════════════════
    assign arb_req_valid       = {8{tx_req_valid}} & 8'hFF;  // All channels request when TX valid
    assign arb_ch_available_mask = ch_available_vec;

    // Assign priority to all channels (same priority for broadcast)
    integer arb_i;
    always @(*) begin
        for (arb_i = 0; arb_i < 8; arb_i = arb_i + 1) begin
            arb_req_priority[arb_i] = tx_req_priority;
            arb_req_ch_id[arb_i]    = arb_i[2:0];
        end
    end

    qtx_arbiter u_arbiter (
        .clk(clk),
        .rst_n(rst_n),
        .arb_valid(arb_valid),
        .req_valid(arb_req_valid),
        .req_priority(arb_req_priority),
        .req_ch_id(arb_req_ch_id),
        .ch_available_mask(arb_ch_available_mask),
        .grant_mask(arb_grant_mask),
        .grant_ch(arb_grant_ch),
        .grant_priority(arb_grant_priority),
        .arb_done(arb_done),
        .arb_debug(arb_debug)
    );

    // ═══════════════════════════════════════════════════════
    // Load balancer instantiation
    // ═══════════════════════════════════════════════════════
    assign lb_ch_score     = ch_score;
    assign lb_ch_latency   = ch_latency;
    assign lb_ch_bw        = ch_bandwidth;
    assign lb_ch_err_rate  = ch_error_rate;
    assign lb_ch_available = ch_available;

    qtx_loadbal u_loadbal (
        .clk(clk),
        .rst_n(rst_n),
        .lb_valid(lb_valid),
        .lb_ch_count(lb_ch_count),
        .lb_config_mode(cfg_mode),
        .ch_score(lb_ch_score),
        .ch_latency(lb_ch_latency),
        .ch_bw(lb_ch_bw),
        .ch_err_rate(lb_ch_err_rate),
        .ch_available(lb_ch_available),
        .lb_ch_mask(lb_ch_mask),
        .lb_ranked_ch(lb_ranked_ch),
        .lb_done(lb_done),
        .lb_debug(lb_debug)
    );

    // ═══════════════════════════════════════════════════════
    // Protocol selector instantiation
    // ═══════════════════════════════════════════════════════
    qtx_protocol_selector u_protocol_sel (
        .clk(clk),
        .rst_n(rst_n),
        .sel_valid(sel_valid),
        .data_size(sel_data_size),
        .avg_error_rate(sel_avg_err),
        .avg_latency(sel_avg_lat),
        .config_mode(cfg_mode),
        .security_flag(sel_security),
        .selected_proto(sel_proto),
        .proto_valid(sel_proto_valid),
        .batch_size(sel_batch_size),
        .redundancy(sel_redundancy),
        .sel_debug(sel_debug)
    );

    // ═══════════════════════════════════════════════════════
    // ECC encoder instantiation
    // ═══════════════════════════════════════════════════════
    qtx_ecc_encoder u_ecc (
        .clk(clk),
        .rst_n(rst_n),
        .enc_valid(ecc_valid),
        .ecc_type(ecc_type),
        .data_in(ecc_data_in),
        .data_phase(2'd0),
        .dec_mode(1'b0),
        .syndrome_in(8'd0),
        .data_out(ecc_data_out),
        .enc_done(ecc_done),
        .encoded_count(ecc_encoded_count),
        .parity_bits(ecc_parity_bits),
        .enc_debug(ecc_debug)
    );

    // ═══════════════════════════════════════════════════════
    // Channel availability vector
    // ═══════════════════════════════════════════════════════
    integer avail_i;
    always @(*) begin
        ch_available_vec = 8'd0;
        for (avail_i = 0; avail_i < 8; avail_i = avail_i + 1) begin
            if (ch_available[avail_i])
                ch_available_vec = ch_available_vec | (8'b1 << avail_i);
        end
    end

    // ═══════════════════════════════════════════════════════
    // Channel state vector (pack 2-bit states into 8-bit)
    // ═══════════════════════════════════════════════════════
    always @(*) begin
        ch_state_vec = {
            ch_state[7], ch_state[6], ch_state[5], ch_state[4],
            ch_state[3], ch_state[2], ch_state[1], ch_state[0]
        };
    end

    // ═══════════════════════════════════════════════════════
    // Measurement routing
    // ═══════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            meas_routed_valid <= 1'b0;
            meas_routed_latency <= 8'd0;
            meas_routed_err <= 8'd0;
            meas_routed_bw <= 8'd0;
        end else begin
            meas_routed_valid <= meas_update_valid;
            meas_routed_latency <= meas_latency;
            meas_routed_err <= meas_error_rate;
            meas_routed_bw <= meas_bandwidth;
        end
    end

    // ═══════════════════════════════════════════════════════
    // Main pipeline FSM
    // ═══════════════════════════════════════════════════════
    reg [15:0] tx_total;
    reg [15:0] tx_success;
    reg [15:0] tx_errors;
    reg [7:0]  monitor_cycles;
    reg [7:0]  dispatched_mask;
    reg [31:0] ecc_result_data;
    reg        any_pending;
    reg        has_error;
    integer    disp_i;
    integer    mon_i;
    integer    stat_i;
    integer    qtx_rst_i;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pipeline_st     <= ST_IDLE;
            tx_req_ready    <= 1'b0;
            tx_done         <= 1'b0;
            tx_result_data  <= 32'd0;
            tx_status       <= 8'd0;

            arb_valid       <= 1'b0;
            lb_valid        <= 1'b0;
            lb_ch_count     <= 3'd1;
            sel_valid       <= 1'b0;
            sel_data_size   <= 16'd0;
            sel_avg_err     <= 8'd0;
            sel_avg_lat     <= 8'd0;
            sel_security    <= 1'b0;
            ecc_valid       <= 1'b0;
            ecc_data_in     <= 4'd0;
            ecc_type        <= 2'd0;

            monitor_cycles  <= 8'd0;
            dispatched_mask <= 8'd0;
            ecc_result_data <= 32'd0;

            tx_total        <= 16'd0;
            tx_success      <= 16'd0;
            tx_errors       <= 16'd0;
            stat_avg_latency<= 8'd0;
            stat_avg_err_rate<=8'd0;
            stat_throughput <= 8'd0;

            ctrl_debug      <= 8'd0;

            for (qtx_rst_i = 0; qtx_rst_i < 8; qtx_rst_i = qtx_rst_i + 1) begin
                ch_maint_req[qtx_rst_i] <= 1'b0;
                ch_tx_valid[qtx_rst_i]  <= 1'b0;
                ch_start[qtx_rst_i]     <= 1'b0;
            end
        end else begin
            tx_done      <= 1'b0;
            arb_valid    <= 1'b0;
            lb_valid     <= 1'b0;
            sel_valid    <= 1'b0;
            ecc_valid    <= 1'b0;
            tx_req_ready <= 1'b0;
            ctrl_debug   <= 8'd0;

            case (pipeline_st)
                // ── ST_IDLE: wait for TX request ──
                ST_IDLE: begin
                    tx_req_ready <= 1'b1;
                    dispatched_mask <= 8'd0;
                    monitor_cycles <= 8'd0;

                    if (tx_req_valid) begin
                        // Start arbitration
                        arb_valid   <= 1'b1;
                        pipeline_st <= ST_ARBITRATE;
                        tx_status   <= 8'h01;
                        ctrl_debug  <= 8'h10;
                    end
                end

                // ── ST_ARBITRATE: priority-based selection ──
                ST_ARBITRATE: begin
                    arb_valid <= 1'b1;
                    if (arb_done) begin
                        // Move to load balancing with selected channels
                        lb_valid    <= 1'b1;
                        lb_ch_count <= 3'd4;  // Default: select up to 4 channels
                        pipeline_st <= ST_LOADBAL;
                        tx_status   <= 8'h02;
                        ctrl_debug  <= {arb_grant_priority, 4'd0};
                    end
                end

                // ── ST_LOADBAL: optimal channel selection ──
                ST_LOADBAL: begin
                    lb_valid <= 1'b1;
                    if (lb_done) begin
                        // Compute average metrics for protocol selection
                        sel_data_size <= tx_req_size;
                        sel_avg_err   <= 8'd0;
                        sel_avg_lat   <= 8'd0;
                        // Simple average from ranked channels (top 4)
                        sel_avg_err   <= (ch_error_rate[lb_ranked_ch[0]] +
                                         ch_error_rate[lb_ranked_ch[1]] +
                                         ch_error_rate[lb_ranked_ch[2]] +
                                         ch_error_rate[lb_ranked_ch[3]]) >> 2;
                        sel_avg_lat   <= (ch_latency[lb_ranked_ch[0]] +
                                         ch_latency[lb_ranked_ch[1]] +
                                         ch_latency[lb_ranked_ch[2]] +
                                         ch_latency[lb_ranked_ch[3]]) >> 2;
                        sel_security  <= tx_req_security;
                        sel_valid     <= 1'b1;
                        pipeline_st   <= ST_PROTOCOL;
                        tx_status     <= 8'h03;
                        ctrl_debug    <= 8'h13;
                    end
                end

                // ── ST_PROTOCOL: adaptive protocol selection ──
                ST_PROTOCOL: begin
                    sel_valid <= 1'b1;
                    if (sel_proto_valid) begin
                        // Set ECC type based on config and protocol
                        case (cfg_mode)
                            2'd3: ecc_type <= 2'd2;  // quantum_safe → surface
                            2'd2: ecc_type <= 2'd1;  // high_throughput → shor
                            2'd1: ecc_type <= 2'd0;  // low_latency → 3-qubit
                            default: ecc_type <= cfg_ecc_type;
                        endcase

                        // ECC encode the data (use upper 4 bits of data)
                        ecc_data_in <= tx_req_data[3:0];
                        ecc_valid   <= 1'b1;
                        pipeline_st <= ST_ECC;
                        tx_status   <= {sel_proto, 4'd0};
                        ctrl_debug  <= sel_debug;
                    end
                end

                // ── ST_ECC: error correction encoding ──
                ST_ECC: begin
                    ecc_valid <= 1'b1;
                    if (ecc_done) begin
                        ecc_result_data <= ecc_data_out[31:0];
                        pipeline_st     <= ST_DISPATCH;
                        tx_status       <= 8'h05;
                        ctrl_debug      <= 8'h15;
                    end
                end

                // ── ST_DISPATCH: dispatch to selected channels ──
                ST_DISPATCH: begin
                    // Assign protocol to selected channels and start TX
                    integer disp_i;
                    for (disp_i = 0; disp_i < 8; disp_i = disp_i + 1) begin
                        if (lb_ch_mask[disp_i]) begin
                            ch_assigned_proto[disp_i] <= sel_proto;
                            ch_tx_data_in[disp_i]     <= ecc_result_data;
                            ch_tx_valid[disp_i]       <= 1'b1;
                            ch_start[disp_i]          <= 1'b1;
                            dispatched_mask           <= dispatched_mask | (8'b1 << disp_i);
                        end else begin
                            ch_start[disp_i]          <= 1'b0;
                            ch_tx_valid[disp_i]       <= 1'b0;
                        end
                    end
                    tx_total    <= tx_total + 1'b1;
                    pipeline_st <= ST_MONITOR;
                    tx_status   <= 8'h06;
                    ctrl_debug  <= {4'd0, lb_ch_mask[7:4]};
                end

                // ── ST_MONITOR: monitor channel progress ──
                ST_MONITOR: begin
                    monitor_cycles <= monitor_cycles + 1'b1;
                    for (qtx_rst_i = 0; qtx_rst_i < 8; qtx_rst_i = qtx_rst_i + 1) begin
                        ch_start[qtx_rst_i]    <= 1'b0;
                        ch_tx_valid[qtx_rst_i] <= 1'b0;
                    end

                    // Check if any dispatched channel has completed
                    any_pending = 1'b0;
                    for (mon_i = 0; mon_i < 8; mon_i = mon_i + 1) begin
                        if (dispatched_mask[mon_i]) begin
                            if (ch_tx_done[mon_i]) begin
                                // Channel completed
                            end else if (ch_err_count[mon_i] > 4'd0) begin
                                any_pending = 1'b1;
                            end else begin
                                any_pending = 1'b1;
                            end
                        end
                    end

                    // Timeout protection (255 cycles)
                    if (monitor_cycles >= 8'd250) begin
                        pipeline_st <= ST_STATS;
                        tx_status   <= 8'h07;
                        ctrl_debug  <= 8'h17;
                    end else if (!any_pending || (monitor_cycles > 8'd10 && ch_tx_done[arb_grant_ch])) begin
                        // Primary channel done or all done
                        pipeline_st <= ST_STATS;
                        tx_status   <= 8'h07;
                        ctrl_debug  <= 8'h18;
                    end
                end

                // ── ST_STATS: update statistics ──
                ST_STATS: begin
                    // Collect results from channels
                    tx_result_data <= ch_tx_data_out[arb_grant_ch];

                    // Check for errors
                    has_error = 1'b0;
                    for (stat_i = 0; stat_i < 8; stat_i = stat_i + 1) begin
                        if (dispatched_mask[stat_i] && ch_err_count[stat_i] > 4'd0)
                            has_error = 1'b1;
                    end

                    if (has_error) begin
                        tx_errors <= tx_errors + 1'b1;
                        tx_status <= 8'hE0;
                    end else begin
                        tx_success <= tx_success + 1'b1;
                        tx_status  <= 8'hF0;
                    end

                    // Update average metrics
                    stat_avg_latency  <= (ch_latency[0] + ch_latency[1] +
                                          ch_latency[2] + ch_latency[3] +
                                          ch_latency[4] + ch_latency[5] +
                                          ch_latency[6] + ch_latency[7]) >> 3;
                    stat_avg_err_rate <= (ch_error_rate[0] + ch_error_rate[1] +
                                          ch_error_rate[2] + ch_error_rate[3] +
                                          ch_error_rate[4] + ch_error_rate[5] +
                                          ch_error_rate[6] + ch_error_rate[7]) >> 3;

                    // Active channel count
                    stat_active_ch <= 8'd0;
                    for (stat_i = 0; stat_i < 8; stat_i = stat_i + 1) begin
                        if (ch_state[stat_i] == 2'b01)  // BUSY
                            stat_active_ch <= stat_active_ch + 1'b1;
                    end

                    // Throughput estimate
                    if (tx_success > 16'd0)
                        stat_throughput <= tx_success[7:0];
                    else
                        stat_throughput <= 8'd0;

                    // Update stats outputs
                    stat_total_tx   <= tx_total;
                    stat_success_tx <= tx_success;
                    stat_error_tx   <= tx_errors;

                    // Signal completion
                    tx_done       <= 1'b1;
                    pipeline_st   <= ST_IDLE;
                    dispatched_mask <= 8'd0;
                    ctrl_debug    <= 8'hFF;
                end

                default: pipeline_st <= ST_IDLE;
            endcase
        end
    end

    // ═══════════════════════════════════════════════════════
    // Channel score output
    // ═══════════════════════════════════════════════════════
    integer sco_i;
    always @(*) begin
        for (sco_i = 0; sco_i < 8; sco_i = sco_i + 1)
            ch_score_out[sco_i] = ch_score[sco_i];
    end

endmodule
