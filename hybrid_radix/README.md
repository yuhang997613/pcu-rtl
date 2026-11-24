# hybrid_radix — 四域混合进制 (Hybrid Multi-Radix)

结合 **传统电流有无 (CMOS 电域) + 量子隧穿 (隧穿电流级) + MTJ 磁反转 (磁域) + 片上光 (波长域)** 的混合进制计算方案，配 AI 自动学习与域间转换，并与 WeaveSummer 已有设计深度耦合。

## 四域定义

| 域 | 物理载体 | 进制 | 符号 | 已有设计耦合 |
|----|---------|------|------|-------------|
| **E 电域** | 电流有无 (CMOS) | base 2 | 0/1 | qtm_electronic.v, qis_pcu_v3.v |
| **T 隧穿域** | 隧穿电流量化级 | base 3 | 0/1/2 | cru_tunnel.v, tunneling_analysis.GateTunnelingModel |
| **M 磁域** | MTJ 磁态 (P/AP) | base 2 | 0/1 | qtm_magnetic.v, emram_ctrl_v2.v, tunneling_analysis.MTJTunnelingModel |
| **P 光域** | 片上光波长 | base 4 | 0..3 | qtm_photonic.v, photonic_excitation_bridge.ExcitationWavelength |

一个数 N 同时用四域表示：N = ΣE_k·2^k + ΣT_k·3^k + ΣM_k·2^k + ΣP_k·4^k。
任一域损坏时其余域可恢复 → 天然容错；多物理通道并行 → 潜在吞吐优势。

## 模块

- **radix_core.py** — 四域混合进制编解码核心 (encode/decode/容错恢复/容量)
- **mtj_cell.py** — MTJ 磁态模型 (复用 MTJTunnelingModel: Landauer 电导 + STT 翻转概率)
- **tunnel_levels.py** — 隧穿三电平模型 (WKB 透射率 → 电流级量化)
- **photonic_wave.py** — 光子四波长模型 (850/1310/1550/1064nm + 衰减/探测)
- **ai_codec.py** — AI 学习域间自动转换 (轻量 MLP: E→数值回归 + E→T/M/P 符号翻译)
- **coupling_weave.py** — 与已有设计三层耦合 (物理模型/RTL 语义/QIS 数据字)
- **verify_small.py** — 小型内部验证 (6 组验证项)

## 快速验证

```bash
python hybrid_radix/verify_small.py
```

验证项: V1 编解码往返 · V2 物理域符号模型 · V3 单域损坏容错恢复 ·
V4 AI 学习自动转换 · V5 已有设计深度耦合 · V6 信息容量对比。


## 统一大进制 (Unified Super-Radix) — 高速计算 + 对齐节点

在保留四域独立进制的同时，把所有域**混入同一进制**：

- **大进制基数 B = 2×3×2×4 = 48**（四域基数乘积，mixed-radix 完全分解）
- 每个**超级数字 superdigit** d ∈ [0,48) 同时打包四域各一个符号：
  `d = e + 2t + 6m + 12p`（e/t/m/p = E/T/M/P 域符号）
- 大进制表示 N = Σdₖ·48ᵏ → 单一通道承载全部域信息

**高速计算节点**：算术在 superdigit 级并行处理四域符号，
4 条独立进位链合并为 1 条 → 操作数加速 4x（每 superdigit 5.585 bit 信息）。
支持大进制加法 / 标量乘法 / 比较，结果与四域独立计算、整数运算完全一致。

**对齐节点**：四域符号按位 LSB 对齐打包为 superdigit 流（对齐→解包往返必还原）；
域间转换经大进制中转（canonical translation）；大进制同时是容错与一致性校验中枢。

模块: **unified_radix.py**（V7 验证: 打包/对齐/加法/乘法/比较/加速比/中转转换全部通过）















## 波场激化 (WDM) + NoC mesh 全局带宽 (noc_mesh_bandwidth.py)

**Mesh 拓扑** (1024x256, 5 端口 24-bit flit @ 4GHz):
- 链路: 523,008 (水平 261,120 + 垂直 261,888), 单链路 96Gbps = 12GB/s
- 聚合: 6276 TB/s (理论上限) | Bisection: 水平 12 / 垂直 3 TB/s

