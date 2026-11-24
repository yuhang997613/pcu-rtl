// qvc_commit_unit.v
// Stub for QVC engine COMMIT pipeline.
// Real implementation: 3-stage unitary transform that hashes the
// input quantum state with a counter/message/author tuple and emits
// a unique 32-bit commit ID plus the post-transform 4x64-bit state.
// For the smoke testbench we just latch the inputs after 3 cycles and
// pulse done so qvc_engine's COMMIT FSM can make forward progress.
// Full ECC + hashing lives in the production version, which is gated
// on the quantum_rtl synthesis flow.

`timescale 1ns/1ps

module qvc_commit_unit (
    input         clk,
    input         rst_n,
    input         commit_valid,

    input  [15:0] counter,
    input  [31:0] message,
    input  [15:0] author_id,

    input  [63:0] psi_in  [0:3],

    output reg [31:0] commit_id,
    output reg [63:0] psi_out [0:3],
    output reg        done,
    output reg [7:0]  debug
);

    reg [1:0]  stage;
    reg [31:0] id_latched;
    reg [63:0] psi_latched [0:3];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stage     <= 2'd0;
            commit_id <= 32'd0;
            done      <= 1'b0;
            debug     <= 8'd0;
            psi_latched[0] <= 64'd0;
            psi_latched[1] <= 64'd0;
            psi_latched[2] <= 64'd0;
            psi_latched[3] <= 64'd0;
            id_latched <= 32'd0;
        end else begin
            done <= 1'b0;
            case (stage)
                2'd0: begin
                    if (commit_valid) begin
                        id_latched <= {counter, message[15:0]} ^ {16'd0, author_id};
                        psi_latched[0] <= psi_in[0];
                        psi_latched[1] <= psi_in[1];
                        psi_latched[2] <= psi_in[2];
                        psi_latched[3] <= psi_in[3];
                        stage <= 2'd1;
                        debug <= 8'hC1;
                    end
                end
                2'd1: begin
                    stage <= 2'd2;
                    debug <= 8'hC2;
                end
                2'd2: begin
                    commit_id <= id_latched;
                    psi_out[0] <= psi_latched[0];
                    psi_out[1] <= psi_latched[1];
                    psi_out[2] <= psi_latched[2];
                    psi_out[3] <= psi_latched[3];
                    done       <= 1'b1;
                    stage      <= 2'd0;
                    debug      <= 8'hC3;
                end
                default: stage <= 2'd0;
            endcase
        end
    end

endmodule
