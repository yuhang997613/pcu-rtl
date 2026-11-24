#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
radix_core.py — 四域混合进制核心 (Hybrid Multi-Radix Core)

物理域混合进制 (Mixed-Radix across four physical domains):

  ┌────────────────────────────────────────────────────────────────┐
  │ 域            │ 物理载体          │ 进制    │ 位权             │
  ├────────────────────────────────────────────────────────────────┤
  │ E 电域        │ 电流有无 (CMOS)   │ base 2  │ 2^k  (经典二进制)│
  │ T 隧穿域      │ 隧穿电流量化级    │ base 3  │ 3^k  (0/1/2 级)  │
  │ M 磁域        │ MTJ 磁态 (P/AP)  │ base 2  │ 2^k  (磁态翻转)  │
  │ P 光域        │ 片上光波长/相位   │ base 4  │ 4^k  (λ0..λ3)   │
  └────────────────────────────────────────────────────────────────┘

核心思想 (Mixed-Radix Fusion):
  一个数 N 可同时用 4 个域表示, 每个域贡献自己的位数/位权:
      N = Σ E_k·2^k + Σ T_k·3^k + Σ M_k·2^k + Σ P_k·4^k
  任一域损坏时, 其余域仍可冗余恢复 → 天然容错 + 多物理通道并行吞吐。

编码模型 (Encode):
  - encode(n)  → 四域符号向量 (E[], T[], M[], P[])
  - decode()   → 从四域向量还原 n (多数域投票 + 加权)

与 WeaveSummer 已有设计的耦合点:
  - E 域 ← qtm_electronic.v / qis_pcu_v3.v (经典 CMOS)
  - T 域 ← cru_tunnel.v (TTC/TMR/TQC 隧穿层) + tunneling_analysis.py
  - M 域 ← emram_ctrl_v2.v + MTJTunnelingModel (CoFeB/MgO)
  - P 域 ← qtm_photonic.v + photonic_excitation_bridge.py
