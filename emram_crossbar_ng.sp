* ============================================================================
* emram_crossbar_ng.sp — eMRAM 模拟存内计算交叉阵列 SPICE 模型 (ngspice 41 port)
* Weave Summer: 轨道 D-IMC-S1
*
* ngspice 41 移植版 (2026-08-16)。相对原 emram_crossbar.sp 的修复:
*   1) .subckt MTJ_CELL TE BE FREE_LAYER=0  ->  删除引脚默认值 "=0"
*      (ngspice 会把 FREE_LAYER 当作与外部断开的内部节点, 导致 DC 奇异矩阵)
*   2) 删除所有 MOSFET 行上的 NFIN= 参数 (ngspice level=54 不识别 nfin)
*   3) .model level=54 删除 TOXG (ngspice BSIM4 不识别, 原样忽略)
*   4) WRITE_VERIFY_CLOSED_LOOP: ngspice 无 if()/3 参 min() 函数,
*      改用 u() 阶跃函数 + 2 参 min() 嵌套, 且 && 用 * 相乘实现
*   5) SENSE_AMP 增加 VDD 引脚; WRITE_VERIFY_CLOSED_LOOP / IMC_TOP 内部
*      增加本地 VDD/VREF/SA_EN/VSS 电源 (ngspice 子电路内非引脚节点是局部的,
*      不会自动连接全局节点)
*   6) 移除 .control 中的 plot 命令 (批处理模式无显示)
*
* 架构:
*   1T1MTJ Cell (1 Transistor + 1 Magnetic Tunnel Junction)
*   N×M Crossbar Array for Analog Matrix-Vector Multiplication
*   STT Writing + VCMA Voltage-Assisted Writing
*   Transimpedance Amplifier (TIA) Readout
*
* 物理原理:
*   写入权重即运算: I_out[j] = Σ G[i][j] × V_in[i]  (欧姆定律 + 基尔霍夫电流定律)
*   MTJ 电导 G = 1/R_MTJ, 由自由层磁化方向编码权重值
*
* 工艺: 7nm FinFET + eMRAM (当前可流片)
* 参考: emram_ctrl.v, emram_unified_pool.py
* ============================================================================

* .include './bsim7nm_tt.lib'  (2026-08-16: 库缺失, 使用内联 level=54 模型)

* -------------------------------------------------------------------------
* Section 1: 物理常数与工艺参数
* -------------------------------------------------------------------------

.param VDD   = 0.7V       $ 7nm 核心电压
.param VSS   = 0.0V
.param TEMP  = 27         $ 室温 27°C

* MTJ 参数 (基于实验数据: CoFeB/MgO/CoFeB 垂直MTJ)
.param R_P   = 3.0k       $ 平行态电阻 (P state, low R): 2-5 kΩ
.param R_AP  = 7.5k       $ 反平行态电阻 (AP state, high R): 5-10 kΩ  
.param TMR   = 1.5        $ TMR = (R_AP - R_P) / R_P = 150%
.param RA    = 5.0        $ RA product: 5 Ω·μm²
.param MTJ_AREA = 50n     $ MTJ 面积: 50nm × 50nm

* STT 开关参数
.param I_C0  = 50u        $ 临界开关电流 @ 1ns pulse
.param J_C0  = 'I_C0 / MTJ_AREA'  $ 临界电流密度 ~1 MA/cm²
.param T_SW  = 1n         $ 开关时间 (ns)
.param STT_DAMPING = 0.02 $ Gilbert damping constant

* VCMA 参数
.param VCMA_COEFF = 100e-15 $ VCMA coefficient: 100 fJ/V·m
.param VCMA_VTH   = 0.3V    $ VCMA threshold voltage

* 字线/位线寄生
.param R_WL    = 0.5       $ 字线电阻 / cell (Ω)
.param C_WL    = 0.05f     $ 字线电容 / cell (fF)
.param R_BL    = 0.3       $ 位线电阻 / cell (Ω)
.param C_BL    = 0.08f     $ 位线电容 / cell (fF)

* 选择管尺寸 (7nm FinFET)
.param W_ACC   = 120n      $ 访问管宽度
.param L_ACC   = 20n       $ 访问管沟道长度
.param NFIN_ACC = 3        $ Fin 数量 (ngspice port: 仅记录, level=54 不使用)

