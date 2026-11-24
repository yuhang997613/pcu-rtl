// ════════════════════════════════════════════════════════════════════════════════════════════════
//  bred_pkg.vh — BENNETT REVERSE-EXECUTION DATAPATH: the independent ISA's own package
// ════════════════════════════════════════════════════════════════════════════════════════════════
//
//  WHAT THIS IS, AND WHAT IT IS NOT
//
//  This is **its own instruction set**, with its own opcode space, its own datapath, and its own
//  pipeline.  It is **not** QIS and it is **not** an extension of QIS: it does not import
//  `qis_pkg.vh`, it does not share QIS's opcodes, and it cannot execute a QIS program.
//
//  What it DOES share is the **conventions**, and that is the design decision this file makes
//  explicit.  A Bennett reverse coprocessor has to sit next to the accelerator it uncomputes, so the
//  two must agree on:
//
//    * the **32-bit instruction word layout** — `op[7:0] | rd[11:8] | rs1[15:12] | rs2[19:16] |
//      imm[31:20]` — so a decoder written for one is readable for the other;
//    * the **field geometry** — 16 lanes of 16-bit re + 16 lanes of 16-bit im = 512 bits, so a
//      snapshot taken here is a snapshot of the same object;
//    * the **five pipeline stages** IF → ID → EX → MA → WB, so the two pipelines have the same
//      distribution of work per stage;
//    * the **register file shape** — 16 × 32-bit GPRs plus a 64-bit accumulator.
//
//  Everything else is the reverse ISA's own: its opcodes, its arms, its undo file, its clock.
//
//  ── THE NINE ARMS ──
//
//  Every opcode in this ISA has an inverse **in its own decode entry**.  When `rev` is set the same
//  word decodes to its arm.  The table below is the ISA's definition: an opcode that is not here does
//  not exist.
//
//    opcode  name              arm behaviour                              state it needs (bits)
//    ------  ----------------  -----------------------------------------  ---------------------
//    0x00    QQ                in place: the copy is its own inverse        0
//    0x02    QFFT              the machine's own inverse transform          0
//    0x04    QFT               in place, multiply by f^-1                   0
//    0x10    WCONV             restore the pre-write field image         512
//    0x14    WATT              restore dropped bits, then multiply        96
//    0x18    WPOOL             scatter the discarded lanes back          272
//    0x1C    WNORM             multiply by the recorded scale inverse      17
//    0x94    ADD               subtract the still-live operand              0
//    0xF0    BARRIER           decrement the barrier counter                0
//
//  Five of the nine need ZERO state.  That is the ISA's central quantitative claim: reversibility is
//  cheap for operations whose inverse is exact, and expensive only where the forward map destroyed
//  information.
//
//  ── WHY THE ARMS LIVE IN THE DECODE TABLE ──
//
//  The alternative — an inverse opcode per operation — spends a byte per arm and forces the compiler
//  to choose one per site.  Here the compiler emits the forward program and nothing else; the machine
//  holds the mapping.  Measured consequence (see the paper): zero emitted words carry a clock or an
//  inverse.
//
// ════════════════════════════════════════════════════════════════════════════════════════════════

`ifndef BRED_PKG_VH
`define BRED_PKG_VH

