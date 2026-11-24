#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
verify_log_sr.py — 对数深度融合大进制验证

验证项:
  V-L1 编解码往返 (多量级: 1e-3 .. 1e6)
  V-L2 乘法 = 指数相加 (superdigit 加法器复用) — 相对误差 < 15%
  V-L3 除法 (指数相减)
  V-L4 物理域对数映射 (隧穿/光子/MTJ 指数律 → 线性量)
  V-L5 乘法门数优势 (vs 二进制阵列乘法器)
  V-L6 诚实局限: 加法需 log-sum-exp LUT; 深度 vs CLA 无优势
"""
import sys
import os

_HD = os.path.dirname(os.path.abspath(__file__))
if _HD not in sys.path:
    sys.path.insert(0, _HD)

from log_superradix import (LogSuperRadix, tunnel_current_to_barrier,
                            barrier_to_tunnel_current, photon_ln_to_length,
                            mtj_g_ln_to_barrier, mul_latency_compare,
                            precision_analysis)

PASS = 0
FAIL = 0


def check(name, cond, detail=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  [PASS] {name}" + (f" — {detail}" if detail else ""))
    else:
        FAIL += 1
        print(f"  [FAIL] {name}" + (f" — {detail}" if detail else ""))


def main() -> int:
    print("=" * 68)
    print("  对数深度融合大进制验证 (Log Super-Radix)")
    print("=" * 68)

    # V-L1: 编解码
    print("\n[V-L1] 编解码往返")
    ok = True
    for v in [1.0, 42.0, 12345.0, 1e6, 1e-3]:
        lsr = LogSuperRadix.from_value(v)
        back = lsr.to_value()
        err = abs(back - v) / v
        if err > 0.15:
            ok = False
            print(f"       {v}: err={err*100:.1f}%")
    check("V-L1 多量级编解码 (err<15%)", ok)

    # V-L2: 乘法
    print("\n[V-L2] 乘法 (指数相加)")
    a, b = 12345.0, 6789.0
    la, lb = LogSuperRadix.from_value(a), LogSuperRadix.from_value(b)
    lm = la.mul(lb)
    e_check = la.exponent() + lb.exponent() == lm.exponent()
    err_m = abs(lm.to_value() - a * b) / (a * b)
    check("V-L2a 指数相加 (e1+e2=e)", e_check,
          f"{la.exponent()}+{lb.exponent()}={lm.exponent()}")
    check("V-L2b 乘法结果误差", err_m < 0.15, f"err={err_m*100:.1f}%")

    # V-L3: 除法
    print("\n[V-L3] 除法 (指数相减)")
    ld = la.div(lb)
    err_d = abs(ld.to_value() - a / b) / (a / b)
    check("V-L3 除法结果误差", err_d < 0.2, f"err={err_d*100:.1f}%")

    # V-L4: 物理域对数映射
    print("\n[V-L4] 物理域对数映射")
    kappa = 1.0
    i1, i2 = 1e-6, 2e-6
    d1 = tunnel_current_to_barrier(math_log(i1), kappa)
    d2 = tunnel_current_to_barrier(math_log(i2), kappa)
    # 电流相乘 = 势垒相加
    i_prod = barrier_to_tunnel_current(d1 + d2, kappa)
    check("V-L4a 电流相乘 = 势垒相加", abs(i_prod - i1 * i2) / (i1 * i2) < 0.01,
          f"I1×I2={i1*i2:.2e} <-> d1+d2→{i_prod:.2e}")
    L = photon_ln_to_length(math_log(0.5), 1.0)
    check("V-L4b 光子衰减对数映射", abs(math_exp(-L) - 0.5) < 1e-6)
    g = mtj_g_ln_to_barrier(math_log(0.1))
    check("V-L4c MTJ 电导对数映射", abs(math_exp(-g) - 0.1) < 1e-6)

    # V-L5: 乘法门数优势
    print("\n[V-L5] 乘法门数对比")
    for w in [32, 64]:
        m = mul_latency_compare(w)
        check(f"V-L5 {w}bit 乘法门数节省", m["gate_ratio"] > 1.5,
              f"{m['binary_gates_est']:.0f}门 → {m['lsr_gates_est']:.0f}门 "
              f"({m['gate_ratio']}x)")

    # V-L6: 精度统计 + 诚实局限
    print("\n[V-L6] 精度与局限")
    pa = precision_analysis(300)
    check("V-L6a 乘法平均误差 < 15%", pa["mul_mean_rel_err"] < 0.15,
          f"mean={pa['mul_mean_rel_err']*100:.1f}%")
    print("    [info] 加法需 log-sum-exp LUT (面积/延迟开销)")
    print("    [info] 深度 vs CLA 无优势 — 价值在门数/密度/物理域匹配")

    print("\n" + "=" * 68)
    print(f"  结果: {PASS} 通过, {FAIL} 失败")
    print("=" * 68)
    return 1 if FAIL else 0


import math as _m
math_log = _m.log
math_exp = _m.exp


if __name__ == "__main__":
    sys.exit(main())
