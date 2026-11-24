
# -*- coding: utf-8 -*-
"""power_reassessment.py - bottom-up physical power model (replaces x-factor estimate)

Previous model flaw: full-PCU power = core x 8 (arbitrary factor).
This model decomposes every power component with physical parameters:

Per-PCU power components @ N2 (0.55V, 4GHz):
  1. Logic dynamic : gates x E_gate x alpha x f
  2. Flops/clock   : FFs x E_ff x alpha_ff x f  (+ clock tree ~20%)
  3. Regfile SRAM  : KB x E_sram_read x access rate
  4. eMRAM 64KB    : LOW-FREQ access (eMRAM r/w latency ~10-50ns, not per-cycle)
                     + static (non-volatile, low leakage)
  5. NoC interface : flits x E_flit x f
  6. Static leakage: logic + SRAM + eMRAM

Calibration: compare die power density (W/mm2) vs H100 (0.86 W/mm2 @ 700W/814mm2)
             and B200 (1.0 W/mm2 @ 1000W/1000mm2)
"""

from __future__ import annotations
import math
from typing import Dict, List

# ── N2 物理参数 ──
VDD = 0.55
F_GHz = 4.0
# 门能量 @0.55V: ~1.0 fJ (0.65V 时 1.2, 降压 ~0.85x)
E_GATE_FJ = 1.0
ALPHA_LOGIC = 0.20          # 逻辑门活动因子 (4GHz 高负载)
# 触发器: N2 ~6 fJ/GHz/bit (含时钟), 活动 0.25
E_FF_FJ_GHz = 6.0
ALPHA_FF = 0.25
# SRAM: N2 每 KB 读能耗 ~0.08 mW/GHz (0.55V)
E_SRAM_MW_KB_GHZ = 0.08
# eMRAM: 读 0.2 pJ/bit, 写 3 pJ/bit (自旋转移矩写耗能高), 访问延迟 20ns -> 最高 50MHz
E_EMRAM_RD_PJ_BIT = 0.2
E_EMRAM_WR_PJ_BIT = 3.0
EMRAM_ACCESS_MHZ = 10.0     # 数据复用率高, 实际访问率 ~10MHz
EMRAM_ACCESS_BYTES = 32.0   # 每次突发 32B
# NoC: 24-bit flit, 每 flit 每跳 ~1.5 pJ/bit (N2 互连含缓冲)
E_NOC_PJ_BIT = 1.5
NOC_FLITS_CYC = 1.0         # 每周期 1 flit 发出 (5 端口共享)
# 漏电: N2 逻辑漏电 ~5% 动态 (GAA 低漏电); SRAM ~10%; eMRAM 极低
LEAK_LOGIC = 0.05
LEAK_SRAM = 0.10


