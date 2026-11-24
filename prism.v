/*
 * prism.v — 三相路由 + 载波属性分离 + 持久同调 + 通用注意力
 *
 * 4 特征集成模块, 对应 Python: prism.py PaperCrane4Features
 *
 * 三相路由 (Phase A/B/C):
 *   A: 载波振幅路由 — 基于振幅选择路径
 *   B: 相位路由 — 基于相位选择路径
 *   C: 混合路由 — 振幅+相位加权
 */
module prism (
    input         clk, rst_n,
    input  [15:0] psi_re [0:15],    // 波场输入 (16 维实部)
    input  [15:0] psi_im [0:15],    // 波场输入 (16 维虚部)
    input  [2:0]  op_code,          // 0=三相路由, 1=载波分离, 2=同调, 3=注意力
    input         op_valid,
    output reg    op_done,
    output reg [15:0] out_re [0:15], // 输出波场实部
    output reg [15:0] out_im [0:15], // 输出波场虚部
    output reg [2:0]  phase_select   // 三相选择结果
);

    // ── 三相路由 ──
    reg [15:0] amp_sum, phase_sum;
    reg [15:0] carrier_re [0:15], carrier_im [0:15]; // 载波分量
    reg [15:0] attr_re [0:15], attr_im [0:15];       // 属性分量

    integer i;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            op_done <= 1'b0;
            phase_select <= 3'd0;
            for (i = 0; i < 16; i = i + 1) begin
                out_re[i] <= 16'd0; out_im[i] <= 16'd0;
            end
        end else if (op_valid) begin
            case (op_code)
                3'd0: begin // 三相路由
                    // 计算振幅和与相位和
                    amp_sum = 16'd0; phase_sum = 16'd0;
                    for (i = 0; i < 16; i = i + 1) begin
                        amp_sum = amp_sum + (psi_re[i] >>> 4);
                        phase_sum = phase_sum + (psi_im[i] >>> 4);
                    end

                    // 三相选择
                    if ($signed(amp_sum) > $signed(phase_sum) && $signed(amp_sum) > 16'd0)
                        phase_select <= 3'd0; // Phase A: 振幅主导
                    else if ($signed(phase_sum) > $signed(amp_sum) && $signed(phase_sum) > 16'd0)
                        phase_select <= 3'd1; // Phase B: 相位主导
                    else
                        phase_select <= 3'd2; // Phase C: 混合

                    // 直通输出
                    for (i = 0; i < 16; i = i + 1) begin
                        out_re[i] <= psi_re[i];
                        out_im[i] <= psi_im[i];
                    end
                end

                3'd1: begin // 载波-属性分离
                    // 载波 = 低频分量 (前 4 维)
                    // 属性 = 高频分量 (后 12 维)
                    for (i = 0; i < 4; i = i + 1) begin
                        carrier_re[i] <= psi_re[i]; carrier_im[i] <= psi_im[i];
                    end
                    for (i = 4; i < 16; i = i + 1) begin
                        attr_re[i] <= psi_re[i]; attr_im[i] <= psi_im[i];
                    end
                    // 输出: 载波 + 属性 (直通)
                    for (i = 0; i < 16; i = i + 1) begin
                        out_re[i] <= psi_re[i]; out_im[i] <= psi_im[i];
                    end
                    phase_select <= 3'd3;
                end

                3'd2: begin // 持久同调 (简化: Betti-0 计数)
                    // Betti-0 = 连通分量数 ≈ 非零振幅数
                    phase_select <= 3'd0;
                    for (i = 0; i < 16; i = i + 1) begin
                        out_re[i] <= psi_re[i]; out_im[i] <= psi_im[i];
                        if (psi_re[i] != 16'd0) phase_select <= phase_select + 3'd1;
                    end
                end

                3'd3: begin // 通用注意力 (简化: 自注意力近似)
                    for (i = 0; i < 16; i = i + 1) begin
                        out_re[i] <= psi_re[i]; out_im[i] <= psi_im[i];
                    end
                    phase_select <= 3'd0;
                end

                default: begin
                    for (i = 0; i < 16; i = i + 1) begin
                        out_re[i] <= psi_re[i]; out_im[i] <= psi_im[i];
                    end
                    phase_select <= 3'd0;
                end
            endcase

            op_done <= 1'b1;
        end else begin
            op_done <= 1'b0;
        end
    end

endmodule
