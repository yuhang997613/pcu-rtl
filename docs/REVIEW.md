# Deep review — weave-rtl standalone readiness

Review date: 2026-11-24. Scope: `dist/github-repos/weave-rtl` only.
Reviewer ran every command below in this checkout; nothing is quoted from memory.

## 1. Method

1. Read the starter documentation, the ISA header and one module header per
   hierarchy level (list in § 2).
2. Mapped the hierarchy from actual instantiation statements, then verified the
   map by elaborating each top with Icarus (`-tnull -s <top>`).
3. Determined the include contract empirically: compile once **without** and
   once **with** `-I qis_rtl` rather than assuming the tool's search order.
4. Ran the self-check, the lint, two documented simulations, one optional
   simulation, and a 81-file testbench elaboration sweep driven by a throw-away
   dependency resolver (module→file BFS over `module` declarations and
   instantiations, preferring the testbench's own directory).
5. Censused module declarations and duplicates with `Select-String` over every
   `.v` file.

Constraints honoured: no file in `PROVENANCE.json` was modified (`python
verify.py` still reports `ok provenance`); no git operations; no network; no
synthesis; every simulation capped at 30 s wall clock (the longest, `tb_full`,
finishes in ~2 s of wall time); `iverilog` from `D:\iverilog\bin`.

## 2. Files read

Starter docs and headers: `README.md`, `DEPENDENCIES.md`, `Makefile`,
`verify.py`, `docs/ARCHITECTURE.md`, `.github/workflows/ci.yml`,
`qis_rtl/qis_pkg.vh` (428 lines, full), `qis_pkg_v3.vh`,
`quantum_rtl/README.md`, `hybrid_radix/README.md`, `qis_rtl_v35/README.md`.

RTL module headers/port lists: `qis_rtl/qis_top.v`, `qis_pipeline.v`,
`qis_decoder.v`, `qis_alu.v`, `qis_pcu.v`, `qis_regfile.v`, `qis_wave_unit.v`,
`qis_barrier.v`, `qext_dispatch.v`, `sec_unit.v`, `sd_prefix_carry.v`,
`cru_chip.v`, `cru_pcu_array.v`, `cru_noc.v`, `pcu_domain_wrapper.v`,
`qis_pcu_v3.v`, `qis_fsm_5d_pipelined.v`, `emram_ctrl.v`, `emram_ctrl_v2.v`,
`moe_router.v`, `stream.v`, `dewdrop.v`, `qis_domain_fabric.v`,
`testchip_16pcu/testchip_top.v`, `testchip_16pcu/testchip_pkg.vh`,
`quantum_rtl/cru_chip_v2.v`, `qis_rtl_v35/run_v35.sh`,
`nusmv/fsm_5d_model.smv`, `quantum_rtl/VERIFY_RESULTS.json`.

Testbenches inspected for failures: `tb_pipeline_forwarding.v`, `tb_watt.v`,
`tb_uart_qis.v`, `hybrid_radix/rtl_out/tb_perf_compare.v`, `cru_noc_3d_soc_top.v`,
`tb_cru_4pcu.v`.

## 3. Commands and observed results

All commands run from the repository root unless noted. `EXIT` is the process
exit code as reported by PowerShell/`cmd`; excerpts are verbatim.

| # | Command | EXIT | Observed excerpt |
|---|---|---:|---|
| 1 | `python verify.py` | 0 | `ok   provenance` / `ok   python-compile` / `ok   readme-links` / `PASS` |
| 2 | `iverilog -V` | 0 | `Icarus Verilog version 12.0 (devel) (s20150603-1539-g2693dd32b)` |
| 3 | `iverilog -g2012 -I qis_rtl -o tb_full.vvp -s tb_full tb_full.v` | 2 | `tb_full.v:41: error: Unknown module type: cru_chip` — **tb_full is not self-contained** |
| 4 | `iverilog … -s tb_full tb_full.v cru_chip.v cricket_v2.v barrier_ctrl.v cru_tunnel.v dewdrop.v stream.v qtm_gates.v moe_router.v pcu_scheduler.v emram_ctrl.v cru_noc.v` | 0 | (no output) |
| 5 | `vvp tb_full.vvp` | 0 | `Weave Summer tb_full 回归结果: PASS=54  FAIL=0` / `[FINAL: PASS]` / `$finish called at 143345000 (1ps)` |
| 6 | `iverilog -g2012 -I qis_rtl -o v35.vvp qis_rtl_v35/tb_qext2_v35.v qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v qis_rtl_v35/qis_qext2.v qis_rtl/qis_alu.v` | 0 | (no output) |
| 7 | `vvp v35.vvp` | 0 | `TB_QEXT2_V35_RESULT checks=15 fails=0` / `TB_QEXT2_V35_VERDICT PASS` / `$finish called at 126000 (1ps)` |
| 8 | `iverilog … -s tb_qis qis_rtl/tb_qis.v` + `qis_top/qis_pcu/qis_regfile/qis_pipeline/qis_bp/qis_trap/qis_decoder/qis_alu/qis_wave_unit/sec_unit/qext_dispatch/qext_wb_adapter/qis_qext/qis_qext2/band_crypto` | 0 | 2 warnings only: `input port barrier_cnt is coerced to inout`, `Port 14 (dbg_pc_val) expects 16 bits, got 8` |
| 9 | `vvp tb_qis.vvp` | 0 | `PC=0x16 … HLT`, `Halted=1 …`, `18 … (v1.0 …)`, `$finish called at 1215000 (1ps)` |
| 10 | `iverilog -g2012 -tnull qis_rtl/qis_decoder.v` (no `-I`) | 1 | `qis_rtl/qis_decoder.v:34: Include file qis_pkg.vh not found` |
| 11 | `iverilog -g2012 -I qis_rtl -tnull qis_rtl/qis_decoder.v` | 0 | (no output) |
| 12 | `iverilog -I qis_rtl -tnull` over each of the 31 non-testbench `qis_rtl/*.v` | mixed | 24 elaborate; failures: `qext_dispatch.v` (needs `qis_qext`), `qis_pcu.v`/`qis_pcu_v2.v` (need `qis_regfile`), `qis_pipeline.v` (needs `qis_bp`), `qis_top.v` (needs `qis_pcu`), `sd_align.v` (needs `sd_pack`), `sd_prefix_carry.v` (**syntax error**, see F3) |
| 13 | `python scripts/lint_rtl.py` | 0 | `summary: 24 PASS  1 XFAIL  0 FAIL  0 MISSING` / `RESULT: PASS (with known XFAIL)` |
| 14 | `make lint` (`C:\msys64\usr\bin\make.exe`) | 0 | same summary (Makefile wiring verified) |
| 15 | `make sim-full` | 0 | `PASS=54  FAIL=0` |
| 16 | `iverilog … -o x.vvp -s tb_full *.v` (root glob, as `tb_full.v` header suggests) | 28 | `cru_noc_3d_synth.v:23: error: 'cru_noc_3d' has already been declared in this scope` |
| 17 | module census over all 244 `.v` files | — | `259` module declarations, `226` unique names, `81` testbench files |
| 18 | duplicate-name grouping | — | `qis_fsm_5d_pipelined` in 5 files; `qis_qext2` in 4; `qis_pcu_v3` in 4 (3 are netlists); `qis_alu` in 3; `qis_decoder`, `cru_chip_v2`, `cru_noc`, `cru_noc_3d`, `sd_*` (8 names), `qtm_*` (5 names) in 2 each; testbench names `tb`, `tb_pcu_wave`, `tb_pcu_v3_5domain` each in 2 files |
| 19 | testbench elaboration sweep (resolver + `-tnull -s <top>`) | — | **76 / 81 PASS**, 5 FAIL (F2) |
| 20 | `iverilog -g2012 -I qis_rtl -tnull -s qis_pcu_v3 …` | 0 | elaborates |
| 21 | `iverilog … -s pcu_domain_wrapper …` | 0 | elaborates (7× `qis_pcu_v3`) |
| 22 | `iverilog … -s qis_domain_fabric …` | 0 | elaborates (PCU + `cru_chip_v2` + `cru_noc` + `emram_ctrl_v2` + `pn_scheduler`) |
| 23 | `iverilog … -s testchip_top testchip_16pcu/*.v` | 0 | elaborates, but `testchip_noc.v:303+ warning: returning 'bx for out of bounds array access out_s_f[-4]` |
| 24 | `iverilog … -s cru_pcu_array cru_pcu_array.v cru_chip_packed.v cru_noc.v …` | 3 | `cru_pcu_array.v:137: assert: ../iverilog/elaborate.cc:1488: failed assertion rval_net->pin_count() == prts[0]->pin_count()` |
| 25 | `iverilog … -tnull qis_rtl/sd_prefix_carry.v` | 1 | `sd_prefix_carry.v:36: syntax error` … `assert: ../iverilog/pform.cc:1487` |
| 26 | same file with the generate block renamed `bit`→`bitx` (temp copy) | 0 | elaborates → root cause confirmed |
| 27 | `iverilog … -tnull -s tb_perf_compare hybrid_radix/rtl_out/tb_perf_compare.v` | 1 | `tb_perf_compare.v:27: syntax error` / `error: invalid module item` |
| 28 | same file with `expect`→`expect_q` (temp copy) | — | parse error disappears; only `Unknown module type: qis_hybrid_top` remains |

## 4. Findings

### F1 — Duplicate module declarations (severity: high, pre-existing, frozen)

`259` module declarations resolve to `226` unique names. The duplicates that
matter for compilation:

| Module | Files |
|---|---|
| `qis_fsm_5d_pipelined` | root `qis_fsm_5d_pipelined.v`, `qis_rtl_base/`, `qis_rtl_dbuf/`, `qis_rtl_fast/`, `synth_fsm_pipelined_synth.v` |
| `qis_qext2` | `qis_rtl/qis_qext2.v`, `qis_rtl_v35/qis_qext2.v`, `qis_qext2_n16.v`, `qis_qext2_v37.v` |
| `qis_alu`, `qis_decoder` | `qis_rtl/` canonical; `rtl_rebuild/` stale copies (alu also in `qis_rtl_v35/`) |
| `qis_pcu_v3` | root RTL + 3 Yosys netlists (`synth_v3*_synth.v`) |
| `cru_chip_v2` | root `cru_chip_v2.v` vs `quantum_rtl/cru_chip_v2.v` (different contents) |
| `cru_noc`, `cru_noc_3d` | RTL + `*_synth.v` netlists |
| `sd_adder`, `sd_adder_hd`, `sd_adder_ppc`, `sd_align`, `sd_fixed_acc`, `sd_pack`, `sd_unpack`, `qis_hybrid_top`, `qis_pcu_hybrid_alu` | `qis_rtl/` vs `hybrid_radix/rtl_out/` (same names, different directories) |
| `qtm_photonic/electronic/magnetic/thermal/electromagnetic` | root RTL + `synth_v3_bram_synth.v` |
| `tb`, `tb_pcu_wave`, `tb_pcu_v3_5domain` | two testbench files each |

Impact: any directory-level glob compile fails (`EXIT 28`, command 16); module
binding depends on which copy is passed first; the `qis_rtl_base/dbuf/fast`
variants of the FSM are silently interchangeable at elaboration time.
This is inherent to the frozen publication tree — the README documents
"compile by explicit closure", and the lint/testbench closures do exactly that.

### F2 — Five testbenches do not elaborate (severity: high, pre-existing)

| File | Error | Root cause |
|---|---|---|
| `hybrid_radix/rtl_out/tb_perf_compare.v` | `:27: syntax error`, `invalid module item` | `reg [95:0] expect [0:9];` — `expect` is a SystemVerilog keyword. Renaming it makes the file parse (command 28) |
| `tb_cru_noc_3d_soc.v` | `cru_noc_3d_soc_top.v:79: port 'domain_violation' is not a port of u_rt` | `cru_noc_3d.v` only has an internal `domain_violation_flag` (exposed on `debug[7]`); the wrapper was never updated |
| `tb_pipeline_forwarding.v` | `:78: port 'raddr1_psi' is not a port of u_rf` | `qis_regfile` lost the per-`rd` PSI ports in GOLDEN D6-ALIGN (now a 512-bit full-array interface); the TB predates it |
| `tb_uart_qis.v` | `:248: syntax error` / `malformed statement` | `reg [7:0] data [0:0];` declared inside a `begin/end` block after statements; Icarus does not accept block-item declarations |
| `tb_watt.v` | `:80: error: Cannot "return" from tasks` | `return;` used inside a `task`; Icarus rejects it |

None of these five is a regression introduced by this review — all are frozen
files. They are documented so a reader does not treat "81 testbenches" as
"81 working testbenches".

### F3 — `qis_rtl/sd_prefix_carry.v` does not compile (severity: medium)

`iverilog -g2012 -I qis_rtl -tnull qis_rtl/sd_prefix_carry.v` → `syntax error`
at line 36 plus an Icarus internal assertion (`pform.cc:1487`). The named
generate block is `begin : bit`; `bit` is a SystemVerilog reserved keyword.
Renaming the block in a temp copy makes the file elaborate (command 26).
Nothing instantiates `sd_prefix_carry` — `sd_carry_gen.v:30-33` says the net is
inlined and the file is "kept as the standalone [reference]" — so the defect is
latent, not load-bearing. `scripts/lint_rtl.py` runs it as a documented XFAIL.

### F4 — `tb_full` is not self-contained, and its header instruction is wrong
(severity: medium)

`tb_full.v` instantiates `cru_chip`; compiling it alone gives `Unknown module
type: cru_chip` (command 3). Its header says `iverilog -o tb_full *.v`; because
the root directory mixes RTL with Yosys netlists, that glob dies on duplicate
declarations (command 16). The exact 12-file closure is now in the README and
in `make sim-full`, both verified.

### F5 — `cru_pcu_array` is an unbuildable, untested top (severity: low)

`cru_pcu_array.v:137` connects `.flit_in(noc_flit_in[0])` (a 16-bit vector) to
`cru_noc`'s unpacked `flit_in [0:4]` port. Icarus aborts on the pin-count
mismatch (command 24). No testbench instantiates `cru_pcu_array`:
`tb_cru_4pcu.v` builds the 2×2 array inline from four `cru_chip_packed`
instances, so the array top has never been exercised.

### F6 — Testchip NoC indexes outside its arrays at the mesh border (severity: low)

`testchip_top` elaborates, but `testchip_noc.v:303+` warns
`returning 'bx for out of bounds array access out_s_f[-4]` for north/south/east
edge routers. Behavioural only (unknown values on unconnected border ports for
this 3-port testchip), but it means a border-node simulation sees `x` on those
nets.

### F7 — Documentation drift inside the ISA header (severity: low)

* Banner: "82 instructions across 17 functional families"; the list it gives has
  **18** names, and the file defines **18** `FAMILY_*` macros.
* The file defines **76** `OP_*` byte opcodes (all distinct, including the
  `0xF4` v4 prefix that is explicitly *not* an instruction) plus **10**
  `QSYN_*` sub-opcodes. The 82 figure is prose arithmetic (72 v3.4 + 10 QSYN)
  and is not mechanically reproducible from the defines.
* `LAT_*` values are labelled architecture budgets in the file itself; the
  `LAT_XACC`/`LAT_WDOT` comments additionally note that Yosys cannot reach
  `qis_alu.v` because of a non-constant loop bound.

None of this changes decoding, but a reader quoting "82/17" from the banner will
be off by the defines.

### F8 — Referenced artifacts are outside this repository (severity: info)

`qis_pkg.vh` and `sec_unit.v` cite `QIS_Full_ISA_Coq.v` (24 theorems) as the
formal semantics source; `qis_domain_fabric.v` cites
`scripts/verify_domain_reachability.py`; `qis_rtl_v35/README.md` cites
`docs/QIS_ISA_SPEC.md`, `EXTERNAL_VALIDATION.json` and `papers/…`. **There is no
`qis_formal/` directory**: the formal models in this slice are the three
`nusmv/*.smv` files. A standalone reader cannot check the Coq/spec claims from
here.

### F9 — The canonical 4-PCU top runs the deprecated P1 PCU (severity: info)

`qis_top.v` instantiates `qis_pcu`, whose own header marks it
`⚠️ DEPRECATED (2026-08-09)` in favour of `qis_pcu_v2`/`qis_pcu_v3`. The
`tb_qis` integration test therefore exercises the P1 core (32-instruction /
4K-imem version), not the P2 SSOT. Also per that header, `qis_barrier.v`
(multi-PCU stall-until-arrive) is not instantiated; `qis_top` does its own
all-arrived counting. Both facts are stated in the file; they are repeated here
because they decide what a green `tb_qis` actually proves.

### F10 — Include resolution depends on the invocation directory (severity: info)

Icarus does not search relative to the including file: `qis_rtl/qis_decoder.v`
fails without `-I qis_rtl` even though `qis_pkg.vh` sits in the same directory
(commands 10/11). Every documented command therefore carries `-I qis_rtl`. This
also means an IDE or build system that runs from another directory will fail
unless it passes the same flag.

## 5. Standalone readiness verdict

**Ready to publish and to reproduce the core results; not ready to be treated as
a buildable chip product.** Concretely:

| Dimension | Verdict | Basis |
|---|---|---|
| Documentation | **Ready** | README + ARCHITECTURE rewritten from the files; 76/81 TB status, include contract and duplicate-module hazard documented |
| Self-check | **Passing** | `python verify.py` → `PASS` (provenance untouched) |
| Lint | **Passing with 1 documented XFAIL** | 24 PASS / 1 XFAIL via script **and** `make lint` |
| Core simulation | **Passing** | `tb_full` PASS=54 FAIL=0; v3.5 directed test 15/15; `tb_qis` reaches HLT |
| Testbench estate | **Mostly working** | 76/81 elaborate; 5 frozen failures (F2) |
| RTL cleanliness | **Debt acknowledged** | 25 duplicate module names, one non-compiling leaf, one unbuildable array top (F1/F3/F5) |
| Synthesis | **Not verifiable here** | yosys absent; netlists are historical artifacts |
| Formal | **Not verifiable here** | only `nusmv/*.smv`; Coq/spec artifacts absent (F8) |

Minimal work that would move the verdict from "publishable" to "product-grade",
in order: (1) fix or delete the five broken testbenches; (2) rename the `bit`
generate block in `sd_prefix_carry.v` (one line, turns the XFAIL green);
(3) move historical `qis_rtl_base|dbuf|fast` and Yosys netlists behind a
`legacy/` prefix so directory globs stop colliding; (4) repair or remove
`cru_pcu_array`'s flit wiring and give it a testbench; (5) re-run the Yosys
scripts on a host that has yosys and replace the historical area numbers.

## 6. What this review did not verify

* Synthesis, timing, area, power — no yosys, no synthesis run.
* NuSMV properties — no NuSMV binary used.
* Python-side integration paths (`hybrid_radix/*.py`, `hw_sw_cosim.py`,
  `testchip_sim.py`) — only `verify.py` compiles them.
* Behaviour of the 76 elaborating testbenches beyond the four that were actually
  simulated (`tb_full`, `tb_qext2_v35`, `tb_qis`, plus the compile-only matrix).
  Elaboration is not a pass: a testbench can compile and still assert nothing.
* The five failing testbenches were not repaired (frozen files), only diagnosed
  in temporary copies outside the repository.
