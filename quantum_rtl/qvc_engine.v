`timescale 1ns/1ps
// qvc_engine.v — Top-level Quantum Version Control Engine
//
// Implements Git-like operations with quantum state semantics:
//   1. COMMIT  — quantum snapshot with unitary transform
//   2. BRANCH  — copy quantum state to new branch (16 branches)
//   3. CHECKOUT — switch current branch
//   4. MERGE   — quantum interference: |ψ_merged⟩ = (|ψ_target⟩ + |ψ_source⟩) / √2
//   5. PUSH    — sync to remote (log push + state export)
//   6. LOG     — commit history via 256-entry FIFO
//
// Architecture:
//   ┌─────────────────────────────────────────────────────┐
//   │  qvc_engine (top-level FSM)                         │
//   │  ├── qvc_commit_unit  (3-stage unitary transform)   │
//   │  ├── qvc_branch_unit  (16 branches × 4×64-bit)      │
//   │  ├── qvc_merge_unit   (3-stage interference merge)  │
//   │  └── qvc_log_fifo     (256 entries × 128-bit)       │
//   └─────────────────────────────────────────────────────┘
//
// Operation encoding (op_code[2:0]):
//   000 = COMMIT
//   001 = BRANCH
//   010 = CHECKOUT
//   011 = MERGE
//   100 = PUSH
//   101 = LOG_PEEK
//   110 = LOG_POP
//   111 = NOP
//
// Parameters:
//   16 branches, each with 4×64-bit quantum state
//   Commit ID: {counter[15:0], message[31:16], author_id[15:0]}
//   Log FIFO: 256 entries × 128-bit
//   Pipeline: commit=3 stages, merge=3 stages, branch=2 stages
//

module qvc_engine (
    input         clk, rst_n,
    
    // ── Control interface ──
    input  [2:0]  op_code,           // operation selector
    input         op_valid,          // operation valid
    input  [3:0]  branch_id,         // target branch for branch/checkout
    input  [3:0]  merge_src_branch,  // source branch for merge
    input  [15:0] counter,           // commit counter
    input  [31:0] message,           // commit message
    input  [15:0] author_id,         // author identifier
    input  [31:0] timestamp,         // current timestamp
    input  [63:0] external_psi [0:3], // external state for PUSH import
    
    // ── Remote sync interface ──
    output reg [63:0] remote_psi [0:3], // exported state for push
    output reg        remote_valid,     // remote sync valid
    output reg [3:0]  remote_branch,    // branch being synced
    input             remote_ready,     // remote acknowledges
    
    // ── Output interface ──
    output reg [31:0] commit_id,
    output reg [63:0] read_psi   [0:3], // current branch state output
    output reg [127:0]log_entry,         // log peek/pop data
    output reg        done,
    output reg        busy,
    output reg [7:0]  debug
);
    // ── Internal operation codes ──
    localparam OP_COMMIT   = 3'b000;
    localparam OP_BRANCH   = 3'b001;
    localparam OP_CHECKOUT = 3'b010;
    localparam OP_MERGE    = 3'b011;
    localparam OP_PUSH     = 3'b100;
    localparam OP_LOG_PEEK = 3'b101;
    localparam OP_LOG_POP  = 3'b110;
    localparam OP_NOP      = 3'b111;
    
    // ── Top-level FSM stages ──
    localparam ST_IDLE     = 4'd0;
    localparam ST_DISPATCH = 4'd1;
    localparam ST_COMMIT_1 = 4'd2;
    localparam ST_COMMIT_2 = 4'd3;
    localparam ST_COMMIT_3 = 4'd4;
    localparam ST_BRANCH_1 = 4'd5;
    localparam ST_BRANCH_2 = 4'd6;
    localparam ST_CHECKOUT = 4'd7;
    localparam ST_MERGE_1  = 4'd8;
    localparam ST_MERGE_2  = 4'd9;
    localparam ST_MERGE_3  = 4'd10;
    localparam ST_PUSH     = 4'd11;
    localparam ST_LOG      = 4'd12;
    localparam ST_DONE     = 4'd13;
    
    // ── Internal signals ──
    reg  [3:0]  fsm_stage;
    reg  [15:0] commit_counter;
    reg  [3:0]  current_branch;
    reg  [3:0]  target_branch;
    
    // ── Sub-module outputs ──
    wire [31:0] commit_id_wire;
    wire [63:0] commit_psi [0:3];
    wire        commit_done;
    wire [7:0]  commit_dbg;
    
    wire [63:0] branch_read [0:3];
    wire        branch_done;
    wire [7:0]  branch_dbg;
    
    wire [63:0] merge_psi [0:3];
    wire        merge_done;
    wire [7:0]  merge_dbg;
    
    wire [127:0] log_peek;
    wire [127:0] log_pop;
    wire         log_empty;
    wire         log_full;
    wire [7:0]   log_count;
    wire         log_pop_valid;
    wire         log_done;
    wire [7:0]   log_dbg;
    
    // ── FIFO push control ──
    reg  fifo_push_valid;
    reg  fifo_pop_valid;
    reg  fifo_peek_valid;
    
    // ── Internal data buses ──
    reg  [63:0] write_data [0:3];
    reg  [63:0] merge_target [0:3];
    reg  [63:0] merge_source [0:3];
    reg  [3:0]  copy_src;
    
    integer i;
    
    // ── Instantiate qvc_commit_unit ──
    qvc_commit_unit u_commit (
        .clk(clk),
        .rst_n(rst_n),
        .commit_valid(fsm_stage == ST_COMMIT_1),
        .counter(commit_counter),
        .message(message),
        .author_id(author_id),
        .psi_in(merge_target),       // use current state as input
        .commit_id(commit_id_wire),
        .psi_out(commit_psi),
        .done(commit_done),
        .debug(commit_dbg)
    );
    
    // ── Instantiate qvc_branch_unit ──
    qvc_branch_unit u_branch (
        .clk(clk),
        .rst_n(rst_n),
        .branch_id(current_branch),
        .op_code(fsm_stage == ST_BRANCH_2 ? 2'd2 :
                 fsm_stage == ST_COMMIT_3 ? 2'd1 : 2'd0),
        .op_valid(fsm_stage == ST_BRANCH_1 ||
                  fsm_stage == ST_BRANCH_2 ||
                  fsm_stage == ST_COMMIT_3 ||
                  fsm_stage == ST_CHECKOUT ||
                  fsm_stage == ST_MERGE_3),
        .write_data(write_data),
        .copy_src_id(copy_src),
        .read_data(branch_read),
        .done(branch_done),
        .debug(branch_dbg)
    );
    
    // ── Instantiate qvc_merge_unit ──
    qvc_merge_unit u_merge (
        .clk(clk),
        .rst_n(rst_n),
        .merge_valid(fsm_stage == ST_MERGE_1),
        .psi_target(merge_target),
        .psi_source(merge_source),
        .psi_merged(merge_psi),
        .done(merge_done),
        .debug(merge_dbg)
    );
    
    // ── Instantiate qvc_log_fifo ──
    qvc_log_fifo u_log (
        .clk(clk),
        .rst_n(rst_n),
        .push_valid(fifo_push_valid),
        .pop_valid(fifo_pop_valid),
        .peek_valid(fifo_peek_valid),
        .push_commit_id(commit_id_wire),
        .push_message(message),
        .push_timestamp(timestamp),
        .push_branch(current_branch),
        .push_parent(32'h0),
        .peek_data(log_peek),
        .pop_data(log_pop),
        .fifo_empty(log_empty),
        .fifo_full(log_full),
        .fifo_count(log_count),
        .pop_valid_out(log_pop_valid),
        .done(log_done),
        .debug(log_dbg)
    );
    
    // ── Main FSM ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fsm_stage      <= ST_IDLE;
            commit_counter <= 0;
            current_branch <= 0;
            target_branch  <= 0;
            done           <= 0;
            busy           <= 0;
            debug          <= 0;
            remote_valid   <= 0;
            remote_branch  <= 0;
            fifo_push_valid <= 0;
            fifo_pop_valid  <= 0;
            fifo_peek_valid <= 0;
            for (i = 0; i < 4; i = i + 1) begin
                read_psi[i]     <= 0;
                write_data[i]   <= 0;
                merge_target[i] <= 0;
                merge_source[i] <= 0;
                remote_psi[i]   <= 0;
            end
        end else begin
            done           <= 0;
            busy           <= (fsm_stage != ST_IDLE);
            remote_valid   <= 0;
            fifo_push_valid <= 0;
            fifo_pop_valid  <= 0;
            fifo_peek_valid <= 0;
            commit_id       <= commit_id_wire;
            
            case (fsm_stage)
                // IDLE: wait for operation
                ST_IDLE: begin
                    if (op_valid) begin
                        current_branch <= current_branch;  // preserve
                        target_branch  <= branch_id;
                        copy_src       <= merge_src_branch;
                        debug          <= {4'd0, op_code};
                        
                        case (op_code)
                            OP_COMMIT: begin
                                // Load current branch state for transform
                                fsm_stage <= ST_DISPATCH;
                            end
                            OP_BRANCH: begin
                                fsm_stage <= ST_BRANCH_1;
                            end
                            OP_CHECKOUT: begin
                                fsm_stage <= ST_CHECKOUT;
                            end
                            OP_MERGE: begin
                                // Load target (current) and source branch states
                                fsm_stage <= ST_DISPATCH;
                            end
                            OP_PUSH: begin
                                fsm_stage <= ST_PUSH;
                            end
                            OP_LOG_PEEK, OP_LOG_POP: begin
                                fsm_stage <= ST_LOG;
                            end
                            default: begin
                                done      <= 1;
                                debug     <= 8'hFF;
                            end
                        endcase
                    end
                end
                
                // DISPATCH: read current branch state for COMMIT/MERGE
                ST_DISPATCH: begin
                    // State is already available via branch_read from branch_unit
                    // Route it based on operation
                    case (op_code)
                        OP_COMMIT: begin
                            for (i = 0; i < 4; i = i + 1) begin
                                merge_target[i] <= branch_read[i];
                            end
                            fsm_stage <= ST_COMMIT_1;
                        end
                        OP_MERGE: begin
                            // Target = current branch, Source = merge_src_branch
                            // Need to load source branch state
                            // Since branch_unit only reads current_branch,
                            // we use external data path for source
                            // (In practice, external_psi provides source state)
                            for (i = 0; i < 4; i = i + 1) begin
                                merge_target[i] <= branch_read[i];
                                merge_source[i] <= external_psi[i];
                            end
                            fsm_stage <= ST_MERGE_1;
                        end
                    endcase
                end
                
                // ── COMMIT: 3 pipeline stages ──
                // S1 → u_commit starts, S2 → wait, S3 → write back + log
                ST_COMMIT_1: begin
                    if (commit_done) begin
                        commit_counter <= commit_counter + 1;
                        fsm_stage      <= ST_COMMIT_2;
                        debug          <= 8'h21;
                    end
                end
                
                ST_COMMIT_2: begin
                    // Wait for pipeline, prepare write data
                    for (i = 0; i < 4; i = i + 1) begin
                        write_data[i] <= commit_psi[i];
                    end
                    fsm_stage <= ST_COMMIT_3;
                    debug     <= 8'h22;
                end
                
                ST_COMMIT_3: begin
                    // Write committed state back to branch unit + push to log FIFO
                    fifo_push_valid <= 1;
                    done            <= 1;
                    fsm_stage       <= ST_IDLE;
                    debug           <= 8'h23;
                end
                
                // ── BRANCH: copy source branch state ──
                ST_BRANCH_1: begin
                    copy_src      <= target_branch;
                    current_branch <= target_branch;  // switch to new branch
                    fsm_stage     <= ST_BRANCH_2;
                    debug         <= 8'h31;
                end
                
                ST_BRANCH_2: begin
                    if (branch_done) begin
                        done      <= 1;
                        fsm_stage <= ST_IDLE;
                        debug     <= 8'h32;
                    end
                end
                
                // ── CHECKOUT: switch current branch ──
                ST_CHECKOUT: begin
                    current_branch <= target_branch;
                    done           <= 1;
                    fsm_stage      <= ST_IDLE;
                    debug          <= 8'h40;
                end
                
                // ── MERGE: 3 pipeline stages ──
                ST_MERGE_1: begin
                    if (merge_done) begin
                        fsm_stage <= ST_MERGE_2;
                        debug     <= 8'h51;
                    end
                end
                
                ST_MERGE_2: begin
                    // Prepare merged state for writeback
                    for (i = 0; i < 4; i = i + 1) begin
                        write_data[i] <= merge_psi[i];
                    end
                    fsm_stage <= ST_MERGE_3;
                    debug     <= 8'h52;
                end
                
                ST_MERGE_3: begin
                    // Write merged state to current branch
                    done      <= 1;
                    fsm_stage <= ST_IDLE;
                    debug     <= 8'h53;
                end
                
                // ── PUSH: export state to remote ──
                ST_PUSH: begin
                    for (i = 0; i < 4; i = i + 1) begin
                        remote_psi[i] <= branch_read[i];
                    end
                    remote_branch <= current_branch;
                    remote_valid  <= 1;
                    done          <= 1;
                    fsm_stage     <= ST_IDLE;
                    debug         <= 8'h60;
                end
                
                // ── LOG operations ──
                ST_LOG: begin
                    if (op_code == OP_LOG_PEEK) begin
                        fifo_peek_valid <= 1;
                        log_entry       <= log_peek;
                    end else begin
                        fifo_pop_valid  <= 1;
                        log_entry       <= log_pop;
                    end
                    done      <= 1;
                    fsm_stage <= ST_IDLE;
                    debug     <= 8'h70;
                end
                
                // Default: return to idle
                default: begin
                    fsm_stage <= ST_IDLE;
                    debug     <= 8'hFF;
                end
            endcase
        end
    end
endmodule
