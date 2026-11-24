# Architecture — Weave RTL — QIS PCU core, 5-domain fabric & testbenches

> This document replaces the generated starter stub. Every structural claim below
> was checked against the files named; the checks that were executed, and the
> ones that were not, are recorded in [REVIEW.md](REVIEW.md).

## 1. Scope, and the two silicon tracks

The repository holds **two chip-level lineages** plus shared verification assets:

* **QIS lineage (canonical, frozen)** — `qis_rtl/` + parts of the root:
  `qis_pkg.vh` (ISA SSOT) → `qis_decoder` / `qis_alu` / `qis_regfile` /
  `qis_pipeline` → `qis_pcu` / `qis_pcu_v2` / `qis_pcu_v3` → `qis_top`
  (4 PCUs) or `pcu_domain_wrapper` (7 task domains over 7 `qis_pcu_v3`) or
  `qis_domain_fabric` (aggregation top that co-elaborates PCU, NoC and eMRAM).
* **`cru_chip` lineage (legacy / integration)** — root `cru_chip*.v`,
  `cru_pcu_array.v`, `cricket*.v`, `barrier_ctrl*.v`, `dewdrop.v`, `stream*.v`,
  `qtm_*.v`, `emram_ctrl*.v`, `cru_noc*.v`, `moe_router.v`, `pn_scheduler.v`,
  `pcu_scheduler.v`; and `quantum_rtl/cru_chip_v2.v`, `cru_chip_v3.v` which add
  the quantum communication engines (QSQL/QTX/QVC/QPROTO) behind
  `cru_engine_bus` adapters.

Around them: `testchip_16pcu/` (16-PCU 4×4 testchip), `bred_rtl/`
(reversible/checkpoint pipeline), `hybrid_radix/rtl_out/` (superdigit datapath),
`nusmv/` (formal models), and 81 testbenches.

## 2. Module hierarchy

Indentation is instantiation. `[n]` = instantiated n times.

