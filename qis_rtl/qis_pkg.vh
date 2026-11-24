// ═══════════════════════════════════════════════════════════════
//  QIS_PKG.vh — QIS-1 v4.0 Package (RTL SSOT)
//    = v3.4 PAGE0 (72 条, 字节编码完全不变) + v4.0 QSYN 协同族 (10 条, 经 0xF4 前缀进入)
//  82 instructions across 17 functional families + 5 域接口
//  (QOP/WOP/MOP/TOP/POP/EMQ/BRH/LSU/GWIDE/SCALAR/HYBRID/SEC_A/SEC_B/WOPX/EWOP/MOPX/SYS/QSYN)
//  ── v4.0 (2026-09) 核量子协同 ── 四种耦合机制:
//    (C1) 统一寻址   qreg/xreg 进统一编号空间, QMOV_Q2X / QMOV_X2Q 单指令跨域搬
//    (C2) 测量直通   QMEASZ_B: 测量 + 写 xreg + 条件分支一条指令完成 (mid-circuit feedback)
//    (C3) 纠缠资源   QEPR_ALLOC/FREE/CX: EPR 对有句柄、有配额、可耗尽、可记账
//    (C4) 域亲和     QCSR_RD/WR + QDELEG/QRECV: 三物理域/三逻辑域进 CSR, 调度与 ISA 打通
//    编码: [0xF4][qsyn_op][rs][rd] + [imm32] = 8B (2 字), IF 阶段 PC+2 (与 EWOP 同一机制)。
//    选 0xF4 的依据: 扫描 399 个 .qis2/.mem 产物, 0xF4 出现 0 次; 而 0xF7~0xFE 已被占用
//    (fb×4 / fc×13 / fe×8)。0xF4 是唯一可证明"从未被任何产物发射"的 SYS 字节。
//    注意: OP_V4_PREFIX 是**前缀**, 本身不是一条指令 (计数时须排除)。
//         0xF4 0xFF 保留作未来第二页的引出符。
//  编码注: SCALAR(0x9x) 与 HYBRID(0x9x) 共享高半字节, 依低半字节区分; SEC 占 0xAx/0xBx
//  与 qis_pkg_v3.vh 严格对齐 (v3.0 核心 + v3.1 SCALAR + v3.2 SEC + v3.3 HYBRID)
//  ── v3.4 (2026-09) 扩族裁定 ── 三条决策落地:
//    (A) 扩 SSOT: QOP 由 4 条扩到完整 nibble (14 条 + 2 保留), 收容编译器实际发射的
//        load/fft/ifft/sin/cos/exp/energy/phase/qrd/qrn (原溢出到 0x1x/0x2x/0x3x 造成
//        QFT 译作 MRT、energy 译作 TTC 等"合法但译错"静默故障)。
//    (B) 需要波场: 新增 WOPX 族 0xCx — WCONV2D/WPOOL2D/WNORM2D 原挤在 MOP 槽
//        (0x28/0x2A/0x2C, 与 MAC/MMA 撞车), 连同 1D 的 WMIX 一并扶正。
//    (C) 补全 EWOP: 新增 EWOP 族 0xDx (EWADD/EWMUL/EWSUM), 取代原先只存在于
//        Python 解码面的 0x2E (RTL 与 pkg 均无, 属 ISA 缺口)。0x2E 自 v3.4 起退役。
//    另: 新增 MOPX 族 0xEx 收容 MQX/MMV/MCL/MTR; SYS 补 NUKE/DUMP/ASSERT/VERIFY;
//        GOLDEN WIDE 0x80/0x81 由"仅存在于 decoder"正式进 SSOT (消除 47 vs 45 口径差)。
// ═══════════════════════════════════════════════════════════════

`ifndef QIS_PKG_VH
`define QIS_PKG_VH

// ── 寄存器宽度 (v3.0) ──
`define QIS_GPR_W   32
`define QIS_PSI_W   16   // 实部/虚部各 8-bit, 打包 16-bit
`define QIS_ACC_W   64
`define QIS_PC_W    16   // 64K 指令空间 (v3.0 扩展: 8→16)
`define QIS_BC_W    8   // barrier_cnt
`define QIS_PCU_N   4   // 演示用 4 PCU