**波场激化 (P 域 4 波长 WDM)**: 850/1310/1550/1064nm 天然 WDM -> 单链路 48GB/s,
聚合 25,104 TB/s (4x), WDM bisection 水平 49 TB/s

**Roofline 匹配 (诚实)**:
- 近邻算子 (stencil/卷积) 需求 ~3146 TB/s > 电 mesh bisection 3 TB/s (不足)
- 全局通信需求 12,583 TB/s - 任何 mesh 均不足 -> 需分层:
- L0 簇内 4x4 (192GB/s) + L1 簇间光波导 (3TB/s) + L2 全局光骨干/HBM

**vs 顶级芯片**: H100 3.35 / B200 8 / WSE-3 21 TB/s; 混合 mesh WDM 聚合 25,104
(bisection 口径: 电=H100 同级, WDM=15x)

## 功耗再评估 (power_reassessment.py - 自底向上物理模型)

**旧模型缺陷**: 核功耗 x8 系数 (8610W) 高估 4.4x.

**单 PCU 物理分解 (6.78 mW @ N2/4GHz)**:
- 逻辑动态: 0.69 mW (865门 x 1.0fJ x 0.20)
- 触发器/时钟: 2.88 mW (400FF + 20% 时钟树)
- SRAM 寄存器堆: 2.56 mW (8KB 每周期访问)
- eMRAM: 0.07 mW (低频 10MHz 突发, 非易失低漏电)
- NoC: 0.14 mW | 漏电: 0.44 mW

**全片 (262,144 PCU)**: **1954 W** (旧 8610W 修正)
- 功率密度 0.189 W/mm2 = H100 的 0.22x / B200 的 0.19x
- 能效: 2097 TF / 1954 W = **1.07 TF/W** (vs H100 1.41, B200 2.25)

**设计洞察**: eMRAM 写能耗 (3pJ/bit) 是读的 15x -> HMAC 累加须留在 SRAM;
数据移动占比随规模上升 -> 近存计算 (eMRAM 原位)

## 1024x256 PCU 完整片上全局对比 (n2_full_die.py)

**阵列**: 262,144 PCU (N2 @ 4GHz):
- 总吞吐: 1,048,576 GMAC/s = **2097 TFLOPS = 2.10 POPS**
- 面积: 纯核 4.2mm2 / 完整PCU 8263mm2 / 完整片 **10329mm2** (超 reticle -> 晶圆级/Chiplet)
- 功耗: 核 936W / 完整 PCU 7487W / 完整片 **8610W**
- 存储: 15.6GB eMRAM (多态等效 **77.7GB**)
- 能效 0.24 TF/W, 面积效率 102 GMAC/s/mm2

**顶级芯片全局对比**:
| 芯片 | 算力 | 功耗 | 能效 | 面积 |
|------|------|------|------|------|
| H100 | 989TF | 700W | 1.41 TF/W | 814mm2 |
| B200 | 2250TF | 1000W | 2.25 TF/W | 1000mm2 |
| Groq LPU | 375TF | 275W | 1.36 TF/W | 900mm2 |
| WSE-3 | 1250TF | 15kW | 0.08 TF/W | 46000mm2 |
| GB200 | 4500TF | 2700W | 1.67 TF/W | 2000mm2 |
| **混合阵列** | **2097TF** | 8610W | 0.24 TF/W | 10329mm2 |

**结论**: 算力与 B200 同级、WSE-3 的 1.7x; 面积 WSE-3 的 1/4.5;
功耗 WSE-3 的 0.57x; 片上存储 77.7GB 等效 (多态密度).
诚实限定: 带宽墙/功耗墙/良率冗余/多态工艺验证.

## N2 (2nm GAA) @ 4GHz 规模化 + 顶级芯片对比 (n2_scaling.py)

**N2 工艺模型**: VDD 0.55V, 门延迟 5.5ps, 门面积 0.06um2 (4x N7 密度)

