// ════════════════════════════════════════════════════════════════════════════════════════════════
//  bred_pipeline.v — the reverse datapath: a five-stage pipeline with a reversible clock
// ════════════════════════════════════════════════════════════════════════════════════════════════
//
//  ── WHY FIVE STAGES, AND WHICH ONES CARRY THE INVERSE ──
//
//  IF → ID → EX → MA → WB, the same distribution as the accelerator this datapath uncomputes.  A
//  coprocessor with a different stage count would need a translator between the two, and a translator
//  is a second place for the inverse to be wrong.
//
//  The inverse machinery is placed at exactly two points and nowhere else:
//
//    * **ID** decides, from the opcode alone, whether the word has an arm (`bred_has_arm`) and whether
//      it is a region breaker (`bred_is_breaker`).  This is §3.3 capability 2: *classify an opcode from
//      its own encoding*.
//    * **WB** performs the undo-file push for a forward word, and the pop for a walked word.  Push at
//      WB and not at EX because an arm's state is the value the word is ABOUT TO overwrite, and at WB
//      that value is still available while the write has not yet happened.
//
//  ── THE CLOCK IS A MODE ──
//
//  `rev` is a bit in control state: armed by the loader, cleared at `HLT`.  No landmark word is
//  emitted.  When `rev && backward`, the SAME decode entry selects the arm and the PC steps down.
//
//  ── WHAT THE MACHINE SAYS ABOUT §3.2(4) ──
//
//  A region can only be restored if every word in it has an arm.  §3.3 capability 2 says an opcode
//  with no arm IS a barrier, so `step4` reports `Exact`, `NoWalk`, or `Bounded{word,op}` -- a computed
//  value, never an assumption.  This is the honest half of "reversibility": a machine that claimed
//  `Exact` over a region containing a word it cannot undo would be lying.
//
// ════════════════════════════════════════════════════════════════════════════════════════════════

