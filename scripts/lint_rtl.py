#!/usr/bin/env python
"""Dependency-free RTL lint for the weave-rtl repository.

Runs ``iverilog -g2012 -I qis_rtl -tnull`` over a curated list of *leaf*
modules -- files that elaborate on their own given only the QIS include
directory.  A file that instantiates another module is not a leaf and is
deliberately not in the list; its elaboration is covered by the testbench
matrix in ``docs/REVIEW.md`` instead.

Prints one PASS / FAIL / XFAIL line per file and exits:

    0  every check passed, or failed only as a known XFAIL
    1  at least one unexpected failure
    2  iverilog could not be found / invoked

XFAIL entries are *run*, not skipped: they are files that are known not to
elaborate today.  The failure is reported with its reason so the debt stays
visible.  ``--strict`` promotes XFAIL to failure (use it once the cause is
fixed).

Usage:
    python scripts/lint_rtl.py [--strict] [--list] [-v]
"""
from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INCDIR = ROOT / "qis_rtl"

# Leaf modules, verified to elaborate standalone with `-I qis_rtl`.
# (module file relative to the repository root)
LEAVES = [
    "qis_rtl/qis_alu.v",
    "qis_rtl/qis_barrier.v",
    "qis_rtl/qis_bp.v",
    "qis_rtl/qis_decoder.v",
    "qis_rtl/qis_hybrid_top.v",
    "qis_rtl/qis_pcu_hybrid_alu.v",
    "qis_rtl/qis_pcu_hybrid_alu_ppc.v",
    "qis_rtl/qis_pcu_hybrid_alu_v2.v",
    "qis_rtl/qis_qext.v",
    "qis_rtl/qis_qext2.v",
    "qis_rtl/qis_regfile.v",
    "qis_rtl/qis_trap.v",
    "qis_rtl/qis_wave_unit.v",
    "qis_rtl/qext_wb_adapter.v",
    "qis_rtl/band_crypto.v",
    "qis_rtl/sec_unit.v",
    "qis_rtl/sd_adder.v",
    "qis_rtl/sd_adder_hd.v",
    "qis_rtl/sd_adder_ppc.v",
    "qis_rtl/sd_adder_ppc_ks.v",
    "qis_rtl/sd_carry_gen.v",
    "qis_rtl/sd_fixed_acc.v",
    "qis_rtl/sd_pack.v",
    "qis_rtl/sd_unpack.v",
]

# Known-broken leaf: still compiled and reported, but does not fail the run.
XFAIL = {
    "qis_rtl/sd_prefix_carry.v": (
        "Icarus 12 rejects the named generate block `begin : bit` -- `bit` is a "
        "SystemVerilog reserved keyword (syntax error at line 36 + pform.cc "
        "assertion). Renaming the block makes the file elaborate."
    ),
}


def find_iverilog() -> str | None:
    env = os.environ.get("IVERILOG")
    if env:
        return env
    # The host this repository was reviewed on keeps iverilog here.
    for cand in (r"D:\iverilog\bin\iverilog.exe", r"C:\iverilog\bin\iverilog.exe"):
        if Path(cand).exists():
            return cand
    return shutil.which("iverilog") or shutil.which("iverilog.exe")


def lint_one(iverilog: str, rel: str, verbose: bool) -> tuple[str, str]:
    """Return (status, detail) where status is PASS/FAIL/XFAIL/MISSING."""
    path = ROOT / rel
    if not path.exists():
        return "MISSING", "file not found (was it renamed or removed?)"
    cmd = [iverilog, "-g2012", "-I", str(INCDIR), "-tnull", str(path)]
    try:
        res = subprocess.run(
            cmd, cwd=str(ROOT), capture_output=True, text=True, timeout=120
        )
    except (OSError, subprocess.SubprocessError) as exc:  # tool missing / hung
        return "MISSING", f"could not run iverilog: {exc}"
    if res.returncode == 0:
        return "PASS", ""
    lines = [l.strip() for l in (res.stderr or "").splitlines() if l.strip()]
    err = next(
        (l for l in lines if "error" in l.lower() or "syntax" in l.lower()),
        lines[0] if lines else f"exit {res.returncode}",
    )
    if verbose:
        err = f"{err}  (exit {res.returncode})"
    if rel in XFAIL:
        return "XFAIL", f"{err}  [known: {XFAIL[rel].splitlines()[0]}]"
    return "FAIL", err


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--strict", action="store_true", help="treat XFAIL as failure")
    ap.add_argument("--list", action="store_true", help="list the curated files and exit")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    if args.list:
        for rel in LEAVES + list(XFAIL):
            print(rel)
        return 0

    iverilog = find_iverilog()
    if iverilog is None:
        print("SKIP lint: iverilog not found (set IVERILOG=/path/to/iverilog)")
        return 2
    print(f"iverilog: {iverilog}")
    print(f"include : -I {INCDIR}")
    print(f"files   : {len(LEAVES) + len(XFAIL)}\n")

    counts = {"PASS": 0, "FAIL": 0, "XFAIL": 0, "MISSING": 0}
    failures: list[tuple[str, str]] = []
    for rel in LEAVES + list(XFAIL):
        status, detail = lint_one(iverilog, rel, args.verbose)
        counts[status] = counts.get(status, 0) + 1
        print(f"{status:6s} {rel}" + (f"  --  {detail}" if detail else ""))
        if status in ("FAIL", "MISSING"):
            failures.append((rel, detail))

    print(
        f"\nsummary: {counts['PASS']} PASS  {counts['XFAIL']} XFAIL  "
        f"{counts['FAIL']} FAIL  {counts['MISSING']} MISSING"
    )
    if counts["FAIL"] or counts["MISSING"]:
        print("RESULT: FAIL")
        return 1
    if args.strict and counts["XFAIL"]:
        print("RESULT: FAIL (--strict: XFAIL counts as failure)")
        return 1
    print("RESULT: PASS" + (" (with known XFAIL)" if counts["XFAIL"] else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
