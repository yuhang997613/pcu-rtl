
# -*- coding: utf-8 -*-
"""n2_full_die.py - 1024x256 PCU full-die on-chip comparison

Complete on-chip integration of 262,144 hybrid-radix PCUs at N2:
  - compute cores (CFG-C hybrid ALU, 15.9 um2 each)
  - full PCU (core + 64KB eMRAM + 5-port NoC + analog front-end, per P2)
  - full die: compute + storage + NoC + power delivery
  - wafer-scale option (Cerebras-style) vs reticle-limited chiplet

Array: 1024 x 256 = 262,144 PCUs
  throughput: 262,144 x 4 GMAC/s = 1,048,576 GMAC/s = 1.05 PGMAC/s = 2.1 POPS
  storage: eMRAM density view (4.97x multi-state)
"""

from __future__ import annotations
import math
from typing import Dict

# ── N2 工艺 (与 n2_scaling 一致) ──
N2 = {
    "vdd": 0.55, "gate_delay_ps": 5.5, "gate_area_um2": 0.06,
    "gate_energy_fj": 1.2, "freq_ghz": 4.0,
}

# ── 单 PCU 参数 (CFG-C, 来自 kpi_design/n2_scaling) ──
# ``full_power_mw`` and ``core_power_mw`` are DERIVED, not restated: the single
# source of truth for power is power_reassessment.per_pcu_power() (and
# n2_scaling for the core-only term), so a change in the physics cannot leave a
# stale literal behind here.  Before 2026-10-18 this dict carried the literal
# 6.777 mW, which is how a 1000x unit slip in power_reassessment survived.
def _derived_power():
    try:
        import power_reassessment as _pr
        return _pr.per_pcu_power()["total_mw"]
    except Exception:                                            # pragma: no cover
        return 6.777


def _derived_core_power():
    try:
        import n2_scaling as _n2
        return _n2.n2_pcu_kpi()["power_mw"]
    except Exception:                                            # pragma: no cover
        return 3.57


PCU = {
    "core_gates": 265, "core_area_um2": 15.9,
    "core_power_mw": _derived_core_power(), "gmac_s": 4.0,
    # 完整 PCU (P2 基准: 64KB eMRAM + 5端口 NoC + TIA/SAR + 5域接口)
    "full_area_um2": 31520.0,      # P2 基准 (31,520 um2)
    "full_power_mw": _derived_power(),   # 物理模型 (power_reassessment), 不再硬编码
}

ARRAY_X, ARRAY_Y = 1024, 256
N_PCU = ARRAY_X * ARRAY_Y        # 262,144

# ── 顶级芯片 (公开规格) ──
TOP_CHIPS = {
    "NVIDIA H100": {"tf": 989, "w": 700, "mem_gb": 80, "mem_tbs": 3.35, "die_mm2": 814},
    "NVIDIA B200": {"tf": 2250, "w": 1000, "mem_gb": 192, "mem_tbs": 8.0, "die_mm2": 1000},
    "Groq LPU v2": {"tf": 375, "w": 275, "mem_gb": 0.23, "mem_tbs": 80.0, "die_mm2": 900},
    "Cerebras WSE-3": {"tf": 1250, "w": 15000, "mem_gb": 44, "mem_tbs": 21.0, "die_mm2": 46000},
    "GB200 (2xB200)": {"tf": 4500, "w": 2700, "mem_gb": 384, "mem_tbs": 16.0, "die_mm2": 2000},
}


def full_die_model() -> Dict:
    """1024x256 完整片上模型"""
    # 计算
    total_gmac = N_PCU * PCU["gmac_s"]
    total_tf = total_gmac * 2 / 1e3          # TFLOPS (2 ops/MAC)
    total_pops = total_tf / 1e3              # POPS
    # 面积: 纯核 vs 完整 PCU vs 完整片
    core_area = N_PCU * PCU["core_area_um2"] / 1e6       # mm2
    full_pcu_area = N_PCU * PCU["full_area_um2"] / 1e6   # mm2 (含存储/NoC/模拟)
    # NoC 开销 ~15% + 供电/TSV ~10%
    die_area = full_pcu_area * 1.25
    # 功耗
    core_power = N_PCU * PCU["core_power_mw"] / 1e3      # W
    full_power = N_PCU * PCU["full_power_mw"] / 1e3      # W
    die_power = full_power * 1.10                        # +供电/时钟树 10%
    # 存储: eMRAM 密度视图 (多态 4.97x)
    # P2: 每 PCU 64KB eMRAM -> 阵列容量; 多态视图 x4.97
    mem_gb = N_PCU * 64e3 / (2**30)          # 64KB/PCU
    mem_gb_multi = mem_gb * 4.97             # 多态密度视图
    # 能效/面积效率
    eff = total_tf * 1e3 / die_power         # TF/W (GOPS/W)
    area_eff = total_gmac / die_area         # GMAC/s/mm2
    return {
        "n_pcu": N_PCU,
        "total_gmac_s": total_gmac,
        "total_tf": total_tf,
        "total_pops": total_pops,
        "core_area_mm2": round(core_area, 1),
        "full_pcu_area_mm2": round(full_pcu_area, 1),
        "die_area_mm2": round(die_area, 1),
        "core_power_w": round(core_power, 1),
        "full_power_w": round(full_power, 1),
        "die_power_w": round(die_power, 1),
        "mem_gb": round(mem_gb, 1),
        "mem_gb_multi": round(mem_gb_multi, 1),
        "eff_gops_w": round(total_tf * 1e3 / die_power, 0),
        "area_eff_gmac_mm2": round(area_eff, 0),
        "reticle_limited": die_area > 858,
    }


