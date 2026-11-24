# Quantum Communication RTL Modules — v2 (千纸鹤增强版)

WeaveSummer 全芯片量子通信增强版 RTL 设计 (QISv2.1)

## 目录结构

```
quantum_rtl/
├── cru_chip_v2.v              芯片顶层 v2 (11阶段流水线)
├── cru_chip_v3.v              芯片顶层 v3 (12阶段 + 千纸鹤协同 + 硬件复用) ← 新
│
├── emram_v2_ctrl.v            eMRAM控制器v2 (14区域, 32-bit地址, STT) ← 新
├── noc_v2_router.v            NoC路由器v2 (24-bit量子flit, 1024节点) ← 新
├── thousand_crane_router.v    千纸鹤实时协同路由器 ← 新
├── hardware_reuse_bridge.v    硬件复用桥接器 ← 新
│
├── qsql_engine.v              量子SQL引擎顶层
├── qsql_data_encoder.v        经典数据→量子态编码器 (CORDIC LUT)
├── qsql_amplitude_comparator.v CAM并行振幅/相位比较器
├── qsql_quantum_gate_unit.v   硬件量子门 (Hadamard/Pauli-Z/X/RY)
├── qsql_measure_collapse.v    测量坍缩 (概率采样+LFSR)
│
├── qtx_controller.v           并发传输控制器顶层 (8路并行)
├── qtx_channel.v              单路量子信道 (4状态FSM)
├── qtx_arbiter.v              优先级仲裁器 (10级+老化)
├── qtx_loadbal.v              动态负载均衡器 (评分选择)
├── qtx_protocol_selector.v    自适应协议选择
├── qtx_ecc_encoder.v          量子纠错码 (3Qubit/Shor/Surface)
│
├── qvc_engine.v               量子版本控制引擎顶层
├── qvc_commit_unit.v          快照生成器 (酉变换+ID)
├── qvc_branch_unit.v          分支寄存器 (16分支)
├── qvc_merge_unit.v           干涉合并器 (建设性/破坏性)
├── qvc_log_fifo.v             提交历史FIFO (256项)
│
├── qproto_stack.v             7层OSI协议栈顶层
├── qproto_l12_handler.v       L1物理+L2链路层
├── qproto_l4_transport.v      L4可靠传输 (TCP-like)
├── qproto_l5_session.v        L5会话管理
├── qproto_l67_encoder.v       L6表示+L7应用层
```

## v2 核心增强

### 1. eMRAM v2 地址空间扩展 (14区域)

| 区域 | 基地址 | 大小 | 用途 |
|------|--------|------|------|
| QUANTUM | 0x000000 | — | 量子态存储 (原有) |
| **QSQL_DATA** | **0x100000** | **4MB** | **量子SQL数据表** |
| **QSQL_CACHE** | **0x140000** | **1MB** | **QSQL行缓存 (SRAM)** |
| **QTX_BUFFER** | **0x180000** | **2MB** | **传输缓冲区 (8信道)** |
| **QTX_ECC** | **0x1A0000** | **1MB** | **纠错编码缓冲区** |
| **QVC_BRANCH** | **0x1C0000** | **2MB** | **分支状态存储 (16分支)** |
| **QVC_LOG** | **0x1E0000** | **1MB** | **提交历史FIFO** |
| **QPROTO_SESSION** | **0x200000** | **1MB** | **会话状态表** |
| **QPROTO_PACKET** | **0x210000** | **2MB** | **数据包缓冲区** |
| WAVE | 0x2AAAAB | — | 波场参数 (原有) |
| TENSOR | 0x555555 | — | 张量权重 (原有) |
| SCHED | 0x800000 | — | 调度状态 (原有) |
| SYS | 0xAAAAAB | — | 系统控制 (原有) |
| IO | 0xD55555 | — | I/O缓冲区 (原有) |

### 2. NoC v2 Flit 格式

```
24-bit 量子模式:
[23:22] flit_type:    00=Head, 01=Body, 10=Tail, 11=HeadTail
[21:20] qtx_channel:  信道ID (0-3)
[19:18] qtx_protocol: 协议类型
[17:14] qtx_priority: 优先级 (0-15)
[13:8]  dest_x        (0-63)
[7:2]   dest_y        (0-63)
[1:0]   vc_id

16-bit 经典模式 (向后兼容):
[15:14] flit_type
[13:8]  dest_x
[7:2]   dest_y
[1:0]   vc_id
```

### 3. 硬件复用策略

```
┌──────────────────┬──────────────────────────────────────┐
│ 量子通信需要      │ 复用现有硬件                          │
├──────────────────┼──────────────────────────────────────┤
│ CORDIC/cos-sin   │ → dewdrop CU (相位→振幅转换器)        │
│ 量子门 (H/Z/X)   │ → cru_tunnel (复数乘法器)             │
│ CAM并行查找      │ → moe_router (比较链)                 │
│ 归一化/干涉      │ → qsql_engine (向量运算单元)          │
└──────────────────┴──────────────────────────────────────┘

仲裁: 优先级轮询 (QSQL > QGATE > CAM > NORM)
带宽: 70%原操作 + 30%量子操作
```

