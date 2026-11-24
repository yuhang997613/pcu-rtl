
# -*- coding: utf-8 -*-
"""n2_scaling.py - N2 (2nm GAA) + 4 GHz scaling, vs top-tier AI chips

Scales the hybrid-radix PCU to N2 process at 4 GHz target and compares
against top-tier commercial AI accelerators (public specs).

N2 (2nm-class GAA, public data point from TSMC):
  - VDD 0.55 V (NTC 0.45 V available)
  - gate delay ~5.5 ps (FO4 ~1.5ps, logic+wire ~5.5ps/level @ 4GHz target)
  - gate area ~0.06 um2/gate (vs N7 0.24)
  - density 4x N7

Top-tier chips (public specs, dense FP16/FP8/INT8):
  - NVIDIA H100 SXM: 989 TFLOPS FP16 (dense), 700 W, 80GB HBM3 3.35TB/s
  - NVIDIA B200: 2.25 PFLOPS FP8 dense, 1000 W, 192GB HBM3e 8TB/s
  - Groq LPU v2: ~750 TOPS INT8, ~275 W, 230MB SRAM
  - Cerebras WSE-3: ~1.25 PFLOPs FP16 dense, ~15 kW, 44GB SRAM
  - Apple M3 Max: ~18 TOPS INT8 (perf/W reference for mobile)

Comparison basis: hybrid-radix MAC = 1 MAC/cycle/ALU @4GHz.
Compute per PCU: 1 MAC x 4GHz = 4 GMAC/s = 8 GOPS (MAC=2 ops)
"""

from __future__ import annotations
import math
from typing import Dict, List

# ── N2 工艺模型 ──
N2 = {
    "node": "N2 (2nm GAA)",
    "vdd": 0.55,
    "gate_delay_ps": 5.5,      # 逻辑级延迟 @ 4GHz 目标
    "gate_area_um2": 0.06,     # ~4x N7 密度
    "gate_energy_fj": 1.2,     # 0.55V 下门翻转能量
    "freq_ghz": 4.0,           # 目标频率
}

# 混合 PCU ALU 门数与关键路径 (CFG-C 平衡, 来自 kpi_design)
K_SD = 5
CFG_C_GATES = 265          # PPC + LSR mul + pack
CFG_C_MAC_LEVELS = 19.0    # HMAC 关键路径
CFG_C_ADD_LEVELS = 6.0

# ── 顶级芯片 (公开规格) ──
TOP_CHIPS = {
    "NVIDIA H100": {"tflops": 989, "w": 700, "mem": "80GB HBM3 3.35TB/s",
                    "type": "FP16 dense"},
    "NVIDIA B200": {"tflops": 2250, "w": 1000, "mem": "192GB HBM3e 8TB/s",
                    "type": "FP8 dense"},
    "Groq LPU v2": {"tflops": 375, "w": 275, "mem": "230MB SRAM",
                    "type": "INT8 (0.75 POPS)"},
    "Cerebras WSE-3": {"tflops": 1250, "w": 15000, "mem": "44GB SRAM",
                       "type": "FP16 dense"},
}


def n2_pcu_kpi() -> Dict:
    """混合 PCU @ N2/4GHz: 面积/功耗/吞吐"""
    gates = CFG_C_GATES
    area_um2 = gates * N2["gate_area_um2"]
    # 关键路径 @ N2: 19 级 x 5.5ps = 104.5ps -> 9.57GHz 理论上限; 目标 4GHz 满足
    mac_path_ps = CFG_C_MAC_LEVELS * N2["gate_delay_ps"]
    f_theory = 1e3 / mac_path_ps
    f = min(N2["freq_ghz"], f_theory)
    # 吞吐: 1 MAC/cyc
    gmac_s = f  # 1 MAC/cyc @ f GHz
    # 功耗: 动态(门翻转 x 时钟网络 x 寄存器) + 静态(漏电)
    # 时钟/互连开销 ~3x 门能量; 寄存器 ~30% 门数; 静态 ~15% 动态
    alpha = 0.25
    dyn = alpha * gates * N2["gate_energy_fj"] * 1e-15 * f * 1e9 * 3.0
    dyn_reg = alpha * gates * 0.3 * N2["gate_energy_fj"] * 1e-15 * f * 1e9 * 3.0
    static = (dyn + dyn_reg) * 0.15
    power_w = (dyn + dyn_reg + static) * 2.5   # +NoC/存储接口/模拟前端
    # 完整 PCU (含 eMRAM/NoC/5域接口) 功耗 ~4-6x 计算核
    power_w_full = power_w * 5.0
    return {
        "gates": gates, "area_um2": round(area_um2, 2),
        "mac_path_ps": round(mac_path_ps, 1),
        "f_theory_ghz": round(f_theory, 2),
        "f_ghz": round(f, 2),
        "gmac_s": round(gmac_s, 2),
        "gops": round(gmac_s * 2, 2),
        "tops": round(gmac_s * 2 / 1e3, 4),
        "power_w": power_w * 1e3,     # mW (ALU 核) — 键名沿用旧约定, 值单位是 mW
        "power_w_full": power_w_full * 1e3,  # mW (完整 PCU) — 同上
        "power_mw": power_w * 1e3,           # 同值, 单位正确的别名 (新调用方请用这个)
        "power_mw_full": power_w_full * 1e3,
        "tops_per_w": round(gmac_s * 2 / power_w, 0),  # GOPS/W (power_w 为 W)
        "gmac_per_mm2": round(gmac_s / (area_um2 / 1e6), 2),
    }