```
qis_top                                  qis_rtl/qis_top.v
├── qis_pcu [4]                          qis_rtl/qis_pcu.v   (P1, marked DEPRECATED)
│   ├── qis_pipeline                     qis_rtl/qis_pipeline.v
│   │   ├── qis_decoder                  qis_rtl/qis_decoder.v
│   │   ├── qis_alu                      qis_rtl/qis_alu.v
│   │   ├── qis_bp                       qis_rtl/qis_bp.v
│   │   ├── qis_trap                     qis_rtl/qis_trap.v
│   │   ├── qis_wave_unit                qis_rtl/qis_wave_unit.v
│   │   ├── sec_unit                     qis_rtl/sec_unit.v
│   │   ├── qext_dispatch                qis_rtl/qext_dispatch.v
│   │   │   ├── qis_qext                 qis_rtl/qis_qext.v
│   │   │   └── qis_qext2                qis_rtl/qis_qext2.v
│   │   └── qext_wb_adapter              qis_rtl/qext_wb_adapter.v
│   └── qis_regfile                      qis_rtl/qis_regfile.v
│       (+ local imem/dmem: 4096 × 32 each, inside qis_pcu.v)
│
├── qis_pcu_v2                           qis_rtl/qis_pcu_v2.v  (P2 baseline SSOT)
└── qis_pcu_v3                           qis_pcu_v3.v          (5-domain core)
    ├── qis_decoder, qis_alu, sec_unit   (as above)
    ├── qis_bram_gpr / qis_bram_psi      qis_bram_gpr.v, qis_bram_psi.v
    ├── qis_fsm_5d_pipelined             qis_fsm_5d_pipelined.v
    └── qtm_photonic / qtm_electronic / qtm_magnetic / qtm_thermal /
        qtm_electromagnetic              qtm_*.v

pcu_domain_wrapper                       pcu_domain_wrapper.v
└── qis_pcu_v3 [7]                       (one active per TASK_DOMAIN 0..6)
    pcu_domain_v2                        pcu_domain_v2.v   (earlier 5-domain wrapper)

qis_domain_fabric                        qis_domain_fabric.v  (structural aggregation)
├── qis_pcu_v3 (+ QTM domains, decoder, ALU, BRAM, FSM_5D)
├── cru_chip_v2                          cru_chip_v2.v
├── emram_ctrl_v2                        emram_ctrl_v2.v
├── pn_scheduler                         pn_scheduler.v
└── cru_noc                              cru_noc.v

cru_chip                                 cru_chip.v          (7 pipeline states)
├── cricket_v2       cricket_v2.v        (decoder)
├── barrier_ctrl     barrier_ctrl.v
├── cru_tunnel       cru_tunnel.v
├── dewdrop          dewdrop.v           (complex CU: PASS/ADD/MUL/MAX)
├── stream           stream.v            (WCONV / WATT / WPOOL)
├── qtm_gates        qtm_gates.v
├── moe_router       moe_router.v
├── pcu_scheduler    pcu_scheduler.v
├── emram_ctrl       emram_ctrl.v
└── cru_noc          cru_noc.v           (5-port 2D mesh)

cru_pcu_array                            cru_pcu_array.v     (2×2 array; see review)
├── cru_chip_packed [4]                  cru_chip_packed.v
└── cru_noc [4]

quantum_rtl/cru_chip_v2 (v3)             quantum_rtl/cru_chip_v2.v, cru_chip_v3.v
├── base cru_chip blocks (cricket_v2, barrier_ctrl(_v2), cru_tunnel, dewdrop,
│   stream, qtm_gates, moe_router, pcu_scheduler/pn_scheduler, emram_ctrl(_v2))
└── cru_engine_bus adapters              quantum_rtl/cru_engine_bus.v
    ├── qsql_engine_bus → qsql_engine → qsql_data_encoder,
    │   qsql_amplitude_comparator, qsql_quantum_gate_unit, qsql_measure_collapse
    ├── qtx_controller_bus → qtx_controller → qtx_channel, qtx_arbiter,
    │   qtx_loadbal, qtx_protocol_selector, qtx_ecc_encoder
    ├── qvc_engine_bus → qvc_engine → qvc_commit_unit, qvc_branch_unit,
    │   qvc_merge_unit, qvc_log_fifo
    └── qproto_stack_bus → qproto_stack → qproto_l12_handler, qproto_l4_transport,
        qproto_l5_session, qproto_l67_encoder

testchip_top                             testchip_16pcu/testchip_top.v
├── testchip_pll, testchip_jtag, testchip_uart
├── testchip_pcu [16]
└── testchip_noc_mesh → testchip_router

bred_pipeline                            bred_rtl/bred_pipeline.v
├── bred_ckpt, bred_undo

qis_hybrid_top                           qis_rtl/qis_hybrid_top.v   (self-contained)
qis_pcu_hybrid_alu(.v2/_ppc)             qis_rtl/qis_pcu_hybrid_alu*.v
└── sd_adder / sd_adder_hd / sd_adder_ppc / sd_adder_ppc_ks / sd_carry_gen /
    sd_prefix_carry / sd_fix_acc / sd_pack / sd_unpack / sd_align
```

Elaboration status of these tops under Icarus 12 (details in
[REVIEW.md](REVIEW.md) § 4):

| Top | Result |
|---|---|
| `qis_top`, `qis_pipeline`, `qis_pcu`, `qis_pcu_v3`, `pcu_domain_wrapper`, `qis_domain_fabric`, `testchip_top` | elaborate, exit 0 |
| `cru_chip` (via `tb_full`), `cru_chip_v2` (root) via `qis_domain_fabric` | elaborate, exit 0 |
| `cru_pcu_array` | **fails**: `flit_in(noc_flit_in[0])` connects a vector to `cru_noc`'s unpacked `flit_in [0:4]`; Icarus aborts with `elaborate.cc:1488` assertion at `cru_pcu_array.v:137` |
| `qis_fsm_5d_pipelined` | elaborates standalone; five competing copies exist (see duplicate-module finding) |

## 3. QIS core datapath

### 3.1 Pipeline

`qis_rtl/qis_pipeline.v` implements IF → ID → EX → MA → WB with registered
boundaries named IF/ID, ID/EX, EX/MA, MA/WB. The ALU itself is **two-stage**:
EX registers its operands (`qis_alu` stage `s1`) and MA uses the combinational
`s2` result, which is why the pipeline calls the middle stage EX/MA rather than a
single execute stage.