**混合 PCU (CFG-C) @ N2**: 265门/15.9um2, MAC 关键路径 104.5ps
(理论 9.57GHz, 4GHz 目标满足), 吞吐 4 GMAC/s = 8 GOPS,
功耗 3.57mW, 能效 2244 GOPS/W, 面积效率 251572 GMAC/s/mm2 (每 mm2 503 TOPS)

**顶级芯片对比 (公开规格)**:
| 芯片 | 算力 | 功耗 | 能效 |
|------|------|------|------|
| NVIDIA H100 | 989 TF FP16 | 700W | 1413 TF/W |
| NVIDIA B200 | 2250 TF FP8 | 1000W | 2250 TF/W |
| Groq LPU v2 | 375 TF INT8 | 275W | 1364 TF/W |
| Cerebras WSE-3 | 1250 TF FP16 | 15kW | 83 TF/W |
| **混合PCU(N2)** | 0.004 TF | 3.57mW | 2244 GOPS/W |

**关键结论**:
- 面积效率: 达 H100 算力只需 ~4mm2 计算核 (H100 计算核区 ~800mm2 的 1/200)
- 能效: 阵列 ~449 GOPS/W vs H100 1413 TF/W (同级量级, 密度换功耗)
- 功耗受限视角: 需 ~2.8x H100 功耗预算 (密度优势的代价)
- 诚实限定: 对比基准不同 (芯片含张量核+互连), 需工艺验证多态单元

## 关键计算指标提升设计 (kpi_design.py — 性能 x 面积)

**7nm N7 工艺 (0.65V, 10ps/级, 0.24um2/门) 三配置设计空间**:

| 配置 | 面积 | ADD 频率 | MAC 吞吐 | 能效 | 定位 |
|------|------|---------|---------|------|------|
| 二进制 | 704门/169um2 | 7.69 GHz | 3.0 GMAC/s | 2841 GMAC/s/W | 基线 |
| CFG-A 全并行 | 390门/94um2 | 16.67 GHz | 6.2 GMAC/s | 5128 | 性能优先 |
| CFG-B 共享 | 175门/42um2 | 16.67 GHz | 4.5 GMAC/s | **11429** | 面积/能效优先 |
| CFG-C 平衡 | 265门/64um2 | 16.67 GHz | 5.3 GMAC/s | 7547 | **推荐** |

**提升汇总**: 面积 1.8-4.0x 省 · ADD 频率 2.17x · MAC 吞吐 1.5-2.1x ·
能效 1.8-4.0x · 面积效率 66773-108225 GMAC/s/mm2

**推荐 CFG-C (HMAC 复用乘加器)**: 吞吐 1.75x + 面积 2.7x 省 + 能效 2.7x

## PCU 深度集成 (pcu_integration.py + qis_pcu_hybrid_alu.v)

把 8 层混合进制方案深度集成进 qis_pcu_v3 PCU:

**指令扩展** (SCALAR 族 + 6 条):
- HADD (0x95): superdigit 流加法, PPC 前缀进位 (1 cyc)
- HMUL (0x99): 对数域乘法, 指数相加 (2 cyc)
- HMAC (0x9D): 整平 MAC, 定点累加 0 LUT (3 cyc)
- HPACK/HUNPACK (0x9E/0x9F): 四域符号 <-> superdigit (1 cyc)
- H2LOG (0x92): 宽尾数对数编码 (2 cyc)

**数据通路**: 32-bit GPR = 5 x 6-bit superdigit 流;
E/M/P 域符号在 superdigit 打包层直接融合 (混合基数编码)

**整体优势 (vs 原二进制 PCU)** (V13 验证):
- 加法: 13.0 -> 6.0 级 (**2.17x 快**, PPC 前缀)
- 乘法: 512 -> 85 门 (**6.02x 省**, 对数域指数相加)
- MAC: 704 -> 235 门 (**3.0x 省**, 整平累加)
- eMRAM 存储密度视图: 4.97x
- 5 域协同: 域端口 <-> GPR 零转换 (HPACK/HUNPACK)

**iverilog**: qis_pcu_hybrid_alu.v 4/4 (HADD/PASS/ADD/HMAC)

