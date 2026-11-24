`timescale 1ns/1ps
// tb_emram_ctrl_v2.v — emram_ctrl_v2 写入-验证-重试闭环验证
// Weave Summer: D-PLA-S3

module tb_emram_ctrl_v2;

    reg         clk;
    reg         rst_n;
    reg  [47:0] addr;
    reg  [63:0] data_in;
    reg         read_en;
    reg         write_en;
    reg         stt_write_en;
    reg  [2:0]  region_sel;
    reg  [7:0]  stt_spin;
    wire [63:0] data_out;
    wire [7:0]  region_out;
    wire [2:0]  storage_class;
    wire        done;
    wire [7:0]  energy_pj;
    wire [7:0]  debug;

    reg  [7:0]  G_target_code;
    reg  [7:0]  pwm_width_ns;
    reg  [1:0]  precision_mode;
    reg  [3:0]  max_retries;
    wire [7:0]  G_current_out;
    wire [3:0]  retry_count;
    wire        verify_pass;
    wire        verify_fail;
    wire [15:0] cell_wear_cycles;
    wire [7:0]  energy_accumulated;

    integer     test_id;
    integer     cycle;
    integer     pass_cnt;
    integer     fail_cnt;

    emram_ctrl_v2 u_dut (
        .clk(clk), .rst_n(rst_n),
        .addr(addr), .data_in(data_in),
        .read_en(read_en), .write_en(write_en), .stt_write_en(stt_write_en),
        .region_sel(region_sel), .stt_spin(stt_spin),
        .data_out(data_out), .region_out(region_out),
        .storage_class(storage_class), .done(done),
        .energy_pj(energy_pj), .debug(debug),
        .G_target_code(G_target_code), .pwm_width_ns(pwm_width_ns),
        .precision_mode(precision_mode), .max_retries(max_retries),
        .G_current_out(G_current_out), .retry_count(retry_count),
        .verify_pass(verify_pass), .verify_fail(verify_fail),
        .cell_wear_cycles(cell_wear_cycles),
        .energy_accumulated(energy_accumulated),
        .vcma_write_en(), .vcma_voltage()
    );

    always #5 clk = ~clk;

    task wait_done;
        begin
            cycle = 0;
            while (!done && cycle < 100) begin
                @(posedge clk);
                cycle = cycle + 1;
            end
            if (cycle >= 100) begin
                $display("  [TIMEOUT] Test=%0d", test_id);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    task check;
        input integer cond;
        begin
            if (cond) begin
                $display("  [PASS] Test=%0d", test_id);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] Test=%0d", test_id);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    initial begin
        $display("============================================================");
        $display(" tb_emram_ctrl_v2 — Write-Verify-Retry Closed Loop Test");
        $display(" Weave Summer: D-PLA-S3");
        $display("============================================================");

        pass_cnt = 0;
        fail_cnt = 0;
        clk = 0;
        rst_n = 0;
        read_en = 0;
        write_en = 0;
        stt_write_en = 0;
        addr = 48'd0;
        data_in = 64'd0;
        region_sel = 3'd0;
        stt_spin = 8'd0;
        G_target_code = 8'd0;
        pwm_width_ns = 8'd0;
        precision_mode = 2'd0;
        max_retries = 4'd15;

        #20 rst_n = 1;
        #20;

        // ─── Test 1: Standard READ ───
        test_id = 1;
        $display("\n[Test %0d] Standard READ via Region 0 (QUANTUM)", test_id);
        addr = 48'h000001;
        read_en = 1;
        #10;
        wait_done;
        check(done);
        check(region_out[2:0] == 3'd0);
        read_en = 0;
        #10;

        // ─── Test 2: Direct WRITE (v1 compat) ───
        test_id = 2;
        $display("\n[Test %0d] Direct WRITE (v1 compat)", test_id);
        addr = 48'h000010;
        data_in = {48'd0, 8'hA5, 8'd0};
        write_en = 1;
        #10;
        wait_done;
        check(done);
        check(energy_pj >= 8'd20 && energy_pj <= 8'd40);
        write_en = 0;
        #10;
        addr = 48'h000010;
        read_en = 1;
        #10;
        wait_done;
        check(data_out[7:0] == 8'hA5);
        read_en = 0;
        #10;

        // ─── Test 3: Coarse PWM Write (target = multiple of 16) ───
        test_id = 3;
        $display("\n[Test %0d] Coarse PWM: G=0->192, precision=3, retries=15", test_id);
        addr = 48'h000020;
        G_target_code = 8'd192;   // 192 = 16 × 12, exact step match
        pwm_width_ns = 8'd30;
        precision_mode = 2'd3;
        max_retries = 4'd15;
        stt_write_en = 1;
        #10;
        wait_done;
        check(done);
        check(verify_pass);
        check((G_current_out >= 8'd190) && (G_current_out <= 8'd194));
        check(retry_count <= 4'd12);
        stt_write_en = 0;
        #10;

        // ─── Test 4: Micro PWM Write (target = multiple of 2) ───
        test_id = 4;
        $display("\n[Test %0d] Micro PWM: G=0->24, precision=0, retries=15", test_id);
        addr = 48'h000025;
        G_target_code = 8'd24;    // 24 = 2 × 12, exact step match
        pwm_width_ns = 8'd5;
        precision_mode = 2'd0;
        max_retries = 4'd15;
        stt_write_en = 1;
        #10;
        wait_done;
        check(done);
        check(verify_pass);
        check((G_current_out >= 8'd22) && (G_current_out <= 8'd26));
        stt_write_en = 0;
        #10;

        // ─── Test 5: Retry Exhaustion ───
        test_id = 5;
        $display("\n[Test %0d] Retry Exhaustion: G=0->10, max_retries=1, precision=0", test_id);
        addr = 48'h000030;
        G_target_code = 8'd10;
        pwm_width_ns = 8'd5;
        precision_mode = 2'd0;
        max_retries = 4'd1;       // 2 steps won't reach 10
        stt_write_en = 1;
        #10;
        wait_done;
        check(done);
        check(verify_fail);
        check(retry_count >= 4'd1);
        check(~verify_pass);
        stt_write_en = 0;
        #10;

        // ─── Test 6: Hysteresis — close target ───
        test_id = 6;
        $display("\n[Test %0d] Hysteresis: G=0->6, precision=0, retries=8", test_id);
        addr = 48'h000035;
        G_target_code = 8'd6;     // 2×3 → exact match
        pwm_width_ns = 8'd5;
        precision_mode = 2'd0;
        max_retries = 4'd8;
        stt_write_en = 1;
        #10;
        wait_done;
        check(verify_pass);
        check(~verify_fail);
        stt_write_en = 0;
        #10;

        // ─── Test 7: Energy Accumulation ───
        test_id = 7;
        $display("\n[Test %0d] Energy Accumulation, fine mode (±4)", test_id);
        addr = 48'h000040;
        G_target_code = 8'd40;    // 4×10 → exact match
        pwm_width_ns = 8'd10;
        precision_mode = 2'd1;
        max_retries = 4'd15;
        stt_write_en = 1;
        #10;
        wait_done;
        check(done);
        check(verify_pass);
        check(energy_accumulated > 8'd0);
        check(energy_pj == energy_accumulated);
        stt_write_en = 0;
        #10;

        // ─── Test 8: Boundary — AP state (G=0) ───
        test_id = 8;
        $display("\n[Test %0d] Boundary: Write to G=0 (AP) from G=~64", test_id);
        addr = 48'h000050;
        // First set to mid value via direct write
        write_en = 1;
        data_in = {48'd0, 8'd64, 8'd0};
        #10;
        wait_done;
        write_en = 0;
        #5;
        // Now STT write to AP
        G_target_code = 8'd0;
        pwm_width_ns = 8'd20;
        precision_mode = 2'd2;
        max_retries = 4'd15;
        stt_write_en = 1;
        #10;
        wait_done;
        check(done);
        check(verify_pass);
        check(G_current_out <= 8'd2);
        stt_write_en = 0;
        #10;

        // ─── Test 9: Adaptive Precision Cascade ───
        test_id = 9;
        $display("\n[Test %0d] Adaptive: coarse(G=192) then micro(G=128)", test_id);
        addr = 48'h000060;
        // Stage 1: coarse to 192
        G_target_code = 8'd192;
        pwm_width_ns = 8'd30;
        precision_mode = 2'd3;
        max_retries = 4'd15;
        stt_write_en = 1;
        #10;
        wait_done;
        check(verify_pass);
        stt_write_en = 0;
        #5;
        // Stage 2: micro to 128 (from ~192, needs ~32 steps down at ±2 = 16 iterations)
        G_target_code = 8'd128;    // 192→128, diff=64, ±2 per step, 32 iterations
        pwm_width_ns = 8'd5;
        precision_mode = 2'd0;
        max_retries = 4'd15;       // NOT enough! 15×2=30 < 64
        stt_write_en = 1;
        #10;
        wait_done;
        check(verify_fail);         // Expect failure since 15 retries isn't enough
        stt_write_en = 0;
        #10;

        // ─── Test 10: Wear Counter + End-to-End Read-back ───
        test_id = 10;
        $display("\n[Test %0d] Wear Counter + Read-back verification", test_id);
        addr = 48'h000020;
        read_en = 1;
        #10;
        wait_done;
        $display("  cell_wear_cycles=%0d, data_out=0x%02X", cell_wear_cycles, data_out[7:0]);
        check(cell_wear_cycles > 16'd0);
        check(cell_wear_cycles <= 16'd50);
        check(data_out[7:0] == 8'd192);   // Confirm Test3 coarse write persisted
        read_en = 0;
        #10;

        // ─── Summary ───
        $display("\n============================================================");
        $display("  RESULT: PASS=%0d  FAIL=%0d  TOTAL=%0d", pass_cnt, fail_cnt, pass_cnt + fail_cnt);
        $display("============================================================");
        if (fail_cnt == 0)
            $display("  ALL TESTS PASSED");
        else
            $display("  %0d TESTS FAILED", fail_cnt);
        $display("============================================================");

        $finish;
    end

    always @(posedge clk) begin
        if (done) begin
            $display("  [DONE] debug=0x%02X, energy=%0dpJ, G_out=%0d, retries=%0d, pass=%b, fail=%b",
                     debug, energy_accumulated, G_current_out, retry_count,
                     verify_pass, verify_fail);
        end
    end

endmodule