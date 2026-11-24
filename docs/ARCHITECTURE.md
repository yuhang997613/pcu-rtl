# Architecture — PCU RTL & Five-Domain Fabric

This document describes what the RTL actually does, at the level of detail needed
to read a waveform or add a module. It is derived from the sources in this
repository, not from external specifications. Where a claim comes from a header
comment rather than from verified behaviour, that is stated.

Contents

1. [Two execution stacks](#1-two-execution-stacks)
2. [ISA and the package file](#2-isa-and-the-package-file)
3. [The QIS five-stage pipeline](#3-the-qis-five-stage-pipeline)
4. [The five-domain model](#4-the-five-domain-model)
5. [The CRU chip datapath](#5-the-cru-chip-datapath)
6. [Clocks and resets](#6-clocks-and-resets)
7. [The `-I qis_rtl` include contract](#7-the--i-qis_rtl-include-contract)
8. [Memory and interface data model](#8-memory-and-interface-data-model)
9. [Testbench map](#9-testbench-map)
10. [Where the design stops](#10-where-the-design-stops)

---

## 1. Two execution stacks

The tree contains **two different execution engines**, and confusing them is the
fastest way to misread the repository.

| | QIS core | Five-domain PCU | CRU chip |
|---|---|---|---|
| Top | `qis_top` → 4 × `qis_pcu` | `qis_pcu_v3` (one per domain) | `cru_chip` / `cru_chip_v2` |
| Engine | `qis_pipeline`, 5 stages, pipelined | 9-state micro-sequencer inside `qis_pcu_v3` | 6 sequential stages ST0–ST5 |
| Instruction memory | `qis_pcu.imem` 4096 × 32 | `qis_pcu_v3.iram` 64 × 32 | host prefix port + `direct_inst_*` |
| Data memory | `qis_pcu.dmem` 4096 × 32 | `qis_pcu_v3.dmem` 64 × 32 | eMRAM via `emram_ctrl` |
| Throughput | 1 instr/cycle, 2-level forwarding | 1 instr per ~7–9 cycles | 1 instr per ≥6 cycles (sequential by design) |
| Builds here | yes | no (5 `qtm_*` sources missing) | no (`qtm_gates` missing) |

The QIS core is the classical control plane. The five-domain PCU is the
domain-coupled machine. The CRU chip is the integration level that wires a
decoder, tunnel, compute units, router, scheduler and memory controller into one
sequential datapath — its header states explicitly that it is *not* pipelined:
"同一时刻仅处理一条指令，完成全部阶段后才开始下一条" ("one instruction at a
time; the next starts only after every stage finishes").

Note on the P1/P2 lineage: `qis_pcu.v` is marked deprecated in favour of
`qis_pcu_v2.v`, but `qis_pcu_v2.v` still binds the pre-refactor per-lane PSI and
`pc_*`/`bc_*` register-file ports, so it does not elaborate (22 errors, exit 22).
The only buildable multi-PCU top is therefore `qis_top`, built on the deprecated
P1 `qis_pcu`.

## 2. ISA and the package file

[qis_rtl/qis_pkg.vh](../qis_rtl/qis_pkg.vh) is the single source of truth (SSOT)
for the instruction set: 82 opcodes across 17 declared functional families, plus
the 5 domain interfaces, the latency table, the FSM_5D encoding and the
SEC/PQC/QKD parameters.

Encoding rules:

* **High nibble = family, low nibble = operation.** `4'h0` QOP, `4'h1` WOP,
  `4'h2` MOP, `4'h3` TOP, `4'h4` POP, `4'h5` EMQ, `4'h6` BRH, `4'h7` LSU,
  `4'h8` GOLDEN WIDE, `4'h9` SCALAR/HYBRID, `4'hA`/`4'hB` SEC_A/SEC_B,
  `4'hC` WOPX, `4'hD` EWOP, `4'hE` MOPX, `4'hF` SYS/QSYN.
* **Two families share a nibble on purpose.** SCALAR and HYBRID both live in
  `0x9x` and are separated by the low nibble; QSYN shares `0xF` with SYS and is
  gated by the `0xF4` prefix.
* **Variable length.** `0x80` (GOLDEN WIDE PHASE3) is a 2-word instruction whose
  second word is payload; `0x81` (PHASE4) declares a payload length in `K=[11:8]`
  and folds up to 15 words over multiple cycles (`wide_busy` / `wide_cnt` in
  `qis_pipeline`). The QSYN page enters through `0xF4` as an 8-byte
  `[0xF4][qsyn_op][rs][rd][imm32]` instruction; `0xF4` itself is a prefix, not an
  instruction.
* **Explicit aliasing.** `OP_LD` is `0x70` and `OP_ST` is `0x74`; the decoder's
  `no_alu_wb` flag exists so that `OP_ST` (whose `alu_op` aliases QFT) cannot
  write the ALU result into a GPR.

`LAT_*` defines are **architecture budgets**, not measured delays. The package
says so ("架构预算值, 待综合/实测回填") and the same comment block records that
yosys could not reach `qis_alu.v` because of a non-constant loop bound.

[qis_pkg_v3.vh](../qis_pkg_v3.vh) at the repository root is a 12-line backward
compatibility shim: it defines `QIS_PKG_V3_VH` and includes `qis_pkg.vh`. All
older files include `qis_pkg_v3.vh`; the SSOT is unchanged.

## 3. The QIS five-stage pipeline

`qis_pipeline` (`qis_rtl/qis_pipeline.v`, ~1,030 lines) implements IF / ID / EX /
MA / WB with explicit stage registers.

| Stage | Registers | What happens |
|---|---|---|
| IF | `if_pc_reg` | PC drives `imem`, plus two look-ahead words `imem_rdata_nxt`, `imem_rdata_nxt2` and a dynamic payload port `imem_pay` for variable-length instructions |
| ID | `id_opcode_reg`, `id_rd/rs1/rs2_reg`, `id_imm_reg`, `id_pc_snap`, `id_was_predicted_reg` | decode, register-file read, hazard detection, forwarding muxes (MA→ID and WB→ID) |
| EX | `ex_*` (opcode, alu_op 6-bit, operands, flags, `ex_pc_snap`) | ALU stage 1: operand capture, branch decision, barrier/HLT/SEC/LSU flags. Multi-cycle units (wave ops, wide payload folding) hold the stage through `wave_cnt` / `wide_busy` |
| MA | `ma_*`, `ma_lsu_addr`, `ma_lsu_wdata` | ALU stage 2 result, LSU address/data, branch target commit |
| WB | `wb_*`, `wb_is_load`, `wb_mem_rdata`, `wb_is_jal_r`, `wb_pc_snap_r` | single writeback point into `qis_regfile`; load data and JAL return address are muxed here |

Supporting blocks inside the pipeline:

* `qis_bp` — branch predictor: 64-entry BTB, 64-entry 2-bit saturating BHT
  (`BTB_ENTRIES`, `BHT_ENTRIES` parameters). The pipeline header quotes a
  2-cycle penalty without prediction (IPC ≈ 0.7) and ≈ 0.2 cycles at 90 %
  accuracy (IPC ≈ 0.92); those are budget figures, not measurements.
* `qis_trap` — trap detection for `irq_noc` / `irq_timer`, exposed as
  `trap_active`.
* `qis_decoder` — 8-bit opcode → `alu_op` (6-bit since v3.4), `uses_psi`,
  `uses_acc`, `is_branch`, `is_load`, `is_store`, `is_sec`, `is_gwide`,
  `no_alu_wb`. This is where the "47 vs 45 opcodes" discrepancy was closed by
  adding `OP_GWIDE`/`OP_GWIDE3` to the package.
* `qis_alu` — the arithmetic body: complex Q8.8 arithmetic over 16 PSI lanes,
  64-bit accumulator, scalar ALU, SEC one-shots, HYBRID hooks.
* `sec_unit` — the six SEC instructions (`SEC_HMAC`, `SEC_INTENT`,
  `SEC_FILTER`, `PQC_KEM`, `PQC_SIGN`, `QKD_DETECT`), one shot in EX, producing
  `attack_status[5:0]` and `defense_action[2:0]`.
* `qext_dispatch` → `qis_qext` (frozen v3.4) or `qis_qext2` (extended), plus
  `qext_wb_adapter` — the QOP extension back-end; `qis_rtl_v35/qis_qext2.v` is a
  corrected drop-in replacement for `qis_rtl/qis_qext2.v`.
* `qis_wave_unit` — standalone wave operator unit (WCONV/WATT/WPOOL style),
  elaborated by `qis_rtl/tb_wave_unit.v`.

Barrier semantics (GOLDEN FIX D4): `out_barrier` is asserted only by a decoded
`BARRIER` executing in EX, not by a flush bubble. `qis_top` counts
all-arrived events into an 8-bit `global_bc`, freezes the counter after halt and
exports it as `barrier_cnt`. `qis_barrier.v` (stall-until-arrive controller) is
**not instantiated** — the header records that as a deliberate scope decision.

Reset release is synchronised inside the pipeline (GOLDEN FIX D11):
`rst_n_sync1`/`rst_n_sync2` form a 2-flop synchroniser so every stage samples the
same release edge and the first instruction cannot be fetched twice.

## 4. The five-domain model

### 4.1 Physical domains

| Domain | Constant | Module | Modelled physics (per header) |
|---|---|---|---|
| Photonic | `QTM_DOMAIN_P` = 0 | `qtm_photonic` | Ge photodetector, 3 wavelengths (850/1310/1550 nm), photon flux, e-h pair generation, coherent flag, 168 µm² |
| Electronic | `QTM_DOMAIN_E` = 1 | `qtm_electronic` | TIA input pair, bias, read current, tunnelling current, gate leakage, EM factor |
| Magnetic | `QTM_DOMAIN_M` = 2 | `qtm_magnetic` | LLG state `mx/my/mz`, `h_eff`, `omega_rabi`, spin torque, switching probability, HK temperature factor |
| Quantum | `QTM_DOMAIN_Q` = 3 | inside `FSM_5D` | `T1`, `T2`, Rabi rotation, decoherence step, mid-circuit measurement (`QSYN_QMEASZ_B`) |
| Thermal | `QTM_DOMAIN_TH` = 4 | `qtm_thermal` | optical/Joule/quench heating, microchannel cooling, trip-high/trip-critical alarms, feedback into the magnetic HK factor |

`qtm_electromagnetic` is a separate block that owns the Rabi drive and pulse
shaping; `qtm_gates` (a gate matrix) belongs to the CRU chip, not to this set.

### 4.2 The 12-step FSM_5D

`qis_fsm_5d_pipelined` splits the 12 states into a 4-step stage F0 and an 8-step
stage F1 so each always-block sees at most 8 transitions:

```
F0 (4): P_ABSORB -> E_TUNNEL -> M_VCMA -> Q_INIT
F1 (8): TH_MEASURE -> P_TO_E -> E_TO_M -> M_TO_Q -> Q_TO_TH
        -> TH_TO_P -> COUPLE -> CHECKPOINT
```

The 12 states are encoded in the package (`FSM_5D_IDLE` … `FSM_5D_CHECKPOINT`).
The F1 stage runs the 5-domain ring and the 10 directed couplings; the header
quotes 48 ps for F0, 96 ps for F1, 12 cycles total for a 12-step loop and a
1.5× frequency claim. Those are **budget/estimate figures**, and the module
carries the synthesis timing in comments only.

Coupling modes (`COUPLING_*`): FINE (1 ps step), COARSE (10 ps), FASTFEEDBACK
(100 fs).

### 4.3 The five-domain PCU and its wrapper

`qis_pcu_v3` is a 9-state micro-sequencer:

```
CPU_IDLE -> CPU_FETCH -> CPU_DECODE -> CPU_READ -> [CPU_READ2] -> CPU_EXEC
          -> CPU_WAIT -> CPU_WRITEBACK -> CPU_HALTED
```

`CPU_READ2` exists because the GPR is a synchronous-read BRAM (`qis_bram_gpr`).
The core owns `iram`/`dmem` of 64 × 32 bits, instantiates `qis_decoder`,
`qis_alu`, `sec_unit`, `qis_fsm_5d_pipelined`, the five `qtm_*` blocks and one
5-port NoC interface. Its local NoC word carries
`{8'd0, fsm_5d_state, fsm_5d_step, task_domain_reg, pcu_id[3:0]}` — 23
significant bits in a 24-bit field — so a neighbour can see the domain state of
the sender.

`pcu_domain_wrapper` instantiates **seven** `qis_pcu_v3` (one per task domain) and
gates `pcu_active` with a one-hot select. `pcu_domain_v2` is a single
domain-parameterised variant. `qis_domain_fabric` is an aggregation top that puts
`qis_pcu_v3` and `cru_chip_v2` side by side and feeds both from one instruction
stream; its header is explicit that it is a *structural* aggregation and adds no
new cross-domain datapaths.

> **Naming inconsistency to be aware of.** `qis_pkg.vh` defines
> `DOMAIN_RENDER=0, COMPUTE=1, NETWORK=2, STORAGE=3, TRANSLATE=4, SYSTEM=5, AI=6`,
> while `pcu_domain_wrapper.v` labels the same 3-bit field
> `0=QUANTUM … 6=SYSTEM`. `qis_pcu_v3`'s default `TASK_DOMAIN = DOMAIN_COMPUTE`
> is therefore `1` = RENDER in wrapper terms. Elaboration is unaffected because
> the value is only latched and exported; the human-readable labels are not
> interchangeable.

## 5. The CRU chip datapath

`cru_chip` (`cru_chip.v`) and `cru_chip_v2` are six-stage sequential datapaths.
The stage names come from the file header:

| Stage | Action | Blocks involved |
|---|---|---|
| ST0 DECODE | QIS 2-bit prefix decode | `cricket_v2` |
| ST1 BARRIER | wave entropy drive, adaptive precision | `barrier_ctrl` / `barrier_ctrl_v2` |
| ST2 TUNNEL | quantum ↔ classical conversion | `cru_tunnel` (TTC/TMR/TQC, 3 pipeline levels) |
| ST3 COMPUTE | CU arithmetic + wave transforms + quantum gates | `dewdrop` (PASS/ADD/MUL/MAX complex), `stream` (WCONV/WATT/WPOOL), `qtm_gates` |
| ST4 SCHEDULE | MoE routing + PCU allocation | `moe_router` (MRT/MSP/MQX/MCL), `pcu_scheduler` / `pn_scheduler` (7-way WTA) |
| ST5 WRITEBACK | eMRAM write-back, optional NoC injection | `emram_ctrl(_v2)`, `cru_noc` |

Instruction families take different paths through those stages (QOP goes through
the CU and the wave unit, MOP through the MoE router and scheduler, TOP through
the tunnel), which is why the chip is sequential rather than pipelined.

Scaled variants: `cru_chip_packed` / `emram_ctrl_packed` / `stream_packed` use
packed ports so an FPGA flow can consume them; `cru_pcu_array` is a 2 × 2 mesh of
`cru_chip_packed` with four `cru_noc` routers; `cru_fpga_top` adds the UART host
bridge.

## 6. Clocks and resets

* **One clock.** Every buildable top uses a single `clk`. There is no CDC, no
  clock divider and no PLL in the datapath. `lantern.v` defines a `pll_simple`
  model but neither it nor the `qis_ctrl_1dom*` blocks are instantiated by any
  top or testbench.
* **Clock period.** Testbenches drive `always #5 clk = ~clk`, i.e. 100 MHz, which
  matches the UART defaults (`CLK_FREQ = 100_000_000`, `BAUD_RATE = 115_200`).
* **Reset polarity and style.** Active-low `rst_n`. The tree mixes asynchronous
  assert (`always @(posedge clk or negedge rst_n)`, 131 blocks) with synchronous
  resets (2,484 `always @(posedge clk)` blocks); the async-reset blocks are the
  state machines and pipeline registers.
* **Reset release.** `qis_pipeline` adds a local 2-flop release synchroniser
  (`rst_n_sync1/2`, GOLDEN FIX D11) because an asynchronous release landing near
  a clock edge caused the first instruction to be fetched twice in bench #20/%10
  (repro402). `por_sync` is the standalone, parameterisable power-on-reset
  synchroniser (1 async + up to 4 sync stages, `por_stable` after 3).

## 7. The `-I qis_rtl` include contract

Three headers exist:

| Header | Contents | Resolution |
|---|---|---|
| `qis_rtl/qis_pkg.vh` | the ISA SSOT (82 opcodes, latencies, domains, FSM, SEC params) | lives in `qis_rtl/` |
| `qis_pkg_v3.vh` (root) | 12-line shim: `include "qis_pkg.vh"` | root file, but pulls `qis_pkg.vh` from `qis_rtl/` |
| `qis_rtl/hybrid_radix_pkg.vh` | HYBRID radix constants (`HR_BASE=48`, field offsets) | lives in `qis_rtl/` |

Consequences, all verified:

* **Every root-level compile needs `-I qis_rtl`.** Four root modules include
  `"qis_pkg.vh"` directly (`qis_pcu_v3.v`, `qis_bram_gpr.v`, `qis_bram_psi.v`,
  `qis_domain_fabric.v`) and every root module that includes
  `"qis_pkg_v3.vh"` transitively needs it too.
* **Omitting it fails loudly.** `iverilog -g2012 -tnull qis_fsm_5d_pipelined.v`
  gives `./qis_pkg_v3.vh:11: Include file qis_pkg.vh not found` and exit 1.
* **`-I .` matters for the variant trees.** `rtl_rebuild/*.v` include
  `"qis_pkg_v3.vh"`, which only exists at the root; `scripts/lint_rtl.py` always
  passes both `-I qis_rtl` and `-I .`.
* **`-g2012` is required.** `cru_noc.v`, `cru_noc_3d.v`, `emram_ctrl.v`,
  `stream.v`, `pcu_scheduler.v`, `cricket_v2.v` and others declare unpacked-array
  ports (`input [15:0] flit_in [0:4]`), which plain Verilog-2005 rejects with
  `Net data type requires SystemVerilog`.
* **Include guards** are `QIS_PKG_VH`, `QIS_PKG_V3_VH` and
  `HYBRID_RADIX_PKG_VH`; including both `qis_pkg_v3.vh` and `qis_pkg.vh` is safe
  but redundant.

## 8. Memory and interface data model

| Resource | Size | Notes |
|---|---|---|
| `qis_pcu.imem` | 4096 × 32 | written through `sram_we`/`sram_waddr`; read combinationally at `pc_out[11:0]`, plus `+1`, `+2` and `+pay_off` ports for variable-length instructions |
| `qis_pcu.dmem` | 4096 × 32 | asynchronous read, synchronous write, addressed by `dmem_addr[11:0]` |
| `qis_pcu_v3.iram` / `dmem` | 64 × 32 each | 6-bit `sram_waddr`, zeroed in an initial block for simulation |
| `qis_regfile` | 16 × 32 GPR, 16 × 16 PSI re + 16 × 16 PSI im, 64-bit ACC | PSI is dumped as a 512-bit array, not per-lane addresses |
| `qis_bram_gpr` | 2R1W BRAM GPR | synchronous read, hence `CPU_READ2` in `qis_pcu_v3` |
| eMRAM (v1) | 3 regions | base addresses `0x000000` QUANTUM, `0x2AAAAB` WAVE, `0x555555` TENSOR |
| eMRAM (v2) | 6 regions | adds SCHED `0x800000`, SYS `0xAAAAAB`, IO `0xD55555`; 8 ports, 48-bit address, 64-bit data, per-pulse energy accounting |
| `cru_noc` flit | 16-bit | `[15:14]` type (head/body/tail/head-tail), `[13:8]` dest_x, `[7:2]` dest_y, `[1:0]` VC; 5 ports (local/N/S/E/W), 2 VCs, XY routing, credit-based flow control |
| `qis_pcu_v3` NoC flit | 24-bit | local port carries domain state + PCU id (section 4.3) |
| UART | 8N1 @ 115 200 baud | `uart_rx` / `uart_tx`, `CLK_FREQ` parameter must match the clock |

## 9. Testbench map

69 testbench files. The "status" column is what `iverilog -g2012 -tnull` with an
auto-resolved dependency closure produced in this review; the exact command and
exit code per failure is in [docs/REVIEW.md](REVIEW.md).

| DUT | Testbenches | Status |
|---|---|---|
| `qis_top` / `qis_pcu` | `qis_rtl/tb_qis.v`, `qis_rtl/rtl_driver_tb.v` | PASS (used as the lint smoke test) |
| `qis_pipeline` | `tb_pipeline_forwarding.v` | FAIL — ports `raddr1_psi`, `rdata1_psi`, `rf_psi1` no longer exist |
| `qis_decoder` | `qis_rtl/tb_qsyn_decode.v`, `tb_qsyn_v4.v`, `tb_ewop_len.v` | PASS |
| `qext_dispatch` / `qis_qext` / `qis_qext2` | `qis_rtl/tb_qext.v`, `tb_qext2.v`, `tb_qext_pipe.v`, `tb_qext_wb.v` | PASS |
| `qis_wave_unit` | `qis_rtl/tb_wave_unit.v` | PASS |
| `sec_unit` / `band_crypto` | `qis_rtl/tb_sec_unit.v`, `tb_band_crypto.v` | PASS |
| `qis_fsm_5d_pipelined` | `tb_fsm_pipelined.v`, `tb_cosim_ctrl.v` | PASS |
| `qis_fsm_5d_wave_q*` | `tb_wave_q.v`, `tb_wave_q24.v`, `tb_wave_q24f.v`, `tb_wave_sched.v` | PASS |
| `qis_pcu_v3` | `tb_pcu_v3_5domain.v`, `tb_pcu_v3_cpu.v`, `tb_pcu_v3_e2e_23inst.v`, `tb_cosim_dp.v`, `tb_rounddriven_g4reset.v`, `tb_domain_budget_mustfail.v`, `qis_rtl/tb_pcu_sec.v` | FAIL — five `qtm_*` modules missing |
| `pcu_domain_v2` / `pcu_domain_wrapper` | `tb_pcu_domain_v2.v`, `tb_pcu_domain_wrapper.v` | FAIL — same |
| `qis_pcu_wave` / `_fb` | `tb_pcu_wave.v`, `tb_pcu_wave_fb.v` | PASS only when `synth_v3_bram_synth.v` is linked (it is the only `qtm_photonic`) |
| `cru_chip` family | `tb_cru_chip.v`, `tb_chip.v`, `tb_chip_focus.v`, `tb_chip_debug.v`, `tb_full.v`, `tb_debug.v`, `tb_qop_fix.v`, `tb_cru_chip_mesh.v`, `tb_cru_chip_mesh_v2.v`, `tb_cru_4pcu.v`, `tb_fpga.v` | FAIL — `qtm_gates` missing |
| `cru_noc` | `tb_cru_noc.v`, `tb_cru_noc_mesh.v` | PASS |
| `cru_noc` / `cru_noc_3d` (stale) | `cru_noc_tb.v`, `cru_noc_3d_tb.v`, `tb_cru_noc_3d_soc.v` | FAIL — ports `flit_in_packed`, `flit_out_*`, `domain_violation` do not exist |
| `emram_ctrl_v2` | `tb_emram_ctrl_v2.v` | PASS |
| `pn_scheduler` | `tb_pn_scheduler.v` | PASS |
| `cru_tunnel` / `dewdrop` | `tb_tunnel.v`, `tb_dewdrop.v` | PASS |
| `stream` / `stream_packed` | `tb_wave.v`, `tb_wave_packed.v` | PASS; `tb_watt.v` FAIL (syntax, `return` in task at line 80) |
| `barrier_ctrl(_v2)` | `tb_barrier.v`, `tb_barrier_ctrl_v2.v` | PASS |
| `cricket_v2` | `tb_cricket_v2.v`, `tb_cricket_v2_debug.v`, `tb_cru.v` | PASS |
| `cru_decoder` (`cru_dict.v`) | `tb2.v`, `tb3.v`, `tb4.v` | PASS |
| `qis_bram_gpr` / `qis_bram_psi` | `tb_bram_inference.v` | PASS |
| UART bridge | `tb_uart_qis.v` | FAIL — syntax error at line 248 |
| `qvc_engine` | `tb_qvc_engine.v` | FAIL — module `qvc_engine` is absent from the tree |
| v3.5 QEXT | `qis_rtl_v35/tb_qext2_v35.v`, `tb_v37.v` | PASS |
| isolation stubs | `tb_em_iso.v`, `tb_mag_iso.v`, `tb_th_iso.v` | PASS (self-contained, no DUT beyond a stub) |

## 10. Where the design stops

Two source sets are missing, and both are one level above the verified blocks:

1. **`qtm_*` (five files).** `qis_pcu_v3` instantiates `qtm_photonic`,
   `qtm_electromagnetic`, `qtm_thermal`, `qtm_electronic`, `qtm_magnetic`. The
   only surviving definitions are inside `synth_v3_bram_synth.v`, a 608 KB yosys
   output that also redefines `qis_pcu_v3`. Fourteen of the sixteen
   `synth_*.ys` scripts `read_verilog` these five files.
2. **`qtm_gates.v`.** Instantiated by `cru_chip`, `cru_chip_v2`, `cru_chip_dbg`
   and `cru_chip_packed`, defined nowhere, and a `read_verilog` input of
   `synth_fpga.ys` and `synth_n4.ys`.

Everything below those two boundaries — the QIS core, the hybrid-radix datapath,
the CRU building blocks, the FSM variants, the UART/NoC/eMRAM blocks — is RTL
complete and is linted by `scripts/lint_rtl.py` on every CI run.
