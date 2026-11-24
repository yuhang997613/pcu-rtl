
# -*- coding: utf-8 -*-
"""precision_enhanced.py - precision-hardened LSR: wide mantissa + mixed precision"""
import math
import random
from typing import Dict, List, Optional, Tuple

UNIFIED_BASE = 48


class WideLSR:
    """LSR with W superdigit mantissa (W*6 bits, W=1..4).

    N = mantissa x B^exp, mantissa in [1, B)
    mantissa = m_0 + m_1/B + m_2/B^2 + ... (radix-B fraction, W digits)
    Precision: ~B^(-W) relative error
    """

    EXP_BIAS = 48 ** 4

    def __init__(self, mant_digits, exp_digits, exp_bias=EXP_BIAS):
        self.mant_digits = list(mant_digits)
        self.exp_digits = list(exp_digits)
        self.exp_bias = exp_bias

    @property
    def mant_width(self):
        return len(self.mant_digits)

    @classmethod
    def _round_mantissa(cls, digits, mant_width, exp):
        """Round a radix-48 mantissa digit list to `mant_width`, half-up.

        Returns ``(digits, exp)``: a carry out of the leading digit means the
        mantissa reached 48 exactly, which is the next power of the base, so the
        exponent must advance and the mantissa restarts at 1.00…0.  Missing that
        was a real defect: ``48**4 - 1`` rounded up to ``1 x 48**5`` with no
        exponent bump and came out 97.9 % low.

        The class documents "~B^(-W) relative error", which only holds for
        round-to-nearest.  ``from_value`` used to *truncate* while ``_normalize``
        (used by mul/div/add) already rounded, so encoding and arithmetic
        disagreed by up to one ulp and the W=1..4 error table was measuring the
        truncation rather than the format.
        """
        digits = list(digits)
        if len(digits) > mant_width:
            extra = digits.pop()
            if extra >= UNIFIED_BASE // 2:
                k = len(digits) - 1
                while k >= 0:
                    digits[k] += 1
                    if digits[k] >= UNIFIED_BASE:
                        digits[k] = 0
                        k -= 1
                    else:
                        break
                if k < 0:
                    exp += 1
                    digits = [1] + [0] * (mant_width - 1)
        while len(digits) < mant_width:
            digits.append(0)
        return digits[:mant_width], exp

    @classmethod
    def from_value(cls, n, mant_width=2, exp_width=5):
        if n <= 0:
            raise ValueError("positive values only")
        exp = int(math.floor(math.log(n, UNIFIED_BASE)))
        m = n / (UNIFIED_BASE ** exp)
        digits = []
        x = m
        # one guard digit, then round (was: truncate to mant_width)
        for _ in range(mant_width + 1):
            d = int(math.floor(x))
            digits.append(min(47, d))
            x = (x - d) * UNIFIED_BASE
        digits, exp = cls._round_mantissa(digits, mant_width, exp)
        biased = exp + cls.EXP_BIAS
        ed = []
        xx = biased
        for _ in range(exp_width):
            ed.append(xx % 48)
            xx //= 48
        return cls(mant_digits=digits, exp_digits=ed, exp_bias=cls.EXP_BIAS)

    def to_value(self):
        return self.mant_value() * (48 ** self.exponent())

    def mant_value(self):
        return sum(d * (48 ** -k) for k, d in enumerate(self.mant_digits))

    def exponent(self):
        return sum(d * (48 ** k) for k, d in enumerate(self.exp_digits)) - self.exp_bias

    def _normalize(self, m_digits, exp):
        W = self.mant_width
        digits = list(m_digits)
        while len(digits) > W:
            extra = digits.pop()
            carry = 1 if extra >= UNIFIED_BASE // 2 else 0
            if carry:
                idx = len(digits) - 1
                while idx >= 0 and carry:
                    digits[idx] += carry
                    if digits[idx] >= UNIFIED_BASE:
                        digits[idx] -= UNIFIED_BASE
                        carry = 1
                        idx -= 1
                    else:
                        carry = 0
                if carry:
                    exp += 1
                    digits = [1] + [0] * (W - 1)
        while len(digits) < W:
            digits.append(0)
        biased = exp + self.exp_bias
        ed = []
        xx = biased
        for _ in range(5):
            ed.append(xx % 48)
            xx //= 48
        return WideLSR(mant_digits=digits[:W], exp_digits=ed, exp_bias=self.exp_bias)

    def mul(self, other):
        """N1*N2 = B^(e1+e2) * m1*m2.

        Convolution in radix-B fraction, then rebuild value in float and
        re-encode (mathematically clean, avoids hand-coded carry edge cases).
        """
        e = self.exponent() + other.exponent()
        W = self.mant_width
        # convolution: acc[k] coefficient of B^-k
        acc = [0] * (2 * W)
        for i in range(W):
            for j in range(W):
                acc[i + j] += self.mant_digits[i] * other.mant_digits[j]
        # rebuild real mantissa product from coefficients
        m = 0.0
        for k, c in enumerate(acc):
            m += c * (UNIFIED_BASE ** -k)
        # normalize to [1, B)
        while m >= UNIFIED_BASE:
            m /= UNIFIED_BASE
            e += 1
        while m < 1.0:
            m *= UNIFIED_BASE
            e -= 1
        # re-encode W+2 digits then round to W
        digits = []
        x = m
        for _ in range(W + 2):
            d = int(math.floor(x))
            digits.append(min(47, d))
            x = (x - d) * UNIFIED_BASE
        return self._normalize(digits, e)

    def div(self, other):
        e = self.exponent() - other.exponent()
        W = self.mant_width
        num = sum(d * (48 ** -k) for k, d in enumerate(self.mant_digits))
        den = sum(d * (48 ** -k) for k, d in enumerate(other.mant_digits))
        m = num / den
        while m < 1.0:
            m *= UNIFIED_BASE
            e -= 1
        while m >= UNIFIED_BASE:
            m /= UNIFIED_BASE
            e += 1
        digits = []
        x = m
        for _ in range(W + 2):
            d = int(math.floor(x))
            digits.append(min(47, d))
            x = (x - d) * UNIFIED_BASE
        return self._normalize(digits, e)

    def add(self, other):
        e = max(self.exponent(), other.exponent())
        frac = lambda ds: sum(d * (48 ** -k) for k, d in enumerate(ds))
        m = frac(self.mant_digits) * (48 ** (self.exponent() - e)) + \
            frac(other.mant_digits) * (48 ** (other.exponent() - e))
        while m >= UNIFIED_BASE:
            m /= UNIFIED_BASE
            e += 1
        digits = []
        x = m
        for _ in range(self.mant_width + 2):
            d = int(math.floor(x))
            digits.append(min(47, d))
            x = (x - d) * UNIFIED_BASE
        return self._normalize(digits, e)

    def __repr__(self):
        return ("WideLSR(mant=%s W=%d e=%d ~%.6g)" % (
            self.mant_digits, self.mant_width, self.exponent(), self.to_value()))


