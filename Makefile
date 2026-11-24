# PCU RTL & Five-Domain Fabric -- top-level checks
#
#   make lint    iverilog elaboration lint over the curated RTL groups
#   make sim     lint + tb_qis smoke simulation (30 s budget)
#   make verify  provenance / python-compile / README-link self-check
#   make check   lint + verify (what CI runs)

PYTHON ?= python

.PHONY: all check lint sim verify

all: check

lint:
	$(PYTHON) scripts/lint_rtl.py

sim:
	$(PYTHON) scripts/lint_rtl.py --sim

verify:
	$(PYTHON) verify.py

check: lint verify
