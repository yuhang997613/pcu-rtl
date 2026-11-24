// cru_engine_bus.v — cru_chip_v2/v3 top <-> quantum_rtl engines bus adapters
//
// Background: cru_chip_v2/v3 instantiate the qsql/qtx/qvc/qproto engines with a
// compact command bus (sql_opcode/sql_table_id/sql_where/sql_result/...), while
// the standalone quantum_rtl engines expose fine-grained datapath interfaces.
// This file provides *_bus wrappers doing the semantic translation so the
// engines (verified by their official testbenches) stay untouched.
//
// Mapping notes (approximations are documented):
//   qsql   : chip opcode 4..7 (ISA subclass 1xx) -> engine 2-bit op 0..3;
//            table_id -> row_addr; where -> threshold (SELECT), dim/gate (UPDATE);
//            UPDATE gate_sel = where[1:0], gate_angle = data[7:0]; 64b data -> 8x8B.
//   qtx    : low 32 bits of tx_data carry the payload (engine is 32-bit);
//            protocol -> cfg_mode; n_packets -> size; 128-bit stats pack.
//   qvc    : chip MERGE(010)/PUSH(011) -> engine MERGE(011)/PUSH(100)
//            (engine 010 = CHECKOUT); state_in -> external_psi[0]; out = read_psi[0].
//   qproto : every op runs a real TX -> physical loopback (qstate copy +
//            phy_rx_done pulse) -> RX, i.e. the testbench_qproto_stack method.
`timescale 1ns/1ps

// ============================================================
// 1. qsql_engine_bus
// ============================================================
module qsql_engine_bus (
    input         clk, rst_n,
    input         sql_valid,
    input  [2:0]  sql_opcode,      // 4=INSERT 5=SELECT 6=UPDATE 7=DELETE
    input  [63:0] sql_data,
    input  [3:0]  sql_table_id,
    input  [7:0]  sql_where,
    output [63:0] sql_result,
    output        sql_done,
    output [7:0]  sql_n_results,
    output [7:0]  debug
);
    wire [1:0] eng_op =
        (sql_opcode == 3'd5) ? 2'd1 :   // SELECT
        (sql_opcode == 3'd6) ? 2'd2 :   // UPDATE
        (sql_opcode == 3'd7) ? 2'd3 :   // DELETE
                               2'd0;    // INSERT (default)
    wire [7:0] eng_data [0:7];
    genvar b;
    generate
        for (b = 0; b < 8; b = b + 1) begin : gen_data
            assign eng_data[b] = sql_data[b * 8 +: 8];
        end
    endgenerate

    wire [15:0] match_mask;
    wire [63:0] eng_result;
    wire        eng_done;
    wire [7:0]  eng_status;
    wire [7:0]  eng_dbg;
    wire [15:0] d_re [0:7];
    wire [15:0] d_im [0:7];

    qsql_engine u_eng (
        .clk(clk), .rst_n(rst_n),
        .sql_opcode(eng_op),
        .sql_row_addr(sql_table_id),
        .sql_dim(sql_where[2:0]),
        .sql_data(eng_data),
        .sql_gate_sel(sql_where[1:0]),
        .sql_gate_angle(sql_data[7:0]),
        .sql_threshold(sql_where),
        .sql_valid(sql_valid),
        .sql_ready(),
        .result_re(d_re), .result_im(d_im),
        .select_match_mask(match_mask),
        .measure_basis(),
        .engine_result(eng_result),
        .engine_done(eng_done),
        .engine_status(eng_status),
        .debug_state(eng_dbg)
    );

    function automatic [7:0] pc16(input [15:0] v);
        integer k;
        begin
            pc16 = 8'd0;
            for (k = 0; k < 16; k = k + 1)
                if (v[k]) pc16 = pc16 + 8'd1;
        end
    endfunction

    assign sql_result    = eng_result;
    assign sql_done      = eng_done;
    assign sql_n_results = (sql_opcode == 3'd5) ? pc16(match_mask) : 8'd0;
    assign debug         = eng_dbg;
endmodule

// ============================================================
// 2. qtx_controller_bus
// ============================================================
module qtx_controller_bus (
    input         clk, rst_n,
    input         tx_valid,
    input  [63:0] tx_data,
    input  [1:0]  tx_opcode,       // 0=TRANSMIT 1=CONCURRENT (ISA MOP 11x)
    input  [3:0]  tx_priority,
    input  [1:0]  tx_protocol,
    input  [7:0]  tx_n_packets,
    output [63:0] tx_result,
    output        tx_done,
    output [127:0] tx_stats,
    output [7:0]  channel_status,
    output [7:0]  debug
);
    wire        eng_done;
    wire [31:0] eng_result;
    wire [7:0]  eng_status;
    wire [15:0] s_total, s_success, s_error;
    wire [15:0] s_active;
    wire [7:0]  s_lat, s_err, s_tput, ch_state, ch_avail;
    wire [7:0]  eng_dbg;
    wire [15:0] d_score [0:7];

    qtx_controller u_eng (
        .clk(clk), .rst_n(rst_n),
        .cfg_mode(tx_protocol),
        .cfg_ecc_type(2'd0),
        .tx_req_valid(tx_valid),
        .tx_req_data(tx_data[31:0]),
        .tx_req_size({8'd0, tx_n_packets}),
        .tx_req_priority(tx_priority),
        .tx_req_security(1'b0),
        .tx_req_ready(),
        .meas_update_valid(1'b0), .meas_ch_id(3'd0),
        .meas_latency(8'd0), .meas_error_rate(8'd0), .meas_bandwidth(8'd0),
        .tx_done(eng_done),
        .tx_result_data(eng_result),
        .tx_status(eng_status),
        .stat_total_tx(s_total), .stat_success_tx(s_success),
        .stat_error_tx(s_error), .stat_active_ch(s_active),
        .stat_avg_latency(s_lat), .stat_avg_err_rate(s_err),
        .stat_throughput(s_tput),
        .ch_state_vec(ch_state), .ch_available_vec(ch_avail),
        .ch_score_out(d_score),
        .ctrl_debug(eng_dbg)
    );

    assign tx_result = {32'd0, eng_result};
    assign tx_done   = eng_done;
    assign channel_status = ch_avail;
    assign tx_stats  = {s_total, s_success, s_error, s_active, s_lat,
                        s_err, s_tput, ch_state, ch_avail, 24'd0};
    assign debug     = eng_dbg;
endmodule

// ============================================================
// 3. qvc_engine_bus
// ============================================================
module qvc_engine_bus (
    input         clk, rst_n,
    input         qvc_valid,
    input  [2:0]  qvc_opcode,      // 000=COMMIT 001=BRANCH 010=MERGE 011=PUSH (chip ISA)
    input  [63:0] qvc_message,
    input  [63:0] qvc_state_in,
    input  [31:0] qvc_author_id,
    input  [3:0]  qvc_branch_src,
    input  [3:0]  qvc_branch_dst,
    output [63:0] qvc_state_out,
    output [31:0] qvc_commit_id,
    output [127:0] qvc_log_entry,
    output        qvc_done,
    output [7:0]  debug
);
    // chip 010=MERGE 011=PUSH; engine 010=CHECKOUT 011=MERGE 100=PUSH
    wire [2:0] eng_op =
        (qvc_opcode == 3'd2) ? 3'd3 :   // MERGE
        (qvc_opcode == 3'd3) ? 3'd4 :   // PUSH
                               qvc_opcode;

    wire [31:0] eng_commit_id;
    wire [63:0] eng_read [0:3];
    wire [127:0] eng_log;
    wire        eng_done;
    wire [7:0]  eng_dbg;
    wire [63:0] ext_psi [0:3];
    wire [63:0] d_remote [0:3];
    genvar gv;
    generate
        for (gv = 0; gv < 4; gv = gv + 1) begin : gen_ext
            if (gv == 0)
                assign ext_psi[0] = qvc_state_in;
            else
                assign ext_psi[gv] = 64'd0;
        end
    endgenerate

    qvc_engine u_eng (
        .clk(clk), .rst_n(rst_n),
        .op_code(eng_op),
        .op_valid(qvc_valid),
        .branch_id(qvc_branch_dst),
        .merge_src_branch(qvc_branch_src),
        .counter(16'd0),
        .message(qvc_message[31:0]),
        .author_id(qvc_author_id[15:0]),
        .timestamp(32'd0),
        .external_psi(ext_psi),
        .remote_psi(d_remote), .remote_valid(), .remote_branch(),
        .remote_ready(1'b1),
        .commit_id(eng_commit_id),
        .read_psi(eng_read),
        .log_entry(eng_log),
        .done(eng_done),
        .busy(),
        .debug(eng_dbg)
    );

    assign qvc_state_out = eng_read[0];
    assign qvc_commit_id = eng_commit_id;
    assign qvc_log_entry = eng_log;
    assign qvc_done      = eng_done;
    assign debug         = eng_dbg;
endmodule

// ============================================================
// 4. qproto_stack_bus  — full 7-layer loopback per operation
// ============================================================
module qproto_stack_bus (
    input         clk, rst_n,
    input         stack_valid,
    input  [2:0]  stack_opcode,    // 0=ENCODE 1=TRANSMIT 2=RECEIVE 3=SESSION
    input  [63:0] payload_in,
    input  [31:0] session_id_in,
    output reg [63:0] payload_out,
    output reg [31:0] session_id_out,
    output [15:0] noc_flit_out,
    output        noc_flit_valid,
    input         noc_flit_ready,
    output reg        stack_done,
    output reg [7:0]  stack_status,
    output reg [7:0]  debug
);
    localparam S_IDLE   = 4'd0;
    localparam S_TX     = 4'd1;
    localparam S_TXWAIT = 4'd2;
    localparam S_PRE    = 4'd3;   // 40-cycle settle before loopback (TB method)
    localparam S_RXSET  = 4'd4;
    localparam S_RXPULSE= 4'd5;
    localparam S_RXWAIT = 4'd6;
    localparam S_DONE   = 4'd7;
    localparam S_SETTLE = 4'd8;

    reg [3:0]  st;
    reg [2:0]  op_l;
    reg [63:0] payload_l;
    reg [31:0] session_l;
    reg [15:0] q0_prev;
    reg        q0_valid;
    reg [15:0] cnt;
    reg        done_arm;

    // engine wires
    wire        app_tx_ready;
    wire        app_rx_valid;
    wire [63:0] app_rx_payload;
    wire [15:0] app_rx_msg_type;
    wire [7:0]  app_rx_src, app_rx_dest;
    wire [15:0] qstate_re [0:7];
    wire [15:0] qstate_im [0:7];
    wire [7:0]  st_crc, st_dbg;
    wire [31:0] l5_sid;

    reg  [15:0] rx_qstate_re [0:7];
    reg  [15:0] rx_qstate_im [0:7];
    reg         phy_rx_done;

    integer     qi;

    qproto_stack u_eng (
        .clk(clk), .rst_n(rst_n),
        .app_tx_valid(st == S_TX),
        .app_tx_payload(payload_l),
        .app_tx_msg_type({13'd0, op_l}),
        .app_tx_src_crane_id(session_l[7:0]),
        .app_tx_dest_crane_id(session_l[15:8]),
        .app_tx_ready(app_tx_ready),
        .app_rx_valid(app_rx_valid),
        .app_rx_payload(app_rx_payload),
        .app_rx_msg_type(app_rx_msg_type),
        .app_rx_src_crane_id(app_rx_src),
        .app_rx_dest_crane_id(app_rx_dest),
        .app_rx_ready(st == S_RXSET || st == S_RXPULSE || st == S_RXWAIT),
        .node_x(5'd0), .node_y(5'd0),
        .noc_dest_x(6'd0), .noc_dest_y(6'd0),
        .noc_flit_in(16'd0), .noc_flit_valid(1'b0),
        .noc_flit_ready(),
        .noc_flit_out(noc_flit_out), .noc_flit_out_valid(noc_flit_valid),
        .noc_flit_out_ready(noc_flit_ready),
        .qstate_re(qstate_re), .qstate_im(qstate_im),
        .rx_qstate_re(rx_qstate_re), .rx_qstate_im(rx_qstate_im),
        .phy_tx_done(1'b0), .phy_rx_done(phy_rx_done),
        .l4_timeout_cycles(8'd200),
        .l4_max_retries(4'd3),
        .l5_heartbeat_interval(16'hFFFF),
        .l3_ttl_default(8'd8),
        .stack_l12_crc_status(st_crc), .stack_l12_ecc_status(),
        .stack_l4_state(), .stack_l4_retry_count(), .stack_l4_window_pos(),
        .stack_l5_session_state(), .stack_l5_session_id(l5_sid),
        .stack_l5_active_sessions(), .stack_l67_msg_type(),
        .stack_l67_crc(), .stack_l3_ttl(),
        .stack_status(), .stack_dbg(st_dbg)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st           <= S_IDLE;
            op_l         <= 3'd0;
            payload_l    <= 64'd0;
            session_l    <= 32'd0;
            q0_prev      <= 16'd0;
            q0_valid     <= 1'b0;
            cnt          <= 16'd0;
            done_arm     <= 1'b0;
            payload_out  <= 64'd0;
            session_id_out <= 32'd0;
            stack_done   <= 1'b0;
            stack_status <= 8'd0;
            debug        <= 8'd0;
            phy_rx_done  <= 1'b0;
            for (qi = 0; qi < 8; qi = qi + 1) begin
                rx_qstate_re[qi] <= 16'd0;
                rx_qstate_im[qi] <= 16'd0;
            end
        end else begin
            stack_done <= 1'b0;
            case (st)
                S_IDLE: begin
                    done_arm <= 1'b0;
                    if (stack_valid) begin
                        op_l      <= stack_opcode;
                        payload_l <= payload_in;
                        session_l <= session_id_in;
                        cnt       <= 16'd0;
                        q0_valid  <= 1'b0;
                        st        <= S_TX;
                        debug     <= {4'd1, stack_opcode};
                    end
                end
                S_TX: begin
                    // one-cycle application TX (testbench methodology)
                    cnt <= cnt + 16'd1;
                    if (cnt >= 16'd50) st <= S_DONE;   // accept timeout guard
                    else st <= S_TXWAIT;
                end
                S_TXWAIT: begin
                    // wait until qstate_re[0] holds a stable non-zero value
                    if (q0_valid && qstate_re[0] === q0_prev) begin
                        cnt <= 16'd0;
                        st  <= S_PRE;
                    end else begin
                        q0_prev  <= qstate_re[0];
                        q0_valid <= (qstate_re[0] !== 16'd0);
                        cnt      <= cnt + 16'd1;
                        if (cnt >= 16'd1000) st <= S_DONE;  // TX timeout guard
                    end
                end
                S_PRE: begin
                    // let the L12 TX_START timer finish so the RX leg starts
                    // from L2_IDLE (testbench waits 40 cycles before pulsing)
                    cnt <= cnt + 16'd1;
                    if (cnt >= 16'd40) begin
                        cnt <= 16'd0;
                        st  <= S_RXSET;
                    end
                end
                S_RXSET: begin
                    for (qi = 0; qi < 8; qi = qi + 1) begin
                        rx_qstate_re[qi] <= qstate_re[qi];
                        rx_qstate_im[qi] <= 16'd0;
                    end
                    phy_rx_done <= 1'b1;
                    cnt <= 16'd0;
                    st  <= S_RXPULSE;
                end
                S_RXPULSE: begin
                    cnt <= cnt + 16'd1;
                    if (cnt >= 16'd2) begin
                        phy_rx_done <= 1'b0;
                        cnt         <= 16'd0;
                        st          <= S_RXWAIT;
                    end
                end
                S_RXWAIT: begin
                    cnt <= cnt + 16'd1;
                    if (app_rx_valid) begin
                        payload_out   <= app_rx_payload;
                        session_id_out <= l5_sid;
                        stack_status  <= {st_crc, 4'd0};
                        st            <= S_DONE;
                    end else if (cnt >= 16'd2500) begin
                        stack_status  <= 8'hFF;   // RX timeout
                        st            <= S_DONE;
                    end
                end
                S_DONE: begin
                    stack_done <= 1'b1;
                    debug      <= {4'd2, op_l};
                    done_arm   <= 1'b1;
                    st         <= S_SETTLE;
                end
                S_SETTLE: begin
                    // give the L4/L12 FSMs time to return to idle before the
                    // next operation starts another loopback round
                    cnt <= cnt + 16'd1;
                    if (cnt >= 16'd40) begin
                        cnt <= 16'd0;
                        st  <= S_IDLE;
                    end
                end
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