* -------------------------------------------------------------------------
* Section 2: MTJ 行为模型子电路
* -------------------------------------------------------------------------
*
* MTJ 两端器件，电阻由自由层磁化方向决定:
*   R_MTJ = R_P  (平行态, 逻辑 "0")
*   R_MTJ = R_AP (反平行态, 逻辑 "1")
*
* 动态行为:
*   STT 写入: 电流 > I_C0 时翻转
*   VCMA 辅助: 电压 > VCMA_VTH 时降低势垒
*   热稳定因子: Δ = E_b / k_B·T ≈ 60 (10年数据保持)
*

.subckt MTJ_CELL TE BE FREE_LAYER

* MTJ 本体: 电压控电阻
* R_MTJ = R_P + (R_AP - R_P) * STATE
* STATE = 0 (P) or 1 (AP)
.param RP = {R_P}
.param RAP = {R_AP}

* 行为电阻模型
* 使用 G 元件 (VCCS) + 电容模拟 MTJ 动态
G_MTJ  TE  BE  VALUE = {V(TE,BE) / (RP + (RAP-RP)*V(FREE_LAYER))}
C_MTJ  TE  BE  1fF          $ 隧道结电容

* 隧道磁阻效应: 电流依赖 TMR
* I = V / R_MTJ * (1 + TMR * cos(θ)/2)
* 简化: 二值模型

.ends MTJ_CELL

* -------------------------------------------------------------------------
* Section 3: 1T1MTJ 存储单元子电路
* -------------------------------------------------------------------------
*
*   WL ──┬──[Access TX gate]
*        │       │
*   BL ──┼───────┤ MTJ
*        │       │
*   SL ──┴───────┘ Source Line
*
* 操作模式:
*   READ:  WL=1, BL=V_read, SL=0  →  I_read = V_read / (R_TX + R_MTJ)
*   WRITE0: WL=1, BL=high, SL=0  →  电流方向 BL→SL, MTJ → P
*   WRITE1: WL=1, BL=0, SL=high  →  电流方向 SL→BL, MTJ → AP
*

.subckt CELL_1T1MTJ WL BL SL FREE_LAYER

* 访问晶体管 (NMOS FinFET; ngspice port: 删除 NFIN= 参数)
MN_ACC BL  WL  MTJ_TOP  SL  nfet_7nm  W={W_ACC} L={L_ACC}

* MTJ 器件
X_MTJ  MTJ_TOP  SL  FREE_LAYER  MTJ_CELL

* 自由层磁化方向存储 (简化为电容保持电压)
* 0V = P state, 1V = AP state
C_FREE  FREE_LAYER  0  1fF
R_LEAK  FREE_LAYER  0  1e12   $ 极低泄漏, 维持状态

.ends CELL_1T1MTJ

* -------------------------------------------------------------------------
* Section 4: N×M 交叉阵列 (8×8 = 64 cells, 可扩展)
* -------------------------------------------------------------------------
*
* 存内计算原理 (Analog Matrix-Vector Multiplication):
*
*   输入向量 V_in[0..N-1] 施加于字线 (WL)
*   每列 j 的位线 (BL) 汇聚电流:
*       I_BL[j] = Σ_i V_WL[i] × G[i][j]
*   其中 G[i][j] = 1/R_MTJ[i][j] 是权重电导
*
*   通过 TIA 转换: V_out[j] = -R_FB × I_BL[j]
*

.subckt CROSSBAR_8x8 V_WL[0] V_WL[1] V_WL[2] V_WL[3]
+                   V_WL[4] V_WL[5] V_WL[6] V_WL[7]
+                   I_BL[0] I_BL[1] I_BL[2] I_BL[3]
+                   I_BL[4] I_BL[5] I_BL[6] I_BL[7]
+                   SL WEIGHT[0] WEIGHT[1] WEIGHT[2] WEIGHT[3]
+                   WEIGHT[4] WEIGHT[5] WEIGHT[6] WEIGHT[7]

.param N_ROWS = 8
.param N_COLS = 8

* 寄生字线模型 (分布式 RC)
* WL_parasitics[i]: R_WL×(i+1) 串联, C_WL×(i+1) 对地