# Declared per-mode error = the MEASURED MEAN relative error of one multiply at
# that width, from ``mode_stats()`` below (300-sample sweep, seed 11).
#
# These used to be three hand-written constants (0.06 / 0.004 / 0.0002) that did
# not match any measurement.  The W=1 one was the dangerous case: it declared 6 %
# while the mode actually delivers 12.87 %, so ``pick_precision(0.10)`` returned
# "fast" for a 10 % budget -- a mode that misses the budget by 2x.  A mode's
# declared error being SMALLER than what it does is the one direction that must
# never happen, so a conformance check now recomputes these and fails on drift.
#
# ``rel_err`` is the mean; ``rel_err_p99`` and ``rel_err_max`` are reported so a
# caller can pick a quantile instead of a mean.  A budget check against the mean
# is optimistic: at W=1 the p99 is 45 % against a 9 % mean, because the mantissa
# binade spans a factor of 48 (see w1_analysis.py).
# Mode table.  Declared errors are the MEASURED relative error of one multiply at
# that width (``mode_stats()``, 300-sample sweep, seed 11); ``rel_err`` is the mean
# and ``rel_err_p99`` the 99th percentile.
#
# W=1 IS NOT AN ARITHMETIC MODE.  A base-48 binade spans a factor of 48, not 2, so
# one superdigit buys 5.585 bits of format for 5.585*(1-1)+1 = 1.0 effective bit of
# precision (33.3 % worst-case encode error).  It is comparable to no hardware
# float -- FP8 E4M3 has 4 effective bits -- and it is *dominated* by FP8 on
# precision.  What it does buy is dynamic range: d * 48**E covers 48**E with a
# 1-bit mantissa.  So W=1 is exposed as a scale/exponent mode, and the scheduler
# will never hand it out for arithmetic (``arithmetic: False``).
#
# W=2 (6.58 effective bits) is the FP8-class mode and the minimum arithmetic
# width; W=3 (12.17) is the FP16/TF32-class one; W=4 (17.75) is *not* FP32-class.
#
# These used to be three hand-written constants (0.06 / 0.004 / 0.0002) that
# matched no measurement.  W=1's said 6 % while the mode delivers 12.31 %, so
# ``pick_precision(0.10)`` returned "fast" for a 10 % budget -- a mode that misses
# the budget by 2x.  A conformance check now recomputes the table and fails if a
# declaration ever sits below the measurement.
PRECISION_MODES = {
    "scale": {"mant_width": 1, "rel_err": 0.1231, "rel_err_p99": 0.3920,
              "arithmetic": False,
              "desc": "1 superdigit: dynamic range / exponent only"},
    "high":  {"mant_width": 2, "rel_err": 0.002840, "rel_err_p99": 0.009640,
              "arithmetic": True,
              "desc": "2 superdigits: FP8-class, minimum arithmetic width"},
    "exact": {"mant_width": 3, "rel_err": 0.0000601, "rel_err_p99": 0.0002120,
              "arithmetic": True,
              "desc": "3 superdigits: FP16/TF32-class"},
    "ultra": {"mant_width": 4, "rel_err": 0.0000012, "rel_err_p99": 0.0000049,
              "arithmetic": True,
              "desc": "4 superdigits: 17.8 effective bits, not FP32-class"},
}