| Stage | What happens (file section) |
|---|---|
| IF | fetch `imem[if_pc]`, plus look-ahead words `imem_rdata_nxt` / `_nxt2` for the GOLDEN WIDE variable-length family; branch prediction via BTB + 2-bit counters (`qis_pipeline.v` "IF 阶段") |
| ID | decode (`qis_decoder`), register read + forwarding muxes, hazard/stall, barrier and flush qualification ("ID 阶段") |
| EX | ALU s1: operand registers, simple ops, branch resolution, predicted-write enables ("EX 阶段: ALU Stage 1") |
| MA | ALU s2 combinational result, DMEM read/write, writeback prediction ("MA 阶段") |
| WB | select between ALU / load / JAL values, write GPR, PSI array or ACC ("WB 输出") |

Data hazards: two forwarding levels (MA→ID and WB→ID) per the file banner; the
banner's IPC figures (0.45 → 0.95) are the author's model, not re-measured here.

Barrier semantics were tightened by GOLDEN FIX D4: `out_barrier` is driven only
by a real decoded BARRIER executed in EX (`ex_is_barrier` from
`opcode == 0xF0`), not by the `alu_op == 4'hF` bubble sentinel. `qis_top`
counts all-arrived barriers, `qis_barrier.v` (multi-PCU stall-until-arrive) is
**not instantiated** — the header of `qis_top.v` records that as a scoped-out
architectural decision.

Memory: each `qis_pcu` owns a 4096×32 instruction RAM and a 4096×32 data RAM
(asynchronous read), addressed by `QIS_PC_W` = 16 bits. `qis_top` maps PCU *n*
to program space `n*0x40 .. n*0x40+0x3F` for the Python debugger contract.

### 3.2 ISA and decode contract

`qis_rtl/qis_pkg.vh` is the single source of truth (see README § ISA summary for
the family table). Two structural points matter for integrators:

* **Family = high nibble**, but two nibbles are shared: `0x9` is SCALAR *and*
  HYBRID (split by low nibble), `0xF` is SYS *and* QSYN (split by the `0xF4`
  prefix). `QSYN` instructions are 8 bytes; the IF stage advances PC by 2.
* **`alu_op` is 6 bits** (`qis_decoder` port is `[5:0]`), widened from 4 bits so
  SCALAR/POP/EMQ/HYBRID/SEC no longer alias QOP operations. Families without an
  execution unit decode to `alu_op = 4'hF` (no ALU write path, per GOLDEN FIX
  D10) plus a dedicated qualifier (`is_qext`, `is_wopx`, `is_ewop`, `is_mopx`,
  `is_sec`, `is_hybrid`).
  The GOLDEN FIX D-series comments in `qis_decoder.v` document each de-aliasing
  step and the measurement that motivated it.

Per-opcode latencies live in `qis_pkg.vh`'s `LAT_*` block and are explicitly
labelled **architecture budgets**, not measured gate delays.

### 3.3 Execution units

| Unit | File | Notes |
|---|---|---|
| ALU | `qis_alu.v` | complex/wave/matrix/quantum/scalar formulas per golden model; 64-bit ACC with `acc_clr` (ROUTE A `OP_XACC`) and weighted cross-lane reduce (`OP_WDOT`, 256-bit `b_w` operand) |
| Wavefield | `qis_wave_unit.v` | WOPX 2D ops over the 16 lanes as a 4×4 grid; EWOP elementwise ops. The file states these semantics are *defined by this module* (no pre-existing golden), and cross-checked against Python references |
| QOP extension | `qis_qext.v`, `qis_qext2.v`, `qext_dispatch.v` | dispatch is mutually exclusive by `qext_op`; `qis_rtl_v35/qis_qext2.v` is the corrected drop-in for the frozen v3.4 module |
| Security | `sec_unit.v` | 6 SEC ops with documented formulas (HMAC hash, intent mask, range filter, Kyber/Dilithium reductions, QKD QBER threshold) |
| Branch/trap | `qis_bp.v`, `qis_trap.v` | predictor and trap plumbing |
| Superdigit | `sd_*.v` | four-domain mixed-radix superdigit datapath (base 48) used by the HYBRID family models |

## 4. The 5-domain model

Three distinct "domain" concepts coexist; they are not interchangeable:

