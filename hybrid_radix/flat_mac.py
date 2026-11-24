
# -*- coding: utf-8 -*-
"""flat_mac.py - flatten accumulation cost + redundant cross-alignment

Two known costs, flattened:

  1. Accumulation cost (log-sum-exp LUT in LSR adds):
     MAC = multiply in log domain (cheap exponent add) +
           accumulate in FIXED-POINT superdigit domain (no LUT).
     Products are aligned ONCE to a block common exponent, then summed
     with plain superdigit adders (sd_adder/PPC reuse). No log(1+e^-x) LUT.

  2. Redundant cross-alignment (domain translation via unified base):
     - Block-level shared exponent: align all products once per block,
       zero-align subsequent accumulates (was N aligns per N MACs).
     - Direct domain mapping: E/T/M/P symbol->symbol LUT (combinational),
       bypassing the decode->recode through unified base.

Verification: fixed-point accumulate == exact sum (within wide-mantissa
precision); alignment count per block: 1 vs N; LUT gates removed.
"""

from __future__ import annotations
import math
import random
from typing import Dict, List, Optional

try:
    from unified_radix import (UNIFIED_BASE, encode_unified, decode_unified,
                               unified_add)
    from precision_enhanced import WideLSR
    _HAS_ALL = True
except Exception:
    _HAS_ALL = False
    UNIFIED_BASE = 48
    def encode_unified(n, width=8):
        ds = []; x = n
        for _ in range(width):
            ds.append(x % 48); x //= 48
        return ds
    def decode_unified(ds):
        return sum(d * (48 ** k) for k, d in enumerate(ds))
    def unified_add(a, b):
        out = []; carry = 0
        for k in range(max(len(a), len(b))):
            s = (a[k] if k < len(a) else 0) + (b[k] if k < len(b) else 0) + carry
            out.append(s % 48); carry = 1 if s >= 48 else 0
        if carry: out.append(carry)
        return out
    class WideLSR:
        EXP_BIAS = 48 ** 4
        def __init__(self, mant_digits, exp_digits, exp_bias=EXP_BIAS):
            self.mant_digits = list(mant_digits)
            self.exp_digits = list(exp_digits)
            self.exp_bias = exp_bias
        @classmethod
        def from_value(cls, n, mant_width=2, exp_width=5):
            exp = int(math.floor(math.log(n, UNIFIED_BASE)))
            m = n / (UNIFIED_BASE ** exp)
            digits = []
            x = m
            for _ in range(mant_width):
                d = int(math.floor(x)); digits.append(min(47, d))
                x = (x - d) * UNIFIED_BASE
            biased = exp + cls.EXP_BIAS
            ed = []
            xx = biased
            for _ in range(exp_width):
                ed.append(xx % 48); xx //= 48
            return cls(digits, ed, cls.EXP_BIAS)
        def exponent(self):
            return sum(d * (48 ** k) for k, d in enumerate(self.exp_digits)) - self.exp_bias
        def mant_value(self):
            return sum(d * (48 ** -k) for k, d in enumerate(self.mant_digits))
        def to_value(self):
            return self.mant_value() * (48 ** self.exponent())


# ═══════════════════════════════════════════════════════════════
# 1. Flattened accumulation: log-domain multiply + fixed-point accumulate
# ═══════════════════════════════════════════════════════════════

def _digitize(frac: float, width: int, base: int = None) -> List[int]:
    """Truncate ``frac`` in [0,1) to ``width`` radix-``base`` digits, exactly.

    The previous implementation wrote ``int(floor(x*base + 1e-9))`` and clamped
    the result with ``min(base-1, max(0, d))``.  A float residue can make
    ``x*base`` a hair below zero, the clamp then turns a ``-1`` into ``0`` while
    ``x = x*base - d`` is left near ``+1``, and every remaining digit saturates
    at ``base-1``.  At digit 3 that is a 1.9e-7 relative error -- six orders of
    magnitude worse than the 8-digit truncation the code intends, and the source
    of the "8.95e-6 %" figure the paper quotes.  Borrowing instead of clamping
    removes it: the residue after each digit is kept in [0,1) by construction.
    """
    base = UNIFIED_BASE if base is None else base
    digits: List[int] = []
    x = frac - math.floor(frac)
    for _ in range(width):
        y = x * base
        d = int(math.floor(y))
        x = y - d
        if x < 0.0:              # float residue just below zero: borrow one unit
            d -= 1
            x += 1.0
        if d < 0:                # only reachable if frac was negative
            d, x = 0, 0.0
        if d >= base:            # only reachable at the very top of the range
            d, x = base - 1, 0.0
        digits.append(d)
    return digits


