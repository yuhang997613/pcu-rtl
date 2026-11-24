/*
 * stream.v — 波场运算 RTL (v3: 流水线修复)
 * WCONV: 波场干涉卷积 (16 周期逐 k 计算)
 * WATT:  复域自注意力 (16 周期逐 k 计算, 打破 16x16 组合路径)
 * WPOOL: 波场频域池化 (组合/轻量)
 *
 * 修复: 原 WATT/WCONV 为纯组合 16x16 嵌套乘法, 关键路径过长。
 *      现改为每周期计算一个输出元素 k, 共 16 周期, 显著缩短关键路径。
 */

module stream (
    input clk, rst_n,
    input [2:0]  op_type,
    input        op_valid,
    output reg   op_done,
    input  [15:0] psi_re  [0:15],
    input  [15:0] psi_im  [0:15],
    output reg [15:0] out_re[0:15],
    output reg [15:0] out_im[0:15],
    input  [3:0]  kernel_size,
    input  [3:0]  head_dim,
    input  [3:0]  pool_size
);

    integer i;

    // 输入锁存 (保证计算期间输入稳定)
    reg [15:0] lat_re [0:15];
    reg [15:0] lat_im [0:15];
    reg [3:0]  lat_kernel_size;
    reg [3:0]  lat_pool_size;
    reg [2:0]  lat_op_type;

    // 2026-08: op_valid 上升沿检测, 防芯片撤销同拍的误重触发
    reg op_valid_d;

    // 流水线状态
    localparam ST_IDLE   = 3'd0;
    localparam ST_WCONV  = 3'd1;
    localparam ST_WATT   = 3'd2;
    localparam ST_WPOOL  = 3'd3;
    localparam ST_DONE   = 3'd4;

    reg [2:0] state;
    reg [3:0] k_cnt;

    // 当前 k 的组合计算结果
    reg signed [31:0] wconv_re_k, wconv_im_k;
    reg signed [31:0] watt_re_k, watt_im_k;
    reg signed [15:0] wpool_re_k, wpool_im_k;

    // WPOOL 辅助
    reg signed [15:0] pmax_a;
    reg signed [15:0] psum_phi;
    reg [3:0]  psize;
    reg [3:0]  pool_base;

    integer j;

    // ── 组合逻辑: 计算当前 k_cnt 对应的一个输出元素 ──
    always @(*) begin
        wconv_re_k = 32'sd0;
        wconv_im_k = 32'sd0;
        for (j = 0; j < 16; j = j + 1) begin
            if (j < lat_kernel_size && (k_cnt + j) < 16) begin
                wconv_re_k = wconv_re_k
                    + $signed(lat_re[j]) * $signed(lat_re[k_cnt+j])
                    + $signed(lat_im[j]) * $signed(lat_im[k_cnt+j]);
                wconv_im_k = wconv_im_k
                    + $signed(lat_im[j]) * $signed(lat_re[k_cnt+j])
                    - $signed(lat_re[j]) * $signed(lat_im[k_cnt+j]);
            end
        end
    end

    always @(*) begin
        watt_re_k = 32'sd0;
        watt_im_k = 32'sd0;
        for (j = 0; j < 16; j = j + 1) begin
            // score = Re(psi[k] * conj(psi[j]))
            // 加权求和: out[k] += score * psi[j]
            watt_re_k = watt_re_k
                + ($signed(lat_re[k_cnt]) * $signed(lat_re[j])
                   + $signed(lat_im[k_cnt]) * $signed(lat_im[j]))
                  * $signed(lat_re[j]);
            watt_im_k = watt_im_k
                + ($signed(lat_re[k_cnt]) * $signed(lat_re[j])
                   + $signed(lat_im[k_cnt]) * $signed(lat_im[j]))
                  * $signed(lat_im[j]);
        end
    end

    always @(*) begin
        wpool_re_k = 16'sd0;
        wpool_im_k = 16'sd0;
        if (lat_pool_size == 0) begin
            wpool_re_k = $signed(lat_re[k_cnt]);
            wpool_im_k = $signed(lat_im[k_cnt]);
        end else begin
            psize = lat_pool_size;
            pool_base = k_cnt * psize;
            pmax_a = 16'sd0;
            psum_phi = 16'sd0;
            for (j = 0; j < 16; j = j + 1) begin
                if (j < psize && (pool_base + j) < 16) begin
                    if ($signed(lat_re[pool_base + j]) > $signed(pmax_a))
                        pmax_a = lat_re[pool_base + j];
                    psum_phi = psum_phi + lat_im[pool_base + j];
                end
            end
            wpool_re_k = pmax_a;
            if (psize > 0)
                wpool_im_k = psum_phi / $signed({12'd0, psize});
        end
    end

    // ── 时序逻辑: 状态机 + 输出锁存 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= ST_IDLE;
            k_cnt <= 4'd0;
            op_done <= 1'b0;
            for (i = 0; i < 16; i = i + 1) begin
                out_re[i] <= 16'd0;
                out_im[i] <= 16'd0;
                lat_re[i] <= 16'd0;
                lat_im[i] <= 16'd0;
            end
            lat_kernel_size <= 4'd0;
            lat_pool_size   <= 4'd0;
            lat_op_type     <= 3'd0;
        end else begin
            op_done <= 1'b0;
            op_valid_d <= op_valid;

            case (state)
                ST_IDLE: begin
                    k_cnt <= 4'd0;
                    if (op_valid && !op_valid_d) begin  // 上升沿触发, 防重触发
                        // 锁存输入
                        for (i = 0; i < 16; i = i + 1) begin
                            lat_re[i] <= psi_re[i];
                            lat_im[i] <= psi_im[i];
                        end
                        lat_kernel_size <= kernel_size;
                        lat_pool_size   <= pool_size;
                        lat_op_type     <= op_type;

                        case (op_type)
                            3'b000: state <= ST_WCONV;
                            3'b001: state <= ST_WATT;
                            3'b010: state <= ST_WPOOL;
                            default: state <= ST_DONE;
                        endcase
                    end
                end

                ST_WCONV: begin
                    out_re[k_cnt] <= wconv_re_k[23:8];
                    out_im[k_cnt] <= wconv_im_k[23:8];
                    if (k_cnt == 4'd15) begin
                        state <= ST_DONE;
                    end else begin
                        k_cnt <= k_cnt + 1'b1;
                    end
                end

                ST_WATT: begin
                    out_re[k_cnt] <= watt_re_k[27:12];
                    out_im[k_cnt] <= watt_im_k[27:12];
                    if (k_cnt == 4'd15) begin
                        state <= ST_DONE;
                    end else begin
                        k_cnt <= k_cnt + 1'b1;
                    end
                end

                ST_WPOOL: begin
                    out_re[k_cnt] <= wpool_re_k;
                    out_im[k_cnt] <= wpool_im_k;
                    if (k_cnt == 4'd15) begin
                        state <= ST_DONE;
                    end else begin
                        k_cnt <= k_cnt + 1'b1;
                    end
                end

                ST_DONE: begin
                    op_done <= 1'b1;
                    state   <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
