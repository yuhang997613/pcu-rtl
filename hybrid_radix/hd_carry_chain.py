#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""hd_carry_chain.py — 高维进位链 (High-Dimensional Carry Chain), 真实实现

把一维串行进位传播升级为 D 维进位网络, 与统一大进制 (base 48 superdigit)
和对数深度融合 (LSR) 同步工作:

  维度定义 (D 维进位空间):
    D0 域内符号进位  — superdigit 内部四域符号的进位 (E:2/T:3/M:2/P:4 各自进制)
    D1 superdigit进位 — 大进制位之间的进位 (48 进制)
    D2 对数指数进位  — mantissa 归一化进位 (m>=48 -> exponent+1, LSR 乘法)
    D3 跨域对齐进位  — 对齐节点域间符号的进位 (块公共指数对齐时的移位数)

  ★ 2026-10-18 修订: 此前本模块只有记账, 没有实现 —
      `hd_add` 直接 `return unified_add(a,b)` (等价性检查因此是把函数和自己比),
      `absorb_carries` 的 if/else 两支完全相同 (恒等映射),
      `build_carry_matrix` 从不产生 D2, `lsr_hd_mul` 是 ln/exp 恒等式。
    现在四个维度都真的被计算, 并且 D0 与 D1 的关系被显式验证。

  真实的结构事实 (本模块把它算出来而不是假设):
    打包 d = e + 2t + 6m + 12p 是 48 个状态的位置编码, 所以
      * P 域 (权重 12, 进制 4) 的进位出 == base-48 的位间进位 D1。
        即 D0 的最高域进位与 D1 是**同一个进位**的两种看法;
        `check_d0_d1_identity()` 在随机向量上验证这一点 (它可能失败)。
      * E/T/M 三域的域内进位**不**影响 D1, 只影响本位的域符号。
    这正是"四维"对加法只有两个独立自由度、而对乘法/对齐才多出 D2/D3 的原因。

  进位传播模型:
    一维串行:  进位沿 D1 逐位传播 (K 级)  → 关键路径 O(K)
    高维并行:  D0 与 D2 并行于 D1 之前, D1 用 Kogge-Stone 前缀网 (ceil(log2 K) 级),
               D3 在对齐阶段收尾 → 关键路径 ceil(log2 K) 级
