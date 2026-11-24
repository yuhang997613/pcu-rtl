
# -*- coding: utf-8 -*-
"""final_assessment.py - final overall advantage assessment (all 8 layers)"""
import math
import random
from typing import Dict

try:
    from unified_radix import UNIFIED_BASE, encode_unified, decode_unified, unified_add
    from hd_carry_chain import hd_latency
    from ppc_carry import depth_compare
    from log_superradix import mul_latency_compare
    from precision_enhanced import WideLSR, mixed_precision_mul, PRECISION_MODES
    from flat_mac import flat_mac, lse_mac, accumulation_cost_compare, alignment_compare
    _HAS_ALL = True
except Exception:
    _HAS_ALL = False


# ── 分层优势表 ──

LAYERS = [
    {
        "layer": "L1 四域混合进制",
        "module": "radix_core",
        "base": "E:2 / T:3 / M:2 / P:4",
        "advantage": "信息密度 4.97x (1 superdigit = 5.585 bit); 四物理域并行; 天然容错 (单域损坏恢复)",
        "cost": "物理前提: 多态可靠区分 (现实 4-8 态)",
    },
    {
        "layer": "L2 统一大进制 base 48",
        "module": "unified_radix",
        "base": "superdigit = e+2t+6m+12p",
        "advantage": "进位链 4->1; 高速计算节点 + 对齐节点; 单通道承载全域信息",
        "cost": "每 superdigit 6-bit 硬件",
    },
    {
        "layer": "L3 对数深度融合",
        "module": "log_superradix",
        "base": "N = mant x 48^exp",
        "advantage": "乘法=指数相加 (64-bit 乘法门数 5.25x 省); 物理域指数律天然匹配 (电流相乘=势垒相加)",
        "cost": "尾数量化误差 (宽尾数解决)",
    },
    {
        "layer": "L4 高维进位链",
        "module": "hd_carry_chain",
        "base": "D0域内/D1 superdigit/D2指数/D3跨域",
        "advantage": "进位消化: 关键路径 2.91x (vs 串行); 进位矩阵多维并行",
        "cost": "进位矩阵逻辑",
    },
    {
        "layer": "L5 精度强化",
        "module": "precision_enhanced",
        "base": "宽尾数 6/12/18/24-bit + 混合精度",
        "advantage": "误差 21%->0.57%->0.012%->0.0003%; 按预算自动选档",
        "cost": "宽尾数硬件 (按需)",
    },
    {
        "layer": "L6 通用计算强化",
        "module": "ppc_carry",
        "base": "Kogge-Stone 前缀进位",
        "advantage": "进位深度 O(K)->O(log2 K): K=8 2.67x, K=32 6.4x",
        "cost": "前缀网络逻辑",
    },
    {
        "layer": "L7 整平累加",
        "module": "flat_mac",
        "base": "对数乘 + 定点累加",
        "advantage": "LUT 1024->0; 累加误差 0.0000% (vs LSE 12-40%)",
        "cost": "定点转换 (块级 1 次)",
    },
    {
        "layer": "L8 消除多余对齐",
        "module": "flat_mac",
        "base": "块级共享指数 + 直接域映射",
        "advantage": "对齐 512->1 (256-MAC 块); E->T 直接查表",
        "cost": "共享指数寄存器/映射表",
    },
]


# ── 最终 MAC 成本 (整平后) ──

