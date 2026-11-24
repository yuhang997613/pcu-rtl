// qvc_log_fifo.v
// Stub for QVC engine 256-entry commit log.
// Real implementation: 256 x 128-bit circular FIFO with simultaneous
// push/peek/pop ports and full/empty/count flags.
// For the smoke testbench we model a 16-deep FIFO. Each entry packs:
//   [31:0]  commit_id
//   [31:0]  message
//   [31:0]  timestamp
//   [15:0]  branch
//   [15:0]  parent_commit
// -> 128 bits total.

`timescale 1ns/1ps

module qvc_log_fifo (
    input         clk,
    input         rst_n,

    input         push_valid,
    input         pop_valid,
    input         peek_valid,

    input  [31:0] push_commit_id,
    input  [31:0] push_message,
    input  [31:0] push_timestamp,
    input  [3:0]  push_branch,
    input  [31:0] push_parent,

    output reg [127:0] peek_data,
    output reg [127:0] pop_data,
    output reg         fifo_empty,
    output reg         fifo_full,
    output reg [7:0]   fifo_count,
    output reg         pop_valid_out,
    output reg         done,
    output reg [7:0]   debug
);

    localparam DEPTH = 16;
    localparam ADDR_W = 4;

    reg [127:0] mem [0:DEPTH-1];
    reg [ADDR_W-1:0] head;
    reg [ADDR_W-1:0] tail;
    reg [7:0]        count;

    // Pack helper: build the 128-bit entry from the loose inputs.
    wire [127:0] push_entry = {push_parent,
                               {12'd0, push_branch},
                               push_timestamp,
                               push_message,
                               push_commit_id};

    always @(*) begin
        peek_data     = mem[head];
        pop_data      = mem[head];
        fifo_empty    = (count == 8'd0);
        fifo_full     = (count == DEPTH);
        pop_valid_out = pop_valid && !fifo_empty;
    end

    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            head  <= 0;
            tail  <= 0;
            count <= 0;
            done  <= 0;
            debug <= 0;
            pop_valid_out <= 0;
            for (k = 0; k < DEPTH; k = k + 1) mem[k] <= 128'd0;
        end else begin
            done <= 1'b0;

            if (push_valid && count < DEPTH) begin
                mem[tail] <= push_entry;
                tail      <= tail + 1'b1;
                count     <= count + 1'b1;
                done      <= 1'b1;
                debug     <= 8'hC1;
            end else if (pop_valid && !fifo_empty) begin
                head  <= head + 1'b1;
                count <= count - 1'b1;
                done  <= 1'b1;
                debug <= 8'hC2;
            end else if (peek_valid) begin
                done  <= 1'b1;
                debug <= 8'hC3;
            end
        end
    end

endmodule