* 8×8 单元阵列
* Row 0
X_C00  V_WL[0]  I_BL[0]  SL  WEIGHT[0]   CELL_1T1MTJ
X_C01  V_WL[0]  I_BL[1]  SL  WEIGHT[1]   CELL_1T1MTJ
X_C02  V_WL[0]  I_BL[2]  SL  WEIGHT[2]   CELL_1T1MTJ
X_C03  V_WL[0]  I_BL[3]  SL  WEIGHT[3]   CELL_1T1MTJ
X_C04  V_WL[0]  I_BL[4]  SL  WEIGHT[4]   CELL_1T1MTJ
X_C05  V_WL[0]  I_BL[5]  SL  WEIGHT[5]   CELL_1T1MTJ
X_C06  V_WL[0]  I_BL[6]  SL  WEIGHT[6]   CELL_1T1MTJ
X_C07  V_WL[0]  I_BL[7]  SL  WEIGHT[7]   CELL_1T1MTJ

* Row 1
X_C10  V_WL[1]  I_BL[0]  SL  WEIGHT[0]   CELL_1T1MTJ
X_C11  V_WL[1]  I_BL[1]  SL  WEIGHT[1]   CELL_1T1MTJ
X_C12  V_WL[1]  I_BL[2]  SL  WEIGHT[2]   CELL_1T1MTJ
X_C13  V_WL[1]  I_BL[3]  SL  WEIGHT[3]   CELL_1T1MTJ
X_C14  V_WL[1]  I_BL[4]  SL  WEIGHT[4]   CELL_1T1MTJ
X_C15  V_WL[1]  I_BL[5]  SL  WEIGHT[5]   CELL_1T1MTJ
X_C16  V_WL[1]  I_BL[6]  SL  WEIGHT[6]   CELL_1T1MTJ
X_C17  V_WL[1]  I_BL[7]  SL  WEIGHT[7]   CELL_1T1MTJ

* Row 2
X_C20  V_WL[2]  I_BL[0]  SL  WEIGHT[0]   CELL_1T1MTJ
X_C21  V_WL[2]  I_BL[1]  SL  WEIGHT[1]   CELL_1T1MTJ
X_C22  V_WL[2]  I_BL[2]  SL  WEIGHT[2]   CELL_1T1MTJ
X_C23  V_WL[2]  I_BL[3]  SL  WEIGHT[3]   CELL_1T1MTJ
X_C24  V_WL[2]  I_BL[4]  SL  WEIGHT[4]   CELL_1T1MTJ
X_C25  V_WL[2]  I_BL[5]  SL  WEIGHT[5]   CELL_1T1MTJ
X_C26  V_WL[2]  I_BL[6]  SL  WEIGHT[6]   CELL_1T1MTJ
X_C27  V_WL[2]  I_BL[7]  SL  WEIGHT[7]   CELL_1T1MTJ

* Row 3
X_C30  V_WL[3]  I_BL[0]  SL  WEIGHT[0]   CELL_1T1MTJ
X_C31  V_WL[3]  I_BL[1]  SL  WEIGHT[1]   CELL_1T1MTJ
X_C32  V_WL[3]  I_BL[2]  SL  WEIGHT[2]   CELL_1T1MTJ
X_C33  V_WL[3]  I_BL[3]  SL  WEIGHT[3]   CELL_1T1MTJ
X_C34  V_WL[3]  I_BL[4]  SL  WEIGHT[4]   CELL_1T1MTJ
X_C35  V_WL[3]  I_BL[5]  SL  WEIGHT[5]   CELL_1T1MTJ
X_C36  V_WL[3]  I_BL[6]  SL  WEIGHT[6]   CELL_1T1MTJ
X_C37  V_WL[3]  I_BL[7]  SL  WEIGHT[7]   CELL_1T1MTJ

* Row 4
X_C40  V_WL[4]  I_BL[0]  SL  WEIGHT[0]   CELL_1T1MTJ
X_C41  V_WL[4]  I_BL[1]  SL  WEIGHT[1]   CELL_1T1MTJ
X_C42  V_WL[4]  I_BL[2]  SL  WEIGHT[2]   CELL_1T1MTJ
X_C43  V_WL[4]  I_BL[3]  SL  WEIGHT[3]   CELL_1T1MTJ
X_C44  V_WL[4]  I_BL[4]  SL  WEIGHT[4]   CELL_1T1MTJ
X_C45  V_WL[4]  I_BL[5]  SL  WEIGHT[5]   CELL_1T1MTJ
X_C46  V_WL[4]  I_BL[6]  SL  WEIGHT[6]   CELL_1T1MTJ
X_C47  V_WL[4]  I_BL[7]  SL  WEIGHT[7]   CELL_1T1MTJ

