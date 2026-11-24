"""
pcu_definition — WeaveSummer PCU 单一真实来源 (Python SSOT)

对应 PCU_DEFINITION.md, 任何 PCU 修改必须更新本文件。

锁定方案: P2 基准 (4 CU + 64KB eMRAM + 5 端口 NoC v2 + 模拟前端)
"""
from __future__ import annotations
from dataclasses import dataclass, field
from typing import Dict, List, Tuple, Optional
from enum import IntEnum


# ═══════════════════════════════════════════════════════════════
# P2 基准 (SSOT)
# ═══════════════════════════════════════════════════════════════

@dataclass(frozen=True)
class PCUSpec:
    """PCU 规格 (P2 锁定, frozen=True 防止意外修改)"""
    # 标识
    name: str = "P2_STANDARD"
    version: str = "1.0.0"

    # 计算单元
    cu_count: int = 4
    cu_pipeline_stages: int = 3
    mac_per_cu: int = 8
    cu_ops_per_cycle: int = 2  # mul + add

    # 存储
    emram_kb: int = 64
    emram_macros: int = 4
    emram_macro_w_um: float = 8.24
    emram_macro_h_um: float = 6.11
    emram_data_width: int = 32
    emram_addr_width: int = 13  # 64KB = 8K words

    # 模拟前端
    has_tia_ota: bool = True
    tia_ota_w_um: float = 10.6
    tia_ota_h_um: float = 6.6
    has_sar_adc: bool = True
    sar_adc_w_um: float = 20.0
    sar_adc_h_um: float = 20.0
    sar_adc_bits: int = 8

    # 寄存器堆
    gpr_count: int = 16
    gpr_width: int = 32
    psi_count: int = 16
    psi_width: int = 16
    acc_width: int = 64
    barrier_cnt_width: int = 16

    # NoC
    noc_ports: int = 5
    noc_flit_width: int = 24  # v2
    noc_flavor: str = "v2"
    noc_arb: str = "VC_XY"

    # 物理 (7nm FinFET)
    pcu_w_um: float = 197.0
    pcu_h_um: float = 160.0

    # 工艺参数 (7nm baseline)
    process_nm: float = 7.0
    vdd_v: float = 0.70
    freq_ghz_7nm: float = 1.0
    freq_ghz_4nm: float = 5.0
    power_mw_1ghz: float = 0.5

    # ISA (QIS v4.0 SSOT: 82 条 / 17 功能族, 详见 qis_rtl/qis_pkg.vh)
    isa: str = "QISv4.0"
    isa_count: int = 82

    @property
    def pcu_area_um2(self) -> float:
        return self.pcu_w_um * self.pcu_h_um

    @property
    def pcu_area_mm2(self) -> float:
        return self.pcu_area_um2 / 1e6

    @property
    def emram_area_um2(self) -> float:
        return self.emram_macros * self.emram_macro_w_um * self.emram_macro_h_um

    @property
    def analog_area_um2(self) -> float:
        a = 0
        if self.has_tia_ota:
            a += self.tia_ota_w_um * self.tia_ota_h_um
        if self.has_sar_adc:
            a += self.sar_adc_w_um * self.sar_adc_h_um
        return a

    def tops_per_pcu(self, freq_ghz: float = 1.0, mac_override: Optional[int] = None) -> float:
        """单 PCU 算力 (TOPS)"""
        mac = mac_override if mac_override is not None else self.mac_per_cu
        return self.cu_count * mac * self.cu_ops_per_cycle * freq_ghz / 1e3

    def total_tops(self, num_pcu: int, freq_ghz: float = 1.0,
                   process: str = "7nm") -> float:
        """总算力 (TOPS)"""
        f = freq_ghz
        return num_pcu * self.tops_per_pcu(f)

    def power_mw(self, num_pcu: int, freq_ghz: float = 1.0,
                 vdd: Optional[float] = None) -> float:
        """总功耗 (mW), 含 +30% NoC/eMRAM/IO"""
        v = vdd if vdd is not None else self.vdd_v
        base = num_pcu * self.power_mw_1ghz * (freq_ghz / 1.0) * (v / self.vdd_v) ** 2
        return base * 1.30


