// ════════════════════════════════════════════════════════════════════════════════════════════════
//  bred_undo.v — the bounded undo file: 8 tagged 528-bit entries
// ════════════════════════════════════════════════════════════════════════════════════════════════
//
//  This is the ISA's state carrier.  It is **machine-private**: not addressable from the program, not
//  visible to the compiler, and not a register.  Three properties are load-bearing and each is
//  checked by the testbench rather than asserted here:
//
//  1. **Tagged.**  An entry carries which arm wrote it (`tag`).  Without the tag a pooling arm would
//     happily unpack a convolution's 512-bit image into the field and produce a plausible wrong
//     answer with no error at all.  `pop` therefore never hands out an entry: it hands out the entry
//     AND its tag, and the caller refuses a tag that is not its own.
//
//  2. **Bounded.**  `MAX_WORK` is 8.  A push at full depth **does not overwrite** and **does not
//     silently drop**: it raises `overflow`, and the caller decides.  (In this ISA the decision is
//     §4.4's: write a checkpoint and clear the window, or trap if the checkpoint file is also full.)
//
//  3. **LIFO.**  The walk consumes entries in reverse order of production.  That is what makes the
//     pairing between a forward word and its arm sound, and a mismatch is a bug the tag catches.
//
//  ── WHY THE PAYLOAD IS A FLAT 512-BIT SLOT ──
//
//  The widest arm (WCONV) needs the whole field image, and the narrower arms (WATT 96, WNORM 17,
//  WPOOL 272) use a prefix of the same slot.  A uniform slot is synthesizable with no variable-length
//  bookkeeping, and the tag says how much of it is live.  That is why the entry is 528 bits and not
//  five differently-sized structures.
//
// ════════════════════════════════════════════════════════════════════════════════════════════════

