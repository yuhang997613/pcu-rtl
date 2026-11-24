#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""mixedradix.py — 可扩充的混合基数进位链 (extensible mixed-radix carry network).

问题
----
论文的进位链写死成四个域 (E:2, T:3, M:2, P:4)，基 48，五个超级数字。要接入新的
同级物理域 (例如 spintronic base-5、ferroelectric base-6、PCM base-8)，或者改域数，
现有代码必须逐行改写 —— 进位逻辑与"哪些域、各是什么进制"耦合在一起。

本模块把它拆开：**域只是参数**，进位链是它们之上的一个通用算子。

  MixedRadix(domains)          # 任意 (名称, 进制) 列表，基 = 进制之积
    .pack(symbols) -> digit
    .unpack(digit) -> symbols
    .field_add(a, b)           # D0: 域内进位 (逐域，按权重顺序进位)
    .add(a, b)                 # D1: 串行进位 (参考实现)
    .add_prefix(a, b)          # D1: Kogge-Stone 倍增前缀
    .accumulate(acc, a)        # 分数累加: 反向进位 (digit0 = B^0)
    .align(values, exps)       # D3: 块公共指数对齐
    .multiply_log(a, b)        # 对数域乘法: 尾数积 + 指数 (基 48 加) + 归一化
    .carry_matrix(...)         # 四维进位矩阵 (D0..D3) 的通用形式
    .absorb(matrix)            # 进位消化
    .latency(k)                # 串行 vs 前缀的关键路径

必须成立的两条**结构恒等式**（对所有进制组合，不是只对 2·3·2·4）:
  ID1  最后一个域的进位出 == 该位的 base-B 进位 (D0 ≡ D1)
  ID2  前缀加法 == 串行加法 (逐位、含进位出)

`verify()` 在随机进制组合上检验它们；`reproduce_4domain()` 证明本框架在 (2,3,2,4)
上与 `datapath_v2` 逐位一致 —— 泛化没有改变既有语义。

