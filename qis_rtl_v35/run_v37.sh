#!/bin/sh
# run_v37.sh — build and simulate the v3.7 corrections, and show that the directed testbench
# discriminates them from the frozen v3.4 modules.
#
#   wsl -d Ubuntu -- bash qis_rtl_v35/run_v37.sh          (from the repository root)
#
# The two builds share one testbench.  IVERILOG/VVP can be overridden for a native Windows
# iverilog at D:\iverilog\bin\.
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

IVERILOG="${IVERILOG:-iverilog}"
VVP="${VVP:-vvp}"
OUT="${OUT:-qis_rtl_v35}"

echo "== corrected v3.7 (FIX 5 WNORM in the ALU, FIX 6 QEXP in the QOP module) =="
"$IVERILOG" -g2012 -I qis_rtl -o "$OUT/v37.vvp" \
    qis_rtl_v35/tb_v37.v \
    qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
    qis_rtl_v35/qis_qext2_v37.v qis_rtl_v35/qis_alu.v
"$VVP" "$OUT/v37.vvp" | grep -E 'FAIL|RESULT|VERDICT'

echo
echo "== frozen v3.4 (same testbench; the tests must discriminate) =="
"$IVERILOG" -g2012 -I qis_rtl -o "$OUT/v37frozen.vvp" \
    qis_rtl_v35/tb_v37.v \
    qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
    qis_rtl/qis_qext2.v qis_rtl/qis_alu.v
"$VVP" "$OUT/v37frozen.vvp" | grep -E 'FAIL|RESULT|VERDICT'

echo
echo "== v3.6-n16 with the FROZEN ALU (FIX 6 in, FIX 5 out: the two fixes are independent) =="
"$IVERILOG" -g2012 -I qis_rtl -o "$OUT/v37half.vvp" \
    qis_rtl_v35/tb_v37.v \
    qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
    qis_rtl_v35/qis_qext2_v37.v qis_rtl/qis_alu.v
"$VVP" "$OUT/v37half.vvp" | grep -E 'FAIL|RESULT|VERDICT'