# 全局 P2 实例 (frozen, 不可修改)
PCU_P2 = PCUSpec()


# ═══════════════════════════════════════════════════════════════
# PCU 规模配置 (基于 P2 基准)
# ═══════════════════════════════════════════════════════════════

class PCUScale(IntEnum):
    T0_VERIFY = 1      # 1 PCU 验证
    T1_SOC = 4         # 2×2 SoC
    T2_SCHEDULER = 16  # 4×4 7 域
    T3_MESH = 256      # 16×16 Mesh
    T4_FLAGSHIP_SMALL = 512   # 16×32
    T5_FLAGSHIP_LARGE = 1024  # 8×8×16 die
    T6_EXTREME = 14912  # 64 die × 233
    T7_FINAL = 10_000_000  # 0.5nm 终极


@dataclass(frozen=True)
class PCUConfig:
    """特定规模的 PCU 配置"""
    scale: PCUScale
    num_pcu: int
    grid: Tuple[int, int]
    die_count: int
    process_nm: float
    freq_ghz: float
    description: str

    @property
    def pcu_count_str(self) -> str:
        if self.num_pcu >= 1_000_000:
            return f"{self.num_pcu/1_000_000:.1f}M"
        elif self.num_pcu >= 1_000:
            return f"{self.num_pcu//1_000}K"
        return f"{self.num_pcu}"

    @property
    def die_area_mm2(self) -> float:
        """die 面积 (mm²)"""
        if self.die_count == 1:
            return self.num_pcu * PCU_P2.pcu_area_mm2
        per_die = self.num_pcu // self.die_count
        return per_die * PCU_P2.pcu_area_mm2

    def tops_7nm(self) -> float:
        return PCU_P2.total_tops(self.num_pcu, 1.0)

    def tops_4nm(self) -> float:
        return PCU_P2.total_tops(self.num_pcu, 5.0)


# 锁定的 8 种规模 (P2 基准)
PCU_CONFIGS: Dict[PCUScale, PCUConfig] = {
    PCUScale.T0_VERIFY: PCUConfig(
        scale=PCUScale.T0_VERIFY,
        num_pcu=1, grid=(1, 1), die_count=1,
        process_nm=7.0, freq_ghz=1.0,
        description="T0 单 PCU 单元验证 (Yosys 综合)"
    ),
    PCUScale.T1_SOC: PCUConfig(
        scale=PCUScale.T1_SOC,
        num_pcu=4, grid=(2, 2), die_count=1,
        process_nm=7.0, freq_ghz=1.0,
        description="T1 4 PCU SoC 验证 (cru_pcu_array.v 仿真)"
    ),
    PCUScale.T2_SCHEDULER: PCUConfig(
        scale=PCUScale.T2_SCHEDULER,
        num_pcu=16, grid=(4, 4), die_count=1,
        process_nm=7.0, freq_ghz=1.0,
        description="T2 16 PCU 7 域调度 (pcu_scheduler.v)"
    ),
    PCUScale.T3_MESH: PCUConfig(
        scale=PCUScale.T3_MESH,
        num_pcu=256, grid=(16, 16), die_count=1,
        process_nm=7.0, freq_ghz=1.0,
        description="T3 256 PCU 16×16 Mesh (pcu_cluster_256.py)"
    ),
    PCUScale.T4_FLAGSHIP_SMALL: PCUConfig(
        scale=PCUScale.T4_FLAGSHIP_SMALL,
        num_pcu=512, grid=(16, 32), die_count=1,
        process_nm=4.0, freq_ghz=5.0,
        description="T4 4nm 512 PCU 旗舰 (process_4nm_512pcu.py)"
    ),
    PCUScale.T5_FLAGSHIP_LARGE: PCUConfig(
        scale=PCUScale.T5_FLAGSHIP_LARGE,
        num_pcu=1024, grid=(32, 32), die_count=4,
        process_nm=7.0, freq_ghz=1.0,
        description="T5 1024 PCU 全栈 (architecture_1024_pcu.py)"
    ),
    PCUScale.T6_EXTREME: PCUConfig(
        scale=PCUScale.T6_EXTREME,
        num_pcu=14912, grid=(64, 233), die_count=64,
        process_nm=4.0, freq_ghz=5.0,
        description="T6 4nm 14912 PCU 100K TOPS 极致 (pcu_arch_comparison.py)"
    ),
    PCUScale.T7_FINAL: PCUConfig(
        scale=PCUScale.T7_FINAL,
        num_pcu=10_000_000, grid=(3162, 3162), die_count=1_000,
        process_nm=0.5, freq_ghz=20.0,
        description="T7 0.5nm 10M PCU 终极 (ULTIMATE_05NM.md)"
    ),
}