1. **Physical domains (5)** — `QTM_DOMAIN_P/E/M/Q/TH` = photonic, electronic,
   magnetic, quantum, thermal. Modelled by `qtm_photonic.v`, `qtm_electronic.v`,
   `qtm_magnetic.v`, `qtm_thermal.v`, `qtm_electromagnetic.v`, instantiated by
   `qis_pcu_v3`. Coupling links: P→E, E→M, M→Q, Q→Th, Th→M.
2. **Task domains (7)** — `DOMAIN_RENDER/COMPUTE/NETWORK/STORAGE/TRANSLATE/
   SYSTEM/AI` (0..6). `pcu_domain_wrapper` instantiates seven `qis_pcu_v3`
   cores and activates the one selected by `TASK_DOMAIN`, exposing domain-specific
   FSM depth, ALU width, eMRAM bank, NoC priority, power budget, instruction mask
   and coupling strength. `pcu_scheduler` / `pn_scheduler` provide the 0..6
   numbering and start/count outputs.
3. **Coupling modes (3)** — `COUPLING_FINE` (1 ps), `COUPLING_COARSE` (10 ps),
   `COUPLING_FASTFEEDBACK` (100 fs), selected per cycle by `coupling_mode`.

The 12-step `FSM_5D` cycle is `IDLE → P_ABSORB → P_TO_E → E_TUNNEL → E_TO_M →
M_UPDATE → M_TO_Q → Q_EVOLVE → Q_DECOHERE → TH_DISSIPATE → COUPLE → CHECKPOINT`.
`qis_fsm_5d_pipelined.v` re-cuts it as a 4+8 two-stage pipeline (Stage 1:
absorb/tunnel/VCMA/init; Stage 2: thermal measure, four transfers, couple,
checkpoint) while keeping a 12-cycle loop; the 1.5×/10.4 GHz figures in its
banner are design targets, not measurements. `nusmv/fsm_5d_model.smv` is an
independent 12-state model of the same cycle with 6 LTL properties.

## 5. Fabric: NoC, eMRAM, MoE

| Block | Interfaces | Notes |
|---|---|---|
| `cru_noc.v` | `flit_in [0:4]` unpacked, 16-bit flit | 5 ports (Local/N/S/E/W), XY routing, 2 VCs/port, credit flow control; flit = `{type[1:0], dest_x[5:0], dest_y[5:0], vc[1:0]}` |
| `cru_noc_3d.v` | 7 ports, 20-bit flit | 3D mesh variant used by `cru_noc_3d_soc_top.v`; that wrapper wires a non-existent `domain_violation` port (review finding) |
| `quantum_rtl/noc_v2_router.v` | 24-bit quantum / 16-bit classic flit | documented in `quantum_rtl/README.md` § 2 |
| `testchip_16pcu/testchip_noc.v` | 32-bit flit, 3 ports (N/S/Local) | 4×4 mesh for the testchip; border routers index outside their array and return `bx` (Icarus warnings at `testchip_noc.v:303+`) |
| `emram_ctrl.v` | 48-bit address, 64-bit data | 6 regions: QUANTUM/WAVE/TENSOR/SCHED/SYS/IO at fixed bases; 3-stage read/write/STT model |
| `emram_ctrl_v2.v` | v1-compatible + 12 new ports | 14 regions (adds QSQL/QTX/QVC/QPROTO buffers), multi-level PWM STT, write-verify-retry, 7-state FSM |
| `moe_router.v` | `psi_in[63:0]`, `entropy[7:0]`, `op_code[1:0]` | MRT top-K gating, MSP sharding, MQX precision, MCL cluster action; gate weights are a hard-coded 8×32 table initialised in `initial` |

## 6. Clock, reset and coding conventions

* **One clock, one reset.** Every synchronous block takes `clk` and an
  active-low `rst_n`; there is no clock-domain crossing inside a top. The
  testchip adds a PLL placeholder (`testchip_pll`) and a POR counter that gates
  `core_rst_n` on `ext_rst_n & pll_locked & por_done`.
* **`timescale 1ns/1ps`** is declared in every RTL file that has one; simulation
  timestamps therefore read in picoseconds (`$finish called at 143345000 (1ps)`).