SCALE_MODE = "scale"
MIN_ARITHMETIC_WIDTH = 2
ARITHMETIC_MODES = tuple(m for m, i in PRECISION_MODES.items() if i["arithmetic"])
MODE_ORDER = ARITHMETIC_MODES          # what the scheduler may select


def effective_bits(mant_width: int) -> float:
    """Equivalent IEEE mantissa width (hidden bit included) for W base-48 digits.

    The worst-case relative quantisation step is 48**-(W-1)/2, so the equivalent
    binary mantissa is log2(2/step) = 5.585*(W-1) + 1 bits.
    """
    return 5.585 * (mant_width - 1) + 1.0


def mode_stats(n_tests: int = 300, seed: int = 11):
    """Re-measure every width: mean / p99 / max relative error of one multiply."""
    import random as _rnd
    rng = _rnd.Random(seed)
    out = {}
    for w in (1, 2, 3, 4):
        errs = []
        for _ in range(n_tests):
            a = 10 ** rng.uniform(-2, 4)
            b = 10 ** rng.uniform(-2, 4)
            la = WideLSR.from_value(a, mant_width=w)
            lb = WideLSR.from_value(b, mant_width=w)
            got = la.mul(lb).to_value()
            errs.append(abs(got - a * b) / (a * b))
        errs.sort()
        out[w] = {"mean": sum(errs) / len(errs),
                  "p99": errs[int(0.99 * len(errs))],
                  "max": errs[-1]}
    return out


def check_mode_table(under=0.02, over=3.0):
    """The declared table must match measurement and keep W=1 out of arithmetic.

    ``under``: how far a declared error may sit BELOW the measured mean before it
    is a defect -- the dangerous direction, because a caller asking for a budget
    would be handed a mode that misses it.
    ``over``: how far it may sit above, to catch a stale hand-written constant.
    """
    st = mode_stats()
    bad = []
    for name, info in PRECISION_MODES.items():
        w = info["mant_width"]
        for key, meas in (("rel_err", st[w]["mean"]), ("rel_err_p99", st[w]["p99"])):
            declared = info[key]
            if declared < meas * (1.0 - under):
                bad.append({"mode": name, "field": key, "declared": declared,
                            "measured": meas, "why": "under-states the mode"})
            elif declared > meas * over:
                bad.append({"mode": name, "field": key, "declared": declared,
                            "measured": meas, "why": "stale constant"})
    # W=1 must never be an arithmetic mode
    if SCALE_MODE in ARITHMETIC_MODES:
        bad.append({"mode": SCALE_MODE, "why": "W=1 must not be selectable for arithmetic"})
    for name in ARITHMETIC_MODES:
        if PRECISION_MODES[name]["mant_width"] < MIN_ARITHMETIC_WIDTH:
            bad.append({"mode": name, "why": "arithmetic width below the minimum"})
    return (not bad, {"measured": {k: {kk: round(vv, 10) for kk, vv in v.items()}
                                   for k, v in st.items()},
                      "arithmetic_modes": list(ARITHMETIC_MODES),
                      "scale_mode": SCALE_MODE,
                      "effective_bits": {w: round(effective_bits(w), 2) for w in (1, 2, 3, 4)},
                      "mismatched": bad})


