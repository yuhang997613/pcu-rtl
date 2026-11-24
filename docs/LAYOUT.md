# Layout — where everything lives

A map of the repository by file class, so that a change lands in the right place
and the lint keeps covering it. Counts are from the exported tree; the payload
count (234 files) is pinned by `PROVENANCE.json`, the rest is repository scaffold.

## 1. Top level

```
pcu-rtl/
├── .github/workflows/ci.yml     verify job + iverilog lint job
├── docs/                        ARCHITECTURE.md, REVIEW.md, LAYOUT.md
├── qis_rtl/                     frozen v3.4 QIS core (53 files: 31 RTL, 13 TB, 2 headers, 4 synth json, 2 mem, 1 doc)
├── qis_rtl_v35/                 corrected v3.5 QEXT drop-ins + its own testbenches
├── qis_rtl_base/                variant of qis_fsm_5d_pipelined (1 file)
├── qis_rtl_dbuf/                variant of qis_fsm_5d_pipelined (1 file)
├── qis_rtl_fast/                variant of qis_fsm_5d_pipelined (1 file)
├── rtl_rebuild/                 historical qis_alu / qis_decoder rebuild (2 files)
├── scripts/lint_rtl.py          iverilog elaboration lint (this review)
├── studies/                     4 Python models kept for context
├── *.v  (121)                   root RTL (56), testbenches (54), synth outputs/wrappers (9), scratch (2)
├── *.ys (16)                    yosys scripts
├── *.txt (10) / *.json (3 root, 8 total)   synthesis statistics and reports
├── *.vh (3)                     qis_pkg_v3.vh shim at root; 2 headers in qis_rtl/
├── cru_fpga_top.xdc             FPGA constraints (the only constraint file)
├── rtl_prog.mem                 program image for qis_rtl/rtl_driver_tb.v
├── verify.py                    provenance / python / README-link self-check
├── Makefile                     lint / sim / verify / check targets
└── PROVENANCE.json              234 source hashes (never edited)
```

## 2. File classes

| Class | Count | Pattern | Touched by lint? |
|---|---:|---|---|
| RTL sources | 96 | `*.v` minus `tb*`, `*_tb.v`, `*_synth.v`, `t2.v`, `t3.v` | yes, the curated groups |
| Testbenches | 69 | `tb*.v`, `*_tb.v`, `rtl_driver_tb.v` | no (status recorded in [REVIEW.md](REVIEW.md)) |
| Yosys netlists | 7 | `synth_v3_synth.v`, `synth_v3_fix_synth.v`, `synth_v3_bram_synth.v`, `synth_fsm_pipelined_synth.v`, `cru_noc_synth.v`, `cru_noc_3d_synth.v`, `stream_synth.v` | no — never link with RTL of the same module |
| Synth wrappers (hand-written) | 2 | `cru_chip_synth.v`, `cru_fpga_top_synth.v` | no |
| Synthesis scripts | 16 | `synth_*.ys`, `pwm_stt_synth.ys` | no |
| Headers | 3 | `qis_rtl/qis_pkg.vh`, `qis_pkg_v3.vh`, `qis_rtl/hybrid_radix_pkg.vh` | resolved by the include-contract check |
| Constraints | 1 | `cru_fpga_top.xdc` | no |
| Synthesis reports | 10 `.txt` + 8 `.json` | `synth_*stat.txt`, `cricket_synth_report.json`, `synth_fsm_pipelined.json`, `qis_rtl/*_synth.json` | no |
| Program images | 3 | `rtl_prog.mem`, `qis_rtl/rtl_prog.mem`, `qis_rtl/os_kernel_b.rtl_prog.mem` | no |
| Python | 13 | 7 root models/tools, 4 under `studies/`, `verify.py`, `scripts/lint_rtl.py` | `verify.py` compiles them all |
| Shell scripts | 3 | `qis_rtl_v35/run_v35.sh`, `run_v37.sh`, `qis_rtl/synth_sec/run.sh` | no |
| Docs | 7 `.md` | README, `docs/*`, `qis_rtl/SEC_PACKAGE.md`, `qis_rtl_v35/README*.md` | README links are checked |

## 3. Root-level RTL (56 files)