// ── 核心指令编码 (高 4 位 = 族, 低 4 位 = 操作) ──
// v3.1: 新增 SCALAR 族 (0x9x) 作为软件栈 PASS/ADD/MUL/MAX 的统一入口
// ── QOP 量子四元/量子场 (v3.4: 完整 nibble, 14 条 + 0x0E/0x0F 保留) ──
// v3.4 之前 QOP 只有 0x00/0x04/0x08/0x0C 四条, 编译器 encode_qop(subclass,quant,phase)
// 把 subclass 放在 bits[5:4] (= 族半字节), 于是 3×4×4 的交叉直接溢出到 WOP/MOP/TOP,
// 产生 load→QWT / qq→WATT / qft→MRT / energy→TTC / qrd→TTQ 等静默译错。
// v3.4 起 (subclass,quant,phase) 三元组改为一对一映射到下列 14 个真实操作码,
// 原先作为"操作码位"使用的 quant/phase 降级为指令字内的操作数字段。
`define OP_QQ       8'h00   // QOP 量子四元
`define OP_QLOAD    8'h01   // v3.4: 波场装载 (QSL `load` — 原 encode_qop(0,2,0) 错发 0x08=QWT)
`define OP_QFFT     8'h02   // v3.4: 波场 FFT    (原 encode_qop(1,2,1) 错发 0x19)
`define OP_QIFFT    8'h03   // v3.4: 波场逆 FFT  (原 encode_qop(2,2,2) 错发 0x2A)
`define OP_QFT      8'h04   // QOP 量子傅里叶
`define OP_QSIN     8'h05   // v3.4: 波场正弦    (原 encode_qop(3,1,0) 错发 0x34=TTM)
`define OP_QCOS     8'h06   // v3.4: 波场余弦    (原 0x35)
`define OP_QEXP     8'h07   // v3.4: 波场指数    (原 0x36)
`define OP_QWT      8'h08   // QOP 量子小波
`define OP_QENERGY  8'h09   // v3.4: 波场能量归约 → 标量 (原 encode_qop(3,0,0) 错发 0x30=TTC)
`define OP_QPHASE   8'h0A   // v3.4: 波场相位归约 → 标量 (原 0x31)
`define OP_QRD      8'h0B   // v3.4: 量子归约    (原 encode_qop(3,2,0) 错发 0x38=TTQ)
`define OP_QENT     8'h0C   // QOP 量子纠缠
`define OP_QRN      8'h0D   // v3.4: 量子重整化 (rate 为操作数字段; 原 0x0C~0x0F 挤占 QENT)
// 0x0E / 0x0F 保留

// ── WOP 波算子 (4 条) ──
`define OP_WSHIFT   8'h11   // ROUTE A2: 跨 lane 旋转 (可构成滑动窗口); 0x11 在三个来源中均空闲
`define OP_WCONV    8'h10   // WOP 波卷积
`define OP_WATT     8'h14   // WOP 波注意力
`define OP_WPOOL    8'h18   // WOP 波池化
`define OP_WNORM    8'h1C   // WOP 波归一化

// ── MOP 矩阵 (4 条) ──
`define OP_MSP      8'h20   // MOP 矩阵分片
`define OP_MRT      8'h24   // MOP MoE 路由
`define OP_MAC      8'h28   // MOP 矩阵乘加
`define OP_MMA      8'h2C   // MOP 矩阵乘累

// ── TOP 隧穿 (3 条) ──
`define OP_TTC      8'h30   // TOP 熵隧穿
`define OP_TTM      8'h34   // TOP 熵隧穿(macro)
`define OP_TTQ      8'h38   // TOP 量子隧穿

