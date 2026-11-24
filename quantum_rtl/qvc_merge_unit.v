// qvc_merge_unit.v
// Stub for QVC engine MERGE pipeline.
// Real implementation: 3-stage interference merge producing
//   |psi_merged> = (|psi_target> + |psi_source>) / sqrt(2)
// For the smoke testbench we XOR target and source lane-by-lane and
// pulse done after 3 cycles. This is mathematically not a true
// interference merge, but it lets qvc_engine's MERGE FSM reach its
// terminal state without hanging - which is all the smoke testbench
// needs to verify.

`timescale 1ns/1ps

module qvc_merge_unit (
    input         clk,
    input         rst_n,

    input         merge_valid,
    input  [63:0] psi_target [0:3],
    input  [63:0] psi_source [0:3],

    output reg [63:0] psi_merged [0:3],
    output reg        done,
    output reg [7:0]  debug
);

    reg [1:0]  stage;
    reg [63:0] latched_t [0:3];
    reg [63:0] latched_s [0:3];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stage  <= 2'd0;
            done   <= 1'b0;
            debug  <= 8'd0;
            latched_t[0] <= 64'd0; latched_t[1] <= 64'd0;
            latched_t[2] <= 64'd0; latched_t[3] <= 64'd0;
            latched_s[0] <= 64'd0; latched_s[1] <= 64'd0;
            latched_s[2] <= 64'd0; latched_s[3] <= 64'd0;
            psi_merged[0] <= 64'd0; psi_merged[1] <= 64'd0;
            psi_merged[2] <= 64'd0; psi_merged[3] <= 64'd0;
        end else begin
            done <= 1'b0;
            case (stage)
                2'd0: begin
                    if (merge_valid) begin
                        latched_t[0] <= psi_target[0];
                        latched_t[1] <= psi_target[1];
                        latched_t[2] <= psi_target[2];
                        latched_t[3] <= psi_target[3];
                        latched_s[0] <= psi_source[0];
                        latched_s[1] <= psi_source[1];
                        latched_s[2] <= psi_source[2];
                        latched_s[3] <= psi_source[3];
                        stage <= 2'd1;
                        debug <= 8'hD1;
                    end
                end
                2'd1: begin
                    stage <= 2'd2;
                    debug <= 8'hD2;
                end
                2'd2: begin
                    psi_merged[0] <= latched_t[0] ^ latched_s[0];
                    psi_merged[1] <= latched_t[1] ^ latched_s[1];
                    psi_merged[2] <= latched_t[2] ^ latched_s[2];
                    psi_merged[3] <= latched_t[3] ^ latched_s[3];
                    done  <= 1'b1;
                    stage <= 2'd0;
                    debug <= 8'hD3;
                end
                default: stage <= 2'd0;
            endcase
        end
    end

endmodule
