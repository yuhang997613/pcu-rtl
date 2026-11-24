# `qis_rtl_v35/` — corrected QIS-1 QOP extension (v3.5)

**One file in this directory is corrected hardware: `qis_qext2.v`.** It is a drop-in
replacement for `qis_rtl/qis_qext2.v` — the module name is unchanged, so the frozen glue
`qis_rtl/qext_dispatch.v` binds to it with no edit. Everything else it needs is the frozen
tree, reused unmodified.

`qis_rtl/**` is **FROZEN at v3.4** and is the pinned evidence base for three other
submissions (papers A and B at OOPSLA, the Bennett paper at PLDI). Nothing here modifies it.
This directory exists precisely so the corrected hardware can exist *without* touching it.

## Build and simulate

```sh
# corrected (v3.5)
D:/iverilog/bin/iverilog -g2012 -I qis_rtl -o qis_rtl_v35/v35.vvp \
    qis_rtl_v35/tb_qext2_v35.v qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
    qis_rtl_v35/qis_qext2.v qis_rtl/qis_alu.v
D:/iverilog/bin/vvp qis_rtl_v35/v35.vvp

# frozen (v3.4), same testbench — the tests must DISCRIMINATE
D:/iverilog/bin/iverilog -g2012 -I qis_rtl -o qis_rtl_v35/frozen.vvp \
    qis_rtl_v35/tb_qext2_v35.v qis_rtl/qext_dispatch.v qis_rtl/qis_qext.v \
    qis_rtl/qis_qext2.v qis_rtl/qis_alu.v
D:/iverilog/bin/vvp qis_rtl_v35/frozen.vvp
```

Measured:

| build | directed checks | verdict |
|---|---|---|
| `qis_rtl_v35/qis_qext2.v` | 15 / 15 pass | `TB_QEXT2_V35_VERDICT PASS` |
| `qis_rtl/qis_qext2.v` (frozen) | 12 of 15 fail | `TB_QEXT2_V35_VERDICT FAIL` |

Off-by-design: the three checks that pass on the frozen module are the *negative controls* —
`QIFFT lane1` is a positive-valued lane, and `QPHASE octant 0`/`octant 1` are the only two
octants v3.4 can reach. A testbench whose every check failed on the frozen module would not
show that the fix is narrow.

The full 1143-instruction matrix for this hardware is measured by
`papers/OOPSLA2027R1_QSL/extern/run_external_validation.py` under `QSL_RTL_VARIANT=v35`,
which writes `extern/EXTERNAL_VALIDATION_v35.json` and never touches the frozen artifact.

## The arbitration, and what actually decides it

The specification is **silent** on all three operations. `docs/QIS_ISA_SPEC.md` §2.1 defines
the QOP family as exactly four instructions (QQ/QFT/QWT/QENT) and its 45-entry table contains
none of `qload/qfft/qifft/qsin/qcos/qexp/qenergy/qphase/qrd/qrn`. The frozen artifact already
concedes this — `EXTERNAL_VALIDATION.json` `.not_validated[1]` says the tree "does not list the
v3.4 QOP extension at all". `qis_rtl/qis_pkg.vh` is the *encoding* SSOT (it defines the
opcodes) but says nothing about these semantics. So the spec cannot settle any of the three,
and neither implementation can be its own judge.

What does speak is **the module's own banner**, `qis_rtl/qis_qext2.v:1-8`. It is the closest
thing to a specification these operations have: it declares the field layout, the fixed-point
format, and one line of contract per opcode. In all three cases the as-coded hardware
contradicts that banner, and in two of the three the contradiction is *provable from the code
alone* without any reference model:

| defect | the banner says | what the code does | provable from code alone? |
|---|---|---|---|
| `qifft` | `:2` 16-bit Q1.14 lanes | `:86-87` selects `sr[29:18]`, 12 bits, zero-extended into `[0,4095]` — a Q1.14 lane whose bit 15 is always 0 and whose bit 14 is always 0 | yes: IEEE 1800-2017 §11.8.2 makes a part-select of a signed vector unsigned |
| `qphase` | `:7` the octant code (3 bits ⇒ 8 values) of the FIELD vector sum; `:2` Q1.14 lanes | `:29-30` `$signed({16'd0, lane})` has bit 31 = 0, so both sums are non-negative, the guards at `:122` are always true, `:123-125` are dead code, and only {0,1} is emitted | yes: dead code, and 6 of the 8 declared outputs are unreachable |
| `qrd` | `:8` "keep the lane with the largest \|re\|+\|im\|" | `:27` `reg [15:0] best_val, v` — the largest metric the field can express is 65536, which wraps to 0 and is never selected | yes: the wrap makes the argmax select a strictly smaller metric |