// ── POP 光子-操作 (3 条) — v3.0 新增 ──
`define OP_POP_POE  8'h40   // POP 光电激发 → Q 态制备
`define OP_POP_PTR  8'h44   // POP 光热辅助读取
`define OP_POP_PQC  8'h48   // POP 光-电-量纠缠

// ── EMQ 电磁-量子 (2 条) — v3.0 新增 ──
`define OP_EMQ_RABI 8'h50   // EMQ Rabi 旋转
`define OP_EMQ_CPMG 8'h54   // EMQ 动力学解耦

// ── BRH 分支/跳转 (4 条) — v3.0 新增 ──
`define OP_BEQ      8'h60   // BRH 条件跳转 (rs1==rs2 → PC+imm)
`define OP_BNE      8'h64   // BRH 条件跳转 (rs1!=rs2 → PC+imm)
`define OP_JMP      8'h68   // BRH 无条件跳转 (PC+imm)
`define OP_JAL      8'h6C   // BRH 跳转并链接 (rd=PC+1, PC+imm)

// ── LSU 加载/存储 (2 条) — v3.0 P2 新增 ──
`define OP_LD       8'h70   // LSU 加载 rd = mem[rs1+imm]
`define OP_ST       8'h74   // LSU 存储 mem[rs1+imm] = rs2

// ── GOLDEN WIDE 变长族 (2 条) — v3.4 正式进 SSOT ──
// 此前这 2 个操作码只存在于 qis_decoder.v, pkg/文档/4 个发射面全都没有,
// 造成 "RTL 合法 47 vs SSOT 45" 的口径差 (C8)。v3.4 起 pkg 与 decoder 一致。
// 子操作码 subop = inst_word[15:12], 共 7 种:
//   0=LONG_MSP 1=LONG_QFT 2=LONG_QWT 3=LONG_TTC 4=LONG_RABI 5=LONG_WATT 6=LONG_ADD2
// 0x80 = PHASE3 2-word 变长 (imm = 载荷整字); 0x81 = PHASE4 声明长度 (K=[11:8] 载荷数)
`define OP_GWIDE    8'h80   // GOLDEN WIDE  (PHASE3): 2-word 变长
`define OP_GWIDE3   8'h81   // GOLDEN WIDE3 (PHASE4): 声明长度, K=[11:8]

// ── ROUTE A: the two measured ISA enhancements (2026-10-15) ─────────────────
// Both fix defects that were MEASURED, not supposed:
//   XACC -- acc_clr is declared in qis_alu.v and assigned 0 but asserted by NO arm, so an
//           accumulation could never restart.  Measured cost: 33 independent dot products
//           needed 33 invocations (534 instructions, 666 cycles) where a clearable
//           accumulator gives 1 invocation, 538 cycles -- 128 cycles, about 19%.
//   WDOT -- WCONV is a lagged SELF-correlation with no weight operand and EWSUM sums all
//           16 lanes with EQUAL weight, so no wave instruction could form a weighted sum.
//           WCONV's products are additionally UNSIGNED, which on two's-complement lanes is
//           invalid rather than merely imprecise.
// These two bytes were verified free on four independent criteria (SSOT, decoder, compiler,
// and a decoder-aware scan of 1193 magic-verified .qis2 artifacts).  Both map to alu_op
// values 6'h20/6'h21, which exist only because alu_op was widened from 5 to 6 bits: the
// 5-bit space was 31/31 saturated and its one free value, 4'hF, is the v3.4 broadcast
// selector that qis_decoder.v:7 explicitly forbids reusing.
`define OP_XACC     8'h82   // 可清零累加器: gpr[rd]=acc; imm[0]=1 -> 清零
`define OP_WDOT     8'h86   // 带权跨 lane 归约: acc += sum_l b_w[16l+:16]*psi_re[16l+:16]
`define GW_MSP    4'h0
`define GW_QFT    4'h1
`define GW_QWT    4'h2
`define GW_TTC    4'h3
`define GW_RABI   4'h4
`define GW_WATT   4'h5
`define GW_ADD2   4'h6

