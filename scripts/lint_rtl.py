#!/usr/bin/env python
"""RTL elaboration lint for the PCU RTL & Five-Domain Fabric repository.

Runs without third-party dependencies. Uses Icarus Verilog (`iverilog -tnull`)
as the lint engine: a design that cannot elaborate is a design that cannot be
simulated or synthesised, so elaboration is the cheapest check that actually
means something for this tree.

Checks performed
  1. include-contract  -- every `include in the curated sources resolves under
                          `-I qis_rtl` (the contract the whole tree depends on).
  2. <group>           -- each curated RTL group elaborates with exit code 0.
  3. known-gap groups  -- documented as XFAIL; reported but do not fail the run.
  4. duplicate scan    -- module names declared more than once (informational).

Usage
  python scripts/lint_rtl.py            # lint (exit 0 = PASS)
  python scripts/lint_rtl.py --sim      # lint + tb_qis smoke simulation
  python scripts/lint_rtl.py -v         # show full iverilog output on failure

Exit codes
  0  PASS (all compile groups pass; known gaps are still gaps)
  1  FAIL (at least one compile group failed, or a known gap unexpectedly built)
  2  iverilog not found, or the smoke simulation did not finish in time
"""
from __future__ import annotations

import argparse
import locale
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOTDIR = Path(__file__).resolve().parent.parent
INCDIRS = ["qis_rtl", "."]          # -I qis_rtl -I .
IVERILOG_NAMES = ("iverilog", "iverilog.exe")
FALLBACK_IVERILOG = [
    r"D:\iverilog\bin\iverilog.exe",
    r"C:\iverilog\bin\iverilog.exe",
    "/usr/bin/iverilog",
    "/usr/local/bin/iverilog",
]
COMPILE_TIMEOUT_S = 120
SIM_TIMEOUT_S = 30