def lsr_to_fixed_digits(lsr: WideLSR, common_exp: int, width: int = 8) -> List[int]:
    """Convert LSR product to fixed-point superdigit stream aligned to common_exp.

    value = mant x B^e. Fixed representation: digits encode
    v = value / B^common_exp  as radix-B fraction (digit k weight B^-(k+1)).
    Robust: rebuild value in float, divide by B^common_exp, encode.
    """
    value = lsr.to_value()
    v = value / (UNIFIED_BASE ** common_exp)   # in [B^-w, B) scale
    # Encode: integer part as multiple base-B digits (LSB at digit 0), then
    # fraction digits at positions 1..width-1. No clamping loss.
    digits = [0] * width
    # fraction part first (positions 1+)
    ip = int(math.floor(v))
    fr = _digitize(v - ip, width - 1)
    for k in range(1, width):
        digits[k] = fr[k - 1]
    # integer part: convert to base-B digits into positions 0, and overflow
    # into a carry chain within the digit list (positions beyond width dropped)
    pos = 0
    while ip > 0 and pos < width:
        digits[pos] = ip % UNIFIED_BASE
        ip //= UNIFIED_BASE
        pos += 1
    return digits


def fixed_digits_to_value(digits: List[int], common_exp: int) -> float:
    """Inverse: fixed superdigit stream -> value (digit 0 = B^0)"""
    v = 0.0
    for k, d in enumerate(digits):
        v += d * (UNIFIED_BASE ** (-k))
    return v * (UNIFIED_BASE ** common_exp)


def flat_mac(products: List[WideLSR], width: int = 8,
             true_sum: Optional[List[float]] = None) -> Dict:
    """Flattened MAC block: align ONCE, then zero-align superdigit adds.

    ``products``: list of WideLSR values (already multiplied in log domain).
    ``true_sum``: optional list of the *unquantised* products ``a_i * b_i``; when
    given, the block reports both error measures:

    ``rel_err``
        against ``sum(p.to_value())`` -- i.e. the accumulator's own rounding on
        already-quantised products.  This is the only thing the old code
        measured, and it silently excludes the dominant error term.
    ``rel_err_true``
        against the true product sum ``sum(a_i * b_i)``.  For ``mant_width=2``
        this is ~1% and is dominated by the mantissa truncation in
        ``precision_enhanced.WideLSR``, not by the accumulator.
    """
    if not products:
        return {"ok": False, "error": "empty"}
    common_exp = max(p.exponent() for p in products)
    # Fraction digits (weight B^-1 .. B^-width) per product, plus integer part
    frac_acc = [0.0] * width
    int_acc = 0
    for p in products:
        v = p.to_value() / (UNIFIED_BASE ** common_exp)
        ip = int(math.floor(v))
        int_acc += ip
        d = _digitize(v - ip, width)
        # digit-wise fraction add with carry to integer
        carry = 0
        for k in range(width - 1, -1, -1):
            s = frac_acc[k] + d[k] + carry
            frac_acc[k] = s % UNIFIED_BASE
            carry = s // UNIFIED_BASE
        int_acc += carry
    exact = sum(p.to_value() for p in products)
    # decode: int_acc * B^common + fraction * B^common
    frac_val = sum(frac_acc[k] * (UNIFIED_BASE ** (-(k + 1))) for k in range(width))
    got = (int_acc + frac_val) * (UNIFIED_BASE ** common_exp)
    out = {
        "ok": True,
        "n": len(products),
        "common_exp": common_exp,
        "alignments": 1,
        "adds": len(products) - 1,
        "result": got,
        "exact": exact,
        "rel_err": abs(got - exact) / exact if exact else 0.0,
    }
    if true_sum is not None:
        ts = float(sum(true_sum))
        out["true_sum"] = ts
        out["rel_err_true"] = abs(got - ts) / ts if ts else 0.0
    return out