| Subsystem | Files |
|---|---|
| QIS memory/ALU leaves | `qis_bram_gpr.v`, `qis_bram_psi.v`, `qis_reg16.v`, `qis_div32_seq.v` |
| PCU v3 variants | `qis_pcu_v3.v`, `qis_pcu_wave.v`, `qis_pcu_wave_fb.v` |
| Domain fabric and FSM | `qis_domain_fabric.v`, `qis_fsm_5d_pipelined.v`, `qis_fsm_5d_wave.v`, `qis_fsm_5d_wave_q.v`, `qis_fsm_5d_wave_q24.v`, `qis_fsm_5d_wave_q24f.v`, `qis_ctrl_1dom.v`, `qis_ctrl_1dom_and2.v`, `qis_ctrl_1dom_mom.v` |
| Domain wrappers and scheduling | `pcu_domain_wrapper.v`, `pcu_domain_v2.v`, `pcu_runtime_switch.v`, `pcu_scheduler.v` |
| CRU chip tops | `cru_chip.v`, `cru_chip_v2.v`, `cru_chip_dbg.v`, `cru_chip_packed.v`, `cru_pcu_array.v`, `cru_fpga_top.v` |
| CRU blocks | `cricket.v`, `cricket_v2.v`, `barrier_ctrl.v`, `barrier_ctrl_v2.v`, `cru_tunnel.v`, `dewdrop.v`, `stream.v`, `stream_packed.v`, `cru_dict.v`, `chessboard.v`, `grove.v`, `fan.v`, `lily.v`, `ocean.v`, `prism.v`, `lantern.v`, `keystone.v`, `emram_ctrl.v`, `emram_ctrl_v2.v`, `emram_ctrl_packed.v`, `moe_router.v`, `pn_scheduler.v` |
| NoC | `cru_noc.v`, `cru_noc_3d.v`, `cru_noc_3d_soc_top.v` |
| I/O, reset, BRAM templates | `uart_rx.v`, `uart_tx.v`, `uart_qis_bridge.v`, `por_sync.v`, `bram_inference_template.v` |

`chessboard.v`, `grove.v`, `fan.v`, `lily.v`, `ocean.v`, `prism.v`, `lantern.v`,
`keystone.v` and the `qis_ctrl_1dom*` trio are **leaf experiments**: no top or
testbench instantiates them, but they are Icarus-clean and are kept as part of
the archive.

## 4. `qis_rtl/` — the frozen core (53 files)

