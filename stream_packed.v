/*
 * stream_packed.v — stream.v 的 packed 宽总线版本
 * 与 stream.v 逻辑完全一致，但使用 packed arrays
 * 修复: combinational always @(*) 用于计算，sequential 用于寄存器输出
 * WCONV / WATT / WPOOL 波场运算
 */
module stream_packed (
    input clk, rst_n,
    input [2:0]  op_type,
    input        op_valid,
    output reg   op_done,
    input  [255:0] psi_re_flat,
    input  [255:0] psi_im_flat,
    output reg [255:0] out_re_flat,
    output reg [255:0] out_im_flat,
    input  [3:0]  kernel_size,
    input  [3:0]  head_dim,
    input  [3:0]  pool_size
);

    integer i, j, k;
    reg [31:0] tmp;

    // ── 组合逻辑: WCONV 累加器 ──
    reg [31:0] wconv_re [0:15];
    reg [31:0] wconv_im [0:15];

    always @(*) begin
        for (k = 0; k < 16; k = k + 1) begin
            wconv_re[k] = 0;
            wconv_im[k] = 0;
        end
        for (k = 0; k < 16; k = k + 1) begin
            for (j = 0; j < 16; j = j + 1) begin
                if (j < kernel_size && (k + j) < 16) begin
                    wconv_re[k] = wconv_re[k]
                        + $signed(psi_re_flat[j*16 +: 16]) * $signed(psi_re_flat[(k+j)*16 +: 16])
                        + $signed(psi_im_flat[j*16 +: 16]) * $signed(psi_im_flat[(k+j)*16 +: 16]);
                    wconv_im[k] = wconv_im[k]
                        + $signed(psi_im_flat[j*16 +: 16]) * $signed(psi_re_flat[(k+j)*16 +: 16])
                        - $signed(psi_re_flat[j*16 +: 16]) * $signed(psi_im_flat[(k+j)*16 +: 16]);
                end
            end
        end
    end

    // ── 组合逻辑: WATT 累加器 ──
    reg [31:0] watt_re [0:15];
    reg [31:0] watt_im [0:15];

    always @(*) begin
        for (k = 0; k < 16; k = k + 1) begin
            watt_re[k] = 0;
            watt_im[k] = 0;
        end
        for (k = 0; k < 16; k = k + 1) begin
            for (j = 0; j < 16; j = j + 1) begin
                tmp = $signed(psi_re_flat[k*16 +: 16]) * $signed(psi_re_flat[j*16 +: 16])
                    * (32'd1 + $signed({16'd0, psi_im_flat[k*16 +: 16]}) - $signed({16'd0, psi_im_flat[j*16 +: 16]}));
                watt_re[k] = watt_re[k] + tmp * $signed(psi_re_flat[j*16 +: 16]);
                watt_im[k] = watt_im[k] + tmp * $signed(psi_im_flat[j*16 +: 16]);
            end
        end
    end

    // ── 组合逻辑: WPOOL ──
    reg [15:0] wpool_re [0:15];
    reg [15:0] wpool_im [0:15];
    reg [15:0] pmax_a, psum_phi;
    reg [3:0]  psize;

    always @(*) begin
        for (k = 0; k < 16; k = k + 1) begin
            wpool_re[k] = 0;
            wpool_im[k] = 0;
        end
        if (pool_size == 0) begin
            for (k = 0; k < 16; k = k + 1) begin
                wpool_re[k] = psi_re_flat[k*16 +: 16];
                wpool_im[k] = psi_im_flat[k*16 +: 16];
            end
        end else begin
            psize = pool_size;
            for (k = 0; (k * psize) < 16; k = k + 1) begin
                pmax_a = 0;
                psum_phi = 0;
                for (j = 0; j < psize && (k * psize + j) < 16; j = j + 1) begin
                    if ($signed(psi_re_flat[(k * psize + j)*16 +: 16]) > $signed(pmax_a))
                        pmax_a = psi_re_flat[(k * psize + j)*16 +: 16];
                    psum_phi = psum_phi + psi_im_flat[(k * psize + j)*16 +: 16];
                end
                wpool_re[k] = pmax_a;
                wpool_im[k] = psum_phi / psize;
            end
        end
    end

    // ── 时序逻辑: 寄存器输出 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i < 16; i = i + 1) begin
                out_re_flat[i*16 +: 16] <= 0;
                out_im_flat[i*16 +: 16] <= 0;
            end
            op_done <= 0;
        end else if (op_valid) begin
            case (op_type)
                3'b000: begin
                    for (i = 0; i < 16; i = i + 1) begin
                        out_re_flat[i*16 +: 16] <= wconv_re[i][23:8];
                        out_im_flat[i*16 +: 16] <= wconv_im[i][23:8];
                    end
                    op_done <= 1;
                end
                3'b001: begin
                    for (i = 0; i < 16; i = i + 1) begin
                        out_re_flat[i*16 +: 16] <= watt_re[i][27:12];
                        out_im_flat[i*16 +: 16] <= watt_im[i][27:12];
                    end
                    op_done <= 1;
                end
                3'b010: begin
                    for (i = 0; i < 16; i = i + 1) begin
                        out_re_flat[i*16 +: 16] <= wpool_re[i];
                        out_im_flat[i*16 +: 16] <= wpool_im[i];
                    end
                    op_done <= 1;
                end
                default: op_done <= 0;
            endcase
        end else begin
            op_done <= 0;
        end
    end

endmodule