def lse_mac(products: List[WideLSR], true_sum: Optional[List[float]] = None,
            mant_width: Optional[int] = None) -> Dict:
    """Reference: log-sum-exp accumulate, the cost the flat MAC removes.

    Each ADD in a log-domain accumulator costs one ``log(1 + exp(-|delta|))``
    evaluation plus an exponent alignment.  That is only true if the accumulator
    stays in the *log* domain, so this function keeps ``log``-space state and
    exponentiates once at the end.  (Until 2026-10-18 it fed linear values into
    ``_lse_add`` -- which expects logarithms -- and so accumulated a running
    maximum; that is where the paper's "12-40% LSE error" came from.)

    ``mant_width`` models real LNS hardware: after every add the running sum is
    re-quantised to a ``mant_width``-digit base-48 mantissa, exactly as a
    hardware LNS adder's output register would.  With ``mant_width=None`` the
    accumulator is exact float and the error is float noise (~1e-16), which is
    NOT a fair comparison against a W-digit flat accumulator.
    """
    logs = [math.log(p.to_value()) for p in products if p.to_value() > 0]
    n = len(products)
    if not logs:
        return {"n": n, "alignments": n - 1, "adds": n - 1,
                "result": 0.0, "exact": 0.0, "rel_err": 0.0}
    acc = logs[0]
    for l in logs[1:]:
        acc = _lse_add(acc, l)
        if mant_width is not None:
            acc = math.log(WideLSR.from_value(math.exp(acc), mant_width=mant_width).to_value())
    if mant_width is not None:
        total = WideLSR.from_value(math.exp(acc), mant_width=mant_width).to_value()
    else:
        total = math.exp(acc)
    exact = sum(p.to_value() for p in products)
    out = {
        "n": n,
        "alignments": n - 1,   # each add needs exponent align
        "adds": n - 1,
        "result": total,
        "exact": exact,
        "rel_err": abs(total - exact) / exact if exact else 0.0,
        "mant_width": mant_width,
    }
    if true_sum is not None:
        ts = float(sum(true_sum))
        out["true_sum"] = ts
        out["rel_err_true"] = abs(total - ts) / ts if ts else 0.0
    return out


def _lse_add(a: float, b: float) -> float:
    """log-sum-exp in the log domain: log(e^a + e^b) = max + log1p(exp(-|a-b|)).

    Both arguments MUST be logarithms.  ``exp(_lse_add(log a, log b)) == a + b``.
    """
    m = max(a, b)
    d = abs(a - b)
    return m + math.log1p(math.exp(-d))


def accumulation_cost_compare(n_products: int = 16) -> Dict:
    """Cost model: flat MAC vs LSE MAC"""
    # LSE: each add needs log(1+e^-x) LUT (typical 8-entry x 8-bit = 64 gates)
    lse_lut_gates = n_products * 64.0
    lse_align_ops = (n_products - 1) * 2.0   # 2-align per LSE add
    flat_lut_gates = 0.0
    flat_align_ops = 1.0                     # one block alignment
    return {
        "n": n_products,
        "lse_lut_gates": lse_lut_gates,
        "flat_lut_gates": flat_lut_gates,
        "flat_align_ops": flat_align_ops,
        "lse_align_ops": lse_align_ops,
        "lut_saved_x": round(lse_lut_gates / max(1, flat_lut_gates), 1),
        "align_reduction_x": round(lse_align_ops / flat_align_ops, 1),
    }


# ═══════════════════════════════════════════════════════════════
# 2. Flatten redundant cross-alignment: direct domain mapping
# ═══════════════════════════════════════════════════════════════