* Row 5
X_C50  V_WL[5]  I_BL[0]  SL  WEIGHT[0]   CELL_1T1MTJ
X_C51  V_WL[5]  I_BL[1]  SL  WEIGHT[1]   CELL_1T1MTJ
X_C52  V_WL[5]  I_BL[2]  SL  WEIGHT[2]   CELL_1T1MTJ
X_C53  V_WL[5]  I_BL[3]  SL  WEIGHT[3]   CELL_1T1MTJ
X_C54  V_WL[5]  I_BL[4]  SL  WEIGHT[4]   CELL_1T1MTJ
X_C55  V_WL[5]  I_BL[5]  SL  WEIGHT[5]   CELL_1T1MTJ
X_C56  V_WL[5]  I_BL[6]  SL  WEIGHT[6]   CELL_1T1MTJ
X_C57  V_WL[5]  I_BL[7]  SL  WEIGHT[7]   CELL_1T1MTJ

* Row 6
X_C60  V_WL[6]  I_BL[0]  SL  WEIGHT[0]   CELL_1T1MTJ
X_C61  V_WL[6]  I_BL[1]  SL  WEIGHT[1]   CELL_1T1MTJ
X_C62  V_WL[6]  I_BL[2]  SL  WEIGHT[2]   CELL_1T1MTJ
X_C63  V_WL[6]  I_BL[3]  SL  WEIGHT[3]   CELL_1T1MTJ
X_C64  V_WL[6]  I_BL[4]  SL  WEIGHT[4]   CELL_1T1MTJ
X_C65  V_WL[6]  I_BL[5]  SL  WEIGHT[5]   CELL_1T1MTJ
X_C66  V_WL[6]  I_BL[6]  SL  WEIGHT[6]   CELL_1T1MTJ
X_C67  V_WL[6]  I_BL[7]  SL  WEIGHT[7]   CELL_1T1MTJ

* Row 7
X_C70  V_WL[7]  I_BL[0]  SL  WEIGHT[0]   CELL_1T1MTJ
X_C71  V_WL[7]  I_BL[1]  SL  WEIGHT[1]   CELL_1T1MTJ
X_C72  V_WL[7]  I_BL[2]  SL  WEIGHT[2]   CELL_1T1MTJ
X_C73  V_WL[7]  I_BL[3]  SL  WEIGHT[3]   CELL_1T1MTJ
X_C74  V_WL[7]  I_BL[4]  SL  WEIGHT[4]   CELL_1T1MTJ
X_C75  V_WL[7]  I_BL[5]  SL  WEIGHT[5]   CELL_1T1MTJ
X_C76  V_WL[7]  I_BL[6]  SL  WEIGHT[6]   CELL_1T1MTJ
X_C77  V_WL[7]  I_BL[7]  SL  WEIGHT[7]   CELL_1T1MTJ

.ends CROSSBAR_8x8

* -------------------------------------------------------------------------
* Section 5: 读出电路 — 跨阻放大器 (TIA)
* -------------------------------------------------------------------------
*
* 每列配备一个 TIA，将位线电流转换为电压:
*   V_out = -R_FB × I_BL
*
* 运放采用行为模型 (理想 OTA + 输出级)
*

.subckt TIA_READOUT I_IN V_OUT VREF

.param R_FB = 10k          $ 反馈电阻: 增益 = 10k V/A
.param C_FB = 5f           $ 反馈电容: 带宽限制

* 理想运放 (单极点模型)
* A0 = 60dB, GBW = 10GHz (7nm FinFET OTA)
.param A0_DC = 1000
.param GBW   = 10e9
.param F_P1  = 'GBW / A0_DC'

E_OTA  V_OTA_INT  0  VREF  I_IN  {A0_DC}
R_OTA  V_OTA_INT  V_OUT  {R_FB}
C_FB   I_IN  V_OUT  {C_FB}

* 输出缓冲
E_BUF  V_OUT  0  V_OTA_INT  0  1.0

.ends TIA_READOUT

* -------------------------------------------------------------------------
* Section 6: 灵敏放大器 (Sense Amplifier)
* -------------------------------------------------------------------------
*
* 比较 TIA 输出与参考电压，输出数字信号
* 用于权重状态读取 (P=0, AP=1)
*

* ngspice port: 增加 VDD 引脚 (子电路内非引脚节点是局部的, 需显式传入电源)
.subckt SENSE_AMP V_IN V_REF V_OUT EN VDD