## 最终整体优势评估 (final_assessment.py — 8 层强化后)

**MAC 基准 (32-bit 乘法+累加)**:
- 门数: 二进制 704 -> 最终 361 (**1.95x 省**)
- 关键路径: 二进制 33.0 级 -> 最终 22.0 级 (**1.5x 快**)
- 数值验证: 8-MAC 块定点累加误差 0.000000%, 混合精度 0.00012%

**8 层优势栈**:
| 层 | 模块 | 量化优势 |
|----|------|---------|
| L1 四域混合进制 | radix_core | 信息密度 4.97x; 四域并行; 天然容错 |
| L2 统一大进制 | unified_radix | 进位链 4->1; 高速计算+对齐节点 |
| L3 对数深度融合 | log_superradix | 乘法=指数相加 (5.25x 门省); 物理域指数律匹配 |
| L4 高维进位链 | hd_carry_chain | 关键路径 2.91x (进位消化) |
| L5 精度强化 | precision_enhanced | 误差 0.0003%; 混合精度调度 |
| L6 通用计算 | ppc_carry | 进位深度 O(log2 K): K=32 6.4x |
| L7 整平累加 | flat_mac | LUT 1024->0; 累加 0 误差 |
| L8 消除对齐 | flat_mac | 对齐 512->1; 直接域映射 |

**适用场景 (优势明确)**: 乘法密集 (矩阵乘/NN) · 密度敏感 (存算一体) ·
物理域原生 (MTJ/隧穿/光子指数律) · 精度敏感 (0.0003%) · 容错敏感 (四域冗余)

**限制 (诚实)**: 多态物理单元可靠区分 (现实 4-8 态起步) ·
通用标量深度已持平 CLA (无额外优势) · 需专用编译/调度 (QIS 桥雏形已就绪)

**定位**: 非通用 CPU 替代, 是乘法密集+密度敏感+物理域原生的加速架构。

## 整平累加代价 + 多余交叉对齐 (flat_mac.py)

**整平累加代价** (消除 log-sum-exp LUT):
- 架构: 乘法在对数域 (指数相加, 便宜) + 累加在定点 superdigit 域 (无 LUT)
- 结果: **LUT 门数 1024 -> 0**; 定点累加误差 0.0000% (vs LSE 的 12-40%)
- iverilog sd_fixed_acc.v 通过 (分数位进位方向修正后精确)

**消除多余交叉对齐**:
- 块级共享指数: 对齐 1 次/块 (256-MAC 块: 512 -> 1, 512x 减少)
- 直接域映射表: E->T 256 项组合 LUT, 绕过经大进制中转 (decode->recode)

**验证**: V12 全过 (定点累加精确/0 LUT/512->1 对齐/E->T 直映射)

**新增 RTL**: sd_fixed_acc.v (分数定点累加器, 反向进位链)

## 强化: 精度敏感 + 通用计算

**精度强化** (precision_enhanced.py - 宽尾数 + 混合精度):
- WideLSR: W 个 superdigit 尾数 (6/12/18/24-bit), 误差指数收敛:
  W=1: 21% -> W=2: 0.57% -> W=3: 0.012% -> W=4: 0.0003%
- 混合精度调度: 按误差预算自动选档 (fast 6-bit / high 12-bit / exact 18-bit)
- 验证: V10 全过 (W=3 误差 0.00012%)

**通用计算强化** (ppc_carry.py - Kogge-Stone 并行前缀进位):
- 进位深度 O(K) 串行 -> O(log2 K) 前缀: K=8 2.67x, K=32 6.4x
- 500 随机等价验证 PASS; iverilog sd_adder_ppc.v 5/5
- 与 HD 进位链融合: D1 净进位经前缀计算 (3 级, 2.67x)
- 验证: V11 全过

**新增 RTL**: sd_adder_ppc.v (并行前缀, log 深度) — 与 sd_adder/sd_adder_hd 并存

## 整体性能评估 (overall_perf.py — MAC 基准)

真实任务 (定点 MAC/矩阵乘) 三套实现对比 (44.7-bit 数据通路):

