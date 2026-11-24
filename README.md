# Weave RTL — PCU Core, 5-Domain Fabric & Testbenches

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

Synthesizable Verilog for the QIS PCU: 5-stage pipeline, decoder, LSU, eMRAM controller, NoC, MoE router, domain wrappers, plus testbenches, synthesis scripts and formal models.

> **中文简介**：本仓库是 WeaveSummer 全栈计算架构拆分出的「PCU Core, 5-Domain Fabric & Testbenches」子项目，
> 保留原始目录布局与导入路径，以便与同系列其它仓库并排开发。

This repository is one slice of the **WeaveSummer** research portfolio — a
full-stack compute-fabric project spanning silicon, ISA, compiler, operating
system, renderer and wave-domain AI. The monorepo remains the integration
tree; this repository is the publication unit for one coherent subsystem.

## What is in here

| Component | Files | Size |
|---|---:|---:|
| `qis_rtl` | 56 | 4020 KiB |
| `(root)` | 172 | 3096 KiB |
| `quantum_rtl` | 35 | 431 KiB |
| `hybrid_radix` | 53 | 366 KiB |
| `qis_rtl_v35` | 10 | 146 KiB |
| `testchip_16pcu` | 20 | 110 KiB |
| `bred_rtl` | 7 | 107 KiB |
| `qis_rtl_dbuf` | 1 | 27 KiB |
| `qis_rtl_fast` | 1 | 26 KiB |
| `qis_rtl_base` | 1 | 26 KiB |
| `nusmv` | 3 | 14 KiB |
| `rtl_rebuild` | 2 | 7 KiB |

- **Imported slice**: 361 files, 8.2 MiB.
- **Tests**: 23 test modules.
- **Primary language**: Verilog.

## Quick start

```bash
git clone <this-repo>
cd weave-rtl
python verify.py          # dependency-free self-check
make verify               # same, via make
```

Language-specific instructions live in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
and in the per-component README files carried over from the monorepo.

## Repository layout

The original monorepo directory names are preserved verbatim, so existing
imports (`import nostos`, `include "qis_pkg.vh"`, bare top-level module names)
keep working when the repository root is on `sys.path` / `-I`.

## Dependencies on sibling WeaveSummer repositories

This slice is complete for reading and for the checks in `verify.py`. Code
paths that integrate with other subsystems expect the sibling repositories to
be checked out **next to this one** (for example `../weave-core`). Detected
cross-repo imports:

- `qtm_adaptive_quant` → weave-quantum
- `dual_domain_bridge` → weave-neuro
- `global_pool_scheduler` → weave-neuro
- `m_theory_w2w` → weave-neuro
- `qsl_compiler` → weave-qis
- `papercrane` → weave-neuro
- `numba_gru` → weave-neuro
- `generate_full_chip_gds` → weave-silicon
- `global_qis_os_crane` → weave-os
- `global_moe_physical_router` → weave-neuro
- `tunneling_analysis` → weave-quantum
- `photonic_excitation_bridge` → weave-quantum
- `weave_summer_os` → weave-os

See [DEPENDENCIES.md](DEPENDENCIES.md) for the full matrix and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the module map.

## Provenance

Extracted from the WeaveSummer monorepo at commit `a68ec4a0ce57ee1e455592095faafa563aa9da41`
on 2026-11-24. Every file's SHA-256 and original path are recorded in
[PROVENANCE.json](PROVENANCE.json). Build output, datasets, model weights,
vendored toolchains and secrets were excluded by rule; see
`docs/ARCHITECTURE.md` § Provenance policy.

## License

MIT — see [LICENSE](LICENSE).
