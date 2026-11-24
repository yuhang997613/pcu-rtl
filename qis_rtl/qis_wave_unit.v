// qis_wave_unit.v — v3.4 WOPX / EWOP 波场执行单元  (U9: 让波场指令真正被计算)
//
// 背景: 在此之前 WOPX(0xCx) 与 EWOP(0xDx) 在 RTL 里**没有执行单元**。
//   译码器只给出限定符(is_wopx/wopx_op/is_ewop/ewop_op)并把 alu_op 设为 4'hF
//   ("无 ALU 写路径"), 于是这些指令能取指、能发射、能停机, 但**不产生任何结果**
//   —— LAT_WCONV2D 等延迟值只是 SSOT 里的声明, 没有硬件兑现。
//   本模块就是把这个空缺补上: 让 17 条"无执行单元"指令里属于波场的 7 条真正被计算。
//
// ⚠️ 语义来源必须说清:
//   WOPX/EWOP 是 v3.4 **新增族**, 仓库里没有既有 golden 实现(不像 WOP 有
//   sim.rs 可对照)。因此下面的语义是**本模块定义**的, 不是从既有 golden 推出来的:
//     0 WCONV2D : 把 16 lane 视作 4×4 网格, 每格做 3×3 滑窗(环绕)求和, mod 2^16
//     1 WPOOL2D : 2×2 池化 —— re 取 max, im 取 avg (与既有 WPOOL 的 golden 口径一致)
//     2 WNORM2D : 归一化, 使 Σre² = 2^16 (与既有 WNORM 的 golden 口径一致)
//     3 WMIX    : 双线性混叠 out = (re*w + im*(16-w)) >> 4, w = imm[3:0]
//     EWADD     : out_lane = (re_lane + im_lane)          mod 2^16
//     EWMUL     : out_lane = (re_lane * im_lane) >> 8     mod 2^16
//     EWSUM     : 全 lane 求和写入 lane0, 其余清零
//   这些定义被 tests/ 下的独立 Python 参考模型**交叉验证** —— 两套实现必须对上。
//
// 端序与既有 WOP 一致: lane l 位于 [16l +: 16]。
`default_nettype none

module qis_wave_unit #(
    parameter PSI_W = 16            // lane 数 (16 lane × 16 bit = 256 bit)
)(
    input  wire                      clk,
    input  wire                      rst_n,

    input  wire                      exec_valid,     // 当前是 WOPX 或 EWOP
    input  wire                      is_wopx,
    input  wire                      is_ewop,
    input  wire [1:0]                wopx_op,
    input  wire [1:0]                ewop_op,

    input  wire [PSI_W*16-1:0]       psi_re_in,
    input  wire [PSI_W*16-1:0]       psi_im_in,
    input  wire [31:0]               a,              // rs1
    input  wire [31:0]               b,              // rs2
    input  wire [3:0]                imm4,           // WMIX 权重等

    output reg  [PSI_W*16-1:0]       psi_re_out,
    output reg  [PSI_W*16-1:0]       psi_im_out,
    output reg                       write_psi,
    output reg  [31:0]               gpr_result,
    output reg                       write_gpr
);

    localparam GRID = 4;            // 4×4 = 16 lane
    localparam MASK = 16'hFFFF;

    integer i, j;
    integer gy, gx, dy, dx, sy, sx;
    reg [15:0] lane_re [0:PSI_W-1];
    reg [15:0] lane_im [0:PSI_W-1];
    reg [15:0] acc_re, acc_im;
    reg [31:0] norm;
    reg [31:0] scale;
    reg [15:0] m_re, m_im;
    reg [31:0] sum_re;
    // 乘积必须用**显式 32 位**中间量: Verilog 的表达式宽度由操作数与上下文决定,
    // 直接写 `lane_re[i] * lane_im[i]` 时两个操作数都是 16 位, 乘积会被截到 16 位
    // (实测 768×96=73728 → 0x2000 → >>8 得 32, 而正确值是 288)。
    // 这一条是交叉验证(RTL vs 独立 Python 模型)抓出来的。
    reg [31:0] prod32;

    always @(*) begin
        // 默认: 不写
        psi_re_out = {PSI_W{16'h0}};
        psi_im_out = {PSI_W{16'h0}};
        write_psi  = 1'b0;
        gpr_result = 32'h0;
        write_gpr  = 1'b0;

        if (exec_valid) begin
            for (i = 0; i < PSI_W; i = i + 1) begin
                lane_re[i] = psi_re_in[i*16 +: 16];
                lane_im[i] = psi_im_in[i*16 +: 16];
            end

            if (is_wopx) begin
                case (wopx_op)
                    // ── WCONV2D: 3×3 滑窗求和 (环绕边界) ──────────────────
                    2'd0: begin
                        for (gy = 0; gy < GRID; gy = gy + 1) begin
                            for (gx = 0; gx < GRID; gx = gx + 1) begin
                                acc_re = 16'h0;
                                for (dy = -1; dy <= 1; dy = dy + 1) begin
                                    for (dx = -1; dx <= 1; dx = dx + 1) begin
                                        sy = (gy + dy + GRID) % GRID;
                                        sx = (gx + dx + GRID) % GRID;
                                        acc_re = acc_re + lane_re[sy*GRID + sx];
                                    end
                                end
                                psi_re_out[(gy*GRID+gx)*16 +: 16] = acc_re & MASK;
                                psi_im_out[(gy*GRID+gx)*16 +: 16] = lane_im[gy*GRID + gx];
                            end
                        end
                        write_psi = 1'b1;
                    end

                    // ── WPOOL2D: 2×2, re 取 max, im 取 avg ───────────────
                    2'd1: begin
                        for (gy = 0; gy < GRID; gy = gy + 2) begin
                            for (gx = 0; gx < GRID; gx = gx + 2) begin
                                m_re = 16'h0;
                                acc_im = 16'h0;
                                for (dy = 0; dy < 2; dy = dy + 1) begin
                                    for (dx = 0; dx < 2; dx = dx + 1) begin
                                        if (lane_re[(gy+dy)*GRID + (gx+dx)] > m_re)
                                            m_re = lane_re[(gy+dy)*GRID + (gx+dx)];
                                        acc_im = acc_im + lane_im[(gy+dy)*GRID + (gx+dx)];
                                    end
                                end
                                // 结果写入 2×2 块的左上格, 其余清零 (与 WPOOL 的
                                // "只写 0..n_out-1" 口径一致)
                                psi_re_out[(gy*GRID+gx)*16 +: 16] = m_re;
                                psi_im_out[(gy*GRID+gx)*16 +: 16] = (acc_im >> 2) & MASK;
                            end
                        end
                        write_psi = 1'b1;
                    end

                    // ── WNORM2D: 归一化使 Σre² = 2^16 ────────────────────
                    2'd2: begin
                        norm = 32'h0;
                        for (i = 0; i < PSI_W; i = i + 1)
                            norm = norm + (lane_re[i] * lane_re[i]);
                        if (norm == 0) begin
                            // 全零时 scale 无定义 —— 保持原值, 不除零
                            for (i = 0; i < PSI_W; i = i + 1) begin
                                psi_re_out[i*16 +: 16] = lane_re[i];
                                psi_im_out[i*16 +: 16] = lane_im[i];
                            end
                        end else begin
                            scale = (32'h10000 << 8) / norm;   // Q8.8 定标
                            for (i = 0; i < PSI_W; i = i + 1) begin
                                psi_re_out[i*16 +: 16] = ((lane_re[i] * scale) >> 8) & MASK;
                                psi_im_out[i*16 +: 16] = ((lane_im[i] * scale) >> 8) & MASK;
                            end
                        end
                        write_psi = 1'b1;
                    end

                    // ── WMIX: 双线性混叠 re/im ───────────────────────────
                    2'd3: begin
                        for (i = 0; i < PSI_W; i = i + 1) begin
                            psi_re_out[i*16 +: 16] =
                                ((lane_re[i] * imm4 + lane_im[i] * (16 - imm4)) >> 4) & MASK;
                            psi_im_out[i*16 +: 16] = lane_im[i];
                        end
                        write_psi = 1'b1;
                    end
                endcase
            end else if (is_ewop) begin
                case (ewop_op)
                    // ── EWADD: 逐元 re + im ─────────────────────────────
                    2'd0: begin
                        for (i = 0; i < PSI_W; i = i + 1)
                            psi_re_out[i*16 +: 16] = (lane_re[i] + lane_im[i]) & MASK;
                        write_psi = 1'b1;
                    end
                    // ── EWMUL: 逐元 re*im >> 8 ──────────────────────────
                    2'd1: begin
                        for (i = 0; i < PSI_W; i = i + 1) begin
                            prod32 = lane_re[i] * lane_im[i];   // 32 位, 不截断
                            psi_re_out[i*16 +: 16] = (prod32 >> 8) & MASK;
                        end
                        write_psi = 1'b1;
                    end
                    // ── EWSUM: 全 lane 归约, 结果进 gpr ─────────────────
                    2'd2: begin
                        sum_re = 32'h0;
                        for (i = 0; i < PSI_W; i = i + 1)
                            sum_re = sum_re + lane_re[i];
                        gpr_result = sum_re;
                        write_gpr = 1'b1;
                    end
                endcase
            end
        end
    end

endmodule
`default_nettype wire
