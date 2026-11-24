# weave-rtl — developer entry points
#
# Windows note: this repository was reviewed with iverilog at D:\iverilog\bin.
# Set IVERILOG / VVP if your tools live elsewhere, e.g.
#     make lint IVERILOG=D:/iverilog/bin/iverilog.exe
PYTHON   ?= python
IVERILOG ?= iverilog
VVP      ?= vvp
BUILD    ?= build

# --- testbench source closures (see docs/ARCHITECTURE.md § Include contract) ---
TB_FULL_SRC = \
	tb_full.v cru_chip.v cricket_v2.v barrier_ctrl.v cru_tunnel.v dewdrop.v \
	stream.v qtm_gates.v moe_router.v pcu_scheduler.v emram_ctrl.v cru_noc.v

QEXT_V35_SRC = \
	qis_rtl_v35/tb_qext2_v35.v qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
	qis_rtl_v35/qis_qext2.v qis_rtl/qis_alu.v

.PHONY: all check verify test lint lint-strict sim-full sim-v35 clean

all: check

## Repository self-check: provenance, Python syntax, README links.
verify:
	$(PYTHON) verify.py

test: verify

## Elaborate the curated leaf modules (24 expected PASS, 1 known XFAIL).
lint:
	$(PYTHON) scripts/lint_rtl.py

## Same, but a known XFAIL fails the run (use after fixing sd_prefix_carry.v).
lint-strict:
	$(PYTHON) scripts/lint_rtl.py --strict

## verify.py + lint.
check: verify lint

## Full-chip regression (cru_chip + 10 leaf blocks). Measured: PASS=54 FAIL=0.
sim-full:
	$(PYTHON) -c "import os; os.makedirs(r'$(BUILD)', exist_ok=True)"
	$(IVERILOG) -g2012 -I qis_rtl -o $(BUILD)/tb_full.vvp -s tb_full $(TB_FULL_SRC)
	$(VVP) $(BUILD)/tb_full.vvp

## Directed v3.5 QOP-extension test (measured: checks=15 fails=0, VERDICT PASS).
sim-v35:
	$(PYTHON) -c "import os; os.makedirs(r'$(BUILD)', exist_ok=True)"
	$(IVERILOG) -g2012 -I qis_rtl -o $(BUILD)/v35.vvp -s tb_qext2_v35 $(QEXT_V35_SRC)
	$(VVP) $(BUILD)/v35.vvp

clean:
	$(PYTHON) -c "import shutil; shutil.rmtree(r'$(BUILD)', ignore_errors=True)"
