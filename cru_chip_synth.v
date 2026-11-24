/*
 * cru_chip_synth.v — cru_chip.v 的 Yosys 综合友好包装
 * 将 unpacked array 端口展开为 packed 宽总线
 */

module cru_chip_synth (
    input         clk, rst_n,

    input  [1:0]  qis_prefix,
    input         qis_valid,
    output        qis_ready,

    input  [47:0] emram_addr,
    input  [63:0] emram_wdata,
    output [63:0] emram_rdata,
    input         emram_read,
    input         emram_write,

    input  [7:0]  spatial_entropy,
    input  [7:0]  temporal_entropy,
    input  [7:0]  modal_entropy,

    input  [255:0] psi_re_in_flat,
    input  [255:0] psi_im_in_flat,

    output [63:0] chip_result,
    output        chip_done,
    output [7:0]  chip_status
);

    wire [15:0] psi_re_in [0:15];
    wire [15:0] psi_im_in [0:15];

    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : gen_flat_io
            assign psi_re_in[i] = psi_re_in_flat[i*16 +: 16];
            assign psi_im_in[i] = psi_im_in_flat[i*16 +: 16];
        end
    endgenerate

    cru_chip_packed u_chip (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_prefix),
        .qis_valid(qis_valid),
        .qis_ready(qis_ready),
        .emram_addr(emram_addr),
        .emram_wdata(emram_wdata),
        .emram_rdata(emram_rdata),
        .emram_read(emram_read),
        .emram_write(emram_write),
        .spatial_entropy(spatial_entropy),
        .temporal_entropy(temporal_entropy),
        .modal_entropy(modal_entropy),
        .psi_re_in_flat(psi_re_in_flat),
        .psi_im_in_flat(psi_im_in_flat),
        .chip_result(chip_result),
        .chip_done(chip_done),
        .chip_status(chip_status)
    );

endmodule