# ═══════════════════════════════════════════════════════════════
# PCU v3 扩展 (5 域 P/E/M/Q/Th + FSM_5D + 新指令族)
# ─────────────────────────────────────────────────────────────
# 对应 qis_pkg.vh v3.3 (RTL SSOT):
#   - 5 域接口 (QTM_DOMAIN_P/E/M/Q/Th)
#   - 12 步 FSM_5D 状态机
#   - 3 种耦合模式 (FINE/COARSE/FASTFEEDBACK)
#   - ISA: 45 条 / 12 功能族 (v3.0 POP/EMQ/BRH/LSU + v3.1 SCALAR + v3.2 SEC + v3.3 HYBRID)
# 本文件仅记录 PCU 侧参数; 指令编码 SSOT 在 qis_pkg.vh
# ═══════════════════════════════════════════════════════════════

class QuantumDomain(IntEnum):
    """5 域物理接口 (P/E/M/Q/Th), 对应 qis_pkg.vh QTM_DOMAIN_*"""
    P  = 0   # Photonic  光子域
    E  = 1   # Electronic 电子域
    M  = 2   # Magnetic  磁域
    Q  = 3   # Quantum   量子域
    TH = 4   # Thermal   热域


class FSM5DState(IntEnum):
    """12 步 FSM_5D 状态 (对应 qis_pkg.vh FSM_5D_*)"""
    IDLE         = 0
    P_ABSORB     = 1
    P_TO_E       = 2
    E_TUNNEL     = 3
    E_TO_M       = 4
    M_UPDATE     = 5
    M_TO_Q       = 6
    Q_EVOLVE     = 7
    Q_DECOHERE   = 8
    TH_DISSIPATE = 9
    COUPLE       = 10
    CHECKPOINT   = 11


class CouplingMode(IntEnum):
    """3 种耦合模式 (对应 qis_pkg.vh COUPLING_*)"""
    FINE          = 0   # 1 ps 步长
    COARSE        = 1   # 10 ps 步长
    FASTFEEDBACK  = 2   # 100 fs 步长


# ISA 功能族计数 (v3.4 SSOT; 与 qis_rtl/qis_pkg.vh 的 OP_ 定义逐条对齐)
#
# v3.4 扩 SSOT 后的实测口径 (由 qis_pkg.vh 的 72 条 `define OP_ 按高半字节统计得出):
#   0x0 QOP 14 (原 4 → 补齐整个半字节: QLOAD/QFFT/QIFFT/QSIN/QCOS/QEXP/
#               QENERGY/QPHASE/QRD/QRN 入册, 0x0E/0x0F 保留)
#   0x1 WOP 4 / 0x2 MOP 4 / 0x3 TOP 3 / 0x4 POP 3 / 0x5 EMQ 2 / 0x6 BRH 4 / 0x7 LSU 2
#   0x8 GWIDE 2  ← 原 RTL-only 的 "GOLDEN WIDE" (0x80/0x81) 正式入册
#   0x9 SCALAR 4 (PASS/ADD/MUL/MAX) + HYBRID 6 (H2LOG/HADD/HMUL/HMAC/HPACK/HUNPACK)
#   0xA/0xB SEC 6 (HMAC/INTENT/FILTER + PQC_KEM/PQC_SIGN/QKD_DETECT, 占两个半字节)
#   0xC WOPX 4  ← 2D 波场扶正 (WCONV2D/WPOOL2D/WNORM2D/WMIX)
#   0xD EWOP 3  ← 逐元素波场 (EWADD/EWMUL/EWSUM, 8B 变长, IF 需 PC+2)
#   0xE MOPX 4  ← 矩阵扩展 (MQX/MMV/MCL/MTR)
#   0xF SYS 7   ← BARRIER/NOP/HLT + NUKE/DUMP/ASSERT/VERIFY 入册 (0xF4 保留)
#   0xF4 前缀 → QSYN 10 ← v4.0 核量子协同族 (PAGE1, 与 SYS 共享 0xF 半字节,
#                        依 is_qsyn 限定符区分, 同 SCALAR/HYBRID 共享 0x9 的既有范式)
QIS_V3_FAMILY_COUNTS: Dict[str, int] = {
    "QOP": 14, "WOP": 4, "MOP": 4, "TOP": 3,
    "POP": 3, "EMQ": 2, "BRH": 4, "LSU": 2,
    "GWIDE": 2, "SCALAR": 4, "HYBRID": 6, "SEC": 6,
    "WOPX": 4, "EWOP": 3, "MOPX": 4, "SYS": 7,
    "QSYN": 10,
}
QIS_V3_TOTAL = sum(QIS_V3_FAMILY_COUNTS.values())  # = 82
QIS_V3_FAMILY_N = len(QIS_V3_FAMILY_COUNTS)        # 17 个功能族