| Kind | Files |
|---|---|
| Headers | `qis_pkg.vh` (ISA SSOT), `hybrid_radix_pkg.vh` |
| Pipeline and control | `qis_top.v`, `qis_pcu.v`, `qis_pcu_v2.v` (stale ports — does not elaborate, see [REVIEW.md](REVIEW.md#61-qis_rtlqis_pcu_v2v--stale-register-file-interface-exit-22)), `qis_pipeline.v`, `qis_regfile.v`, `qis_bp.v`, `qis_trap.v`, `qis_barrier.v` (unused) |
| Decode / execute | `qis_decoder.v`, `qis_alu.v`, `sec_unit.v`, `qis_wave_unit.v`, `qis_div32_seq.v` |
| QEXT back-end | `qext_dispatch.v`, `qext_wb_adapter.v`, `qis_qext.v`, `qis_qext2.v` |
| Hybrid radix | `sd_adder.v`, `sd_adder_hd.v`, `sd_adder_ppc.v`, `sd_adder_ppc_ks.v`, `sd_align.v`, `sd_carry_gen.v`, `sd_fixed_acc.v`, `sd_pack.v`, `sd_unpack.v`, `sd_prefix_carry.v` (fails Icarus) |
| Hybrid wrappers | `qis_hybrid_top.v`, `qis_pcu_hybrid_alu.v`, `qis_pcu_hybrid_alu_v2.v`, `qis_pcu_hybrid_alu_ppc.v` |
| Crypto | `band_crypto.v` |
| Testbenches | 12 × `tb_*.v` + `rtl_driver_tb.v` |
| Data / reports | `rtl_prog.mem`, `os_kernel_b.rtl_prog.mem`, `*_synth.json`, `synth_sec/run.sh`, `SEC_PACKAGE.md` |

`qis_rtl/` is described in `qis_rtl_v35/README.md` as **frozen at v3.4** and is
the pinned evidence base for other work. Treat changes here as API changes.

## 5. Variant trees

| Directory | Contents | Why it exists |
|---|---|---|
| `qis_rtl_v35/` | `qis_qext2.v` (corrected), `qis_qext2_n16.v`, `qis_qext2_v37.v`, `qis_alu.v`, 2 testbenches, `run_v35.sh` / `run_v37.sh`, two READMEs | corrected QOP extension without touching the frozen tree |
| `rtl_rebuild/` | `qis_alu.v`, `qis_decoder.v` | historical rebuild; no README |
| `qis_rtl_base/`, `qis_rtl_dbuf/`, `qis_rtl_fast/` | one `qis_fsm_5d_pipelined.v` each | FSM variants (baseline / double-buffer / fast); no README |

All seven variant files redeclare a module name that also exists elsewhere, so
they can never be compiled at the same time as the version they replace. The
lint treats them as alternatives: only `qis_rtl_v35/qis_qext2.v` is in a group
(`v35-qext2`), and it is compiled *instead of* `qis_rtl/qis_qext2.v`.

## 6. Testbenches

Convention: `<name>.v` at the root for a root-level DUT (`tb_<dut>.v`), and
`qis_rtl/tb_<dut>.v` for a DUT that lives in `qis_rtl/`. A testbench drives
`clk` with `always #5 clk = ~clk` (100 MHz) and uses `$display` self-checks rather
than a test framework — there is no cocotb, no UVM, no Makefile-driven regression.

Naming exceptions worth knowing:

* `cru_noc_tb.v` and `cru_noc_3d_tb.v` declare `module tb`, which collides with
  `qis_rtl/tb_wave_unit.v` (also `module tb`).
* `tb_rounddriven_g4reset.v` declares `module tb_pcu_v3_5domain`, colliding with
  `tb_pcu_v3_5domain.v`.
* `tb_pcu_wave_fb.v` declares `module tb_pcu_wave`, colliding with
  `tb_pcu_wave.v`.
* `tb2.v`, `tb3.v`, `tb4.v` are three sizes of the same `cru_decoder` smoke test.

Status per file: [REVIEW.md §5](REVIEW.md#5-broken-testbenches). Waveform dumps
(`$dumpfile`) are written to the current directory; `*.vcd` is **not** in
`.gitignore`, so run simulations from a scratch directory (the lint's `--sim`
does exactly that, inside a temporary directory).

## 7. Synthesis and constraints

```
synth_qis_v3.ys ──► synth_v3_stat.txt, synth_v3.json, synth_v3_synth.v
synth_qis_v3_fix.ys ──► synth_v3_fix_stat.txt, synth_v3_fix_synth.v
synth_qis_v3_bram.ys ──► synth_v3_bram_stat.txt, synth_v3_bram_synth.v   (contains qtm_*)
synth_fsm_pipelined.ys ──► synth_fsm_pipelined_stat.txt, .json, _synth.v
synth_qtm_em.ys ──► synth_qtm_{p,th,em,e,m}_stat.txt, synth_por_stat.txt
synth_submodules.ys, synth_pcu_domain_{v2,wrapper,compare}.ys, synth_fpga.ys,
synth_hybrid*.ys, synth_bram.ys, synth_ppc.ys, synth_n4.ys ──► no committed output
pwm_stt_synth.ys ──► (its Python driver moved to studies/pwm_stt_synth.py)
```

* The XDC file is for `cru_fpga_top`/`cru_fpga_top_synth` only; there are no SDC
  constraints and no timing sign-off artefacts.
* Every committed netlist is a **yosys output**; never edit one by hand, and never
  compile one together with the RTL module it defines.
* `synth_v3_bram_synth.v` is the only file that contains the five `qtm_*` modules,
  which is why it is more than a build artefact: it is the last surviving
  definition of half the five-domain design.

## 8. Generated vs hand-written

| Generated | Hand-written |
|---|---|
| `*_synth.v` netlists (7) | `cru_chip_synth.v`, `cru_fpga_top_synth.v` (wrappers) |
| `*_stat.txt` cell/area statistics | README / docs / `SEC_PACKAGE.md` |
| `*_synth.json` (yosys JSON) | `cru_fpga_top.xdc` |
| `synth_fsm_pipelined.json` | `*.mem` program images |
| `v_probe.csv` (waveform probe export) | `verify.py`, `scripts/lint_rtl.py`, `Makefile` |

## 9. Where new work goes

* **New RTL block.** Put leaf blocks in `qis_rtl/` if they depend only on
  `qis_pkg.vh`; put integration-level blocks at the root if they instantiate
  blocks from both trees. Keep the module name unique — check with
  `python scripts/lint_rtl.py`, whose duplicate scan prints every collision.
* **New testbench.** `tb_<module>.v` at the root (or `qis_rtl/tb_<module>.v`),
  `always #5 clk = ~clk`, self-checking `$display`, `$finish` at the end. Add the
  file to the "Testbench map" in [ARCHITECTURE.md](ARCHITECTURE.md#9-testbench-map)
  and, if it fails, to [REVIEW.md](REVIEW.md#5-broken-testbenches).
* **New header.** Only if it is genuinely new configuration; `qis_pkg.vh` is the
  SSOT and `qis_pkg_v3.vh` exists only for backward compatibility. Any new
  `include "..."` must resolve under `-I qis_rtl` or `-I .`.
* **New lint coverage.** Add the file to a group in `scripts/lint_rtl.py` (or add
  a group) and run `python scripts/lint_rtl.py` before committing. If the block
  cannot build because sources are missing, add it to `KNOWN_GAPS`, not to
  `GROUPS`.
* **New synthesis script.** Name it `synth_<target>.ys`, start with
  `read_verilog -sv qis_pkg_v3.vh`, and commit its `*_stat.txt` next to it.

## 10. Provenance boundary

`PROVENANCE.json` pins **234 payload files**. Eleven files sit outside it because
they are repository scaffold rather than extracted payload:

```
.gitattributes  .gitignore  LICENSE  Makefile  PROVENANCE.json  README.md
verify.py  docs/ARCHITECTURE.md  .github/workflows/ci.yml
docs/REVIEW.md  scripts/lint_rtl.py          <- added by this review
```

`python verify.py` therefore still passes after the documentation and CI changes,
and would fail the moment a payload file is edited. Keep it that way: documentation
and tooling outside the payload are the only editable surface.
