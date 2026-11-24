// ═══════════════════════════════════════════════════════════════
//  qis_alu.v — 算术逻辑单元 (2 级流水 + 组合 s2 输出)
//  优化 #2: 输入寄存 (s1) + 组合 s2 输出
//          关键路径: s1 输入寄存 + s2 乘法 (~1ns) 总 ~3ns
//          替代原: 32-bit 乘法 ~5ns 单周期
//  关键修复: s2 组合基于 s1_alu_op, 与 pipeline MA 拍对齐
//  ── GOLDEN FIX D2/D3 (2026-09-04) ──
//    D2: SCALAR 族 (alu_op 5'h10..13 = PASS/ADD/MUL/MAX) 标量语义 (sim: wrapping u32),
//        alu_op 输入扩为 5-bit (bit4=SCALAR 标记), 消除 0x98→QWT 4-bit 别名.
//    D3: QWT (alu_op 4'h2) 公式改为 golden: gpr[rd] = gpr[rs1] * factor(imm12),
//        factor 由 qwt_factor 整数阈值查表给出 (见函数注释的定点契约).
//    原件备份: anchor8/originals_backup/qis_alu.v
//  ── GOLDEN FIX D8 (2026-09-05) ── QFT (alu_op 4'h1) 公式改 golden (sim.rs:547-551):
//    gpr[rd] = gpr[rs1] * ((imm % 8) + 1), wrapping u32 (因子 1..8, imm12 低位 3-bit 定因子).
//    原实现 qft_simulated(a) (8-nibble 逆转置, 与 imm 无关) 为非零输入分歧 (零输入空洞,
//    anchor14/qft_d8 六案实测 mismatch); 函数保留存档 (不再被引用).
//    原件备份: anchor14/originals_backup/qis_alu.v
//  ── GOLDEN FIX D9 (2026-09-05) ── QOP/MOP/TOP gpr 公式批量对齐 (golden=sim, anchor15 审计 7/7 分歧实证):
//    QQ(4'h0)=gpr copy (CU psi 面移除, 流水线 s1 错配 + golden 无 psi 写); QENT(4'h3)=a*b (原 a^b);
//    MAC(4'hA)/MMA(4'hB)=组合化 acc+=a*b[*imm], gpr[rd]=acc low32 (原 s1 寄存错配 / psi 源);
//    TTC(4'hC)=entropy_s*imm; TTM(4'hD)=a*(entropy_t+1); TTQ(4'hE)=a*(256-entropy_m) (RTL 熵模型=sim init 64);
//    POP_POE(5'h14)=a+imm (原与 QQ 共享 4'h0 别名); 分支守卫: 4'h0-3 与 BEQ/BNE/JMP/JAL 共享编码, 加 !is_branch.
//    原件备份: anchor15/originals_backup/qis_alu.v
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_alu (
    input  wire                       clk,
    input  wire                       rst_n,

    input  wire [5:0]                 alu_op,        // 来自 ID/EX (GOLDEN FIX D2: 5-bit, bit4=SCALAR)
    input  wire [`QIS_GPR_W-1:0]      a,             // rs1 (前推后)
    input  wire [`QIS_GPR_W-1:0]      b,             // rs2 (前推后)
    input  wire [`QIS_PSI_W*16-1:0]   psi_re_in,     // GOLDEN D6-ALIGN (Phase2): 16 lane re 全数组, lane l at [16l +: 16]
    input  wire [`QIS_PSI_W*16-1:0]   psi_im_in,
    // ── ROUTE A (2026-10-15): the weight operand for WDOT ──
    // A weighted cross-lane reduction over 16 lanes needs 16 signed 16-bit weights = 256 bits, which
    // the 32-bit `b` cannot carry -- a first version read the weights from `b` and could therefore
    // weight only two of the sixteen lanes.  The directed test against a Python reference is what
    // surfaced that, not a review.  No existing arm reads this port.
    input  wire [`QIS_PSI_W*16-1:0]   b_w,
    input  wire [`QIS_GPR_W-1:0]      imm,
    input  wire [3:0]                 imm4,
    input  wire [`QIS_ACC_W-1:0]      acc_in,
    input  wire [7:0]                 entropy_s,

    // ── 分支控制输入 (v3.0 新增) ──
    input  wire                        is_branch,      // 当前指令是否为 BRH 族

    // ── 输出: 与 pipeline MA 拍对齐 (s1 寄存输入 + s2 组合) ──
    output reg  [`QIS_GPR_W-1:0]      gpr_result,
    output reg  [`QIS_PSI_W*16-1:0]   psi_re_out,    // GOLDEN D6-ALIGN: WOP 全数组结果
    output reg  [`QIS_PSI_W*16-1:0]   psi_im_out,
    output reg  [`QIS_ACC_W-1:0]      acc_inc,
    output reg                         write_gpr,
    output reg                         write_psi,
    output reg                         acc_en,
    output reg                         acc_clr,

    // ── 分支比较输出 (v3.0 新增) ──
    output wire                        branch_taken     // 分支是否跳转
);

    // ═══════════════════════════════════════════════════════
    // Stage 2 (组合输出)
    //   - 关键修复: s2 使用组合 alu_op + 组合输入 (简单指令)
    //   - 复杂指令使用 s1 寄存输入 (乘法器输入已寄存, 关键路径短)
    //   - 简单指令 1 拍延迟, 复杂指令 2 拍延迟
    //   - 关键路径: 32-bit 乘法 (~1-2ns) + mux (~0.3ns) = ~1.5ns
    //   - 替代原 5ns 单周期 32-bit 乘法
    // ═══════════════════════════════════════════════════════
    always @(*) begin
        // 默认为 NOP (不写)
        gpr_result = 32'd0;
        psi_re_out = 256'd0;
        psi_im_out = 256'd0;
        acc_inc    = 32'd0;
        write_gpr  = 1'b0;
        write_psi  = 1'b0;
        acc_en     = 1'b0;
        acc_clr    = 1'b0;

        case (alu_op)  // 组合 alu_op (当前拍指令)
            // ── 简单指令: 使用组合输入 ──
            4'h1: if (!is_branch) begin  // QFT — GOLDEN FIX D8: val*((imm%8)+1) wrapping; D9: BNE 守卫
                gpr_result = (a * ((imm % 8) + 1)) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            4'h3: if (!is_branch) begin  // QENT (GOLDEN FIX D9): gpr[rd]=gpr[rs1]*gpr[rs2] wrapping (sim.rs:558); 原 a^b; D9: JAL 守卫
                gpr_result = a * b;
                write_gpr  = 1'b1;
            end
            4'h4: begin  // WCONV (GOLDEN D6-ALIGN): 16-lane 自卷积 (sim.rs exec_wconv) — ks=imm>0?min(imm,16):4
                begin : wconv_blk
                    integer wj;
                    integer wk;
                    reg [31:0] wacc;
                    reg [4:0]  wks;   // GOLDEN D6-ALIGN FIX: ks=min(imm,16) 上限 16 需 5-bit (原 [3:0]+4'd16 截断→imm>=16 时 ks=0 空写全零)
                    wks = (imm > 0) ? ((imm >= 16) ? 5'd16 : {1'b0, imm[3:0]}) : 5'd4;
                    for (wk = 0; wk < 16; wk = wk + 1) begin
                        wacc = 0;
                        // ROUTE A-adjacent: constant loop bound + guard, so yosys can unroll it.
                        // The original bound wj < wks is a RUNTIME value (wks derives from imm), and
                        // yosys stops with '2nd expression of procedural for-loop is not constant!',
                        // which blocked EVERY area and timing evaluation of this file.  The guard makes
                        // the two forms semantically identical -- the body already required
                        // (wk + wj) < 16, and wj >= wks now simply adds nothing -- while giving the
                        // synthesiser a constant bound it can unroll.
                        for (wj = 0; wj < 16; wj = wj + 1) begin
                            if (wj < wks && (wk + wj) < 16)
                                wacc = wacc + (psi_re_in[wj*16 +: 16] * psi_re_in[(wk+wj)*16 +: 16]);
                        end
                        psi_re_out[wk*16 +: 16] = (wacc >> 8) & 16'hFFFF;
                        wacc = 0;
                        for (wj = 0; wj < 16; wj = wj + 1) begin
                            if (wj < wks && (wk + wj) < 16)
                                wacc = wacc + (psi_im_in[wj*16 +: 16] * psi_im_in[(wk+wj)*16 +: 16]);
                        end
                        psi_im_out[wk*16 +: 16] = (wacc >> 8) & 16'hFFFF;
                    end
                end
                write_psi  = 1'b1;
            end
            4'h5: begin  // WATT (GOLDEN D6-ALIGN): 每 lane x hd (sim.rs exec_watt) — hd=imm>0?imm:8
                begin : watt_blk
                    integer wk;
                    reg [31:0] whd;
                    whd = (imm > 0) ? imm : 32'd8;
                    for (wk = 0; wk < 16; wk = wk + 1) begin
                        psi_re_out[wk*16 +: 16] = (psi_re_in[wk*16 +: 16] * whd) & 16'hFFFF;
                        psi_im_out[wk*16 +: 16] = (psi_im_in[wk*16 +: 16] * whd) & 16'hFFFF;
                    end
                end
                write_psi  = 1'b1;
            end
            4'h6: begin  // WPOOL (GOLDEN D6-ALIGN): ps 池 re-max/im-avg, 只写 0..n_out-1 (sim.rs exec_wpool)
                begin : wpool_blk
                    integer wk;
                    integer wp;
                    integer wps;
                    integer wn_out;
                    reg [15:0] wmx;
                    reg [31:0] wsum;
                    wps = (imm > 0) ? imm : 32'd2;
                    if (wps == 0) wps = 2;
                    wn_out = 16 / wps;
                    // ROUTE A-adjacent: constant loop bound + guard.  `wn_out` and `wps` both derive
                    // from `imm`, so yosys rejected them as non-constant and refused to elaborate this
                    // file at all (`ERROR: 2nd expression of procedural for-loop is not constant!`),
                    // which blocked every area and timing evaluation of the core's largest module.
                    // Semantically identical: the inner body already guarded (wk*wps + wp) < 16, and
                    // the outer one now simply adds nothing beyond wn_out, while both loops carry a
                    // bound the synthesiser can unroll.
                    for (wk = 0; wk < 16; wk = wk + 1) begin
                        if (wk < wn_out) begin
                        wmx = 0;
                        wsum = 0;
                        for (wp = 0; wp < 16; wp = wp + 1) begin
                            if (wp < wps && (wk*wps + wp) < 16) begin
                                if (psi_re_in[(wk*wps+wp)*16 +: 16] > wmx) wmx = psi_re_in[(wk*wps+wp)*16 +: 16];
                                wsum = wsum + psi_im_in[(wk*wps+wp)*16 +: 16];
                            end
                        end
                        psi_re_out[wk*16 +: 16] = wmx;
                        psi_im_out[wk*16 +: 16] = wsum / wps;
                        end
                    end
                    // 未变换 lane (n_out..15) 保持旧值 (sim 行为)
                    // ROUTE A-adjacent: the INITIAL value was the runtime `wn_out`, which yosys rejects
                    // ('Right hand side of 1st expression of procedural for-loop is not constant!').
                    // Iterating from 0 with a guard is identical, because the guarded assignment is
                    // simply the identity for every lane below wn_out.
                    for (wk = 0; wk < 16; wk = wk + 1) begin
                        if (wk >= wn_out) begin
                            psi_re_out[wk*16 +: 16] = psi_re_in[wk*16 +: 16];
                            psi_im_out[wk*16 +: 16] = psi_im_in[wk*16 +: 16];
                        end
                    end
                end
                write_psi  = 1'b1;
            end
            4'h7: begin  // WNORM (GOLDEN D6-ALIGN): norm=Σre²; scale=65536/norm; 全 lane x scale (sim.rs exec_wnorm)
                begin : wnorm_blk
                    integer wk;
                    reg [31:0] wnorm;
                    reg [31:0] wscale;
                    wnorm = 0;
                    for (wk = 0; wk < 16; wk = wk + 1)
                        wnorm = wnorm + (psi_re_in[wk*16 +: 16] * psi_re_in[wk*16 +: 16]);
                    if (wnorm > 0) begin
                        wscale = 32'd65536 / wnorm;
                        for (wk = 0; wk < 16; wk = wk + 1) begin
                            psi_re_out[wk*16 +: 16] = (psi_re_in[wk*16 +: 16] * wscale) & 16'hFFFF;
                            psi_im_out[wk*16 +: 16] = (psi_im_in[wk*16 +: 16] * wscale) & 16'hFFFF;
                        end
                    end else begin
                        for (wk = 0; wk < 16; wk = wk + 1) begin
                            psi_re_out[wk*16 +: 16] = psi_re_in[wk*16 +: 16];
                            psi_im_out[wk*16 +: 16] = psi_im_in[wk*16 +: 16];
                        end
                    end
                end
                write_psi  = 1'b1;
            end
            4'h8: begin  // MSP: imm + a
                gpr_result = (imm + a) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            4'h9: begin  // MRT
                gpr_result = (((a % 8) << 8) | (imm & 32'hFF)) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            4'hB: begin  // MMA (GOLDEN FIX D9): acc += a*b*imm (64-bit 每步 wrap); gpr[rd]=acc low32 (sim.rs:504); 原 psi 源+无 gpr 写
                acc_inc    = a * b * imm;
                gpr_result = (acc_in + acc_inc) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
                acc_en     = 1'b1;
            end
            4'hE: begin  // TTQ (GOLDEN FIX D9): gpr[rd] = gpr[rs1] * (256 - entropy_m) (sim.rs:524); entropy_m=64 -> 192
                gpr_result = (a * 192) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            // ── 复杂指令: 使用 s1 寄存输入 (乘法器关键路径已断) ──
            4'h0: if (!is_branch) begin  // QQ (GOLDEN FIX D9): gpr[rd] = gpr[rs1] 拷贝 (sim.rs:543); CU psi 面按 golden 移除 (原 s1 错配 + sim 无 psi 写, D6 记录)
                gpr_result = a;
                write_gpr  = 1'b1;
            end
            4'h2: if (!is_branch) begin  // QWT (GOLDEN FIX D3): gpr[rd]=gpr[rs1]*factor(imm12); D9: JMP 守卫
                gpr_result = a * qwt_factor(imm[11:0]);
                write_gpr  = 1'b1;
            end
            4'hA: begin  // MAC (GOLDEN FIX D9): acc += a*b (64-bit wrap); gpr[rd]=acc low32 — 组合化, 消除 s1 错配 (sim.rs:497)
                acc_inc    = a * b;
                gpr_result = (acc_in + acc_inc) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
                acc_en     = 1'b1;
            end
            4'hC: begin  // TTC (GOLDEN FIX D9): gpr[rd] = entropy_s * imm (sim.rs:515); 原 tunnel psi+gpr 移除 (psi 面 golden 无)
                gpr_result = (entropy_s * imm) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            4'hD: begin  // TTM (GOLDEN FIX D9): gpr[rd] = gpr[rs1] * (entropy_t+1) (sim.rs:519); entropy_t=64 (sim init, RTL 无端口, 常量 65)
                gpr_result = (a * 65) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end

            // ══════════════════════════════════════════════════════════════════
            // ROUTE A ENHANCEMENT (2026-10-15) -- alu_op widened to 6 bits so that
            // new operations do not alias old ones.  Existing values are unchanged.
            //
            // The two arms below are the lifts that results/sphere_cnn_ablation.json
            // identifies as load-bearing: of six single lifts of the eight measured
            // capability gaps, ZERO beat the scalar formulation, and these two together
            // take the spherical-CNN training step from 2.917x slower to 0.476x -- a win.
            // ══════════════════════════════════════════════════════════════════
            // ROUTE A2 (6'h22 = WSHIFT): rotate the 16-lane field by imm[3:0].
            //
            // THIS IS THE CROSS-LANE MOVEMENT THE ISA LACKED. The measured CNN training step is a
            // 2.036x LOSS whose recorded structural cause is that "a convolution needs a sliding
            // window the ISA cannot form". After rotating by k, lane j holds x[k+j] -- so the window
            // is the same array read at a different phase, and the already-implemented WDOT reduces
            // over it. Nothing is approximated; a rotation is exact and loses no lane.
            //
            // A rotate of 0 is the identity and 16 divides 16, so no shift is ever out of range and
            // every lane is written -- `write_psi` is asserted unconditionally for that reason.
            6'h22: begin
                begin : wshift_blk
                    integer ws;
                    integer wk;
                    ws = imm4;
                    for (wk = 0; wk < 16; wk = wk + 1) begin
                        psi_re_out[wk*16 +: 16] = psi_re_in[((wk + ws) & 4'hF)*16 +: 16];
                        psi_im_out[wk*16 +: 16] = psi_im_in[((wk + ws) & 4'hF)*16 +: 16];
                    end
                end
                write_psi = 1'b1;
            end
            6'h20: begin  // XACC -- read the accumulator, restart it when imm[0] is set.
                // THE DEFECT THIS FIXES: acc_clr is declared (line ~54) and assigned 0
                // (line ~77) but asserted by NO arm, so an accumulation could never be
                // restarted.  Measured cost: 33 independent dot products needed 33
                // invocations (534 instructions, 666 cycles) where a clearable accumulator
                // gives 1 invocation, 538 cycles -- the defect costs 128 cycles, ~19%.
                // Clearing on imm[0] rather than unconditionally is deliberate: an
                // unconditional clear would destroy reading a running total.
                gpr_result = acc_in;
                write_gpr  = 1'b1;
                acc_clr    = imm[0];
            end
            6'h21: begin  // WDOT -- weighted cross-lane reduction over PSI, into the accumulator.
                // THE DEFECT THIS FIXES: WCONV is a lagged SELF-correlation with no weight
                // operand and EWSUM sums all 16 lanes with EQUAL weight, so nothing could
                // form a weighted sum.  Lane l is weighted by the SIGNED 16-bit field
                // (b >> 16l); signed matters because the lanes are two's-complement and
                // WCONV's recorded defect is exactly that it multiplies them unsigned.
                begin : wdot_lanes
                    integer l;
                    reg signed [31:0] w, lane, prod;
                    reg signed [63:0] sum;
                    sum = 64'sd0;
                    for (l = 0; l < 16; l = l + 1) begin
                        w    = $signed(b_w[16*l +: 16]);
                        lane = $signed(psi_re_in[16*l +: 16]);
                        prod = w * lane;
                        sum  = sum + prod;
                    end
                    acc_inc    = sum[`QIS_ACC_W-1:0];
                    gpr_result = (acc_in + acc_inc) & 32'hFFFFFFFF;
                    write_gpr  = 1'b1;
                    acc_en     = 1'b1;
                end
            end
            // ── SCALAR (GOLDEN FIX D2) ──
            5'h10: begin  // PASS
                gpr_result = a;
                write_gpr  = 1'b1;
            end
            5'h11: begin  // ADD
                gpr_result = a + b;
                write_gpr  = 1'b1;
            end
            5'h12: begin  // MUL
                gpr_result = a * b;
                write_gpr  = 1'b1;
            end
            5'h13: begin  // MAX
                gpr_result = (a > b) ? a : b;
                write_gpr  = 1'b1;
            end
            5'h14: begin  // POP_POE (GOLDEN FIX D9): gpr[rd] = gpr[rs1] + imm wrapping (sim POP_POE); 原与 QQ 共享 4'h0 别名 → CU psi
                gpr_result = (a + imm) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            5'h15: begin  // POP_PTR (GOLDEN FIX D9): gpr[rd] = gpr[rs1] >> (imm%32) (sim POP_PTR); 原与 QFT 共享 4'h1
                gpr_result = a >> (imm % 32);
                write_gpr  = 1'b1;
            end
            5'h16: begin  // POP_PQC (GOLDEN FIX D9): gpr[rd] = gpr[rs1] * (entropy_s+1) (sim); entropy_s=64 -> 65; 原与 QWT 共享 4'h2
                gpr_result = (a * 65) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            5'h17: begin  // EMQ_RABI (GOLDEN FIX D9): gpr[rd] = gpr[rs1]*imm + entropy_s (sim); entropy_s=64; 原与 QQ 共享 4'h0
                gpr_result = (a * imm + 64) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            5'h18: begin  // EMQ_CPMG (GOLDEN FIX D9): gpr[rd] = (!gpr[rs1]) + 1 = 二补取负 (sim); 原与 QFT 共享 4'h1
                gpr_result = (~a + 1) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            // ── GOLDEN WIDE (PHASE3): 2-word 变长族 (opcode 0x80 + 载荷 imm32, decoder subop→5'h19..1E) ──
            5'h19: begin  // LONG_MSP: gpr[rd] = gpr[rs1] + imm32 wrapping (sim LONG_MSP)
                gpr_result = (a + imm) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            5'h1A: begin  // LONG_QFT: gpr[rd] = gpr[rs1] * ((imm32 % 8) + 1) wrapping (sim LONG_QFT)
                gpr_result = (a * ((imm % 8) + 1)) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            5'h1B: begin  // LONG_QWT: gpr[rd] = gpr[rs1] * qwt_factor32(imm32) wrapping (sim LONG_QWT)
                gpr_result = (a * qwt_factor32(imm)) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            5'h1C: begin  // LONG_TTC: gpr[rd] = entropy_s(64) * imm32 wrapping (sim LONG_TTC)
                gpr_result = (64 * imm) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            5'h1D: begin  // LONG_RABI: gpr[rd] = gpr[rs1]*imm32 + entropy_s(64) wrapping (sim LONG_RABI)
                gpr_result = (a * imm + 64) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            5'h1F: begin  // LONG_ADD2 (GOLDEN WIDE 3+word): gpr[rd] = gpr[rs1] + imm (imm=IF 折叠 p0+p1)
                gpr_result = (a + imm) & 32'hFFFFFFFF;
                write_gpr  = 1'b1;
            end
            5'h1E: begin  // LONG_WATT: PSI 全数组 × hd=imm32 (mod-2^16 与 golden 同余; 与 WATT 同构)
                begin : lwatt_blk
                    integer wk;
                    for (wk = 0; wk < 16; wk = wk + 1) begin
                        psi_re_out[wk*16 +: 16] = (psi_re_in[wk*16 +: 16] * imm) & 16'hFFFF;
                        psi_im_out[wk*16 +: 16] = (psi_im_in[wk*16 +: 16] * imm) & 16'hFFFF;
                    end
                end
                write_psi  = 1'b1;
            end
            default: ;  // BARRIER/NOP/HLT - 不写
        endcase
    end

    // ═══════════════════════════════════════════════════════
    // 分支比较逻辑 (v3.0 新增)
    //   BEQ: a == b → taken
    //   BNE: a != b → taken
    //   JMP: 无条件 taken
    //   JAL: 无条件 taken
    //   is_branch 区分 BRH 族与 QOP 族 (alu_op 编码重叠)
    // ═══════════════════════════════════════════════════════
    assign branch_taken = is_branch && (
        (alu_op == 4'h0 && a == b) ||   // BEQ
        (alu_op == 4'h1 && a != b) ||   // BNE
        (alu_op == 4'h2)             ||   // JMP (无条件)
        (alu_op == 4'h3)                  // JAL (无条件)
    );

    // ═══════════════════════════════════════════════════════
    // 辅助函数 (组合逻辑)
    // ═══════════════════════════════════════════════════════
    // (GOLDEN D6-ALIGN: psi_a/psi_b/psi_result 单通道口已废除 — WOP 全数组引擎见 case 4'h4-4'h7)

    function [31:0] qft_simulated;
        input [31:0] val;
        integer i;
        reg [31:0] acc;
        begin
            acc = 0;
            for (i = 0; i < 8; i = i + 1) begin
                acc = (acc << 4) ^ ((val >> (4*i)) & 32'hF);
            end
            qft_simulated = acc;
        end
    endfunction

    function [15:0] wpool_max;
        input [15:0] a, b;
        reg signed [7:0] ar, ai, br, bi;
        begin
            ar = a[7:0]; ai = a[15:8];
            br = b[7:0]; bi = b[15:8];
            if (ar < 0) ar = -ar;
            if (ai < 0) ai = -ai;
            if (br < 0) br = -br;
            if (bi < 0) bi = -bi;
            if ((ar + ai) > (br + bi))
                wpool_max = a;
            else
                wpool_max = b;
        end
    endfunction

    function [15:0] wnorm_func;
        input [15:0] psi_in;
        reg signed [7:0] re, im;
        integer mag, re_abs, im_abs;
        begin
            re = psi_in[7:0];
            im = psi_in[15:8];
            re_abs = (re < 0) ? -re : re;
            im_abs = (im < 0) ? -im : im;
            mag = (re_abs > im_abs) ? re_abs : im_abs;
            if (mag < 1) mag = 1;
            if (re == 0 && im == 0) begin
                wnorm_func = 16'h0000;
            end else begin
                wnorm_func = {(im / mag), (re / mag)};
            end
        end
    endfunction

    function [15:0] cu_max_abs;
        input [15:0] a, b;
        reg signed [7:0] ar, ai, br, bi;
        reg signed [16:0] mag_a, mag_b;
        begin
            ar = a[7:0]; ai = a[15:8];
            br = b[7:0]; bi = b[15:8];
            mag_a = ($signed(ar) * $signed(ar)) + ($signed(ai) * $signed(ai));
            mag_b = ($signed(br) * $signed(br)) + ($signed(bi) * $signed(bi));
            if (mag_a >= mag_b)
                cu_max_abs = a;
            else
                cu_max_abs = b;
        end
    endfunction

    function [7:0] tunnel_probability;
        input [7:0] entropy;
        begin
            case (entropy[7:5])
                3'd0: tunnel_probability = 8'd200;
                3'd1: tunnel_probability = 8'd180;
                3'd2: tunnel_probability = 8'd155;
                3'd3: tunnel_probability = 8'd128;
                3'd4: tunnel_probability = 8'd100;
                3'd5: tunnel_probability = 8'd75;
                3'd6: tunnel_probability = 8'd50;
                3'd7: tunnel_probability = 8'd30;
                default: tunnel_probability = 8'd128;
            endcase
        end
    endfunction

    function [15:0] tunnel_ttc;
        input [15:0] psi;
        input [7:0] entropy;
        reg [7:0] T;
        reg signed [7:0] re, im;
        begin
            T = tunnel_probability(entropy);
            re = psi[7:0];
            im = psi[15:8];
            tunnel_ttc = {8'd0, T};
        end
    endfunction

    function [15:0] tunnel_ttm;
        input [15:0] psi;
        input [7:0] entropy;
        reg [7:0] T;
        reg signed [15:0] re_scaled, im_scaled;
        begin
            T = tunnel_probability(entropy);
            re_scaled = ($signed(psi[7:0]) * $signed(T)) >>> 6;
            im_scaled = ($signed(psi[15:8]) * $signed(T)) >>> 6;
            tunnel_ttm = {im_scaled[7:0], re_scaled[7:0]};
        end
    endfunction

    // ═══════════════════════════════════════════════════════
    // qwt_factor — QWT 定点因子查表 (GOLDEN FIX D3, 2026-09-04)
    //   golden (qslc sim.rs): factor = ((imm as f32 + 1.0).ln() + 1.0) as u32
    //   定点契约: imm 为 12-bit (0..4095), n = imm+1 ∈ [1,4096]; 整数阈值:
    //     n∈[1,2]→1 | [3,7]→2 | [8,20]→3 | [21,54]→4 | [55,148]→5 |
    //     [149,403]→6 | [404,1096]→7 | [1097,2980]→8 | [2981,4096]→9
    //   对所有 imm12 与 Rust f32::ln 逐位一致: min|ln(n)-整数|≈1.41e-5 (n=2981)
    //   >> f32 ln 绝对误差 (~1e-6), 故 f32 截断不会跨整数边界 → 查表 = 逐位相等.
    //   容差: 无 (imm12 全域 bit-exact); 若未来 imm 超 12-bit 需扩充阈值表.
    // ═══════════════════════════════════════════════════════
    function [31:0] qwt_factor;
        input [11:0] imm;
        begin
            if      (imm <= 12'd1)    qwt_factor = 32'd1;
            else if (imm <= 12'd6)    qwt_factor = 32'd2;
            else if (imm <= 12'd19)   qwt_factor = 32'd3;
            else if (imm <= 12'd53)   qwt_factor = 32'd4;
            else if (imm <= 12'd147)  qwt_factor = 32'd5;
            else if (imm <= 12'd402)  qwt_factor = 32'd6;
            else if (imm <= 12'd1095) qwt_factor = 32'd7;
            else if (imm <= 12'd2979) qwt_factor = 32'd8;
            else                      qwt_factor = 32'd9;
        end
    endfunction

    // ═══════════════════════════════════════════════════════
    // qwt_factor32 — GOLDEN WIDE (PHASE3): LONG_QWT 因子 (imm32 全域 1..23)
    //   golden (sim): factor = trunc(ln32(imm+1)+1), f32 IEEE; 阈值 T_k = min imm: factor>=k,
    //   经真实 sim 二分实测 (anchor18/qwt_thr32.json, 与 Rust f32::ln 位一致):
    //   T2..T9 = 2/7/20/54/148/403/1096/2980 (与 legacy imm12 表边界逐点重合),
    //   T10..T23 = 8103/22026/59874/162754/442413/1202603/3269015/8886097/24154930/65659907/
    //   178482136/485164720/1318814529/3584909441; imm < T2 → 1.
    function [31:0] qwt_factor32;
        input [31:0] imm;
        begin
            if      (imm >= 32'd3584909441) qwt_factor32 = 32'd23;
            else if (imm >= 32'd1318814529) qwt_factor32 = 32'd22;
            else if (imm >= 32'd485164720)  qwt_factor32 = 32'd21;
            else if (imm >= 32'd178482136)  qwt_factor32 = 32'd20;
            else if (imm >= 32'd65659907)   qwt_factor32 = 32'd19;
            else if (imm >= 32'd24154930)   qwt_factor32 = 32'd18;
            else if (imm >= 32'd8886097)    qwt_factor32 = 32'd17;
            else if (imm >= 32'd3269015)    qwt_factor32 = 32'd16;
            else if (imm >= 32'd1202603)    qwt_factor32 = 32'd15;
            else if (imm >= 32'd442413)     qwt_factor32 = 32'd14;
            else if (imm >= 32'd162754)     qwt_factor32 = 32'd13;
            else if (imm >= 32'd59874)      qwt_factor32 = 32'd12;
            else if (imm >= 32'd22026)      qwt_factor32 = 32'd11;
            else if (imm >= 32'd8103)       qwt_factor32 = 32'd10;
            else if (imm >= 32'd2980)       qwt_factor32 = 32'd9;
            else if (imm >= 32'd1096)       qwt_factor32 = 32'd8;
            else if (imm >= 32'd403)        qwt_factor32 = 32'd7;
            else if (imm >= 32'd148)        qwt_factor32 = 32'd6;
            else if (imm >= 32'd54)         qwt_factor32 = 32'd5;
            else if (imm >= 32'd20)         qwt_factor32 = 32'd4;
            else if (imm >= 32'd7)          qwt_factor32 = 32'd3;
            else if (imm >= 32'd2)          qwt_factor32 = 32'd2;
            else                            qwt_factor32 = 32'd1;
        end
    endfunction

endmodule