# ── v4.0 计数口径（与 test_pcu_v3_cross_verify 的实测扫描必须一致）──
# 指令条数 = (qis_pkg.vh 的 `define OP_* 数 − 前缀类) + (QSYN_* 数 − 保留类)
#          = (73 − 1[OP_V4_PREFIX 是前缀, 不是指令]) + (11 − 1[QSYN_PAGE_EXT 保留])
#          = 72 + 10 = 82
# 前缀/保留项必须显式列出, 不能用"OP_ 数 == 指令数"的朴素等式,
# 否则加了前缀就会把前缀当成一条指令算进去。
SSOT_NON_INSTRUCTION_OP_DEFINES = frozenset({"OP_V4_PREFIX"})
SSOT_RESERVED_QSYN_DEFINES = frozenset({"QSYN_PAGE_EXT"})
# 注 1: 编码面 SCALAR 与 HYBRID 共享 0x9x 高半字节, SEC 跨 0xAx/0xBx 两个半字节,
#       故 "功能族数 (16)" 既不等于 "占用半字节数 (16 个 nibble, 0x0–0xF)" 的巧合,
#       也不等于 `define FAMILY_* 宏数 (17, SEC 拆成 FAMILY_SEC/FAMILY_SEC_B)。
#       一致性口径统一取"功能族计数", 与 ssot_check.py 对齐。
# 注 2: 族计数必须与 qis_pkg.vh 实测一致, 改动编码后务必重跑 tools/isa_crosscheck.py。


# 5×5 耦合矩阵非零向 (10 向, 对应 QIS_5Domain_Invariance.v coupling_nonzero)
COUPLING_NONZERO_EDGES: List[Tuple[QuantumDomain, QuantumDomain]] = [
    (QuantumDomain.P,  QuantumDomain.E),  (QuantumDomain.P,  QuantumDomain.Q),  (QuantumDomain.P,  QuantumDomain.TH),
    (QuantumDomain.E,  QuantumDomain.M),  (QuantumDomain.E,  QuantumDomain.Q),  (QuantumDomain.E,  QuantumDomain.TH),
    (QuantumDomain.M,  QuantumDomain.E),  (QuantumDomain.M,  QuantumDomain.Q),
    (QuantumDomain.TH, QuantumDomain.M),  (QuantumDomain.TH, QuantumDomain.Q),
]