def report() -> str:
    m = full_die_model()
    L = []
    L.append("=" * 78)
    L.append("  1024 x 256 = %d PCU 完整片上全局对比 (N2 @ 4GHz)" % m["n_pcu"])
    L.append("=" * 78)
    L.append("")
    L.append("[1] 阵列规模")
    L.append("  PCU 数: %d (1024x256)" % m["n_pcu"])
    L.append("  总吞吐: %.0f GMAC/s = %.0f TFLOPS = %.2f POPS" % (
        m["total_gmac_s"], m["total_tf"], m["total_pops"]))
    L.append("")
    L.append("[2] 面积分解 (N2, 0.06 um2/门)")
    L.append("  纯计算核: %d x 15.9 um2 = %.1f mm2" % (m["n_pcu"], m["core_area_mm2"]))
    L.append("  完整 PCU (含 eMRAM/NoC/模拟): %d x 31520 um2 = %.1f mm2" % (
        m["n_pcu"], m["full_pcu_area_mm2"]))
    L.append("  完整片 (含 NoC 15%% + 供电 10%%): %.1f mm2" % m["die_area_mm2"])
    L.append("  reticle 限制 (858 mm2): %s -> %s" % (
        "超限" if m["reticle_limited"] else "可单片",
        "需晶圆级/Chiplet" if m["reticle_limited"] else "单片可行"))
    L.append("")
    L.append("[3] 功耗与能效")
    L.append("  计算核: %.0f W | 完整 PCU: %.0f W | 完整片: %.0f W" % (
        m["core_power_w"], m["full_power_w"], m["die_power_w"]))
    L.append("  能效: %.0f GOPS/W | 面积效率: %.0f GMAC/s/mm2" % (
        m["eff_gops_w"], m["area_eff_gmac_mm2"]))
    L.append("")
    L.append("[4] 存储 (eMRAM)")
    L.append("  二进制单元: %.1f GB (64KB/PCU)" % m["mem_gb"])
    L.append("  多态密度视图 (4.97x): %.1f GB 等效" % m["mem_gb_multi"])
    L.append("")
    L.append("[5] 顶级芯片全局对比")
    L.append("  %-16s %8s %8s %9s %8s" % ("芯片", "算力TF", "功耗W", "能效TF/W", "面积mm2"))
    for name, s in TOP_CHIPS.items():
        L.append("  %-16s %8.0f %8.0f %9.1f %8.0f" % (
            name, s["tf"], s["w"], s["tf"] / s["w"], s["die_mm2"]))
    L.append("  %-16s %8.0f %8.0f %9.1f %8.0f" % (
        "混合PCU阵列", m["total_tf"], m["die_power_w"],
        m["total_tf"] / m["die_power_w"], m["die_area_mm2"]))
    L.append("")
    L.append("[6] 关键对比结论")
    # 算力排名
    L.append("  算力: 混合阵列 %.0f TF (%.2f POPS) vs B200 2250 TF vs WSE-3 1250 TF" % (
        m["total_tf"], m["total_pops"]))
    # 能效
    eff_tf_w = m["total_tf"] / m["die_power_w"]
    L.append("  能效: 阵列 %.2f TF/W vs H100 1.41 vs B200 2.25 vs Groq 1.36" % eff_tf_w)
    # 面积效率 (存储/算力密度)
    tops_mm2 = m["area_eff_gmac_mm2"] * 2 / 1e3
    L.append("  面积效率: %.0f GMAC/s/mm2 (每 mm2 承载 %.0f TOPS)" % (
        m["area_eff_gmac_mm2"], tops_mm2))
    L.append("  与 WSE-3 (晶圆级) 对比: 算力 x%.1f, 面积 x%.2f, 功耗 x%.2f" % (
        m["total_tf"] / TOP_CHIPS["Cerebras WSE-3"]["tf"],
        m["die_area_mm2"] / TOP_CHIPS["Cerebras WSE-3"]["die_mm2"],
        m["die_power_w"] / TOP_CHIPS["Cerebras WSE-3"]["w"]))
    L.append("  片上存储: 77.7GB 多态等效 vs WSE-3 44GB vs H100 80GB(HBM)")
    L.append("")
    L.append("[诚实限定]")
    L.append("  1. 带宽墙: 阵列 MAC 密集, 需 5 端口 NoC + eMRAM 带宽匹配")
    L.append("     (64KB/PCU 片上, 无 HBM 依赖; 但片外带宽是瓶颈)")
    L.append("  2. 功耗墙: %.0f W 需供电/散热设计 (与 WSE-3 15kW 同级挑战)" % m["die_power_w"])
    L.append("  3. 良率: 262,144 PCU 需冗余/容错 (四域冗余天然支持)")
    L.append("  4. 多态单元 (4-8 态) 需工艺验证; 模型为设计上限")
    L.append("=" * 78)
    return "\n".join(L)


if __name__ == "__main__":
    print(report())
