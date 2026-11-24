# Weave RTL — QIS PCU core, 5-domain fabric & testbenches

[![CI](https://github.com/yuhang997613/weave-rtl/actions/workflows/ci.yml/badge.svg)](https://github.com/yuhang997613/weave-rtl/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

> Part of the **WeaveSummer** research portfolio — [all repositories](https://github.com/yuhang997613?tab=repositories).


Synthesizable Verilog for the WeaveSummer compute fabric: a QIS-1 instruction-set
processor (PCU) with a 5-stage pipeline, a wavefield/matrix/quantum ALU, a
5-domain (photonic/electronic/magnetic/quantum/thermal) coupling FSM, 2D-mesh
NoC routers, an eMRAM controller, a MoE router, domain wrappers, a 16-PCU
testchip, and the testbenches, formal models and Yosys scripts that go with them.

> **中文简介**：本仓库是 WeaveSummer 全栈计算架构拆分出的「PCU Core, 5-Domain
> Fabric & Testbenches」子项目，保留原始目录布局与导入路径，以便与同系列其它
> 仓库并排开发。`qis_rtl/qis_pkg.vh` 是 ISA 的单一真实来源 (SSOT)。

This repository is one slice of the **WeaveSummer** research portfolio. The
monorepo remains the integration tree; this repository is the publication unit
for one coherent subsystem. A deep review of what actually elaborates and
simulates — including the defects found while checking — is in
[docs/REVIEW.md](docs/REVIEW.md).

## What the hardware is

| Block | Where | What it does |
|---|---|---|
| QIS PCU | `qis_rtl/qis_top.v`, `qis_rtl/qis_pcu.v` | 4 PCUs + barrier counting; per-PCU instruction/data SRAM, register file, pipeline |
| 5-stage pipeline | `qis_rtl/qis_pipeline.v` | IF/ID/EX/MA/WB, 2-level forwarding (MA→ID, WB→ID), BTB + 2-bit branch predictor, barrier/flush control |
| Decoder | `qis_rtl/qis_decoder.v` | Full QIS-1 v4.0 decode: family, `alu_op`, latency, LSU/branch/PSI/ACC qualifiers, v4 QSYN prefix |
| ALU | `qis_rtl/qis_alu.v` | 2-stage (s1 register, s2 combinational) complex/wave/matrix/quantum/scalar arithmetic; 64-bit accumulator |
| Register file | `qis_rtl/qis_regfile.v` | GPR 16×32, PSI 16 lanes × (re16, im16) = 512 b, ACC 64, bypass port |
| Wavefield unit | `qis_rtl/qis_wave_unit.v` | Executes WOPX 2D ops (WCONV2D/WPOOL2D/WNORM2D/WMIX) and EWOP (EWADD/EWMUL/EWSUM) |
| QOP extension | `qis_rtl/qis_qext.v`, `qis_qext2.v`, `qext_dispatch.v` | QLOAD/QFFT/QIFFT/QSIN/QCOS/QEXP/QENERGY/QPHASE/QRD/QRN |
| Security unit | `qis_rtl/sec_unit.v` | SEC 6: HMAC / intent / filter / Kyber KEM / Dilithium sign / QKD detect |
| 5-domain core | `qis_pcu_v3.v`, `qtm_*.v` | PCU v3 + QTM photon/electron/magnet/thermal models and 12-step FSM_5D |
| Domain wrappers | `pcu_domain_wrapper.v`, `pcu_domain_v2.v`, `qis_domain_fabric.v` | 7-task-domain specialisation over 7 `qis_pcu_v3` instances; aggregation top that co-elaborates PCU + NoC + eMRAM |
| NoC | `cru_noc.v`, `cru_noc_3d.v`, `quantum_rtl/noc_v2_router.v` | 5-port 2D mesh, XY routing, 2 VCs/port, credit flow control, 16 b flit; 3D and 24 b quantum-flit variants |
| eMRAM controller | `emram_ctrl.v`, `emram_ctrl_v2.v` | 48 b address → 6 (v1) / 14 (v2) regions, STT write model, tiered arbitration |
| MoE router | `moe_router.v` | MRT top-K gating, MSP entropy sharding, MQX precision switch, MCL cluster split/merge |
| Legacy chip top | `cru_chip.v`, `cru_chip_v2.v`, `cru_pcu_array.v` | 7-stage `cru_chip` (+ 11-stage v2); 2×2 PCU array with per-node routers |
| Quantum comms | `quantum_rtl/` | QSQL / QTX / QVC / QPROTO engines behind `cru_engine_bus` adapters, `cru_chip_v2/v3` |
| Testchip | `testchip_16pcu/` | 16 PCUs on a 4×4 mesh with JTAG, UART, PLL placeholder and POR |

## ISA summary (`qis_rtl/qis_pkg.vh`)

`qis_pkg.vh` is the RTL single source of truth. It defines:

* **Register widths** — `QIS_GPR_W` 32, `QIS_PSI_W` 16 per lane, `QIS_ACC_W` 64,
  `QIS_PC_W` 16, `QIS_BC_W` 8, `QIS_PCU_N` 4.
* **76 `OP_*` opcode byte defines** (all distinct), **18 `FAMILY_*` defines**, and
  **10 `QSYN_*` sub-opcodes** reached through the `0xF4` prefix (8-byte, `PC+2`).
  The banner describes "82 instructions across 17 functional families"; that
  arithmetic is prose — the defines are the machine-readable contract (see
  [docs/REVIEW.md](docs/REVIEW.md) § Findings, documentation drift).
* **5-domain / coupling constants** — `QTM_DOMAIN_{P,E,M,Q,TH}`, the 12
  `FSM_5D_*` states, 3 coupling modes, 3 photonic wavelengths, 7 task domains.
* **A latency table** (`LAT_*`) that the decoder uses; the file itself labels
  these "architecture budgets, to be back-filled after synthesis", not measured
  gate delays.

| High nibble | Family | Examples |
|---|---|---|
| `0x0` | QOP quantum / wavefield | `QQ` `QLOAD` `QFFT` `QWT` `QENERGY` `QRD` |
| `0x1` | WOP wave operators | `WCONV` `WSHIFT` `WATT` `WPOOL` `WNORM` |
| `0x2` | MOP matrix | `MSP` `MRT` `MAC` `MMA` |
| `0x3` | TOP tunnelling | `TTC` `TTM` `TTQ` |
| `0x4` / `0x5` | POP photonic / EMQ electromagnetic | `POP_POE` `EMQ_RABI` |
| `0x6` / `0x7` | BRH branch / LSU load-store | `BEQ` `JMP` `LD` `ST` |
| `0x8` | GOLDEN WIDE variable length | `OP_GWIDE` `OP_GWIDE3` (`0x82` XACC, `0x86` WDOT) |
| `0x9` | SCALAR + HYBRID (shared nibble) | `PASS` `ADD` `MUL` `MAX`, `HADD` `HMUL` `HPACK` |
| `0xA` / `0xB` | SEC A / SEC B | `SEC_HMAC` … `PQC_KEM` `QKD_DETECT` |
| `0xC` / `0xD` / `0xE` | WOPX / EWOP / MOPX | `WCONV2D` `EWSUM` `MQX` |
| `0xF` | SYS + QSYN (shared, `0xF4` prefix) | `BARRIER` `HLT`, `QMEASZ_B` `QEPR_ALLOC` |

## Repository layout

| Directory | Files | Role |
|---|---:|---|
| `qis_rtl/` | 56 | **Canonical QIS core** — pipeline, decoder, ALU, RF, LSU, wavefield, SEC, QOP, adders, headers, testbenches. Frozen at v3.4. |
| `(root)` | 172 | Legacy chip (`cru_chip*`), QTM domain models, NoC, eMRAM, MoE, schedulers, domain wrappers, full-chip testbenches, Yosys scripts and netlists |
| `quantum_rtl/` | 35 | Quantum communication engines (QSQL/QTX/QVC/QPROTO) and `cru_chip_v2/v3` |
| `hybrid_radix/` | 53 | Four-domain mixed-radix Python models + `rtl_out/` superdigit datapath (`sd_*.v`) |
| `qis_rtl_v35/` | 10 | Corrected v3.5 `qis_qext2` — drop-in for the frozen v3.4 module, plus directed test |
| `testchip_16pcu/` | 20 | 16-PCU testchip RTL, package header, synthesis script, Python sim driver |
| `bred_rtl/` | 7 | Reversible/undo pipeline (`bred_pipeline`, `bred_ckpt`, `bred_undo`) |
| `qis_rtl_base/`, `qis_rtl_dbuf/`, `qis_rtl_fast/`, `rtl_rebuild/` | 1/1/1/2 | Historical variants kept for provenance — **duplicate module names**, see limitations |
| `nusmv/` | 3 | NuSMV formal models (FSM_5D, pipeline, Bennett clock) |
| `docs/` | 2 | [ARCHITECTURE.md](docs/ARCHITECTURE.md), [REVIEW.md](docs/REVIEW.md) |

## Quick start

No third-party Python packages. Verilog work needs Icarus Verilog 12
(`iverilog -V` → `Icarus Verilog version 12.0`); this review host used
`D:\iverilog\bin\iverilog.exe`.

```sh
python verify.py                # provenance + Python syntax + README links
python scripts/lint_rtl.py      # iverilog leaf-module lint
make lint                       # same, through make (make is optional)
```

### Simulation 1 — full-chip regression (`tb_full`) — **verified**

`tb_full.v` is *not* self-contained: it instantiates `cru_chip`, which pulls in
ten more blocks. The closure below is the exact one this review compiled and ran.

```sh
mkdir -p build
iverilog -g2012 -I qis_rtl -o build/tb_full.vvp -s tb_full \
    tb_full.v cru_chip.v cricket_v2.v barrier_ctrl.v cru_tunnel.v dewdrop.v \
    stream.v qtm_gates.v moe_router.v pcu_scheduler.v emram_ctrl.v cru_noc.v
vvp build/tb_full.vvp
```

Observed: compile exit 0; run exits 0 and prints
`Weave Summer tb_full 回归结果: PASS=54  FAIL=0` /
`[FINAL: PASS]`, `$finish called at 143345000 (1ps)`.
`make sim-full` runs the same two commands.

> Do **not** follow the header comment inside `tb_full.v` literally
> (`iverilog -o tb_full *.v`): a root-level `*.v` glob also picks up the Yosys
> netlists `cru_noc_synth.v`, `synth_v3_synth.v`, … and dies with
> `'cru_noc' has already been declared in this scope` (exit 28).

### Simulation 2 — directed QOP-extension test (`qis_rtl_v35`) — **verified**

```sh
iverilog -g2012 -I qis_rtl -o build/v35.vvp \
    qis_rtl_v35/tb_qext2_v35.v qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
    qis_rtl_v35/qis_qext2.v qis_rtl/qis_alu.v
vvp build/v35.vvp
```

Observed: compile exit 0; run exits 0 with
`TB_QEXT2_V35_RESULT checks=15 fails=0` / `TB_QEXT2_V35_VERDICT PASS`.
`make sim-v35` runs the same commands.

### Optional — core integration testbench

```sh
iverilog -g2012 -I qis_rtl -o build/tb_qis.vvp -s tb_qis \
    qis_rtl/tb_qis.v qis_rtl/qis_top.v qis_rtl/qis_pcu.v qis_rtl/qis_regfile.v \
    qis_rtl/qis_pipeline.v qis_rtl/qis_bp.v qis_rtl/qis_trap.v \
    qis_rtl/qis_decoder.v qis_rtl/qis_alu.v qis_rtl/qis_wave_unit.v \
    qis_rtl/sec_unit.v qis_rtl/qext_dispatch.v qis_rtl/qext_wb_adapter.v \
    qis_rtl/qis_qext.v qis_rtl/qis_qext2.v qis_rtl/band_crypto.v
vvp build/tb_qis.vvp
```

Observed: compile exit 0 (two width warnings), run exits 0, `18` instructions
execute and the core reaches `PC=0x16` HLT, `$finish called at 1215000 (1ps)`.
Chinese strings in the log come out mojibake — a source-encoding artefact, not a
test failure.

## Verification status

Only what was executed here is listed as verified.

| Claim | Check | Result |
|---|---|---|
| Repository self-check | `python verify.py` | `PASS`, exit 0 (provenance, python-compile, readme-links) |
| Leaf-module lint | `python scripts/lint_rtl.py` | 24 PASS, 1 XFAIL, 0 FAIL, exit 0 |
| Make wiring | `make lint` | same summary, exit 0 |
| Full-chip regression | sim 1 above | `PASS=54 FAIL=0`, exit 0 |
| v3.5 QOP extension | sim 2 above | `checks=15 fails=0`, `VERDICT PASS`, exit 0 |
| Core integration | optional sim | exit 0, HLT reached |
| Testbench elaboration sweep | `iverilog -g2012 -tnull -s <top>` per TB | **76 / 81 elaborate**; 5 fail (see below) |
| Synthesis | Yosys | **not run** — yosys is not installed on the review host |

## Synthesis notes (not run in this review)

Yosys scripts are checked in (17 in total), e.g. `synth_qis_v3.ys`,
`synth_qis_v3_bram.ys`, `synth_qis_v3_fix.ys`, `synth_fsm_pipelined.ys`,
`synth_submodules.ys`, `synth_pcu_domain_wrapper.ys`, `synth_hybrid.ys`,
`synth_qtm_em.ys`, `pwm_stt_synth.ys`, `testchip_16pcu/testchip_synth.ys`.
Artifacts from earlier runs are present (`synth_v3_synth.v`,
`synth_v3_bram_synth.v`, `synth_fsm_pipelined_synth.v`, `*_stat.txt`,
`*_synth.json`) but were **not regenerated here** — yosys is not installed, and
this review did not run synthesis. Treat the area/timing numbers in
`*_stat.txt` and in module banners as historical claims, not re-verified ones.
`qis_rtl/qis_pkg.vh` also records that `qis_alu.v` has a non-constant loop bound
that blocks Yosys, so the QIS ALU is currently outside the synthesised subset.

## Known limitations

1. **Duplicate module declarations.** 25 module names are declared in more than
   one file; 259 declarations resolve to 226 unique modules. The important ones:
   `qis_fsm_5d_pipelined` ×5, `qis_qext2` ×4 (frozen + three v3.5/v3.7/n16
   variants), `qis_alu` ×3, `qis_decoder` ×2, `cru_chip_v2` ×2,
   `cru_noc`/`cru_noc_3d` ×2 each (RTL + Yosys netlist), the `sd_*` and
   `qis_hybrid_top` twins under `hybrid_radix/rtl_out/`, and the testbench names
   `tb`, `tb_pcu_wave`, `tb_pcu_v3_5domain` which each appear in two files.
   Consequence: compile by explicit file list, never by directory glob.
2. **Five testbenches do not elaborate** (details in
   [docs/REVIEW.md](docs/REVIEW.md)): `hybrid_radix/rtl_out/tb_perf_compare.v`,
   `tb_cru_noc_3d_soc.v`, `tb_pipeline_forwarding.v`, `tb_uart_qis.v`,
   `tb_watt.v`.
3. **`qis_rtl/sd_prefix_carry.v` does not compile under Icarus 12** — its named
   generate block `begin : bit` uses an SV reserved keyword. Reported as XFAIL by
   the lint, never silently skipped; `--strict` turns it into a failure.
4. **Frozen tree.** `qis_rtl/**` is frozen at v3.4 (see
   [qis_rtl_v35/README.md](qis_rtl_v35/README.md)); corrected hardware lives
   beside it in `qis_rtl_v35/` rather than as an edit.
5. **No `qis_formal/` directory.** The formal models in this slice are the three
   NuSMV files in `nusmv/`. `qis_pkg.vh` and `sec_unit.v` cite
   `QIS_Full_ISA_Coq.v` and `docs/QIS_ISA_SPEC.md`, which are **not** part of
   this repository.
6. **Comment encoding.** Many files carry Chinese comments that decode as
   mojibake (UTF-8 bytes written over GBK text). Harmless to tools, noisy when
   reading logs.

## Include contract

Every RTL file that needs the ISA does `` `include "qis_pkg.vh" `` (21 files
directly) or includes the forwarder `qis_pkg_v3.vh` (24 files), which resolves to
the same header. Include search is **relative to the invocation directory /
`-I`**, not to the including file, so `-I qis_rtl` is mandatory even for files
that sit next to the header:

```sh
iverilog -g2012 -tnull qis_rtl/qis_decoder.v          # error: Include file qis_pkg.vh not found
iverilog -g2012 -I qis_rtl -tnull qis_rtl/qis_decoder.v   # ok
```

Other headers: `qis_rtl/hybrid_radix_pkg.vh` (29 includers),
`testchip_16pcu/testchip_pkg.vh` (6), `bred_rtl/bred_pkg.vh` (6). Full detail in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Dependencies on sibling WeaveSummer repositories

This slice is complete for the checks above. Integration code paths expect
sibling checkouts next to this repository; the detected cross-repo imports are
listed in [DEPENDENCIES.md](DEPENDENCIES.md) (13 entries, e.g. `qsl_compiler` →
weave-qis, `tunneling_analysis` → weave-quantum, `weave_summer_os` → weave-os).

## Provenance

Extracted from the WeaveSummer monorepo at commit
`a68ec4a0ce57ee1e455592095faafa563aa9da41` on 2026-11-24. SHA-256 and original
path for each of the 361 imported files are recorded in
[PROVENANCE.json](PROVENANCE.json); the publication files (`README.md`,
`Makefile`, `docs/`, `scripts/`, `verify.py`, `.github/`) are maintained here and
are not provenance-tracked. Build output, datasets, model weights, vendored
toolchains and secrets were excluded by rule; see
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) § Provenance policy.

## License

MIT — see [LICENSE](LICENSE).