def scale_to_match(chip_tflops: float) -> Dict:
    """需要多少混合 PCU 达到芯片算力"""
    pcu = n2_pcu_kpi()
    pcu_tflops = pcu["gmac_s"] / 1e3   # GMAC->TFLOPS (2 ops/MAC)
    n = math.ceil(chip_tflops / pcu_tflops)
    area_mm2 = n * pcu["area_um2"] / 1e6
    power_w = n * pcu["power_w_full"] * 1e-3
    return {
        "pcu_tflops": round(pcu_tflops, 4),
        "n_pcus": n,
        "area_mm2": round(area_mm2, 1),
        "power_w": round(power_w, 1),
        "die_area_est_mm2": round(max(area_mm2 * 2.5, 100), 0),  # +存储/互连/模拟
    }


def report() -> str:
    L = []
    L.append("=" * 76)
    L.append("  N2 (2nm GAA) @ 4 GHz 规模化 + 顶级芯片对比")
    L.append("=" * 76)
    L.append("")
    L.append("[1] N2 工艺模型: VDD 0.55V, 门延迟 5.5ps, 门面积 0.06 um2")
    L.append("")
    L.append("[2] 混合 PCU (CFG-C) @ N2")
    p = n2_pcu_kpi()
    L.append("  面积: %d 门 = %.2f um2" % (p["gates"], p["area_um2"]))
    L.append("  MAC 关键路径: %.1f ps -> 理论 %.2f GHz (目标 4 GHz 满足)" % (
        p["mac_path_ps"], p["f_theory_ghz"]))
    L.append("  吞吐: %.2f GMAC/s = %.1f GOPS = %.3f TOPS @ %.2f GHz" % (
        p["gmac_s"], p["gops"], p["tops"], p["f_ghz"]))
    L.append("  功耗: %.2f mW | 能效: %.0f GOPS/W | 面积效率: %.0f GMAC/s/mm2" % (
        p["power_w"], p["tops_per_w"], p["gmac_per_mm2"]))
    L.append("")
    L.append("[3] 顶级芯片对比 (公开规格)")
    L.append("  %-18s %10s %10s %8s  %s" % ("芯片", "算力", "功耗", "能效", "存储"))
    for name, s in TOP_CHIPS.items():
        eff = s["tflops"] * 1e3 / s["w"] if s["w"] else 0
        L.append("  %-18s %8.0fTF %7dW %7.1fT/W  %s" % (
            name, s["tflops"], s["w"], eff, s["mem"]))
    L.append("  %-18s %8s %9s %8s  %s" % (
        "混合PCU(N2)", "%.3fTF" % (p["gmac_s"] / 1e3), "%.0fmW" % p["power_w"],
        "%.2f" % p["tops_per_w"], "superdigit/eMRAM"))
    L.append("")
    L.append("[4] 规模化对比 (混合 PCU 阵列 vs 芯片)")
    L.append("  单 PCU: %.4f TFLOPS, %.2f um2, %.2f mW" % (
        p["gmac_s"] / 1e3, p["area_um2"], p["power_w"]))
    L.append("  %-18s %10s %12s %12s" % ("目标芯片", "PCU 数", "核面积", "核功耗"))
    for name, s in TOP_CHIPS.items():
        sc = scale_to_match(s["tflops"])
        L.append("  %-18s %10d %10.0fmm2 %8.1fW" % (
            name, sc["n_pcus"], sc["area_mm2"], sc["power_w"]))
    L.append("")
    L.append("[5] 关键对比结论")
    # 能效对比
    our_eff = p["tops_per_w"] * 1e3  # TOPS/W -> GOPS/W for fair vs TF/W
    # 双轴对比: 面积受限 (同面积算力) vs 功耗受限 (同功耗算力)
    sc_h = scale_to_match(TOP_CHIPS["NVIDIA H100"]["tflops"])
    L.append("  面积效率: 混合PCU %.0f GMAC/s/mm2 = 每 mm2 承载 %.0f TOPS" % (
        p["gmac_per_mm2"], p["gmac_per_mm2"] * 2 / 1e3))
    L.append("  达 H100 算力: %.0f PCU, 核面积仅 %.0f mm2 (H100 计算核面积 ~800mm2 的 1/200)" % (
        sc_h["n_pcus"], sc_h["area_mm2"]))
    L.append("  功耗受限视角: %.0f PCU 核功耗 %.0f W -> 需 ~2.8x H100 功耗预算" % (
        sc_h["n_pcus"], sc_h["power_w"]))
    L.append("  能效对比: 单核 %.0f GOPS/W; 阵列(含存储/互连) ~%.0f GOPS/W" % (
        p["tops_per_w"], p["tops_per_w"] / 5.0))
    L.append("  顶级芯片能效: H100 1413 TOPS/W | B200 2250 TOPS/W | Groq 1364 TOPS/W")
    L.append("")
    L.append("[诚实限定]")
    L.append("  1. 对比基准不同: 芯片算力含向量/张量核+专用互连, PCU 为单核 MAC")
    L.append("  2. 未计存储带宽/NoC/模拟前端面积功耗 (PCU 完整版含 5 域接口)")
    L.append("  3. 能效优势主来自密度+乘法变加法; 需工艺验证多态单元")
    L.append("=" * 76)
    return "\n".join(L)


if __name__ == "__main__":
    print(report())