def final_mac_cost() -> Dict:
    """Final MAC: log-mul (exponent add via PPC) + fixed-point accumulate (0 LUT).
    vs binary 32-bit: array mul + CLA add.
    """
    w = 32
    # Binary
    bin_mul_gates = 0.5 * w * w          # array multiplier
    bin_mul_levels = 4.0 * math.log2(w)
    bin_add_gates = w * 6
    bin_add_levels = 13.0                # CLA
    bin_mac = bin_mul_gates + bin_add_gates
    bin_levels = bin_mul_levels + bin_add_levels
    # Final LSR-HD-flat: log-mul (PPC exponent add, K=8) + fixed acc (0 LUT)
    k = 8
    logmul_gates = k * 12.0 + 25.0       # exponent add (light) + mantissa mul
    logmul_levels = 6.0 + depth_compare(k)["ppc_delay"]  # PPC for exponent chain
    fixedacc_gates = k * 30.0            # superdigit fixed-point acc, NO LUT
    fixedacc_levels = 10.0
    flat_mac_gates = logmul_gates + fixedacc_gates
    flat_levels = logmul_levels + fixedacc_levels
    return {
        "binary": {"gates": round(bin_mac), "levels": round(bin_levels, 1)},
        "final": {"gates": round(flat_mac_gates), "levels": round(flat_levels, 1)},
        "gate_saving_x": round(bin_mac / flat_mac_gates, 2),
        "level_speedup_x": round(bin_levels / flat_levels, 2),
    }


def final_summary() -> str:
    L = []
    L.append("=" * 70)
    L.append("  整体优势最终评估 (8 层强化后)")
    L.append("=" * 70)
    # MAC 对比
    fm = final_mac_cost()
    L.append("")
    L.append("[MAC 基准: 32-bit 乘法+累加]")
    L.append("  门数: 二进制 %d -> 最终 %d (%sx 省)" % (
        fm["binary"]["gates"], fm["final"]["gates"], fm["gate_saving_x"]))
    L.append("  关键路径: 二进制 %s 级 -> 最终 %s 级 (%sx 快)" % (
        fm["binary"]["levels"], fm["final"]["levels"], fm["level_speedup_x"]))
    # 分层汇总
    L.append("")
    L.append("[8 层强化优势]")
    for ly in LAYERS:
        L.append("  %s [%s]: %s" % (ly["layer"], ly["module"], ly["advantage"]))
    # 诚实的场景定位
    L.append("")
    L.append("[适用场景 (优势明确)]")
    L.append("  1. 乘法密集: 矩阵乘/神经网络/信号处理 (门数+深度优势)")
    L.append("  2. 密度敏感: 存算一体/近存计算 (4.97x 存储/互连密度)")
    L.append("  3. 物理域原生: MTJ/隧穿/光子指数律运算 (零转换)")
    L.append("  4. 精度敏感: 宽尾数 0.0003% 误差 + 混合精度")
    L.append("  5. 容错敏感: 四域冗余 + 单域损坏恢复")
    L.append("")
    L.append("[限制 (诚实)]")
    L.append("  1. 物理前提: 多态单元可靠区分 (现实 4-8 态起步)")
    L.append("  2. 通用标量: 深度已持平 CLA (PPC), 但无额外优势")
    L.append("  3. 工具链: 需专用编译/调度 (QIS 桥已有雏形)")
    L.append("")
    L.append("结论: 不是通用 CPU 替代, 是乘法密集+密度敏感+物理域原生")
    L.append("     加速架构, 8 层强化后优势完整且可量化。")
    L.append("=" * 70)
    return "\n".join(L)


if __name__ == "__main__":
    print(final_summary())
    # 快速数值验证
    print()
    print("[数值验证]")
    rng = random.Random(9)
    prods = []
    for _ in range(8):
        a = 10 ** rng.uniform(0, 3)
        b = 10 ** rng.uniform(0, 3)
        la = WideLSR.from_value(a, mant_width=2)
        lb = WideLSR.from_value(b, mant_width=2)
        prods.append(la.mul(lb))
    f = flat_mac(prods)
    print("  8-MAC 块: 定点累加误差 %.6f%% (align=%d)" % (f["rel_err"] * 100, f["alignments"]))
    mp = mixed_precision_mul(12345.0, 6789.0, 0.001)
    print("  混合精度: mode=%s err=%.5f%%" % (mp["mode"], mp["rel_err"] * 100))
    d = depth_compare(32)
    print("  PPC K=32: 深度 %sx 加速" % d["speedup"])
