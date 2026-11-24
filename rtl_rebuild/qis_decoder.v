// Reconstruction of the decoder interface that qis_pcu_v3.v expects.
//
// The repository holds six decoder generations, none of which carries `sec_op`,
// so the ordered top cannot be elaborated.  This is a constructive rebuild of the
// *interface contract* the top asks for: the ports and their widths are taken from
// the instantiation and the wire declarations in qis_pcu_v3.v, and the behaviour is
// a minimal, documented decode:
//
//   opcode 0x00        -> NOP-family      (family 0, latency 1)
//   opcode 0x01        -> halt
//   opcode 0x10        -> integer ALU     (alu_op = inst_word[27:22])
//   opcode 0x11        -> complex ALU     (uses_psi, sec_op = inst_word[26:24])
//   opcode 0x12        -> load             (is_load)
//   opcode 0x13        -> store            (is_store)
//   opcode 0x14        -> branch           (is_branch)
//   opcode 0x2x        -> system/security  (is_sys, sec_op = inst_word[26:24])
//   anything else      -> illegal
//
// This is deliberately a stub of the *contract*, not of the ISA: it exists so the
// ordered top elaborates and can be co-simulated against the wave design.  It is
// not claimed to reproduce the original decoder's semantics.

`include "qis_pkg_v3.vh"

module qis_decoder (
    input  wire [7:0]              opcode,
    input  wire [31:0]             inst_word,
    output reg  [3:0]              family,
    output reg  [5:0]              alu_op,
    output reg  [5:0]              latency,
    output reg                     is_sys,
    output reg                     is_halt,
    output reg                     uses_psi,
    output reg                     uses_acc,
    output reg                     is_complex,
    output reg                     is_branch,
    output reg                     is_load,
    output reg                     is_store,
    output reg                     is_illegal,
    output reg  [2:0]              sec_op
);

    always @* begin
        family     = 4'd0;
        alu_op     = inst_word[27:22];
        latency    = 6'd1;
        is_sys     = 1'b0;
        is_halt    = 1'b0;
        uses_psi   = 1'b0;
        uses_acc   = 1'b0;
        is_complex = 1'b0;
        is_branch  = 1'b0;
        is_load    = 1'b0;
        is_store   = 1'b0;
        is_illegal = 1'b0;
        sec_op     = inst_word[26:24];

        case (opcode)
            8'h00: begin family = 4'd0; latency = 6'd1;  end
            8'h01: begin family = 4'd1; latency = 6'd1; is_halt = 1'b1; end
            8'h10: begin family = 4'd2; latency = 6'd2;  end
            8'h11: begin family = 4'd3; latency = 6'd6; uses_psi = 1'b1;
                          is_complex = 1'b1; end
            8'h12: begin family = 4'd4; latency = 6'd4; is_load = 1'b1; end
            8'h13: begin family = 4'd4; latency = 6'd4; is_store = 1'b1; end
            8'h14: begin family = 4'd5; latency = 6'd1; is_branch = 1'b1; end
            default: begin
                if (opcode[7:4] == 4'h2) begin
                    family = 4'd6; latency = 6'd8; is_sys = 1'b1;
                end else begin
                    is_illegal = 1'b1;
                end
            end
        endcase
        if (is_complex) uses_acc = 1'b1;
    end

endmodule