"""

from __future__ import annotations
import math
from dataclasses import dataclass, field
from typing import Dict, List, Optional

# ── 四域进制配置 ──
DOMAIN_BASES: Dict[str, int] = {
    "E": 2,   # 电流有无 — 二进制
    "T": 3,   # 隧穿电流级 — 三进制 (0/1/2 量子化隧穿电流)
    "M": 2,   # MTJ 磁态 — 二进制 (P=0 / AP=1)
    "P": 4,   # 片上光 — 四进制 (4 个波长通道 λ0..λ3)
}

# 域符号名称
DOMAIN_ORDER = ["E", "T", "M", "P"]


@dataclass
class HybridValue:
    """四域混合进制值 — 每域一组符号位 (LSB 在前)"""
    digits: Dict[str, List[int]] = field(default_factory=lambda: {d: [] for d in DOMAIN_ORDER})
    value: int = 0
    domains_used: List[str] = field(default_factory=lambda: list(DOMAIN_ORDER))
    truncated: Dict[str, bool] = field(default_factory=lambda: {d: False for d in DOMAIN_ORDER})

    def domain_digit_count(self, domain: str) -> int:
        return len(self.digits.get(domain, []))


def digits_for(n: int, base: int, width: int) -> List[int]:
    """n 的 base 进制数字 (LSB 在前, 截断到 width 位)"""
    out = []
    x = n
    for _ in range(width):
        out.append(x % base)
        x //= base
    return out


def value_from_digits(ds: List[int], base: int) -> int:
    v = 0
    for i, d in enumerate(ds):
        v += d * (base ** i)
    return v


def encode_hybrid(n: int, widths: Optional[Dict[str, int]] = None) -> HybridValue:
    """把整数 n 编码为四域混合进制符号.

    每域取 width 位 (默认 E:16 T:10 M:16 P:8), 位权 = base^k.
    """
    if n < 0:
        raise ValueError("negative value not supported in v0 (use two's-complement later)")
    widths = widths or {"E": 16, "T": 10, "M": 16, "P": 8}
    hv = HybridValue()
    for d in DOMAIN_ORDER:
        base = DOMAIN_BASES[d]
        w = widths.get(d, 8)
        hv.digits[d] = digits_for(n, base, w)
        # 截断检测: n 超出该域容量时, 该域表示不完整
        hv.truncated[d] = n >= base ** w
    hv.value = n
    return hv


def decode_hybrid(hv: HybridValue, weights: Optional[Dict[str, float]] = None) -> int:
    """从四域符号解码.

    加权融合: 每域独立解码得到 n_d, 最终 n = round(Σ w_d · n_d / Σ w_d).
    weights=None → 等权 (1.0). 加权可用于: 域噪声/置信度感知的容错解码.
    """
    if weights is None:
        weights = {d: 1.0 for d in DOMAIN_ORDER}
    total_w = 0.0
    acc = 0.0
    for d in DOMAIN_ORDER:
        # 截断域不参与解码 (物理上该域无法完整表示 n)
        if hv.truncated.get(d, False):
            continue
        ds = hv.digits.get(d, [])
        if not ds:
            continue
        n_d = value_from_digits(ds, DOMAIN_BASES[d])
        w = weights.get(d, 1.0)
        acc += w * n_d
        total_w += w
    if total_w == 0:
        # Every domain was truncated: the value is outside the representable
        # range of all four.  Returning 0 here used to look like a successful
        # decode, which is the worst possible answer for a fault-tolerance codec.
        raise ValueError(
            "value outside the range of every domain; refusing to return a silent zero")
    return int(round(acc / total_w))


def decode_per_domain(hv: HybridValue) -> Dict[str, int]:
    """每域独立解码值 (用于对比/验证/错误定位)"""
    return {
        d: value_from_digits(hv.digits.get(d, []), DOMAIN_BASES[d])
        for d in DOMAIN_ORDER
    }


def encode_decode_roundtrip(n: int, widths: Optional[Dict[str, int]] = None) -> Dict:
    """完整往返: encode → decode, 返回验证信息"""
    hv = encode_hybrid(n, widths)
    per = decode_per_domain(hv)
    fused = decode_hybrid(hv)
    ok = fused == n
    return {
        "n": n,
        "encoded": hv,
        "per_domain": per,
        "fused": fused,
        "roundtrip_ok": ok,
    }


def mixed_radix_capacity(widths: Dict[str, int]) -> int:
    """一个数在四域表示下的**真实值域**.

    四域是同一个 n 的四份冗余表示 (E/T/M/P 各自编码同一个 n), 所以可表示的值域
    是**单域容量的最大值**, 不是四个容量的乘积。旧实现返回乘积
    (2^16·3^10·2^16·4^8 = 1.66e19, 声称 63.8 bit), 但每一域都只能表示
    max(base**w) = 65536 个不同的数, 乘积不是任何物理量。
    """
    return max(DOMAIN_BASES[d] ** widths.get(d, 8) for d in DOMAIN_ORDER)


def theoretical_bits(widths: Dict[str, int]) -> float:
    """等效信息比特数: log2(容量)"""
    return math.log2(max(1, mixed_radix_capacity(widths)))


# ── 域容错演示: 某域损坏时其余域恢复 ──
def recover_with_domain_loss(hv: HybridValue, lost_domain: str,
                             weights: Optional[Dict[str, float]] = None) -> int:
    """去掉 lost_domain 后, 用剩余域加权解码 (容错路径)"""
    weights = weights or {d: 1.0 for d in DOMAIN_ORDER}
    total_w = 0.0
    acc = 0.0
    for d in DOMAIN_ORDER:
        if d == lost_domain:
            continue
        ds = hv.digits.get(d, [])
        if not ds:
            continue
        n_d = value_from_digits(ds, DOMAIN_BASES[d])
        w = weights.get(d, 1.0)
        acc += w * n_d
        total_w += w
    if total_w == 0:
        return 0
    return int(round(acc / total_w))


if __name__ == "__main__":
    # 冒烟测试
    for n in [0, 1, 42, 255, 1024, 12345, 50000]:
        r = encode_decode_roundtrip(n)
        status = "OK" if r["roundtrip_ok"] else "FAIL"
        print(f"n={n:8d} → E={r['per_domain']['E']:8d} T={r['per_domain']['T']:8d} "
              f"M={r['per_domain']['M']:8d} P={r['per_domain']['P']:8d} fused={r['fused']} [{status}]")
    # 容量
    caps = {"E": 16, "T": 10, "M": 16, "P": 8}
    print(f"\n容量: {mixed_radix_capacity(caps)} 个符号 → {theoretical_bits(caps):.1f} bit")