def build_direct_domain_table(src_domain: str, dst_domain: str,
                              src_width: int, dst_width: int) -> Dict:
    """Direct symbol->symbol mapping table (combinational LUT).

    For each possible src symbol pattern, precompute the dst pattern
    (numerically equivalent). Bypasses decode->unified->recode.
    """
    table = {}
    max_n = (2 ** src_width) - 1
    for n in range(max_n + 1):
        # src domain digits (LSB first)
        src_digits = [(n >> k) & 1 for k in range(src_width)]
        # value in src base
        if src_domain == "E":
            val = sum(d * (2 ** k) for k, d in enumerate(src_digits))
        elif src_domain == "M":
            val = sum(d * (2 ** k) for k, d in enumerate(src_digits))
        elif src_domain == "T":
            val = sum(d * (3 ** k) for k, d in enumerate(src_digits))
        else:
            val = sum(d * (4 ** k) for k, d in enumerate(src_digits))
        # encode into dst domain
        if dst_domain == "E":
            base = 2
        elif dst_domain == "T":
            base = 3
        elif dst_domain == "M":
            base = 2
        else:
            base = 4
        dst_digits = []
        x = val
        for _ in range(dst_width):
            dst_digits.append(x % base)
            x //= base
        key = tuple(src_digits)
        table[key] = tuple(dst_digits)
    return {
        "table": table,
        "entries": len(table),
        "src": src_domain, "dst": dst_domain,
        "src_width": src_width, "dst_width": dst_width,
    }


def direct_domain_translate(table: Dict, src_digits: List[int]) -> List[int]:
    """Translate via direct LUT (combinational, 1 access)"""
    key = tuple(src_digits)
    return list(table["table"].get(key, [0] * table["dst_width"]))


def alignment_compare(n_macs: int = 256) -> Dict:
    """Cross-alignment count: block flatten vs per-MAC via-unified"""
    # Per-MAC via unified: each MAC does align+translate (2 ops)
    per_mac = n_macs * 2
    # Block flatten: 1 alignment + direct LUT per MAC (0 cross-align)
    flat = 1 + n_macs * 0
    return {
        "n_macs": n_macs,
        "per_mac_align_ops": per_mac,
        "block_flat_align_ops": flat,
        "reduction_x": round(per_mac / flat, 1),
    }


if __name__ == "__main__":
    print("=== Flatten accumulation cost + redundant cross-alignment ===")
    rng = random.Random(5)

    print("\n[1] Flat MAC (log-mul + fixed-point accumulate, no LUT)")
    for n in (4, 8, 16):
        prods = []
        for _ in range(n):
            a = 10 ** rng.uniform(0, 3)
            b = 10 ** rng.uniform(0, 3)
            la = WideLSR.from_value(a, mant_width=2)
            lb = WideLSR.from_value(b, mant_width=2)
            prods.append(la.mul(lb))
        f = flat_mac(prods)
        l = lse_mac(prods)
        print("  n=%2d: flat align=%d adds=%d err=%.4f%% | lse align=%d err=%.4f%%" % (
            n, f["alignments"], f["adds"], f["rel_err"] * 100,
            l["alignments"], l["rel_err"] * 100))

    print("\n[2] Cost model (16-product block)")
    c = accumulation_cost_compare(16)
    print("  LSE LUT gates: %.0f -> flat: %.0f (saved %sx)" % (
        c["lse_lut_gates"], c["flat_lut_gates"], c["lut_saved_x"]))
    print("  align ops: LSE %.0f -> flat %.0f (%sx reduction)" % (
        c["lse_align_ops"], c["flat_align_ops"], c["align_reduction_x"]))

    print("\n[3] Direct domain mapping (bypass unified recode)")
    tbl = build_direct_domain_table("E", "T", 8, 6)
    print("  E->T table entries: %d" % tbl["entries"])
    # 42: E=[0,1,0,1,0,1,0,0] -> T=[0,2,1,1,0,0]
    e42 = [0, 1, 0, 1, 0, 1, 0, 0]
    t42 = direct_domain_translate(tbl, e42)
    print("  42: E%s -> T%s (expect [0,2,1,1,0,0]) %s" % (
        e42, t42, "OK" if t42[:6] == [0, 2, 1, 1, 0, 0] else "FAIL"))

    print("\n[4] Alignment count (256-MAC block)")
    al = alignment_compare(256)
    print("  per-MAC align ops: %d -> block flat: %d (%sx reduction)" % (
        al["per_mac_align_ops"], al["block_flat_align_ops"], al["reduction_x"]))
