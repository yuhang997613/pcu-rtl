`timescale 1ns/1ps
// moe_router.v — Wave-MoE 波场神经网络路由引擎
// 对应Python模块: wave_moe_router.py
//
// 功能:
//   1. MRT: 波场特征 → Top-K专家激活 (Gate Network)
//   2. MSP: 熵驱动算力分片 (粒度: 4/16/64 PCU)
//   3. MQX: 动态量子精度切换 (8/16/32/64 bit)
//   4. MCL: 集群拆分/合并决策
//
// 输入:
//   psi_in[63:0]   — 波场特征向量 (16维 × 4bit per complex)
//   entropy[7:0]   — 波场熵 H ∈ [0,255] → [0,1]
//   op_code[1:0]   — M-OP操作码: 0=MRT, 1=MSP, 2=MQX, 3=MCL
//
// 输出:
//   expert_id[2:0]  — 激活专家ID
//   expert_weight[7:0] — 专家权重
//   partition_count[7:0] — 分片数
//   quant_bits[2:0] — 量化位宽
//   cluster_action[1:0] — 0=维持, 1=合并, 2=拆分
module moe_router (
    input         clk, rst_n,
    input  [63:0] psi_in,         // 16维复波场
    input  [7:0]  entropy,        // H_total 0-255
    input  [1:0]  op_code,        // M-OP
    input         op_valid,
    output reg [2:0] expert_id,
    output reg [7:0] expert_weight,
    output reg [7:0] partition_count,
    output reg [2:0] quant_bits,
    output reg [1:0] cluster_action,
    output reg       done,
    output reg [7:0] debug
);
    // ── Gate Network 权重 (硬件固化: 8专家 × 32维) ──
    reg [7:0] W_gate [0:7][0:31]; // 8-bit定点权重
    reg [7:0] gate_scores [0:7];
    reg [15:0] gate_scores_comb [0:7];
    reg [7:0] top_scores [0:1];
    reg [2:0] top_ids [0:1];
    reg [7:0] top_scores_comb [0:1];
    reg [2:0] top_ids_comb [0:1];
    reg [1:0] pipeline;
    reg [3:0] idx;

    // ── 初始化权重 ──
    integer i, j, gi, gj;
    initial begin
        for (i = 0; i < 8; i = i + 1) begin
            for (j = 0; j < 32; j = j + 1) begin
                W_gate[i][j] = (i * 32 + j + 8'h40) & 8'h7F;
            end
        end
    end

    // ── 组合逻辑: Gate Network 点积计算 ──
    always @(*) begin
        for (gi = 0; gi < 8; gi = gi + 1) begin
            gate_scores_comb[gi] = 16'sd0;
            for (gj = 0; gj < 4; gj = gj + 1) begin
                gate_scores_comb[gi] = gate_scores_comb[gi] +
                    (($signed(W_gate[gi][gj]) * $signed(psi_in[gj*8+:8])) >>> 6);
            end
        end
    end

    // ── 组合逻辑: Top-K 选择 ──
    always @(*) begin
        top_ids_comb[0]    = 3'd0; top_scores_comb[0] = 8'd0;
        top_ids_comb[1]    = 3'd0; top_scores_comb[1] = 8'd0;
        for (i = 0; i < 8; i = i + 1) begin
            if (gate_scores[i] > top_scores_comb[0]) begin
                top_ids_comb[1]    = top_ids_comb[0];
                top_scores_comb[1] = top_scores_comb[0];
                top_ids_comb[0]    = i[2:0];
                top_scores_comb[0] = gate_scores[i];
            end else if (gate_scores[i] > top_scores_comb[1]) begin
                top_ids_comb[1]    = i[2:0];
                top_scores_comb[1] = gate_scores[i];
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            expert_id   <= 0; expert_weight <= 0;
            partition_count <= 8'd4; quant_bits <= 3'd4;
            cluster_action <= 2'd0; done <= 0; debug <= 0;
            pipeline <= 0; idx <= 0;
            for (i = 0; i < 8; i = i + 1) gate_scores[i] <= 0;
            for (i = 0; i < 2; i = i + 1) begin
                top_scores[i] <= 0; top_ids[i] <= 0;
            end
        end else begin
            done <= 0;
            case (pipeline)
                // Stage 0: 等待指令
                0: begin
                    if (op_valid) begin
                        // ── MRT: 计算Gate Network分数 ──
                        if (op_code == 2'd0) begin
                            for (i = 0; i < 8; i = i + 1) begin
                                gate_scores[i] <= gate_scores_comb[i][7:0];
                            end
                            pipeline <= 1; idx <= 0; debug <= 16;
                        end
                        // ── MSP: 熵→分片数映射 ──
                        else if (op_code == 2'd1) begin
                            if (entropy > 8'd192)      partition_count <= 8'd64;
                            else if (entropy > 8'd128) partition_count <= 8'd32;
                            else if (entropy > 8'd64)  partition_count <= 8'd16;
                            else                       partition_count <= 8'd4;
                            done <= 1; pipeline <= 0; debug <= 32;
                        end
                        // ── MQX: 熵→精度映射 ──
                        else if (op_code == 2'd2) begin
                            if (entropy > 8'd192)      quant_bits <= 3'd6;
                            else if (entropy > 8'd128) quant_bits <= 3'd5;
                            else if (entropy > 8'd64)  quant_bits <= 3'd4;
                            else                       quant_bits <= 3'd3;
                            done <= 1; pipeline <= 0; debug <= 48;
                        end
                        // ── MCL: 负载→集群决策 ──
                        else if (op_code == 2'd3) begin
                            if (entropy > 8'd192)      cluster_action <= 2'd1;
                            else if (entropy < 8'd64)  cluster_action <= 2'd2;
                            else                       cluster_action <= 2'd0;
                            done <= 1; pipeline <= 0; debug <= 64;
                        end
                    end
                end
                // Stage 1: MRT — Top-K选择 (组合逻辑 + 寄存器锁存)
                1: begin
                    // Top-K: 锁存组合逻辑结果
                    top_ids[0]    <= top_ids_comb[0];
                    top_scores[0] <= top_scores_comb[0];
                    top_ids[1]    <= top_ids_comb[1];
                    top_scores[1] <= top_scores_comb[1];
                    pipeline <= 2; debug <= 32;
                end
                // Stage 2: 输出归一化
                2: begin
                    expert_id <= top_ids[0];
                    expert_weight <= top_scores[0];
                    done <= 1;
                    pipeline <= 0; debug <= 48;
                end
            endcase
        end
    end
endmodule