// ── SCALAR 标量 ALU (4 条) — v3.1 新增, 与软件栈统一 ──
`define OP_PASS     8'h90   // SCALAR 透传
`define OP_ADD      8'h94   // SCALAR 加法
`define OP_MUL      8'h98   // SCALAR 乘法
`define OP_MAX      8'h9C   // SCALAR 最大

// ── HYBRID 混合进制族 (6 条) — v3.3 新增, 与 hybrid_radix 方案对齐 ──
`define OP_HADD     8'h95   // HYBRID 大进制加法 (superdigit 流, PPC 前缀进位)
`define OP_HMUL     8'h99   // HYBRID 对数域乘法 (指数相加)
`define OP_HMAC     8'h9D   // HYBRID 整平 MAC (定点累加, 0 LUT)
`define OP_HPACK    8'h9E   // HYBRID 四域符号打包 (E/T/M/P -> superdigit)
`define OP_HUNPACK  8'h9F   // HYBRID superdigit 解包 (-> E/T/M/P)
`define OP_H2LOG    8'h92   // HYBRID 转对数域 (宽尾数编码)

// ── SYS 系统 (v3.4: 7 条) ──
`define OP_BARRIER  8'hF0   // SYS 屏障
`define OP_NOP      8'hF1   // SYS 空操作
`define OP_NUKE     8'hF2   // v3.4: SYS 核销 (QSL `nuke`)
`define OP_DUMP     8'hF3   // v3.4: SYS 状态转储 (QSL `dump`)
// 0xF4 保留 (llvm_qis_backend 曾误用 0xF4 作 NOP — C13 已修)
`define OP_ASSERT   8'hF5   // v3.4: SYS 断言 (QSL `assert`)
`define OP_VERIFY   8'hF6   // v3.4: SYS 校验点 (QSL `verify`)
`define OP_HLT      8'hFF   // SYS 停机

// ── SEC 安全指令族 (6 条) — v3.2 新增 ──
// 对应三大威胁域: 神经网络注入 / 网络锁定泄露 / 动态量子攻防
// 详见 QIS_Full_ISA_Coq.v 第 15 节形式化证明
`define OP_SEC_HMAC    8'hA0   // SEC 权重完整性 HMAC (反 ONEFLIP 单比特后门)
`define OP_SEC_INTENT  8'hA4   // SEC 意图边界校验 (反 Prompt Injection, 4 层语义鸿沟)
`define OP_SEC_FILTER  8'hA8   // SEC 输出范围过滤 (反数据泄露/URL 隐写通道)
`define OP_PQC_KEM     8'hB0   // SEC 后量子密钥封装 (Kyber, 反 Harvest-Now-Decrypt-Later)
`define OP_PQC_SIGN    8'hB4   // SEC 后量子签名验证 (Dilithium, 供应链完整性)
`define OP_QKD_DETECT  8'hB8   // SEC QKD 窃听检测 (反眩光致盲攻击, 285km→10km)

// ── WOPX 波场扩展族 (4 条) — v3.4 新增 (决策 B: 需要波场) ──
// WCONV2D/WPOOL2D/WNORM2D 原经 encode_mop_2d(4/5/6) 发射到 0x28/0x2A/0x2C,
// 与 MOP 的 MAC/MMA 撞车 (且 0x2A 还与 QOP 的 ifft 撞车)。v3.4 起独占 0xCx。
// 4B 定长: b0=opcode, b1=kps(核/池化步长), b2=rows, b3=cols
`define OP_WCONV2D  8'hC0   // WOPX 二维波卷积
`define OP_WPOOL2D  8'hC1   // WOPX 二维波池化
`define OP_WNORM2D  8'hC2   // WOPX 二维波归一化
`define OP_WMIX     8'hC3   // WOPX 波混叠 (1D, 原 encode_wop(3,...) 挤在 0x1C=WNORM)

// ── EWOP 扩展波操作族 (3 条) — v3.4 新增 (决策 C: 补全 EWOP) ──
// 8B 定长 (2 字): b0=opcode, b1=src_a[5:0], b2=dst[2:0], b3=src_b[5:0],
//                 b4=子操作码回显, b5=dim_hi, b6=dim_lo, b7=pad
// 取代 v2.1 的 0x2E (仅存在于 Python 解码面, RTL/pkg 皆无 → 真实产物 13 条非法)。
`define OP_EWADD    8'hD0   // EWOP 波场逐元加 (WADD)
`define OP_EWMUL    8'hD1   // EWOP 波场逐元乘 (WMUL)
`define OP_EWSUM    8'hD2   // EWOP 波场归约和 (WSUM)