`include "bred_pkg.vh"

module bred_pipeline #(
    parameter CLOSE_MODEL = `BRED_CLOSE_HLT
) (
    input  wire                    clk,
    input  wire                    rst_n,

    // ── program memory ──
    output wire [`BRED_PC_W-1:0]   imem_addr,
    input  wire [`BRED_GPR_W-1:0]  imem_rdata,

    // ── architectural state ──
    output reg  [`BRED_GPR_W*16-1:0] gpr_dump,
    output reg  [`BRED_PSI_W-1:0]    psi_re_dump,
    output reg  [`BRED_PSI_W-1:0]    psi_im_dump,
    output reg  [`BRED_ACC_W-1:0]    acc_dump,
    output reg  [7:0]                status,
    output reg                       halted,

    // ── the reverse clock ──
    output reg                       rev,
    output reg                       backward,
    output reg  [`BRED_PC_W-1:0]     region_base,

    // ── §3.2(4)'s claim: 0 none, 1 NoWalk, 2 Exact, 3 Bounded ──
    output reg  [1:0]                step4,
    output reg  [`BRED_PC_W-1:0]     step4_word,
    output reg  [7:0]                step4_op,

    // ── observability ──
    output wire [3:0]                undo_depth,
    output wire [31:0]               undo_pops,
    output wire [31:0]               undo_pushes,
    output wire [15:0]               undo_live_bits,   // Σ widths held now -- MEASURED
    output wire [15:0]               undo_bits_peak,   // its high-water mark
    output wire [31:0]               undo_pops_state,  // entries with a NONZERO width consumed
    output wire [31:0]               undo_pushes_state,// ... and recorded
    output wire [2:0]                ckpt_depth,
    output wire [31:0]               ckpt_takes,
    output reg  [31:0]               closes,

    // ── the recomputation handshake (the mechanism is NOT built here; a controller drives it) ──
    output wire                      replay_req,
    input  wire                      replay_ok
);

    // ═══════════════════════════════════════════════════════════════════════════════════════════
    //  ARCHITECTURAL STATE
    // ═══════════════════════════════════════════════════════════════════════════════════════════
    reg [`BRED_GPR_W-1:0]  gpr  [0:15];
    reg [`BRED_PSI_W-1:0]  psi_re, psi_im;
    reg [`BRED_ACC_W-1:0]  acc;
    reg [`BRED_BC_W-1:0]   barrier_cnt;
    reg [`BRED_PC_W-1:0]   pc;

    // §3.4's retained bank: r0 is the retained scalar, and the field image is separate state that no
    // arm's body names -- so a walked word structurally cannot reach it.
    reg [`BRED_PSI_W-1:0]  rout_re, rout_im;
    reg                    rout_valid;

    // the region breaker: the last arm-less word the forward leg executed
    reg [7:0]              brk_op;
    reg [`BRED_PC_W-1:0]   brk_word;
    reg                    brk_seen;

    // ═══════════════════════════════════════════════════════════════════════════════════════════
    //  THE UNDO FILE  (declared before use)
    // ═══════════════════════════════════════════════════════════════════════════════════════════
    reg                       u_push;
    reg [`BRED_TAG_W-1:0]     u_push_tag;
    reg [`BRED_FIELD_W-1:0]   u_push_payload;
    reg [9:0]                 u_push_bits;     // the width this arm actually spends
    reg                       u_pop, u_clear;

    // ── the deferred push (C-b): when the window is full a record is written and the window cleared,
    // then the SAME entry is pushed on the next cycle.  Deferring, never dropping, is the difference
    // between a bounded window and a lost undo state.
    // ── THE REPLAY (section 4.4's execution half) ──
    localparam RP_IDLE    = 2'd0;
    localparam RP_RESTORE = 2'd1;
    localparam RP_REPLAY  = 2'd2;
    reg [1:0]                 rp_state;
    reg [15:0]                rp_target;     // resume the walk at this word
    reg [15:0]                rp_keep_from;  // replay keeps entries only for words >= this
    reg                       rp_active;     // a replay is in progress (gates the push)
    reg [31:0]                s1_words;      // re-executed words -- section 4.4's currency
    reg [31:0]                rp_attempts;

    reg                       pend_push;
    reg [`BRED_TAG_W-1:0]     pend_tag;
    reg [`BRED_FIELD_W-1:0]   pend_payload;
    reg [9:0]                 pend_bits;
    reg                       entry_taken;     // C-a: the entry image has been written

    wire [`BRED_TAG_W-1:0]    u_pop_tag;
    wire [`BRED_FIELD_W-1:0]  u_pop_payload;
    wire [9:0]                u_pop_bits;
    wire [15:0]               u_live_bits, u_bits_peak;
    wire [31:0]               u_pops_state, u_pushes_state, u_cleared_state;
    wire                      u_push_ok, u_overflow, u_underflow, u_empty, u_full;
    wire [3:0]                u_depth;
    wire [31:0]               u_pops, u_pushes;

    bred_undo u_undo (
        .clk(clk), .rst_n(rst_n),
        .push(u_push), .push_tag(u_push_tag), .push_payload(u_push_payload),
        .push_bits(u_push_bits),
        .pop(u_pop), .clear(u_clear),
        .pop_tag(u_pop_tag), .pop_payload(u_pop_payload), .pop_bits(u_pop_bits),
        .live_bits(u_live_bits), .bits_peak(u_bits_peak),
        .push_ok(u_push_ok), .overflow(u_overflow), .underflow(u_underflow),
        .empty(u_empty), .full(u_full), .depth(u_depth),
        .pops(u_pops), .pushes(u_pushes),
        .pops_state(u_pops_state), .pushes_state(u_pushes_state),
        .cleared_state(u_cleared_state)
    );
    // the ISA's state footprint, MEASURED: what the file holds right now and its high-water mark
    assign undo_live_bits = u_live_bits;
    assign undo_bits_peak = u_bits_peak;
    assign undo_depth  = u_depth;
    assign undo_pops   = u_pops;
    assign undo_pushes = u_pushes;
    assign undo_pops_state   = u_pops_state;
    assign undo_pushes_state = u_pushes_state;

    // ═══════════════════════════════════════════════════════════════════════════════════════════
    //  THE CHECKPOINT FILE
    // ═══════════════════════════════════════════════════════════════════════════════════════════
    reg                       ck_take, ck_restore;
    reg [`BRED_FIELD_W-1:0]   ck_in_re, ck_in_im;
    reg [`BRED_GPR_W*16-1:0]  ck_in_gprs;
    wire [`BRED_FIELD_W-1:0]  ck_out_re, ck_out_im;
    wire [`BRED_GPR_W*16-1:0] ck_out_gprs;
    wire [`BRED_ACC_W-1:0]    ck_out_acc;
    wire [`BRED_PC_W-1:0]     ck_out_pc, ck_out_rbase;
    wire [`BRED_BC_W-1:0]     ck_out_bc;
    wire [7:0]                ck_out_status;
    wire                      ck_out_rev, ck_empty, ck_trap;
    wire [2:0]                ck_depth;
    wire [31:0]               ck_takes;

    bred_ckpt u_ckpt (
        .clk(clk), .rst_n(rst_n),
        .take(ck_take), .restore(ck_restore),
        .img_field_re(ck_in_re), .img_field_im(ck_in_im),
        .img_gprs(ck_in_gprs), .img_acc(acc), .img_pc(pc),
        .img_barrier(barrier_cnt), .img_status(status),
        .img_region_base(region_base), .img_rev(rev),
        .out_field_re(ck_out_re), .out_field_im(ck_out_im),
        .out_gprs(ck_out_gprs), .out_acc(ck_out_acc), .out_pc(ck_out_pc),
        .out_barrier(ck_out_bc), .out_status(ck_out_status),
        .out_region_base(ck_out_rbase), .out_rev(ck_out_rev),
        .take_ok(), .trap(ck_trap), .empty(ck_empty),
        .depth(ck_depth), .takes(ck_takes)
    );
    assign ckpt_depth = ck_depth;
    assign ckpt_takes = ck_takes;

    // C-b: the window is full and no record was taken yet for this fill
    assign replay_req = u_overflow && !replay_ok;

    // ═══════════════════════════════════════════════════════════════════════════════════════════
    //  THE FIVE STAGES
    // ═══════════════════════════════════════════════════════════════════════════════════════════
    reg [`BRED_PC_W-1:0]   id_pc, ex_pc, ma_pc, wb_pc;
    reg [`BRED_GPR_W-1:0]  id_inst, ex_inst, ma_inst, wb_inst;
    reg                    id_valid, ex_valid, ma_valid, wb_valid;

    // the walk's own path: a walked word never enters the forward datapath
    reg                    walk_drain;   // the base was reached; finish when the window is EMPTY
    reg                    walk_valid;
    reg [`BRED_PC_W-1:0]   walk_pc;
    reg [`BRED_GPR_W-1:0]  walk_inst;

    // ── ID decode ──
    wire [7:0]   d_op  = id_inst[7:0];
    wire [3:0]   d_rd  = id_inst[11:8];
    wire [3:0]   d_rs1 = id_inst[15:12];
    wire [3:0]   d_rs2 = id_inst[19:16];
    wire [11:0]  d_imm = id_inst[31:20];

    wire d_has_arm = bred_has_arm(d_op);
    wire d_breaker = bred_is_breaker(d_op, d_rd, d_rs2);
    wire d_is_hlt  = (d_op == `BOP_HLT);

    // ── the fetch address ──
    wire [`BRED_PC_W-1:0] fetch_pc = backward ? (pc - 16'd1) : pc;
    assign imem_addr = fetch_pc;

    wire at_base   = backward && (pc <= region_base);
    wire can_fetch = !halted && !at_base;

    // the WB-stage decode (combinational views of the WB word)
    wire [7:0]  ex_op  = ex_inst[7:0];   // the breaker rule needs the EX word's opcode
    wire [7:0]  wb_op  = wb_inst[7:0];
    wire [3:0]  wb_rd  = wb_inst[11:8];
    wire [3:0]  wb_rs1 = wb_inst[15:12];
    wire [3:0]  wb_rs2 = wb_inst[19:16];
    wire [11:0] wb_imm = wb_inst[31:20];
    wire        wb_has_arm = bred_has_arm(wb_op);

    // ── the odd-modular inverse the QFT arm needs: exact mod 2^32 by Hensel lifting ──
    /// Rotate a 256-bit half-field by `k` lanes (16 bits each).  A lane permutation, hence a
    /// permutation of the whole value -- which is why its inverse needs no state.
    function automatic [`BRED_PSI_W-1:0] bred_rot(input [`BRED_PSI_W-1:0] v, input [3:0] k);
        integer lane;
        begin
            for (lane = 0; lane < 16; lane = lane + 1)
                bred_rot[lane*16 +: 16] = v[((lane + 16 - k) % 16)*16 +: 16];
        end
    endfunction

    function automatic [`BRED_GPR_W-1:0] inv_odd(input [`BRED_GPR_W-1:0] a);
        reg [`BRED_GPR_W-1:0] x;
        integer i;
        begin
            x = 32'd1;                      // correct mod 2
            for (i = 0; i < 5; i = i + 1)
                x = x * (32'd2 - a * x);    // 2 -> 4 -> 16 -> 256 -> 2^32 correct bits
            inv_odd = x;
        end
    endfunction

    integer k;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc <= 16'd0;
            rev <= 1'b1;                   // armed by the loader
            backward <= 1'b0;
            region_base <= 16'd0;
            halted <= 1'b0;
            status <= `BST_OK;
            acc <= 64'd0;
            barrier_cnt <= 8'd0;
            psi_re <= {`BRED_PSI_W{1'b0}};
            psi_im <= {`BRED_PSI_W{1'b0}};
            rout_re <= {`BRED_PSI_W{1'b0}};
            rout_im <= {`BRED_PSI_W{1'b0}};
            rout_valid <= 1'b0;
            for (k = 0; k < 16; k = k + 1) gpr[k] <= 32'd0;
            id_valid <= 1'b0; ex_valid <= 1'b0; ma_valid <= 1'b0; wb_valid <= 1'b0;
            id_pc <= 0; ex_pc <= 0; ma_pc <= 0; wb_pc <= 0;
            id_inst <= 0; ex_inst <= 0; ma_inst <= 0; wb_inst <= 0;
            walk_valid <= 1'b0; walk_pc <= 0; walk_inst <= 0; walk_drain <= 1'b0;
            u_push <= 1'b0; u_pop <= 1'b0; u_clear <= 1'b0; u_push_bits <= 10'd0;
            ck_take <= 1'b0; ck_restore <= 1'b0;
            pend_push <= 1'b0; entry_taken <= 1'b0;
            rp_state <= RP_IDLE; rp_target <= 0; rp_keep_from <= 0;
            rp_active <= 1'b0;
            s1_words <= 32'd0; rp_attempts <= 32'd0;
            pend_tag <= 0; pend_payload <= 0; pend_bits <= 0;
            ck_in_re <= 0; ck_in_im <= 0; ck_in_gprs <= 0;
            closes <= 32'd0;
            step4 <= 2'd0; step4_word <= 16'd0; step4_op <= 8'd0;
            brk_seen <= 1'b0; brk_op <= 8'd0; brk_word <= 16'd0;
        end else begin
            // pulse defaults
            if (rp_state != RP_REPLAY) u_push <= 1'b0;
            u_pop   <= 1'b0;
            u_clear <= 1'b0;
            ck_take <= 1'b0;
            pend_push <= 1'b0;

            // ── C-a: THE ENTRY IMAGE ────────────────────────────────────────────────────────────
            // One record the first time the machine runs armed, so the walk can always return to the
            // region's start.  `ck_take` is a pulse; `entry_taken` keeps it to one.
            if (rev && !backward && !entry_taken) begin
                ck_take    <= 1'b1;
                ck_in_re   <= {`BRED_PSI_W{1'b0}};
                ck_in_im   <= {`BRED_PSI_W{1'b0}};
                ck_in_gprs <= 0;
                entry_taken <= 1'b1;
            end

            // ── C-b lives INSIDE the push branch below, so the fill check reads the CURRENT window
            // occupancy rather than `u_push`, which is a register a cycle behind.

            // ════════════════════════════════════════════════════════════════════════════════
            //  WB — writeback, and the only place the undo file is touched on the forward leg
            // ════════════════════════════════════════════════════════════════════════════════
            if (wb_valid) begin
                // (a) a FORWARD word with an arm RECORDS its undo state.  This happens at WB because
                // the value the arm must restore is the one the write is about to overwrite.
                // ★ DURING A REPLAY, PUSH ONLY FOR WORDS INSIDE THE KEEP WINDOW.  `wb_pc` is the word
                // being pushed, so this is word-aligned regardless of the pipeline's latency.
                if (rev && !backward && wb_has_arm
                    && (!rp_active || (wb_pc >= rp_keep_from))) begin
                    u_push         <= 1'b1;
                    u_push_tag     <= bred_arm_tag(wb_op);
                    // ★ the payload is MASKED to what the arm declares, and a zero-bit arm stores
                    // NOTHING.  Using the raw field image for all nine would be correct and would
                    // spend 512 bits for an inverse that needs none.
                    u_push_payload <= bred_arm_payload(wb_op, {psi_im, psi_re});
                    u_push_bits    <= bred_arm_state_bits(wb_op);

                    // ── C-b: THE FILL TRIGGER, in the same cycle as the push that fills the window ──
                    // `u_full` is combinational off the file's depth, so this is the CURRENT
                    // occupancy.  The file's clear branch places this entry at slot 0, so `clear &&
                    // push` yields depth 1 and nothing is dropped.  Checking `u_push` here instead
                    // would read a register one cycle behind -- measured: 9 pushes for 10 armed words.
                    // ★ ONE CYCLE AHEAD.  `u_full` is the depth NOW, but this push lands next cycle;
                    // checking `u_full` let a push that would raise the depth to 8 be issued with
                    // `clear == 0` and then be refused (measured: pulse #16 at `depth=8 clear=0` was
                    // dropped, ten armed words produced nine entries).  Firing at `MAX_WORK-1` means the
                    // clear and the push always land together.
                    if (u_full || u_depth == (`BRED_MAX_WORK - 1)) begin
                        if (!ck_trap) begin
                            ck_take    <= 1'b1;
                            ck_in_re   <= psi_re;
                            ck_in_im   <= psi_im;
                            ck_in_gprs <= gpr_dump;
                            u_clear    <= 1'b1;
                        end else begin
                            // C-c: the record file is full.  Trap rather than overwrite a record or
                            // drop the entry -- a wrong answer that looks right is the failure this
                            // ISA exists to avoid.
                            halted <= 1'b1;
                            status <= `BST_FAULT;
                        end
                    end
                end
                // (b) NO POP HERE.  A walked word does not travel through the pipeline (it has its own
                // `walk_valid` path), so a pop keyed on `wb_valid` would never fire for it -- and while
                // `backward` is high, a STALE forward word sitting in WB would pop an entry it does not
                // own.  The walk is the only consumer; see the `walk_valid` block below.
            end

            // ════════════════════════════════════════════════════════════════════════════════
            //  WALK EXECUTE — the arm's effect on architectural state
            // ════════════════════════════════════════════════════════════════════════════════
            if (walk_valid && rev && backward) begin
                // ★ DETECT BEFORE UNDOING.  A state-carrying arm whose entry is gone cannot restore
                // anything; running it would "undo" into a wrong field.  Enter RP_RESTORE instead.
                if (bred_has_arm(walk_inst[7:0]) && (bred_arm_state_bits(walk_inst[7:0]) != 0)
                    && u_empty && !ck_empty && (rp_attempts < 32)) begin
                    rp_state    <= RP_RESTORE;
                    rp_target   <= walk_pc + 16'd1;
                    rp_attempts <= rp_attempts + 32'd1;
                    walk_valid  <= 1'b0;
                end else if (bred_has_arm(walk_inst[7:0])) begin
                    // ★★ THE WALK CONSUMES ONE ENTRY PER ARM-SERVED WORD -- this is the line whose
                    // absence made `undo_pops` structurally zero.  Asserted AFTER the case reads
                    // `u_pop_payload`/`u_pop_tag` (both combinational off the top of the file), so the
                    // entry inspected is the entry popped.
                    u_pop <= 1'b1;
                    case (walk_inst[7:0])
                        `BOP_ADD:
                            // d_old = d - s : the destination holds d+s and the operand is still live
                            gpr[walk_inst[11:8]] <=
                                gpr[walk_inst[11:8]] - gpr[walk_inst[19:16]] - 32'b0;
                        `BOP_WSHIFT: begin
                            // ★ the inverse of a rotate by k is a rotate by (16 - k): a permutation,
                            // exact, no state.  This is the mechanization of rotational wave state.
                            psi_re <= bred_rot(psi_re, (4'h0 - walk_inst[23:20]) & 4'hF);
                            psi_im <= bred_rot(psi_im, (4'h0 - walk_inst[23:20]) & 4'hF);
                        end
                        `BOP_BARRIER:
                            barrier_cnt <= barrier_cnt - 8'd1;
                        `BOP_QFT: begin
                            if (walk_inst[11:8] != walk_inst[15:12]) begin
                                status <= `BST_FAULT; halted <= 1'b1;
                            end else begin
                                gpr[walk_inst[11:8]] <=
                                    gpr[walk_inst[11:8]] * inv_odd({20'd0, walk_inst[31:20]});
                            end
                        end
                        `BOP_QQ: begin
                            if (walk_inst[11:8] != walk_inst[15:12]) begin
                                status <= `BST_FAULT; halted <= 1'b1;
                            end
                            // in place, the copy is the identity
                        end
                        `BOP_WCONV: begin
                            if (u_pop_tag != `BTAG_FIELD) begin
                                // a foreign entry must be REFUSED, not unpacked: scattering another
                                // instruction's image into the field is a silently wrong answer
                                status <= `BST_FAULT; halted <= 1'b1;
                            end else begin
                                psi_re <= u_pop_payload[`BRED_PSI_W-1:0];
                                psi_im <= u_pop_payload[`BRED_FIELD_W-1:`BRED_PSI_W];
                            end
                        end
                        default: ;   // WATT/WPOOL/WNORM/QFFT: the state is consumed at WB
                    endcase
                end
            end

            // ════════════════════════════════════════════════════════════════════════════════
            //  WB — the forward write itself
            // ════════════════════════════════════════════════════════════════════════════════
            if (wb_valid && !(rev && backward)) begin
                case (wb_op)
                    `BOP_QQ:    gpr[wb_rd] <= gpr[wb_rs1];
                    `BOP_QFT:   gpr[wb_rd] <= gpr[wb_rs1] * {20'd0, wb_imm};
                    `BOP_MSP:   gpr[wb_rd] <= gpr[wb_rs1];
                    `BOP_MRT:   gpr[wb_rd] <= acc[31:0];
                    `BOP_WSHIFT: begin
                        // forward: rotate both halves of the field by k lanes
                        psi_re <= bred_rot(psi_re, wb_imm[3:0]);
                        psi_im <= bred_rot(psi_im, wb_imm[3:0]);
                    end
                    // ★ ACCUMULATE, not a three-register add.  The arm inverts `d := d + s` with
                    // `d := d - s` and needs no state because the destination is an operand.  For
                    // `rd := rs1 + rs2` with `rd != rs1` the old value is destroyed and the arm is
                    // wrong; the body and the arm must agree on the operation being undone.
                    `BOP_ADD:   gpr[wb_rd] <= gpr[wb_rd] + gpr[wb_rs2];
                    `BOP_MUL:   gpr[wb_rd] <= gpr[wb_rs1] * gpr[wb_rs2];
                    `BOP_WDOT:  begin acc <= acc + ({32'd0, gpr[wb_rs1]} * {32'd0, gpr[wb_rs2]}); end
                    `BOP_PASS:  begin
                        // §3.4's retention copy: it writes the RETAINED bank, so a walk must not undo it
                        if (wb_rd == 4'd0) begin
                            rout_re <= psi_re;
                            rout_im <= psi_im;
                            rout_valid <= 1'b1;
                        end
                        gpr[wb_rd] <= gpr[wb_rs1];
                    end
                    `BOP_BARRIER: barrier_cnt <= barrier_cnt + 8'd1;
                    `BOP_HLT:     begin
                        // ── THE REGION CLOSE ──
                        if (rev && !backward) begin
                            backward     <= 1'b1;
                            region_base <= region_base;
                            pc           <= wb_pc + 16'd1;   // the walk starts just below the close
                            closes       <= closes + 32'd1;
                            // §3.2(4)'s claim, computed from what the region actually contained
                            if (u_depth == 0)       step4 <= 2'd1;   // NoWalk
                            else if (!brk_seen)     step4 <= 2'd2;   // Exact
                            else begin
                                step4 <= 2'd3;                        // Bounded
                                step4_word <= brk_word;
                                step4_op   <= brk_op;
                            end
                            brk_seen <= 1'b0;
                        end else begin
                            rev    <= 1'b0;
                            halted <= 1'b1;
                            status <= `BST_HALT;
                        end
                    end
                    default: ;
                endcase
            end

            // ════════════════════════════════════════════════════════════════════════════════
            //  THE REPLAY
            // ════════════════════════════════════════════════════════════════════════════════
            if (rp_state == RP_RESTORE) begin
                // latch the oldest record and start re-executing from its word
                psi_re <= ck_out_re[`BRED_PSI_W-1:0];
                psi_im <= ck_out_im[`BRED_PSI_W-1:0];
                acc    <= ck_out_acc;
                pc     <= ck_out_pc;
                backward <= 1'b0;
                // ★ THE KEEP THRESHOLD IS A WORD, NOT A COUNT OF CYCLES.  Entries are kept only for
                // words at or after this; the write-back push is gated on its own `wb_pc`, so the
                // four-to-five-cycle pipeline lag cannot misalign the decision.
                rp_keep_from <= (rp_target > ck_out_pc + (`BRED_MAX_WORK - 1))
                                ? rp_target - (`BRED_MAX_WORK - 1) : ck_out_pc;
                rp_active <= 1'b1;
                // ★ FLUSH THE STAGES.  The replay is a fresh forward pass; the ID/EX/MA/WB registers still
                // hold the words the walk was cycling through, and those stale words reach write-back
                // during the first cycles of the replay and push entries for words the replay never
                // asked for.  Clearing the valid bits is what makes the replay start from the anchor.
                id_valid <= 1'b0; ex_valid <= 1'b0; ma_valid <= 1'b0; wb_valid <= 1'b0;
                walk_valid <= 1'b0;
                rp_state <= RP_REPLAY;
                u_clear  <= 1'b1;
                // ★ DO NOT POP THE ANCHOR.  `ck_out_*` is combinational off the oldest record, so the
                // image can be latched without consuming it.  Asserting `ck_restore` here popped one
                // record per round, so a four-record file allowed four rounds and then left the walk
                // with nothing to replay from -- measured: 16 arms, `s1 = 4`, `pops_state = 3 of 16`.
                // Keeping the anchor is what lets the replay ITERATE, which is what a region longer
                // than the window needs.
                walk_drain <= 1'b0;
            end else if (rp_state == RP_REPLAY) begin
                // one word per cycle out of the accelerator's own datapath
                if (pc >= rp_target) begin
                    rp_state  <= RP_IDLE;
                    rp_active <= 1'b0;
                    backward  <= 1'b1;
                    pc        <= rp_target;      // the walk resumes just below the word that asked
                end else begin
                    s1_words <= s1_words + 32'd1;
                    // the per-cycle decrement is gone: suppression is decided by the word below
                    pc <= pc + 16'd1;
                end
            end

            // ── the drain: finish only when the window is EMPTY ──
            //
            // `!u_pop` is part of the condition and it is load-bearing: `u_pop` is a pulse that is high
            // during the cycle AFTER the last word dispatches, so for one cycle the drain observes
            // `depth==1` while the final pop is already in flight.  Without the guard the machine
            // declared `under-consumption` on its own correct walk (measured: `status=0xee` with
            // `depth=0 pops=3` one cycle later).
            if (walk_drain && !walk_valid && !u_pop) begin
                // ★ AN EMPTY WINDOW IS NOT ENOUGH.  A checkpoint clears the window, so `depth == 0`
                // after a clear says nothing about whether the region was restored.  Measured on
                // program D: 10 `add`s, 2 fill triggers, `pops=1` and the machine reported `BST_HALT`
                // -- a success code over a region where nine writes were still applied.
                //
                // The invariant is `pops >= pushes`: every armed word pushed one entry and the walk must
                // have consumed one per armed word.  A shortfall means entries were cleared by a
                // checkpoint and the replay that would regenerate them is not built, so the machine
                // faults rather than returning a plausible wrong state.
                // ★ STATE-CARRYING ENTRIES ONLY.  `pops >= pushes` counted the zero-bit arms too, so a
                // region whose arms all have exact inverses faulted although it had been restored
                // perfectly (measured: program D, ten `add`s, `pops=1`).  An `add` needs no entry, so a
                // shortfall of zero-bit entries is not a restoration failure.
                // ★ A SUCCESS CODE NEEDS EVIDENCE THAT A WALK HAPPENED.  The sweep found a third
                // instance of the same over-claim at W = 2: ten state-carrying arms, `pops_state = 0`
                // (the walk never consumed one), and `status = 0xFF`.  The checkpoint file had filled
                // before the walk could start, and the clean branch was reachable anyway.
                //
                // So a clean close now also requires that, if any state-carrying entry was recorded, at
                // least one was consumed.  That is the minimum evidence a walk occurred.
                if (u_depth == 0 && ((u_pops_state + u_cleared_state) >= u_pushes_state)
                    && ((u_pushes_state == 0) || (u_pops_state > 0))) begin
                    rev         <= 1'b0;
                    backward    <= 1'b0;
                    halted      <= 1'b1;
                    status      <= `BST_HALT;
                    region_base <= 16'd0;
                    walk_drain  <= 1'b0;
                end else begin
                    // the base was reached with entries still in the file: the walk under-consumed,
                    // which is a wrong answer dressed as a finished region.  Report, do not hide.
                    halted     <= 1'b1;
                    status     <= `BST_FAULT;
                    walk_drain <= 1'b0;
                end
            end

            // ════════════════════════════════════════════════════════════════════════════════
            //  ID/EX/MA/WB — advance
            // ════════════════════════════════════════════════════════════════════════════════
            wb_valid <= ma_valid;  wb_pc <= ma_pc;  wb_inst <= ma_inst;
            ma_valid <= ex_valid;  ma_pc <= ex_pc;  ma_inst <= ex_inst;
            ex_valid <= id_valid;  ex_pc <= id_pc;  ex_inst <= id_inst;

            // ID → EX: record a region breaker at the stage where the opcode is known.
            // ★ `HLT` IS EXCLUDED, and this is a design point, not a special case: `HLT` is the
            // region's BOUNDARY.  Counting it as a breaker made `step4_word` report the close word
            // (`word=5 op=0xFF`) and made every region `Bounded` by construction -- measured.  §3.3
            // capability 2's rule is about words the walk must UNDO; the close word is not one.
            if (ex_valid && rev && !backward && ex_op != `BOP_HLT && bred_is_breaker(
                    ex_inst[7:0], ex_inst[11:8], ex_inst[19:16])) begin
                brk_seen <= 1'b1;
                brk_op   <= ex_inst[7:0];
                brk_word <= ex_pc;
            end

            // the walk has its own single-stage path: fetch at the cursor, dispatch next cycle
            if (rev && backward && can_fetch && !walk_valid) begin
                walk_valid <= 1'b1;
                walk_pc    <= fetch_pc;
                walk_inst  <= imem_rdata;
                if (fetch_pc > region_base) pc <= fetch_pc; else pc <= region_base;
            end else if (walk_valid) begin
                walk_valid <= 1'b0;
                // ★ REACHING THE BASE ONLY STOPS FETCHING.  §3.2 step (4) requires the window to be
                // EMPTY before the region can be called restored, and `u_pop` is a pulse that lands one
                // edge after the dispatch -- so halting on `at_base` alone left the last entry in the
                // window (measured: `at halt: undo_depth=1 pops=2`).  The machine now finishes on the
                // DRAIN, and reports a fault if it reaches the base with entries still un-dispensed,
                // because that means the walk missed a word rather than that the region is restored.
                if (at_base || pc <= region_base) walk_drain <= 1'b1;
            end else begin
                // the FORWARD fetch
                if (!halted && !backward && (pc < 16'hFFF0)) begin
                    id_valid <= 1'b1;
                    id_pc    <= pc;
                    id_inst  <= imem_rdata;
                    pc       <= pc + 16'd1;
                end else if (!backward) begin
                    id_valid <= 1'b0;
                    // MODEL A: pc exhausted closes the region
                    if (CLOSE_MODEL == `BRED_CLOSE_PCEXH && rev) begin
                        backward <= 1'b1;
                        closes   <= closes + 32'd1;
                        if (u_depth == 0)     step4 <= 2'd1;
                        else if (!brk_seen)   step4 <= 2'd2;
                        else begin
                            step4 <= 2'd3; step4_word <= brk_word; step4_op <= brk_op;
                        end
                        brk_seen <= 1'b0;
                    end else begin
                        halted <= 1'b1; status <= `BST_HALT;
                    end
                end
            end

            // ════════════════════════════════════════════════════════════════════════════════
            //  ★ THE CHECKPOINT TRAP HAS FINAL AUTHORITY
            //
            // In a single always block the LAST non-blocking assignment wins.  The trap branch sits early
            // (inside the write-back push), so a later branch could overwrite its `BST_FAULT` with a
            // success code -- measured at W = 2: `trap=1` at cycle 10, `halted` at 11, and the run
            // reported `0xFF`, a success over an exhausted checkpoint file.
            //
            // Rather than reorder the earlier branch (which fixes this instance and leaves the next one
            // open), the trap is asserted here, after every other assignment.  A machine out of records
            // cannot claim a region, and no other branch may say otherwise.
            // ════════════════════════════════════════════════════════════════════════════════
            if (ck_trap) begin
                halted <= 1'b1;
                status <= `BST_FAULT;
            end

            // ════════════════════════════════════════════════════════════════════════════════
            //  ★★ THE POST-HOC GUARD: NO SUCCESS CODE WITHOUT A WALK
            //
            // `BOP_HLT`'s second branch sets `BST_HALT` directly, without passing the drain, so neither
            // the drain's `pops_state >= pushes_state` nor the "evidence a walk happened" clause can see
            // it.  Measured: regions of 32, 48 and 64 state-carrying arms reported `0xFF` with
            // `pops_state = 0` and **identical cycle counts** -- the machine halted on an `HLT` it
            // re-encountered during a replay, before walking.
            //
            // Rather than hunt a fourth bypass, this check is written to hold for ANY path: one cycle
            // after a halt, a success status with recorded state-carrying entries and none consumed is
            // corrected to a fault.  A success code with no walk behind it is the one thing this machine
            // may not emit.
            // ════════════════════════════════════════════════════════════════════════════════
            if (halted && (status == `BST_HALT) && (u_pushes_state > 0) && (u_pops_state == 0)) begin
                status <= `BST_FAULT;
            end
        end
    end

    // ── the decode helpers used inside the always block ──



    // ── dumps ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            gpr_dump <= 0; psi_re_dump <= 0; psi_im_dump <= 0; acc_dump <= 0;
        end else begin
            for (k = 0; k < 16; k = k + 1) gpr_dump[k*32 +: 32] <= gpr[k];
            psi_re_dump <= rout_valid ? rout_re : psi_re;
            psi_im_dump <= rout_valid ? rout_im : psi_im;
            acc_dump    <= acc;
        end
    end

endmodule
