# Review — PCU RTL & Five-Domain Fabric

A build-and-lint review of the repository as exported. Every exit code quoted
here was produced in this review session; nothing is inferred from a header
comment. Where a claim could not be tested (synthesis, GitHub Actions), it is
listed as **not verified** rather than assumed.

Contents

1. [Environment and method](#1-environment-and-method)
2. [Command log](#2-command-log)
3. [Duplicate module declarations](#3-duplicate-module-declarations)
4. [Missing source files](#4-missing-source-files)
5. [Broken testbenches](#5-broken-testbenches)
6. [RTL that Icarus cannot compile](#6-rtl-that-icarus-cannot-compile)
7. [Contract inconsistencies](#7-contract-inconsistencies)
8. [What `verify.py` does and does not cover](#8-what-verifypy-does-and-does-not-cover)
9. [Not verified](#9-not-verified)
10. [Verdict](#10-verdict)

---

## 1. Environment and method

| Item | Value |
|---|---|
| OS / shell | Windows, PowerShell 5.1 (`pwsh` host) |
| Icarus Verilog | 12.0 (devel), `s20150603-1539-g2693dd32b`, `D:\iverilog\bin\iverilog.exe` |
| Python | 3.13.5 |
| GNU Make | 4.2.1 (`mingw32-make`, used to exercise the `Makefile`) |
| yosys | **absent** — no synthesis was run |
| Network / git | not used (out of scope by instruction) |

Elaboration probe:

```bash
iverilog -g2012 -tnull -I qis_rtl -I . <source files...>
```

`-g2012` is mandatory for the CRU-family blocks (unpacked-array ports), `-tnull`
discards the output so the probe stays a pure elaboration check, and
`-I qis_rtl -I .` satisfies the include contract described in
[ARCHITECTURE.md](ARCHITECTURE.md#7-the--i-qis_rtl-include-contract).

Testbench probes were run with an automatic dependency resolver: start from the
testbench, read `Unknown module type: X` from iverilog, add the file that defines
`X` (preferring `*.v` sources over `*_synth.v` netlists), repeat. Each closure was
therefore given the best possible chance to build.

Exit codes are recorded verbatim. Icarus does not use a single fixed failure
code — the value tracks the number of diagnostics — so `exit 2` and `exit 12`
both mean "failed", with different diagnostic counts.

## 2. Command log

All commands were run from the repository root.

| # | Command | Exit | Observation |
|---:|---|---:|---|
| 1 | `python verify.py` | 0 | `ok provenance`, `ok python-compile`, `ok readme-links`, `PASS` |
| 2 | `python verify.py --skip-python` | 0 | `ok provenance`, `ok readme-links`, `PASS` |
| 3 | `iverilog -V` | 0 | `Icarus Verilog version 12.0 (devel) ...` |
| 4 | `iverilog -g2012 -tnull -I qis_rtl qis_rtl/qis_alu.v` | 0 | leaf ALU elaborates |
| 5 | `iverilog -g2012 -tnull -I qis_rtl qis_rtl/qis_decoder.v` | 0 | leaf decoder elaborates |
| 6 | `iverilog -g2012 -tnull -I qis_rtl qis_rtl/qis_wave_unit.v` | 0 | leaf wave unit elaborates |
| 7 | `iverilog -g2012 -tnull -I qis_rtl qis_rtl/sec_unit.v` | 0 | SEC unit elaborates |
| 8 | `iverilog -g2012 -tnull -I qis_rtl qis_rtl/sd_adder_ppc_ks.v` | 0 | PPC adder elaborates |
| 9 | `iverilog -g2012 -tnull -I qis_rtl moe_router.v` | 0 | MoE router elaborates |
| 10 | `iverilog -tnull -I qis_rtl cru_noc.v` | 1 | `cru_noc.v:29: error: Net data type requires SystemVerilog` |
| 11 | `iverilog -g2012 -tnull -I qis_rtl cru_noc.v` | 0 | same file passes once `-g2012` is used |
| 12 | `iverilog -g2012 -tnull -I qis_rtl qis_rtl/sd_prefix_carry.v` | 3 | `syntax error` at line 36, then `iverilog` assertion failure |
| 13 | `iverilog -g2012 -tnull -I qis_rtl qis_rtl/qis_alu.v rtl_rebuild/qis_alu.v` | 2 | `'qis_alu' has already been declared` |
| 14 | `iverilog -g2012 -tnull qis_fsm_5d_pipelined.v` (no `-I`) | 1 | `./qis_pkg_v3.vh:11: Include file qis_pkg.vh not found` |
| 15 | `iverilog -g2012 -tnull -I qis_rtl -I . <14-file qis_top closure>` | 0 | `qis_top` + `qis_pcu` + 12 core files elaborate |
| 16 | `iverilog -g2012 -tnull -I qis_rtl -I . <qis_rtl/qis_pcu_v2.v + 12 core files>` | 22 | 22 ports `raddr1`, `rdata_psi1`, `acc_ce`, `pc_clr`, `bc_out`, `rf_psi1`, … are not ports of `qis_regfile` / `qis_pipeline` |
| 17 | `iverilog -g2012 -o smoke.vvp -I qis_rtl -I . <14-file qis_top closure + qis_rtl/tb_qis.v>` then `vvp smoke.vvp` | 0 / 0 | 18 instructions, `PC=0x16`, `Halted=1`, barrier counter increments, 4 self-checks pass |
| 18 | `python scripts/lint_rtl.py` | 0 | 7/7 compile groups PASS, include contract PASS, 3 known gaps XFAIL |
| 19 | `python scripts/lint_rtl.py --sim` | 0 | lint + smoke simulation PASS |
| 20 | `python scripts/lint_rtl.py` with a deliberately broken extra group | 1 | negative test: a failing group does fail the run |
| 21 | `python scripts/lint_rtl.py` with `iverilog` hidden | 2 | negative test: missing tool is reported as exit 2 |
| 22 | `mingw32-make -f Makefile lint` | 0 | `make lint` wrapper works |
| 23 | `mingw32-make -f Makefile verify` | 0 | `make verify` wrapper works |
| 24 | YAML parse of `.github/workflows/ci.yml` | 0 | jobs `verify`, `lint`; 4 steps in `lint` |
| 25 | 69 × testbench closure elaborate (see §5) | 40 × 0 | 40 clean, 2 netlist-assisted, 27 fail |

## 3. Duplicate module declarations

Ten module names are declared more than once (169 declarations in 176 `.v`
files). Seven remain when `*_synth.v` netlists are excluded.

| Module | Declarations | Kind |
|---|---|---|
| `qis_pcu_v3` | `qis_pcu_v3.v`, `synth_v3_synth.v`, `synth_v3_fix_synth.v`, `synth_v3_bram_synth.v` | 1 RTL source + 3 netlists — **cannot be co-elaborated** |
| `qis_fsm_5d_pipelined` | `qis_fsm_5d_pipelined.v`, `qis_rtl_base/`, `qis_rtl_dbuf/`, `qis_rtl_fast/`, `synth_fsm_pipelined_synth.v` | 4 RTL variants + 1 netlist |
| `qis_alu` | `qis_rtl/qis_alu.v`, `qis_rtl_v35/qis_alu.v`, `rtl_rebuild/qis_alu.v` | 3 RTL variants |
| `qis_qext2` | `qis_rtl/qis_qext2.v`, `qis_rtl_v35/qis_qext2.v`, `qis_rtl_v35/qis_qext2_n16.v`, `qis_rtl_v35/qis_qext2_v37.v` | 4 RTL variants |
| `qis_decoder` | `qis_rtl/qis_decoder.v`, `rtl_rebuild/qis_decoder.v` | 2 RTL variants |
| `cru_noc` | `cru_noc.v`, `cru_noc_synth.v` | RTL + netlist |
| `cru_noc_3d` | `cru_noc_3d.v`, `cru_noc_3d_synth.v` | RTL + netlist |
| `tb` | `cru_noc_tb.v`, `qis_rtl/tb_wave_unit.v` | 2 testbenches |
| `tb_pcu_v3_5domain` | `tb_pcu_v3_5domain.v`, `tb_rounddriven_g4reset.v` | 2 testbenches |
| `tb_pcu_wave` | `tb_pcu_wave.v`, `tb_pcu_wave_fb.v` | 2 testbenches |

Consequences:

* Compiling `qis_rtl/qis_alu.v` with `rtl_rebuild/qis_alu.v` fails with exit 2
  (command 13). Picking the wrong variant silently changes the design.
* The `qtm_*` modules exist **only** inside `synth_v3_bram_synth.v`, but that
  file also redefines `qis_pcu_v3`, so it cannot be linked with the RTL source
  (`'qis_pcu_v3' has already been declared`, exit 2). This is the mechanism that
  blocks every five-domain testbench.
* `qis_rtl` is described in `qis_rtl_v35/README.md` as **frozen at v3.4**; the
  duplicate `qis_qext2` and `qis_alu` in `qis_rtl_v35/` are deliberate drop-in
  replacements, not accidents. The duplicates in `rtl_rebuild/`, `qis_rtl_base/`,
  `qis_rtl_dbuf/` and `qis_rtl_fast/` are historical variants with no README.

`scripts/lint_rtl.py` prints this list on every run and keeps its curated groups
free of overlaps; the duplicate scan is informational and does not fail CI.

## 4. Missing source files

| Missing module | Instantiated by | Evidence |
|---|---|---|
| `qtm_photonic` | `qis_pcu_v3.v:786`, `qis_pcu_wave.v:62`, `qis_pcu_wave_fb.v:82` | `read_verilog qtm_photonic.v` in 8 `synth_*.ys` scripts; only definition is inside `synth_v3_bram_synth.v` |
| `qtm_electromagnetic` | `qis_pcu_v3.v:822` | same |
| `qtm_thermal` | `qis_pcu_v3.v:861` | same |
| `qtm_electronic` | `qis_pcu_v3.v:905` | same |
| `qtm_magnetic` | `qis_pcu_v3.v:926` | same |
| `qtm_gates` | `cru_chip.v:239`, `cru_chip_dbg.v:157`, `cru_chip_packed.v:171`, `cru_chip_v2.v:283` | `read_verilog -sv qtm_gates.v` in `synth_fpga.ys`, `read_verilog qtm_gates.v` in `synth_n4.ys`; no definition anywhere |
| `qvc_engine` | `tb_qvc_engine.v:53` | testbench exists, DUT does not |

Direct evidence for the five-domain gap (command run with the RTL sources only):

```
$ iverilog -g2012 -tnull -I qis_rtl -I . qis_pcu_v3.v qis_rtl/qis_decoder.v \
      qis_rtl/qis_alu.v qis_rtl/sec_unit.v qis_bram_gpr.v qis_fsm_5d_pipelined.v
qis_pcu_v3.v:786: error: Unknown module type: qtm_photonic
qis_pcu_v3.v:822: error: Unknown module type: qtm_electromagnetic
qis_pcu_v3.v:861: error: Unknown module type: qtm_thermal
qis_pcu_v3.v:905: error: Unknown module type: qtm_electronic
qis_pcu_v3.v:926: error: Unknown module type: qtm_magnetic
6 error(s) during elaboration.
exit=6
```

Direct evidence for the CRU-chip gap:

```
$ iverilog -g2012 -tnull -I qis_rtl -I . cru_chip_v2.v cru_noc.v emram_ctrl_v2.v \
      stream.v cricket_v2.v barrier_ctrl_v2.v cru_tunnel.v dewdrop.v moe_router.v pn_scheduler.v
cru_chip_v2.v:283: error: Unknown module type: qtm_gates
exit=3        # 8 when the full datapath set is linked
```

For the aggregation top:

```
$ iverilog -g2012 -tnull -I qis_rtl -I . qis_domain_fabric.v <qis_pcu_v3 stack> <cru_chip_v2 stack>
7 error(s) during elaboration      # 5 qtm_* + qtm_gates + 1
exit=7
```

All three gaps — the five missing `qtm_*` sources, the missing `qtm_gates`, and the
stale `qis_pcu_v2` interface — are recorded in `scripts/lint_rtl.py` as **XFAIL
known gaps**, so a CI run stays green while each gap stays visible in the log.

## 5. Broken testbenches

69 testbench files exist. 40 elaborate cleanly, 2 elaborate only with the netlist,
27 fail. Failures are grouped by root cause; the order is the order of the probe.

| Testbench | Exit | Root cause |
|---|---:|---|
| `tb_pipeline_forwarding.v` | 12 | ports `raddr1_psi`, `rdata1_psi`, `raddr2_psi`, `rdata2_psi`, `waddr_psi`, `wdata_psi` were removed from `qis_regfile` (PSI is now a whole-array port); `rf_psi1`/`rf_psi2` no longer exist on `qis_pipeline`. This is the same stale interface that makes `qis_pcu_v2.v` unbuildable (§6.1) |
| `tb_qop_fix.v` | 2 | `cru_chip` → `qtm_gates` missing |
| `tb_cru_chip.v` | 2 | `cru_chip` → `qtm_gates` missing |
| `tb_chip.v` | 2 | `cru_chip` → `qtm_gates` missing |
| `tb_fpga.v` | 2 | `cru_chip` → `qtm_gates` missing |
| `tb_chip_focus.v` | 2 | `cru_chip` → `qtm_gates` missing |
| `tb_chip_debug.v` | 2 | `cru_chip` → `qtm_gates` missing |
| `tb_debug.v` | 2 | `cru_chip` → `qtm_gates` missing |
| `tb_full.v` | 2 | `cru_chip` → `qtm_gates` missing |
| `tb_cru_4pcu.v` | 5 | `cru_chip_packed` → `qtm_gates` missing (3 instances) |
| `tb_cru_chip_mesh.v` | 5 | `cru_chip` → `qtm_gates` missing (3 instances) |
| `tb_cru_chip_mesh_v2.v` | 5 | `cru_chip_v2` → `qtm_gates` missing (3 instances) |
| `tb_pcu_v3_5domain.v` | 2 | `qis_pcu_v3` → 5 `qtm_*` missing; resolving them via `synth_v3_bram_synth.v` then redefines `qis_pcu_v3` |
| `tb_pcu_v3_cpu.v` | 2 | same |
| `tb_pcu_v3_e2e_23inst.v` | 2 | same |
| `tb_pcu_domain_v2.v` | 2 | same |
| `tb_pcu_domain_wrapper.v` | 2 | same |
| `tb_cosim_dp.v` | 2 | same |
| `tb_rounddriven_g4reset.v` | 2 | same (and the file declares `module tb_pcu_v3_5domain`, colliding with `tb_pcu_v3_5domain.v`) |
| `tb_domain_budget_mustfail.v` | 2 | `pcu_domain_wrapper` → 7 × `qis_pcu_v3` → `qtm_*` missing |
| `qis_rtl/tb_pcu_sec.v` | 2 | same |
| `tb_uart_qis.v` | 2 | syntax error at line 248 (`malformed statement`) — never runnable |
| `tb_watt.v` | 1 | `tb_watt.v:80: error: Cannot "return" from tasks` — never runnable |
| `cru_noc_tb.v` | 6 | ports `flit_in_packed`, `flit_out_0`, `flit_out_1` … do not exist on `cru_noc` |
| `cru_noc_3d_tb.v` | 8 | port `domain_violation` does not exist on `cru_noc_3d` |
| `tb_cru_noc_3d_soc.v` | 8 | `cru_noc_3d_soc_top` connects `domain_violation` to `cru_noc_3d`, which has no such port |
| `tb_qvc_engine.v` | 2 | module `qvc_engine` is absent from the tree |

Two of the "PASS" cases are only conditionally green:

* `tb_pcu_wave.v` and `tb_pcu_wave_fb.v` elaborate **only** when
  `synth_v3_bram_synth.v` is linked in, because that netlist is the only
  definition of `qtm_photonic`. They are reported separately from the 40 clean
  testbenches in [README](../README.md#verification-status).
* `qis_rtl_v35/tb_qext2_v35.v` and `tb_v37.v` pass against the v3.5 tree
  (`qis_rtl_v35/qis_qext2.v`), not against `qis_rtl/qis_qext2.v`.

## 6. RTL that Icarus cannot compile

Two RTL sources fail elaboration, for different reasons.

### 6.1 `qis_rtl/qis_pcu_v2.v` — stale register-file interface (exit 22)

```
$ iverilog -g2012 -tnull -I qis_rtl -I . qis_rtl/qis_pcu_v2.v <12 core files>
qis_rtl/qis_pcu_v2.v:113: error: port ``raddr1'' is not a port of u_rf.
qis_rtl/qis_pcu_v2.v:113: error: port ``rdata_psi1'' is not a port of u_rf.
qis_rtl/qis_pcu_v2.v:113: error: port ``acc_ce'' is not a port of u_rf.
qis_rtl/qis_pcu_v2.v:113: error: port ``pc_clr'' is not a port of u_rf.
qis_rtl/qis_pcu_v2.v:113: error: port ``bc_out'' is not a port of u_rf.
qis_rtl/qis_pcu_v2.v:147: error: port ``rf_psi1'' is not a port of u_pipe.
22 error(s) during elaboration.
exit=22
```

`qis_pcu_v2.v` binds the pre-refactor interface generation: 18 removed
`qis_regfile` ports (per-lane `raddr1/rdata1/...`, `acc_ce/acc_inc/acc_out`,
`pc_clr/pc_ce/pc_out/pc_increment`, `bc_clr/bc_inc/bc_out`) and 4 removed
`qis_pipeline` ports (`rf_psi1/rf_psi2`, `wb_waddr_psi/wb_wdata_psi`). The register
file now exposes `raddr1_gpr`/`rdata1_gpr`/`raddr_acc`/`psi_re_out`… and the
pipeline exposes whole-array PSI ports. This matters because `qis_pcu.v` states
that `qis_pcu_v2` *replaced* it, and the file is described as the "P2 SSOT" — yet
it cannot be built. The only working multi-PCU top is the deprecated P1 path.

### 6.2 `qis_rtl/sd_prefix_carry.v` — nested generate (exit 3)

```
qis_rtl/sd_prefix_carry.v:36: syntax error
qis_rtl/sd_prefix_carry.v:40: error: invalid module item.
qis_rtl/sd_prefix_carry.v:45: syntax error
qis_rtl/sd_prefix_carry.v:48: error: invalid module item.
qis_rtl/sd_prefix_carry.v:49: error: Generate/endgenerate regions cannot nest.
qis_rtl/sd_prefix_carry.v:16: assert: ../iverilog/pform.cc:1487: failed assertion lexical_scope == cur_module
```

The cause is visible in the diagnostics: a `generate` block is opened inside a
module that is already inside a generate region, and iverilog then hits an internal
assertion. This file is a yosys input (`read_verilog sd_prefix_carry.v` in the
hybrid-radix flows) with a corresponding `sd_adder_ppc_synth.json`, but it is not
Icarus-clean. The other eight `sd_*.v` files compile (command 8 and the
`hybrid-radix` lint group).

Neither file is in a lint compile group: `qis_pcu_v2` is the third XFAIL known gap,
`sd_prefix_carry` is listed in the tool's `EXCLUDED` map.

## 7. Contract inconsistencies

| Issue | Evidence | Impact |
|---|---|---|
| Program-load port narrower than the instruction memory | `qis_top.prog_addr` is `[7:0]` (256 words); `qis_pcu.imem` is `[0:4095]` and `sram_waddr` is 16-bit, truncated to `[11:0]` | a program longer than 256 words cannot be loaded through the top |
| Task-domain numbering disagrees | `qis_pkg.vh`: `DOMAIN_RENDER=0 … DOMAIN_AI=6`; `pcu_domain_wrapper.v:164-218`: `0=QUANTUM … 6=SYSTEM` | `qis_pcu_v3`'s default `TASK_DOMAIN = DOMAIN_COMPUTE` (=1) means RENDER in wrapper terms; labels are not interchangeable |
| `qis_pcu` is marked deprecated but used by the only buildable top | `qis_pcu.v:4` says "DEPRECATED … replaced by qis_pcu_v2"; `qis_top.v:71` instantiates `qis_pcu`; `qis_pcu_v2` is instantiated nowhere **and does not elaborate** (22 stale ports, §6.1) | the "P2 SSOT" cannot be built; the deprecated P1 is the live path |
| `qis_barrier` is never instantiated | `qis_top.v:8-10` states the decision explicitly | multi-PCU stall-until-arrive is architecturally absent |
| Duplicate testbench module names | §3 | two TB pairs cannot be compiled together |
| `qis_domain_fabric` claims co-elaboration but adds no data path | header of `qis_domain_fabric.v` | it is a structural aggregation, not an integration |

None of these breaks the buildable core; the first two would matter to anyone
trying to run a real program through `qis_top`.

## 8. What `verify.py` does and does not cover

`python verify.py` (exit 0) checks exactly three things:

1. all 234 files listed in `PROVENANCE.json` exist and their SHA-256 matches
   (line endings normalised for text suffixes);
2. every `.py` file compiles;
3. every relative link in `README.md` resolves.

It does **not** compile, elaborate or simulate any Verilog. Before this review the
repository had no RTL check at all, which is why `scripts/lint_rtl.py` and an
`iverilog` CI job were added. The lint is deliberately a *curated* list: it proves
that each verified block still elaborates and it records the three known gaps,
rather than trying to elaborate the whole tree (which cannot work, §4).

## 9. Not verified

| Area | Why | What would settle it |
|---|---|---|
| Synthesis / timing / area | yosys is absent and installing it is out of scope | restore the six `qtm_*` sources and re-run `synth_qis_v3.ys` |
| GitHub Actions execution | no network, no runner | push and observe `verify` + `lint` jobs |
| Functional equivalence of RTL vs the Python golden model | the model moved to `studies/` and `golden_vectors_generator.py` is not wired into any testbench run here | run `rtl_python_cosim.py` / `studies/hw_sw_cosim.py` against a built core |
| The 5-domain physics claims (1 GHz, 1.5×, 31,856 µm²) | derived upstream from yosys runs that cannot be reproduced here | the `synth_*_stat.txt` files, once their inputs are restored |
| Testbench *pass/fail* (as opposed to elaboration) | 40 testbenches elaborate; only `tb_qis` was actually run (it self-reports PASS) | run each closure with `vvp` and collect `$display` verdicts |

## 10. Verdict

**The core is real; the integration tops are not buildable from this export.**

* The QIS 5-stage core (48 curated RTL sources across 7 compile groups)
  elaborates cleanly, and `tb_qis` runs to completion with its own self-checks
  passing — this is reproducible with `python scripts/lint_rtl.py --sim`
  (exit 0).
* The block library underneath the disabled tops — NoC, eMRAM controller, MoE
  router, tunnel, CU, wave stream, barriers, schedulers, FSM variants, UART, POR,
  hybrid-radix datapath — also elaborates (7/7 groups PASS).
* Two integration levels cannot be built: the five-domain PCU (5 missing
  `qtm_*` sources) and the CRU chip (1 missing `qtm_gates`). 27 of 69 testbenches
  fail as a direct or indirect consequence; 7 more fail for independent reasons
  (stale ports, syntax errors, an absent DUT).
* The nominal P2 successor does not build either: `qis_pcu_v2.v` binds 22 removed
  register-file/pipeline ports (§6.1), so the only working multi-PCU top is the
  one its own header calls deprecated.
* `python verify.py` passing says nothing about RTL health; that gap is now
  covered by `scripts/lint_rtl.py` and the `lint` CI job.
* Ten duplicate module names make "compile the whole tree" impossible by
  construction. This is archival structure (frozen v3.4 tree + experiments), not a
  defect to fix by deletion — but it must be documented, which is what the lint
  and this review do.

Recommended next actions, in order of value: restore or vendor the six `qtm_*`
sources (`qtm_photonic`, `qtm_electromagnetic`, `qtm_thermal`, `qtm_electronic`,
`qtm_magnetic`, `qtm_gates`); regenerate `qis_pcu_v2.v` against the current
`qis_regfile`/`qis_pipeline` interface; fix or retire the four testbenches that
reference removed ports; fix the two syntax-error testbenches; and only then
promote the three XFAIL groups out of the known-gap list.
