// ============================================================================
// testbench_qproto_stack.v
// End-to-end loopback test for the 7-layer qproto_stack.
//
// What it verifies:
//   1. TX path: app_tx_* → L67 → L5 → L4 → L3 → L12 → qstate_re[].
//   2. Loopback: copying qstate_re[] → rx_qstate_re[] and pulsing
//      phy_rx_done feeds the frame back into the L12 RX path.
//   3. RX path: L12 → L3 → L4 → L5 → L67 → app_rx_*. The L4 transport
//      detects that the incoming packet is the loopback of its own
//      pending packet and self-acknowledges the TX while forwarding
//      the data to L5.
//   4. Decoding: app_rx_payload[31:0] round-trips back to
//      app_tx_payload[31:0] (the L5 packet format only carries the
//      low 4 chunks of the L67's 8-chunk quantum encoding, so only
//      32 of the 64 bits of the original payload survive).
//
// Configuration:
//   * l5_heartbeat_interval = 16'hFFFF — keep the L5 from firing
//     background heartbeats during the test.
//   * l4_timeout_cycles = 200 — give the loopback time to come
//     back through the RX path before the L4 falls into a retry.
//   * The TX payload uses the low 32 bits for real data and zero
//     in the high 32 bits, since the L5 packet format only carries
//     32 bits of the original payload across the loopback.
// ============================================================================

