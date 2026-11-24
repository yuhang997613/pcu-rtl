#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
mtj_cell.py — MTJ 磁态域模型 (M 域, base 2)

物理: CoFeB/MgO/CoFeB 磁隧道结 — Δ₁ 能带对称滤波 → 巨 TMR
  - P 态 (平行): 低势垒 (0.40 eV) → 高隧穿电导 → 符号 0
  - AP 态 (反平行): 高势垒 (0.75 eV) → 低隧穿电导 → 符号 1
  - 写入: STT 自旋转移矩 (自旋极化电流隧穿翻转磁矩)
  - 读出: 低偏压 80mV 相干隧穿 (Landauer-Büttiker)

深度耦合: 复用已有 tunneling_analysis.MTJTunnelingModel 的物理参数与
Landauer 电导/透射率计算, 不重复造轮子; 在此之上加:
  1. 符号级接口: symbol ↔ (P/AP 磁态, 读出电流, TMR)
  2. 多 bit MTJ 阵列: 一个整数 ↔ 一组 MTJ 单元的磁态串
  3. 噪声/翻转概率: STT 写入错误率 (Switching probability model)
"""

from __future__ import annotations
import math
import random
from typing import Dict, List, Optional

# 复用已有物理模型 (深度耦合点 1)
try:
    from tunneling_analysis import MTJTunnelingModel, PHI_B_MGO_P, PHI_B_MGO_AP
    _HAS_BASE = True
except Exception:  # 独立运行/测试环境
    _HAS_BASE = False
    PHI_B_MGO_P = 0.40
    PHI_B_MGO_AP = 0.75


class MTJCell:
    """单 MTJ 单元 — 磁态符号模型"""

    def __init__(self, diameter_nm: float = 30.0, rng: Optional[random.Random] = None):
        self.diameter_nm = diameter_nm
        self.state = 0  # 0=P(平行) 1=AP(反平行)
        self.rng = rng or random.Random()
        # 复用已有 Landauer 模型
        if _HAS_BASE:
            self._phys = MTJTunnelingModel()
            self._phys.mtj_diameter_nm = diameter_nm
            self._phys.mtj_area_nm2 = math.pi * (diameter_nm / 2) ** 2
        else:
            self._phys = None

    # ── 物理读出 (复用已有模型) ──
    def read_current_ua(self, v_read_mv: float = 80.0) -> Dict:
        """读出电流: 复用 MTJTunnelingModel.read_current 的物理计算"""
        if self._phys is None:
            # 独立回退: 简化模型 (P 高电导 / AP 低电导)
            r = self._phys_read_fallback(v_read_mv)
        else:
            r = self._phys.read_current(v_read_mv)
        # 根据当前磁态取对应电流
        i_now = r["i_p_ua"] if self.state == 0 else r["i_ap_ua"]
        return {
            "state": self.state,
            "state_name": "P" if self.state == 0 else "AP",
            "i_ua": round(i_now, 2),
            "i_p_ua": r["i_p_ua"],
            "i_ap_ua": r["i_ap_ua"],
            "tmr_pct": r["tmr_theoretical_pct"],
            "v_read_mv": v_read_mv,
        }

    def _phys_read_fallback(self, v_read_mv: float) -> Dict:
        # 简化回退: 不依赖 tunneling_analysis 时使用 (仅供无基础环境)
        g_p = 2.0 * 1.602176634e-19 ** 2 / 6.62607015e-34 * 0.6 * 700
        g_ap = g_p * 0.25
        i_p = g_p * v_read_mv * 1e-3 * 1e6
        i_ap = g_ap * v_read_mv * 1e-3 * 1e6
        return {
            "i_p_ua": round(i_p, 2), "i_ap_ua": round(i_ap, 2),
            "tmr_theoretical_pct": round((g_p - g_ap) / g_ap * 100, 1),
        }

    # ── 写入 (STT 翻转概率模型) ──
    def write(self, target: int, j_ma_cm2: float = 4.0,
              pulse_ns: float = 10.0, temp_k: float = 300.0) -> Dict:
        """STT 写入: 翻转概率基于 Néel-Brown 模型 + 电流超驱.

        P_sw = 1 - exp(-t_p / τ_0 · exp(-Δ_eff (1 - I/Ic0)))
        简化: 翻转概率随电流/时间指数上升, 温度引入热扰动.
        """
        if target not in (0, 1):
            raise ValueError("MTJ state must be 0 or 1")
        # 临界电流密度 (文献: CoFeB/MgO 垂直 MTJ, 10ns)
        jc0 = 4.0  # MA/cm²
        ratio = j_ma_cm2 / jc0
        # 热稳定性因子 Δ (30nm MTJ, Kv/kT)
        delta = 45.0 * (300.0 / temp_k)  # Δ 随温度下降
        # 翻转概率: 电流超驱 + 热辅助 (指数模型)
        p_sw = 1.0 - math.exp(-(pulse_ns / 10.0) * math.exp(-delta * (1.0 - ratio)))
        p_sw = max(0.0, min(1.0, p_sw))
        flipped = self.rng.random() < p_sw
        old = self.state
        self.state = target if flipped else old
        return {
            "target": target, "old": old, "new": self.state,
            "p_sw": round(p_sw, 4), "flipped": flipped,
            "j_ma_cm2": j_ma_cm2, "pulse_ns": pulse_ns, "temp_k": temp_k,
        }

    def symbol(self) -> int:
        return self.state


class MTJArray:
    """多 bit MTJ 阵列 — 整数 ↔ MTJ 磁态串 (M 域符号位)"""

    def __init__(self, width: int = 16, diameter_nm: float = 30.0,
                 seed: int = 7):
        self.width = width
        self.cells = [MTJCell(diameter_nm=diameter_nm,
                              rng=random.Random(seed + i)) for i in range(width)]

    def write_int(self, n: int, j_ma_cm2: float = 4.0,
                  pulse_ns: float = 10.0) -> Dict:
        """把整数 n 写入 MTJ 阵列 (LSB 在最小编号单元)"""
        bits = [(n >> k) & 1 for k in range(self.width)]
        results = []
        for cell, b in zip(self.cells, bits):
            results.append(cell.write(b, j_ma_cm2=j_ma_cm2, pulse_ns=pulse_ns))
        return {"n": n, "bits": bits, "cell_results": results,
                "error_bits": sum(1 for r in results if r["new"] != r["target"])}

    def read_int(self, v_read_mv: float = 80.0) -> int:
        """从 MTJ 阵列读出整数 (直接读磁态)"""
        v = 0
        for k, cell in enumerate(self.cells):
            v |= cell.symbol() << k
        return v

    def read_currents(self) -> List[Dict]:
        return [c.read_current_ua() for c in self.cells]


if __name__ == "__main__":
    print("=== MTJ 单单元物理读出 (复用 tunneling_analysis) ===")
    cell = MTJCell()
    r0 = cell.read_current_ua(80.0)
    print(f"P态: I={r0['i_ua']}uA TMR={r0['tmr_pct']}%")
    cell.write(1, j_ma_cm2=5.0)
    r1 = cell.read_current_ua(80.0)
    print(f"写入AP后: I={r1['i_ua']}uA state={r1['state_name']}")

    print("\n=== MTJ 阵列往返 ===")
    arr = MTJArray(width=16)
    for n in [0, 1, 42, 65535]:
        w = arr.write_int(n, j_ma_cm2=6.0)  # 超驱 → 高翻转概率
        got = arr.read_int()
        print(f"n={n:5d} → 读出 {got:5d} error_bits={w['error_bits']} {'OK' if got == n else 'FAIL'}")