* **Reset style** is mixed: `always_ff @(posedge clk or negedge rst_n)` in newer
  files (`qis_barrier.v`), `always @(posedge clk ...)` with synchronous reset in
  older ones. Both are legal Verilog-2001; a lint pass would flag the mix.
* **Interfaces are port-level, not interface-based.** Wide vector bundles are
  packed (`[16*l +: 16]` per lane) or unpacked arrays (`flit_in [0:4]`),
  which is why the two forms must not be connected blindly (see
  `cru_pcu_array` failure).
* **`default_nettype none`** is used by newer leaf modules
  (`qis_wave_unit.v`) to catch implicit nets; most older files do not set it.

## 7. Include contract (verified)

| Header | Included by | Search path needed |
|---|---:|---|
| `qis_rtl/qis_pkg.vh` (SSOT) | 21 files directly | `-I qis_rtl` |
| `qis_pkg_v3.vh` (forwarder → `qis_pkg.vh`) | 24 files | `-I .` (root) **and** `-I qis_rtl` |
| `qis_rtl/hybrid_radix_pkg.vh` (also at `hybrid_radix/rtl_out/`) | 29 files | `-I qis_rtl` or the twin directory |
| `testchip_16pcu/testchip_pkg.vh` | 6 files | `-I testchip_16pcu` |
| `bred_rtl/bred_pkg.vh` | 6 files | `-I bred_rtl` |

**Observed behaviour:** Icarus resolves `` `include "x" `` against the invocation
directory and `-I` paths — *not* against the directory of the including file.
Proof, run from the repository root:

```
$ iverilog -g2012 -tnull qis_rtl/qis_decoder.v
qis_rtl/qis_decoder.v:34: Include file qis_pkg.vh not found        # exit 1
$ iverilog -g2012 -I qis_rtl -tnull qis_rtl/qis_decoder.v
                                                                   # exit 0
```

Hence every command in the README passes `-I qis_rtl`, even for files that live
next to the header. `qis_pkg_v3.vh` is only a 12-line guard that includes
`qis_pkg.vh`, so a file including it needs both the repository root (for
`qis_pkg_v3.vh`) and `qis_rtl` (for the real header).

Header guards: all five headers use `` `ifndef ... `define ... `endif `` and can
therefore be included once per compilation unit without duplication — which is
also why multi-file compiles of *modules* (not headers) must not repeat files.

## 8. Testbench map (81 files)

| Group | Files (examples) | DUT | Status |
|---|---|---|---|
| Full chip | `tb_full.v` (800 lines) | `cru_chip` + 10 blocks | PASS=54 FAIL=0 (verified) |
| Legacy chip | `tb_chip.v`, `tb_chip_debug.v`, `tb_chip_focus.v`, `tb_fpga.v` | `cru_chip`, `cru_fpga_top` | elaborate |
| Chip arrays | `tb_cru.v`, `tb_cru_4pcu.v`, `tb_cru_chip.v`, `tb_cru_chip_mesh*.v` | `cru_chip*`, `cru_chip_packed` ×4 | mostly elaborate; none instantiates `cru_pcu_array` |
| NoC | `tb_cru_noc.v`, `tb_cru_noc_mesh.v`, `tb_cru_noc_3d_soc.v` | `cru_noc*` | `tb_cru_noc_3d_soc` **fails** (stale port) |
| QIS core | `qis_rtl/tb_qis.v`, `tb_pipeline_forwarding.v`, `tb_qop_fix.v` | `qis_top`, `qis_pipeline` | `tb_qis` passes; `tb_pipeline_forwarding` **fails** (stale RF ports) |
| Decoder/ISA | `qis_rtl/tb_qsyn_decode.v`, `tb_qsyn_v4.v`, `tb_ewop_len.v` | `qis_decoder` | elaborate |
| QOP extension | `qis_rtl/tb_qext*.v`, `qis_rtl_v35/tb_qext2_v35.v`, `tb_v37.v` | `qext_dispatch` | v3.5 directed test PASS 15/15 |
| Units | `tb_wave*.v`, `tb_watt.v`, `tb_dewdrop.v`, `tb_tunnel.v`, `tb_sec_unit.v`, `tb_band_crypto.v` | `stream`, `dewdrop`, `cru_tunnel`, `sec_unit` | `tb_watt` **fails** (`return` in task) |
| Domains | `tb_pcu_v3_5domain.v`, `tb_pcu_v3_e2e_23inst.v`, `tb_pcu_domain_v2.v`, `tb_pcu_domain_wrapper.v`, `tb_rounddriven_g4reset.v` | `qis_pcu_v3`, wrappers | elaborate (two files declare the same top name) |
| FSM_5D | `tb_fsm_pipelined.v`, `tb_wave_q*.v`, `tb_wave_sched.v` | `qis_fsm_5d_pipelined`, wave variants | elaborate |
| eMRAM / scheduling | `tb_emram_ctrl_v2.v`, `tb_pn_scheduler.v`, `tb_barrier*.v` | `emram_ctrl_v2`, `pn_scheduler` | elaborate |
| Quantum comms | `quantum_rtl/testbench_qvc_engine.v`, `testbench_qproto_*.v`, `tb_cru_chip_v3_smoke.v` | QVC/QPROTO engines, `cru_chip_v3` | engine TBs elaborate; smoke TB has a duplicate-name clash |
| Testchip | `testchip_16pcu/testchip_sim.py` | `testchip_top` | Python driver, not an Icarus TB |
| Misc | `tb2.v`, `tb3.v`, `tb4.v`, `tb_uart_qis.v`, `tb_wave_packed.v`, `bred_rtl/tb_bred*.v`, `hybrid_radix/rtl_out/tb_*.v` | various | `tb_uart_qis` **fails** (block-level declaration) |

