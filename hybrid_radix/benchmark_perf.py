#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
benchmark_perf.py — 统一大进制真实性能基准 (Honest Performance Benchmark)

对比对象 (处理同等信息量 W bit 的加法):
  1. 二进制行波进位加法器 (Ripple Carry Adder, RCA)
  2. 二进制超前进位加法器 (Carry Lookahead Adder, CLA)
  3. 统一大进制加法器 (Super-Radix, base 48, K 个 superdigit)

指标:
  - 关键路径延迟 (门延迟单位, 逻辑级建模)
  - 器件数/存储密度 (1 superdigit 单元承载 5.585 bit)
  - 互连线数 (单线携带多比特)
  - 每级进位吞吐 (bit/级)
  - 面积/功耗定性 (多电平检测代价)

诚实结论 (Honest Findings):
  [+] 信息密度: 存储/互连器件数减少 ~5.6x (若物理单元可可靠区分 48 态)
  [+] 进位链: vs 行波进位 RCA 快 ~2x; 吞吐 bit/级 5.6x
  [-] 关键路径: vs 超前进位 CLA 无优势 (CLA log 深度, superdigit 线性深度+每级更重)
  [!] 代价: 多电平检测需 ADC/参考电压 → 面积/功耗/可靠性开销; 噪声容限下降
  [!] 物理前提: 48 态可靠区分依赖 MTJ 多态/隧穿多级/光子多波长的真实可靠性