### 4. 千纸鹤实时协同

```
编址: crane_id (0-1023) → mesh[32×32]
  crane_x = crane_id >> 5
  crane_y = crane_id & 0x1F

协同协议:
  SYNC      (0) — 群体同步广播
  SHARE     (1) — 纠缠组状态共享 (多播)
  MIGRATE   (2) — 任务迁移 (单播到最低负载)
  HEARTBEAT (3) — 心跳检测
  FAILOVER  (4) — 故障切换 (自动重路由)

纠缠网络: 每纸鹤最多8个对等体
负载均衡: 自动检测不均衡 > 阈值 → 迁移30%负载
故障恢复: 心跳超时 → 标记failed → 迁移到纠缠对等体
```

## 指令集扩展 (QISv2.1)

### QSQL 指令 (QOP subclass 1xx)
| 编码 | 操作 | 延迟 |
|------|------|------|
| `100` | INSERT | ~8周期 |
| `101` | SELECT | ~4周期 |
| `110` | UPDATE | ~6周期 |
| `111` | DELETE | ~10周期 |

### QTX 指令 (MOP subclass 11x)
| 编码 | 操作 | 延迟 |
|------|------|------|
| `0` | TRANSMIT | ~12周期 |
| `1` | CONCURRENT | ~N×12周期 |

### QVC 指令 (MOP subclass 10x)
| 编码 | 操作 | 延迟 |
|------|------|------|
| `000` | COMMIT | ~15周期 |
| `001` | BRANCH | ~2周期 |
| `010` | MERGE | ~8周期 |
| `011` | PUSH | ~6周期 |

### QPROTO 指令 (TOP subclass 0xx)
| 编码 | 操作 | 延迟 |
|------|------|------|
| `000` | ENCODE | ~6周期 |
| `001` | TRANSMIT | ~20周期 |
| `010` | RECEIVE | ~4周期 |
| `011` | SESSION | ~3周期 |

### CRANE COOP 指令 (WOP subclass 1xx)
| 编码 | 操作 | 延迟 |
|------|------|------|
| `100` | SYNC | ~4周期 |
| `101` | SHARE | ~N×2周期 |
| `110` | MIGRATE | ~6周期 |
| `111` | HEARTBEAT | ~2周期 |

## 流水线

### cru_chip_v2 (11阶段)
```
ST_IDLE → ST_DECODE → ST_BARRIER → [ST_TUNNEL/ST_COMPUTE/ST_SCHEDULE/
                                     ST_QSQL/ST_QTX/ST_QVC/ST_QPROTO]
                                    → ST_WBACK
```

### cru_chip_v3 (12阶段, 千纸鹤增强)
```
ST_IDLE → ST_DECODE → ST_BARRIER → [ST_TUNNEL/ST_COMPUTE/ST_SCHEDULE/
                                     ST_QSQL/ST_QTX/ST_QVC/ST_QPROTO/
                                     ST_CRANE_COOP]
                                    → ST_WBACK
```

## Python 接口

```python
# 千纸鹤协同
from papercrane.thousand_crane import ThousandCraneCoordinator

coord = ThousandCraneCoordinator()

# 注册纸鹤 (0-1023)
for i in range(100):
    coord.register_crane(i, group="pool_1")

# 创建纠缠网络
for i in range(0, 100, 2):
    coord.create_entanglement(i, i + 1, group_id=f"pair_{i}")

# 群体同步
result = coord.sync_all()

# 自动负载均衡
migrations = coord.auto_balance(threshold=0.3)

# 故障恢复
coord.failover(failed_crane_id)

# 量子通信桥接
from papercrane.quantum_bridge import (
    QuantumSQLBridge, TxBridge, QuantumVCBridge,
    ContainerBridge, ProtocolBridge,
)

sql = QuantumSQLBridge()
sql.store_embedding("crane_1", 64, matrix)

tx = TxBridge(n_channels=8)
tx.sync_gradients("crane_1", gradients, priority=1)

vc = QuantumVCBridge()
vc.commit_checkpoint("crane_1", step=100, loss=0.0234)
```

## 测试

```bash
# Python 桥接层测试 (6个测试)
python papercrane/quantum_bridge/test_quantum_bridge.py

# v2 集成测试 (9个测试)
python papercrane/test_quantum_v2_integration.py

# v2 测试覆盖:
# ✅ 千纸鹤注册 (0-1023, mesh编址)
# ✅ 纠缠网络 (创建/优化/共享)
# ✅ 同步与负载均衡
# ✅ 故障检测与恢复
# ✅ 大规模 (1000纸鹤)
# ✅ eMRAM v2 地址空间 (14区域)
# ✅ NoC v2 Flit 格式 (24-bit/16-bit)
# ✅ 硬件复用策略
# ✅ 全集成 (桥接 + 协同)
```

## 设计文档

- 软件层接入计划: [integration_plan.md](../quantum%20communication/integration_plan.md)
- RTL 深度设计: [rtl_deep_design.md](../quantum%20communication/rtl_deep_design.md)
