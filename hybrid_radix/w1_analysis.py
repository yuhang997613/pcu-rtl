#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""w1_analysis.py - what W=1 actually is, and why the rounding rule matters there.

W=1 is one base-48 mantissa digit: m in [1,48), encoded as d = round(m) or
d = floor(m) in 1..47.  It is the only mode whose worst-case error got *worse*
when the encoder was switched from truncation to round-to-nearest, so it needs
its own measurement rather than an appeal to "the mean improved".

Measures:
  1. the encode error distribution (round vs truncate) and its worst case
  2. the multiply error distribution for both rules
  3. the *accumulation* bias: a flat MAC adds N products, so a one-sided error
     does not average out -- this is the decisive argument for round-to-nearest
  4. the equivalent binary mantissa width, so W=1 can be compared with FP8/FP16
     honestly instead of being labelled "6-bit"
"""
from __future__ import annotations

import math
import random
import sys

BASE = 48


def encode_round(m: float) -> int:
    d = int(math.floor(m + 0.5))
    return max(1, min(47, d))


def encode_trunc(m: float) -> int:
    d = int(math.floor(m))
    return max(1, min(47, d))


def dist(vals):
    s = sorted(vals)
    n = len(s)
    return {"n": n, "mean_pct": 100 * sum(s) / n,
            "median_pct": 100 * s[n // 2], "p99_pct": 100 * s[int(0.99 * n)],
            "max_pct": 100 * s[-1], "min_pct": 100 * s[0]}


def main() -> int:
    rng = random.Random(2027)
    N = 200_000

    # ---- 1. encode error -------------------------------------------------
    ms = [1.0 + 47.0 * (10 ** rng.uniform(-3, 0)) for _ in range(N)]
    er = [abs(encode_round(m) - m) / m for m in ms]
    et = [abs(encode_trunc(m) - m) / m for m in ms]
    print("=== 1. W=1 encode error (m uniform in log over [1,48)) ===")
    for name, e in (("round-to-nearest", er), ("truncate", et)):
        d = dist(e)
        print("  %-16s mean %6.2f %%  median %5.2f %%  p99 %6.2f %%  max %6.2f %%"
              % (name, d["mean_pct"], d["median_pct"], d["p99_pct"], d["max_pct"]))

    # theoretical worst case over the whole binade
    print("  theoretical sup of the relative error:")
    print("    round-to-nearest : 1/3 = 33.33 %%  (at m -> 1.5^-)")
    print("    truncate         : 1/2 = 50.00 %%  (at m -> 2^-)")

    # ---- 2. multiply error ----------------------------------------------
    prod_r, prod_t = [], []
    for _ in range(N // 4):
        a = 1.0 + 47.0 * (10 ** rng.uniform(-2, 0))
        b = 1.0 + 47.0 * (10 ** rng.uniform(-2, 0))
        exact = a * b
        prod_r.append(abs(encode_round(a) * encode_round(b) - exact) / exact)
        prod_t.append(abs(encode_trunc(a) * encode_trunc(b) - exact) / exact)
    print("\n=== 2. W=1 multiply error (two encodes and a product) ===")
    for name, e in (("round-to-nearest", prod_r), ("truncate", prod_t)):
        d = dist(e)
        print("  %-16s mean %6.2f %%  median %5.2f %%  p99 %6.2f %%  max %6.2f %%"
              % (name, d["mean_pct"], d["median_pct"], d["p99_pct"], d["max_pct"]))

    # ---- 3. accumulation bias: the decisive argument ---------------------
    print("\n=== 3. flat-MAC accumulation of N=16 W=1 products ===")
    print("  a one-sided (truncating) error accumulates; an unbiased one does not")
    print("  %-16s %-12s %-14s %-14s" % ("rule", "mean bias", "mean |err|", "max |err|"))
    for name, enc in (("round-to-nearest", encode_round), ("truncate", encode_trunc)):
        bias, aerr = [], []
        for _ in range(20_000):
            exact = 0.0
            got = 0.0
            for _ in range(16):
                a = 1.0 + 47.0 * (10 ** rng.uniform(-2, 0))
                b = 1.0 + 47.0 * (10 ** rng.uniform(-2, 0))
                exact += a * b
                got += enc(a) * enc(b)
            bias.append((got - exact) / exact)
            aerr.append(abs(got - exact) / exact)
        mb = 100 * sum(bias) / len(bias)
        print("  %-16s %+8.4f %%   %8.4f %%     %8.4f %%"
              % (name, mb, 100 * sum(aerr) / len(aerr), 100 * max(aerr)))

    # ---- 4. equivalent binary mantissa width ----------------------------
    print("\n=== 4. equivalent binary mantissa width ===")
    print("  worst-case relative quantization step for W base-48 digits is")
    print("  48^-(W-1)/2, so the equivalent binary mantissa is 5.585*(W-1)+1 bits")
    print("  %-6s %-10s %-12s %-12s %-12s" % ("W", "labelled", "eff. bits", "enc sup %", "vs IEEE"))
    ref = {"FP8 E4M3": 4, "FP16": 11, "TF32": 11, "FP32": 24}
    for W in (1, 2, 3, 4):
        eff = 5.585 * (W - 1) + 1
        sup = 100.0 * 0.5 * (BASE ** -(W - 1)) / (1 + 0.5 * (BASE ** -(W - 1)))
        print("  %-6d %-10s %-12.2f %-12.4f" % (W, "%d-bit" % (6 * W), eff, sup))
    print("  IEEE references (mantissa bits incl. hidden): %s"
          % ", ".join("%s=%d" % (k, v) for k, v in ref.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
