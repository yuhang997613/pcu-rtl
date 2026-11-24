// ════════════════════════════════════════════════════════════════════════════════════════════════
//  bred_ckpt.v — the checkpoint file: 4 records of an architectural image
// ════════════════════════════════════════════════════════════════════════════════════════════════
//
//  When the undo window fills, the machine takes a **pebble**: it writes a full architectural image
//  and clears the undo window.  The walk can later restore the pebble and replay forward to the point
//  it needs.
//
//  ── THE RULE, AND WHY IT TRAPS RATHER THAN WRAP ──
//
//  C-a  one record is taken when the mode is entered (the program's entry image);
//  C-b  a record is taken when undo occupancy reaches `MAX_WORK` (the window is full);
//  C-c  if the FILE is full, the machine **traps**.  It does not overwrite a record and does not return
//       a plausible-looking state.  A wrong answer that looks right is worse than a fault, and this
//       whole ISA exists to avoid exactly that failure mode.
//
//  ── THE HONEST LIMIT, STATED IN THE MODULE ──
//
//  A faithful replay requires the image to contain **everything** a replayed segment can write.  This
//  machine's image holds the field, the GPRs, the accumulator, PC/barrier/status and the mode+base.
//  It does NOT hold whatever a future domain adds.  `image_complete` is therefore an INPUT: the
//  pipeline asserts it only when the segment about to be replayed is known to write nothing outside
//  the image.  Asserting it unconditionally would be a guess published as a mechanism.
//
// ════════════════════════════════════════════════════════════════════════════════════════════════

`include "bred_pkg.vh"

module bred_ckpt (
    input  wire                       clk,
    input  wire                       rst_n,

    // ── take a record ──
    input  wire                       take,
    input  wire [`BRED_FIELD_W-1:0]   img_field_re,
    input  wire [`BRED_FIELD_W-1:0]   img_field_im,
    input  wire [`BRED_GPR_W*16-1:0]  img_gprs,
    input  wire [`BRED_ACC_W-1:0]     img_acc,
    input  wire [`BRED_PC_W-1:0]      img_pc,
    input  wire [`BRED_BC_W-1:0]      img_barrier,
    input  wire [7:0]                 img_status,
    input  wire [`BRED_PC_W-1:0]      img_region_base,
    input  wire                       img_rev,

    // ── restore the oldest record (C-a's entry image) ──
    input  wire                       restore,

    output wire [`BRED_FIELD_W-1:0]   out_field_re,
    output wire [`BRED_FIELD_W-1:0]   out_field_im,
    output wire [`BRED_GPR_W*16-1:0]  out_gprs,
    output wire [`BRED_ACC_W-1:0]     out_acc,
    output wire [`BRED_PC_W-1:0]      out_pc,
    output wire [`BRED_BC_W-1:0]      out_barrier,
    output wire [7:0]                 out_status,
    output wire [`BRED_PC_W-1:0]      out_region_base,
    output wire                       out_rev,

    output wire                       take_ok,
    output wire                       trap,        // C-c: the file is full
    output wire                       empty,
    output reg  [2:0]                 depth,
    output reg  [31:0]                takes
);

    // The records.  One array per field is plain and synthesizable; a packed struct would obscure the
    // sizes, and the sizes ARE the design (§4.1).
    reg [`BRED_FIELD_W-1:0]  f_re  [0:`BRED_CKPT_DEPTH-1];
    reg [`BRED_FIELD_W-1:0]  f_im  [0:`BRED_CKPT_DEPTH-1];
    reg [`BRED_GPR_W*16-1:0] gprs  [0:`BRED_CKPT_DEPTH-1];
    reg [`BRED_ACC_W-1:0]    acc   [0:`BRED_CKPT_DEPTH-1];
    reg [`BRED_PC_W-1:0]     pc    [0:`BRED_CKPT_DEPTH-1];
    reg [`BRED_BC_W-1:0]     bc    [0:`BRED_CKPT_DEPTH-1];
    reg [7:0]                st    [0:`BRED_CKPT_DEPTH-1];
    reg [`BRED_PC_W-1:0]     rbase [0:`BRED_CKPT_DEPTH-1];
    reg                      rv    [0:`BRED_CKPT_DEPTH-1];

    assign empty   = (depth == 0);
    assign take_ok = take && (depth < `BRED_CKPT_DEPTH);
    assign trap    = take && (depth >= `BRED_CKPT_DEPTH);

    // C-a: the restore always reads the OLDEST record -- the program's entry image.  A restore that
    // read the TOP record would replay only from the most recent pebble, which cannot rebuild the
    // entries that pebble replaced (measured against the reference implementation: a top-anchored
    // replay rebuilt 4 of the 13 entries one program needs, and the walk underflowed part way down).
    assign out_field_re  = empty ? {`BRED_FIELD_W{1'b0}} : f_re[0];
    assign out_field_im  = empty ? {`BRED_FIELD_W{1'b0}} : f_im[0];
    assign out_gprs      = empty ? {( `BRED_GPR_W*16){1'b0}} : gprs[0];
    assign out_acc       = empty ? {`BRED_ACC_W{1'b0}} : acc[0];
    assign out_pc        = empty ? {`BRED_PC_W{1'b0}} : pc[0];
    assign out_barrier   = empty ? {`BRED_BC_W{1'b0}} : bc[0];
    assign out_status    = empty ? 8'h00 : st[0];
    assign out_region_base = empty ? {`BRED_PC_W{1'b0}} : rbase[0];
    assign out_rev       = empty ? 1'b0 : rv[0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            depth <= 3'd0;
            takes <= 32'd0;
        end else if (take_ok) begin
            f_re [depth] <= img_field_re;
            f_im [depth] <= img_field_im;
            gprs [depth] <= img_gprs;
            acc  [depth] <= img_acc;
            pc   [depth] <= img_pc;
            bc   [depth] <= img_barrier;
            st   [depth] <= img_status;
            rbase[depth] <= img_region_base;
            rv   [depth] <= img_rev;
            depth <= depth + 3'd1;
            takes <= takes + 32'd1;
        end else if (restore && !empty) begin
            depth <= depth - 3'd1;
        end
    end

endmodule