// ── MOPX 矩阵扩展族 (4 条) — v3.4 新增 ──
// QSL 的 MQX/MMV/MCL/MTR 在 SSOT 的 MOP(MSP/MRT/MAC/MMA) 里没有对应槽位,
// 原经 encode_mop 的 bits[3:1] 发射到 0x22/0x26/0x2A 等未定义字节。
`define OP_MQX      8'hE0   // MOPX 矩阵量子交换 (block = b)
`define OP_MMV      8'hE1   // MOPX 矩阵搬移 (src/dst/size)
`define OP_MCL      8'hE2   // MOPX 矩阵簇选择 (cluster)
`define OP_MTR      8'hE3   // MOPX 矩阵转置/重排 (src/dst/size)
// 0xE4~0xEB 保留
// 0xEC/0xED/0xEE: wop-llvm 内部伪操作 (COPY/REG_SEQ/UNDEF), 永不发射到二进制

// ── v4.0 QSYN 核量子协同族 (10 条) — 经 0xF4 前缀进入 ──
// PAGE0 的 16 个高半字节已全部分配完, v4 无法在同一页内扩展, 故用 0xF4 作转义前缀,
// 把操作码空间扩一个字节。这比"新开一页 + 页状态机"更安全: 不需要新增页状态寄存器,
// 也就没有页状态泄漏导致后续指令全译错的风险。
`define OP_V4_PREFIX   8'hF4   // v4 协同族前缀 (8B 变长, 本身不是指令)

`define QSYN_QMEASZ_B   8'h00  // 测量 qreg → 写 xreg → 条件分支        (C2)
`define QSYN_QMOV_Q2X   8'h01  // 测量结果 → 经典寄存器                 (C1)
`define QSYN_QMOV_X2Q   8'h02  // 经典寄存器 → 量子旋转角参数           (C1)
`define QSYN_QEPR_ALLOC 8'h03  // 申请 EPR 对 (可跨节点), 返回句柄      (C3)
`define QSYN_QEPR_FREE  8'h04  // 释放 EPR 句柄                         (C3)
`define QSYN_QEPR_CX    8'h05  // 跨节点受控门, 消耗 1 对 EPR           (C3)
`define QSYN_QCSR_RD    8'h06  // 读域亲和/协同 CSR                     (C4)
`define QSYN_QCSR_WR    8'h07  // 写域亲和/协同 CSR                     (C4)
`define QSYN_QDELEG     8'h08  // 委托量子块到 VQPU 节点                (C4)
`define QSYN_QRECV      8'h09  // 回收委托结果                          (C4)
`define QSYN_PAGE_EXT   8'hFF  // 保留: 引出页选择字节, 供未来第二页使用 (非指令)

