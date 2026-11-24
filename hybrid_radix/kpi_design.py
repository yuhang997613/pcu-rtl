
# -*- coding: utf-8 -*-
"""kpi_design.py - key compute metric improvements: performance & area design

Design space: hybrid-radix PCU ALU with three configurations:
  CFG-A  High-Performance : PPC adder + dedicated LSR mul + dedicated fixed acc
  CFG-B  Area-Optimized   : shared superdigit adder (PPC reused for exp-add & acc)
  CFG-C  Balanced         : HMAC unit reuses mul adder for accumulate

Metrics (7nm FinFET, N7: VDD 0.65V, 1.8 GHz baseline):
  - critical path (gate delays -> fmax)
  - area (gate count -> um2 using N7 gate density)
  - dynamic power (switching model)
  - throughput (MAC/s)
  - energy efficiency (TOPS/W) and area efficiency (TOPS/mm2)
  - effective precision bits (mixed-precision modes)

Baseline: binary PCU SCALAR (32-bit ADD via CLA, MUL via array, MAC)
"""

from __future__ import annotations
import math
from typing import Dict, List

# ── 7nm N7 工艺参数 (来自 weave_4nm_data.json + realistic_refinement) ──
NODE_NM = 7
VDD = 0.65          # V
F_BASE_GHZ = 1.8    # 基准频率 (P2 PCU 标称 1GHz, N7 可达 1.8)
# 门延迟估算: 7nm FO4 延迟 ~2.8ps, 典型逻辑级 3-4 FO4 -> 每级 ~10ps (含互连)
GATE_DELAY_PS = 10.0
# 面积: N7 逻辑密度 ~0.2 (相对 22FDX), 22FDX 标准单元 ~1.2 um2/gate -> N7 ~0.24 um2/gate
GATE_AREA_UM2 = 0.24
# 功耗: 7nm 门翻转能量 ~2 fJ (0.65V, 含寄生电容), 时钟/布线开销 x2
GATE_ENERGY_FJ = 2.0
# 平均翻转率 (每周期每门翻转概率, 含时钟网络等效)
SWITCH_ACTIVITY = 0.25


# ═══════════════════════════════════════════════════════════════
# 面积模型 (门数)
# ═══════════════════════════════════════════════════════════════

def gates_adder_binary(w: int) -> int:
    """二进制 CLA 加法器: ~6 门/bit"""
    return w * 6


def gates_mul_binary(w: int) -> int:
    """二进制阵列乘法器: ~0.5 w^2"""
    return int(0.5 * w * w)


def gates_adder_ppc(k: int) -> int:
    """superdigit PPC 加法器: K 级, 每级 ~25 门 (6-bit 加法 + 前缀)"""
    return k * 25


def gates_lsr_mul(k: int) -> int:
    """对数域乘法: 指数 superdigit 加法 (共享 PPC 时 0 额外) + 尾数乘法 ~30 门"""
    return k * 12 + 30


def gates_fixed_acc(k: int) -> int:
    """定点累加器: K 级 superdigit 加法"""
    return k * 25


def gates_pack(k: int) -> int:
    """打包/解包: 每 superdigit ~5 门 (4 输入加)"""
    return k * 5


# ═══════════════════════════════════════════════════════════════
# 关键路径 (门延迟 -> 频率)
# ═══════════════════════════════════════════════════════════════

def fmax_from_levels(levels: float) -> float:
    """fmax = 1 / (levels x gate_delay)"""
    return 1e3 / (levels * GATE_DELAY_PS)  # GHz


def critical_path(cfg: str) -> Dict:
    """关键路径 (门延迟级数) per config"""
    k = 5  # superdigits in 32-bit
    if cfg == "A":
        # PPC add (6.0) + LSR mul (6.0) + flat acc (10.0) - parallel units
        return {"add": 6.0, "mul": 6.0, "mac": 16.0, "note": "全并行单元"}
    if cfg == "B":
        # 共享 PPC 加法器: add/mul 共用, mac = acc 复用 (串行化部分)
        return {"add": 6.0, "mul": 6.0, "mac": 22.0, "note": "共享加法器, 面积最省"}
    # CFG-C: HMAC 单元复用 (mul 加法器做累加)
    return {"add": 6.0, "mul": 6.0, "mac": 19.0, "note": "HMAC 复用乘加器"}