def per_pcu_power(flit_rate: float = None) -> Dict:
    """自底向上单 PCU 功耗分解

    ``flit_rate`` is the number of 24-bit flits this PCU *injects* per cycle
    (default ``NOC_FLITS_CYC``).  It is the single most sensitive assumption in
    the NoC term: injecting one 24-bit flit every cycle at 4 GHz is 12 GB/s per
    PCU, which is 25% of a whole 48 GB/s waveguide link, so it is only reachable
    for a small fraction of the array.  ``noc_sensitivity()`` tabulates the
    consequence of that choice instead of hiding it in a constant.
    """
    if flit_rate is None:
        flit_rate = NOC_FLITS_CYC
    # 1. 逻辑动态 (CFG-C: 265 门 + 流水线/FSM ~600 门 = 865 门)
    logic_gates = 865
    p_logic = logic_gates * E_GATE_FJ * 1e-15 * ALPHA_LOGIC * F_GHz * 1e9  # W
    # 2. 触发器/时钟 (PCU 流水线/FSM ~400 FF)
    ff_count = 400
    p_ff = ff_count * E_FF_FJ_GHz * 1e-15 * ALPHA_FF * F_GHz * 1e9 * 1.2   # +20% 时钟树
    # 3. SRAM 寄存器堆 (8KB, 每周期访问)
    sram_kb = 8.0
    p_sram = sram_kb * E_SRAM_MW_KB_GHZ * 1e-3 * F_GHz                     # W
    # 4. eMRAM 64KB: 低频访问 (50MHz 突发) + 静态
    #    E_*_PJ_BIT are picojoules -> 1e-12 J/pJ (this was 1e-15 before the audit)
    emram_bytes_per_s = EMRAM_ACCESS_MHZ * 1e6 * EMRAM_ACCESS_BYTES
    p_emram_rd = emram_bytes_per_s * 8 * E_EMRAM_RD_PJ_BIT * 1e-12 * 0.7   # 70% 读
    p_emram_wr = emram_bytes_per_s * 8 * E_EMRAM_WR_PJ_BIT * 1e-12 * 0.3   # 30% 写
    p_emram_static = 64.0 * 0.001e-3                                     # eMRAM 非易失: 漏电 ~1uW/KB
    p_emram = p_emram_rd + p_emram_wr + p_emram_static
    # 5. NoC (24-bit flit, flit_rate flits/cycle)
    #    E_NOC_PJ_BIT is picojoules -> 1e-12 J/pJ (this was 1e-15 before the audit)
    p_noc = flit_rate * 24 * E_NOC_PJ_BIT * 1e-12 * F_GHz * 1e9
    # 6. 静态漏电
    p_leak = (p_logic + p_ff) * LEAK_LOGIC + p_sram * LEAK_SRAM
    total_mw = (p_logic + p_ff + p_sram + p_emram + p_noc + p_leak) * 1e3
    return {
        "logic_mw": round(p_logic * 1e3, 3),
        "ff_clock_mw": round(p_ff * 1e3, 3),
        "sram_mw": round(p_sram * 1e3, 3),
        "emram_mw": round(p_emram * 1e3, 3),
        "noc_mw": round(p_noc * 1e3, 3),
        "leak_mw": round(p_leak * 1e3, 3),
        "total_mw": round(total_mw, 3),
        "flit_rate": flit_rate,
    }


def noc_sensitivity(rates=(0.0, 1 / 256, 1 / 64, 1 / 16, 1 / 4, 1.0), n_pcu: int = 262144,
                    die_area_mm2: float = 10328.5) -> List[Dict]:
    """Die power and efficiency as a function of the NoC injection rate.

    One 24-bit flit per PCU per cycle at 4 GHz is 12 GB/s per PCU; a 48 GB/s
    waveguide link shared by the 5-port NoC interface of a 4x4 cluster only
    sustains ~0.75 GB/s per PCU.  The table makes the assumption auditable.
    """
    out = []
    for r in rates:
        p = per_pcu_power(flit_rate=r)
        total_w = n_pcu * p["total_mw"] / 1e3 * 1.10
        out.append({"flit_rate": r, "per_pcu_mw": p["total_mw"], "noc_mw": p["noc_mw"],
                    "die_w": round(total_w, 0),
                    "tf_per_w": round(2097.152 / total_w, 2),
                    "w_per_mm2": round(total_w / die_area_mm2, 3)})
    return out


def full_die_power(n_pcu: int = 262144, die_area_mm2: float = 10328.5) -> Dict:
    """全片功耗 + 功率密度校准"""
    p = per_pcu_power()
    total_w = n_pcu * p["total_mw"] / 1e3
    # 供电/时钟树开销 ~10%
    total_w *= 1.10
    density = total_w / die_area_mm2
    return {
        "per_pcu": p,
        "n_pcu": n_pcu,
        "total_w": round(total_w, 0),
        "density_w_mm2": round(density, 3),
        "calib_h100": round(density / 0.86, 2),   # H100: 700W/814mm2
        "calib_b200": round(density / 1.0, 2),    # B200: 1000W/1000mm2
    }