// ── widths, identical to the accelerator's so a snapshot is a snapshot of the same object ──
`define BRED_GPR_W    32
`define BRED_LANE_W   16
`define BRED_PSI_W    (16*`BRED_LANE_W)        // 256 bits: 16 lanes × 16 bits, re OR im
`define BRED_FIELD_W  (2*`BRED_PSI_W)          // 512 bits: re and im together
`define BRED_ACC_W    64
`define BRED_PC_W     16
`define BRED_BC_W     8
`define BRED_TAG_W    16                       // the arm tag in an undo entry
`define BRED_ENTRY_W  (`BRED_FIELD_W + `BRED_TAG_W)   // 528 bits

// ── the undo file ──
// `MAX_WORK` is the design's bound and the fill trigger is the SAME number by construction, so the
// rule is checkable: an entry is pushed per state-carrying word, and when occupancy reaches
// `MAX_WORK` the machine writes a checkpoint and clears the window.
//
// ★ 12, NOT 8, AND THE NUMBER IS A MEASUREMENT.  `scripts/bred_window_sweep.py` swept the window on a
// region of ten state-carrying (512-bit) arms:
//
//      W    status   s1   cycles   reserve_bits
//      2    0xEE      0     10        1056
//      4    0xEE      4     36        2112
//      8    0xEE      4     36        4224      <- the previous value: REFUSED the region
//     12    0xFF      0     46        6336      <- closes it in one pass, no replay
//     16    0xFF      0     46        8448
//
// A window of 8 is **undersized for state-heavy regions**: ten 512-bit arms exceed what one replay pass
// reproduces, so the region is refused. 12 costs 2112 more reserved bits and closes it. The curve is
// monotonic (2, 4, 8 refuse; 12, 16 close), which is the confirmation that the value is a real parameter
// and not a lucky setting.
`define BRED_MAX_WORK      12
`define BRED_CKPT_DEPTH    4
`define BRED_CKPT_W        (2*`BRED_FIELD_W + `BRED_ACC_W + 2*`BRED_PC_W + `BRED_BC_W + 8 + `BRED_PC_W)
//                                          field        acc          pc,barrier  status  region_base
`define BRED_CKPT_REC_W    ((`BRED_CKPT_W + 31) / 32 * 32)   // byte-aligned, rounded up to 32

// ── opcodes: THIS ISA's own space.  0x00-0x07 and 0x10-0x1F and 0x90-0x97 are the armed ones ──
`define BOP_QQ        8'h00
`define BOP_QFFT      8'h02
`define BOP_QFT       8'h04
`define BOP_WCONV     8'h10
`define BOP_WATT      8'h14
`define BOP_WPOOL     8'h18
`define BOP_WNORM     8'h1C
`define BOP_WSHIFT    8'h11   // cross-lane rotate: a PERMUTATION, so 0 bits
`define BOP_MSP       8'h20   // scalar move, no arm (register-local copy is its own inverse)
`define BOP_MRT       8'h24
`define BOP_TTC       8'h30   // entropy tick, no arm (it is a read of a counter)
`define BOP_BEQ       8'h60
`define BOP_BNE       8'h64
`define BOP_JMP       8'h68
`define BOP_LD        8'h70
`define BOP_ST        8'h74
`define BOP_PASS      8'h90
`define BOP_ADD       8'h94
`define BOP_MUL       8'h98
`define BOP_WDOT      8'h86
`define BOP_BARRIER   8'hF0
`define BOP_HLT       8'hFF

// ── the arm tags: which arm produced an undo entry ──
`define BTAG_NONE     16'h0000
`define BTAG_FIELD    16'h0001   // WCONV's 512-bit pre-write image
`define BTAG_WATT     16'h0002   // WATT's dropped bits
`define BTAG_WPOOL    16'h0003   // WPOOL's mask + losing lanes
`define BTAG_WNORM    16'h0004   // WNORM's scale
`define BTAG_NOSTATE  16'h0005   // the five zero-bit arms

// ── reverse-mode close models: WHICH event closes a region ──
// Both are implemented because the choice is not ours to make silently; `BRED_CLOSE_HLT` is the
// default because the design's own §3.1 names `HLT` as the region boundary.
`define BRED_CLOSE_NEVER   2'b00   // the status quo: no close fires (a walk cannot happen)
`define BRED_CLOSE_HLT     2'b01   // a region closes when its `HLT` executes
`define BRED_CLOSE_PCEXH   2'b10   // a region closes when pc leaves the loaded program
`define BRED_CLOSE_BACKEDGE 2'b11  // and, in both models, a taken backward branch closes a region

// ── status codes, the crate's convention ──
`define BST_OK        8'h20
`define BST_BARRIER   8'h10
`define BST_FAULT     8'hEE
`define BST_HALT      8'hFF

// ── does this opcode have a decode arm?  THE SINGLE SOURCE OF TRUTH for the armed set. ──
// Every module that needs "which opcodes push undo state" calls this function; there is no second
// hand-maintained list, because a second list is what silently under-counted a replay window when a
// ninth arm was added to the reference implementation.
function automatic bred_has_arm(input [7:0] op);
    case (op)
        `BOP_WCONV, `BOP_WATT, `BOP_WPOOL, `BOP_WNORM,
        `BOP_ADD, `BOP_QFT, `BOP_QQ, `BOP_QFFT, `BOP_BARRIER: bred_has_arm = 1'b1;
        // ── ★ THE TENTH ARM: `WSHIFT` ──
        //
        // A cross-lane ROTATE is a permutation: the bits that leave one end arrive at the other.  Its
        // inverse is a rotate by (16 - k), exact and injective, **0 bits**.  It was arm-less, so §3.3
        // capability 2 classified every region containing a rotation as `Bounded` -- a rotation is not a
        // shift, and the rule says so.
        `BOP_WSHIFT: bred_has_arm = 1'b1;
        default: bred_has_arm = 1'b0;
    endcase
endfunction

// ── how many bits of state does this arm need?  The design's budget, per arm. ──
function automatic integer bred_arm_state_bits(input [7:0] op);
    case (op)
        `BOP_WCONV: bred_arm_state_bits = `BRED_FIELD_W;   // 512
        `BOP_WPOOL: bred_arm_state_bits = 272;
        `BOP_WATT:  bred_arm_state_bits = 96;
        `BOP_WNORM: bred_arm_state_bits = 17;
        default:    bred_arm_state_bits = 0;               // ADD, QFT, QQ, QFFT, BARRIER
    endcase
endfunction

// ── the tag an arm writes into its undo entry ──
function automatic [15:0] bred_arm_tag(input [7:0] op);
    case (op)
        `BOP_WCONV: bred_arm_tag = `BTAG_FIELD;
        `BOP_WPOOL: bred_arm_tag = `BTAG_WPOOL;
        `BOP_WATT:  bred_arm_tag = `BTAG_WATT;
        `BOP_WNORM: bred_arm_tag = `BTAG_WNORM;
        default:    bred_arm_tag = `BTAG_NOSTATE;
    endcase
endfunction

// ── ★ THE PAYLOAD: what an arm actually stores, masked to the width it declares ──
//
// The zero-bit arms store **nothing at all** -- not "a zeroed 512-bit slot".  That distinction is the
// whole point of the state budget: a design that zero-filled a wide slot for `ADD` would be correct and
// would pay 512 bits for an inverse that needs none.
//
// The three narrower arms mask their packed state to their declared width, so what the file holds and
// what the budget claims cannot drift apart.  `bred_arm_state_bits()` is the width, this function is the
// value, and both are read from the same table.
function automatic [`BRED_FIELD_W-1:0] bred_arm_payload(
        input [7:0] op, input [`BRED_FIELD_W-1:0] captured);
    reg [`BRED_FIELD_W-1:0] all_ones;
    begin
        all_ones = {(`BRED_FIELD_W){1'b1}};
        case (op)
            // 512 bits: the pre-write image, all of it.  The map is many-to-one, so no amount of
            // arithmetic reconstructs the input -- this is the one arm that must be wide.
            `BOP_WCONV: bred_arm_payload = captured;
            // 272 bits: the mask (256) plus the losing-lane state (16)
            `BOP_WPOOL: bred_arm_payload = captured & (all_ones >> (`BRED_FIELD_W - 272));
            // 96 bits: the bits the attention step dropped
            `BOP_WATT:  bred_arm_payload = captured & (all_ones >> (`BRED_FIELD_W - 96));
            // 17 bits: the scale the normalisation used
            `BOP_WNORM: bred_arm_payload = captured & (all_ones >> (`BRED_FIELD_W - 17));
            // 0 bits: NOTHING is stored.  The inverse is exact, so the payload is empty by construction.
            default:    bred_arm_payload = {`BRED_FIELD_W{1'b0}};
        endcase
    end
endfunction

// ── is this word a region breaker?  §3.3 capability 2: an opcode with no arm IS the barrier. ──
// The two retention copies write only the retained bank, so they are exempt: a write the design
// declares outside the restoration claim cannot falsify the claim.
function automatic bred_is_breaker(input [7:0] op, input [3:0] rd, input [3:0] rs2);
    case (op)
        `BOP_PASS:   bred_is_breaker = (rd != 4'd0);   // r0 IS the retained bank
        default:     bred_is_breaker = ~bred_has_arm(op);
    endcase
endfunction

`endif // BRED_PKG_VH