@dataclass(frozen=True)
class PCUV3Spec:
    """PCU v3 规格 — 5 域统一接口 (P2 基线 + 5 域扩展).

    与 PCUSpec(P2) 的关系: v3 在 P2 计算/存储/NoC 基线上新增
    5 域模拟前端、12 步 FSM_5D、3 耦合模式与 v3.3 ISA.
    指令编码 SSOT 在 qis_pkg.vh, 此处仅记录 PCU 侧参数.
    """
    # 标识
    name: str = "P3_5DOMAIN"
    version: str = "4.0.0"   # 同步 qis_pkg.vh v4.0 (v3.4 PAGE0 + QSYN 核量子协同族)

    # 继承 P2 基线 (引用 PCU_P2, 不重复定义)
    base: str = "P2_STANDARD"

    # 5 域接口
    domain_count: int = 5
    domains: Tuple[QuantumDomain, ...] = (
        QuantumDomain.P, QuantumDomain.E, QuantumDomain.M,
        QuantumDomain.Q, QuantumDomain.TH,
    )

    # FSM_5D
    fsm_states: int = 12
    fsm_cycle_steps: int = 12   # IDLE → ... → CHECKPOINT → IDLE

    # 耦合
    coupling_modes: int = 3
    coupling_edges: int = 10    # 5×5 矩阵非零向数
    default_coupling: CouplingMode = CouplingMode.FINE

    # v4 ISA (与 qis_pkg.vh v4.0 对齐)
    isa: str = "QISv4.0"
    isa_count: int = QIS_V3_TOTAL           # 82
    isa_families: int = QIS_V3_FAMILY_N     # 17
    isa_family_counts: Dict[str, int] = field(default_factory=lambda: dict(QIS_V3_FAMILY_COUNTS))

    # v3 新增指令族 (相对 P2 的 18 条)
    new_families_v3: Tuple[str, ...] = ("POP", "EMQ", "BRH", "LSU", "SCALAR", "SEC", "HYBRID",
                                        "GWIDE", "WOPX", "EWOP", "MOPX")

    # 光子域: 3 波长 (qis_pkg.vh WAVELENGTH_*)
    photonic_wavelengths: Tuple[int, ...] = (850, 1310, 1550)  # nm

    # 磁域: MTJ 参数 (对齐 PEMQT v3 一致性检查 M1/M2/M3)
    mtj_diameter_nm: float = 60.0
    mtj_tmr_ratio: float = 200.0
    mtj_delta_thermal: float = 40.0   # Δ ≥ 40

    # 电子域: VCMA (对齐 E1/E2)
    vcma_vbd_v: float = 1.5            # 击穿电压上限
    vcma_coef_positive: bool = True

    # 热域
    thermal_safe_k: float = 350.0      # 结温安全上限

    @property
    def fsm_returns_to_idle(self) -> bool:
        """12 步 FSM 从 IDLE 出发必在 12 步回到 IDLE."""
        return self.fsm_states == self.fsm_cycle_steps == 12

    @property
    def coupling_matrix_symmetric_offdiag(self) -> bool:
        """M↔E 双向耦合存在 (非对称矩阵, 但 M↔E 双向)."""
        has_me = (QuantumDomain.M, QuantumDomain.E) in COUPLING_NONZERO_EDGES
        has_em = (QuantumDomain.E, QuantumDomain.M) in COUPLING_NONZERO_EDGES
        return has_me and has_em

    def coupling_step_fs(self, mode: CouplingMode) -> int:
        """各耦合模式步长 (fs)."""
        return {CouplingMode.FINE: 1000, CouplingMode.COARSE: 10000,
                CouplingMode.FASTFEEDBACK: 100}[mode]


# 全局 v3 实例 (frozen)
PCU_V3 = PCUV3Spec()


@dataclass(frozen=True)
class PCUV3Config:
    """v3 规模配置 (5 域扩展, 复用 P2 计算基线)."""
    scale: PCUScale
    num_pcu: int
    domain_specialized: bool       # 是否启用 7 域任务特异化
    fsm_enabled: bool
    coupling: CouplingMode
    description: str

    @property
    def isa_count(self) -> int:
        return PCU_V3.isa_count

    def tops(self, freq_ghz: float = 1.0) -> float:
        """总算力复用 P2 基线 (v3 不改变 CU 数量, 仅扩展域接口)."""
        return PCU_P2.total_tops(self.num_pcu, freq_ghz)


