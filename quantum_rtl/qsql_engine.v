/*
 * qsql_engine.v — Top-level QuantumSQL Engine
 *
 * Implements hardware-accelerated QuantumSQL operations:
 *   - INSERT: Encode classic data → quantum state, store in cache
 *   - SELECT: Parallel amplitude/phase comparison (CAM lookup)
 *   - UPDATE: Apply quantum gates (H, Z, X, RY) to stored state
 *   - DELETE: Measure/collapse quantum state, remove from cache
 *
 * Architecture:
 *   ST0 DECODE   → SQL opcode decoding (INSERT/SELECT/UPDATE/DELETE)
 *   ST1 ENCODE   → Data encoder: classic → quantum state
 *   ST2 EXECUTE  → Comparator/Gate/Measure unit
 *   ST3 WRITEBACK→ Cache update + result output
 *
 * Pipeline: 4-stage sequential FSM (not pipelined concurrent)
 *   Same as cru_chip.v style: one instruction at a time
 */

module qsql_engine (
    input         clk, rst_n,

    // ── SQL Interface ──
    input  [1:0]  sql_opcode,        // 00=INSERT, 01=SELECT, 10=UPDATE, 11=DELETE
    input  [3:0]  sql_row_addr,      // target row (0-15)
    input  [2:0]  sql_dim,           // target dimension (0-7)
    input  [7:0]  sql_data [0:7],    // input data (8 bytes for INSERT)
    input  [1:0]  sql_gate_sel,      // gate type for UPDATE
    input  [7:0]  sql_gate_angle,    // RY angle for UPDATE
    input  [7:0]  sql_threshold,     // comparison threshold for SELECT
    input         sql_valid,
    output        sql_ready,

    // ── Output ──
    output [15:0] result_re [0:7],   // result quantum state (real)
    output [15:0] result_im [0:7],   // result quantum state (imag)
    output [15:0] select_match_mask, // SELECT match bitmask
    output [2:0]  measure_basis,     // DELETE measured basis
    output reg [63:0] engine_result, // packed result
    output reg        engine_done,
    output reg [7:0]  engine_status,

    // ── Debug ──
    output reg [7:0] debug_state
);

    // ── Pipeline stage encoding ──
    localparam ST_IDLE    = 4'd0;
    localparam ST_DECODE  = 4'd1;
    localparam ST_ENCODE  = 4'd2;
    localparam ST_EXECUTE = 4'd3;
    localparam ST_WBACK   = 4'd4;

    // ── SQL opcode constants ──
    localparam OP_INSERT = 2'd0;
    localparam OP_SELECT = 2'd1;
    localparam OP_UPDATE = 2'd2;
    localparam OP_DELETE = 2'd3;

    // ── Quantum state cache: 16 rows × 8 dims × 16-bit complex ──
    reg signed [15:0] cache_re [0:15][0:7];
    reg signed [15:0] cache_im [0:15][0:7];
    reg [15:0]        cache_valid_mask; // bitmask of valid rows

    // ── Pipeline state ──
    reg [3:0] pipeline_st;
    reg [1:0] active_opcode;
    reg [3:0] latched_row;
    reg [2:0] latched_dim;
    reg [7:0] latched_gate_sel;
    reg [7:0] latched_angle;
    reg [7:0] latched_threshold;
    reg [7:0] latched_data [0:7];

    // ── Encoder signals ──
    wire [15:0] enc_amp_re, enc_amp_im;
    wire        enc_done;
    wire [7:0]  enc_debug;
    reg  [7:0]  enc_data_mux;
    reg         enc_valid;

    // ── Comparator signals ──
    wire [15:0] cmp_match_mask;
    wire [15:0] cmp_score;
    wire        cmp_done;
    wire [7:0]  cmp_debug;
    reg         cmp_valid;

    // ── Gate unit signals ──
    wire [15:0] gate_re_out, gate_im_out;
    wire        gate_done;
    wire [7:0]  gate_debug;
    reg         gate_valid;

    // ── Latched-row slice of the cache (variable row select is not directly
    //    connectable in iverilog; per-dim genvar mux yields the [0:7] vector) ──
    wire [15:0] query_row_re [0:7];
    wire [15:0] query_row_im [0:7];
    genvar qd;
    generate
        for (qd = 0; qd < 8; qd = qd + 1) begin : gen_query_row
            assign query_row_re[qd] = cache_re[latched_row][qd];
            assign query_row_im[qd] = cache_im[latched_row][qd];
        end
    endgenerate

    // ── Measure signals ──
    wire [15:0] meas_col_re [0:7];
    wire [15:0] meas_col_im [0:7];
    wire [2:0]  meas_basis;
    wire        meas_done;
    wire [7:0]  meas_debug;
    reg         meas_valid;

    // ── Encoder dimension counter ──
    reg [2:0] enc_dim_cnt;
    reg       enc_multi_done;

    // ═══════════════════════════════════════════
    // Sub-module instantiations
    // ═══════════════════════════════════════════

    // 1. Data Encoder
    qsql_data_encoder u_encoder (
        .clk(clk), .rst_n(rst_n),
        .data_in(enc_data_mux),
        .enc_valid(enc_valid),
        .amp_re(enc_amp_re),
        .amp_im(enc_amp_im),
        .enc_done(enc_done),
        .debug(enc_debug)
    );

    // 2. Amplitude Comparator
    qsql_amplitude_comparator u_comparator (
        .clk(clk), .rst_n(rst_n),
        .query_re(query_row_re),  // latched row slice (see gen_query_row mux)
        .query_im(query_row_im),
        .threshold(latched_threshold),
        .cmp_valid(cmp_valid),
        .state_re(cache_re),
        .state_im(cache_im),
        .match_mask(cmp_match_mask),
        .score_re(cmp_score),
        .cmp_done(cmp_done),
        .debug(cmp_debug)
    );

    // 3. Quantum Gate Unit
    qsql_quantum_gate_unit u_gate (
        .clk(clk), .rst_n(rst_n),
        .gate_sel(latched_gate_sel[1:0]),
        .ry_angle(latched_angle),
        .target_dim(latched_dim),
        .row_addr(latched_row),
        .gate_valid(gate_valid),
        .state_re_in(cache_re[latched_row][latched_dim]),
        .state_im_in(cache_im[latched_row][latched_dim]),
        .state_re_out(gate_re_out),
        .state_im_out(gate_im_out),
        .gate_done(gate_done),
        .debug(gate_debug)
    );

    // 4. Measure/Collapse Unit
    qsql_measure_collapse u_measure (
        .clk(clk), .rst_n(rst_n),
        .state_re(query_row_re),
        .state_im(query_row_im),
        .meas_valid(meas_valid),
        .collapsed_re(meas_col_re),
        .collapsed_im(meas_col_im),
        .measured_basis(meas_basis),
        .meas_done(meas_done),
        .debug(meas_debug)
    );

    // ═══════════════════════════════════════════
    // Output assignments
    // ═══════════════════════════════════════════
    genvar g;
    generate
        for (g = 0; g < 8; g = g + 1) begin : gen_result
            assign result_re[g] = cache_re[latched_row][g];
            assign result_im[g] = cache_im[latched_row][g];
        end
    endgenerate

    assign select_match_mask = cmp_match_mask;
    assign measure_basis     = meas_basis;

    assign sql_ready = (pipeline_st == ST_IDLE);

    // ═══════════════════════════════════════════
    // Main pipeline FSM
    // ═══════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pipeline_st  <= ST_IDLE;
            active_opcode<= 2'd0;
            engine_done  <= 1'b0;
            engine_result<= 64'd0;
            engine_status<= 8'd0;
            debug_state  <= 8'd0;

            enc_valid    <= 1'b0;
            enc_data_mux <= 8'd0;
            enc_dim_cnt  <= 3'd0;
            enc_multi_done <= 1'b0;

            cmp_valid    <= 1'b0;
            gate_valid   <= 1'b0;
            meas_valid   <= 1'b0;

            latched_row  <= 4'd0;
            latched_dim  <= 3'd0;

            // Initialize cache
            for (int r = 0; r < 16; r = r + 1)
                for (int d = 0; d < 8; d = d + 1) begin
                    cache_re[r][d] <= 16'd0;
                    cache_im[r][d] <= 16'd0;
                end
            cache_valid_mask <= 16'd0;
        end else begin
            engine_done <= 1'b0;
            enc_valid   <= 1'b0;
            cmp_valid   <= 1'b0;
            gate_valid  <= 1'b0;
            meas_valid  <= 1'b0;

            case (pipeline_st)

                // ── ST_IDLE: wait for SQL command ──
                ST_IDLE: begin
                    debug_state  <= 8'd0;
                    engine_status<= 8'd0;
                    enc_dim_cnt  <= 3'd0;
                    enc_multi_done <= 1'b0;

                    if (sql_valid) begin
                        active_opcode   <= sql_opcode;
                        latched_row     <= sql_row_addr;
                        latched_dim     <= sql_dim;
                        latched_gate_sel<= sql_gate_sel;
                        latched_angle   <= sql_gate_angle;
                        latched_threshold <= sql_threshold;
                        for (int i = 0; i < 8; i = i + 1)
                            latched_data[i] <= sql_data[i];
                        pipeline_st <= ST_DECODE;
                        debug_state <= 8'd1;
                    end
                end

                // ── ST_DECODE: decode opcode & route to execution ──
                ST_DECODE: begin
                    debug_state <= {4'd2, active_opcode, 2'd0};
                    case (active_opcode)
                        OP_INSERT: begin
                            // Start encoding first dimension
                            enc_data_mux <= latched_data[0];
                            enc_valid    <= 1'b1;
                            enc_dim_cnt  <= 3'd0;
                            pipeline_st  <= ST_ENCODE;
                        end
                        OP_SELECT: begin
                            cmp_valid <= 1'b1;
                            pipeline_st <= ST_EXECUTE;
                        end
                        OP_UPDATE: begin
                            gate_valid <= 1'b1;
                            pipeline_st <= ST_EXECUTE;
                        end
                        OP_DELETE: begin
                            meas_valid <= 1'b1;
                            pipeline_st <= ST_EXECUTE;
                        end
                        default: pipeline_st <= ST_IDLE;
                    endcase
                end

                // ── ST_ENCODE: INSERT data encoding ──
                ST_ENCODE: begin
                    debug_state <= {4'd3, enc_dim_cnt, 1'b0};
                    if (enc_done) begin
                        // Write encoded state to cache
                        cache_re[latched_row][enc_dim_cnt] <= enc_amp_re;
                        cache_im[latched_row][enc_dim_cnt] <= enc_amp_im;

                        if (enc_dim_cnt == 3'd7) begin
                            // All 8 dimensions encoded
                            cache_valid_mask[latched_row] <= 1'b1;
                            pipeline_st <= ST_WBACK;
                            debug_state <= 8'd8;
                        end else begin
                            // Encode next dimension
                            enc_data_mux <= latched_data[enc_dim_cnt + 1'b1];
                            enc_valid    <= 1'b1;
                            enc_dim_cnt  <= enc_dim_cnt + 1'b1;
                        end
                    end
                end

                // ── ST_EXECUTE: SELECT/UPDATE/DELETE execution ──
                ST_EXECUTE: begin
                    case (active_opcode)
                        OP_SELECT: begin
                            debug_state <= {4'd4, cmp_debug[3:0]};
                            if (cmp_done) begin
                                pipeline_st <= ST_WBACK;
                                debug_state <= 8'd9;
                            end
                        end
                        OP_UPDATE: begin
                            debug_state <= {4'd5, gate_debug[3:0]};
                            if (gate_done) begin
                                // Write gate output back to cache
                                cache_re[latched_row][latched_dim] <= gate_re_out;
                                cache_im[latched_row][latched_dim] <= gate_im_out;
                                pipeline_st <= ST_WBACK;
                                debug_state <= 8'd10;
                            end
                        end
                        OP_DELETE: begin
                            debug_state <= {4'd6, meas_debug[3:0]};
                            if (meas_done) begin
                                // Write collapsed state to cache
                                for (int d = 0; d < 8; d = d + 1) begin
                                    cache_re[latched_row][d] <= meas_col_re[d];
                                    cache_im[latched_row][d] <= meas_col_im[d];
                                end
                                // Clear valid bit (row collapsed/removed)
                                cache_valid_mask[latched_row] <= 1'b0;
                                pipeline_st <= ST_WBACK;
                                debug_state <= 8'd11;
                            end
                        end
                        default: pipeline_st <= ST_IDLE;
                    endcase
                end

                // ── ST_WBACK: writeback results & complete ──
                ST_WBACK: begin
                    debug_state <= 8'hFE;
                    case (active_opcode)
                        OP_INSERT: begin
                            engine_result <= {32'd0, cache_valid_mask};
                            engine_status <= {4'd1, latched_row, 4'd0};
                        end
                        OP_SELECT: begin
                            engine_result <= {cmp_score, cmp_match_mask};
                            engine_status <= {4'd2, cmp_score[11:8]};
                        end
                        OP_UPDATE: begin
                            engine_result <= {32'd0, cache_re[latched_row][latched_dim],
                                              cache_im[latched_row][latched_dim]};
                            engine_status <= {4'd3, latched_gate_sel, 4'd0};
                        end
                        OP_DELETE: begin
                            engine_result <= {56'd0, meas_basis, cache_valid_mask[7:0]};
                            engine_status <= {4'd4, meas_basis, 5'd0};
                        end
                    endcase
                    engine_done  <= 1'b1;
                    pipeline_st  <= ST_IDLE;
                    debug_state  <= 8'hFF;
                end

                default: pipeline_st <= ST_IDLE;
            endcase
        end
    end

endmodule
