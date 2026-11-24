/*
 * fan.v — DeepSeekGate MoE 路由器 (Verilog 实现)
 *
 * 知识注意力门控: 基于 WATT 波场的 MoE 专家选择
 * 8 专家 × 32 维权重, Top-1 路由
 *
 * 对应 Python: fan.py DeepSeekGateWATT
 */
module fan (
    input         clk, rst_n,
    input  [15:0] psi_re [0:15],    // 波场输入 (16 维实部)
    input  [15:0] psi_im [0:15],    // 波场输入 (16 维虚部)
    input  [2:0]  op_code,          // 操作码
    input         op_valid,
    output reg    op_done,
    output reg [2:0]  expert_id,    // 选中的专家 ID
    output reg [15:0] expert_score, // 专家得分
    output reg [15:0] freq_out      // 输出频率约束
);

    // ── 8 专家 × 16 维门控权重 (实部, 简化) ──
    reg [15:0] W_gate [0:7][0:15];
    reg [31:0] gate_scores [0:7];
    reg [15:0] best_score;
    reg [2:0]  best_id;

    integer i, j;

    initial begin
        for (i = 0; i < 8; i = i + 1)
            for (j = 0; j < 16; j = j + 1)
                W_gate[i][j] = 16'd0;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            op_done <= 1'b0;
            expert_id <= 3'd0;
            expert_score <= 16'd0;
            freq_out <= 16'd0;
        end else if (op_valid) begin
            // 计算 8 个专家的门控得分
            for (i = 0; i < 8; i = i + 1) begin
                gate_scores[i] = 32'd0;
                for (j = 0; j < 16; j = j + 1) begin
                    gate_scores[i] = gate_scores[i]
                        + $signed(psi_re[j]) * $signed(W_gate[i][j]);
                end
            end

            // Top-1 选择
            best_score = gate_scores[0][15:0];
            best_id = 3'd0;
            for (i = 1; i < 8; i = i + 1) begin
                if ($signed(gate_scores[i]) > $signed({16'd0, best_score})) begin
                    best_score = gate_scores[i][15:0];
                    best_id = i[2:0];
                end
            end

            expert_id <= best_id;
            expert_score <= best_score;

            // 频率约束: 从波场范数推导
            freq_out <= best_score + 16'd50;

            op_done <= 1'b1;
        end else begin
            op_done <= 1'b0;
        end
    end

endmodule