In every case the two software models (`qslc/src/sim.rs`, `papers/OOPSLA2027R1_QSL/indep/isa_ref.py`)
already implement the banner-conforming reading, and the hardware is the odd side out. That is
the whole of the 39-vector divergence: **it is three hardware defects, not a model defect**.

### Why `RTL_vs_EXT = 1143/1143` did not catch this

`extern/qwave_ext.py` says in its own docstring that it was written from "the ISA specification
… *and* the RTL, **which the papers treat as the golden artefact**" (lines 13-14), and lists the
exact RTL line ranges it transcribes. Its `ref_qifft` docstring reads "This is the hardware as
coded". So `RTL_vs_EXT` is a **transcription check**: it proves the reference copied the
hardware faithfully, which is why it is 1143/1143 *including* the three defects. It cannot
adjudicate intent, and it was never able to. The file keeps a hypothetical 16-bit reading under
`ref_qifft_documented` with the comment "Kept only to quantify the difference -- it is not the
hardware", which is the clearest statement that the author knew the two readings existed.

## What each fix is

### FIX 1 — `qphase`: signed Q1.14 lanes, over the 16-lane field

```verilog
wire signed [31:0] sum_re = $signed(psi_re_in[0 +: 16]) + ... (16 terms);
```

*Cited:* `qis_qext2.v:2` (Q1.14 ⇒ bit 15 is the sign bit), `qis_qext2.v:65` (the sibling path in
this same module already reads lanes as `$signed(psi_re_in[n*16 +: 16])` — QPHASE was the one
place the module's own convention was broken), `qis_qext2.v:7` ("场向量和 … 的八分圆相位码 …
3 位" — the FIELD sum, an 8-valued code), IEEE 1800-2017 §11.8.2.
*Measured:* `.qphase_octants` — executed v3.4 reaches {0,1}, 6 of 8 octants unreachable, signed
and unsigned differ on 10 of 39 vectors; models A and C reach {0,3,4,5}.
*Bounds:* 16 × |32768| = 524288, so 32-bit signed cannot overflow. The octant map at `:122-125`
is v3.4 verbatim — it is correct once its inputs can be negative.

> **Residual uncertainty, stated rather than hidden.** The *sign* correction is the strong one:
> an unsigned read makes 6 of the 8 declared outputs unreachable, which is a defect by the
> module's own contract. The *window* correction (4 lanes → 16) is weaker: it rests on the word
> "场" (field) in `:7`, and the artifact records
> `spec_gloss_deviations.qphase_window.rtl_vs_16lane_disagreements_on_swept_vectors = 0`, i.e.
> the 39-vector sweep never exercises the difference. It is taken here because the banner is the
> only authority that speaks and it says "field", and because it is the reading both software
> models implement — but it is a judgement call on a one-word gloss, not a proof.

### FIX 2 — `qifft`: a full 16-bit output lane

```verilog
psi_re_out[k*16 +: 16] <= sr[33:18];   // was sr[29:18]
psi_im_out[k*16 +: 16] <= si[33:18];   // was si[29:18]
```

*Cited:* `qis_qext2.v:2` (16-bit Q1.14 lanes — a value confined to bits 11..0 is not one);
`qis_qext2.v:75` ("共轭旋转因子 + 1/16 缩放" — the >>18 is *intended*, being QFFT's >>14 plus the
1/16, so **only the slice width is changed**); `qis_qext2.v:71-72` (the sibling QFFT arm selects
a full 16-bit lane); IEEE 1800-2017 §11.8.2.
*Measured:* `.qiifft_output_slice` — v3.4 matched the 12-bit reference on 39/39 vectors with
output range `[0, 4095]`; models A and C implement the 16-bit reading on 25 vectors; worst vector
`impulse_1`, 61440 LSB over 3 lanes. `sr[33:18]` is exactly the reading both models implement.
*Bounds:* `sr` is `reg signed [63:0]` and |sr| ≤ 16·2³⁰, so bit 33 is in range; the result wraps
at 16 bits exactly as QFFT's does.

Not fixed here: the transform is still the shipped operator (eight N=8 constants, `m ∈ 8..15`
falling through to `default` = no rotation), so `qfft`/`qifft` are still not an inverse pair.
`.not_validated[1]` says whether N=16 or N=8 was intended "is not settled by the tree", and
`docs/QIS_ISA_SPEC.md` does not list either opcode. **Fixing that would be inventing an answer.**

### FIX 3 — `qrd`: a metric that does not wrap

```verilog
reg [15:0] mag_re, mag_im;   // per-lane 16-bit magnitude, formed exactly as v3.4 formed it
reg [31:0] best_val, v;      // was reg [15:0]: |re|+|im| <= 65536 = 2^16
v = {16'd0, mag_re} + {16'd0, mag_im};
```

*Cited:* `qis_qext2.v:8` (the argmax contract, quoted above); `qis_qext2.v:27` (the frozen
16-bit declaration).
*Measured:* `.operations.qrd` — the single divergent vector `qrd_wrap_selects_other`: lane 0 has
re = 500 (metric 500), lane 1 has re = im = 0x8000 (true metric 65536, which v3.4 evaluates
as 0), so v3.4 keeps lane 0 and drops lane 1; 32768 LSB on 2 lanes. That vector is the whole of
the frozen `qrd` count 38/39.
*Note on a trap:* widening `v` alone is **not** a valid fix. `-psi_re_in[k*16 +: 16]` in a 32-bit
context zero-extends the 16-bit operand *before* negating, so 0x8000 would become 0xFFFF8000 and
the sum would be garbage. The magnitudes are therefore formed in 16-bit expressions — the same
ones v3.4 used, which are correct at 16 bits — and only the accumulation widens.

## What is deliberately left alone

1. **The twiddle table** (`:32-43`) — eight N=8 constants with a `default` arm, so the pair is
   not a DFT. Not settled by the spec or the banner; `.not_validated[1]` says so explicitly.
2. **`wconv`** — `docs/QIS_ISA_SPEC.md` §2.2 glosses WCONV as "PSI 数组自卷积"
   (self-convolution) while `qis_alu.v:96-108` computes a lagged *correlation*. Here the spec
   *does* speak, so it is adjudicable — but it is not one of the three divergences, it is not in
   this module, and `qis_alu.v` is frozen. Recorded, not "fixed".
3. **`wnorm`** — annihilates any field with norm > 65536. Same reasoning: recorded in
   `spec_gloss_deviations.wnorm_stated_target`, out of scope for this module.
4. **The QPHASE tie rule at exact 45° boundaries** (`sr >= si` ⇒ octant 0, where the exact angle
   would give 1) — a boundary convention. This entry used to say the rule is *"not exercised by
   any vector"*; the measurement says otherwise, so the claim is corrected here rather than left
   standing. Of the 39 swept vectors, **8 land exactly on a 45° boundary** — exact angles
   180.000°, 45.000° and −135.000° — and they are the whole of the rule's effect: `qphase` agrees
   with `floor(atan2/(pi/4))` on **31 of those 39** vectors, and the **8** disagreements are
   exactly those 8 boundary vectors. Measured, not asserted:
   `papers/OOPSLA2027R1_QSL/extern/QFFT_THREE_WAY.json`,
   `qphase_octant_disagreements.v36_n16.disagreements` = 8 with
   `qphase_octant_disagreements.v36_n16.on_a_45_degree_boundary` = 8, against
   `operations.qphase.variants.v36_n16.gpr.rtl_vs_independent_gpr_equal` = 31 of
   `...rtl_vs_independent_gpr_compared` = 39 (v3.5 reads 31/39 as well, so this is not an N=16
   effect). The convention itself is still not settled by the spec — what is settled is that it
   is exercised, so it may not be dismissed as unobservable.

## Files

| path | role |
|---|---|
| `qis_qext2.v` | **the corrected hardware** — drop-in replacement, module name `qis_qext2` |
| `qis_qext2_n16.v` | the v3.6 revision: `qis_qext2.v` with FIX 4, the N=16 twiddle table; same module name `qis_qext2`, so it is a drop-in replacement for either |
| `qis_qext2_v37.v` | the v3.7 revision: `qis_qext2_n16.v` with FIX 6, the computed QEXP; same module name `qis_qext2` |
| `qis_alu.v` | **the v3.7 ALU** — drop-in replacement for `qis_rtl/qis_alu.v`, module name `qis_alu`; FIX 5, WNORM against `sum re'^2 == 2^16`. Every other arm is v3.4 byte-identical |
| `tb_qext2_v35.v` | directed self-checking testbench, 15 checks, expected values derived from the clauses |
| `tb_v37.v` | directed self-checking testbench for FIX 5 and FIX 6, 24 checks, expected values derived from the clauses |
| `run_v35.sh` | build + simulate both builds and show the discrimination |
| `run_v37.sh` | the same for the v3.7 pair, plus a half build (FIX 6 in, FIX 5 out) |
| `README.md` | this document |
| `README_v36.md` | what FIX 4 changes, why the shipped eight-arm table is not a DFT, and the measurements behind it |

## v3.7 — FIX 5 (`wnorm`) and FIX 6 (`qexp`) — 2026-10-09

Two more operations failed the definition they are named after, or had no closed form behind
their values at all. Both are repaired here, and neither repair touches `qis_rtl/**`.

| defect | the definition | what the shipped arithmetic did | measured before | measured after (v3.7) |
|---|---|---|---|---|
| `wnorm` | `sum_k re'^2 == 2^16` (`qis_alu.v:156`, `qis_wave_unit.v:124`, `docs/QIS_ISA_SPEC.md` §2.2) | `wscale = 65536/norm`, the **square** of the scale the target needs, achieving `≈ 2^32/norm`; and a 32-bit `wnorm` accumulator that wraps (19 of the 39 harness vectors exceed 2^32) | 830/1248 lanes equal, worst 16320 LSB, L1 287150 (`v36_n16.rtl_vs_independent`) | **1248/1248, worst 0 LSB, L1 0** (`v37.rtl_vs_independent`) |
| `qexp` | `round(2^14 exp(-x))`, `x = lane/65536`, the declared 8-segment domain (`qis_qext2.v:104`) | eight hand-typed constants, each 0, 32, 60, 81, 94, 104, 110, 114 LSB low — a rate of 0.127402 against the declared 1/8 | 1001/1248 lanes equal, worst 114 LSB, L1 22361 — **identical in v3.4, v3.5 and v3.6-n16** | **1248/1248, worst 0 LSB, L1 0** |

Both measurements are in `extern/QFFT_THREE_WAY.json`, variant `v37` of `operations.wnorm` and
`operations.qexp`, and both are re-derivable with
`python papers/OOPSLA2027R1_QSL/extern/qfft_three_way.py`.

### FIX 5 — `wnorm`: the scale, not its square

```verilog
norm  = sum_k re_k^2                        // 64-bit: 16*65535^2 = 68718891600 needs 36 bits
wq    = (128'd1 << 80) / norm;              // exactly (2^40/sqrt(norm))^2, to one ulp
wroot = isqrt(wq);                          // = floor(2^40/sqrt(norm)), the Q8.32 scale
lane' = (lane * wroot + 2^31) >> 32;        // nearest integer, 16-bit container
```

*Cited:* `qis_alu.v:156` ("norm=Σre²; scale=65536/norm; 全 lane x scale"), `qis_wave_unit.v:124`
(the same target, stated as the normalisation rather than as a scale), `docs/QIS_ISA_SPEC.md`
§2.2 ("WNORM 0x1C | 全数组归一化" — the contract, with no scale named). Read as the target it is,
the operation is `s = 2^8/sqrt(norm)`, and the shipped `65536/norm` is its square.
*Measured:* the `tb_v37.v` checks below, and `QFFT_THREE_WAY.json`
`operations.wnorm.variants.v37`.
*Residual, named:* the Q8.32 quantisation of the scale — at most one ulp, perturbing a lane
product by at most `65535/2^32 = 1.5e-5`; over a 320000-lane uniform random sample 3 lanes differ
from the exact-real definition by 1 LSB, each with the exact value within `1.5e-5` of a
half-integer. Over the harness's 39 vectors there is no residual at all. The only other residual
is structural and is the 16-bit container: a field whose norm is small relative to its largest
lane needs a scale that drives the largest lane past `0xFFFF`, and the lane write wraps. Over the
39 vectors `sum re'^2 - 2^16` lies in `[-65536, +372]` with L1 134308.

> **The instrument moved too, and that is part of the fix.** `extern/qwave_ext.py`'s
> `ref_wnorm_independent` used to take the norm **modulo 2^32**, inheriting the very wrap it was
> supposed to be measuring. Read through that accumulator the stated target is unreachable: the
> achieved sum misses 2^16 by up to `196608 = 3*2^16` with `|residual|` L1 2424832, against
> `[-65536, +372]` and L1 134308 for the exact norm, over the same 39 vectors. An instrument that
> cannot reach the target it measures against is not measuring the definition, so the reference
> now takes the norm exactly, and the old reading is kept and measured beside it as
> `ref_wnorm_independent_wrapped` (which reproduces the previously recorded 836/1248, worst 1352).

### FIX 6 — `qexp`: the values come from the closed form

```verilog
u  = 2^30/8;                                    // x = 1/8 in Q1.30
t  = 1 - u/5;  t = 1 - (u/4)t;  t = 1 - (u/3)t;  t = 1 - (u/2)t;   // Horner
e1 = 1 - u*t;                                   // exp(-1/8), from the Maclaurin series
e2 = e1*e1;  e4 = e2*e2;                        // exp(-1/4), exp(-1/2)
v  = e1^b0 * e2^b1 * e4^b2;                     // exponentiation by squaring on b[2:0]
lane' = (v + 2^15) >> 16;                       // Q1.30 -> Q1.14, nearest
```

*Cited:* `qis_qext2.v:104` ("QEXP: exp(-x), x = 车道/65536, 8 段 LUT").
*The sign, settled rather than preferred:* the banner at `:6` writes `exp(车道值/65536)` and the
arm writes `exp(-x)` with the same argument. The family reads the 16-bit container as an unsigned
fraction of 65536 (`:5` defines the QSIN/QCOS angle as `车道值 * 2pi/65536` and takes bits
`[15:13]`, so a segment's lower edge is `x = b/8`); over that domain `exp(+x)*2^14` reaches 44536
at `x = 1`, which **does not fit the module's own declared Q1.14 signed lane**, while
`exp(-x)*2^14` spans `[6027, 16384]` and fits throughout; and the shipped table is monotonically
decreasing. `exp(-x)` is therefore the definition of record, and `exp(x)` on `:6` is the error.
*Why the 8-segment domain is kept:* it is a declared contract of the module exactly as the
45-degree bucket is for QSIN/QCOS — the conformance suite protects that one with a must-fail
check, and a repair that moved a declared quantisation would be over-reaching. What changed is
where the eight values come from.
*Measured:* 1248/1248 lanes equal, worst 0 LSB, L1 0 (`operations.qexp.variants.v37`). The margin
that makes that exact rather than lucky is measured too: the closest any of the eight ideals
comes to a half-integer is 0.0475 (`b = 3`), against a total fixed-point error below `1e-4`.

### The directed testbench, and its discrimination

| build | checks | failed | verdict |
|---|---|---|---|
| `qis_rtl_v35/qis_qext2_v37.v` + `qis_rtl_v35/qis_alu.v` | 24 | 0 | `TB_V37_VERDICT PASS` |
| `qis_rtl/qis_qext2.v` + `qis_rtl/qis_alu.v` (frozen v3.4) | 24 | 12 | `TB_V37_VERDICT FAIL` |
| `qis_rtl_v35/qis_qext2_v37.v` + `qis_rtl/qis_alu.v` (FIX 6 in, FIX 5 out) | 24 | 5 | `TB_V37_VERDICT FAIL` |

The third row is the one that matters for scope: its five failures are exactly the WNORM checks,
so the two fixes are independent and neither masks the other. The checks that pass on both builds
are marked `[negative control]` in `tb_v37.v` — the `wnorm` fixed point `norm == 65536`, the zero
field, `exp(0)`, and the cleared `im` lane. A repair that moved one of those would be
over-reaching.

### What is still deliberately left alone

* **`wconv`'s arithmetic.** `docs/QIS_ISA_SPEC.md` §2.2 calls WCONV a "PSI 数组自卷积"
  (self-convolution); `qis_alu.v:96-108`, `qslc/src/sim.rs:1822-1841` and
  `indep/isa_ref.py:195-208` all compute the lagged autocorrelation
  `r[k] = sum_{j<ks, k+j<16} x[j]x[k+j]`, and `parts/app_tables.tex:141` already calls it "a
  lagged correlation, not a convolution". Measured on the harness's own vectors: against the
  self-convolution 3717/4992 lanes equal, worst 32768 LSB, L1 16787373; against the correlation
  4992/4992, worst 0 LSB, with `scipy.signal.correlate` reproducing the operator on 39/39
  vectors. The hardware is not the odd side out — the WORD is, so no RTL file changed for
  `wconv` and the correction is in the definition's statement.