`timescale 1ns/1ps

module testbench_qproto_stack;

    // ── Clock & reset ──
    reg         clk;
    reg         rst_n;

    // ── Application TX inputs ──
    reg         app_tx_valid;
    reg  [63:0] app_tx_payload;
    reg  [15:0] app_tx_msg_type;
    reg  [7:0]  app_tx_src_crane_id;
    reg  [7:0]  app_tx_dest_crane_id;
    wire        app_tx_ready;

    // ── Application RX outputs ──
    wire        app_rx_valid;
    wire [63:0] app_rx_payload;
    wire [15:0] app_rx_msg_type;
    wire [7:0]  app_rx_src_crane_id;
    wire [7:0]  app_rx_dest_crane_id;
    reg         app_rx_ready;

    // ── Network (NoC) — left idle for this test ──
    reg  [4:0]  node_x;
    reg  [4:0]  node_y;
    reg  [5:0]  noc_dest_x;
    reg  [5:0]  noc_dest_y;
    reg  [15:0] noc_flit_in;
    reg         noc_flit_valid;
    wire [15:0] noc_flit_out;
    wire        noc_flit_out_valid;
    reg         noc_flit_out_ready;

    // ── Physical layer ──
    wire [15:0] qstate_re [0:7];
    wire [15:0] qstate_im [0:7];
    reg  [15:0] rx_qstate_re [0:7];
    reg  [15:0] rx_qstate_im [0:7];

    reg         phy_tx_done;
    reg         phy_rx_done;

    // ── Configuration ──
    reg  [7:0]  l4_timeout_cycles;
    reg  [3:0]  l4_max_retries;
    reg  [15:0] l5_heartbeat_interval;
    reg  [7:0]  l3_ttl_default;

    // ── Status / debug outputs ──
    wire [7:0]  stack_l12_crc_status;
    wire [7:0]  stack_l12_ecc_status;
    wire [7:0]  stack_l4_state;
    wire [7:0]  stack_l4_retry_count;
    wire [7:0]  stack_l4_window_pos;
    wire [1:0]  stack_l5_session_state;
    wire [31:0] stack_l5_session_id;
    wire [7:0]  stack_l5_active_sessions;
    wire [7:0]  stack_l67_msg_type;
    wire [15:0] stack_l67_crc;
    wire [7:0]  stack_l3_ttl;
    wire [7:0]  stack_status;
    wire [7:0]  stack_dbg;

    // ── DUT ──
    qproto_stack dut (
        .clk(clk), .rst_n(rst_n),

        // Application
        .app_tx_valid(app_tx_valid),
        .app_tx_payload(app_tx_payload),
        .app_tx_msg_type(app_tx_msg_type),
        .app_tx_src_crane_id(app_tx_src_crane_id),
        .app_tx_dest_crane_id(app_tx_dest_crane_id),
        .app_tx_ready(app_tx_ready),

        .app_rx_valid(app_rx_valid),
        .app_rx_payload(app_rx_payload),
        .app_rx_msg_type(app_rx_msg_type),
        .app_rx_src_crane_id(app_rx_src_crane_id),
        .app_rx_dest_crane_id(app_rx_dest_crane_id),
        .app_rx_ready(app_rx_ready),

        // NoC
        .node_x(node_x), .node_y(node_y),
        .noc_dest_x(noc_dest_x), .noc_dest_y(noc_dest_y),
        .noc_flit_in(noc_flit_in), .noc_flit_valid(noc_flit_valid),
        .noc_flit_ready(),
        .noc_flit_out(noc_flit_out), .noc_flit_out_valid(noc_flit_out_valid),
        .noc_flit_out_ready(noc_flit_out_ready),

        // Physical
        .qstate_re(qstate_re), .qstate_im(qstate_im),
        .rx_qstate_re(rx_qstate_re), .rx_qstate_im(rx_qstate_im),
        .phy_tx_done(phy_tx_done), .phy_rx_done(phy_rx_done),

        // Configuration
        .l4_timeout_cycles(l4_timeout_cycles),
        .l4_max_retries(l4_max_retries),
        .l5_heartbeat_interval(l5_heartbeat_interval),
        .l3_ttl_default(l3_ttl_default),

        // Status / debug
        .stack_l12_crc_status(stack_l12_crc_status),
        .stack_l12_ecc_status(stack_l12_ecc_status),
        .stack_l4_state(stack_l4_state),
        .stack_l4_retry_count(stack_l4_retry_count),
        .stack_l4_window_pos(stack_l4_window_pos),
        .stack_l5_session_state(stack_l5_session_state),
        .stack_l5_session_id(stack_l5_session_id),
        .stack_l5_active_sessions(stack_l5_active_sessions),
        .stack_l67_msg_type(stack_l67_msg_type),
        .stack_l67_crc(stack_l67_crc),
        .stack_l3_ttl(stack_l3_ttl),
        .stack_status(stack_status),
        .stack_dbg(stack_dbg)
    );

    // ── 100 MHz clock ──
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // ── Test accounting ──
    integer pass_count = 0;
    integer fail_count = 0;
    integer i;

    // ─────────────────────────────────────────────────────────────────────
    // Reset & initial stimulus
    // ─────────────────────────────────────────────────────────────────────
    initial begin
        rst_n                = 1'b0;
        app_tx_valid         = 1'b0;
        app_tx_payload       = 64'd0;
        app_tx_msg_type      = 16'd0;
        app_tx_src_crane_id  = 8'd0;
        app_tx_dest_crane_id = 8'd0;
        app_rx_ready         = 1'b0;
        node_x               = 5'd0;
        node_y               = 5'd0;
        noc_dest_x           = 6'd0;
        noc_dest_y           = 6'd0;
        noc_flit_in          = 16'd0;
        noc_flit_valid       = 1'b0;
        noc_flit_out_ready   = 1'b1;
        phy_tx_done          = 1'b0;
        phy_rx_done          = 1'b0;
        l4_timeout_cycles    = 8'd200;
        l4_max_retries       = 4'd3;
        l5_heartbeat_interval= 16'hFFFF;   // disable heartbeat
        l3_ttl_default       = 8'd8;
        for (i = 0; i < 8; i = i + 1) begin
            rx_qstate_re[i] = 16'd0;
            rx_qstate_im[i] = 16'd0;
        end
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
    end

    // ─────────────────────────────────────────────────────────────────────
    // Test 1: TX path. Drive app_tx and verify qstate_re[] gets a
    // known, stable, non-zero value (the L12 CRC slot).
    //
    // The payload is chosen so the low 32 bits carry the data we
    // want to round-trip (the L5 packet format only carries 4 of
    // the 8 quantum-encoded chunks — see qproto_l67_encoder.v
    // quantum_decode comment).
    // ─────────────────────────────────────────────────────────────────────
    reg [63:0] test1_payload;
    reg [15:0] test1_msg_type;
    reg [7:0]  test1_src, test1_dest;
    reg        tx_capture_done;
    reg [15:0] captured_crc;
    reg        crc_observed;
    reg [9:0]  tx_cycles;
    reg [15:0] sampled_crc;
    reg        sampled_valid;

    initial begin
        test1_payload  = 64'h0000_0000_DEAD_BEEF; // low 32 bits = real data
        test1_msg_type = 16'h0002;                 // MSG_DATA
        test1_src      = 8'h11;
        test1_dest     = 8'h22;

        wait (rst_n === 1'b1);
        @(posedge clk);
        repeat (5) @(posedge clk);

        $display("[%0t] TB: driving app_tx (pkt=0x%h msg=0x%h src=0x%h dest=0x%h)",
                 $time, test1_payload, test1_msg_type, test1_src, test1_dest);

        // Drive TX for one full posedge.
        @(negedge clk);
        app_tx_valid        = 1'b1;
        app_tx_payload      = test1_payload;
        app_tx_msg_type     = test1_msg_type;
        app_tx_src_crane_id = test1_src;
        app_tx_dest_crane_id= test1_dest;
        @(posedge clk);
        @(negedge clk);
        app_tx_valid        = 1'b0;
        app_tx_payload      = 64'd0;
        app_tx_msg_type     = 16'd0;
        app_tx_src_crane_id = 8'd0;
        app_tx_dest_crane_id= 8'd0;

        // Watch qstate_re[0] for a stable, non-X, non-zero value
        // (the L12 CRC). The L12 cycles every ~13 cycles; we want
        // to see the same CRC twice in a row to confirm it's a
        // real, stable write from L1_PREPARE.
        tx_capture_done = 1'b0;
        tx_cycles       = 10'd0;
        sampled_crc     = 16'h0000;
        sampled_valid   = 1'b0;
        while (!tx_capture_done && tx_cycles < 10'd1000) begin
            @(posedge clk);
            tx_cycles = tx_cycles + 10'd1;
            if (!sampled_valid) begin
                if (!$isunknown(qstate_re[0]) && qstate_re[0] !== 16'd0) begin
                    sampled_crc   = qstate_re[0];
                    sampled_valid = 1'b1;
                end
            end else begin
                if (qstate_re[0] === sampled_crc) begin
                    captured_crc   = sampled_crc;
                    tx_capture_done = 1'b1;
                end else begin
                    sampled_crc   = qstate_re[0];
                    sampled_valid = 1'b0;
                end
            end
        end

        if (tx_capture_done) begin
            $display("[%0t] TB: TX path PASS (qstate_re[0]=%h, t=%0d cycles)",
                     $time, captured_crc, tx_cycles);
            pass_count = pass_count + 1;
        end else begin
            $display("[%0t] TB: TX path FAIL (qstate_re never observed non-zero)",
                     $time);
            fail_count = fail_count + 1;
        end
    end

    // ─────────────────────────────────────────────────────────────────────
    // Test 2: RX round-trip. Loop the captured qstate_re back into
    // rx_qstate_re, pulse phy_rx_done, and verify app_rx_valid
    // eventually asserts with the original payload bits.
    // ─────────────────────────────────────────────────────────────────────
    reg        rx_test_observed;
    reg [11:0] rx_cycles;
    reg [15:0] expected_loopback_crc;

    initial begin
        // Wait for Test 1 to complete.
        wait (tx_capture_done === 1'b1);
        @(posedge clk);
        // Give the L4 transport time to receive the TX packet and
        // park in WAIT_ACK waiting for an ACK. We also let the L12
        // finish its TX_START timer (~10 cycles) so the FSM is
        // back in IDLE before we start the RX.
        repeat (40) @(posedge clk);
        // The application is now ready to consume a packet.
        app_rx_ready = 1'b1;

        // Loop qstate_re back to rx_qstate_re (with imag = 0).
        for (i = 0; i < 8; i = i + 1) begin
            rx_qstate_re[i] = qstate_re[i];
            rx_qstate_im[i] = 16'd0;
        end

        // The L12 RX trigger requires phy_rx_done to be high while
        // (l2_fsm == L2_IDLE). Hold for 2 posedges so the FSM
        // transitions L2_IDLE → L2_RECV → L2_VERIFY.
        @(negedge clk);
        phy_rx_done = 1'b1;
        repeat (2) @(posedge clk);
        @(negedge clk);
        phy_rx_done = 1'b0;

        // Wait for app_rx_valid to assert. The path is:
        //   L12 RX → L3 → L4 (loopback detected) → L5 → L67 → app.
        // The L4 loopback detection adds a cycle, and the L5
        // session FSM takes 2-3 cycles to assemble the packet
        // for L67. We give a generous 2000-cycle budget.
        rx_test_observed = 1'b0;
        rx_cycles        = 12'd0;
        while (!rx_test_observed && rx_cycles < 12'd2000) begin
            @(posedge clk);
            rx_cycles = rx_cycles + 12'd1;
            if (app_rx_valid === 1'b1) rx_test_observed = 1'b1;
            // Diagnostic: print state every 50 cycles
            if ((rx_cycles % 12'd50) == 12'd0) begin
                $display("[%0t] TB: RX waiting (rx_cycles=%0d l4_fsm=%0d l5_state=%0d l12_crc=%0d l12_dbg=%0d)",
                         $time, rx_cycles, stack_l4_state[3:0],
                         stack_l5_session_state, stack_l12_crc_status,
                         stack_dbg);
            end
        end

        if (rx_test_observed
            && app_rx_payload[31:0]    === test1_payload[31:0]
            && app_rx_payload[63:32]   === 32'd0
            && app_rx_msg_type         === test1_msg_type
            && app_rx_src_crane_id     === test1_src
            && app_rx_dest_crane_id    === test1_dest
            && stack_l12_crc_status    === 8'd0) begin
            $display("[%0t] TB: RX round-trip PASS (payload=0x%h, msg=0x%h, src=0x%h, dest=0x%h, crc_status=%0d, t=%0d cycles)",
                     $time, app_rx_payload, app_rx_msg_type,
                     app_rx_src_crane_id, app_rx_dest_crane_id,
                     stack_l12_crc_status, rx_cycles);
            pass_count = pass_count + 1;
        end else begin
            $display("[%0t] TB: RX round-trip FAIL (observed=%0b valid=%0b payload=0x%h exp=0x%h msg=0x%h exp=0x%h src=0x%h exp=0x%h dest=0x%h exp=0x%h crc=%0d stack=%h t=%0d)",
                     $time, rx_test_observed, app_rx_valid,
                     app_rx_payload, test1_payload,
                     app_rx_msg_type, test1_msg_type,
                     app_rx_src_crane_id, test1_src,
                     app_rx_dest_crane_id, test1_dest,
                     stack_l12_crc_status, stack_status, rx_cycles);
            fail_count = fail_count + 1;
        end

        app_rx_ready = 1'b0;
    end

    // ── Watchdog ──
    initial begin
        #5_000_000;
        $display("WATCHDOG TIMEOUT — aborting qproto_stack testbench");
        $fatal;
    end

    // ── Result summary ──
    initial begin
        repeat (5000) @(posedge clk);
        $display("=========================================================");
        $display("qproto_stack testbench: %0d passed, %0d failed",
                 pass_count, fail_count);
        $display("=========================================================");
        if (fail_count != 0) $fatal;
        $finish;
    end

endmodule
