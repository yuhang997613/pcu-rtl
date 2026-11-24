/*
 * qtm_core.v — PCU 量子隧穿核心 (4 CU + MoE 门控)
 *
 * 每个 PCU 包含:
 *   - 4 个 dewdrop CU (复数量子化运算单元)
 *   - MoE 门控选择 (2 路输出)
 *   - 可配置步数 (n_steps)
 *
 * 端口与原 grove.v 中 qtm_core 实例化完全匹配
 */
module qtm_core (
    input         clk, rst_n,
    input         start,
    input  [7:0]  n_steps,
    input  [3:0]  moe_gate_sel0,
    input  [3:0]  moe_gate_sel1,
    input  [5:0]  moe_cell_map0,
    input  [5:0]  moe_cell_map1,
    input  [15:0] cu_a_re    [0:3],
    input  [15:0] cu_a_im    [0:3],
    input  [15:0] cu_b_re    [0:3],
    input  [15:0] cu_b_im    [0:3],
    input  [2:0]  cu_op      [0:3],
    output reg [31:0] moe_phi_out0,
    output reg [31:0] moe_phi_out1,
    output reg        done,
    output [31:0]     debug
);

    // ── 4 个 CU 实例 ──
    reg         cu_vld    [0:3];
    wire [15:0] cu_out_re [0:3];
    wire [15:0] cu_out_im [0:3];
    wire        cu_rdy    [0:3];
    wire        cu_done   [0:3];

    genvar gi;
    generate
        for (gi = 0; gi < 4; gi = gi + 1) begin : gen_cu
            dewdrop u_cu (
                .clk(clk), .rst_n(rst_n),
                .a_re(cu_a_re[gi]), .a_im(cu_a_im[gi]),
                .b_re(cu_b_re[gi]), .b_im(cu_b_im[gi]),
                .op(cu_op[gi]), .vld(cu_vld[gi]),
                .rdy(cu_rdy[gi]),
                .out_re(cu_out_re[gi]), .out_im(cu_out_im[gi]),
                .done(cu_done[gi])
            );
        end
    endgenerate

    // ── 步进计数器 ──
    reg [7:0] step_cnt;
    reg       running;

    // ── MoE 门控选择 ──
    // gate_sel 选择哪个 CU 的输出作为 MoE 路由结果
    // cell_map 选择 CU 内的子单元映射
    always @(*) begin
        // MoE 输出 0: 选择 gate_sel0 指定的 CU
        case (moe_gate_sel0[1:0])
            2'd0: moe_phi_out0 = {cu_out_re[0], cu_out_im[0]};
            2'd1: moe_phi_out0 = {cu_out_re[1], cu_out_im[1]};
            2'd2: moe_phi_out0 = {cu_out_re[2], cu_out_im[2]};
            2'd3: moe_phi_out0 = {cu_out_re[3], cu_out_im[3]};
        endcase
        // MoE 输出 1: 选择 gate_sel1 指定的 CU
        case (moe_gate_sel1[1:0])
            2'd0: moe_phi_out1 = {cu_out_re[0], cu_out_im[0]};
            2'd1: moe_phi_out1 = {cu_out_re[1], cu_out_im[1]};
            2'd2: moe_phi_out1 = {cu_out_re[2], cu_out_im[2]};
            2'd3: moe_phi_out1 = {cu_out_re[3], cu_out_im[3]};
        endcase
    end

    // ── 执行控制 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            step_cnt <= 8'd0;
            running  <= 1'b0;
            done     <= 1'b0;
            cu_vld[0] <= 1'b0; cu_vld[1] <= 1'b0;
            cu_vld[2] <= 1'b0; cu_vld[3] <= 1'b0;
        end else begin
            done <= 1'b0;

            if (start && !running) begin
                running  <= 1'b1;
                step_cnt <= 8'd0;
            end

            if (running) begin
                // 每步启动所有 CU
                if (step_cnt < n_steps) begin
                    // 提供输入数据 (从输入端口)
                    cu_vld[0] <= 1'b1;
                    cu_vld[1] <= 1'b1;
                    cu_vld[2] <= 1'b1;
                    cu_vld[3] <= 1'b1;

                    // 等待所有 CU 完成
                    if (cu_done[0] && cu_done[1] && cu_done[2] && cu_done[3]) begin
                        step_cnt <= step_cnt + 8'd1;
                        cu_vld[0] <= 1'b0; cu_vld[1] <= 1'b0;
                        cu_vld[2] <= 1'b0; cu_vld[3] <= 1'b0;
                    end
                end else begin
                    running <= 1'b0;
                    done    <= 1'b1;
                end
            end
        end
    end

    // ── 调试输出 ──
    assign debug = {cu_out_re[0], cu_out_im[0]};

endmodule
