#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
photonic_wave.py — 片上光域模型 (P 域, base 4)

物理: 硅光子波长通道 — 4 个波长通道 (λ0..λ3) 表示四进制数字 0..3
  λ0 = 850nm   (直接带隙探测器, 短距离片上)
  λ1 = 1310nm  (低色散, 中距离)
  λ2 = 1550nm  (电信 C 波段, 低损耗)
  λ3 = 1064nm  (Nd:YAG 泵浦波段, 高功率片上激光)

深度耦合:
  - 复用 photonic_excitation_bridge.ExcitationWavelength 枚举语义
    (DIRECT_850NM / THERMAL_1310NM / TELECOM_1550NM)
  - 与 qtm_photonic.v 的波长通道对应
  - 符号 = 波长索引; 每通道携带光子数 (强度) 作为可靠性/置信度
"""

from __future__ import annotations
import math
import random
from typing import Dict, List, Optional

# 复用已有光子桥的波长语义 (深度耦合点)
try:
    from photonic_excitation_bridge import ExcitationWavelength
    _HAS_BASE = True
except Exception:
    _HAS_BASE = False
    class ExcitationWavelength:
        DIRECT_850NM = 850
        THERMAL_1310NM = 1310
        TELECOM_1550NM = 1550


# 四波长通道 (λ3 补充 1064nm 泵浦)
WAVELENGTHS_NM = [850, 1310, 1550, 1064]


class PhotonicCell:
    """单光子单元 — 四进制波长符号模型"""

    def __init__(self, photon_count: int = 100, loss_db_cm: float = 1.0,
                 rng: Optional[random.Random] = None):
        self.symbol = 0
        self.photon_count = photon_count   # 平均光子数 (强度)
        self.loss_db_cm = loss_db_cm      # 片上波导损耗
        self.rng = rng or random.Random()

    def write(self, symbol: int, photon_count: Optional[int] = None) -> Dict:
        """写入波长符号 (0..3)"""
        if symbol not in (0, 1, 2, 3):
            raise ValueError("photonic symbol must be 0..3")
        self.symbol = symbol
        if photon_count is not None:
            self.photon_count = photon_count
        return {"symbol": symbol, "lambda_nm": WAVELENGTHS_NM[symbol],
                "photon_count": self.photon_count}

    def read(self, length_cm: float = 0.1, detect_prob: float = 0.9) -> Dict:
        """读出: 光子衰减 + 探测概率 → 符号 (带置信度)"""
        # 波导损耗: N_out = N_in × 10^(-αL/10)
        n_out = self.photon_count * 10 ** (-self.loss_db_cm * length_cm / 10.0)
        # 探测: 每个光子独立探测概率 (泊松 → 检测到≥1 概率)
        p_detect = 1.0 - math.exp(-n_out * detect_prob)
        # 噪声: 误探测概率 (暗计数)
        p_false = 0.01
        detected = self.rng.random() < p_detect
        false_alarm = (not detected) and (self.rng.random() < p_false)
        symbol = self.symbol
        if false_alarm:
            symbol = self.rng.randrange(4)  # 错误符号
        confidence = p_detect if detected else (1.0 - p_false)
        return {"symbol": symbol, "lambda_nm": WAVELENGTHS_NM[symbol],
                "confidence": round(confidence, 3),
                "detected": detected, "false_alarm": false_alarm,
                "n_photons_out": round(n_out, 1)}

    def symbol_value(self) -> int:
        return self.symbol


class PhotonicArray:
    """多波长通道阵列 — 整数 ↔ 四进制波长串 (P 域)"""

    def __init__(self, width: int = 8, photon_count: int = 100,
                 seed: int = 3):
        self.width = width
        self.cells = [PhotonicCell(photon_count=photon_count,
                                   rng=random.Random(seed + i))
                      for i in range(width)]

    def write_int(self, n: int) -> Dict:
        digits = []
        x = n
        for _ in range(self.width):
            digits.append(x % 4)
            x //= 4
        for cell, d in zip(self.cells, digits):
            cell.write(d)
        return {"n": n, "digits": digits}

    def read_int(self) -> int:
        v = 0
        for k, cell in enumerate(self.cells):
            v += cell.symbol_value() * (4 ** k)
        return v

    def read_with_confidence(self) -> Dict:
        reads = [c.read() for c in self.cells]
        v = sum(r["symbol"] * (4 ** k) for k, r in enumerate(reads))
        conf = sum(r["confidence"] for r in reads) / len(reads)
        return {"value": v, "confidence": round(conf, 3), "cells": reads}


if __name__ == "__main__":
    print("=== 光子四进制单元 ===")
    c = PhotonicCell()
    for s in (0, 1, 2, 3):
        c.write(s)
        r = c.read()
        print(f"符号 {s} → λ={r['lambda_nm']}nm 读出={r['symbol']} conf={r['confidence']}")
    print("\n=== 光子阵列往返 ===")
    arr = PhotonicArray(width=8)
    for n in [0, 1, 42, 65535]:
        arr.write_int(n)
        got = arr.read_int()
        rc = arr.read_with_confidence()
        print(f"n={n:5d} → 读出 {got:5d} conf={rc['confidence']} {'OK' if got == n else 'FAIL'}")