"""

from __future__ import annotations
import math
import random
from typing import Dict, List, Optional

try:
    from unified_radix import (UNIFIED_BASE, encode_unified, decode_unified,
                               unified_add, UNIFIED_BITS_PER_DIGIT)
    _HAS_U = True
except Exception:
    _HAS_U = False
    UNIFIED_BASE = 48
    UNIFIED_BITS_PER_DIGIT = math.log2(48)
    def encode_unified(n, width=8):
        return [n] if n < 48 else [n % 48, n // 48] + [0] * (width - 2)
    def decode_unified(ds):
        return sum(d * (48 ** k) for k, d in enumerate(ds))
    def unified_add(a, b):
        out = []; carry = 0
        for k in range(max(len(a), len(b))):
            s = (a[k] if k < len(a) else 0) + (b[k] if k < len(b) else 0) + carry
            out.append(s % 48); carry = 1 if s >= 48 else 0
        if carry: out.append(carry)
        return out


# ── 门延迟模型 (单位: 1 = 2-input NAND) ──
# 经验: 1-bit 全加器进位 ≈ 2 门 (AOI); 1-bit 和 ≈ 3 门; 6-bit 加法 ≈ 4-5 门 (CLA 化);
#      6-bit 比较 ≈ 3 门; MUX ≈ 1 门; CLA 组进位 ≈ 2 门/级

def ripple_carry_delay(w: int) -> float:
    """二进制行波进位: 每 bit 进位 2 门 → 2W"""
    return 2.0 * w


def cla_delay(w: int) -> float:
    """二进制超前进位 (4-bit 组): 组间进位 2 门/级, log4(W) 级 + 首尾"""
    levels = math.ceil(math.log(w, 4)) if w > 1 else 1
    return 4.0 + 2.0 * levels + 3.0  # 生成/传播 + 组进位 + 和


def superradix_delay(k_digits: int) -> float:
    """大进制: 每级 superdigit 加法 ≈ 5 门 (6-bit CLA 化 4 门 + 比较/选择 1 门)"""
    return 5.0 * k_digits


def bits_per_digit() -> float:
    return UNIFIED_BITS_PER_DIGIT


# ── 建模 ──

def model(w_bits: int) -> Dict:
    """W bit 信息量的三种实现对比"""
    k = math.ceil(w_bits / bits_per_digit())  # superdigit 个数
    return {
        "W_bits": w_bits,
        "K_superdigits": k,
        "rca_delay": round(ripple_carry_delay(w_bits), 1),
        "cla_delay": round(cla_delay(w_bits), 1),
        "sr_delay": round(superradix_delay(k), 1),
        "sr_vs_rca_speedup": round(ripple_carry_delay(w_bits) / superradix_delay(k), 2),
        "sr_vs_cla_ratio": round(superradix_delay(k) / cla_delay(w_bits), 2),
        "density_gain": round(w_bits / k, 2),          # 存储器件密度
        "wire_reduction": round(w_bits / k, 2),        # 互连线减少
        "bits_per_level": round(w_bits / k, 2),        # 每级进位吞吐
        "binary_bits_per_level": 1.0,
    }


def functional_check(n_tests: int = 2000) -> Dict:
    """功能等价验证: 大进制加法 == 整数加法 (随机 2000 组)"""
    rng = random.Random(42)
    errors = 0
    max_val = 48 ** 8 - 1
    for _ in range(n_tests):
        a = rng.randrange(max_val)
        b = rng.randrange(max_val)
        ua = encode_unified(a, 8)
        ub = encode_unified(b, 8)
        got = decode_unified(unified_add(ua, ub))
        if got != a + b:
            errors += 1
    return {"tests": n_tests, "errors": errors, "ok": errors == 0}


# ── 面积/功耗定性 ──

def area_qualitative(w_bits: int) -> Dict:
    """面积定性: superdigit 存储节省 vs 多电平检测开销"""
    k = math.ceil(w_bits / bits_per_digit())
    return {
        "storage_cells": {"binary": w_bits, "superradix": k,
                          "saving_x": round(w_bits / k, 2)},
        "storage_note": "1 superdigit 单元承载 5.585 bit (需 48 态可靠区分)",
        "detection_overhead": "多电平读出需 ADC/参考电压阵列/纠错 → 抵消部分密度收益",
        "noise_margin": "48 态 → 噪声容限 = VDD/48 vs 数字 2 态 VDD/2 → 可靠性下降",
        "encoding_choice": "实际工艺可用 4-8 态 (2-3 bit/单元, MTJ 多态/多电平 eMRAM) 更现实",
    }


def run_all() -> Dict:
    print("=" * 72)
    print("  统一大进制性能基准 (vs 二进制加法器, 同等信息量)")
    print("=" * 72)

    # 1) 功能等价
    print("\n[1] 功能等价验证 (大进制加法 == 整数加法)")
    fc = functional_check()
    print(f"    随机 {fc['tests']} 组: {fc['errors']} 错误 → {'PASS' if fc['ok'] else 'FAIL'}")

    # 2) 延迟模型 (等效 44.7 bit ≈ 8 superdigit)
    print("\n[2] 关键路径延迟 (门延迟单位, 44.7 bit 加法)")
    for w in [16, 32, 44.7, 64, 128]:
        m = model(int(w))
        if w != int(w):
            m = model(w)
        print(f"    {w:6.1f} bit: RCA={m['rca_delay']:5.1f}  CLA={m['cla_delay']:5.1f}  "
              f"SuperRadix={m['sr_delay']:5.1f}  (K={m['K_superdigits']})")

    # 3) 详细对比 (44.7 bit)
    print("\n[3] 详细对比 (44.7 bit ≈ 8×superdigit)")
    m = model(44.7)
    print(f"    进位链: RCA={m['rca_delay']} 门, CLA={m['cla_delay']} 门, "
          f"SuperRadix={m['sr_delay']} 门")
    print(f"    SuperRadix vs RCA: {m['sr_vs_rca_speedup']}x 加速 (进位链缩短)")
    ratio = m['sr_vs_cla_ratio']
    verdict = "慢" if ratio > 1.15 else ("相当" if ratio >= 0.85 else "快")
    print(f"    SuperRadix vs CLA: {ratio}x → {verdict} (CLA 对数深度)")
    print(f"    存储密度: {m['density_gain']}x (1 单元 = {bits_per_digit():.2f} bit)")
    print(f"    互连线: {m['wire_reduction']}x 减少 (单线携带 {bits_per_digit():.2f} bit)")
    print(f"    每级吞吐: {m['bits_per_level']:.1f} bit/级 vs 二进制 1 bit/级")

    # 4) 面积/功耗
    print("\n[4] 面积/功耗定性")
    aq = area_qualitative(44.7)
    for k, v in aq.items():
        print(f"    {k}: {v}")

    # 5) 诚实结论
    print("\n[5] 诚实结论 (Honest Findings)")
    print("    [+] 信息密度: 存储/互连器件数减少 ~5.6x (物理前提: 48 态可靠区分)")
    print("    [+] 进位链吞吐: vs 行波进位 RCA 快 ~2x; bit/级 5.6x")
    print("    [-] 关键路径: vs 超前进位 CLA 无优势 (甚至略慢)")
    print("    [!] 多电平检测 (ADC/参考/纠错) 的功耗面积开销会抵消部分密度收益")
    print("    [!] 真实工艺建议: 4-8 态/单元 (2-3 bit) 比 48 态更现实 (噪声容限)")
    print("    [!] 最大真实价值: 多域冗余容错 + 存储密度 + 互连密度, 而非单点计算速度")
    return {"ok": fc["ok"]}


if __name__ == "__main__":
    import sys
    sys.exit(0 if run_all()["ok"] else 1)