// ── 延迟表 (周期) ──
`define LAT_QQ      3
`define LAT_QFT     8
`define LAT_QWT     6
`define LAT_QENT    2
`define LAT_WSHIFT  2    // 架构预算值, 待综合/实测回填 (一次 16-lane 置换)
`define LAT_WCONV   4
`define LAT_WATT    8
`define LAT_WPOOL   3
`define LAT_WNORM   2
`define LAT_MSP     5
`define LAT_MRT     4
`define LAT_MAC     12
`define LAT_MMA     16
`define LAT_TTC     4
`define LAT_TTM     6
`define LAT_TTQ     8
`define LAT_POP_POE 3
`define LAT_POP_PTR 2
`define LAT_POP_PQC 4
`define LAT_EMQ_RABI 5
`define LAT_EMQ_CPMG 6
`define LAT_BEQ      1
`define LAT_BNE      1
`define LAT_JMP      1
`define LAT_JAL      1
`define LAT_LD       2
`define LAT_ST       1
`define LAT_PASS    2
`define LAT_ADD     3
`define LAT_MUL     3
`define LAT_MAX     3
// ROUTE A (2026-10-15).  XACC is an accumulator read-and-maybe-clear, so it is priced like MAC;
// WDOT is a 16-lane weighted reduce into the accumulator, priced like MMA.  BOTH ARE BUDGETS, not
// measured gate delays -- the surrounding LAT_* block says the same of every value in it
// ("架构预算值, 待综合/实测回填"), and yosys cannot currently reach this design at all because
// qis_alu.v:98 still fails on a non-constant loop bound.
`define LAT_XACC    12
`define LAT_WDOT    16
`define LAT_BARRIER 1
`define LAT_NOP     1
`define LAT_HLT     1
// ── v3.4 新增指令延迟 (架构预算值, 待综合/实测回填) ──
// 与既有表同口径: 均为"黄金核模型预算", 非实测门级延迟。
`define LAT_QLOAD   2    // 波场装载 (一次性 psi 填充)
`define LAT_QFFT    8    // 与 LAT_QFT 同阶 (N 点蝶形)
`define LAT_QIFFT   8
`define LAT_QSIN    4    // 查表 + 插值
`define LAT_QCOS    4
`define LAT_QEXP    5
`define LAT_QENERGY 4    // 归约树 (log2 N)
`define LAT_QPHASE  4
`define LAT_QRD     6
`define LAT_QRN     3
`define LAT_WCONV2D 8    // 2D 滑窗 (k×k 乘加)
`define LAT_WPOOL2D 4
`define LAT_WNORM2D 3
`define LAT_WMIX    3
`define LAT_EWADD   3    // 8B 指令: 逐元 + 写回
`define LAT_EWMUL   4
`define LAT_EWSUM   4
`define LAT_MQX     5
`define LAT_MMV     4
`define LAT_MCL     3
`define LAT_MTR     6
// ── v4.0 QSYN 延迟 ──
`define LAT_QS_MEASZ 4    // 测量 + 分支 (含测量塌缩开销)
`define LAT_QS_MOV   2    // 跨域搬 (qreg ↔ xreg)
`define LAT_QS_EPR   6    // EPR 申请/释放/跨节点受控门
`define LAT_QS_CSR   2    // CSR 读写
`define LAT_QS_DELEG 8    // 委托/回收量子块
`define LAT_NUKE    1
`define LAT_DUMP    1
`define LAT_ASSERT  1
`define LAT_VERIFY  1
`define LAT_GWIDE   1    // 变长族控制字本身不占 ALU 拍 (载荷折叠在 IF 完成)
// ── SEC 安全指令延迟 (v3.2) ──
`define LAT_SEC_HMAC    10   // HMAC-SHA256 单 pass
`define LAT_HADD        1    // HYBRID 大进制加法 (组合 PPC)
`define LAT_HMUL        2    // HYBRID 对数乘法 (指数加+尾数乘)
`define LAT_HMAC        3    // HYBRID MAC (乘+定点累加)
`define LAT_HPACK       1    // HYBRID 打包 (组合)
`define LAT_HUNPACK     1    // HYBRID 解包 (组合)
`define LAT_H2LOG       2    // HYBRID 对数编码
`define LAT_SEC_INTENT  4    // 意图分类 + 边界判定
`define LAT_SEC_FILTER  3    // 范围裁剪
`define LAT_PQC_KEM     32   // Kyber-768 等效周期
`define LAT_PQC_SIGN    40   // Dilithium-3 等效周期
`define LAT_QKD_DETECT  8    // QBER 抽样 + 阈值判定

// ── 指令族判断 ──
// v3.4 修正 (C7/C16): 原先 QOP/WOP/MOP/TOP 用 2-bit、POP/EMQ/BRH/SYS 用 3-bit,
// 宽度口径混乱; 且 FAMILY_SYS 写成 3'b111 = 0x7, 而 0x7 实际是 LSU(LD/ST),
// 真正的 SYS 在 0xF。现统一为 4-bit 高半字节, 与"高半字节=族"的编码约定一致。
// 数值上除 SYS 外全部等价 (2'b01 == 4'h1), 故不影响既有解码行为。
`define FAMILY_QOP    4'h0
`define FAMILY_WOP    4'h1
`define FAMILY_MOP    4'h2
`define FAMILY_TOP    4'h3
`define FAMILY_POP    4'h4
`define FAMILY_EMQ    4'h5
`define FAMILY_BRH    4'h6
`define FAMILY_LSU    4'h7   // v3.4 新增 (原缺失; 0x7 被 FAMILY_SYS 冒领)
`define FAMILY_GWIDE  4'h8   // v3.4 新增: GOLDEN WIDE 变长族
`define FAMILY_SCALAR 4'h9
`define FAMILY_HYBRID 4'h9   // v3.4 新增: HYBRID 与 SCALAR 共享 0x9, 依低半字节区分
`define FAMILY_SEC    4'hA   // v3.2: 安全指令族 (0xAx)
`define FAMILY_SEC_B  4'hB   // v3.4 新增: PQC/QKD 段 (0xBx)
`define FAMILY_WOPX   4'hC   // v3.4 新增: 波场扩展族 (2D 波场 + WMIX)
`define FAMILY_EWOP   4'hD   // v3.4 新增: 扩展波操作族 (8B 指令)
`define FAMILY_MOPX   4'hE   // v3.4 新增: 矩阵扩展族
`define FAMILY_SYS    4'hF   // v3.4 修正: 原 3'b111 = 0x7 指向 LSU, 实为 0xF
`define FAMILY_QSYN   4'hF   // v4.0: QSYN 与 SYS 共享 0xF 半字节, 依 is_qsyn 限定符区分
                             //       (同 SCALAR/HYBRID 共享 0x9 的既有范式)

// ── 5 域接口 (P/E/M/Q/Th) ──
`define QTM_DOMAIN_P  3'd0   // 光子域
`define QTM_DOMAIN_E  3'd1   // 电子域
`define QTM_DOMAIN_M  3'd2   // 磁域
`define QTM_DOMAIN_Q  3'd3   // 量子域
`define QTM_DOMAIN_TH 3'd4   // 热域