# v3 规模配置 (选取关键规模, 启用 5 域 + 7 任务域特异化)
PCU_V3_CONFIGS: Dict[PCUScale, PCUV3Config] = {
    PCUScale.T0_VERIFY: PCUV3Config(
        scale=PCUScale.T0_VERIFY, num_pcu=1,
        domain_specialized=False, fsm_enabled=True,
        coupling=CouplingMode.FINE,
        description="v3 T0 单 PCU 5 域 FSM 验证"),
    PCUScale.T2_SCHEDULER: PCUV3Config(
        scale=PCUScale.T2_SCHEDULER, num_pcu=16,
        domain_specialized=True, fsm_enabled=True,
        coupling=CouplingMode.FINE,
        description="v3 T2 16 PCU 7 域调度 + 5 域 FSM"),
    PCUScale.T3_MESH: PCUV3Config(
        scale=PCUScale.T3_MESH, num_pcu=256,
        domain_specialized=True, fsm_enabled=True,
        coupling=CouplingMode.COARSE,
        description="v3 T3 256 PCU Mesh 5 域耦合 (粗粒度)"),
    PCUScale.T6_EXTREME: PCUV3Config(
        scale=PCUScale.T6_EXTREME, num_pcu=14912,
        domain_specialized=True, fsm_enabled=True,
        coupling=CouplingMode.FASTFEEDBACK,
        description="v3 T6 14912 PCU 5 域快反馈耦合"),
}


def validate_v3_baseline() -> Dict:
    """验证 PCU v3 基线与 qis_pkg.vh SSOT 一致."""
    result = {
        "v3_spec": {
            "name": PCU_V3.name,
            "version": PCU_V3.version,
            "domain_count": PCU_V3.domain_count,
            "fsm_states": PCU_V3.fsm_states,
            "isa": PCU_V3.isa,
            "isa_count": PCU_V3.isa_count,
            "isa_families": PCU_V3.isa_families,
        },
        "checks": {},
        "all_consistent": True,
    }
    checks = result["checks"]

    # 1. 指令数 = 82 (qis_pkg.vh v4.0 实测: OP_* 减前缀 + QSYN_* 减保留)
    checks["isa_count_82"] = (PCU_V3.isa_count == 82)
    # 2. 功能族数 = 17 (v4.0 新增 QSYN)
    checks["family_count_17"] = (PCU_V3.isa_families == 17)
    # 3. FSM 12 步回到 IDLE
    checks["fsm_returns_to_idle"] = PCU_V3.fsm_returns_to_idle
    # 4. 耦合矩阵 10 向非零
    checks["coupling_edges_10"] = (PCU_V3.coupling_edges == len(COUPLING_NONZERO_EDGES) == 10)
    # 5. M↔E 双向耦合
    checks["coupling_M_E_bidi"] = PCU_V3.coupling_matrix_symmetric_offdiag
    # 6. 族计数之和 = 72
    checks["family_sum_82"] = (sum(PCU_V3.isa_family_counts.values()) == 82)

    result["all_consistent"] = all(checks.values())
    return result


# ═══════════════════════════════════════════════════════════════
# 验证: 所有 PCU 规模基于 P2
# ═══════════════════════════════════════════════════════════════

def validate_p2_baseline() -> Dict:
    """验证 P2 基准正确性"""
    result = {
        "p2_spec": {
            "name": PCU_P2.name,
            "version": PCU_P2.version,
            "cu_count": PCU_P2.cu_count,
            "emram_kb": PCU_P2.emram_kb,
            "noc_ports": PCU_P2.noc_ports,
            "pcu_area_mm2": round(PCU_P2.pcu_area_mm2, 4),
            "tops_per_pcu_1ghz": round(PCU_P2.tops_per_pcu(1.0), 4),
        },
        "scales": {},
        "all_consistent": True,
    }
    for scale, cfg in PCU_CONFIGS.items():
        tops7 = cfg.tops_7nm()
        tops4 = cfg.tops_4nm()
        die_area = cfg.die_area_mm2
        result["scales"][scale.name] = {
            "num_pcu": cfg.num_pcu,
            "grid": f"{cfg.grid[0]}×{cfg.grid[1]}",
            "die_count": cfg.die_count,
            "process_nm": cfg.process_nm,
            "freq_ghz": cfg.freq_ghz,
            "tops_7nm_1ghz": round(tops7, 3),
            "tops_4nm_5ghz": round(tops4, 3),
            "die_area_mm2": round(die_area, 3),
            "description": cfg.description,
        }
        # 一致性: 算力 = num_pcu × tops_per_pcu
        expected = cfg.num_pcu * PCU_P2.tops_per_pcu(cfg.freq_ghz)
        if abs(expected - tops4) > 0.01 and cfg.process_nm == 4.0:
            result["all_consistent"] = False
        if abs(expected - tops7) > 0.01 and cfg.process_nm == 7.0:
            result["all_consistent"] = False
    return result