Compile by explicit closure, e.g. the `tb_full` set in the README.

## 9. Cross-repository dependencies

`DEPENDENCIES.md` lists 13 imported Python symbols and their sibling
repositories (`weave-quantum`, `weave-neuro`, `weave-qis`, `weave-silicon`,
`weave-os`). Those are Python-side integrations; the Verilog in this repository
needs none of them.

Two **referenced-but-absent** artifacts matter for readers:

* `QIS_Full_ISA_Coq.v` — cited by `qis_pkg.vh` (SEC section) and `sec_unit.v`
  as the formal semantics source. It is not in this slice (no `qis_formal/`
  directory exists; the only formal models here are the three `nusmv/*.smv`).
* `docs/QIS_ISA_SPEC.md`, `scripts/verify_domain_reachability.py`,
  `EXTERNAL_VALIDATION.json`, `papers/...` — cited by `qis_domain_fabric.v`
  and `qis_rtl_v35/README.md`; these live in the monorepo or sibling publication
  repositories, not here.

## 10. Provenance policy and the freeze

Imported: source, specifications, tests, small fixtures, docs — 361 files with
per-file SHA-256 in `PROVENANCE.json`. Excluded by rule: build output
(`dist/`, `target/`, `outputs/`, `runs/`), datasets/weights (`.npz`, `.pt`,
`.bin`), waveform/synthesis products (`.vcd`, `.vvp`, `.gds`), logs, screenshots,
vendored toolchains (`tools/coq`, `yosys-0.33`, `third_party`), HSM material and
secrets. The monorepo remains the canonical integration tree.

`qis_rtl/**` is **frozen at v3.4** as pinned evidence for three submissions;
corrections ship beside it (`qis_rtl_v35/`), never as edits to the frozen files.
The publication files — `README.md`, `Makefile`, `docs/`, `scripts/`, `verify.py`,
`.github/` — are maintained in this repository and are not provenance-tracked.

## 11. Verification pyramid

1. **Self-check** (`python verify.py`): provenance hashes, Python syntax, README
   links. Fast, no simulator.
2. **Lint** (`python scripts/lint_rtl.py`, `make lint`): `iverilog -g2012
   -I qis_rtl -tnull` over 24 leaf modules; 1 documented XFAIL
   (`sd_prefix_carry.v`). `--strict` promotes the XFAIL, ready for the day the
   cause is fixed.
3. **Directed simulations** (`make sim-full`, `make sim-v35`): full-chip
   regression and the v3.5 QOP-extension discrimination test.
4. **Testbench elaboration sweep**: 76/81 testbenches elaborate with a resolved
   closure (method and per-file results in [REVIEW.md](REVIEW.md) § 4).
5. **Formal** (not run here): NuSMV models in `nusmv/`; **synthesis** (not run
   here): Yosys scripts listed in the README.