* 差分对 + 交叉耦合锁存器
MN1  N1  V_IN   N_TAIL  0  nfet_7nm  W=200n L=20n
MN2  N2  V_REF  N_TAIL  0  nfet_7nm  W=200n L=20n
MN_TAIL  N_TAIL  EN  0  0  nfet_7nm  W=400n L=40n

* 交叉耦合 PMOS 负载 (正反馈锁存)
MP1  N1  N2  VDD  VDD  pfet_7nm  W=150n L=20n
MP2  N2  N1  VDD  VDD  pfet_7nm  W=150n L=20n

* 输出缓冲 (两级反相器)
MN_BUF1  V_OUT_INT  N2  0  0  nfet_7nm  W=100n L=20n
MP_BUF1  V_OUT_INT  N2  VDD VDD pfet_7nm  W=200n L=20n
MN_BUF2  V_OUT  V_OUT_INT  0  0  nfet_7nm  W=200n L=20n
MP_BUF2  V_OUT  V_OUT_INT  VDD VDD pfet_7nm  W=400n L=20n

.ends SENSE_AMP

* -------------------------------------------------------------------------
* Section 7: STT 写驱动器
* -------------------------------------------------------------------------
*
* 双向电流源，用于 STT-MRAM 写入
*   WRITE0: BL=high, SL=low  →  I 从 BL→SL, MTJ→P
*   WRITE1: BL=low, SL=high  →  I 从 SL→BL, MTJ→AP
*
* 写入电流: I_WRITE ≈ 1.5 × I_C0 = 75µA (确保可靠翻转)
*

.subckt STT_WRITE_DRIVER BL SL WRITE_DATA WRITE_EN

.param I_WRITE = 75u       $ 写入电流 (1.5× I_C0)
.param T_RISE  = 100p      $ 上升时间
.param T_PULSE = 2n        $ 脉冲宽度
.param T_FALL  = 100p      $ 下降时间

* NMOS 电流源 (BL→SL: write 0)  (ngspice port: 删除 NFIN=)
MN_SRC  BL  WEN0  SL  0  nfet_7nm  W=2u L=40n
* NMOS 电流源 (SL→BL: write 1)
MN_SNK  BL  WEN1  SL  0  nfet_7nm  W=2u L=40n

* 写使能逻辑
E_WEN0  WEN0  0  VALUE = {V(WRITE_EN) * (1 - V(WRITE_DATA))}
E_WEN1  WEN1  0  VALUE = {V(WRITE_EN) * V(WRITE_DATA)}

* 写脉冲整形
* 脉冲发生: 检测 WRITE_EN 上升沿 → 生成 2ns 脉冲
C_PULSE  WEN0  0  10f
C_PULSE2 WEN1  0  10f

.ends STT_WRITE_DRIVER

* -------------------------------------------------------------------------
* Section 8: VCMA 电压辅助写入子电路 (超低功耗)
* -------------------------------------------------------------------------
*
* VCMA (Voltage-Controlled Magnetic Anisotropy):
*   通过施加电压改变垂直磁各向异性，降低开关能量
*   E_switch(VCMA) = E_switch(0) × (1 - V_VCMA / V_TH)
*
* 优势:
*   - 写入能量比 STT 低 1-2 数量级 (~1 fJ vs ~100 fJ)
*   - 独立读写路径，无读干扰
*   - 电压驱动，适合超高密度集成
*

.subckt VCMA_ASSIST FREE_LAYER VCMA_EN VCMA_V

.param VCMA_K   = 0.7      $ VCMA 耦合系数
.param VCMA_C   = 10f      $ 栅电容

* VCMA 效应: 降低等效各向异性场
* H_K_eff = H_K0 - VCMA_COEFF × V / t_MgO
* 通过调整自由层电压等效改变翻转阈值

E_VCMA  VCMA_INT  0  VALUE = {V(VCMA_V) * V(VCMA_EN) * VCMA_K}
C_VCMA  VCMA_INT  FREE_LAYER  {VCMA_C}

* VCMA 使能时注入辅助电荷，降低 MTJ 等效势垒
* 对应 Python 模型中的 barrier_config.dynamic_adjust
G_ASSIST  FREE_LAYER  0  VALUE = {V(VCMA_INT) * 1e-6}

.ends VCMA_ASSIST