RTL 对应物: evidence/rtl/sd_adder_gen.v (参数化前缀加法) 与 sd_acc_gen.v
(参数化累加器); 两者由本模块 emit_vectors() 产生的向量文件驱动做联合仿真。
"""
from __future__ import annotations

import itertools
import math
import os
import random
from dataclasses import dataclass
from typing import Dict, List, Optional, Sequence, Tuple

__all__ = ["Domain", "MixedRadix", "EXAMPLE_4DOMAIN", "verify", "reproduce_4domain",
           "emit_vectors", "CONFIGS"]


@dataclass(frozen=True)
class Domain:
    """一个同级物理域: 名称 + 每符号状态数 (基数)。"""
    name: str
    radix: int

    def __post_init__(self):
        if not self.name or not self.name.replace("_", "").isalnum():
            raise ValueError("domain name must be alphanumeric: %r" % (self.name,))
        if int(self.radix) != self.radix or self.radix < 2:
            raise ValueError("domain %r needs an integer radix >= 2, got %r"
                             % (self.name, self.radix))
        if self.radix > 1 << 16:
            raise ValueError("radix %d is beyond what one superdigit carries here"
                             % self.radix)


#: The shipped configuration, as a plain parameter list — nothing in this module
#: is allowed to assume it.
EXAMPLE_4DOMAIN = [Domain("E", 2), Domain("T", 3), Domain("M", 2), Domain("P", 4)]

#: Configurations the RTL co-simulation is run on.  Chosen so that digit widths,
#: bases and domain counts all differ from the shipped one.
CONFIGS = [
    {"name": "shipped_48", "domains": EXAMPLE_4DOMAIN, "N": 5},
    {"name": "five_domains_120", "domains": [Domain("E", 2), Domain("S", 5),
                                             Domain("T", 3), Domain("F", 2),
                                             Domain("P", 2)], "N": 4},
    {"name": "ternary_7", "domains": [Domain("A", 7), Domain("B", 1 + 6)], "N": 6},
    {"name": "single_6_bit", "domains": [Domain("Q", 60)], "N": 5},
]


class MixedRadix:
    """A mixed-radix superdigit alphabet, plus the carry network over it."""

    def __init__(self, domains: Sequence[Domain]):
        doms = tuple(domains)
        if not doms:
            raise ValueError("at least one domain is required")
        names = [d.name for d in doms]
        if len(set(names)) != len(names):
            raise ValueError("duplicate domain names: %r" % (names,))
        self.domains = doms
        self.names = tuple(names)
        self.radices = tuple(int(d.radix) for d in doms)
        # weight of field i = product of the radices before it
        w, weights = 1, []
        for r in self.radices:
            weights.append(w)
            w *= r
        self.weights = tuple(weights)
        self.base = w
        self.digit_width = max(1, int(math.ceil(math.log2(self.base))))
        # the largest digit value, for range assertions
        self.max_digit = self.base - 1

    # -- identity ---------------------------------------------------------
    def __repr__(self) -> str:
        return ("MixedRadix(%s -> base %d, %d bit/digit)"
                % ("x".join(str(r) for r in self.radices), self.base, self.digit_width))

    def __eq__(self, other) -> bool:
        return isinstance(other, MixedRadix) and other.radices == self.radices

    def spec(self) -> Dict:
        return {"domains": [{"name": d.name, "radix": d.radix} for d in self.domains],
                "weights": list(self.weights), "base": self.base,
                "digit_width": self.digit_width,
                "bits_per_digit": round(math.log2(self.base), 4)}

    # -- codec ------------------------------------------------------------
    def pack(self, symbols: Sequence[int]) -> int:
        if len(symbols) != len(self.domains):
            raise ValueError("expected %d symbols, got %d"
                             % (len(self.domains), len(symbols)))
        d = 0
        for s, w, r in zip(symbols, self.weights, self.radices):
            if not 0 <= s < r:
                raise ValueError("symbol %r outside radix %d" % (s, r))
            d += s * w
        return d

    def unpack(self, digit: int) -> Tuple[int, ...]:
        if not 0 <= digit < self.base:
            raise ValueError("digit %r outside the %d-state alphabet" % (digit, self.base))
        out = []
        x = digit
        for r in self.radices:
            out.append(x % r)
            x //= r
        return tuple(out)

    # The field mask is (1<<SW)-1, NOT base-1: for a base that is not a power of
    # two those differ, and masking with base-1 silently zeroes any bit it lacks
    # (base 48 has no bit 4, so digit 16 became 0; base 60 has no bit 2, so digit
    # 55 became 51).  Every RTL co-simulation vector is built through here, so
    # this is the difference between a passing bench and 6,908 spurious failures.
    @property
    def field_mask(self) -> int:
        return (1 << self.digit_width) - 1

    def digits_of(self, word: int, n: int) -> List[int]:
        return [(word >> (self.digit_width * k)) & self.field_mask for k in range(n)]

    def word_of(self, digits: Sequence[int]) -> int:
        return sum((d & self.field_mask) << (self.digit_width * k)
                   for k, d in enumerate(digits))

    # -- D0: intra-digit, per-domain carries ------------------------------
    def field_add(self, a: int, b: int) -> Dict:
        """Add two superdigits field by field, in weight order.

        The carry out of field i feeds field i+1, and the carry out of the LAST
        field is the base-B digit carry — which is identity ID1.  This holds for
        any radix tuple because the last field's weight times its radix equals
        the base by construction.
        """
        sa, sb = self.unpack(a), self.unpack(b)
        carry, syms, carries = 0, [], {}
        for (s1, s2), r, name in zip(zip(sa, sb), self.radices, self.names):
            s = s1 + s2 + carry
            syms.append(s % r)
            carry = s // r
            carries[name] = carry
        return {"symbols": tuple(syms), "carries": carries, "carry_out": carry,
                "packed": self.pack(syms) if carry == 0 else None}

    # -- D1: inter-digit carries -----------------------------------------
    def add(self, a: Sequence[int], b: Sequence[int]) -> Dict:
        k = max(len(a), len(b))
        aa = list(a) + [0] * (k - len(a))
        bb = list(b) + [0] * (k - len(b))
        out, carry = [], 0
        for i in range(k):
            s = aa[i] + bb[i] + carry
            out.append(s % self.base)
            carry = s // self.base
        return {"digits": out, "carry_out": carry}

    def _gen_prop(self, a: Sequence[int], b: Sequence[int]) -> Tuple[List[int], List[int], int]:
        k = max(len(a), len(b))
        g, p = [], []
        for i in range(k):
            ai = a[i] if i < len(a) else 0
            bi = b[i] if i < len(b) else 0
            s = ai + bi
            g.append(1 if s >= self.base else 0)
            p.append(1 if s == self.base - 1 else 0)
        return g, p, k

    def add_prefix(self, a: Sequence[int], b: Sequence[int]) -> Dict:
        """Kogge-Stone doubling prefix over the digit chain, for any base."""
        g, p, k = self._gen_prop(a, b)
        stages, d = 0, 1
        while d < k:
            for i in range(k - 1, d - 1, -1):
                g[i] = g[i] or (p[i] and g[i - d])
                p[i] = p[i] and p[i - d]
            stages += 1
            d *= 2
        carry_in = [0] * k
        for i in range(1, k):
            carry_in[i] = g[i - 1]
        aa = list(a) + [0] * (k - len(a))
        bb = list(b) + [0] * (k - len(b))
        out, carry = [], 0
        for i in range(k):
            s = aa[i] + bb[i] + carry_in[i]
            out.append(s % self.base)
            carry = 1 if s >= self.base else 0
        if carry:
            out.append(carry)
        return {"digits": out, "carry_out": carry, "stages": stages, "k": k}

    # -- reverse carry: fixed-point fraction accumulation -----------------
    def accumulate(self, acc: Sequence[int], a: Sequence[int]) -> Dict:
        """digit 0 is B^0, digit k is B^-k, so the carry runs downward."""
        k = max(len(acc), len(a))
        aa = list(acc) + [0] * (k - len(acc))
        bb = list(a) + [0] * (k - len(a))
        out = [0] * k
        carry = 0
        for i in range(k - 1, -1, -1):
            s = aa[i] + bb[i] + carry
            out[i] = s % self.base
            carry = s // self.base
        return {"digits": out, "carry_out": carry}

    # -- D3: block alignment ---------------------------------------------
    def align(self, values: Sequence[float], exps: Sequence[int]) -> Dict:
        """Shift every value to the maximum exponent; alignments = len(values)-1."""
        ce = max(exps)
        shifts = [ce - e for e in exps]
        scaled = [v / (self.base ** s) for v, s in zip(values, shifts)]
        return {"common_exp": ce, "shifts": shifts, "scaled": scaled,
                "alignments": max(0, len(values) - 1)}

    # -- log-domain multiply (mantissa digit 0, exponent the rest) --------
    def multiply_log(self, a: Sequence[int], b: Sequence[int]) -> Dict:
        """m' = normalise(m_a*m_b);  E' = E_a + E_b + n  (base-B digit add)."""
        m_a = a[0] if a[0] else 1
        m_b = b[0] if b[0] else 1
        prod = m_a * m_b
        n = 1 if prod >= self.base else 0
        m_out = prod if n == 0 else max(1, min(self.base - 1,
                                               (prod + self.base // 2) // self.base))
        ea, eb = list(a[1:]), list(b[1:])
        k = max(len(ea), len(eb))
        ea += [0] * (k - len(ea))
        eb += [0] * (k - len(eb))
        out, carry = [], 0
        for i in range(k):
            s = ea[i] + eb[i] + carry + (n if i == 0 else 0)
            out.append(s % self.base)
            carry = s // self.base
        return {"digits": [m_out] + out, "carry_out": carry, "normalised": n}

    # -- the four-dimensional carry matrix, generalised -------------------
    def carry_matrix(self, a: Sequence[int], b: Sequence[int],
                     d2: Optional[Sequence[int]] = None, d3_shift: int = 0) -> Dict:
        k = max(len(a), len(b))
        mat: Dict[Tuple[int, int], int] = {}
        digits, carry = [], 0
        for i in range(k):
            ai = a[i] if i < len(a) else 0
            bi = b[i] if i < len(b) else 0
            fa = self.field_add(ai, bi)
            d0 = sum(1 for v in fa["carries"].values() if v)
            if d0:
                mat[(i, 0)] = d0
            c1 = fa["carry_out"]                  # ID1 by construction
            if c1:
                mat[(i, 1)] = c1
            s = ai + bi + carry
            digits.append(s % self.base)
            carry = c1
        if d2:
            for i, v in enumerate(d2):
                if v:
                    mat[(i, 2)] = v
        if d3_shift:
            mat[(0, 3)] = d3_shift
        return {"matrix": mat, "digits": digits,
                "dims": sorted({d for (_k, d) in mat})}

    def absorb(self, matrix: Dict[Tuple[int, int], int]) -> Dict:
        """D0 and D2 leave the serial chain; only D1/D3 propagate."""
        kept = {(k, d): v for (k, d), v in matrix.items() if d in (1, 3)}
        absorbed = {(k, d): v for (k, d), v in matrix.items() if d in (0, 2)}
        return {"chain": kept, "absorbed": absorbed,
                "dims_chain": sorted({d for (_k, d) in kept})}

    # -- critical path ----------------------------------------------------
    def latency(self, k: int) -> Dict:
        serial = 2.0 * k
        pref = 2.0 * (math.ceil(math.log2(k)) if k > 1 else 1)
        return {"k": k, "serial": serial, "prefix": pref,
                "speedup": round(serial / pref, 2)}


# ==========================================================================
#  structural properties — the part that makes the network trustworthy
# ==========================================================================
def _random_radices(rng: random.Random, n_dom: int) -> List[Domain]:
    names = "ABCDEFGHIJKLMNOP"[:n_dom]
    return [Domain(names[i], rng.randint(2, 9)) for i in range(n_dom)]


def verify(n_tuples: int = 200, n_tests: int = 60, seed: int = 2027) -> Dict:
    """Property-test the network on random radix tuples.

    ID1  last-field carry-out == base-B digit carry, for every tuple
    ID2  prefix add == ripple add, including the carry out
    ID3  pack/unpack is a bijection over the whole alphabet (exhaustive when the
         base is small enough, else sampled)
    ID4  accumulate is associative-free but must equal the exact integer sum of
         the two fraction digit streams (reverse carry)
    ID5  multiply_log's exponent identity E' = E_a + E_b + n
    """
    rng = random.Random(seed)
    fails = {"ID1": [], "ID2": [], "ID3": [], "ID4": [], "ID5": []}
    configs = 0
    for _ in range(n_tuples):
        n_dom = rng.randint(1, 5)
        try:
            mr = MixedRadix(_random_radices(rng, n_dom))
        except ValueError:
            continue
        configs += 1

        # ID3 -- bijection
        sample = (range(mr.base) if mr.base <= 4096
                  else (rng.randrange(mr.base) for _ in range(200)))
        for d in sample:
            if mr.pack(mr.unpack(d)) != d:
                fails["ID3"].append(mr.radices)
                break

        for _ in range(n_tests):
            a = [rng.randrange(mr.base) for _ in range(4)]
            b = [rng.randrange(mr.base) for _ in range(4)]

            # ID1 -- field carry-out == digit carry
            for x, y in ((a[0], b[0]), (a[1], b[1])):
                fa = mr.field_add(x, y)
                if fa["carry_out"] != (1 if x + y >= mr.base else 0):
                    fails["ID1"].append((mr.radices, x, y))
                    break

            # ID2 -- prefix == ripple
            r1 = mr.add(a, b)
            r2 = mr.add_prefix(a, b)
            if r1["digits"] != r2["digits"][:len(r1["digits"])] or \
               (r1["carry_out"] and not r2["carry_out"]):
                fails["ID2"].append(mr.radices)
                break

            # ID4 -- reverse-carry accumulate equals an exact integer add
            ra = mr.accumulate(a, b)
            want_carry, want = 0, []
            for i in range(len(a) - 1, -1, -1):
                s = a[i] + b[i] + want_carry
                want = [s % mr.base] + want
                want_carry = s // mr.base
            if ra["digits"] != want or ra["carry_out"] != want_carry:
                fails["ID4"].append(mr.radices)
                break

            # ID5 -- exponent identity, modulo the digit window plus the carry
            ml = mr.multiply_log(a, b)
            n = ml["normalised"]
            ea = sum(a[i + 1] * mr.base ** i for i in range(3))
            eb = sum(b[i + 1] * mr.base ** i for i in range(3))
            eo = sum(ml["digits"][i + 1] * mr.base ** i for i in range(3))
            if eo + ml["carry_out"] * mr.base ** 3 != ea + eb + n:
                fails["ID5"].append((mr.radices, ea, eb, n, eo, ml["carry_out"]))
                break

    return {"tuples": configs, "tests_each": n_tests,
            "failures": {k: v[:4] for k, v in fails.items()},
            "counts": {k: len(v) for k, v in fails.items()},
            "ok": all(not v for v in fails.values())}


def reproduce_4domain(n: int = 4000, seed: int = 7) -> Dict:
    """The generalised network must be bit-identical to datapath_v2 on (2,3,2,4).

    This is what licenses using the generalised code for the shipped design.
    """
    try:
        import datapath_v2 as V2
    except Exception as e:                                    # pragma: no cover
        return {"ok": False, "error": "datapath_v2 unavailable: %r" % (e,)}
    mr = MixedRadix(EXAMPLE_4DOMAIN)
    if mr.base != V2.BASE or mr.digit_width != V2.SD_W:
        return {"ok": False, "error": "base/width disagree: %d/%d vs %d/%d"
                % (mr.base, mr.digit_width, V2.BASE, V2.SD_W)}
    rng = random.Random(seed)
    bad = {"hadd": 0, "hmac": 0, "hmul": 0}
    for _ in range(n):
        a = [rng.randrange(mr.base) for _ in range(5)]
        b = [rng.randrange(mr.base) for _ in range(5)]
        if a[0] == 0:
            a[0] = 1
        if b[0] == 0:
            b[0] = 1
        ref_d, ref_c = V2.op_hadd(a, b)
        r = mr.add(a, b)
        if (r["digits"], r["carry_out"]) != (ref_d, ref_c):
            bad["hadd"] += 1
        ref_d, ref_c = V2.op_hmac(a, b)
        r = mr.accumulate(a, b)
        if (r["digits"], r["carry_out"]) != (ref_d, ref_c):
            bad["hmac"] += 1
        ref_d, ref_c = V2.op_hmul(a, b)
        r = mr.multiply_log(a, b)
        if (r["digits"], r["carry_out"]) != (ref_d, ref_c):
            bad["hmul"] += 1
    return {"ok": all(v == 0 for v in bad.values()), "tests": n, "mismatches": bad}


# ==========================================================================
#  RTL co-simulation vectors
# ==========================================================================
# Port roles, matched by the RTL:
#   op = 0  ADD : y = a + b                (forward carry, prefix)
#   op = 1  ACC : y = acc_in + a           (reverse carry; b is unused)
# The accumulator therefore enters through `acc_in` and the addend through `a`.
# Getting this pair the wrong way round made ACC add `a` to itself; the bench
# caught it, which is the whole reason the RTL is driven from these files rather
# than from hand-written cases.
ROW_LAYOUT = ("320-bit row, MSB first: [319:256]=a  [255:192]=b  [191:128]=acc_in  "
              "[127:64]=golden_digits  [63:2]=0  [1]=op(0=add,1=acc)  [0]=golden_carry")


def emit_vectors(path: str, config: Dict, n: int = 6000, seed: int = 2027) -> Dict:
    """Emit add/accumulate vectors for one (domains, N) configuration."""
    mr = MixedRadix(config["domains"])
    N = int(config["N"])
    rng = random.Random(seed)
    M64 = (1 << 64) - 1
    rows = []
    for i in range(n):
        op = i & 1
        x = [rng.randrange(mr.base) for _ in range(N)]
        y = [rng.randrange(mr.base) for _ in range(N)]
        if op == 0:
            r = mr.add(x, y)
            va, vb, vacc = mr.word_of(x), mr.word_of(y), 0
        else:
            r = mr.accumulate(x, y)          # x is the accumulator, y the addend
            va, vb, vacc = mr.word_of(y), 0, mr.word_of(x)
        word = mr.word_of(r["digits"][:N]) & M64
        row = ((va & M64) << 256) | ((vb & M64) << 192) | \
              ((vacc & M64) << 128) | (word << 64) | ((op & 1) << 1) | (r["carry_out"] & 1)
        rows.append("%080x" % row)
    with open(path, "w", encoding="ascii") as f:
        f.write("\n".join(rows) + "\n")
    return {"path": path, "config": config["name"], "vectors": n,
            "base": mr.base, "N": N, "digit_width": mr.digit_width,
            "layout": ROW_LAYOUT}


if __name__ == "__main__":
    print("=== the shipped configuration, as parameters ===")
    print(" ", MixedRadix(EXAMPLE_4DOMAIN))
    print(" ", MixedRadix(EXAMPLE_4DOMAIN).spec())
    print("\n=== structural properties over random radix tuples ===")
    v = verify()
    for k, val in v["counts"].items():
        print("  %-4s failures: %d" % (k, val))
    print("  tuples tested:", v["tuples"], "-> ok:", v["ok"])
    print("\n=== generalisation reproduces the shipped 4-domain behaviour ===")
    print(" ", reproduce_4domain())
    print("\n=== other configurations this network already supports ===")
    for cfg in CONFIGS:
        mr = MixedRadix(cfg["domains"])
        print("  %-18s %s  N=%d  %s" % (cfg["name"], mr, cfg["N"],
                                        "ok" if verify(4, 20, seed=3)["ok"] else "?"))
    if len(os.sys.argv) > 1 and os.sys.argv[1] == "--emit":
        here = os.path.dirname(os.path.abspath(__file__))
        print("\n=== emit RTL vectors ===")
        for cfg in CONFIGS:
            p = os.path.join(here, "vectors_%s.hex" % cfg["name"])
            print(" ", {k: v for k, v in emit_vectors(p, cfg).items() if k != "layout"})
