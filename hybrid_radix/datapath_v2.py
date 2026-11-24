#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""datapath_v2.py — hybrid-radix datapath, DEFECT-REPAIRED reference model.

This is the golden model for ``evidence/rtl/qis_pcu_hybrid_alu_v2.v``.  Both are
driven by the same random vector file and compared cycle by cycle in
``evidence/rtl_sec/tb_qis_pcu_hybrid_alu_v2_cosim.v``; if the two disagree on any
vector the build fails.

Why this file exists
--------------------
The released ``qis_pcu_hybrid_alu.v`` is kept byte-identical (it is what the
paper's §III-A numbers describe), and it has six defects that no amount of cell
counting can see:

  D1  HMUL is not a multiply.  It computes ``a_sd + b_sd`` — a 30-bit *binary*
      add of the packed superdigit stream — and then drops the high half of the
      mantissa product.  The opcode is documented as "log-domain exponent add
      plus one mantissa multiply" and was never compared against a spec: the
      equivalence harness only ever compared the PPC variant against the
      released module, and both carry the same expression.
  D2  MAX means two different things.  ``qis_hybrid_top.v`` takes the per-digit
      maximum (12,345 max 6,789 = 13,701, larger than either operand);
      ``qis_pcu_hybrid_alu.v`` and this model take the whole-number maximum.
      One of them is wrong and nothing tested it.
  D3  HADD drops the carry out of the top superdigit: ``c[5]`` is computed and
      then never used, so a five-digit overflow is silently lost.
  D4  Illegal superdigits (48..63) are accepted silently.  The alphabet has 48
      states and a 6-bit field has 64 codes; the released RTL aliases the 16
      spare codes with no flag.
  D5  Every base-48 reduce is written ``x % 48`` / ``x / 48`` and synthesises
      into a restoring divider (measured: 150 cells / 31 levels for one reduce,
      and HMAC chains five of them — that is the entire 135-level depth story).
  D6  HADD's value is the whole-number base-48 sum, which is *not* the 32-bit
      binary sum; the module never says so and no test distinguishes them.

HADD's arithmetic, HMAC's reverse carry, MAX's meaning for the ALU and the codec
are otherwise correct, so v2 keeps those values bit-identical and repairs only
what was broken.

Encoding (shared with the RTL — do not change one side alone)
------------------------------------------------------------
``N = 5`` superdigits, LSB first, 6 bits each, 30 of the 32 register bits used.

    register[5:0]     sd0   mantissa (HMUL) / lowest fraction digit (HMAC)
    register[29:6]    sd4..sd1   base-48 exponent stream (HMUL), MSD at sd4
    register[31:30]   status = {carry_out, illegal_digit} for op 4/5/6, else 0

``status`` is the D3/D4 repair: the carry the released module threw away, and a
sticky flag set when any input digit is outside 0..47.

Opcodes (unchanged from the released module)
--------------------------------------------
    0 PASS   1 binary ADD   2 binary MUL   3 MAX
    4 HADD   5 HMUL          6 HMAC

Ops 0-3 return the full 32-bit value; ops 4-6 return a 30-bit superdigit
stream with the two status bits above.  A digit field is used as the raw 6-bit
integer (0..63); the arithmetic reduces ``% 48``, so an illegal digit still has
a defined result — it is only flagged.

HMUL spec (v2)
--------------
    m  = sd0                     (1..47; a 0 is read as 1)
    E  = sum(sd[i+1] * 48**i)    (i = 0..3, base-48 numeral)
    P  = m_a * m_b               (1..2209)
    n  = 1 if P >= 48 else 0
    m' = P                                  if n == 0
       = clamp(round_half_up(P/48), 1, 47)  if n == 1
    E' = E_a + E_b + n           (base-48 digit add; carry out of sd4 reported)
    result = (E' << 6) | m'

Precision of this mode: the product is *exact* whenever ``m_a*m_b < 48``; otherwise
it is rounded to the nearest multiple of 48, so the relative error is at most 1/3
(attained at ``m_a*m_b = 72``).  Measured over 20,000 random pairs: mean 3.95 %,
max 33.3 %.  That is inherent to a one-superdigit mantissa — the W=1 "fast" mode
of the scheduler — and is why the scheduler selects W>=2 for tighter budgets.

``round_half_up(P/48)`` is computed divider-free as ``((P+24) >> 4) * 171 >> 9``,
which ``prove_div48_round()`` checks exhaustively over P in 0..2209 and the
testbench re-checks in hardware.
"""
from __future__ import annotations

import os
import random
import sys
from typing import Dict, List, Tuple

SD_W = 6
BASE = 48
N = 5
MASK32 = 0xFFFFFFFF
MASK30 = (1 << (SD_W * N)) - 1


# --------------------------------------------------------------------------
# the divider-free normaliser
# --------------------------------------------------------------------------
def div48_round(p: int) -> int:
    """floor((p + 24) / 48) for 0 <= p <= 2209, using no divider.

    48 = 16 * 3 and floor(x/48) == floor(floor(x/16)/3) for positive integers.
    ``(y * 171) >> 9`` is floor(y/3) for every y <= 139 because the error term
    r/3 + 0.000651*y is at most 2/3 + 0.091 < 1; and floor(2233/16) = 139.
    """
    if p < 0:
        raise ValueError("negative")
    return (((p + 24) >> 4) * 171) >> 9


def prove_div48_round(p_max: int = 2209) -> Dict:
    bad = []
    for p in range(p_max + 1):
        want = (p + 24) // 48
        if div48_round(p) != want:
            bad.append((p, want, div48_round(p)))
            if len(bad) > 8:
                break
    return {"domain": [0, p_max], "checked": p_max + 1, "mismatches": bad, "ok": not bad}


# --------------------------------------------------------------------------
# field codec
# --------------------------------------------------------------------------
def fields(word: int) -> List[int]:
    """The five raw 6-bit fields, LSB first (0..63; 48..63 are illegal symbols)."""
    return [(word >> (SD_W * k)) & 0x3F for k in range(N)]


def word_of(digits: List[int]) -> int:
    return sum((d & 0x3F) << (SD_W * k) for k, d in enumerate(digits))


def unpack(d: int) -> Tuple[int, int, int, int]:
    """superdigit -> (e, t, m, p).  Bijective on 0..47 only."""
    if not 0 <= d < BASE:
        raise ValueError("superdigit out of range: %r" % (d,))
    p, rem = divmod(d, 12)
    m, rem = divmod(rem, 6)
    t, e = divmod(rem, 2)
    return e, t, m, p


def pack(e: int, t: int, m: int, p: int) -> int:
    if not (0 <= e < 2 and 0 <= t < 3 and 0 <= m < 2 and 0 <= p < 4):
        raise ValueError("symbol out of range")
    return e + 2 * t + 6 * m + 12 * p


# --------------------------------------------------------------------------
# the opcodes
# --------------------------------------------------------------------------
def op_hadd(a: List[int], b: List[int]) -> Tuple[List[int], int]:
    """Forward base-48 carry; also returns the carry out of the top digit (D3)."""
    out, carry = [], 0
    for k in range(N):
        s = a[k] + b[k] + carry
        out.append(s % BASE)
        carry = 1 if s >= BASE else 0
    return out, carry


def op_hmac(acc: List[int], a: List[int]) -> Tuple[List[int], int]:
    """Fixed-point accumulate: digit 0 is B^0, digit k is B^-k.

    The carry runs *downwards* from the MSD, exactly as the released module does;
    the carry out of digit 0 is what the released module dropped.
    """
    out = [0] * N
    carry = 0
    for k in range(N - 1, -1, -1):
        s = acc[k] + a[k] + carry
        out[k] = s % BASE
        carry = s // BASE
    return out, carry


def op_hmul(a: List[int], b: List[int]) -> Tuple[List[int], int]:
    """The specified log-domain multiply (see the module docstring)."""
    m_a = a[0] if a[0] else 1
    m_b = b[0] if b[0] else 1
    prod = m_a * m_b
    n = 1 if prod >= BASE else 0
    m_out = prod if n == 0 else max(1, min(47, div48_round(prod)))
    e_out, carry = [], 0
    for k in range(4):
        s = a[k + 1] + b[k + 1] + carry + (n if k == 0 else 0)
        e_out.append(s % BASE)
        carry = s // BASE
    return [m_out] + e_out, carry


def op_max(a_word: int, b_word: int) -> int:
    return a_word if a_word >= b_word else b_word


def simulate(op: int, a_word: int, b_word: int, acc_word: int = 0) -> Dict:
    """One cycle of the v2 datapath, matching the RTL bit for bit."""
    a = fields(a_word)
    b = fields(b_word)
    acc = fields(acc_word)
    illegal = 1 if any(d >= BASE for d in a + b + acc) else 0
    carry = 0
    if op == 0:
        result = a_word & MASK32
    elif op == 1:
        result = (a_word + b_word) & MASK32
    elif op == 2:
        result = (a_word * b_word) & MASK32
    elif op == 3:
        result = op_max(a_word & MASK32, b_word & MASK32)
    elif op == 4:
        out, carry = op_hadd(a, b)
        result = word_of(out)
    elif op == 5:
        out, carry = op_hmul(a, b)
        result = word_of(out)
    elif op == 6:
        out, carry = op_hmac(acc, a)
        result = word_of(out)
    else:
        result = a_word & MASK32
    if op in (4, 5, 6):
        status = ((carry & 1) << 1) | (illegal & 1)
        result = ((status << 30) | (result & MASK30)) & MASK32
    return {"op": op, "result": result, "carry": carry, "illegal": illegal}


# --------------------------------------------------------------------------
# accuracy of the repaired multiply
# --------------------------------------------------------------------------
def hmul_accuracy(n_tests: int = 20000, seed: int = 11) -> Dict:
    """Relative error of the 47-value mantissa multiply against exact arithmetic.

    The error is compared on the *mantissa* alone: by construction the exponent
    identity ``E' = E_a + E_b + n`` is exact, so the whole error is the rounding
    of ``m_a * m_b`` into one 47-value superdigit.  Working in the mantissa also
    keeps 48**(base-48 exponent) out of the arithmetic, which would otherwise be
    astronomically large.
    """
    rng = random.Random(seed)
    errs = []
    exp_bad = 0
    for _ in range(n_tests):
        a = [rng.randint(1, 47)] + [rng.randint(0, 47), rng.randint(0, 47), 0, 0]
        b = [rng.randint(1, 47)] + [rng.randint(0, 47), rng.randint(0, 47), 0, 0]
        out, carry = op_hmul(a, b)
        prod = a[0] * b[0]
        n = 1 if prod >= 48 else 0
        effective = out[0] * (BASE if n else 1)      # value scaled back by 48**(Ea+Eb)
        errs.append(abs(effective - prod) / prod)
        if out[1] + BASE * out[2] + BASE * BASE * out[3] != a[1] + b[1] + BASE * (a[2] + b[2]) + n:
            exp_bad += 1
    errs.sort()
    return {"tests": n_tests,
            "mean_pct": 100.0 * sum(errs) / len(errs),
            "max_pct": 100.0 * errs[-1],
            "p99_pct": 100.0 * errs[int(0.99 * len(errs))],
            "bound_pct": 100.0 / 3.0,
            "exponent_identity_errors": exp_bad,
            "note": ("error is exactly 0 whenever m_a*m_b < 48 (no normalisation); "
                     "otherwise the value is rounded to the nearest multiple of 48, so the "
                     "relative error is (x-round(x))/x with x = m_a*m_b/48 >= 1 and is at "
                     "most 1/3, attained at m_a*m_b = 72.  A one-superdigit mantissa (the "
                     "W=1 mode) cannot do better; the scheduler selects W>=2 when the "
                     "budget needs it.")}
    errs.sort()
    return {"tests": n_tests,
            "mean_pct": 100.0 * sum(errs) / len(errs),
            "max_pct": 100.0 * errs[-1],
            "p99_pct": 100.0 * errs[int(0.99 * len(errs))],
            "bound_pct": 100.0 / 94.0,
            "note": "a 47-value mantissa bounds the relative error at 1/(2*47) = 1.064 %"}


# --------------------------------------------------------------------------
# vector emission for the RTL co-simulation
# --------------------------------------------------------------------------
LAYOUT = ("256-bit row, MSB first: [255]=illegal-only marker  [228:224]=op  "
          "[223:192]=a  [191:160]=b  [159:128]=acc_in  [127:96]=golden_result  "
          "[95:0]=0\n"
          "  marker 0: the value is in contract -> compare the whole 32-bit result\n"
          "  marker 1: at least one input digit is outside 0..47, i.e. out of\n"
          "            contract -> the arithmetic is don't-care, only the D4 flag\n"
          "            result[30] is checked (it must be 1).  Legal vectors must\n"
          "            report result[30] == 0.")


def emit_vectors(path: str, n: int = 40000, seed: int = 2027,
                 n_illegal: int = 700) -> Dict:
    """Write `n` in-contract plus `n_illegal` out-of-alphabet vectors, hex, one per line.

    The out-of-contract vectors carry the marker bit so the bench checks exactly
    one thing about them: that the D4 illegal-digit flag is raised.  Their
    arithmetic is undefined on purpose (the alphabet has 48 states and a 6-bit
    field has 64 codes), so asserting a *value* for them would be asserting an
    accident of the implementation.
    """
    rng = random.Random(seed)
    ops = [0, 1, 2, 3, 4, 5, 6]
    rows = []

    def row(op, a, b, acc, marked=False):
        r = simulate(op, a, b, acc)["result"]
        word = ((op & 0x1F) << 224) | ((a & MASK32) << 192) | \
               ((b & MASK32) << 160) | ((acc & MASK32) << 128) | \
               ((r & MASK32) << 96)
        if marked:
            word |= (1 << 255)
        return "%064x" % word

    for i in range(n):
        op = ops[i % len(ops)]
        a = word_of([rng.randint(0, 47) for _ in range(N)])
        b = word_of([rng.randint(0, 47) for _ in range(N)])
        acc = word_of([rng.randint(0, 47) for _ in range(N)])
        if op == 5:                       # HMUL: the mantissa field must be non-zero
            a = (a & ~0x3F) | rng.randint(1, 47)
            b = (b & ~0x3F) | rng.randint(1, 47)
        rows.append(row(op, a, b, acc))
    for i in range(n_illegal):            # exercise the D4 flag on the status ops
        op = 4 + (i % 3)
        a = word_of([rng.choice([0, 1, 47, 48, 55, 63]) for _ in range(N)])
        b = word_of([rng.choice([0, 1, 47, 48, 55, 63]) for _ in range(N)])
        acc = word_of([rng.choice([0, 1, 47, 48, 63]) for _ in range(N)])
        if not any(d >= BASE for d in fields(a) + fields(b) + fields(acc)):
            a = (a & ~0x3F) | 48          # guarantee at least one illegal digit
        rows.append(row(op, a, b, acc, marked=True))
    with open(path, "w", encoding="ascii") as f:
        f.write("\n".join(rows) + "\n")
    return {"path": path, "vectors": len(rows), "legal": n, "illegal": n_illegal,
            "layout": LAYOUT, "seed": seed}


if __name__ == "__main__":
    import json
    here = os.path.dirname(os.path.abspath(__file__))
    proof = prove_div48_round()
    acc = hmul_accuracy()
    codec_ok = all(pack(*unpack(d)) == d for d in range(BASE))
    print("=== div48_round: exhaustive proof over its domain ===")
    print(" ", proof)
    print("\n=== HMUL accuracy (repaired spec) ===")
    for k, v in acc.items():
        print("  %-24s %s" % (k, v))
    print("\n=== codec ===")
    print("  48/48 round trip" if codec_ok else "  MISMATCH")
    static = {"div48_round": proof, "hmul_accuracy": acc, "codec_48": codec_ok}
    if len(sys.argv) > 1 and sys.argv[1] == "--emit":
        vec = os.path.join(here, "vectors_v2.hex")
        print("\n=== emit co-simulation vectors ===")
        static["emit"] = emit_vectors(vec)
        print(" ", {k: v for k, v in static["emit"].items() if k != "layout"})
    with open(os.path.join(here, "datapath_v2_static.json"), "w", encoding="utf-8") as f:
        json.dump(static, f, indent=2)