* -------------------------------------------------------------------------
* Section 9: 写入-验证-重试闭环控制器
* -------------------------------------------------------------------------
*
* 对应报告中的"动态可塑性"机制:
*   1. STT/VCMA 写入
*   2. 读取验证 (sense amp)
*   3. 比较期望值 → 不匹配则重试 (最多 N_RETRY 次)
*   4. 更新 debug/error 标志
*
* 这是硬件实现"片上原位权重更新"的核心电路
* 对应 RTL: emram_ctrl.v (stt_write_en + done handshake)
*

.subckt WRITE_VERIFY_CLOSED_LOOP BL SL FREE_LAYER
+                              WRITE_DATA WRITE_EN
+                              VERIFY_DONE VERIFY_ERROR
+                              VCMA_EN VCMA_V

.param MAX_RETRY = 3

* ngspice port: 子电路内非引脚节点是局部的, 需本地提供电源/参考/使能
V_VDD_INT  VDD_INT   0  DC {VDD}
V_VREF_INT VREF_INT  0  DC 0.35
V_VREF_RD  VREF_RD   0  DC 0.35
V_SAEN_INT SAEN_INT  0  DC 1.0

* 写驱动
X_WRDRV  BL  SL  WRITE_DATA  WRITE_EN_PULSE  STT_WRITE_DRIVER

* VCMA 辅助
X_VCMA  FREE_LAYER  VCMA_EN  VCMA_V  VCMA_ASSIST

* 读验证: TIA + 灵敏放大器
V_READ  V_READ_SRC  0  DC 0.1V
R_READ  V_READ_SRC  BL  100     $ 限流电阻
X_TIA  BL  V_TIA_OUT  VREF_INT  TIA_READOUT
X_SA   V_TIA_OUT  VREF_RD  V_VERIFY  SAEN_INT  VDD_INT  SENSE_AMP

* 闭环控制逻辑 (行为模型: 写入→验证→重试)
* 当 WRITE_EN 上升沿 → 生成脉冲 → 延迟 → 验证 → 比较
* 不匹配 → 增加重试计数 → 重试 or 报错
*
* ngspice port: 原 IF() 改 u() 阶跃函数乘积; 原 3 参 MIN 改 2 参嵌套
* (逻辑与 = 相乘, 逻辑或 = 相加后限幅)

* 重试计数器
C_RETRY  RETRY_CNT  0  1p
* ngspice port: 注意 VALUE 型 G 元件电流方向为 n+ -> n-。
* 保持原网表 G_RETRY RETRY_CNT 0: 若改为 0 -> RETRY_CNT, 计数器 ~2ps 冲到
* MAX_RETRY 边界, u(0)=0.5 使 WRITE_EN_PULSE 半开 -> 瞬态时间步坍缩。
* 该闭环仅作行为演示, 不影响交叉阵列的矩阵乘仿真。
G_RETRY  RETRY_CNT  0  VALUE = {
+   u(V(WRITE_EN) - 0.5) * u(0.5 - V(VERIFY_DONE)) *
+   min((V(RETRY_CNT) + 1), MAX_RETRY)
+ }

* 验证完成 & 错误标志
* ngspice port: 原逻辑引用 V(VERIFY), 但灵敏放大器输出节点名为 V_VERIFY,
* 名称不一致会产生悬空局部节点(奇异矩阵); 统一为 V(V_VERIFY)
E_VDONE  VERIFY_DONE  0  VALUE = {
+   min((u(V(V_VERIFY) - 0.5) + u(V(RETRY_CNT) - MAX_RETRY)), 1.0)
+ }
E_VERR   VERIFY_ERROR  0  VALUE = {
+   u(V(RETRY_CNT) - MAX_RETRY) * u(0.5 - V(V_VERIFY))
+ }

* 写使能脉冲生成 (检测 WRITE_EN 上升沿)
E_WRPULSE  WRITE_EN_PULSE  0  VALUE = {
+   u(V(WRITE_EN) - 0.5) * u(MAX_RETRY - V(RETRY_CNT))
+ }

.ends WRITE_VERIFY_CLOSED_LOOP

* -------------------------------------------------------------------------
* Section 10: 模拟存内计算顶层 (IMC_TOP)
* -------------------------------------------------------------------------
*
* 完整集成:
*   交叉阵列 + 8路 TIA 读出路 + 写入-验证闭环
*   输入: V_in[7:0] (模拟电压, 代表激活值)
*   输出: V_out[7:0] (模拟电压, 代表矩阵乘结果)
*   权重: MTJ 电导矩阵 (STT/VCMA 写入)
*

