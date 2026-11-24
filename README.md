# PCU RTL & Five-Domain Fabric

[![CI](https://github.com/yuhang997613/pcu-rtl/actions/workflows/ci.yml/badge.svg)](https://github.com/yuhang997613/pcu-rtl/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

> One repository, one subproject — part of a [29-repository research portfolio](https://github.com/yuhang997613?tab=repositories).

Synthesizable Verilog for the QIS PCU: a 5-stage instruction pipeline running the
82-opcode QIS-1 ISA and its QEXT / SEC / wave extensions, a five-domain
(P/E/M/Q/Th) PCU built around the 12-step `FSM_5D`, and the CRU chip datapath
that surrounds them — eMRAM controller, 5-port 2-D mesh NoC, Wave-MoE router,
barriers, schedulers and a UART host bridge — with 69 testbenches, 16 yosys
scripts and 7 checked-in netlists.

Everything here is an extract of the WeaveSummer monorepo at commit
`a68ec4a0ce57ee1e455592095faafa563aa9da41`; every file is hash-pinned in
[PROVENANCE.json](PROVENANCE.json).

**Status at a glance**: the QIS 5-stage core lints clean and simulates
(`python scripts/lint_rtl.py --sim` → PASS, exit 0). The five-domain PCU and the
CRU chip tops **cannot be elaborated from this export**: the five `qtm_*` domain
sources and `qtm_gates.v` were yosys inputs that were not extracted. Details and
exact exit codes: [docs/REVIEW.md](docs/REVIEW.md).

## What this is

| Layer | Blocks | Source |
|---|---|---|
| ISA package | 82 opcodes / 17 families, latency table, domain + FSM constants, SEC/PQC/QKD parameters | [qis_rtl/qis_pkg.vh](qis_rtl/qis_pkg.vh) |
| QIS core | `qis_pipeline` (IF/ID/EX/MA/WB, forwarding, BTB+BHT), `qis_decoder`, `qis_alu`, `qis_regfile`, `sec_unit`, `qis_bp`, `qis_trap`, `qext_dispatch` → `qis_qext`/`qis_qext2`, `qext_wb_adapter`, `qis_wave_unit` | [qis_rtl/](qis_rtl/) |
| 4-PCU core top | `qis_top` → 4 × `qis_pcu` (deprecated P1) with global barrier counter | [qis_rtl/qis_top.v](qis_rtl/qis_top.v) |
| Five-domain PCU | `qis_pcu_v3` → `qtm_photonic` / `qtm_electromagnetic` / `qtm_thermal` / `qtm_electronic` / `qtm_magnetic` + `qis_fsm_5d_pipelined` + `qis_bram_gpr` | [qis_pcu_v3.v](qis_pcu_v3.v) |
| Domain wrappers | `pcu_domain_wrapper` (7 task domains × `qis_pcu_v3`), `pcu_domain_v2`, `qis_domain_fabric` (aggregation top) | root |
| CRU chip | `cru_chip`, `cru_chip_v2`, `cru_chip_dbg`, `cru_chip_packed` → `cricket_v2`, `barrier_ctrl_v2`, `cru_tunnel`, `dewdrop`, `stream`, `qtm_gates`*, `moe_router`, `pn_scheduler`, `emram_ctrl_v2`, `cru_noc` | [cru_chip.v](cru_chip.v), [cru_chip_v2.v](cru_chip_v2.v) |
| Interconnect | `cru_noc` / `cru_noc_3d` (5-port, 16-bit flits, 2 VCs, XY routing, credit flow control), `cru_noc_3d_soc_top` | [cru_noc.v](cru_noc.v), [cru_noc_3d.v](cru_noc_3d.v) |
| Memory | `emram_ctrl` (8-port, region-addressed), `emram_ctrl_v2` (PWM STT write, write-verify-retry, energy accounting), `qis_bram_gpr` / `qis_bram_psi` | [emram_ctrl_v2.v](emram_ctrl_v2.v) |
| Hybrid radix | `sd_*` superdigit adder / pack / align / carry datapath (48-radix HYBRID instructions) | [qis_rtl/sd_adder.v](qis_rtl/sd_adder.v) |
| Host I/O | `uart_rx` / `uart_tx` / `uart_qis_bridge`, `por_sync` | root |
| Verification | 69 testbenches (40 elaborate cleanly), 1 lint driver | [scripts/lint_rtl.py](scripts/lint_rtl.py) |
| Synthesis | 16 yosys scripts + 7 netlists + 1 XDC | [synth_qis_v3.ys](synth_qis_v3.ys), [cru_fpga_top.xdc](cru_fpga_top.xdc) |

\* `qtm_gates.v` is referenced by four chip tops but is not in this export.

## Why this repository exists

The PCU is one idea carried through three levels of the stack: **a single
instruction stream that spans physical domains**. A quantum-domain rotation, a
photonic read-out, a magnetic switching probability and a thermal dissipation
step are instruction-level operations on the same core, and the coupling between
domains is sequenced by a fixed 12-step FSM rather than by host software. The
repository exists to make that claim checkable in hardware description language
form: the ISA is a package file, the datapath is RTL, the domain model is an FSM,
and every block has a testbench.

That purpose explains what is *not* here. Python reference models, papers and
notebooks live elsewhere; four of the Python models were moved to
[studies/](studies/) and are kept only as historical context. This repository is
RTL, testbenches, constraints and synthesis scripts.

## Block diagram

```
                            host (UART)
                                 |
                    +------------v-----------+
                    | uart_qis_bridge        |   uart_rx / uart_tx / por_sync
                    +------------+-----------+
                                 |  32-bit instruction words
         +-----------------------v-----------------------+
         | qis_top : 4 x qis_pcu  (QIS-1 core)            |
         |   qis_regfile  <->  qis_pipeline               |
         |   IF | ID | EX | MA | WB                       |
         |   qis_decoder . qis_alu . sec_unit . qis_bp    |
         |   qext_dispatch -> qis_qext / qis_qext2        |
         |   qis_wave_unit . qis_trap                     |
         +-----------------------+-----------------------+
                                 |  one instruction stream per domain
         +-----------------------v-----------------------+
         | qis_pcu_v3 : five-domain PCU                   |
         |   P  qtm_photonic            [not exported]    |
         |   E  qtm_electronic          [not exported]    |
         |   M  qtm_magnetic            [not exported]    |
         |   EM qtm_electromagnetic     [not exported]    |
         |   Th qtm_thermal             [not exported]    |
         |   qis_fsm_5d_pipelined  12 steps = 4 + 8       |
         |   qis_bram_gpr (GPR) . qis_decoder . qis_alu   |
         +-----------------------+-----------------------+
                                 |
         +-----------------------v-----------------------+
         | cru_chip_v2 : CRU datapath                     |
         |   cricket_v2 (decode) . barrier_ctrl_v2        |
         |   cru_tunnel (TTC/TMR/TQC) . dewdrop (CU)      |
         |   stream (WCONV/WATT/WPOOL) . qtm_gates  [*]   |
         |   moe_router . pn_scheduler . emram_ctrl_v2    |
         |   cru_noc : 5-port 2-D mesh, 16-bit flits      |
         +------------------------------------------------+
```

`[*]` `qtm_gates` is instantiated by `cru_chip`, `cru_chip_v2`, `cru_chip_dbg`
and `cru_chip_packed` but defined nowhere in the export.

## Hierarchy

| Top module | Instantiates | Builds here |
|---|---|---|
| `qis_top` | 4 × `qis_pcu` → `qis_regfile`, `qis_pipeline` → `qis_decoder`, `qis_alu`, `sec_unit`, `qis_bp`, `qis_trap`, `qis_wave_unit`, `qext_dispatch` → `qis_qext`, `qis_qext2`, `qext_wb_adapter` | yes |
| `qis_pcu_v2` | `qis_regfile`, `qis_pipeline` (documented as the P2 SSOT, but no top instantiates it and it binds 22 removed ports) | no (stale ports) |
| `qis_pcu_v3` | `qis_decoder`, `qis_alu`, `sec_unit`, `qis_bram_gpr`, `qis_fsm_5d_pipelined`, 5 × `qtm_*` | no (5 missing) |
| `pcu_domain_wrapper` | 7 × `qis_pcu_v3`, one per task domain, gated by `TASK_DOMAIN` | no (5 missing) |
| `pcu_domain_v2` | `qis_pcu_v3` with domain-specific parameter set | no (5 missing) |
| `qis_domain_fabric` | `qis_pcu_v3` + `cru_chip_v2` + QEXT glue, one instruction stream to both stacks | no (6 missing) |
| `cru_chip`, `cru_chip_v2`, `cru_chip_dbg`, `cru_chip_packed` | `cricket_v2`, `barrier_ctrl(_v2)`, `cru_tunnel`, `dewdrop`, `stream(_packed)`, `qtm_gates`, `moe_router`, `pcu_scheduler`/`pn_scheduler`, `emram_ctrl(_v2)`, `cru_noc` | no (`qtm_gates`) |
| `cru_pcu_array` | 4 × `cru_chip_packed` + 4 × `cru_noc` | no (`qtm_gates`) |
| `cru_fpga_top` / `cru_fpga_top_synth` | `cru_chip` / `cru_chip_packed` + `uart_qis_bridge` | no (`qtm_gates`) |
| `cru_noc_3d_soc_top` | `cru_noc_3d` | no (stale port) |
| `emram_pool_top` | 8 × `emram_ctrl` | yes |
| `pn_scheduler_top` | `pn_scheduler` → `WTA_7to1` | yes |

Full module inventory, duplicate declarations and the file-class map are in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/LAYOUT.md](docs/LAYOUT.md).

## Quick start

Requirements: Python 3.10+ (stdlib only) and Icarus Verilog 11/12. No network,
no third-party Python packages, no yosys.

```bash
# 1. repository self-check: PROVENANCE hashes, Python compile, README links
python verify.py

# 2. RTL elaboration lint (the real CI check)
python scripts/lint_rtl.py

# 3. lint + smoke simulation of the 4-PCU QIS core
python scripts/lint_rtl.py --sim
```

The same three entry points through GNU make:

```bash
make lint     # = python scripts/lint_rtl.py
make sim      # = python scripts/lint_rtl.py --sim
make verify   # = python verify.py
make check    # lint + verify (what CI runs)
```

Manual compile-and-run of the QIS core, if you want the waveform knobs:

```bash
iverilog -g2012 -o qis.vvp -I qis_rtl -I . \
  qis_rtl/qis_top.v qis_rtl/qis_pcu.v qis_rtl/qis_pipeline.v qis_rtl/qis_bp.v \
  qis_rtl/qis_trap.v qis_rtl/qis_decoder.v qis_rtl/qis_alu.v qis_rtl/sec_unit.v \
  qis_rtl/qext_dispatch.v qis_rtl/qext_wb_adapter.v qis_rtl/qis_regfile.v \
  qis_rtl/qis_wave_unit.v qis_rtl/qis_qext.v qis_rtl/qis_qext2.v \
  qis_rtl/tb_qis.v
vvp qis.vvp        # prints the 18-instruction result table, PC=0x16, HALT
```

`-g2012` is required: several CRU-family modules use unpacked-array ports, which
Icarus rejects in plain Verilog-2005 mode (`cru_noc.v:29: error: Net data type
requires SystemVerilog`). `-I qis_rtl` is required for every root-level compile —
see the include contract in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Verification status

Measured on 2026-11-25 with Icarus Verilog 12.0 (devel) and Python 3.13.5:

| Check | Command | Exit | Result |
|---|---|---:|---|
| Provenance / Python / links | `python verify.py` | 0 | 234 file hashes match, every Python file compiles, README links resolve |
| RTL elaboration lint | `python scripts/lint_rtl.py` | 0 | 7/7 compile groups PASS, include contract PASS, 3 documented known gaps |
| Smoke simulation | `python scripts/lint_rtl.py --sim` | 0 | `tb_qis`: 18 instructions, PC=0x16, HALT, barrier count increments |
| GNU make wrapper | `make lint` / `make verify` | 0 / 0 | verified with GNU Make 4.2.1 |
| CI workflow | [.github/workflows/ci.yml](.github/workflows/ci.yml) | — | YAML parses; the `ubuntu-latest` + `apt-get install iverilog` step cannot be executed offline, so CI itself is **unverified** |

Testbench status (69 files, each probed with `iverilog -g2012 -tnull` and an
auto-resolved dependency closure):

| Result | Count | Notes |
|---|---:|---|
| Elaborate cleanly | 40 | 12 in [qis_rtl/](qis_rtl/), 26 at the root, 2 in `qis_rtl_v35/` |
| Elaborate only when linked against `synth_v3_bram_synth.v` | 2 | `tb_pcu_wave`, `tb_pcu_wave_fb` (the netlist is the only definition of `qtm_photonic`) |
| Fail | 27 | 11 missing `qtm_gates`, 9 missing `qtm_*` (five-domain PCU, its wrappers and the budget must-fail test), 3 stale ports, 2 syntax errors, 1 stale register-file port, 1 missing `qvc_engine` |

The per-file table is in [docs/REVIEW.md](docs/REVIEW.md).

## Synthesis notes

No synthesis was run for this review: yosys is absent from the environment and
the rules forbid installing it. What the repository contains is the record of
the synthesis runs that were made upstream:

* **16 yosys scripts** (`synth_*.ys` plus `pwm_stt_synth.ys`) for `qis_pcu_v3`,
  `pcu_domain_wrapper`, `cru_fpga_top`, the five `qtm_*` blocks, `por_sync`, BRAM
  inference and comparison runs. Eleven of them read sources that are **not in
  this export** (`qtm_photonic.v`, `qtm_thermal.v`, `qtm_electromagnetic.v`,
  `qtm_electronic.v`, `qtm_magnetic.v`, `qtm_gates.v`). The other five
  (`synth_bram.ys`, `synth_fsm_pipelined.ys`, `synth_hybrid.ys`,
  `synth_hybrid_fpga.ys`, `synth_ppc.ys`) reference only files that are present,
  but yosys is not installed here, so **none of the sixteen was re-run**.
* **7 netlists** (`synth_v3_synth.v`, `synth_v3_fix_synth.v`,
  `synth_v3_bram_synth.v`, `synth_fsm_pipelined_synth.v`, `cru_noc_synth.v`,
  `cru_noc_3d_synth.v`, `stream_synth.v`). `synth_v3_bram_synth.v` is the only
  place where the five `qtm_*` modules exist, but it *also* redefines
  `qis_pcu_v3`, so it cannot be linked together with the RTL source of the same
  name (`'qis_pcu_v3' has already been declared`, exit 2).
* **Area/timing records**: `synth_v3_stat.txt`, `synth_v3_bram_stat.txt`,
  `synth_v3_fix_stat.txt`, `synth_qtm_{e,em,m,p,th}_stat.txt`, `synth_por_stat.txt`,
  `synth_fsm_pipelined_stat.txt`, `cricket_synth_report.json`.
* **FPGA flow**: [synth_fpga.ys](synth_fpga.ys) targets `cru_fpga_top_synth`
  (`synth_xilinx -family xc7`) and uses the `*_packed.v` variants, which exist
  because the original modules expose unpacked-array ports that FPGA flows do not
  accept. Constraints: [cru_fpga_top.xdc](cru_fpga_top.xdc).

Treat all latency numbers in `qis_pkg.vh` as architecture budgets, not measured
gate delays — the package says so itself, and `qis_alu.v` was never reachable by
the yosys runs recorded here.

## Limitations

1. **The five-domain stack is not buildable from this export.** `qis_pcu_v3`
   needs `qtm_photonic`, `qtm_electromagnetic`, `qtm_thermal`, `qtm_electronic`
   and `qtm_magnetic`; only their synthesized forms survive inside
   `synth_v3_bram_synth.v`.
2. **The CRU chip stack is not buildable either.** `qtm_gates` is instantiated
   four times and defined nowhere.
3. **The "P2 SSOT" does not build.** `qis_pcu.v` says it was replaced by
   `qis_pcu_v2.v`, but `qis_pcu_v2.v` still binds 22 ports that were removed from
   `qis_regfile`/`qis_pipeline` (per-lane PSI, `pc_*`, `bc_*`), so it fails
   elaboration with exit 22. The only buildable core top uses the *deprecated*
   P1 `qis_pcu`.
4. **`python verify.py` does not test RTL.** It checks provenance hashes, Python
   compilation and README links. That is why `scripts/lint_rtl.py` and its CI job
   were added.
5. **No synthesis, no timing, no area** was produced by this review.
6. **Duplicate module names.** Ten names are declared more than once across the
   tree (variant directories, historical rebuilds, netlists). Seven survive when
   `*_synth.v` netlists are excluded. Never compile two variants together; the
   lint's curated groups are chosen so that they do not.
7. **`qis_rtl/sd_prefix_carry.v` does not compile under Icarus** (nested
   `generate`, syntax error at line 36). It is excluded from lint but is still
   referenced by the synthesis flow.
8. **Two testbenches have Verilog syntax errors** (`tb_uart_qis.v:248`,
   `tb_watt.v:80` `return` from a task) and were never runnable with this tool.
9. **Program load width.** `qis_top` exposes an 8-bit `prog_addr` (256 words)
   while `qis_pcu`'s instruction memory is 4096 words deep; loading a longer
   program needs a wider port.
10. **Task-domain numbering disagrees between files.** `qis_pkg.vh` numbers
    `DOMAIN_RENDER=0 … DOMAIN_AI=6`; `pcu_domain_wrapper.v` uses
    `0=QUANTUM … 6=SYSTEM`. `qis_pcu_v3`'s default `TASK_DOMAIN = DOMAIN_COMPUTE`
    (=1 in the package, =RENDER in the wrapper). It does not break elaboration
    because the value is only latched and exported, but the labels are not
    interchangeable.
11. **This is an archive, not a maintained project.** Provenance pins the payload,
    so an edit to a payload file breaks `python verify.py` by design, while the
    scaffold (documentation, `Makefile`, CI, lint) stays editable.

## Provenance

Extracted from the WeaveSummer monorepo at commit
`a68ec4a0ce57ee1e455592095faafa563aa9da41` on 2026-11-25. 234 files,
7,438,687 bytes. Each entry in [PROVENANCE.json](PROVENANCE.json) records the
source path, source SHA-256 and export SHA-256. `python verify.py` re-checks all
234 hashes on every run. Do not edit `PROVENANCE.json`.

The 234 pinned files are the payload. The repository scaffold — README, LICENSE,
Makefile, `verify.py`, `docs/`, the CI workflow and `scripts/lint_rtl.py` — sits
outside the pin, which is why documentation and CI can be updated without
breaking the self-check and a payload edit cannot (see
[docs/LAYOUT.md](docs/LAYOUT.md#10-provenance-boundary)).

Related material kept inside the tree:

* [qis_rtl/SEC_PACKAGE.md](qis_rtl/SEC_PACKAGE.md) — SEC instruction family notes.
* [qis_rtl_v35/README.md](qis_rtl_v35/README.md) — corrected v3.5 QEXT module and
  how to build it against the frozen `qis_rtl` tree.
* [studies/](studies/) — four Python models retained as historical context.

## License

MIT — see [LICENSE](LICENSE).
