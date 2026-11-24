// ============================================================================
// testbench_qproto_l12_handler.v
// Smoke test for the L1 Physical + L2 Datalink handler.
// Verifies:
//   1. TX path: a packet sent in is mapped to the 8x16-bit quantum-state regs.
//   2. RX path: a CRC-valid packet coming in via phy_rx_done is verified and
//      a packet pops out on rx_valid (with l12_err=0 and crc_status=OK).
//   3. CRC mismatch path: a corrupted packet asserts l12_err and crc_status=BAD.
// ============================================================================

`timescale 1ns/1ps

module testbench_qproto_l12_handler;

    reg         clk;
    reg         rst_n;

    // L3/L4 interface
    reg         tx_valid;
    reg  [127:0] tx_packet;
    wire        tx_ready;

    wire        rx_valid;
    wire [127:0] rx_packet;
    reg         rx_ready;

    // Physical layer
    wire [15:0] qstate_re [0:7];
    wire [15:0] qstate_im [0:7];

    reg  [15:0] rx_qstate_re [0:7];
    reg  [15:0] rx_qstate_im [0:7];

    wire phy_tx_en;
    wire phy_rx_en;
    reg  phy_tx_done;
    reg  phy_rx_done;

    wire [7:0] crc_status;
    wire [7:0] ecc_status;
    wire       l12_err;
    wire [7:0] l12_dbg;

    // ── DUT ──
    qproto_l12_handler dut (
        .clk(clk), .rst_n(rst_n),
        .tx_valid(tx_valid), .tx_packet(tx_packet), .tx_ready(tx_ready),
        .rx_valid(rx_valid), .rx_packet(rx_packet), .rx_ready(rx_ready),
        .qstate_re(qstate_re), .qstate_im(qstate_im),
        .rx_qstate_re(rx_qstate_re), .rx_qstate_im(rx_qstate_im),
        .phy_tx_en(phy_tx_en), .phy_rx_en(phy_rx_en),
        .phy_tx_done(phy_tx_done), .phy_rx_done(phy_rx_done),
        .crc_status(crc_status), .ecc_status(ecc_status),
        .l12_err(l12_err), .l12_dbg(l12_dbg)
    );

    // ── Clock: 10ns period (5ns half) ──
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // ── Test result accounting ──
    integer pass_count = 0;
    integer fail_count = 0;

    // Replicate the L2 CRC-16 function so the testbench can build a
    // well-formed frame.
    function [15:0] tb_crc16;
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
            tb_crc16 = crc ^ 16'hFFFF;
        end
    endfunction

    // ── Reset sequence ──
    integer i;
    initial begin
        rst_n         = 1'b0;
        tx_valid      = 1'b0;
        tx_packet     = 128'd0;
        rx_ready      = 1'b0;
        phy_tx_done   = 1'b0;
        phy_rx_done   = 1'b0;
        for (i = 0; i < 8; i = i + 1) begin
            rx_qstate_re[i] = 16'd0;
            rx_qstate_im[i] = 16'd0;
        end
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
    end

    // ── Test 1: TX path maps a packet to qstate_re[0:7] ──
    reg [127:0] tx_test_pkt;
    reg [15:0]  tx_expected_crc;
    reg         tx_test_observed;
    reg [7:0]   tx_cycles;

    initial begin
        // Wait for reset to deassert
        wait (rst_n === 1'b1);
        @(posedge clk);

        // Build a known packet: payload | session_id | flags
        // Note: the low 16 bits get OVERWRITTEN by L2 with the computed CRC.
        // The L2 module computes CRC of {pkt[127:16], 16'd0} (data portion
        // with CRC field = 0) and stores it in the low 16 bits. The RX
        // path does the same and compares — so a self-consistent frame
        // just needs tx_test_pkt[15:0] = 0 (it'll be replaced anyway).
        tx_test_pkt     = {64'hDEAD_BEEF_CAFE_BABE,   // payload
                           32'h1234_5678,             // session_id
                           16'h0000};                 // placeholder for CRC
        tx_expected_crc = tb_crc16({tx_test_pkt[127:16], 16'd0});

        // Wait for tx_ready to assert (L1+L2 in IDLE)
        wait (tx_ready === 1'b1);
        $display("[%0t] TB: tx_ready=1, driving TX packet (expected CRC=%h)",
                 $time, tx_expected_crc);

        tx_test_observed = 1'b0;
        tx_cycles        = 8'd0;
        tx_valid         = 1'b0;
        tx_packet        = 128'd0;

        // Drive TX valid for one full posedge; keep until FSM latches.
        @(negedge clk);
        tx_valid  = 1'b1;
        tx_packet = tx_test_pkt;
        @(posedge clk);
        @(negedge clk);
        tx_valid  = 1'b0;
        tx_packet = 128'd0;

        // Watch qstate_re[0..7] for the assembled frame. The L2_TX path
        // does: tx_frame = {pkt[127:16], crc16(pkt)}, and L1_PREPARE
        // maps frame bits into qstate_re[0..7] as:
        //   qstate_re[0] = frame[15:0]  = CRC
        //   qstate_re[1] = frame[31:16] = pkt[31:16]   (lower flags)
        //   qstate_re[2] = frame[47:32] = pkt[47:32]
        //   ...
        //   qstate_re[7] = frame[127:112] = pkt[127:112]
        while (!tx_test_observed && tx_cycles < 8'd50) begin
            @(posedge clk);
            tx_cycles = tx_cycles + 8'd1;
            if (qstate_re[0] == tx_expected_crc
             && qstate_re[1] == tx_test_pkt[31:16]
             && qstate_re[7] == tx_test_pkt[127:112]) begin
                tx_test_observed = 1'b1;
            end
        end

        if (tx_test_observed
            && qstate_re[0] == tx_expected_crc
            && qstate_re[1] == tx_test_pkt[31:16]
            && qstate_re[2] == tx_test_pkt[47:32]
            && qstate_re[3] == tx_test_pkt[63:48]
            && qstate_re[4] == tx_test_pkt[79:64]
            && qstate_re[5] == tx_test_pkt[95:80]
            && qstate_re[6] == tx_test_pkt[111:96]
            && qstate_re[7] == tx_test_pkt[127:112]
            && qstate_im[0] == 16'd0
            && qstate_im[7] == 16'd0) begin
            $display("[%0t] TB: TX path PASS (qstate mapped, t=%0d cycles)",
                     $time, tx_cycles);
            pass_count = pass_count + 1;
        end else begin
            $display("[%0t] TB: TX path FAIL (observed=%0b cycles=%0d qstate[0]=%h qstate[7]=%h exp[0]=%h exp[7]=%h)",
                     $time, tx_test_observed, tx_cycles,
                     qstate_re[0], qstate_re[7],
                     tx_expected_crc, tx_test_pkt[127:112]);
            fail_count = fail_count + 1;
        end
    end

    // ── Test 2: RX path with a CRC-valid packet asserts rx_valid ──
    reg         rx_test_observed;
    reg [7:0]   rx_cycles;

    initial begin
        // Wait for test 1 to finish
        wait (pass_count + fail_count >= 1);
        @(posedge clk);
        // Give the FSM time to return to L2_IDLE+L1_IDLE.
        // TX FSM is: IDLE->ENCODE->PREPARE->TX_START(tx_timer=10)->IDLE
        // The TX_START timer is 10 cycles, so we wait 20 to be safe.
        repeat (20) @(posedge clk);
        // Confirm we're really in IDLE before driving RX.
        wait (tx_ready === 1'b1);
        $display("[%0t] TB: tx_ready back to 1, driving RX frame", $time);

        // Build a CRC-valid 128-bit frame for loopback. The L2 module's
        // RX path computes CRC of {frame[127:16], 16'd0} and compares to
        // frame[15:0]. The TX path assembled the frame as
        //   tx_frame = {pkt[127:16], crc16({pkt[127:16], 16'd0})}
        // and qstate_re[] holds tx_frame chunk-by-chunk. So if we just
        // loop back qstate_re[] verbatim, the RX will compute the SAME
        // CRC and the check will pass. No fixed-point gymnastics needed.
        rx_qstate_re[0] = qstate_re[0];
        rx_qstate_re[1] = qstate_re[1];
        rx_qstate_re[2] = qstate_re[2];
        rx_qstate_re[3] = qstate_re[3];
        rx_qstate_re[4] = qstate_re[4];
        rx_qstate_re[5] = qstate_re[5];
        rx_qstate_re[6] = qstate_re[6];
        rx_qstate_re[7] = qstate_re[7];
        for (i = 0; i < 8; i = i + 1) rx_qstate_im[i] = 16'd0;
        rx_ready        = 1'b1;
        phy_rx_done     = 1'b0;

        // Drive phy_rx_done for 2 posedges. The DUT has TWO things that
        // need phy_rx_done=1:
        //   (a) the second always block fires `l2_fsm: IDLE -> RECV`
        //   (b) the L2_RECV state captures and transitions to L2_VERIFY
        // After that, phy_rx_done must go LOW — otherwise the FSM will
        // re-trigger IDLE->RECV at the end of L2_DONE and then get stuck
        // in L2_RECV (which has no escape without phy_rx_done).
        @(negedge clk);
        phy_rx_done = 1'b1;
        repeat (2) @(posedge clk);
        @(negedge clk);
        phy_rx_done = 1'b0;

        rx_test_observed = 1'b0;
        rx_cycles        = 8'd0;
        // Wait for rx_valid pulse.
        while (!rx_test_observed && rx_cycles < 8'd50) begin
            @(posedge clk);
            rx_cycles = rx_cycles + 8'd1;
            if (rx_valid === 1'b1) rx_test_observed = 1'b1;
        end

        if (rx_test_observed && crc_status == 8'd0 && !l12_err) begin
            $display("[%0t] TB: RX path PASS (rx_valid=1, crc_status=OK, t=%0d cycles)",
                     $time, rx_cycles);
            pass_count = pass_count + 1;
        end else begin
            $display("[%0t] TB: RX path FAIL (rx_valid=%0b crc_status=%0d l12_err=%0b t=%0d)",
                     $time, rx_valid, crc_status, l12_err, rx_cycles);
            fail_count = fail_count + 1;
        end
    end

    // ── Test 3: Corrupted RX packet asserts l12_err + crc_status=BAD ──
    reg         bad_test_observed;
    reg [7:0]   bad_cycles;

    initial begin
        // Wait for test 2 to finish
        wait (pass_count + fail_count >= 2);
        @(posedge clk);
        // Let the FSM return to IDLE
        repeat (10) @(posedge clk);

        // Build a packet with intentionally bad CRC.
        rx_qstate_re[0] = 16'hDEAD;     // wrong CRC
        rx_qstate_re[1] = 16'h1234;
        rx_qstate_re[2] = 16'h5678;
        rx_qstate_re[3] = 16'h9ABC;
        rx_qstate_re[4] = 16'hDEF0;
        rx_qstate_re[5] = 16'h1111;
        rx_qstate_re[6] = 16'h2222;
        rx_qstate_re[7] = 16'h3333;
        phy_rx_done     = 1'b0;

        @(negedge clk);
        phy_rx_done = 1'b1;
        repeat (2) @(posedge clk);
        @(negedge clk);
        phy_rx_done = 1'b0;

        bad_test_observed = 1'b0;
        bad_cycles        = 8'd0;
        while (!bad_test_observed && bad_cycles < 8'd50) begin
            @(posedge clk);
            bad_cycles = bad_cycles + 8'd1;
            if (l12_err === 1'b1 && crc_status == 8'd1) begin
                bad_test_observed = 1'b1;
            end
        end

        if (bad_test_observed) begin
            $display("[%0t] TB: BAD-CRC path PASS (l12_err=1, crc_status=BAD, t=%0d cycles)",
                     $time, bad_cycles);
            pass_count = pass_count + 1;
        end else begin
            $display("[%0t] TB: BAD-CRC path FAIL (l12_err=%0b crc_status=%0d t=%0d)",
                     $time, l12_err, crc_status, bad_cycles);
            fail_count = fail_count + 1;
        end
    end

    // ── Watchdog ──
    initial begin
        #500_000;
        $display("WATCHDOG TIMEOUT — aborting l12 testbench");
        $fatal;
    end

    // ── Result summary ──
    initial begin
        // Wait for all three tests to finish
        repeat (500) @(posedge clk);
        $display("=========================================================");
        $display("L1+L2 testbench: %0d passed, %0d failed", pass_count, fail_count);
        $display("=========================================================");
        if (fail_count != 0) $fatal;
        $finish;
    end

endmodule