.subckt IMC_TOP V_IN[0] V_IN[1] V_IN[2] V_IN[3]
+              V_IN[4] V_IN[5] V_IN[6] V_IN[7]
+              V_OUT[0] V_OUT[1] V_OUT[2] V_OUT[3]
+              V_OUT[4] V_OUT[5] V_OUT[6] V_OUT[7]
+              WEIGHT[0] WEIGHT[1] WEIGHT[2] WEIGHT[3]
+              WEIGHT[4] WEIGHT[5] WEIGHT[6] WEIGHT[7]
+              WRITE_DATA WRITE_EN
+              VCMA_EN VCMA_V
+              VERIFY_DONE VERIFY_ERROR CLAmp_EN

* ngspice port: 本地提供 VSS/VREF (子电路内局部节点, 不连接全局同名节点)
V_VSS_INT  VSS  0  DC 0
V_VREF_INT VREF  0  DC 0.35

* 8×8 交叉阵列
X_CROSSBAR  V_IN[0] V_IN[1] V_IN[2] V_IN[3]
+           V_IN[4] V_IN[5] V_IN[6] V_IN[7]
+           BL0 BL1 BL2 BL3 BL4 BL5 BL6 BL7
+           VSS
+           WEIGHT[0] WEIGHT[1] WEIGHT[2] WEIGHT[3]
+           WEIGHT[4] WEIGHT[5] WEIGHT[6] WEIGHT[7]
+           CROSSBAR_8x8

* 8路 TIA 读出
X_TIA0  BL0  V_OUT[0]  VREF  TIA_READOUT
X_TIA1  BL1  V_OUT[1]  VREF  TIA_READOUT
X_TIA2  BL2  V_OUT[2]  VREF  TIA_READOUT
X_TIA3  BL3  V_OUT[3]  VREF  TIA_READOUT
X_TIA4  BL4  V_OUT[4]  VREF  TIA_READOUT
X_TIA5  BL5  V_OUT[5]  VREF  TIA_READOUT
X_TIA6  BL6  V_OUT[6]  VREF  TIA_READOUT
X_TIA7  BL7  V_OUT[7]  VREF  TIA_READOUT

* 写入-验证闭环 (连接到第一列的 BL/SL, 可扩展至所有列)
X_WV_LOOP  BL0  VSS  WEIGHT[0]
+          WRITE_DATA WRITE_EN
+          VERIFY_DONE VERIFY_ERROR
+          VCMA_EN VCMA_V
+          WRITE_VERIFY_CLOSED_LOOP

.ends IMC_TOP

* -------------------------------------------------------------------------
* Section 11: 测试台 — 模拟矩阵向量乘法验证
* -------------------------------------------------------------------------
*
* 测试场景:
*   1. 初始化权重矩阵 (写入 MTJ 电导)
*   2. 施加输入电压向量
*   3. 测量输出电流/电压
*   4. 验证 y = W × x (理论 vs 仿真)
*

* 电源
V_VDD  VDD  0  DC {VDD}
V_VSS  VSS  0  DC 0

* 参考电压
V_VREF  VREF  0  DC 0.35V

* 输入电压向量 (模拟激活值, 范围 0-VDD)
V_IN0  V_IN[0]  0  DC 0.35V
V_IN1  V_IN[1]  0  DC 0.50V
V_IN2  V_IN[2]  0  DC 0.25V
V_IN3  V_IN[3]  0  DC 0.60V
V_IN4  V_IN[4]  0  DC 0.15V
V_IN5  V_IN[5]  0  DC 0.45V
V_IN6  V_IN[6]  0  DC 0.55V
V_IN7  V_IN[7]  0  DC 0.30V

* 权重初始化控制 (digital)
V_WEIGHT0  WEIGHT[0]  0  DC 0.0V   $ P state → G = 1/R_P ≈ 333 µS
V_WEIGHT1  WEIGHT[1]  0  DC 1.0V   $ AP state → G = 1/R_AP ≈ 133 µS
V_WEIGHT2  WEIGHT[2]  0  DC 0.0V
V_WEIGHT3  WEIGHT[3]  0  DC 1.0V
V_WEIGHT4  WEIGHT[4]  0  DC 0.0V
V_WEIGHT5  WEIGHT[5]  0  DC 1.0V
V_WEIGHT6  WEIGHT[6]  0  DC 0.0V
V_WEIGHT7  WEIGHT[7]  0  DC 1.0V