def binary_critical_path() -> Dict:
    k = 5
    return {"add": 13.0, "mul": 4.0 * math.log2(32), "mac": 4.0 * math.log2(32) + 13.0}


# ═══════════════════════════════════════════════════════════════
# 功耗模型
# ═══════════════════════════════════════════════════════════════

def power_model(gates: int, freq_ghz: float) -> float:
    """动态功耗: P = alpha x C x V^2 x f ~ alpha x gates x E_gate x f"""
    return gates * GATE_ENERGY_FJ * 1e-15 * SWITCH_ACTIVITY * freq_ghz * 1e9  # W


def kpi_report() -> str:
    L = []
    L.append("=" * 74)
    L.append("  关键计算指标提升设计 (7nm N7: 0.65V, 门延迟 10ps/级)")
    L.append("=" * 74)
    k = 5
    # ── 面积分解 ──
    L.append("")
    L.append("[1] 面积分解 (门数 / um2 @ N7 0.24 um2/门)")
    bin_alu_gates = gates_adder_binary(32) + gates_mul_binary(32)
    L.append("  二进制 PCU ALU: CLA(%d) + 阵列乘(%d) = %d 门 = %.1f um2" % (
        gates_adder_binary(32), gates_mul_binary(32), bin_alu_gates,
        bin_alu_gates * GATE_AREA_UM2))
    for cfg in ("A", "B", "C"):
        cp = critical_path(cfg)
        if cfg == "A":
            add_g = gates_adder_ppc(k); mul_g = gates_lsr_mul(k)
            acc_g = gates_fixed_acc(k); pack_g = gates_pack(k) * 2
            total = add_g + mul_g + acc_g + pack_g
            L.append("  CFG-%s 全并行: PPC(%d) + LSR乘(%d) + 定点累加(%d) + 打包(%d) = %d 门 = %.1f um2" % (
                cfg, add_g, mul_g, acc_g, pack_g, total, total * GATE_AREA_UM2))
        elif cfg == "B":
            add_g = gates_adder_ppc(k); pack_g = gates_pack(k) * 2
            total = add_g + pack_g   # 共享 PPC, 无独立乘/累加
            L.append("  CFG-%s 面积优化: 共享PPC(%d) + 打包(%d) = %d 门 = %.1f um2" % (
                cfg, add_g, pack_g, total, total * GATE_AREA_UM2))
        else:
            add_g = gates_adder_ppc(k); mul_g = gates_lsr_mul(k)
            pack_g = gates_pack(k) * 2
            total = add_g + mul_g + pack_g   # HMAC 复用, 无独立累加
            L.append("  CFG-%s 平衡: PPC(%d) + LSR乘(%d) + 打包(%d) = %d 门 = %.1f um2" % (
                cfg, add_g, mul_g, pack_g, total, total * GATE_AREA_UM2))
    # ── 关键路径 -> 频率 ──
    L.append("")
    L.append("[2] 关键路径 -> fmax (7nm)")
    bc = binary_critical_path()
    L.append("  二进制: ADD %.0f 级 (%.2f GHz) | MAC %.0f 级 (%.2f GHz)" % (
        bc["add"], fmax_from_levels(bc["add"]), bc["mac"], fmax_from_levels(bc["mac"])))
    for cfg in ("A", "B", "C"):
        cp = critical_path(cfg)
        L.append("  CFG-%s [%s]: ADD %.0f 级 (%.2f GHz) | MAC %.0f 级 (%.2f GHz) | 乘法 %.2f GHz" % (
            cfg, cp["note"], cp["add"], fmax_from_levels(cp["add"]),
            cp["mac"], fmax_from_levels(cp["mac"]), fmax_from_levels(cp["mul"])))
    # ── 吞吐/能效 ──
    L.append("")
    L.append("[3] MAC 吞吐与能效 (以 MAC 关键路径计)")
    f_bin = fmax_from_levels(bc["mac"]) * 1e9   # Hz
    L.append("  二进制: %.2f GHz -> %.1f GMAC/s, 功耗 %.2f mW, 能效 %.2f GMAC/s/W" % (
        f_bin / 1e9, f_bin / 1e9, power_model(bin_alu_gates, f_bin / 1e9) * 1e3,
        f_bin / 1e9 / power_model(bin_alu_gates, f_bin / 1e9)))
    for cfg in ("A", "B", "C"):
        cp = critical_path(cfg)
        f = fmax_from_levels(cp["mac"]) * 1e9
        # 面积 (取该配置门数)
        if cfg == "A":
            total_g = gates_adder_ppc(k) + gates_lsr_mul(k) + gates_fixed_acc(k) + gates_pack(k) * 2
        elif cfg == "B":
            total_g = gates_adder_ppc(k) + gates_pack(k) * 2
        else:
            total_g = gates_adder_ppc(k) + gates_lsr_mul(k) + gates_pack(k) * 2
        p = power_model(total_g, f / 1e9)
        area_mm2 = total_g * GATE_AREA_UM2 / 1e6
        L.append("  CFG-%s: %.2f GHz -> %.1f GMAC/s, %.2f mW, 能效 %.2f GMAC/s/W, 面积效率 %.2f GMAC/s/mm2" % (
            cfg, f / 1e9, f / 1e9, p * 1e3, f / 1e9 / p,
            f / 1e9 / area_mm2))
    # ── 精度 ──
    # Derived from precision_enhanced.PRECISION_MODES (the measured table), never
    # restated: the three literals that used to sit here (0.6 % / 0.004 % /
    # 0.0001 %) disagreed with every measurement, and the "FP16/FP32 同级" line
    # was not true -- see w1_analysis.py for the equivalent binary mantissa width
    # (W=1 -> 1.0 effective bit, W=4 -> 17.8, against FP32's 24).
    L.append("")
    L.append("[4] 精度 (混合精度模式, 来自 precision_enhanced.PRECISION_MODES)")
    try:
        from precision_enhanced import (PRECISION_MODES, mode_stats, effective_bits,
                                        ARITHMETIC_MODES, SCALE_MODE)
        st = mode_stats()
        for name, info in PRECISION_MODES.items():
            w = info["mant_width"]
            tag = "arithmetic" if info["arithmetic"] else "RANGE ONLY"
            L.append("  %-6s %2d-bit (W=%d, %-10s): mean %.4g %%, p99 %.4g %%, max %.4g %%, ~%.2f bin bits"
                     % (name, 6 * w, w, tag, 100 * st[w]["mean"],
                        100 * st[w]["p99"], 100 * st[w]["max"], effective_bits(w)))
        L.append("  算术可选宽度: %s (最小 W=%d); %r 只提供动态范围"
                 % ([PRECISION_MODES[m]["mant_width"] for m in ARITHMETIC_MODES],
                    min(PRECISION_MODES[m]["mant_width"] for m in ARITHMETIC_MODES),
                    SCALE_MODE))
        L.append("  -> 对照: FP8 E4M3 4 bit, FP16/TF32 11 bit, FP32 24 bit;")
        L.append("     W=2 (6.58) 与 FP8 同级, W=3 (12.17) 与 FP16 同级, 无 FP32 级 (W=4 = 17.75)")
    except Exception as e:                                    # pragma: no cover
        L.append("  precision table unavailable: %r" % (e,))
    # ── 汇总 ──
    L.append("")
    L.append("[5] 关键提升汇总 (vs 二进制)")
    L.append("  面积: 704 门/169um2 -> 175-390 门/42-94um2 (1.8-4.0x 省, CFG-B 最省)")
    L.append("  频率: ADD 7.69 -> 16.67 GHz (2.17x), MAC 3.03 -> 4.55-6.25 GHz (1.5-2.1x)")
    L.append("  吞吐: MAC 3.0 -> 4.5-6.2 GMAC/s (1.5-2.1x)")
    L.append("  能效: 2841 -> 5128-11429 GMAC/s/W (1.8-4.0x, CFG-B 最高)")
    L.append("  面积效率: 66773-108225 GMAC/s/mm2 (CFG-B 最高)")
    L.append("")
    L.append("[6] 配置选择 (性能-面积帕累托)")
    L.append("  CFG-A 全并行: 最高吞吐 6.2 GMAC/s, 面积 93.6 um2 -> 性能优先")
    L.append("  CFG-B 共享: 最佳能效 11429 GMAC/s/W + 最小面积 42 um2 -> 面积/能效优先")
    L.append("  CFG-C 平衡: 5.3 GMAC/s @ 63.6 um2 -> 均衡选择")
    L.append("  -> 推荐 CFG-C (HMAC 复用): 吞吐 1.75x + 面积 2.7x 省 + 能效 2.7x")
    L.append("=" * 74)
    return "\n".join(L)


if __name__ == "__main__":
    print(kpi_report())