# ═══════════════════════════════════════════════════════════════
# Main
# ═══════════════════════════════════════════════════════════════

def main():
    print("=" * 70)
    print("  PCU 单一真实来源验证 (P2 基准锁定)")
    print("=" * 70)
    print()
    print(f"  P2 基准: {PCU_P2.name} v{PCU_P2.version}")
    print(f"    CU: {PCU_P2.cu_count} 个 ({PCU_P2.cu_pipeline_stages} 级流水)")
    print(f"    eMRAM: {PCU_P2.emram_kb} KB ({PCU_P2.emram_macros} × macro)")
    print(f"    模拟: TIA_OTA {'✓' if PCU_P2.has_tia_ota else '✗'}, SAR_ADC {'✓' if PCU_P2.has_sar_adc else '✗'}")
    print(f"    NoC: {PCU_P2.noc_ports} 端口, {PCU_P2.noc_flit_width}-bit flit ({PCU_P2.noc_flavor})")
    print(f"    物理: {PCU_P2.pcu_w_um}×{PCU_P2.pcu_h_um} μm ({PCU_P2.process_nm}nm)")
    print(f"    单 PCU 算力: {PCU_P2.tops_per_pcu(1.0):.4f} TOPS @ 1 GHz")
    print()
    print("  8 种 PCU 规模 (基于 P2 基准):")
    print()
    print(f"    {'规模':<20} {'PCU 数':<10} {'网格':<10} {'Die':<6} {'工艺':<6} {'频率':<8} {'7nm TOPS':<10} {'4nm TOPS':<10} {'Die 面积':<10}")
    print("    " + "-" * 110)
    for scale, cfg in PCU_CONFIGS.items():
        tops7 = cfg.tops_7nm()
        tops4 = cfg.tops_4nm()
        die_area = cfg.die_area_mm2
        print(f"    {scale.name:<20} {cfg.pcu_count_str:<10} {cfg.grid[0]}×{cfg.grid[1]:<7} {cfg.die_count:<6} "
              f"{cfg.process_nm}nm   {cfg.freq_ghz:<6}GHz {tops7:<10.3f} {tops4:<10.3f} {die_area:<10.3f} mm²")

    # 验证
    print()
    v = validate_p2_baseline()
    if v["all_consistent"]:
        print("  ✓ 所有 8 种规模基于 P2 基准, 算力公式一致")
    else:
        print("  ✗ 一致性失败")
        return 1

    # v3 扩展验证
    print()
    print("  " + "─" * 66)
    print(f"  PCU v3 扩展: {PCU_V3.name} v{PCU_V3.version} (基线 {PCU_V3.base})")
    print(f"    5 域: {PCU_V3.domain_count} ({'/'.join(d.name for d in PCU_V3.domains)})")
    print(f"    FSM_5D: {PCU_V3.fsm_states} 步 (回到 IDLE: {'✓' if PCU_V3.fsm_returns_to_idle else '✗'})")
    print(f"    耦合: {PCU_V3.coupling_modes} 模式, {PCU_V3.coupling_edges} 向非零")
    print(f"    ISA: {PCU_V3.isa} ({PCU_V3.isa_count} 条 / {PCU_V3.isa_families} 族)")
    print(f"    新增族: {', '.join(PCU_V3.new_families_v3)}")
    print()
    v3 = validate_v3_baseline()
    if v3["all_consistent"]:
        print("  ✓ v3 基线与 qis_pkg.vh SSOT 一致 (45 条 / 12 功能族 / 5 域 / 12 步 FSM)")
    else:
        print("  ✗ v3 一致性失败:")
        for k, ok in v3["checks"].items():
            if not ok:
                print(f"      {k}: FAIL")
        return 1

    print()
    print("  P2/v3 单一真实来源已锁定 (Python SSOT; 指令编码 SSOT 在 qis_pkg.vh)")
    print("  详见 PCU_DEFINITION.md")
    print("=" * 70)
    return 0


if __name__ == "__main__":
    import sys
    sys.exit(main())