| 指标 | 二进制 32-bit | 大进制 8×6bit | LSR-HD |
|------|--------------|--------------|--------|
| 单次 MAC 门数 | 704 | 440 (1.6x) | 561 (1.25x) |
| 关键路径 (级) | 33.0 | 64.0 | **16.0 (2x 快)** |
| 8×8 矩阵乘总门数 | 3.60e5 | 2.25e5 | 2.87e5 |

**iverilog 实测**: MAC 流水线 (8 次乘加) 24 周期精确完成 (925225), RTL 级验证.

**净收益 (工作负载相关)**:
- [+] **乘法密集** (矩阵乘/神经网络): LSR-HD 关键路径 2x 快 + 高维进位链
- [+] **面积**: 大进制 1.6x 省 (乘法器门数主导)
- [+] **存储/互连密度**: 4.97x
- [-] 通用标量 (分支/寻址/控制流): 无优势 (CLA 深度更优)
- [-] 累加需 log-sum-exp LUT; 6-bit 尾数精度 ~6-12%

**结论**: 整体优势明确但场景化 — 面向**乘法密集 + 密度敏感**的
存算一体/神经形态负载 (MTJ/隧穿/光子物理域天然匹配), 而非通用 CPU 替代.

## 高维进位链 (HD Carry Chain, hd_carry_chain.py)

把一维串行进位升级为 **D 维进位网络**, 与统一大进制 + 对数深度融合同步工作:

| 维度 | 含义 | 物理映射 |
|------|------|---------|
| D0 域内符号进位 | superdigit 内部四域符号进位 (2/3/2/4 进制) | 隧穿电流级/MTJ 磁态 |
| D1 superdigit 进位 | 大进制位间进位 (48 进制) | 片上互连传播 |
| D2 对数指数进位 | mantissa 归一化进位 (m>=48 → exp+1) | 势垒厚度相加 (电流相乘) |
| D3 跨域对齐进位 | 对齐节点域间交叉进位 | 光子波长域 |

**进位消化 (carry absorption)**: D0 进位在 superdigit 打包时已部分消化,
D2 进位在对数域可提前计算 → D1 只传播净进位 → 关键路径缩短.

**实测关键路径** (vs 一维串行):
- 12345+6789: **2.91x** (16.0 → 5.5 门延迟)
- 110591+1 (3 级 D1 进位): **1.68x**
- 123456789+987654321: **1.68x**
- 功能等价: 100 随机对 高维加法 == 一维加法 全部一致

**LSR 融合**: 高维进位乘法 (对数+势垒并行) 精确到 0.000% 误差.
验证: verify_small.py V9 全部通过.

## 对数深度融合大进制 (Log Super-Radix, log_superradix.py)

把大进制放进对数域, 利用物理域天然指数律实现"乘法变加法":

**物理锚点** (深度融合基础):
- 隧穿电流 I ∝ exp(-2κd) → ln I 线性于势垒厚度 d
- 光子衰减 N ∝ exp(-αL) → ln N 线性于路径长度
- MTJ 电导 G ∝ exp(-φ_b) → ln G 线性于势垒高度
- **电流相乘 = 势垒厚度相加** (验证: I1×I2 ↔ d1+d2 往返一致)

**表示**: N = mantissa × 48^exponent (IEEE 风格, 基数=大进制基)
- mantissa ∈ [1,48): 1 个 superdigit (6-bit)
- exponent: 大进制 superdigit 流 (偏置编码, 覆盖 ±5.3M)

**运算**:
- 乘法: 指数相加 (复用 unified_add superdigit 加法器硬件!) + 尾数归一化
- 除法: 指数相减
- 加法: log-sum-exp (LUT)

**性能 (诚实)**:
- [+] 64-bit 乘法门数 5.25x 节省 (2048 → 390 门) — 乘法密集场景 (矩阵乘/神经网络) 优势
- [+] 复用大进制加法器硬件 (指数加法)
- [+] 动态范围 48^K 天文数字
- [-] 加法需 log-sum-exp LUT (面积/延迟开销)
- [-] 深度 vs CLA 无优势 (对数树 vs 线性进位链)
- [-] 6-bit 尾数量化 → 平均误差 ~6-12% (可调宽改善)

