`timescale 1ns/1ps
// tb_cru.v — decoder+CU+tunnel 联调 Testbench
//
// 覆盖:
//   S1: QOP指令 → cricket_v2 decode → dewdrop CU compute → cru_tunnel TTC
//   S2: WOP指令 → cricket_v2 decode → stream WAVE compute (空操作验证)
//   S3: TOP指令 → cricket_v2 decode → cru_tunnel TMR
//   S4: CU多种操作码 (op=0/1/2/3)
//   S5: 连续多指令流水 (非流水线并发, 顺序执行)
//
// 用法:
//   iverilog -g2012 -o tb_cru.out cricket_v2.v dewdrop.v cru_tunnel.v tb_cru.v
//   vvp tb_cru.out
module tb_cru;

    reg clk, rst_n;

    // ── cricket_v2 接口 ──
    reg  [1:0]  prefix_in;
    reg         prefix_valid;
    wire        prefix_ready;
    reg         direct_inst_valid;
    reg  [1:0]  direct_inst_family;
    reg  [2:0]  direct_inst_subclass;
    reg  [7:0]  direct_inst_opA;
    reg  [7:0]  direct_inst_opB;
    reg  [7:0]  direct_inst_opC;
    wire        inst_valid;
    wire [1:0]  inst_family;
    wire [2:0]  inst_subclass;
    wire [7:0]  inst_opA, inst_opB, inst_opC;
    wire [7:0]  debug_state;

    cricket_v2 u_decoder (
        .clk(clk), .rst_n(rst_n),
        .prefix_in(prefix_in),
        .prefix_valid(prefix_valid),
        .prefix_ready(prefix_ready),
        .direct_inst_valid(direct_inst_valid),
        .direct_inst_family(direct_inst_family),
        .direct_inst_subclass(direct_inst_subclass),
        .direct_inst_opA(direct_inst_opA),
        .direct_inst_opB(direct_inst_opB),
        .direct_inst_opC(direct_inst_opC),
        .inst_valid(inst_valid),
        .inst_family(inst_family),
        .inst_subclass(inst_subclass),
        .inst_opA(inst_opA),
        .inst_opB(inst_opB),
        .inst_opC(inst_opC),
        .debug_state(debug_state)
    );

    // ── dewdrop CU 接口 ──
    reg         cu_vld;
    reg  [15:0] cu_a_in, cu_phi_in;
    reg  [15:0] cu_b_re, cu_b_im;   // 2026-08: 新复数接口第二操作数
    reg  [2:0]  cu_op;
    wire        cu_rdy;
    wire [15:0] cu_a_out, cu_phi_out;
    wire        cu_done;

    dewdrop u_cu (
        .clk(clk), .rst_n(rst_n),
        .a_re(cu_a_in),      // 一元映射: (a_in, phi_in) 视为复数 (re, im)
        .a_im(cu_phi_in),
        .b_re(cu_b_re),
        .b_im(cu_b_im),
        .op(cu_op),
        .vld(cu_vld),
        .rdy(cu_rdy),
        .out_re(cu_a_out),
        .out_im(cu_phi_out),
        .done(cu_done)
    );

    // ── cru_tunnel 接口 ──
    reg         tunnel_op_valid;
    reg  [1:0]  tunnel_op_code;
    reg  [15:0] tunnel_qr_in, tunnel_qi_in;
    wire [15:0] tunnel_qr_out, tunnel_qi_out;
    wire        tunnel_done;
    reg  [7:0]  barrier_h, barrier_w;
    wire [7:0]  tunnel_current;
    wire [2:0]  tunnel_precision;
    wire [7:0]  tunnel_dbg;

    cru_tunnel u_tunnel (
        .clk(clk), .rst_n(rst_n),
        .op_valid(tunnel_op_valid),
        .op_code(tunnel_op_code),
        .q_in_re(tunnel_qr_in),
        .q_in_im(tunnel_qi_in),
        .q_out_re(tunnel_qr_out),
        .q_out_im(tunnel_qi_out),
        .done(tunnel_done),
        .barrier_h(barrier_h),
        .barrier_w(barrier_w),
        .tunnel_current(tunnel_current),
        .precision(tunnel_precision),
        .debug(tunnel_dbg)
    );

    always #5 clk = ~clk;

    integer pass_cnt, fail_cnt, cyc;

    // ── Direct instruction helper ──
    task send_direct;
        input [1:0] fam;
        input [2:0] sub;
        input [7:0] opA, opB, opC;
        begin
            // 2026-08: 等待前一条 direct 指令的 timer 排空 (prefix_ready 回到 1), 否则会被丢弃
            wait (u_decoder.prefix_ready == 1);
            @(posedge clk); #1;
            direct_inst_valid   = 1;
            direct_inst_family  = fam;
            direct_inst_subclass = sub;
            direct_inst_opA     = opA;
            direct_inst_opB     = opB;
            direct_inst_opC     = opC;
            @(posedge clk); #1;
            direct_inst_valid   = 0;
        end
    endtask

    // ── Wait for decoder output ──
    task wait_decode;
        begin
            cyc = 0;
            while (!inst_valid && cyc < 20) begin
                @(posedge clk); cyc = cyc + 1;
            end
        end
    endtask

    initial begin
        clk = 0; rst_n = 0;
        pass_cnt = 0; fail_cnt = 0;
        prefix_in = 0; prefix_valid = 0;
        direct_inst_valid = 0;
        cu_vld = 0; cu_a_in = 0; cu_phi_in = 0; cu_b_re = 0; cu_b_im = 0; cu_op = 0;
        tunnel_op_valid = 0; tunnel_op_code = 0;
        tunnel_qr_in = 0; tunnel_qi_in = 0;
        barrier_h = 8'd64; barrier_w = 8'd64;

        repeat (4) @(posedge clk);
        rst_n = 1;
        repeat (4) @(posedge clk);

        $display("============================================================");
        $display("  tb_cru: decoder+CU+tunnel 联调");
        $display("  cricket_v2 → dewdrop → cru_tunnel 端到端验证");
        $display("============================================================");

        // ═══════════════════════════════════════════
        // S1: Direct QOP → CU compute → Tunnel TTC
        // ═══════════════════════════════════════════
        begin
            $display("\n--- S1: QOP→CU(ADD)→Tunnel(TTC) ---");
            // Step 1: Send QOP direct instruction (family=0, subclass=0)
            send_direct(2'd0, 3'd0, 8'd10, 8'd20, 8'd0);
            wait_decode();

            if (inst_valid && inst_family === 2'd0) begin
                $display("  [PASS] S1a: QOP decoded fam=%0d sub=%0d opA=%0d opB=%0d",
                         inst_family, inst_subclass, inst_opA, inst_opB);

                // Step 2: Feed CU with decoded operands
                @(posedge clk);
                cu_a_in  = inst_opA;
                cu_phi_in = inst_opB;
                cu_b_re  = inst_opB;  // 2026-08 新复数语义: (a_re,a_im)+(b_re,b_im), b_re=opB 保持 10+20=30 意图
                cu_b_im  = 0;
                cu_op    = 3'd1;  // ADD
                cu_vld   = 1;
                @(posedge clk);
                cu_vld   = 0;

                cyc = 0;
                while (!cu_done && cyc < 10) begin
                    @(posedge clk); cyc = cyc + 1;
                end

                if (cu_done && cu_a_out == 16'd30) begin
                    $display("  [PASS] S1b: CU ADD 10+20=%0d", cu_a_out);

                    // Step 3: Feed CU result to tunnel TTC
                    @(posedge clk);
                    tunnel_op_valid = 1;
                    tunnel_op_code  = 2'd0;
                    tunnel_qr_in    = cu_a_out;
                    tunnel_qi_in    = cu_phi_out;
                    @(posedge clk);
                    tunnel_op_valid = 0;

                    cyc = 0;
                    while (!tunnel_done && cyc < 10) begin
                        @(posedge clk); cyc = cyc + 1;
                    end

                    if (tunnel_done) begin
                        $display("  [PASS] S1c: Tunnel TTC done qr_out=0x%04X qi_out=0x%04X",
                                 tunnel_qr_out, tunnel_qi_out);
                        pass_cnt = pass_cnt + 1;
                    end else begin
                        $display("  [FAIL] S1c: Tunnel timeout");
                        fail_cnt = fail_cnt + 1;
                    end
                end else begin
                    $display("  [FAIL] S1b: CU expected 30 got %0d", cu_a_out);
                    fail_cnt = fail_cnt + 1;
                end
            end else begin
                $display("  [FAIL] S1a: QOP decode failed");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ═══════════════════════════════════════════
        // S2: Direct WOP → (no CU, wave only)
        // ═══════════════════════════════════════════
        begin
            $display("\n--- S2: WOP family decode only ---");
            send_direct(2'd1, 3'd0, 8'd0, 8'd0, 8'd0);
            wait_decode();

            if (inst_valid && inst_family === 2'd1) begin
                $display("  [PASS] S2: WOP decoded fam=%0d sub=%0d", inst_family, inst_subclass);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] S2: WOP decode failed");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ═══════════════════════════════════════════
        // S3: Direct TOP → Tunnel TMR
        // ═══════════════════════════════════════════
        begin
            $display("\n--- S3: TOP→Tunnel(TMR) ---");
            send_direct(2'd3, 3'd1, 8'd100, 8'd200, 8'd0);
            wait_decode();

            if (inst_valid && inst_family === 2'd3) begin
                $display("  [PASS] S3a: TOP decoded fam=%0d sub=%0d opA=%0d opB=%0d",
                         inst_family, inst_subclass, inst_opA, inst_opB);

                @(posedge clk);
                tunnel_op_valid = 1;
                tunnel_op_code  = 2'd1;  // TMR
                tunnel_qr_in    = inst_opA;
                tunnel_qi_in    = inst_opB;
                @(posedge clk);
                tunnel_op_valid = 0;

                cyc = 0;
                while (!tunnel_done && cyc < 10) begin
                    @(posedge clk); cyc = cyc + 1;
                end

                if (tunnel_done) begin
                    $display("  [PASS] S3b: Tunnel TMR done qr=0x%04X qi=0x%04X",
                             tunnel_qr_out, tunnel_qi_out);
                    pass_cnt = pass_cnt + 1;
                end else begin
                    $display("  [FAIL] S3b: Tunnel timeout");
                    fail_cnt = fail_cnt + 1;
                end
            end else begin
                $display("  [FAIL] S3a: TOP decode failed");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ═══════════════════════════════════════════
        // S4: CU all opcodes (0=PASS, 1=ADD, 2=MUL, 3=MAX)
        // ═══════════════════════════════════════════
        begin
            $display("\n--- S4: CU All Opcodes ---");
            // op=0: PASS (a_out = a_in)
            cu_a_in = 42; cu_phi_in = 99; cu_op = 0;
            @(posedge clk); cu_vld = 1;
            @(posedge clk); cu_vld = 0;
            @(posedge clk);
            if (cu_done && cu_a_out == 42) begin
                $display("  [PASS] S4a: CU op=0 PASS a_out=%0d", cu_a_out);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] S4a: CU op=0 expected 42 got %0d", cu_a_out);
                fail_cnt = fail_cnt + 1;
            end

            // op=2: MUL (a_out = a*phi >> 8)
            cu_a_in = 128; cu_phi_in = 0; cu_b_re = 128; cu_b_im = 0; cu_op = 2;  // 2026-08 新语义: (128,0)*(128,0)>>8=(64,0)
            @(posedge clk); cu_vld = 1;
            @(posedge clk); cu_vld = 0;
            @(posedge clk);
            if (cu_done && cu_a_out == 64) begin
                $display("  [PASS] S4b: CU op=2 MUL 128*128>>8=%0d", cu_a_out);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] S4b: CU op=2 expected 64 got %0d", cu_a_out);
                fail_cnt = fail_cnt + 1;
            end

            // op=3: MAX (a_out = max(a,phi))
            cu_a_in = 50; cu_phi_in = 0; cu_b_re = 100; cu_b_im = 0; cu_op = 3;  // 2026-08 新语义: max(|(50,0)|,|(100,0)|)=(100,0)
            @(posedge clk); cu_vld = 1;
            @(posedge clk); cu_vld = 0;
            @(posedge clk);
            if (cu_done && cu_a_out == 100) begin
                $display("  [PASS] S4c: CU op=3 MAX(50,100)=%0d", cu_a_out);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] S4c: CU op=3 expected 100 got %0d", cu_a_out);
                fail_cnt = fail_cnt + 1;
            end
        end

        // ═══════════════════════════════════════════
        // S5: Tunnel TQC (op_code=2)
        // ═══════════════════════════════════════════
        begin
            $display("\n--- S5: Tunnel TQC coupling ---");
            tunnel_op_valid = 1;
            tunnel_op_code  = 2'd2;  // TQC
            tunnel_qr_in    = 16'd100;
            tunnel_qi_in    = 16'd50;
            @(posedge clk);
            tunnel_op_valid = 0;

            cyc = 0;
            while (!tunnel_done && cyc < 10) begin
                @(posedge clk); cyc = cyc + 1;
            end

            if (tunnel_done) begin
                $display("  [PASS] S5: Tunnel TQC done qr=0x%04X qi=0x%04X cur=%0d",
                         tunnel_qr_out, tunnel_qi_out, tunnel_current);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] S5: Tunnel TQC timeout");
                fail_cnt = fail_cnt + 1;
            end
        end

        // ═══════════════════════════════════════════
        // Summary
        // ═══════════════════════════════════════════
        $display("");
        $display("============================================================");
        $display("  tb_cru: decoder+CU+tunnel Results");
        if (fail_cnt == 0)
            $display("  [FINAL: PASS] All %0d tests passed (%0d/%0d)", pass_cnt, pass_cnt, pass_cnt + fail_cnt);
        else
            $display("  [FINAL: FAIL] PASS=%0d FAIL=%0d", pass_cnt, fail_cnt);
        $display("============================================================");
        $finish;
    end

endmodule