def report() -> str:
    p = per_pcu_power()
    f = full_die_power()
    L = []
    L.append("=" * 72)
    L.append("  功耗再评估: 自底向上物理模型 (N2 0.55V @ 4GHz)")
    L.append("=" * 72)
    L.append("")
    L.append("[1] 单 PCU 功耗分解 (mW)")
    L.append("  逻辑动态 (865门 x 1.0fJ x 0.20 x 4GHz):  %.3f" % p["logic_mw"])
    L.append("  触发器/时钟 (400FF + 20%% 时钟树):      %.3f" % p["ff_clock_mw"])
    L.append("  SRAM 寄存器堆 (8KB, 每周期访问):        %.3f" % p["sram_mw"])
    L.append("  eMRAM 64KB (低频 10MHz 突发+静态):      %.3f" % p["emram_mw"])
    L.append("  NoC 接口 (24bit flit/周期):             %.3f" % p["noc_mw"])
    L.append("  静态漏电:                              %.3f" % p["leak_mw"])
    L.append("  ────────────────────────────────────────")
    L.append("  合计:                                  %.3f mW" % p["total_mw"])
    L.append("")
    L.append("[2] 全片 (262,144 PCU, 10329 mm2)")
    L.append("  总功耗: %.0f W (含供电/时钟 10%%)" % f["total_w"])
    L.append("  功率密度: %.3f W/mm2" % f["density_w_mm2"])
    L.append("  校准: vs H100 0.86 W/mm2 -> x%.2f | vs B200 1.0 W/mm2 -> x%.2f" % (
        f["calib_h100"], f["calib_b200"]))
    L.append("")
    L.append("[3] NoC 注入率敏感度 (单位修正后, 这是唯一决定全片功耗的假设)")
    L.append("  每 PCU 每周期 1 个 24-bit flit @4GHz = 12 GB/s/PCU; 一条 48 GB/s 波导被 4x4 簇")
    L.append("  的 5 端口共享时每 PCU 只有 ~0.75 GB/s, 所以 1.0 flit/cycle 只在阵列的一小部分可达。")
    L.append("  %-12s %-12s %-10s %-10s %-10s" % ("flit/cycle", "Per-PCU mW", "NoC mW", "全片 W", "TF/W"))
    for row in noc_sensitivity():
        L.append("  %-12.4g %-12.3f %-10.3f %-10.0f %-10.2f" % (
            row["flit_rate"], row["per_pcu_mw"], row["noc_mw"], row["die_w"], row["tf_per_w"]))
    L.append("  flit/cycle=0 行是地板: 即使 NoC 零能耗, 非 NoC 项合计 %.3f mW/PCU -> %.0f W"
             % (per_pcu_power(flit_rate=0.0)["total_mw"],
                262144 * per_pcu_power(flit_rate=0.0)["total_mw"] / 1e3 * 1.10))
    L.append("")
    L.append("[4] 与之前模型对比")
    L.append("  旧模型: 核 3.57mW x 8 系数 = 28.6mW/PCU -> 8610W (高估 4.4x)")
    L.append("  本模型: 物理分解 %.2f mW/PCU -> %.0f W (单位修正后)" % (p["total_mw"], f["total_w"]))
    L.append("  能效: 2097 TF / %.0f W = %.2f TF/W (vs H100 1.41, B200 2.25)" % (
        f["total_w"], 2097 / f["total_w"]))
    L.append("  注意: 2026-10-18 起的构建把 pJ 常数由 1e-15 修正为 1e-12;")
    L.append("  修正前 eMRAM/NoC 两项各少算 1000x, 由此得到 6.78 mW / 1954 W / 1.07 TF/W。")
    L.append("")
    L.append("[5] 关键洞察")
    L.append("  - eMRAM 写能耗 (3pJ/bit) 高于读 15x: HMAC 累加须留在 SRAM/寄存器")
    L.append("  - 数据移动 (NoC) 占比随阵列规模上升成为主导项: 全片功耗由注入率决定")
    L.append("  - 功率密度 %.3f W/mm2 (注入率 1 flit/cycle): 需液冷或晶圆级散热" % f["density_w_mm2"])
    L.append("=" * 72)
    return "\n".join(L)


if __name__ == "__main__":
    print(report())