// ── 12 步 FSM_5D 状态 ──
`define FSM_5D_IDLE         4'd0
`define FSM_5D_P_ABSORB     4'd1
`define FSM_5D_P_TO_E       4'd2
`define FSM_5D_E_TUNNEL     4'd3
`define FSM_5D_E_TO_M       4'd4
`define FSM_5D_M_UPDATE     4'd5
`define FSM_5D_M_TO_Q       4'd6
`define FSM_5D_Q_EVOLVE     4'd7
`define FSM_5D_Q_DECOHERE   4'd8
`define FSM_5D_TH_DISSIPATE 4'd9
`define FSM_5D_COUPLE       4'd10
`define FSM_5D_CHECKPOINT   4'd11

// ── 3 种耦合模式 ──
`define COUPLING_FINE         2'd0   // 1 ps 步长
`define COUPLING_COARSE       2'd1   // 10 ps 步长
`define COUPLING_FASTFEEDBACK 2'd2   // 100 fs 步长

// ── 3 波长 (P 域) ──
`define WAVELENGTH_850  2'd0
`define WAVELENGTH_1310 2'd1
`define WAVELENGTH_1550 2'd2

// ── 7 域特异化 (PCU 任务分配) ──
`define DOMAIN_RENDER    3'd0
`define DOMAIN_COMPUTE   3'd1
`define DOMAIN_NETWORK   3'd2
`define DOMAIN_STORAGE   3'd3
`define DOMAIN_TRANSLATE 3'd4
`define DOMAIN_SYSTEM    3'd5
`define DOMAIN_AI        3'd6

// ═══════════════════════════════════════════════════════════════
//  CU 运算单元 (从 dewdrop.v 合并) — 复数量子化运算
//  4 种运算: PASS/ADD/MUL/MAX
// ═══════════════════════════════════════════════════════════════
`define CU_OP_PASS    3'd0   // out = a
`define CU_OP_ADD     3'd1   // out = a + b (complex add)
`define CU_OP_MUL     3'd2   // out = a * b (complex multiply, Q8.8)
`define CU_OP_MAX     3'd3   // out = max(|a|, |b|)

// ═══════════════════════════════════════════════════════════════
//  隧道层 (从 cru_tunnel.v 合并) — TTC/TMR/TQC 三指令复合
//  3级流水线: 势垒查表 → 隧穿计算 → 输出归一化
// ═══════════════════════════════════════════════════════════════
`define TUNNEL_OP_TTC  2'd0   // 量子态 → 隧穿电流/电压双向转换
`define TUNNEL_OP_TMR  2'd1   // 隧道电流读取 → 恢复量子态
`define TUNNEL_OP_TQC  2'd2   // 双量子比特隧穿耦合