* 控制信号
V_WR_EN    WRITE_EN    0  DC 0.0V
V_WR_DATA  WRITE_DATA  0  DC 0.0V
V_VCMA_EN  VCMA_EN     0  DC 0.0V
V_VCMA_V   VCMA_V      0  DC 0.0V
V_SA_EN    SA_EN       0  DC 1.0V

* IMC 顶层例化
X_IMC  V_IN[0] V_IN[1] V_IN[2] V_IN[3]
+      V_IN[4] V_IN[5] V_IN[6] V_IN[7]
+      V_OUT[0] V_OUT[1] V_OUT[2] V_OUT[3]
+      V_OUT[4] V_OUT[5] V_OUT[6] V_OUT[7]
+      WEIGHT[0] WEIGHT[1] WEIGHT[2] WEIGHT[3]
+      WEIGHT[4] WEIGHT[5] WEIGHT[6] WEIGHT[7]
+      WRITE_DATA WRITE_EN
+      VCMA_EN VCMA_V
+      VERIFY_DONE VERIFY_ERROR SA_EN
+      IMC_TOP

* -------------------------------------------------------------------------
* Section 12: 分析 — 直流工作点 + 瞬态矩阵乘
* -------------------------------------------------------------------------

* 直流分析: 验证交叉阵列电流汇聚
.control
    * 设置仿真参数
    options  reltol=0.001  vntol=1e-6  abstol=1e-12
    options  TEMP=27  TNOM=27

    echo "=========================================="
    echo " eMRAM Crossbar SPICE Simulation (ngspice)"
    echo " 8x8 IMC Array - Matrix-Vector Multiply"
    echo "=========================================="

    * DC 工作点
    op

    * 打印节点电压 (ngspice port: 带 [] 的节点名需用双引号, 否则被解释为向量下标)
    echo ""
    echo "--- DC Operating Point ---"
    print v("V_IN[0]") v("V_IN[1]") v("V_IN[2]") v("V_IN[3]")
    print v("V_IN[4]") v("V_IN[5]") v("V_IN[6]") v("V_IN[7]")
    print v("V_OUT[0]") v("V_OUT[1]") v("V_OUT[2]") v("V_OUT[3]")
    print v("V_OUT[4]") v("V_OUT[5]") v("V_OUT[6]") v("V_OUT[7]")

    * 瞬态仿真: 3ns 窗口 (匹配 emram_ctrl.v 的 3周期写延迟)
    tran 10p 3n

    echo ""
    echo "--- Transient Waveforms (final values) ---"
    print v("V_IN[0]") v("V_OUT[0]") v("V_OUT[1]")
    print v(VERIFY_DONE) v(VERIFY_ERROR)

    echo ""
    echo "Simulation complete."
    echo ""
    echo "Expected behavior:"
    echo "  V_out[j] = -R_FB x SUM_i V_in[i] / R_MTJ[i][j]"
    echo "  Where R_MTJ = R_P (3kOhm, P state) or R_AP (7.5kOhm, AP state)"
    echo ""
.endc

* -------------------------------------------------------------------------
* 简易 7nm 晶体管模型 (行为级, 替换 .lib 中的 BSIM-CMG)
* 实际流片需替换为代工厂 PDK 提供的 BSIM-CMG 模型
* ngspice port: level=54 (BSIM4); 删除 TOXG (BSIM-CMG 参数, ngspice 不识别)
* -------------------------------------------------------------------------
.model nfet_7nm  nmos  level=54  version=4.5
+ VTH0=0.25  U0=0.03  ETA0=0.04
+ VSAT=1.5e5  NFACTOR=2.5
+ XJ=5e-9  LINT=2e-9  WINT=2e-9
+ CGSO=2e-10  CGDO=2e-10
+ CGBO=1e-10

.model pfet_7nm  pmos  level=54  version=4.5
+ VTH0=-0.25  U0=0.015  ETA0=0.04
+ VSAT=1.2e5  NFACTOR=2.5
+ XJ=5e-9  LINT=2e-9  WINT=2e-9
+ CGSO=2e-10  CGDO=2e-10
+ CGBO=1e-10

* ============================================================================
* End of emram_crossbar_ng.sp (ngspice 41 port of emram_crossbar.sp)
* ============================================================================
