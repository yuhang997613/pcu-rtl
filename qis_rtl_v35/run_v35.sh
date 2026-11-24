#!/bin/sh
# run_v35.sh — build and simulate the corrected QOP extension, and show that the directed
# testbench discriminates it from the frozen v3.4 module.
#
#   wsl -d Ubuntu -- bash qis_rtl_v35/run_v35.sh          (from the repository root)
#
# The three builds share one testbench.  IVERILOG/VVP can be overridden for a native
# Windows iverilog at D:\iverilog\bin\.
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

IVERILOG="${IVERILOG:-iverilog}"
VVP="${VVP:-vvp}"
OUT="${OUT:-qis_rtl_v35}"

echo "== corrected v3.5 =="
"$IVERILOG" -g2012 -I qis_rtl -o "$OUT/v35.vvp" \
    qis_rtl_v35/tb_qext2_v35.v \
    qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
    qis_rtl_v35/qis_qext2.v qis_rtl/qis_alu.v
"$VVP" "$OUT/v35.vvp" | grep -E 'FAIL|RESULT|VERDICT'

echo
echo "== frozen v3.4 (same testbench; the tests must discriminate) =="
"$IVERILOG" -g2012 -I qis_rtl -o "$OUT/frozen.vvp" \
    qis_rtl_v35/tb_qext2_v35.v \
    qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
    qis_rtl/qis_qext2.v qis_rtl/qis_alu.v
"$VVP" "$OUT/frozen.vvp" | grep -E 'FAIL|RESULT|VERDICT'
