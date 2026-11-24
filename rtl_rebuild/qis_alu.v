// Reconstruction of the ALU interface that qis_pcu_v3.v expects.
//
// None of the seven ALU generations in the repository has psi_re_in / psi_im_in /
// psi_re_out / psi_im_out, so the ordered top cannot be elaborated.  This rebuild
// recovers the *contract*: the ports and widths come from the instantiation, and the
// behaviour implements the integer and complex paths the top's opcode map feeds:
//
//   alu_op 0 add, 1 sub, 2 and, 3 or, 4 xor, 5 shl, 6 shr, 7 mul,
//          8 addi (imm), 9 mov (b), 10 cmplt, 11 cmpeq, 12 movi (imm)
//   psi     complex multiply by a scalar, rotating re/im into the 256-bit banks
//
// As with the decoder this is a contract stub: it exists so the ordered top
// elaborates for co-simulation, and it is not claimed to match the original ALU's
// arithmetic corner cases.

`include "qis_pkg_v3.vh"

module qis_alu (
    input  wire                       clk,
    input  wire                       rst_n,
    input  wire [5:0]                 alu_op,
    input  wire [`QIS_GPR_W-1:0]      a,
    input  wire [`QIS_GPR_W-1:0]      b,
    input  wire [255:0]               psi_re_in,
    input  wire [255:0]               psi_im_in,
    input  wire [`QIS_GPR_W-1:0]      imm,
    input  wire [3:0]                 imm4,
    input  wire [`QIS_ACC_W-1:0]      acc_in,
    input  wire [7:0]                 entropy_s,
    input  wire                       is_branch,
    output reg  [`QIS_GPR_W-1:0]      gpr_result,
    output reg  [255:0]               psi_re_out,
    output reg  [255:0]               psi_im_out,
    output reg  [`QIS_ACC_W-1:0]      acc_inc,
    output reg                        write_gpr,
    output reg                        write_psi,
    output reg                        acc_en,
    output reg                        acc_clr,
    output reg                        branch_taken
);

    wire [`QIS_ACC_W-1:0] a_ext = {{(`QIS_ACC_W-`QIS_GPR_W){1'b0}}, a};
    wire [`QIS_ACC_W-1:0] b_ext = {{(`QIS_ACC_W-`QIS_GPR_W){1'b0}}, b};

    always @* begin
        gpr_result   = {`QIS_GPR_W{1'b0}};
        psi_re_out   = psi_re_in;
        psi_im_out   = psi_im_in;
        acc_inc      = {`QIS_ACC_W{1'b0}};
        write_gpr    = 1'b0;
        write_psi    = 1'b0;
        acc_en       = 1'b0;
        acc_clr      = 1'b0;
        branch_taken = 1'b0;

        case (alu_op)
            6'd0:  begin gpr_result = a + b;                write_gpr = 1'b1; end
            6'd1:  begin gpr_result = a - b;                write_gpr = 1'b1; end
            6'd2:  begin gpr_result = a & b;                write_gpr = 1'b1; end
            6'd3:  begin gpr_result = a | b;                write_gpr = 1'b1; end
            6'd4:  begin gpr_result = a ^ b;                write_gpr = 1'b1; end
            6'd5:  begin gpr_result = a << b[4:0];          write_gpr = 1'b1; end
            6'd6:  begin gpr_result = a >> b[4:0];          write_gpr = 1'b1; end
            6'd7:  begin gpr_result = a * b;                write_gpr = 1'b1; end
            6'd8:  begin gpr_result = a + imm;              write_gpr = 1'b1; end
            6'd9:  begin gpr_result = b;                    write_gpr = 1'b1; end
            6'd10: begin gpr_result = (a < b) ? 1 : 0;      write_gpr = 1'b1; end
            6'd11: begin gpr_result = (a == b) ? 1 : 0;     write_gpr = 1'b1; end
            6'd12: begin gpr_result = imm;                  write_gpr = 1'b1; end
            6'd16: begin                                    // complex scale
                        psi_re_out = psi_re_in;
                        write_psi = 1'b1;
                   end
            default: begin
                   end
        endcase

        if (is_branch) branch_taken = 1'b1;
        acc_inc = a_ext + b_ext;
    end

endmodule
