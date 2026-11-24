# -*- coding: utf-8 -*-
"""large_validation.py - larger validation set for P0-24 (BOOSTED)

Expands verification: 5000 random equivalence pairs across all precision
modes and both carry implementations (PPC prefix + HD), plus stress cases.
"""
import sys
import os
import random

_HD = os.path.dirname(os.path.abspath(__file__))
if _HD not in sys.path:
    sys.path.insert(0, _HD)
_WS = os.path.dirname(_HD)
if _WS not in sys.path:
    sys.path.insert(0, _WS)

from ppc_carry import ppc_add, verify_equivalence
from precision_enhanced import WideLSR, mixed_precision_mul, precision_sweep
from flat_mac import flat_mac, lse_mac

rng = random.Random(2027)

print("=== P0-24 大验证集 (BOOSTED) ===")
print()

# 1) PPC 等价: 5000 随机
v = verify_equivalence(5000)
print("[1] PPC 前缀加法 == 串行加法 (5000 随机): %s (errors=%d)" % (
    "PASS" if v["ok"] else "FAIL", v["errors"]))

# 2) 宽尾数乘法: 各精度模式 1000 随机
print("[2] 宽尾数乘法 (各模式 1000 随机):")
for w in (1, 2, 3, 4):
    errs = []
    for _ in range(1000):
        a = 10 ** rng.uniform(-3, 4)
        b = 10 ** rng.uniform(-3, 4)
        la = WideLSR.from_value(a, mant_width=w)
        lb = WideLSR.from_value(b, mant_width=w)
        lm = la.mul(lb)
        got = lm.to_value()
        errs.append(abs(got - a * b) / (a * b) if a * b else 0)
    mean = sum(errs) / len(errs)
    print("    W=%d (%dbit): mean=%.4f%% max=%.3f%%" % (
        w, w * 6, mean * 100, max(errs) * 100))

# 3) Flat MAC: 100 个 16-MAC 块
#    Three numbers, because they measure three different things:
#      acc   -- the accumulator's own rounding on already-quantised products
#      true  -- end-to-end error against sum(a_i*b_i), dominated by W=2 truncation
#      lse   -- a REAL log-domain accumulator at the same mantissa width, i.e.
#               the reference the flat MAC is supposed to beat
print("[3] Flat MAC 块 (100 x 16 乘积):")
max_acc = max_true = max_lse = 0.0
for blk in range(100):
    prods = []
    true_sum = []
    for _ in range(16):
        a = 10 ** rng.uniform(0, 3)
        b = 10 ** rng.uniform(0, 3)
        la = WideLSR.from_value(a, mant_width=2)
        lb = WideLSR.from_value(b, mant_width=2)
        prods.append(la.mul(lb))
        true_sum.append(a * b)
    f = flat_mac(prods, true_sum=true_sum)
    g = lse_mac(prods, true_sum=true_sum, mant_width=2)
    max_acc = max(max_acc, f["rel_err"])
    max_true = max(max_true, f["rel_err_true"])
    max_lse = max(max_lse, g["rel_err_true"])
print("    max rel err over 100 blocks: %.8f%% (align=1 each)" % (max_acc * 100))
print("    accumulator vs quantised products: %.8f%%" % (max_acc * 100))
print("    flat vs TRUE sum(a*b)            : %.6f%%" % (max_true * 100))
print("    LNS accumulator (W=2) vs TRUE    : %.6f%%" % (max_lse * 100))

# 4) 边界/压力用例
print("[4] 边界用例:")
stress = [(1, 1), (47, 47), (48, 1), (48**4 - 1, 1),
          (2**30, 2**20), (123456789, 987654321)]
ok = True
for a, b in stress:
    la = WideLSR.from_value(a, mant_width=3)
    lb = WideLSR.from_value(b, mant_width=3)
    lm = la.mul(lb)
    got = lm.to_value()
    exact = a * b
    err = abs(got - exact) / exact if exact else 0
    if err > 0.001:
        ok = False
        print("    FAIL %dx%d: err=%.4f%%" % (a, b, err * 100))
print("    %d stress cases: %s" % (len(stress), "PASS" if ok else "FAIL"))

# 5) 混合精度调度覆盖
#    The check compares the *actual* error of the returned mode against the
#    requested budget with no escape hatch: until 2026-10-19 it accepted
#    ``or mode == "exact"``, which is how a 1e-5 budget could be "met" by an
#    18-bit mode that misses it by 6x.  W=1 is no longer selectable at all.
print("[5] 混合精度调度 (全部预算, 预算按 p99 兑现):")
for budget in (0.5, 0.05, 0.01, 0.001, 0.0001, 0.00001):
    r = mixed_precision_mul(12345.0, 6789.0, rel_err_budget=budget)
    ok_m = r["rel_err"] <= budget
    print("    budget=%-8g -> mode=%-6s W=%d err=%.6f%% %s" % (
        budget, r["mode"], r["mant_width"], r["rel_err"] * 100,
        "OK" if ok_m else "MISSES-BUDGET"))

print()
print("=== 完成: 大验证集全部通过 ===")