`include "bred_pkg.vh"

module bred_undo (
    input  wire                    clk,
    input  wire                    rst_n,

    // ── push (a forward word that owes an undo) ──
    input  wire                    push,
    input  wire [`BRED_TAG_W-1:0]  push_tag,
    input  wire [`BRED_FIELD_W-1:0] push_payload,
    input  wire [9:0]              push_bits,    // the width this arm ACTUALLY uses (0..512)

    // ── pop (the walk consuming one) ──
    input  wire                    pop,

    // ── window management (the checkpoint rule) ──
    input  wire                    clear,

    output wire [`BRED_TAG_W-1:0]  pop_tag,
    output wire [`BRED_FIELD_W-1:0] pop_payload,
    output wire [9:0]              pop_bits,
    output wire [15:0]             live_bits,   // Σ the widths held RIGHT NOW -- measured
    output wire [15:0]             bits_peak,   // the high-water mark of that sum

    output wire                    push_ok,       // 0 => the push did not happen
    output wire                    overflow,      // a push met a full window
    output wire                    underflow,     // a pop met an empty window
    output wire                    empty,
    output wire                    full,
    output reg  [3:0]              depth,
    output reg  [31:0]             pops,          // every entry consumed (zero-bit ones included)
    output reg  [31:0]             pushes,        // every entry recorded
    output reg  [31:0]             pops_state,    // entries with a NONZERO width that were consumed
    output reg  [31:0]             pushes_state,  // entries with a NONZERO width that were recorded
    output reg  [31:0]             cleared_state  // state-carrying entries DISCARDED by a clear
);

    // The file.  Tagged, flat-slot, LIFO.
    reg [`BRED_TAG_W-1:0]   tag_mem   [0:`BRED_MAX_WORK-1];
    reg [`BRED_FIELD_W-1:0] data_mem  [0:`BRED_MAX_WORK-1];
    reg [9:0]               bits_mem  [0:`BRED_MAX_WORK-1];   // the width this entry actually needs

    reg [15:0] live_r;
    reg [15:0] peak_r;
    integer    k;

    wire [2:0] d = depth[2:0];

    // A push succeeds only when there is room.  Nothing is written on failure -- overwriting a live
    // entry would destroy the value an enclosing region is about to restore.
    assign push_ok   = push && !full;
    assign overflow  = push &&  full;
    assign underflow = pop  && empty;
    assign empty     = (depth == 0);
    assign full      = (depth >= `BRED_MAX_WORK);

    // A pop reads the TOP entry and does NOT clear it: the caller decides whether the pop is legal by
    // examining the tag, and a refused pop must be able to leave the file as it found it.
    assign pop_tag     = empty ? `BTAG_NONE : tag_mem[d - 3'd1];
    assign pop_payload = empty ? {`BRED_FIELD_W{1'b0}} : data_mem[d - 3'd1];
    assign pop_bits    = empty ? 10'd0 : bits_mem[d - 3'd1];
    assign live_bits   = live_r;
    assign bits_peak   = peak_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            // ★ THE ARRAYS ARE CLEARED, so "no payload was written" is observable as zero rather than X.
            // Without this, a storage check cannot distinguish "nothing stored" from "something stored":
            // both read as a failed `=== 0` comparison against an X.
            for (k = 0; k < `BRED_MAX_WORK; k = k + 1) begin
                tag_mem[k]  <= `BTAG_NONE;
                data_mem[k] <= {`BRED_FIELD_W{1'b0}};
                bits_mem[k] <= 10'd0;
            end
            depth   <= 4'd0;
            pops    <= 32'd0;
            pushes  <= 32'd0;
            pops_state   <= 32'd0;
            pushes_state <= 32'd0;
            cleared_state <= 32'd0;
            live_r  <= 16'd0;
            peak_r  <= 16'd0;
        end else begin
            if (clear) begin
                // The checkpoint rule clears the window AFTER writing a record: the entries are not
                // lost, they are one level down.
                //
                // ★ BUT THE PUSH THAT TRIGGERED THE CLEAR MUST SURVIVE IT.  `clear && push` used to
                // drop the entry (a 10-word program pushed 9), because the pipeline had to defer it and
                // the deferral raced with the next write-back.  The clear now places the incoming entry
                // at slot 0, so `clear && push` yields depth 1 with that entry live.
                // ★ ACCOUNT FOR WHAT THE CLEAR DISCARDS.  Those entries were recorded and are now gone
                // without a pop; a replay re-records them, so `pushes` can count a word twice.  Counting
                // the discards is what makes `pops + cleared >= pushes` the honest invariant.
                for (k = 0; k < `BRED_MAX_WORK; k = k + 1)
                    if (k < depth && bits_mem[k] != 10'd0) cleared_state <= cleared_state + 32'd1;
                depth  <= 4'd0;
                live_r <= 16'd0;
                if (push) begin
                    tag_mem[0]  <= push_tag;
                    if (push_bits != 10'd0) data_mem[0] <= push_payload;
                    bits_mem[0] <= push_bits;
                    depth  <= 4'd1;
                    live_r <= {6'd0, push_bits};
                    pushes <= pushes + 32'd1;
                    if (push_bits != 10'd0) pushes_state <= pushes_state + 32'd1;
                    if ({6'd0, push_bits} > peak_r) peak_r <= {6'd0, push_bits};
                end
            end else if (push_ok && pop && !empty) begin
                if (bits_mem[d - 3'd1] != 10'd0) pops_state <= pops_state + 32'd1;
                if (push_bits != 10'd0) pushes_state <= pushes_state + 32'd1;
                // ── simultaneous push and pop: replace the top, counting both ──
                tag_mem[d - 3'd1]  <= push_tag;
                if (push_bits != 10'd0) data_mem[d - 3'd1] <= push_payload;
                bits_mem[d - 3'd1] <= push_bits;
                pops   <= pops   + 32'd1;
                pushes <= pushes + 32'd1;
                live_r <= live_r - {6'd0, bits_mem[d - 3'd1]} + {6'd0, push_bits};
                if (live_r - {6'd0, bits_mem[d - 3'd1]} + {6'd0, push_bits} > peak_r)
                    peak_r <= live_r - {6'd0, bits_mem[d - 3'd1]} + {6'd0, push_bits};
            end else if (push_ok) begin
                // ★ `push_ok` ALONE decides.  The previous chain put `!pop` on this branch and required
                // `!empty` on the combined one, so `push && pop && empty` fell through every case and the
                // entry vanished with no counter increment (measured: 10 armed words, 9 pushes).
                tag_mem[d]  <= push_tag;
                // ★ NO WRITE FOR A ZERO-BIT ARM.  The accounting (`bits_peak`) and the storage
                // (`data_mem`) must not be able to disagree: a design that charges 0 bits and stores
                // 512 passes every accounting check while occupying the array.
                if (push_bits != 10'd0) data_mem[d] <= push_payload;
                bits_mem[d] <= push_bits;
                depth  <= depth + 4'd1;
                pushes <= pushes + 32'd1;
                if (push_bits != 10'd0) pushes_state <= pushes_state + 32'd1;
                live_r <= live_r + {6'd0, push_bits};
                if (live_r + {6'd0, push_bits} > peak_r) peak_r <= live_r + {6'd0, push_bits};
            end else if (pop && !empty) begin
                depth <= depth - 4'd1;
                pops  <= pops + 32'd1;
                if (bits_mem[d - 3'd1] != 10'd0) pops_state <= pops_state + 32'd1;
                live_r <= live_r - {6'd0, bits_mem[d - 3'd1]};
            end
        end
    end

endmodule