// ── 势垒参数 ──
`define BARRIER_H_W   8       // 势垒高度宽度
`define TUNNEL_T_W    8       // 透射概率
`define TUNNEL_PREC_W 3       // 精度等级

// ═══════════════════════════════════════════════════════════════
//  SEC 安全指令族参数 (v3.2)
//  对应三大威胁域:
//    A. 神经网络注入域 (ONEFLIP / Prompt Injection / 数据投毒)
//    B. 网络锁定泄露 (AI Kill Chain / URL 隐写 / 供应链 250 文档)
//    C. 动态量子攻防 (Harvest-Now-Decrypt-Later / 眩光致盲)
// ═══════════════════════════════════════════════════════════════

// ── A. 反 ONEFLIP: 权重 HMAC 比特翻转检测 ──
`define SEC_HMAC_TAG_W    32      // HMAC 标签宽度 (位)
`define SEC_HMAC_FLIP_THRESHOLD 1 // 触发告警的比特翻转数 (ONEFLIP=1)

// ── A. 反 Prompt Injection: 4 层语义鸿沟判定 ──
`define SEC_INTENT_GAP    4'd0   // 意图鸿沟: 用户真实意图 vs 输入指令
`define SEC_BOUNDARY_GAP  4'd1   // 边界鸿沟: 系统指令 vs 用户数据
`define SEC_TRUST_GAP     4'd2   // 信任鸿沟: 无内置信任等级
`define SEC_CAUSAL_GAP    4'd3   // 因果鸿沟: 不理解执行后果
`define SEC_INTENT_SAFE   4'h0   // 判定结果: 安全
`define SEC_INTENT_BLOCK  4'h1   // 判定结果: 阻断

// ── B. 反数据泄露: 输出范围过滤 ──
`define SEC_FILTER_ALLOW  1'b0   // 输出在白名单范围
`define SEC_FILTER_BLOCK  1'b1   // 输出越界, 触发沙箱隔离

// ── C. PQC 参数 (NIST SP 800-208 标准化) ──
`define PQC_KEM_KYBER768   3'd0   // 格密码 KEM
`define PQC_KEM_CLASSIC    3'd1   // 编码密码 McEliece
`define PQC_SIGN_DILITHIUM3 3'd0  // 格密码签名
`define PQC_SIGN_SPHINCS   3'd1   // 哈希签名

// ── C. QKD 窃听检测: QBER 阈值 ──
`define QKD_QBER_SAFE      8'd11   // 安全阈值 11% (BB84)
`define QKD_QBER_BLIND_THRESHOLD 8'd50  // 眩光致盲攻击特征: QBER≥50%
`define QKD_DIST_SAFE_KM   16'd285 // 理想安全距离 285km
`define QKD_DIST_BLIND_KM  16'd10  // 致盲后骤降至 10km

`endif  // QIS_PKG_VH
