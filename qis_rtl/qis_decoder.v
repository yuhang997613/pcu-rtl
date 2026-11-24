// ═══════════════════════════════════════════════════════════════
//  qis_decoder.v — 指令解码器
//  v3.4: 72 条指令, 与 qis_pkg.vh v3.4 完全一致 (15 功能族解码覆盖)
//    新增族: WOPX 0xCx (波场扩展, 含 2D 波场) / EWOP 0xDx (8B 指令) / MOPX 0xEx (矩阵扩展)
//    QOP 由 4 条扩到 14 条 (完整 nibble); SYS 补 NUKE/DUMP/ASSERT/VERIFY
//    GOLDEN WIDE 0x80/0x81 改用 pkg 宏 OP_GWIDE/OP_GWIDE3 + GW_* 子操作码命名
//    v3.4 新增指令一律 alu_op=4'hF (D10: 无 ALU 写路径) + 专用限定符
//    (is_qext/is_wopx/is_ewop/is_mopx), 绝不复用既有 alu_op 造成别名执行。
//  v3.3: 45 条指令; SEC 6 条 2026-08, HYBRID 6 条 2026-09
//  输出: alu_op, family, latency, is_load, is_store, is_branch
//  ── GOLDEN FIX D2 (2026-09-04) ── alu_op 由 4-bit 扩为 5-bit ([4]=SCALAR 族标记);
//     SCALAR PASS/ADD/MUL/MAX 改译码为 5'h10/11/12/13 (原 4'h0/1/2/3 与 QQ/QFT/QWT/QENT 碰撞).
//     原件备份: anchor8/originals_backup/qis_decoder.v
//  ── GOLDEN FIX D4 (2026-09-04) ── 新增 is_barrier 输出 (opcode==0xF0 专用触发标识), 供
//     pipeline 判定 executed-BARRIER; 不再依赖 alu_op==4'hF(该值同时是 flush 气泡哨兵, 造成伪计数).
//     D4 原件备份: anchor8/originals_backup_d4/qis_decoder.v
//  ── GOLDEN FIX D7 (2026-09-05) ── 新增 no_alu_wb 限定符 (decoder 侧掩 gpr 写): OP_ST 置 1,
//     ST 指令 (alu_op=4'h1, 与 QFT 同码别名) 的 ALU 结果禁止写 gpr — ST 语义只写 dmem 不写寄存器.
//     pipeline 以 ex_no_alu_wb 门控 ma_we_gpr (ALU 结果 gpr 写使能), 消除 RTL 上 ST 经 QFT 别名
//     写 gpr[rd]=qft_simulated(rs1) 的缺陷 (anchor11 §5 实测 r15=0x03000000; 授权铁律③例外).
//     D7 原件备份: anchor12/originals_backup/qis_decoder.v
//  ── GOLDEN FIX D9 (2026-09-05) ── POP/EMQ 与 QOP 码位别名解耦: POP_POE/PTR/PQC → 5'h14/15/16
//     (原 4'h0/1/2 与 QQ/QFT/QWT 共享 → 执行错公式); EMQ_RABI/CPMG → 5'h17/18 (原 4'h0/1).
//     D9 原件备份: anchor15/originals_backup/qis_decoder.v
//  ── GOLDEN FIX D10 (2026-09-05) ── 黄金核未实现族别名写清除 (anchor16 审计实证): SEC 6 条
//     (0xA0-0xB8) 原 alu_op 0/1/2 = QQ/QFT/QWT 公式别名执行 (真实现仅在 v3 子系统 sec_unit);
//     HYBRID/未知码 default 原 alu_op 0 = QQ 拷贝写泄漏; 现全部改 alu_op 4'hF (ALU 无写路径) =
//     sim NOP 语义对齐 (sim 无 illegal 概念, 未知码静默退役). SEC/HYBRID 的 PC/trap 行为差异记录.
//     D10 原件备份: anchor16/originals_backup/qis_decoder.v
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_decoder (
    input  wire [7:0]  opcode,   // [7:4]=family, [3:0]=specific
    input  wire [`QIS_GPR_W-1:0] inst_word,  // 完整指令字 (32-bit)

    output reg  [3:0]  family,
    output reg  [5:0]  alu_op,   // GOLDEN FIX D2: bit4 = SCALAR 族标记 (5'h10..13)
    output reg  [5:0]  latency,
    output reg         is_sys,
    output reg         is_halt,
    output reg         is_barrier,   // GOLDEN FIX D4: opcode==0xF0 (BARRIER) 专用触发
    output reg         uses_psi,
    output reg         uses_acc,
    output reg         is_complex,
    output reg         is_branch,
    output reg         is_load,
    output reg         is_store,
    output reg         no_alu_wb,   // GOLDEN FIX D7: 该指令的 ALU 结果禁止写 gpr (仅 OP_ST 置 1)
    output reg         is_illegal,
    output reg         is_sec,       // PHASE4: SEC 真实接入 (例化 sec_unit)
    output reg  [2:0]  sec_op,        // PHASE4: 0=HMAC 1=INTENT 2=FILTER 3=KEM 4=SIGN 5=QKD
    output reg         is_hybrid,     // PHASE4: HYBRID 真实接入 (as-coded 公式镜像)
    output reg  [2:0]  hyb_op,        // PHASE4: 0=HADD 1=HMUL 2=HPACK 3=HUNPACK 4=H2LOG 5=HMAC (2026-09 契约补齐)
    // ── v3.4 扩族限定符 ──
    // 与 is_sec/sec_op、is_hybrid/hyb_op 同一套范式: 标量黄金核无对应执行单元,
    // 因此 alu_op 一律 4'hF (D10: 无 ALU 写路径, 杜绝复用旧 alu_op 造成别名执行),
    // 由专用限定符把指令交给未来的波场/矩阵/量子场执行单元。
    output reg         is_qext,       // v3.4: QOP 扩展 (0x01~0x0D)
    output reg  [3:0]  qext_op,       // v3.4: 0=QLOAD 1=QFFT 2=QIFFT 3=QSIN 4=QCOS 5=QEXP
                                      //       6=QENERGY 7=QPHASE 8=QRD 9=QRN
    output reg         is_wopx,       // v3.4: 波场扩展族 (0xCx)
    output reg  [1:0]  wopx_op,       // v3.4: 0=WCONV2D 1=WPOOL2D 2=WNORM2D 3=WMIX
    output reg         is_ewop,       // v3.4: 扩展波操作族 (0xDx, 8B 指令)
    output reg  [1:0]  ewop_op,       // v3.4: 0=EWADD 1=EWMUL 2=EWSUM
    output reg         is_mopx,       // v3.4: 矩阵扩展族 (0xEx)
    output reg  [1:0]  mopx_op,       // v3.4: 0=MQX 1=MMV 2=MCL 3=MTR
    // ── v4.0 QSYN 核量子协同族 (经 0xF4 前缀进入, 8B 变长) ──
    output reg         is_v4,          // v4.0: 8B 变长标记 (IF 阶段须 PC+2, 与 is_ewop 同机制)
    output reg         is_qsyn,        // v4.0: QSYN 协同族
    output reg  [3:0]  qsyn_op         // v4.0: 见 QSYN_* 定义
);

    always @(*) begin
        // 默认
        family   = 4'h7;
        alu_op   = 4'h0;
        latency  = 1;
        is_sys   = 1'b0;
        is_halt  = 1'b0;
        is_barrier = 1'b0;
        uses_psi = 1'b0;
        uses_acc = 1'b0;
        is_complex = 1'b0;
        is_branch = 1'b0;
        is_load  = 1'b0;
        is_store = 1'b0;
        no_alu_wb = 1'b0;   // GOLDEN FIX D7
        is_illegal = 1'b0;
        is_sec    = 1'b0;
        sec_op    = 3'd0;
        is_hybrid = 1'b0;
        hyb_op    = 2'd0;
        is_qext   = 1'b0;   // v3.4
        qext_op   = 4'd0;
        is_wopx   = 1'b0;
        wopx_op   = 2'd0;
        is_ewop   = 1'b0;
        ewop_op   = 2'd0;
        is_mopx   = 1'b0;
        mopx_op   = 2'd0;
        is_v4     = 1'b0;   // v4.0
        is_qsyn   = 1'b0;
        qsyn_op   = 4'd0;

        case (opcode)
            // ── QOP 量子运算 ──
            `OP_QQ: begin
                family = 4'h0; alu_op = 4'h0;
                latency = `LAT_QQ;
                uses_psi = 1'b0; uses_acc = 1'b0;
            end
            `OP_QFT: begin
                family = 4'h0; alu_op = 4'h1;
                latency = `LAT_QFT;
                uses_psi = 1'b0;
            end
            `OP_QWT: begin
                family = 4'h0; alu_op = 4'h2;
                latency = `LAT_QWT;
                uses_psi = 1'b1; is_complex = 1'b1;
            end
            `OP_QENT: begin
                family = 4'h0; alu_op = 4'h3;
                latency = `LAT_QENT;
                uses_psi = 1'b0;
            end

            // ── v3.4 QOP 扩展 (完整 nibble) ──
            // 这些操作码此前未定义 → RTL 判非法; 而编译器却真实地把 load/fft/ifft/
            // sin/cos/exp/energy/phase/qrd/qrn 发射到了 0x08/0x19/0x2A/0x30/0x34/
            // 0x35/0x36/0x38 等"别人的"码位上 (合法但译错, 比非法更危险)。
            // 现按 D10 范式: alu_op=4'hF 无 ALU 写路径 + is_qext 限定符。
            `OP_QLOAD: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QLOAD;
                uses_psi = 1'b1;
                is_qext = 1'b1; qext_op = 4'd0;
            end
            `OP_QFFT: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QFFT;
                uses_psi = 1'b1; is_complex = 1'b1;
                is_qext = 1'b1; qext_op = 4'd1;
            end
            `OP_QIFFT: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QIFFT;
                uses_psi = 1'b1; is_complex = 1'b1;
                is_qext = 1'b1; qext_op = 4'd2;
            end
            `OP_QSIN: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QSIN;
                uses_psi = 1'b1;
                is_qext = 1'b1; qext_op = 4'd3;
            end
            `OP_QCOS: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QCOS;
                uses_psi = 1'b1;
                is_qext = 1'b1; qext_op = 4'd4;
            end
            `OP_QEXP: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QEXP;
                uses_psi = 1'b1;
                is_qext = 1'b1; qext_op = 4'd5;
            end
            `OP_QENERGY: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QENERGY;
                uses_psi = 1'b1;
                is_qext = 1'b1; qext_op = 4'd6;
            end
            `OP_QPHASE: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QPHASE;
                uses_psi = 1'b1;
                is_qext = 1'b1; qext_op = 4'd7;
            end
            `OP_QRD: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QRD;
                uses_psi = 1'b1;
                is_qext = 1'b1; qext_op = 4'd8;
            end
            `OP_QRN: begin
                family = 4'h0; alu_op = 4'hF;
                latency = `LAT_QRN;
                uses_psi = 1'b1;
                is_qext = 1'b1; qext_op = 4'd9;
            end

            // ── WOP 波场运算 ──
            `OP_WSHIFT: begin
                // ROUTE A2: the cross-lane rotate. WOP family like its neighbours, and the
                // shift amount is the instruction immediate -- which is where this design puts
                // per-instruction parameters.
                family = 4'h1; alu_op = 6'h22;
                latency = `LAT_WSHIFT;
                uses_psi = 1'b1; is_complex = 1'b1;
            end
            `OP_WCONV: begin
                family = 4'h1; alu_op = 4'h4;
                latency = `LAT_WCONV;
                uses_psi = 1'b1; is_complex = 1'b1;
            end
            `OP_WATT: begin
                family = 4'h1; alu_op = 4'h5;
                latency = `LAT_WATT;
                uses_psi = 1'b1; is_complex = 1'b1;
            end
            `OP_WPOOL: begin
                family = 4'h1; alu_op = 4'h6;
                latency = `LAT_WPOOL;
                uses_psi = 1'b1; is_complex = 1'b1;
            end
            `OP_WNORM: begin
                family = 4'h1; alu_op = 4'h7;
                latency = `LAT_WNORM;
                uses_psi = 1'b1; is_complex = 1'b1;
            end

            // ── MOP 矩阵/MoE ──
            `OP_MSP: begin
                family = 4'h2; alu_op = 4'h8;
                latency = `LAT_MSP;
            end
            `OP_MRT: begin
                family = 4'h2; alu_op = 4'h9;
                latency = `LAT_MRT;
            end
            `OP_MAC: begin
                family = 4'h2; alu_op = 4'hA;
                latency = `LAT_MAC;
                uses_acc = 1'b1;
            end
            `OP_MMA: begin
                family = 4'h2; alu_op = 4'hB;
                latency = `LAT_MMA;
                uses_psi = 1'b1; uses_acc = 1'b1; is_complex = 1'b1;
            end

            // ── ROUTE A: the two measured enhancements (2026-10-15) ──
            // These are the only arms in this decoder that emit a 6-bit alu_op value above 0x1F,
            // which is possible only because alu_op was widened from 5 to 6 bits: the 5-bit space
            // was 31/31 saturated and its one free value, 4'hF, is the v3.4 broadcast selector that
            // this file's own header forbids reusing ("绝不复用既有 alu_op 造成别名执行").
            `OP_XACC: begin
                // clearable accumulator: gpr[rd] = acc; the accumulator restarts when imm[0] is
                // set.  Before this arm existed, acc_clr was asserted by nothing, so an
                // accumulation could never restart and every independent dot product needed its
                // own invocation -- measured at 33 invocations / 534 instructions / 666 cycles,
                // against 1 invocation / 538 cycles for a clearable accumulator (128 cycles, 19%).
                family = `FAMILY_GWIDE; alu_op = 6'h20;
                latency = `LAT_XACC;
                uses_acc = 1'b1;
            end
            `OP_WDOT: begin
                // weighted cross-lane reduction: acc += sum_l b_w[16l+:16] * psi_re[16l+:16],
                // signed throughout.  Before this arm existed no wave instruction could form a
                // weighted sum: WCONV has no weight operand and EWSUM weights all 16 lanes
                // equally.
                family = `FAMILY_GWIDE; alu_op = 6'h21;
                latency = `LAT_WDOT;
                uses_psi = 1'b1; uses_acc = 1'b1;
            end

            // ── TOP 熵隧穿 ──
            `OP_TTC: begin
                family = 4'h3; alu_op = 4'hC;
                latency = `LAT_TTC;
            end
            `OP_TTM: begin
                family = 4'h3; alu_op = 4'hD;
                latency = `LAT_TTM;
                uses_psi = 1'b1; is_complex = 1'b1;
            end
            `OP_TTQ: begin
                family = 4'h3; alu_op = 4'hE;
                latency = `LAT_TTQ;
                uses_psi = 1'b1; is_complex = 1'b1;
            end

            // ── POP 光子-操作 — v3.0 新增 ──
            `OP_POP_POE: begin
                family = 4'h4; alu_op = 5'h14;   // GOLDEN FIX D9: 与 QQ(4'h0) 解耦; POP_POE=sim val+imm
                latency = `LAT_POP_POE;
            end
            `OP_POP_PTR: begin
                family = 4'h4; alu_op = 5'h15;   // GOLDEN FIX D9: 与 QFT(4'h1) 解耦; POP_PTR=sim val>>(imm%32)
                latency = `LAT_POP_PTR;
            end
            `OP_POP_PQC: begin
                family = 4'h4; alu_op = 5'h16;   // GOLDEN FIX D9: 与 QWT(4'h2) 解耦; POP_PQC=sim val*(entropy_s+1)
                latency = `LAT_POP_PQC;
            end

            // ── EMQ 电磁-量子 — v3.0 新增 ──
            `OP_EMQ_RABI: begin
                family = 4'h5; alu_op = 5'h17;   // GOLDEN FIX D9: 与 QQ(4'h0) 解耦; EMQ_RABI=sim val*phase+entropy_s
                latency = `LAT_EMQ_RABI;
            end
            `OP_EMQ_CPMG: begin
                family = 4'h5; alu_op = 5'h18;   // GOLDEN FIX D9: 与 QFT(4'h1) 解耦; EMQ_CPMG=sim (!val)+1
                latency = `LAT_EMQ_CPMG;
            end

            // ── BRH 分支/跳转 — v3.0 新增 ──
            `OP_BEQ: begin
                family = 4'h6; alu_op = 4'h0;
                latency = `LAT_BEQ;
                is_branch = 1'b1;
            end
            `OP_BNE: begin
                family = 4'h6; alu_op = 4'h1;
                latency = `LAT_BNE;
                is_branch = 1'b1;
            end
            `OP_JMP: begin
                family = 4'h6; alu_op = 4'h2;
                latency = `LAT_JMP;
                is_branch = 1'b1;
            end
            `OP_JAL: begin
                family = 4'h6; alu_op = 4'h3;
                latency = `LAT_JAL;
                is_branch = 1'b1;
            end

            // ── LSU 加载/存储 (v3.0 P2) ──
            `OP_LD: begin
                family = 4'h7; alu_op = 4'h0;  // family=7 (opcode high nibble 0x7x)
                latency = `LAT_LD;
                is_load = 1'b1;
            end
            `OP_ST: begin
                family = 4'h7; alu_op = 4'h1;
                latency = `LAT_ST;
                is_store = 1'b1;
                no_alu_wb = 1'b1;   // GOLDEN FIX D7: ST 只写 dmem; ALU(QFT 别名)结果禁止写 gpr
            end

            // ── SCALAR 标量 ALU (v3.1) — GOLDEN FIX D2: 独立 alu_op 编码, 消除 QOP 别名 ──
            `OP_PASS: begin
                family = `FAMILY_SCALAR; alu_op = 5'h10;
                latency = `LAT_PASS;
            end
            `OP_ADD: begin
                family = `FAMILY_SCALAR; alu_op = 5'h11;
                latency = `LAT_ADD;
            end
            `OP_MUL: begin
                family = `FAMILY_SCALAR; alu_op = 5'h12;
                latency = `LAT_MUL;
            end
            `OP_MAX: begin
                family = `FAMILY_SCALAR; alu_op = 5'h13;
                latency = `LAT_MAX;
            end

            // ── SYS 系统 (family=F, opcode 0xFx) ──
            `OP_BARRIER: begin
                family = 4'hF; alu_op = 4'hF;  // GOLDEN FIX D12: SYS 族 alu_op 统一 4'hF (ALU 无写路径)
                //   (原 4'h0=QQ 别名 → BARRIER 经 QQ 拷贝写 gpr[rd], 编译器 rd=0 时清零 r0)
                latency = `LAT_BARRIER;
                is_sys = 1'b1;
                is_barrier = 1'b1;   // GOLDEN FIX D4: 真实 BARRIER 触发标识
            end
            `OP_NOP: begin
                family = 4'hF; alu_op = 4'hF;  // GOLDEN FIX D12: 原 4'h1=QFT 别名 → NOP 每拍写 gpr[rd]=a*((imm%8)+1)
                latency = `LAT_NOP;
                is_sys = 1'b1;
            end
            `OP_HLT: begin
                family = 4'hF; alu_op = 4'hF;  // GOLDEN FIX D12: 原 4'h2=QWT 别名 (WB 已有 ~ma_is_hlt 掩, 但预测 ex_we_gpr 仍错)
                latency = `LAT_HLT;
                is_sys = 1'b1;
                is_halt = 1'b1;
            end
            // ── v3.4 SYS 扩展 (nuke/dump/assert/verify) ──
            // 原 0xF2/0xF3/0xF5/0xF6 未定义, 但 QSL 的 nuke/dump/assert/verify 真实发射。
            `OP_NUKE: begin
                family = 4'hF; alu_op = 4'hF;
                latency = `LAT_NUKE;
                is_sys = 1'b1;
            end
            `OP_DUMP: begin
                family = 4'hF; alu_op = 4'hF;
                latency = `LAT_DUMP;
                is_sys = 1'b1;
            end
            `OP_ASSERT: begin
                family = 4'hF; alu_op = 4'hF;
                latency = `LAT_ASSERT;
                is_sys = 1'b1;
            end
            `OP_VERIFY: begin
                family = 4'hF; alu_op = 4'hF;
                latency = `LAT_VERIFY;
                is_sys = 1'b1;
            end

            // ── SEC 安全指令族 (v3.2, 6 条) — 2026-08 补齐 RTL 解码 (此前仅 pkg+Coq) ──
            // 三大威胁域: 神经网络注入 / 网络锁定泄露 / 动态量子攻防
            `OP_SEC_HMAC: begin
                // PHASE4: SEC 真实接入 — is_sec+sec_op; alu_op 保持 4'hF (ALU 无写路径, 无别名); 结果=sec_unit
                family = 4'hA; alu_op = 4'hF;
                is_sec = 1'b1; sec_op = 3'd0;
                latency = `LAT_SEC_HMAC;
            end
            `OP_SEC_INTENT: begin
                family = 4'hA; alu_op = 4'hF;
                is_sec = 1'b1; sec_op = 3'd1;
                latency = `LAT_SEC_INTENT;
            end
            `OP_SEC_FILTER: begin
                family = 4'hA; alu_op = 4'hF;
                is_sec = 1'b1; sec_op = 3'd2;
                latency = `LAT_SEC_FILTER;
            end
            `OP_PQC_KEM: begin
                family = 4'hB; alu_op = 4'hF;
                is_sec = 1'b1; sec_op = 3'd3;
                latency = `LAT_PQC_KEM;
            end
            `OP_PQC_SIGN: begin
                family = 4'hB; alu_op = 4'hF;
                is_sec = 1'b1; sec_op = 3'd4;
                latency = `LAT_PQC_SIGN;
            end
            `OP_QKD_DETECT: begin
                family = 4'hB; alu_op = 4'hF;
                is_sec = 1'b1; sec_op = 3'd5;
                latency = `LAT_QKD_DETECT;
            end

            // ── PHASE4: HYBRID 族真实接入 (原 D10 NOP/非法) — 公式镜像 qis_pcu_hybrid_alu/sd_pack/sd_unpack ──
            `OP_HADD: begin
                family = 4'h9; alu_op = 4'hF;   // ALU 无写路径 (结果由 pipeline hyb 块, 防别名)
                is_hybrid = 1'b1; hyb_op = 2'd0;
                latency = 1;
            end
            `OP_HMUL: begin
                family = 4'h9; alu_op = 4'hF;
                is_hybrid = 1'b1; hyb_op = 2'd1;
                latency = 2;
            end
            `OP_HPACK: begin
                family = 4'h9; alu_op = 4'hF;
                is_hybrid = 1'b1; hyb_op = 2'd2;
                latency = 1;
            end
            `OP_HUNPACK: begin
                family = 4'h9; alu_op = 4'hF;
                is_hybrid = 1'b1; hyb_op = 2'd3;
                latency = 1;
            end
            `OP_H2LOG: begin
                // 契约 docs/HYBRID_HMAC_H2LOG_CONTRACT.md (2026-09 裁定): 宽尾数对数编码
                family = 4'h9; alu_op = 4'hF;
                is_hybrid = 1'b1; hyb_op = 3'd4;
                latency = `LAT_H2LOG;
            end
            `OP_HMAC: begin
                // 契约 docs/HYBRID_HMAC_H2LOG_CONTRACT.md (2026-09 裁定): 整平累加步 (flat)
                family = 4'h9; alu_op = 4'hF;
                is_hybrid = 1'b1; hyb_op = 3'd5;
                latency = `LAT_HMAC;
            end

            // ── v3.4 WOPX 波场扩展族 (0xCx) ── 决策 B: 需要波场
            // WCONV2D/WPOOL2D/WNORM2D 原被 encode_mop_2d 发射到 0x28/0x2A/0x2C (与
            // MAC/MMA 撞车, 0x2A 还与 QOP 的 ifft 撞车); WMIX 原占 0x1C (=WNORM)。
            // 4B 定长: b1=kps, b2=rows, b3=cols
            `OP_WCONV2D: begin
                family = `FAMILY_WOPX; alu_op = 4'hF;   // D10: 无 ALU 写路径
                latency = `LAT_WCONV2D;
                uses_psi = 1'b1; is_complex = 1'b1;
                is_wopx = 1'b1; wopx_op = 2'd0;
            end
            `OP_WPOOL2D: begin
                family = `FAMILY_WOPX; alu_op = 4'hF;
                latency = `LAT_WPOOL2D;
                uses_psi = 1'b1; is_complex = 1'b1;
                is_wopx = 1'b1; wopx_op = 2'd1;
            end
            `OP_WNORM2D: begin
                family = `FAMILY_WOPX; alu_op = 4'hF;
                latency = `LAT_WNORM2D;
                uses_psi = 1'b1; is_complex = 1'b1;
                is_wopx = 1'b1; wopx_op = 2'd2;
            end
            `OP_WMIX: begin
                family = `FAMILY_WOPX; alu_op = 4'hF;
                latency = `LAT_WMIX;
                uses_psi = 1'b1; is_complex = 1'b1;
                is_wopx = 1'b1; wopx_op = 2'd3;
            end

            // ── v3.4 EWOP 扩展波操作族 (0xDx, 8B 定长) ── 决策 C: 补全 EWOP
            // 取代 v2.1 的 0x2E (只存在于 Python 解码面, RTL/pkg 皆无)。
            // 注意: 8B = 2 字, IF 阶段必须 PC+2 (见 qis_pipeline.v if_is_ewop)。
            `OP_EWADD: begin
                family = `FAMILY_EWOP; alu_op = 4'hF;
                latency = `LAT_EWADD;
                uses_psi = 1'b1;
                is_ewop = 1'b1; ewop_op = 2'd0;
            end
            `OP_EWMUL: begin
                family = `FAMILY_EWOP; alu_op = 4'hF;
                latency = `LAT_EWMUL;
                uses_psi = 1'b1;
                is_ewop = 1'b1; ewop_op = 2'd1;
            end
            `OP_EWSUM: begin
                family = `FAMILY_EWOP; alu_op = 4'hF;
                latency = `LAT_EWSUM;
                uses_psi = 1'b1;
                is_ewop = 1'b1; ewop_op = 2'd2;
            end

            // ── v3.4 MOPX 矩阵扩展族 (0xEx) ──
            `OP_MQX: begin
                family = `FAMILY_MOPX; alu_op = 4'hF;
                latency = `LAT_MQX;
                is_mopx = 1'b1; mopx_op = 2'd0;
            end
            `OP_MMV: begin
                family = `FAMILY_MOPX; alu_op = 4'hF;
                latency = `LAT_MMV;
                is_mopx = 1'b1; mopx_op = 2'd1;
            end
            `OP_MCL: begin
                family = `FAMILY_MOPX; alu_op = 4'hF;
                latency = `LAT_MCL;
                is_mopx = 1'b1; mopx_op = 2'd2;
            end
            `OP_MTR: begin
                family = `FAMILY_MOPX; alu_op = 4'hF;
                latency = `LAT_MTR;
                is_mopx = 1'b1; mopx_op = 2'd3;
            end

            `OP_GWIDE3: begin   // GOLDEN WIDE 3 (PHASE4): 声明长度族 — subop=[15:12], K=[11:8] 载荷数 (IF 处理); imm=Σ载荷
                case (inst_word[15:12])
                    `GW_MSP: begin family = 4'h2; alu_op = 5'h19; latency = `LAT_MSP; end      // LONG_MSP  gpr=rs1+imm
                    `GW_QFT: begin family = 4'h0; alu_op = 5'h1A; latency = `LAT_QFT; end      // LONG_QFT
                    `GW_QWT: begin family = 4'h0; alu_op = 5'h1B; latency = `LAT_QWT; end      // LONG_QWT
                    `GW_TTC: begin family = 4'h3; alu_op = 5'h1C; latency = `LAT_TTC; end      // LONG_TTC
                    `GW_RABI: begin family = 4'h4; alu_op = 5'h1D; latency = `LAT_EMQ_RABI; end // LONG_RABI
                    `GW_WATT: begin family = 4'h1; alu_op = 5'h1E; latency = `LAT_WATT;
                        uses_psi = 1'b1; is_complex = 1'b1; end                          // LONG_WATT
                    `GW_ADD2: begin family = 4'h2; alu_op = 5'h1F; latency = `LAT_MSP; end      // LONG_ADD2
                    default: begin family = 4'hF; alu_op = 4'hF; latency = 1; is_illegal = 1'b1; end
                endcase
            end
            `OP_GWIDE: begin   // GOLDEN WIDE (PHASE3): 2-word 变长族 — subop=inst_word[15:12], imm=载荷整字
                case (inst_word[15:12])
                    `GW_MSP: begin family = 4'h2; alu_op = 5'h19; latency = `LAT_MSP; end      // LONG_MSP  gpr=rs1+imm32
                    `GW_QFT: begin family = 4'h0; alu_op = 5'h1A; latency = `LAT_QFT; end      // LONG_QFT  gpr=rs1*((imm32%8)+1)
                    `GW_QWT: begin family = 4'h0; alu_op = 5'h1B; latency = `LAT_QWT; end      // LONG_QWT  gpr=rs1*qwt_factor32(imm32)
                    `GW_TTC: begin family = 4'h3; alu_op = 5'h1C; latency = `LAT_TTC; end      // LONG_TTC  gpr=entropy_s*imm32
                    `GW_RABI: begin family = 4'h4; alu_op = 5'h1D; latency = `LAT_EMQ_RABI; end // LONG_RABI gpr=rs1*imm32+entropy_s
                    `GW_WATT: begin family = 4'h1; alu_op = 5'h1E; latency = `LAT_WATT;
                        uses_psi = 1'b1; is_complex = 1'b1; end                          // LONG_WATT psi 全数组×hd=imm32
                    `GW_ADD2: begin family = 4'h2; alu_op = 5'h1F; latency = `LAT_MSP; end      // LONG_ADD2 3-word: gpr=rs1+(p0+p1) (IF 折叠)
                    default: begin family = 4'hF; alu_op = 4'hF; latency = 1; is_illegal = 1'b1; end
                endcase
            end

            // ── v4.0 QSYN 核量子协同族: [0xF4][qsyn_op][rs][rd] + [imm32] (8B) ──
            // 与 OP_GWIDE 同一范式: 操作码扩到 inst_word[15:8], alu_op 置 4'hF
            // (无 ALU 写路径, 杜绝复用旧 alu_op 造成别名执行)。
            `OP_V4_PREFIX: begin
                is_v4 = 1'b1;                 // IF 阶段 PC+2
                // 子码在 inst_word[23:16] —— 对应字格式 [0xF4][qsyn_op][rs][rd]。
                // (不能用 [15:8]: 那在标准指令字里是 rs2/imm[11:8] 字段。)
                case (inst_word[23:16])
                    `QSYN_QMEASZ_B: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_MEASZ;
                        is_qsyn = 1'b1; qsyn_op = 4'd0; is_branch = 1'b1;
                    end
                    `QSYN_QMOV_Q2X: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_MOV;
                        is_qsyn = 1'b1; qsyn_op = 4'd1;
                    end
                    `QSYN_QMOV_X2Q: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_MOV;
                        is_qsyn = 1'b1; qsyn_op = 4'd2;
                    end
                    `QSYN_QEPR_ALLOC: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_EPR;
                        is_qsyn = 1'b1; qsyn_op = 4'd3;
                    end
                    `QSYN_QEPR_FREE: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_EPR;
                        is_qsyn = 1'b1; qsyn_op = 4'd4;
                    end
                    `QSYN_QEPR_CX: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_EPR;
                        is_qsyn = 1'b1; qsyn_op = 4'd5;
                    end
                    `QSYN_QCSR_RD: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_CSR;
                        is_qsyn = 1'b1; qsyn_op = 4'd6;
                    end
                    `QSYN_QCSR_WR: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_CSR;
                        is_qsyn = 1'b1; qsyn_op = 4'd7;
                    end
                    `QSYN_QDELEG: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_DELEG;
                        is_qsyn = 1'b1; qsyn_op = 4'd8;
                    end
                    `QSYN_QRECV: begin
                        family = `FAMILY_QSYN; alu_op = 4'hF;
                        latency = `LAT_QS_DELEG;
                        is_qsyn = 1'b1; qsyn_op = 4'd9;
                    end
                    // QSYN_PAGE_EXT (0xFF) 及未定义子码: 保留/非法。
                    // 与 v3.4 白名单原则一致 —— 未定义子码绝不能静默发射成保留字节。
                    default: begin
                        family = 4'hF; alu_op = 4'hF;
                        latency = 1; is_illegal = 1'b1;
                    end
                endcase
            end

            // GOLDEN FIX D10 (2026-09-05): HYBRID 族/未知码 → alu_op 4'hF (ALU 无写路径,
            //   消除原 4'h0=QQ 别名写泄漏; anchor16 审计实证 0x92 曾按 QQ 拷贝写 gpr); is_illegal 保留
            //   (trap 重定向 0xFF04 为 RTL 架构特性, sim 无 illegal 概念 → 双端 gpr 无副作用对齐,
            //   PC 行为差异记录于 RESEARCH_ANCHOR16);
            default: begin
                family = 4'hF;
                alu_op = 4'hF;
                latency = 1;
                is_illegal = 1'b1;
            end

        endcase
    end

endmodule