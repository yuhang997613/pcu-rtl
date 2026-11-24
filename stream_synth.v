/*
 * stream_synth.v — stream.v 的 Yosys 综合友好包装
 * 将 unpacked array 端口展开为 packed 宽总线
 */

module stream_synth (
    input  clk, rst_n,
    input  [2:0]  op_type,
    input         op_valid,
    output        op_done,
    input  [255:0] psi_re_flat,
    input  [255:0] psi_im_flat,
    output [255:0] out_re_flat,
    output [255:0] out_im_flat,
    input  [3:0]   kernel_size,
    input  [3:0]   head_dim,
    input  [3:0]   pool_size
);

    wire [15:0] psi_re [0:15];
    wire [15:0] psi_im [0:15];
    wire [15:0] out_re [0:15];
    wire [15:0] out_im [0:15];

    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : gen_flat_io
            assign psi_re[i] = psi_re_flat[i*16 +: 16];
            assign psi_im[i] = psi_im_flat[i*16 +: 16];
            assign out_re_flat[i*16 +: 16] = out_re[i];
            assign out_im_flat[i*16 +: 16] = out_im[i];
        end
    endgenerate

    stream_packed u_stream (
        .clk(clk), .rst_n(rst_n),
        .op_type(op_type), .op_valid(op_valid), .op_done(op_done),
        .psi_re(psi_re), .psi_im(psi_im),
        .out_re(out_re), .out_im(out_im),
        .kernel_size(kernel_size), .head_dim(head_dim), .pool_size(pool_size)
    );

endmodule