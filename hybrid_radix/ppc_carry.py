
# -*- coding: utf-8 -*-
"""ppc_carry.py - parallel-prefix carry (Kogge-Stone on superdigit chain)"""
import math
import random
from typing import Dict, List

UNIFIED_BASE = 48


def gen_prop(a_digits, b_digits):
    k = max(len(a_digits), len(b_digits))
    g = []
    p = []
    for i in range(k):
        ai = a_digits[i] if i < len(a_digits) else 0
        bi = b_digits[i] if i < len(b_digits) else 0
        s = ai + bi
        g.append(1 if s >= UNIFIED_BASE else 0)
        p.append(1 if s == UNIFIED_BASE - 1 else 0)
    return {"g": g, "p": p, "k": k}


def kogge_stone_carry(a_digits, b_digits):
    gp = gen_prop(a_digits, b_digits)
    g = list(gp["g"])
    p = list(gp["p"])
    k = gp["k"]
    stages = 0
    d = 1
    while d < k:
        for i in range(k - 1, d - 1, -1):
            if g[i - d]:
                g[i] = g[i] or (p[i] and g[i - d])
            p[i] = p[i] and p[i - d]
        stages += 1
        d *= 2
    carry_in = [0] * k
    for i in range(1, k):
        carry_in[i] = g[i - 1]
    return {"carry_in": carry_in, "stages": stages, "k": k, "g": g, "p": p}


def ppc_add(a_digits, b_digits):
    k = max(len(a_digits), len(b_digits))
    a = list(a_digits) + [0] * (k - len(a_digits))
    b = list(b_digits) + [0] * (k - len(b_digits))
    ks = kogge_stone_carry(a, b)
    carry_in = ks["carry_in"]
    out = []
    c = 0
    for i in range(k):
        s = a[i] + b[i] + carry_in[i]
        out.append(s % UNIFIED_BASE)
        c = 1 if s >= UNIFIED_BASE else 0
    if c:
        out.append(c)
    return out


def depth_compare(k):
    serial = 2.0 * k
    ppc = 2.0 * math.ceil(math.log2(k)) if k > 1 else 1.0
    return {
        "k": k, "serial_delay": serial, "ppc_delay": ppc,
        "speedup": round(serial / ppc, 2),
    }


def verify_equivalence(n_tests=500):
    rng = random.Random(3)
    errors = 0
    maxv = 48 ** 6 - 1
    for _ in range(n_tests):
        x = rng.randrange(maxv)
        y = rng.randrange(maxv)
        a = []
        xx = x
        b = []
        yy = y
        for _ in range(6):
            a.append(xx % 48)
            xx //= 48
            b.append(yy % 48)
            yy //= 48
        r_ppc = ppc_add(a, b)
        out = []
        carry = 0
        for i in range(6):
            s = a[i] + b[i] + carry
            out.append(s % 48)
            carry = 1 if s >= 48 else 0
        if carry:
            out.append(carry)
        if r_ppc != out:
            errors += 1
    return {"tests": n_tests, "errors": errors, "ok": errors == 0}


if __name__ == "__main__":
    print("=== Parallel-prefix carry (Kogge-Stone on superdigit chain) ===")
    v = verify_equivalence(500)
    print("equivalence (PPC == serial, 500 random): " + ("OK" if v["ok"] else "FAIL"))
    print()
    print("carry depth vs serial:")
    for k in (4, 8, 16, 32):
        d = depth_compare(k)
        print("  K=%3d: serial=%5.1f PPC=%5.1f -> %sx" % (
            k, d["serial_delay"], d["ppc_delay"], d["speedup"]))
    a = [9, 17, 5, 0, 0, 0, 0, 0]
    b = [21, 45, 2, 0, 0, 0, 0, 0]
    r = ppc_add(a, b)
    val = sum(d * (48 ** k) for k, d in enumerate(r))
    print()
    print("PPC add 12345+6789 = %d (expect 19134)" % val)
    print()
    print("Fused depth (D1 net carries via PPC):")
    for pair in [(12345, 6789), (48 ** 3 - 1, 1), (123456789, 987654321)]:
        a2 = []
        x = pair[0]
        b2 = []
        y = pair[1]
        for _ in range(8):
            a2.append(x % 48)
            x //= 48
            b2.append(y % 48)
            y //= 48
        ks = kogge_stone_carry(a2, b2)
        d = depth_compare(ks["k"])
        print("  %s: %d prefix stages, depth %s vs serial %s (%sx)" % (
            pair, ks["stages"], d["ppc_delay"], d["serial_delay"], d["speedup"]))