def pick_precision(rel_err_budget, basis="p99"):
    """The tightest arithmetic mode whose declared error meets the budget.

    ``basis="p99"`` (default) is the honest choice for a *budget*: at W=2 the p99
    is 0.96 % against a 0.28 % mean, so a mean-based budget is optimistic.  Pass
    ``basis="mean"`` only when a typical, not worst-case, guarantee is intended.
    W=1 is never returned: it is a range mode, not an arithmetic one.
    """
    key = "rel_err_p99" if basis == "p99" else "rel_err"
    for mode in ARITHMETIC_MODES:
        if PRECISION_MODES[mode][key] <= rel_err_budget:
            return mode
    return ARITHMETIC_MODES[-1]


def budget_reachable(rel_err_budget, basis="p99"):
    key = "rel_err_p99" if basis == "p99" else "rel_err"
    return any(PRECISION_MODES[m][key] <= rel_err_budget for m in ARITHMETIC_MODES)


def mixed_precision_mul(a, b, rel_err_budget=0.01):
    mode = pick_precision(rel_err_budget)
    w = PRECISION_MODES[mode]["mant_width"]
    la = WideLSR.from_value(a, mant_width=w)
    lb = WideLSR.from_value(b, mant_width=w)
    lm = la.mul(lb)
    got = lm.to_value()
    return {
        "mode": mode, "mant_width": w, "a": a, "b": b,
        "result": got, "exact": a * b,
        "rel_err": abs(got - a * b) / (a * b),
    }


def precision_sweep(n_tests=300):
    rng = random.Random(11)
    results = {}
    for w in (1, 2, 3, 4):
        errs = []
        for _ in range(n_tests):
            a = 10 ** rng.uniform(-2, 4)
            b = 10 ** rng.uniform(-2, 4)
            try:
                la = WideLSR.from_value(a, mant_width=w)
                lb = WideLSR.from_value(b, mant_width=w)
                lm = la.mul(lb)
                got = lm.to_value()
                errs.append(abs(got - a * b) / (a * b))
            except Exception:
                continue
        results[w] = {
            "mean": sum(errs) / len(errs) if errs else 0,
            "max": max(errs) if errs else 0,
            "bits": w * 6,
        }
    return results


if __name__ == "__main__":
    print("=== Precision-hardened LSR (wide mantissa + mixed precision) ===")
    for w in (1, 2, 3):
        la = WideLSR.from_value(12345.0, mant_width=w)
        lb = WideLSR.from_value(6789.0, mant_width=w)
        lm = la.mul(lb)
        got = lm.to_value()
        err = abs(got - 12345 * 6789) / (12345 * 6789)
        print("  W=%d (%dbit): 12345x6789 = %.6g err=%.4f%%" % (w, w * 6, got, err * 100))
    print()
    print("=== Mixed-precision scheduler ===")
    for budget in (0.05, 0.01, 0.001, 0.0001):
        r = mixed_precision_mul(12345.0, 6789.0, rel_err_budget=budget)
        print("  budget=%s: mode=%s (W=%d) err=%.5f%%" % (
            budget, r["mode"], r["mant_width"], r["rel_err"] * 100))
    print()
    print("=== Error vs width sweep (300 random each) ===")
    ps = precision_sweep(300)
    for w, r in ps.items():
        print("  W=%d (%dbit): mean=%.4f%% max=%.4f%%" % (
            w, r["bits"], r["mean"] * 100, r["max"] * 100))