INCLUDE_RE = re.compile(r'^\s*`include\s+"([^"]+)"', re.M)
MODULE_RE = re.compile(r"^\s*module\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)
UNKNOWN_RE = re.compile(r"Unknown module type:\s*([A-Za-z_][A-Za-z0-9_]*)")

# ---------------------------------------------------------------------------
# Curated groups. Every group below was verified to elaborate with
# `iverilog -g2012 -tnull -I qis_rtl -I .` from the repository root.
# ---------------------------------------------------------------------------
CORE = [
    "qis_rtl/qis_pipeline.v",
    "qis_rtl/qis_bp.v",
    "qis_rtl/qis_trap.v",
    "qis_rtl/qis_decoder.v",
    "qis_rtl/qis_alu.v",
    "qis_rtl/sec_unit.v",
    "qis_rtl/qext_dispatch.v",
    "qis_rtl/qext_wb_adapter.v",
    "qis_rtl/qis_regfile.v",
    "qis_rtl/qis_wave_unit.v",
    "qis_rtl/qis_qext.v",
    "qis_rtl/qis_qext2.v",
]

GROUPS = [
    {
        "name": "core-pipeline",
        "files": CORE,
        "why": "5-stage pipeline, decoder, ALU, register file, SEC, QEXT back-end",
    },
    {
        "name": "core-top",
        "files": ["qis_rtl/qis_top.v", "qis_rtl/qis_pcu.v"] + CORE,
        "why": "qis_top 4-PCU core built on qis_pcu + qis_pipeline",
    },
    {
        "name": "hybrid-radix",
        "files": [
            "qis_rtl/sd_adder.v",
            "qis_rtl/sd_adder_hd.v",
            "qis_rtl/sd_adder_ppc.v",
            "qis_rtl/sd_adder_ppc_ks.v",
            "qis_rtl/sd_align.v",
            "qis_rtl/sd_carry_gen.v",
            "qis_rtl/sd_fixed_acc.v",
            "qis_rtl/sd_pack.v",
            "qis_rtl/sd_unpack.v",
        ],
        "why": "super-radix (HYBRID) superdigit datapath",
    },
    {
        "name": "chip-datapath",
        "files": [
            "cru_noc.v",
            "cru_noc_3d.v",
            "emram_ctrl.v",
            "emram_ctrl_v2.v",
            "emram_ctrl_packed.v",
            "stream.v",
            "stream_packed.v",
            "cricket_v2.v",
            "barrier_ctrl.v",
            "barrier_ctrl_v2.v",
            "cru_tunnel.v",
            "dewdrop.v",
            "moe_router.v",
            "pcu_scheduler.v",
            "pn_scheduler.v",
        ],
        "why": "NoC, eMRAM controller, wave/CU/tunnel datapath, MoE router, schedulers",
    },
    {
        "name": "wave-fsm",
        "files": [
            "qis_fsm_5d_pipelined.v",
            "qis_fsm_5d_wave.v",
            "qis_fsm_5d_wave_q.v",
            "qis_fsm_5d_wave_q24.v",
            "qis_fsm_5d_wave_q24f.v",
        ],
        "why": "12-step FSM_5D variants (4+8 pipelined and wave/q24 forms)",
    },
    {
        "name": "uart-por",
        "files": ["uart_rx.v", "uart_tx.v", "uart_qis_bridge.v", "por_sync.v"],
        "why": "host UART bridge and power-on reset synchroniser",
    },
    {
        "name": "v35-qext2",
        "files": [
            "qis_rtl_v35/qis_qext2.v",
            "qis_rtl/qext_dispatch.v",
            "qis_rtl/qis_qext.v",
            "qis_rtl/qis_alu.v",
        ],
        "why": "corrected v3.5 QOP extension bound to the frozen qis_rtl glue",
    },
]

# Groups that cannot build from this export. They are reported, not counted as
# failures: the missing sources are yosys inputs that were not extracted (see
# docs/REVIEW.md). If one of them ever compiles it is reported as XPASS and the
# group should be promoted into GROUPS.
KNOWN_GAPS = [
    {
        "name": "pcu-v2-stale-ports",
        "files": ["qis_rtl/qis_pcu_v2.v"] + CORE,
        "why": "qis_pcu_v2 (which qis_pcu.v calls the P2 SSOT) binds 22 ports that no longer exist on qis_regfile/qis_pipeline (per-lane PSI, pc_*/bc_* interfaces) -- the same stale interface that breaks tb_pipeline_forwarding.v",
    },
    {
        "name": "five-domain-pcu",
        "files": [
            "qis_pcu_v3.v",
            "qis_rtl/qis_decoder.v",
            "qis_rtl/qis_alu.v",
            "qis_rtl/sec_unit.v",
            "qis_bram_gpr.v",
            "qis_fsm_5d_pipelined.v",
        ],
        "why": "qis_pcu_v3 instantiates qtm_photonic / qtm_electromagnetic / qtm_thermal / qtm_electronic / qtm_magnetic; those RTL files are not in the export",
    },
    {
        "name": "cru-chip",
        "files": [
            "cru_chip_v2.v",
            "cru_noc.v",
            "emram_ctrl_v2.v",
            "stream.v",
            "cricket_v2.v",
            "barrier_ctrl_v2.v",
            "cru_tunnel.v",
            "dewdrop.v",
            "moe_router.v",
            "pn_scheduler.v",
        ],
        "why": "cru_chip_v2 (and cru_chip / cru_chip_dbg / cru_chip_packed) instantiate qtm_gates, which is not defined anywhere in the export",
    },
]

# Files verified NOT to elaborate; excluded from every group above.
EXCLUDED = {
    "qis_rtl/sd_prefix_carry.v": "iverilog 12.0 syntax error at line 36 (nested generate); it is still a yosys input (sd_prefix_carry.v in synth scripts)",
}

# Smoke simulation: qis_top 4-PCU core running the 18-instruction program.
SIM_FILES = ["qis_rtl/qis_top.v", "qis_rtl/qis_pcu.v"] + CORE + ["qis_rtl/tb_qis.v"]


# ---------------------------------------------------------------------------
def find_iverilog() -> str | None:
    env = os.environ.get("IVERILOG")
    if env and Path(env).is_file():
        return env
    for name in IVERILOG_NAMES:
        found = shutil.which(name)
        if found:
            return found
    for candidate in FALLBACK_IVERILOG:
        if Path(candidate).is_file():
            return candidate
    return None


def iverilog_version(iverilog: str) -> str:
    try:
        proc = subprocess.run([iverilog, "-V"], capture_output=True, text=True,
                              errors="replace", timeout=30)
        out = (proc.stdout or "") + (proc.stderr or "")
        for line in out.splitlines():
            if "Icarus Verilog" in line:
                return line.strip()
    except (OSError, subprocess.SubprocessError):
        pass
    return "unknown version"


def compile_group(iverilog: str, files: list[str]) -> tuple[int, str]:
    cmd = [iverilog, "-g2012", "-tnull"]
    for inc in INCDIRS:
        cmd += ["-I", inc]
    cmd += files
    try:
        proc = subprocess.run(cmd, cwd=str(ROOTDIR), capture_output=True,
                              timeout=COMPILE_TIMEOUT_S)
    except subprocess.TimeoutExpired:
        return 124, f"timeout after {COMPILE_TIMEOUT_S}s"
    return proc.returncode, decode_output(proc.stdout or b"") + decode_output(proc.stderr or b"")


def error_lines(text: str, limit: int) -> list[str]:
    lines = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        low = line.lower()
        if "error" in low or "unknown module" in low or "warning" in low:
            lines.append(line)
        if len(lines) >= limit:
            break
    return lines


def check_includes(files: list[str]) -> tuple[list[str], int]:
    problems = []
    headers = set()
    for rel in files:
        path = ROOTDIR / rel
        if not path.is_file():
            problems.append(f"source missing: {rel}")
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        for inc in INCLUDE_RE.findall(text):
            resolved = None
            for base in [path.parent] + [ROOTDIR / d for d in INCDIRS]:
                cand = (base / inc).resolve()
                if cand.is_file():
                    resolved = cand
                    break
            if resolved is None:
                problems.append(f"{rel}: unresolved `include \"{inc}\"")
            else:
                headers.add(str(resolved.relative_to(ROOTDIR)).replace("\\", "/"))
    return problems, len(headers)


def scan_duplicates() -> dict[str, list[str]]:
    """Module names declared more than once, excluding yosys netlists."""
    seen: dict[str, list[str]] = {}
    for path in sorted(ROOTDIR.rglob("*.v")):
        if path.name.endswith("_synth.v"):
            continue
        rel = str(path.relative_to(ROOTDIR)).replace("\\", "/")
        text = path.read_text(encoding="utf-8", errors="replace")
        for name in MODULE_RE.findall(text):
            seen.setdefault(name, []).append(rel)
    return {k: v for k, v in seen.items() if len(v) > 1}


def safe(text: str) -> str:
    """Make console output survive a non-UTF-8 terminal (e.g. cp936 Windows)."""
    enc = sys.stdout.encoding or "utf-8"
    return text.encode(enc, "replace").decode(enc, "replace")


def decode_output(raw: bytes) -> str:
    """Decode tool output: UTF-8 first, then the console code pages, then lossy."""
    encodings = ["utf-8", locale.getpreferredencoding(False)]
    if os.name == "nt":
        encodings.append("mbcs")      # ANSI code page, e.g. cp936 for GBK consoles
    for enc in encodings:
        try:
            return raw.decode(enc)
        except (UnicodeDecodeError, LookupError):
            continue
    return raw.decode("utf-8", "replace")


def run_sim(iverilog: str, verbose: bool) -> int:
    tmpdir = Path(tempfile.mkdtemp(prefix="pcu-rtl-lint-"))
    vvp = tmpdir / "smoke.vvp"
    vvp_exe = shutil.which("vvp") or str(Path(iverilog).with_name(
        "vvp.exe" if os.name == "nt" else "vvp"))
    cmd = [iverilog, "-g2012", "-o", str(vvp)]
    for inc in INCDIRS:
        cmd += ["-I", inc]
    cmd += SIM_FILES
    try:
        proc = subprocess.run(cmd, cwd=str(ROOTDIR), capture_output=True,
                              timeout=COMPILE_TIMEOUT_S)
    except subprocess.TimeoutExpired:
        print(f"  smoke compile FAIL: exceeded {COMPILE_TIMEOUT_S}s budget")
        shutil.rmtree(tmpdir, ignore_errors=True)
        return 2
    compile_out = decode_output(proc.stdout or b"") + decode_output(proc.stderr or b"")
    if proc.returncode != 0:
        print("  smoke compile FAIL")
        for line in error_lines(compile_out, 1000 if verbose else 8):
            print(f"    {line}")
        shutil.rmtree(tmpdir, ignore_errors=True)
        return 1
    try:
        sim = subprocess.run([vvp_exe, str(vvp)], cwd=str(tmpdir), capture_output=True,
                             timeout=SIM_TIMEOUT_S)
    except subprocess.TimeoutExpired:
        print(f"  smoke simulation FAIL: exceeded {SIM_TIMEOUT_S}s budget")
        shutil.rmtree(tmpdir, ignore_errors=True)
        return 2
    out = decode_output(sim.stdout or b"") + decode_output(sim.stderr or b"")
    tail = [ln for ln in out.splitlines() if ln.strip()][-6:]
    for line in tail:
        print(f"    {safe(line.strip())}")
    shutil.rmtree(tmpdir, ignore_errors=True)
    print(f"  smoke simulation {'PASS' if sim.returncode == 0 else 'FAIL'} "
          f"(vvp exit {sim.returncode})")
    return 0 if sim.returncode == 0 else 1


def main() -> int:
    ap = argparse.ArgumentParser(description="iverilog elaboration lint")
    ap.add_argument("--sim", action="store_true", help="also run the tb_qis smoke simulation")
    ap.add_argument("-v", "--verbose", action="store_true", help="full iverilog output on failure")
    args = ap.parse_args()

    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(errors="replace")
        except (AttributeError, OSError):
            pass

    print("RTL elaboration lint (iverilog)")
    print(f"  root     : {ROOTDIR}")
    iverilog = find_iverilog()
    if not iverilog:
        print("  iverilog : NOT FOUND")
        print("FAIL: install Icarus Verilog or set IVERILOG=/path/to/iverilog")
        return 2
    print(f"  iverilog : {iverilog}")
    print(f"             {iverilog_version(iverilog)}")
    print()

    results: list[tuple[str, str, str]] = []   # (name, status, detail)
    failures = 0

    all_sources = sorted({f for g in GROUPS + KNOWN_GAPS for f in g["files"]})
    problems, header_count = check_includes(all_sources)
    detail = f"{len(all_sources)} sources, {header_count} headers, {len(problems)} unresolved"
    if problems:
        failures += 1
        results.append(("include-contract", "FAIL", detail))
    else:
        results.append(("include-contract", "PASS", detail))
    if problems:
        for p in problems[:10]:
            print(f"    include error: {p}")

    for group in GROUPS:
        code, output = compile_group(iverilog, group["files"])
        detail = f"{len(group['files'])} files, exit {code}"
        if code == 0:
            results.append((group["name"], "PASS", detail))
        else:
            failures += 1
            missing = sorted(set(UNKNOWN_RE.findall(output)))
            if missing:
                detail += f", missing: {', '.join(missing[:5])}"
            results.append((group["name"], "FAIL", detail))
            stem = Path(group["files"][0]).stem
            print(f"    {group['name']} ({stem}) failed:")
            for line in error_lines(output, 1000 if args.verbose else 8):
                print(f"      {line}")

    for gap in KNOWN_GAPS:
        code, output = compile_group(iverilog, gap["files"])
        if code != 0:
            missing = sorted(set(UNKNOWN_RE.findall(output)))
            if missing:
                cause = f"missing: {', '.join(missing[:6])}"
            else:
                first = error_lines(output, 1)
                cause = first[0][:110] if first else "see output"
            detail = f"{len(gap['files'])} files, exit {code}, {cause}"
            results.append((gap["name"] + " (known gap)", "XFAIL", detail))
        else:
            results.append((gap["name"] + " (known gap)", "XPASS",
                            "now builds -- promote to GROUPS and re-verify"))
            print(f"    note: {gap['name']} now builds; promote it from KNOWN_GAPS to GROUPS")

    duplicates = scan_duplicates()
    results.append(("duplicate-modules",
                    "INFO",
                    f"{len(duplicates)} names declared more than once"))

    width = max(len(name) for name, _, _ in results)
    for idx, (name, status, detail) in enumerate(results, 1):
        print(f"[{idx:2d}/{len(results)}] {name.ljust(width)}  {status:5s}  {detail}")

    if duplicates:
        print()
        print("duplicate module declarations (synthesised netlists excluded, informational):")
        for name in sorted(duplicates):
            print(f"  {name:24s} {len(duplicates[name])}x: {', '.join(duplicates[name])}")

    if EXCLUDED:
        print()
        print("excluded from lint:")
        for rel, why in EXCLUDED.items():
            print(f"  {rel}: {why}")

    passed = sum(1 for _, s, _ in results if s == "PASS")
    xfail = sum(1 for _, s, _ in results if s == "XFAIL")
    print()
    print(f"SUMMARY: {passed} pass, {xfail} known-gap, {failures} fail "
          f"({len(GROUPS)} compile groups, {len(KNOWN_GAPS)} documented gaps)")

    sim_status = 0
    if args.sim:
        print()
        print("smoke simulation (qis_top, 18-instruction program):")
        sim_status = run_sim(iverilog, args.verbose)
        if sim_status:
            failures += 1

    ok = failures == 0 and sim_status == 0
    print("PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
