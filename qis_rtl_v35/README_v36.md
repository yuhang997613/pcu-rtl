# `qis_rtl_v35/qis_qext2_n16.v` — QOP v3.6: the N=16 twiddle table (FIX 4)

**One new file: `qis_qext2_n16.v`.** It is a drop-in replacement for `qis_rtl/qis_qext2.v`
(frozen v3.4) *and* for `qis_rtl_v35/qis_qext2.v` (v3.5) — the module name `qis_qext2` is
unchanged, so the frozen glue `qis_rtl/qext_dispatch.v` binds to it with no edit. Neither of
those two files is modified by this pass, and `qis_rtl/**` is byte-identical to its
pre-change state (59 of 60 files; the one exception is the non-deterministic
`qis_rtl/rtl_driver.vcd` written by the co-simulation instrument, which carries an Icarus
`$date` header and changes on every run).

```sh
D:/iverilog/bin/iverilog -g2012 -I qis_rtl -o /tmp/n16.vvp \
    papers/OOPSLA2027R1_QSL/workloads/tb_qfft_n16.v \
    qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
    qis_rtl_v35/qis_qext2_n16.v qis_rtl/qis_alu.v
D:/iverilog/bin/vvp /tmp/n16.vvp
python papers/OOPSLA2027R1_QSL/workloads/check_qfft_n16.py       # all of the below
python papers/OOPSLA2027R1_QSL/extern/qfft_three_way.py          # the three-way relation
```

## What changed, and why one construct

Exactly one construct differs from v3.5: the twiddle block (`tw_c`/`tw_s`, v3.5 lines 95-107).
FIX 1 (signed 16-lane QPHASE), FIX 2 (`sr[33:18]`) and FIX 3 (32-bit QRD metric) are carried
over verbatim, citations included. The generator that produces the file asserts that the text
before and after the replaced block is byte-identical to v3.5.

The sixteen constants are `round(2^14 cos(2*pi*m/16))` and `-round(2^14 sin(2*pi*m/16))`,
derived at 90 digits with no floating-point library in the loop. They agree value for value
with the three independent in-tree statements of them: `qslc/src/sim.rs:1076-1083` (the
compiler's own corrected arm), the mutation fixture `TRUE_16PT_COS`/`TRUE_16PT_SIN` in
`papers/OOPSLA2027R1_QSL/workloads/test_qfft_is_not_dft.py`, and
`extern/EXTERNAL_VALIDATION.json`'s `dft_question.table_contents.ideal_16pt_tw_*`.

The sign is fixed by the arms that already exist: arm 1 is `(11585, -11585)`, whose imaginary
part is negative, so the stored value is the forward `e^{-2*pi*i*m/N}`.

## Why the old table is not a DFT, measured rather than described

* The eight shipped arms are **exactly** the N=8 constants, i.e. `W_8^m = W_16^(2m)` — the
  table is laid out in 45-degree steps while the index advances in 22.5-degree steps, so each
  of those rotations is **doubled**.
* Indices 8..15 fall through to `default` = `(16384, 0)` = `1 + 0j`, i.e. **no rotation at
  all**. That is a second, independent defect.
* The resulting 16x16 operator has **rank 15** and annihilates `x[0]=1, x[8]=-1`, while
  `numpy.fft` of the same field has eight non-zero bins. Rank 8 (a genuine 8-point transform
  of the folded field) is excluded by the same measurement, so the shipped opcode was neither.

Two corrections to the record, both measured:

1. **The shipped table does not hold `W_16^m` at even `m`.** At `m = 2` it holds `(0, -16384)`
   `= -i = W_16^4`, where N=16 needs `W_16^2 = (11585, -11585)`; only `m = 0` coincides. What
   the existing arms establish is the *convention*, not the values.
2. **`qis_rtl_v35/README.md` said the QPHASE tie rule at exact 45-degree boundaries is "not
   exercised by any vector".** On the corrected 16-lane signed reading it is exercised: 8 of
   the 39 swept vectors land exactly on a boundary (180.000, 45.000 and -135.000 degrees), and
   all 8 disagree with `floor(atan2/(pi/4))` by exactly the map's `>=` convention. That README
   was not edited by this pass; the measurement is in
   `papers/OOPSLA2027R1_QSL/extern/QFFT_THREE_WAY.json`. **APPLIED** by the joint-freeze pass
   that followed: entry 4 of `qis_rtl_v35/README.md` now carries the measured **8 of 39** /
   **31 of 39** value with the field names it comes from, so this paragraph is the history of
   the claim rather than an open item.

## Measured

| measurement | value |
|---|---|
| directed testbench `workloads/tb_qfft_n16.v` vs this module | **63 checks, 0 failures** |
| the same testbench vs `qis_rtl_v35/qis_qext2.v` | 63 checks, 37 failures |
| the same testbench vs `qis_rtl/qis_qext2.v` (frozen) | 63 checks, 42 failures |
| `rank A` | 15 -> **16** |
| `\|\|A A^H/16 - I\|\|_F` | 1.3863 -> **9.4e-05** |
| executed RTL vs a transcription of this module, 1248 lanes | **1248/1248** |
| executed RTL vs `numpy.fft`, 1248 lanes | **1123/1248** exact, 1232 within 1 LSB, worst **3** LSB |
| executed RTL vs `numpy.fft.ifft`, 1248 lanes | **1236/1248** exact, all 1248 within 1 LSB |
| round trip on `re[i]=1024-7i, im[i]=3i`: forward moved / residual | 29894 L1 / **14 L1** (shipped table: 127448 / 71662) |
| the same round trip through `qslc sim --isa rev-ext` | 29894 / **14** -- identical to the LSB |

The residual decomposes by measurement, not by argument: an exact-twiddle model with the same
floor shifts and the same 16-bit lanes also returns 14 L1, so the whole of the residual is the
truncation of the two shifts; the Q1.14 rounding of the constants accounts for 0 of the round
trip and 5 L1 of the forward map; and 71648 of the shipped 71662 is structural.

## Files

| path | role |
|---|---|
| `qis_rtl_v35/qis_qext2_n16.v` | **the corrected hardware**, v3.5 + FIX 4; module name `qis_qext2` |
| `papers/OOPSLA2027R1_QSL/workloads/tb_qfft_n16.v` | directed, self-checking testbench (63 checks, three builds, one negative control and one deliberate MUST-FAIL) |
| `papers/OOPSLA2027R1_QSL/workloads/check_qfft_n16.py` | runs all of it and writes `workloads/QFFT_N16_RESULTS.json` |
| `papers/OOPSLA2027R1_QSL/extern/qfft_three_way.py` | RTL vs transcribed vs independent, per operation, over the 1143 instructions |
| `papers/OOPSLA2027R1_QSL/extern/QFFT_THREE_WAY.json` / `.md` | that measurement |
| `papers/OOPSLA2027R1_QSL/_compliance/FREEZE_AMENDMENTS_v36.json` | moved pins, with old and new digests and the reason |