**验证**: verify_log_sr.py 10/10, verify_small.py V8 4 项全部通过

## 性能基准 (Honest Benchmark)

**benchmark_perf.py** — 统一大进制 vs 二进制加法器 (同等信息量 44.7 bit):

| 指标 | 行波进位 RCA | 超前进位 CLA | 统一大进制 (9 superdigit) |
|------|------------|------------|--------------------------|
| 关键路径 (门) | 89.4 | 13.0 | 45.0 |
| 存储单元 | 44.7 | 44.7 | 9 (4.97x 密度) |
| 互连线 | 44.7 | 44.7 | 9 (4.97x 减少) |
| 每级吞吐 | 1 bit/级 | 1 bit/级 | 5.0 bit/级 |

**诚实结论**:
- [+] 信息密度: 存储/互连器件数减少 ~5x (物理前提: 单元可可靠区分 48 态)
- [+] 进位链: vs 行波进位 RCA 快 ~2x; 每级吞吐 5.6x
- [-] 关键路径: vs 超前进位 CLA 无优势 (CLA 对数深度 vs 大进制线性深度+每级更重)
- [!] 多电平检测 (ADC/参考/纠错) 的功耗面积开销抵消部分密度收益
- [!] 真实工艺建议 4-8 态/单元 (2-3 bit) 比 48 态更现实 (噪声容限)
- [!] 最大真实价值: 多域冗余容错 + 存储/互连密度, 而非单点计算速度

**RTL 验证**: iverilog 等价性测试 10/10 通过 (含 43 亿+大数、8 级进位链),
tb_perf_compare.v 用 Python 生成的 base-48 编码向量对拍, 全部与整数加法一致。

## QIS 编译表达转换 + 全局 RTL 适配

**QIS 编译表达转换**（qis_compile_bridge.py）：
- 混合进制算术表达式 → QIS 指令流（SCALAR 族 PUSH/ADD/MUL，编译期常量折叠进位链）
- 对齐节点 → superdigit 逐位 PUSH 序列；QIS py 字节码编码（QISLoader 兼容）
- 在 QIS 模拟器/最小解释器上执行并解码回混合进制

**全局 RTL 适配**（rtl_adapter.py → rtl_out/）：
- hybrid_radix_pkg.vh — 大进制参数包（base 48, superdigit 6-bit, 域映射）
- sd_pack.v / sd_unpack.v — superdigit 打包/解包器（d = e + 2t + 6m + 12p）
- sd_adder.v — 大进制加法器（superdigit 级并行, 单进位链）
- sd_align.v — 对齐节点（四域 LSB 对齐 → superdigit 流）
- qis_hybrid_top.v — 顶层（QIS SCALAR 族兼容: PASS/ADD/MUL/MAX）

**iverilog 真实 RTL 仿真**（tb_hybrid_top.v）14 项全部通过：
打包/解包/加法/乘法/MAX/对齐与 Python 模型语义完全一致。

运行: `python hybrid_radix/demo_qis_rtl.py`（13/13 通过）

## AI 自动转换

AI 以 E 域为锚学习:
1. **E→数值**: 从电域符号回归数值 (AI 学到的 decode)
2. **E→T/M/P**: 电域符号翻译为其他物理域符号 (跨域数据搬运)
3. **加权容错**: 域健康度感知的加权解码恢复

## 深度耦合 (Layer 1-3)

- **L1 物理**: 直接复用 tunneling_analysis.MTJTunnelingModel / GateTunnelingModel / photonic_excitation_bridge.ExcitationWavelength 的计算结果
- **L2 RTL**: 与 cru_tunnel.v 的势垒查表语义一致 (barrier → T 0-255 LUT)；四域 ↔ qtm_*/emram_*/qis_pcu_v3 通道映射
- **L3 OS**: 混合进制编码打包为 QIS 数据字 (P[31:24] T[23:18] M[17:10] E[9:0])，可经 qis_simulator 进入 QIS/QSL 指令流
