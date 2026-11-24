# PCU RTL & Five-Domain Fabric

Synthesizable Verilog for the QIS PCU: pipeline, decoder, ALU, LSU, eMRAM controller, NoC, MoE router, domain wrappers, testbenches and synthesis scripts.

> One repository, one subproject. Part of a fine-grained portfolio extracted
> from the WeaveSummer monorepo (source commit `a68ec4a0ce57ee1e455592095faafa563aa9da41`).

## What is in here

| Component | Files | Size |
|---|---:|---:|
| `qis_rtl` | 56 | 4017 KiB |
| `(root)` | 163 | 3014 KiB |
| `qis_rtl_v35` | 10 | 146 KiB |
| `qis_rtl_dbuf` | 1 | 27 KiB |
| `qis_rtl_fast` | 1 | 26 KiB |
| `qis_rtl_base` | 1 | 26 KiB |
| `rtl_rebuild` | 2 | 7 KiB |

234 files, 7.1 MiB.

## Quick start

```bash
git clone https://github.com/yuhang997613/pcu-rtl.git
cd pcu-rtl
python verify.py
```

## Verification

`python verify.py` checks every file hash in `PROVENANCE.json`, compiles the
Python sources and resolves README links. CI runs the same check.

## Provenance

Extracted from the WeaveSummer monorepo at commit `a68ec4a0ce57ee1e455592095faafa563aa9da41`. Every file's
source path, source hash and export hash is recorded in `PROVENANCE.json`.

## License

MIT.