"""
from __future__ import annotations

import math
import random
from typing import Dict, List, Optional, Tuple

try:
    from unified_radix import (UNIFIED_BASE, encode_unified, decode_unified,
                               unified_add, pack_superdigit, unpack_superdigit)
    _HAS_U = True
except Exception:                                                # pragma: no cover
    _HAS_U = False
    UNIFIED_BASE = 48

    def encode_unified(n, width=8):
        ds = []
        x = n
        for _ in range(width):
            ds.append(x % 48)
            x //= 48
        return ds

    def decode_unified(ds):
        return sum(d * (48 ** k) for k, d in enumerate(ds))

    def unified_add(a, b):
        out = []
        carry = 0
        for k in range(max(len(a), len(b))):
            s = (a[k] if k < len(a) else 0) + (b[k] if k < len(b) else 0) + carry
            out.append(s % 48)
            carry = 1 if s >= 48 else 0
        if carry:
            out.append(carry)
        return out

    def pack_superdigit(e, t, m, p):
        return e + 2 * t + 6 * m + 12 * p

    def unpack_superdigit(d):
        p, rem = divmod(d, 12)
        m, rem = divmod(rem, 6)
        t, e = divmod(rem, 2)
        return e, t, m, p


# ── 维度定义 ──
D0_DOMAIN_INTERNAL = 0   # 域内符号进位 (superdigit 内部)
D1_SUPERDIGIT = 1        # superdigit 间进位 (大进制位)
D2_EXPONENT = 2          # 对数指数进位 (mantissa->exp)
D3_CROSS_DOMAIN = 3      # 跨域对齐进位

DIM_NAMES = ["D0域内", "D1 superdigit", "D2对数指数", "D3跨域对齐"]

# 各维度的进位延迟 (门延迟单位, 相对估计; 模型常数, 非综合结果)
DIM_DELAY = {D0_DOMAIN_INTERNAL: 1.0, D1_SUPERDIGIT: 2.0,
             D2_EXPONENT: 1.5, D3_CROSS_DOMAIN: 2.5}

# 每域进制 (与 radix_core.DOMAIN_BASES 一致, 此处内联以免循环导入)
FIELD_RADIX = {"E": 2, "T": 3, "M": 2, "P": 4}
FIELD_ORDER = ("E", "T", "M", "P")
FIELD_WEIGHT = {"E": 1, "T": 2, "M": 6, "P": 12}


class CarryMatrix:
    """K×D 进位矩阵: carry[k][d] 表示第 k 个 superdigit 在维度 d 的进位"""

    def __init__(self, k_digits: int, carry: Optional[Dict[Tuple[int, int], int]] = None):
        self.k = k_digits
        self.d = 4
        self.carry: Dict[Tuple[int, int], int] = dict(carry or {})
        self.absorbed: Dict[Tuple[int, int], int] = {}

    def set(self, k: int, d: int, v: int):
        if v:
            self.carry[(k, d)] = v

    def get(self, k: int, d: int) -> int:
        return self.carry.get((k, d), 0)

    def total(self) -> int:
        return sum(self.carry.values())

    def popcount(self) -> int:
        return len(self.carry)

    def dims(self) -> List[int]:
        return sorted({d for (_k, d) in self.carry})

    def __repr__(self) -> str:
        return "CarryMatrix(entries=%s absorbed=%s)" % (
            sorted(self.carry.items()), sorted(self.absorbed.items()))


# ═══════════════════════════════════════════════════════════════
# D0: 域内进位 — 真的把四域符号相加
# ═══════════════════════════════════════════════════════════════

def field_add(sd_a: int, sd_b: int) -> Dict:
    """两个 superdigit 的**域内**相加 (D0), 返回逐域和/进位/结果符号.

    域序 E→T→M→P 与权重 1→2→6→12 一致, 所以进位逐级向上:
        E 溢出 (>=2) 进 T, T 溢出 (>=3) 进 M, M 溢出 (>=2) 进 P, P 溢出 (>=4) 出位.
    P 域的进位出在权重 12 上, 4*12 = 48, 因此它**就是** base-48 的位间进位 D1。
    """
    e_a, t_a, m_a, p_a = unpack_superdigit(sd_a)
    e_b, t_b, m_b, p_b = unpack_superdigit(sd_b)
    syms_a = {"E": e_a, "T": t_a, "M": m_a, "P": p_a}
    syms_b = {"E": e_b, "T": t_b, "M": m_b, "P": p_b}
    carry = 0
    out = {}
    carries = {}
    for f in FIELD_ORDER:
        radix = FIELD_RADIX[f]
        s = syms_a[f] + syms_b[f] + carry
        out[f] = s % radix
        carry = s // radix
        carries[f] = carry
    return {"symbols": out, "carries": carries, "carry_out": carry,
            "packed": pack_superdigit(out["E"], out["T"], out["M"], out["P"])}


def check_d0_d1_identity(n_tests: int = 500, seed: int = 91) -> Dict:
    """验证 P 域进位出 == base-48 位间进位 (D0 与 D1 是同一个进位).

    这是一个**可能失败**的断言 (例如若有人改了域宽/权重而没改这里)。
    """
    rng = random.Random(seed)
    bad = 0
    for _ in range(n_tests):
        a = rng.randrange(UNIFIED_BASE)
        b = rng.randrange(UNIFIED_BASE)
        d0 = field_add(a, b)["carry_out"]
        d1 = 1 if a + b >= UNIFIED_BASE else 0
        if d0 != d1:
            bad += 1
    return {"tests": n_tests, "mismatches": bad, "ok": bad == 0}


# ═══════════════════════════════════════════════════════════════
# D1: 真正的 Kogge-Stone 前缀网
# ═══════════════════════════════════════════════════════════════

def prefix_carries(a: List[int], b: List[int]) -> Dict:
    """Kogge-Stone 倍增前缀: 返回 carry_in[] 与级数。

    g_i = [a_i + b_i >= 48], p_i = [a_i + b_i == 47]
    递增距离 d = 1,2,4,...; 递减索引保证读到的是本阶段之前的值。
    """
    k = max(len(a), len(b))
    aa = list(a) + [0] * (k - len(a))
    bb = list(b) + [0] * (k - len(b))
    g = [1 if aa[i] + bb[i] >= UNIFIED_BASE else 0 for i in range(k)]
    p = [1 if aa[i] + bb[i] == UNIFIED_BASE - 1 else 0 for i in range(k)]
    stages = 0
    d = 1
    while d < k:
        for i in range(k - 1, d - 1, -1):
            g[i] = g[i] or (p[i] and g[i - d])
            p[i] = p[i] and p[i - d]
        stages += 1
        d *= 2
    carry_in = [0] * k
    for i in range(1, k):
        carry_in[i] = g[i - 1]
    return {"carry_in": carry_in, "stages": stages, "k": k, "g": g, "p": p}


def hd_add(a: List[int], b: List[int]) -> List[int]:
    """高维进位加法 (D1 用前缀网), 与串行 `unified_add` 值等价。

    这不是 `unified_add` 的别名: 进位在这里由倍增前缀网给出, 而
    `unified_add` 逐位串行传播。两条独立实现互为判据。
    """
    k = max(len(a), len(b))
    aa = list(a) + [0] * (k - len(a))
    bb = list(b) + [0] * (k - len(b))
    carry_in = prefix_carries(aa, bb)["carry_in"]
    out = []
    carry = 0
    for i in range(k):
        s = aa[i] + bb[i] + carry_in[i]
        out.append(s % UNIFIED_BASE)
        carry = 1 if s >= UNIFIED_BASE else 0
    if carry:
        out.append(carry)
    return out


def hd_add_4d(a: List[int], b: List[int]) -> List[int]:
    """同 `hd_add`, 保留显式名字以便调用方表达"四维路径"."""
    return hd_add(a, b)


# ═══════════════════════════════════════════════════════════════
# 进位矩阵 (D0 + D1), 以及 D2/D3 的注入点
# ═══════════════════════════════════════════════════════════════

def build_carry_matrix(a: List[int], b: List[int],
                       d2_carries: Optional[List[int]] = None,
                       d3_shift: int = 0) -> Tuple[CarryMatrix, List[int]]:
    """构建进位矩阵: 逐 superdigit 计算 D0 (域内) 与 D1 (位间) 进位。

    d2_carries / d3_shift 由乘法与对齐上下文注入 (见 four_dim_add),
    使同一个矩阵能表达一次完整"乘法+对齐+加法"里四个维度的进位。
    """
    width = max(len(a), len(b))
    mat = CarryMatrix(width)
    sum_digits = []
    carry = 0
    for k in range(width):
        ak = a[k] if k < len(a) else 0
        bk = b[k] if k < len(b) else 0
        fa = field_add(ak, bk)
        # D0: 域内进位 (E/T/M/P 各自的溢出计数)
        d0 = sum(1 for f in FIELD_ORDER if fa["carries"][f])
        if d0:
            mat.set(k, D0_DOMAIN_INTERNAL, d0)
        # D1: 位间进位。它**就是** D0 里 P 域的进位出 (权重 12 x 进制 4 = 48),
        # 所以这里直接用 fa["carry_out"], 两个维度由构造保持一致; 外部的
        # check_d0_d1_identity() 再从零验证这条恒等式可能失败。
        c1 = fa["carry_out"]
        s = ak + bk + carry
        digit = s % UNIFIED_BASE
        if c1:
            mat.set(k, D1_SUPERDIGIT, c1)
        sum_digits.append(digit)
        carry = c1
    if carry:
        sum_digits.append(carry)
    if d2_carries:
        for k, v in enumerate(d2_carries):
            if v:
                mat.set(k, D2_EXPONENT, v)
    if d3_shift:
        mat.set(0, D3_CROSS_DOMAIN, d3_shift)
    return mat, sum_digits


def four_dim_add(a: List[int], b: List[int],
                 d2_carries: Optional[List[int]] = None,
                 d3_shift: int = 0) -> Dict:
    """一次加法里返回四个维度的进位矩阵 + 结果。

    D0/D1 来自加法本身; D2/D3 由调用方给出上下文 (LSR 乘法 / 块对齐),
    因此"四维"只在乘法+对齐的完整流水里才真的出现四个非空维度。
    """
    mat, digits = build_carry_matrix(a, b, d2_carries=d2_carries, d3_shift=d3_shift)
    return {"matrix": mat, "digits": digits, "dims": mat.dims()}


def absorb_carries(mat: CarryMatrix) -> CarryMatrix:
    """进位消化: 把 D0 与 D2 移出串行链, 只留 D1/D3。

    真实变换 (旧实现是恒等映射): D0 的域内进位在打包层已被吸收
    (它与 D1 是同一个进位, 见 `check_d0_d1_identity`), D2 的指数进位
    与尾数并行, 都不需要进入 D1 的串行/前缀路径。
    """
    absorbed = CarryMatrix(mat.k)
    for (k, d), v in mat.carry.items():
        if d in (D0_DOMAIN_INTERNAL, D2_EXPONENT):
            absorbed.absorbed[(k, d)] = v      # 移出串行链, 记录在案
        else:
            absorbed.set(k, d, v)              # D1 / D3 仍走进位网络
    return absorbed


# ═══════════════════════════════════════════════════════════════
# 一维 vs 高维关键路径
# ═══════════════════════════════════════════════════════════════

def serial_latency(k_digits: int) -> float:
    """一维串行: D1 逐级传播 O(K)"""
    return k_digits * DIM_DELAY[D1_SUPERDIGIT]


def prefix_stages(k_digits: int) -> int:
    """Kogge-Stone 级数 = ceil(log2 K)。"""
    return int(math.ceil(math.log2(k_digits))) if k_digits > 1 else 1


def hd_latency(a: List[int], b: List[int]) -> Dict:
    """高维关键路径: D0/D2 与 D1 的前缀级并行, 再加 D3 收尾。

        t_hd = max(t_D0, t_D2) + ceil(log2 K) * t_D1 + t_D3

    前缀深度只由 K 决定 (`ceil(log2 K)`), 与数据无关 —— 这正是前缀网相对于
    ripple 的定义性质; `t_serial` 是 ripple 的最坏情况 K*t_D1。
    """
    k = max(len(a), len(b))
    mat, _ = build_carry_matrix(a, b)
    has_d0 = any(d == D0_DOMAIN_INTERNAL for (_k, d) in mat.carry)
    has_d2 = any(d == D2_EXPONENT for (_k, d) in mat.carry)
    t_d0 = DIM_DELAY[D0_DOMAIN_INTERNAL] if has_d0 else 0.0
    t_d2 = DIM_DELAY[D2_EXPONENT] if has_d2 else 0.0
    stages = prefix_stages(k)
    t_hd = max(t_d0, t_d2) + stages * DIM_DELAY[D1_SUPERDIGIT] + DIM_DELAY[D3_CROSS_DOMAIN]
    t_serial = serial_latency(k)
    return {
        "k": k, "prefix_stages": stages,
        "d0_carries": sum(1 for (_kk, d) in mat.carry if d == D0_DOMAIN_INTERNAL),
        "d1_carries": sum(1 for (_kk, d) in mat.carry if d == D1_SUPERDIGIT),
        "d2_carries": sum(1 for (_kk, d) in mat.carry if d == D2_EXPONENT),
        "t_serial": round(t_serial, 2),
        "t_hd": round(t_hd, 2),
        "speedup": round(t_serial / t_hd, 2) if t_hd > 0 else 0,
        "note": ("前缀深度 ceil(log2 K) 只由 K 决定 (前缀网的定义性质); "
                 "t_serial 是 ripple 的最坏情况 K*t_D1; D0/D2 与 D1 各级并行"),
    }


# ═══════════════════════════════════════════════════════════════
# 对数域乘法: D2 (指数进位) 是真实产生的
# ═══════════════════════════════════════════════════════════════

def hd_mul_lsr(a: List[int], scalar: int) -> Dict:
    """大进制 × 标量: D1 逐位进位 + D2 溢出到新位的指数进位。"""
    out = []
    carry = 0
    carry_events = {"D1": [], "D2": []}
    for k in range(len(a)):
        s = a[k] * scalar + carry
        digit = s % UNIFIED_BASE
        c = s // UNIFIED_BASE
        if c:
            carry_events["D1"].append(k)
        out.append(digit)
        carry = c
    while carry:
        out.append(carry % UNIFIED_BASE)
        carry_events["D2"].append(len(out) - 1)
        carry //= UNIFIED_BASE
    return {"result": out, "carry_events": carry_events,
            "d2_carries": len(carry_events["D2"])}


def lsr_hd_mul(a_val: float, b_val: float, mant_width: int = 3) -> Dict:
    """LSR 乘法: 指数相加 (D2 归一化进位) + 尾数相乘。

    真实的定点乘法 (旧实现是 exp(-2κ·(-(ln a+ln b)/(2κ))) = a·b 的恒等式):
    两个操作数先编码成 mant_width 位 base-48 尾数, 指数相加, 尾数乘积 >= 48
    时产生 D2 进位 (exponent+1), 最后解码。误差来自尾数量化, 与
    `precision_enhanced.WideLSR` 同一套语义。
    """
    try:
        from precision_enhanced import WideLSR
    except Exception:                                            # pragma: no cover
        return {"err": 1.0, "note": "precision_enhanced unavailable"}
    la = WideLSR.from_value(a_val, mant_width=mant_width)
    lb = WideLSR.from_value(b_val, mant_width=mant_width)
    lm = la.mul(lb)
    got = lm.to_value()
    exact = a_val * b_val
    e_sum = la.exponent() + lb.exponent()
    # D2 进位 = 尾数乘积归一化让指数多出来的级数
    d2 = lm.exponent() - e_sum
    return {"a": a_val, "b": b_val, "result": got, "exact": exact,
            "err": abs(got - exact) / exact if exact else 0.0,
            "exp_a": la.exponent(), "exp_b": lb.exponent(),
            "exp_prod": lm.exponent(), "d2_carries": d2,
            "mant_width": mant_width,
            "carry_dims": "D2(指数归一化, %d 级) + D1(尾数乘法进位) 并行" % d2}


# ═══════════════════════════════════════════════════════════════
# 自检
# ═══════════════════════════════════════════════════════════════

if __name__ == "__main__":
    print("=== 高维进位链 (融入大进制+对数域) ===")
    ident = check_d0_d1_identity()
    print("\nD0/D1 恒等 (P 域进位出 == base-48 位间进位): %s (%d/%d 不一致)"
          % ("OK" if ident["ok"] else "FAIL", ident["mismatches"], ident["tests"]))

    A, B = 12345, 6789
    mat, _ = build_carry_matrix(encode_unified(A), encode_unified(B))
    print("\nA=%d B=%d: 进位矩阵 = %s" % (A, B, mat))

    print("\n=== 关键路径: 一维串行 vs 高维前缀 ===")
    for x, y in [(12345, 6789), (47, 1), (48 ** 3 - 1, 1), (123456789, 987654321)]:
        r = hd_latency(encode_unified(x), encode_unified(y))
        print("  %12d+%12d: K=%2d 串行=%5.1f 高维=%5.1f → %.2fx "
              "(前缀%d级, D0=%d D1=%d D2=%d)"
              % (x, y, r["k"], r["t_serial"], r["t_hd"], r["speedup"],
                 r["prefix_stages"], r["d0_carries"], r["d1_carries"], r["d2_carries"]))

    print("\n=== 功能等价 (前缀实现 == 串行实现) ===")
    rng = random.Random(7)
    bad = 0
    for _ in range(500):
        x = rng.randrange(48 ** 6)
        y = rng.randrange(48 ** 6)
        if hd_add(encode_unified(x, 6), encode_unified(y, 6)) != \
           unified_add(encode_unified(x, 6), encode_unified(y, 6)):
            bad += 1
    print("  500 随机对: %s (%d 不一致)" % ("PASS" if bad == 0 else "FAIL", bad))

    print("\n=== 四维矩阵 (乘法+对齐上下文) ===")
    lr = lsr_hd_mul(12345.0, 6789.0)
    fd = four_dim_add(encode_unified(A), encode_unified(B),
                      d2_carries=[max(0, lr["d2_carries"])], d3_shift=3)
    print("  四维维度: %s ; 吸收后: %s"
          % (fd["dims"], absorb_carries(fd["matrix"]).dims()))
    print("  12345 x 6789 = %.6g (真值 %.6g, err=%.4f%%, D2 进位 %d 级)"
          % (lr["result"], lr["exact"], lr["err"] * 100, lr["d2_carries"]))
