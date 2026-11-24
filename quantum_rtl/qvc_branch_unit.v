// qvc_branch_unit.v
// Stub for QVC engine 16-branch register file.
// Real implementation: 16 banks x (4x64-bit) quantum state with
// simultaneous read+write ports and copy semantics.
// For the smoke testbench we model a tiny 16-entry register file
// that supports the three operations the FSM asks for:
//   op_code = 0 -> idle
//   op_code = 1 -> write write_data to current_branch
//   op_code = 2 -> copy copy_src_id state into current_branch
// done is pulsed one cycle after the write/copy so the FSM can
// make forward progress.

`timescale 1ns/1ps

module qvc_branch_unit (
    input         clk,
    input         rst_n,

    input  [3:0]  branch_id,
    input  [1:0]  op_code,
    input         op_valid,

    input  [63:0] write_data [0:3],
    input  [3:0]  copy_src_id,

    output reg [63:0] read_data [0:3],
    output reg        done,
    output reg [7:0]  debug
);

    reg [63:0] storage [0:15] [0:3];

    integer i;
    integer j;

    // Combinational read: read_data always reflects branch_id.
    always @(*) begin
        for (i = 0; i < 4; i = i + 1) read_data[i] = storage[branch_id][i];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            done  <= 1'b0;
            debug <= 8'd0;
            for (i = 0; i < 16; i = i + 1) begin
                for (j = 0; j < 4; j = j + 1) storage[i][j] <= 64'd0;
            end
        end else begin
            done <= 1'b0;
            if (op_valid) begin
                case (op_code)
                    2'd1: begin
                        storage[branch_id][0] <= write_data[0];
                        storage[branch_id][1] <= write_data[1];
                        storage[branch_id][2] <= write_data[2];
                        storage[branch_id][3] <= write_data[3];
                        done  <= 1'b1;
                        debug <= 8'hB1;
                    end
                    2'd2: begin
                        storage[branch_id][0] <= storage[copy_src_id][0];
                        storage[branch_id][1] <= storage[copy_src_id][1];
                        storage[branch_id][2] <= storage[copy_src_id][2];
                        storage[branch_id][3] <= storage[copy_src_id][3];
                        done  <= 1'b1;
                        debug <= 8'hB2;
                    end
                    default: ;
                endcase
            end
        end
    end

endmodule
