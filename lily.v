/*
 * cru_watt.v — WATT 专用注意力加速器 (v2: 修复版)
 * 复域自注意力: QK^T -> Softmax -> V 加权
 * 4x4 核心分 4 拍执行
 */
module lily (
    input clk, rst_n,
    input  [15:0] psi_re [0:15],   // 16 维波场输入
    input  [15:0] psi_im [0:15],
    input         valid,
    output        done,
    output reg [15:0] out_re [0:15],   // 16 维注意力输出
    output reg [15:0] out_im [0:15]
);

    // ── 4×4 波场注意力核心 ──
    // Phase 0: QK^T 复数点积 (4x4)
    // Phase 1: Softmax (行归一化)
    // Phase 2: V 加权求和
    // Phase 3: 输出

    // QK^T 矩阵 (实数, 因为 Re(psi[i]*conj(psi[j])) 是实数)
    reg [15:0] qk_score [0:3][0:3];
    reg [15:0] attn_w   [0:3][0:3];    // Softmax 后的注意力权重
    reg [31:0] acc_re [0:3];           // 累加实部
    reg [31:0] acc_im [0:3];           // 累加虚部
    reg [31:0] row_sum [0:3];          // 行求和 (用于 Softmax 归一化)
    // 组合逻辑信号
    reg [31:0] row_sum_comb [0:3];
    reg [15:0] attn_w_comb  [0:3][0:3];
    reg [31:0] acc_re_comb  [0:3];
    reg [31:0] acc_im_comb  [0:3];

    integer i, j, k;
    reg [2:0] ph;

    assign done = (ph == 3);  // 完成脉冲

    // ── 组合逻辑: 累加计算 (阻塞赋值) ──
    always @(*) begin
        for (i = 0; i < 4; i = i + 1) begin
            row_sum_comb[i] = 32'd0;
            acc_re_comb[i]  = 32'd0;
            acc_im_comb[i]  = 32'd0;
            for (j = 0; j < 4; j = j + 1)
                attn_w_comb[i][j] = 16'd0;
        end
        // Softmax 行求和
        for (i = 0; i < 4; i = i + 1) begin
            for (j = 0; j < 4; j = j + 1) begin
                if ($signed(qk_score[i][j]) > 0)
                    row_sum_comb[i] = row_sum_comb[i] + {{16{qk_score[i][j][15]}}, qk_score[i][j]};
            end
        end
        // 注意力权重 + V 加权求和
        for (k = 0; k < 4; k = k + 1) begin
            for (j = 0; j < 4; j = j + 1) begin
                if ($signed(qk_score[k][j]) > 0 && row_sum[k] > 0)
                    attn_w_comb[k][j] = (qk_score[k][j] << 8) / row_sum[k][15:0];
                acc_re_comb[k] = acc_re_comb[k] + $signed(attn_w_comb[k][j]) * $signed(psi_re[j]);
                acc_im_comb[k] = acc_im_comb[k] + $signed(attn_w_comb[k][j]) * $signed(psi_im[j]);
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ph <= 0;
            for (i = 0; i < 4; i = i + 1) begin
                acc_re[i] <= 0;
                acc_im[i] <= 0;
                row_sum[i] <= 0;
            end
        end else begin
            case (ph)
            0: if (valid) begin
                // QK^T: score[i][j] = Re(psi[i] * conj(psi[j]))
                //                   = psi_re[i]*psi_re[j] + psi_im[i]*psi_im[j]
                // 注意: 复数 QK^T 不是对称矩阵, 必须逐元素计算
                for (i = 0; i < 4; i = i + 1)
                    for (j = 0; j < 4; j = j + 1) begin
                        qk_score[i][j] <= ($signed(psi_re[i]) * $signed(psi_re[j])
                                         + $signed(psi_im[i]) * $signed(psi_im[j])) >>> 8;
                    end
                ph <= 1;
            end

            1: begin  // Softmax: 行归一化 — 锁存组合逻辑结果
                for (i = 0; i < 4; i = i + 1)
                    row_sum[i] <= row_sum_comb[i];
                ph <= 2;
            end

            2: begin  // 归一化 + V 加权求和 — 锁存组合逻辑结果
                for (k = 0; k < 4; k = k + 1) begin
                    for (j = 0; j < 4; j = j + 1)
                        attn_w[k][j] <= attn_w_comb[k][j];
                    acc_re[k] <= acc_re_comb[k];
                    acc_im[k] <= acc_im_comb[k];
                end
                ph <= 3;
            end

            3: begin  // 输出
                for (i = 0; i < 4; i = i + 1) begin
                    out_re[i] <= acc_re[i] >>> 8;
                    out_im[i] <= acc_im[i] >>> 8;
                end
                ph <= 0;
            end
            endcase
        end
    end

endmodule
