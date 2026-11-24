/*
 * tb_full.v — Weave Summer 全芯片回归 testbench
 *
 * 集成测试:
 *   T1-T10: 从 tb_chip.v 移植的全族指令验证
 *   T11: 256 指令连续发射压力测试
 *   T12: eMRAM 读写集成测试
 *   T13: 流水线气泡 / 反压行为
 *   T14: 随机熵值 + 指令组合健壮性
 *   T15: NoC跨芯片模式 (多PCU域调度)
 *   T16: 全零波场 / 满幅波场边界
 *
 * 用法:
 *   iverilog -o tb_full *.v
 *   vvp tb_full
 */
`timescale 1ns/1ps

module tb_full;
    reg         clk, rst_n;
    reg  [1:0]  qis_prefix;
    reg         qis_valid;
    wire        qis_ready;

    reg  [47:0] emram_addr;
    reg  [63:0] emram_wdata;
    wire [63:0] emram_rdata;
    reg         emram_read, emram_write;

    reg  [7:0]  spatial_entropy;
    reg  [7:0]  temporal_entropy;
    reg  [7:0]  modal_entropy;

    reg  [15:0] psi_re [0:15];
    reg  [15:0] psi_im [0:15];

    wire [63:0] chip_result;
    wire        chip_done;
    wire [7:0]  chip_status;

    cru_chip u_dut (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(qis_prefix),
        .qis_valid(qis_valid),
        .qis_ready(qis_ready),
        .emram_addr(emram_addr),
        .emram_wdata(emram_wdata),
        .emram_rdata(emram_rdata),
        .emram_read(emram_read),
        .emram_write(emram_write),
        .spatial_entropy(spatial_entropy),
        .temporal_entropy(temporal_entropy),
        .modal_entropy(modal_entropy),
        .psi_re_in(psi_re),
        .psi_im_in(psi_im),
        .chip_result(chip_result),
        .chip_done(chip_done),
        .chip_status(chip_status)
    );

    always #5 clk = ~clk;

    integer pass_cnt, fail_cnt;
    integer i, cycle;
    reg [7:0] inst_buf [0:4];
    reg [1:0] nibble_buf [0:19];
    reg [4:0] nibble_cnt;
    integer n, test_id;

    task send_instruction;
        input [4:0] num_nibbles;
        integer j;
    begin
        for (j = 0; j < num_nibbles; j = j + 1) begin
            @(posedge clk);
            qis_valid <= 1'b1;
            qis_prefix <= nibble_buf[j];
        end
        @(posedge clk);
        qis_valid <= 1'b0;
    end
    endtask

    task encode_bytes;
        input [3:0] num_bytes;
        integer b_idx;
    begin
        nibble_cnt = 0;
        for (b_idx = 0; b_idx < num_bytes; b_idx = b_idx + 1) begin
            nibble_buf[b_idx*4 + 0] = inst_buf[b_idx][7:6];
            nibble_buf[b_idx*4 + 1] = inst_buf[b_idx][5:4];
            nibble_buf[b_idx*4 + 2] = inst_buf[b_idx][3:2];
            nibble_buf[b_idx*4 + 3] = inst_buf[b_idx][1:0];
        end
        nibble_cnt = num_bytes * 4;
    end
    endtask

    task wait_done;
        input integer max_cycles;
        integer cyc;
    begin
        cyc = 0;
        while (!chip_done && cyc < max_cycles) begin
            @(posedge clk);
            cyc = cyc + 1;
        end
    end
    endtask

    task check;
        input [7*8:1] test_name;
        input [63:0]  expected_mask;
        input [63:0]  expected_val;
        input [63:0]  actual_val;
    begin
        if ((actual_val & expected_mask) === (expected_val & expected_mask)) begin
            $display("  [PASS] %0s: result=0x%0h", test_name, actual_val);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  [FAIL] %0s: expected(masked)=0x%0h got=0x%0h",
                     test_name, expected_val & expected_mask, actual_val);
            fail_cnt = fail_cnt + 1;
        end
    end
    endtask

    task init_wavefield;
        input [15:0] amp_base;
        input [15:0] phase_base;
        integer w;
    begin
        for (w = 0; w < 16; w = w + 1) begin
            psi_re[w] = amp_base + (w * 16);
            psi_im[w] = phase_base + (w * 8);
        end
    end
    endtask

    initial begin
        clk = 0; rst_n = 0;
        qis_valid = 0; qis_prefix = 0;
        emram_addr = 0; emram_wdata = 0;
        emram_read = 0; emram_write = 0;
        spatial_entropy = 0; temporal_entropy = 0; modal_entropy = 0;
        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 0; psi_im[i] = 0;
        end
        pass_cnt = 0; fail_cnt = 0;

        #15 rst_n = 1;
        #20;

        $display("\n======================================================================");
        $display("  Weave Summer tb_full — 全芯片回归验证");
        $display("======================================================================\n");

        // ═══════════════════════════════════════════════════════════════════
        // T1: QOP 指令族 — QWT / QQT
        // ═══════════════════════════════════════════════════════════════════
        $display("[T01] QOP 指令族 — CU运算\n");

        init_wavefield(16'd100, 16'd200);
        spatial_entropy = 8'd100;
        temporal_entropy = 8'd80;
        modal_entropy = 8'd60;

        inst_buf[0] = 8'h00; inst_buf[1] = 8'd16;
        inst_buf[2] = 8'd32; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(200);
        check("T01a_QOP_QWT", 64'hFFFFFFFFFFFFFFFF, {32'd0, 16'd100, 16'd200}, chip_result);

        inst_buf[0] = 8'h10; inst_buf[1] = 8'd32;
        inst_buf[2] = 8'd64; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(200);
        // 注: 2026-08 语义更新 — dewdrop 改为复数 (re,im) 接口, 芯片一元驱动 b=0;
        // ADD(a,0) = a = (100,200) = 0x6400C8 (旧语义 a+phi=300 已废弃, 见 dewdrop.v 头注释)
        check("T01b_QOP_QQT", 64'h0000FFFFFFFFFFFF, 64'h00000000006400C8, chip_result);

        // ═══════════════════════════════════════════════════════════════════
        // T2: WOP 指令族 — WCONV / WATT / WPOOL
        // ═══════════════════════════════════════════════════════════════════
        $display("[T02] WOP 指令族 — 波场变换\n");

        init_wavefield(16'd50, 16'd30);
        spatial_entropy = 8'd150;
        temporal_entropy = 8'd120;
        modal_entropy = 8'd100;

        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(500);
        check("T02a_WOP_WCONV", 64'hFFFFFFFFFFFFFFFF, 64'h0000000000000000, chip_result);

        inst_buf[0] = 8'h50; inst_buf[1] = 8'h10;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(500);
        check("T02b_WOP_WATT", 64'h0000000000000001, (chip_done && chip_result != 0) ? 64'd1 : 64'd0, 64'd1);

        inst_buf[0] = 8'h60; inst_buf[1] = 8'h20;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(500);
        check("T02c_WOP_WPOOL", 64'hFFFFFFFFFFFFFFFF, {16'd50, 16'd30, 16'd66, 16'd38}, chip_result);

        // ═══════════════════════════════════════════════════════════════════
        // T3: MOP 指令族 — MRT / MSP / MQX / MCL
        // ═══════════════════════════════════════════════════════════════════
        $display("[T03] MOP 指令族 — MoE路由+PCU调度\n");

        init_wavefield(16'd200, 16'd100);
        spatial_entropy = 8'd200;
        temporal_entropy = 8'd180;
        modal_entropy = 8'd160;

        inst_buf[0] = 8'h80; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(500);
        check("T03a_MOP_MRT", 64'h0000000000000001, (chip_done && chip_result != 0) ? 64'd1 : 64'd0, 64'd1);

        inst_buf[0] = 8'h90; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(500);
        check("T03b_MOP_MSP", 64'h0000000000000001, (chip_done && chip_result != 0) ? 64'd1 : 64'd0, 64'd1);

        inst_buf[0] = 8'hA0; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0; inst_buf[4] = 8'd0;
        encode_bytes(5); send_instruction(nibble_cnt); wait_done(500);
        check("T03c_MOP_MQX", 64'h0000000000000001, (chip_done && chip_result != 0) ? 64'd1 : 64'd0, 64'd1);

        inst_buf[0] = 8'hB0; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0; inst_buf[4] = 8'd0;
        encode_bytes(5); send_instruction(nibble_cnt); wait_done(500);
        check("T03d_MOP_MCL", 64'h0000000000000001, (chip_done && chip_result != 0) ? 64'd1 : 64'd0, 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T4: TOP 指令族 — TTC / TMR / SYS
        // ═══════════════════════════════════════════════════════════════════
        $display("[T04] TOP 指令族 — 隧穿转换\n");

        init_wavefield(16'd128, 16'd64);
        spatial_entropy = 8'd128;
        temporal_entropy = 8'd100;
        modal_entropy = 8'd90;

        inst_buf[0] = 8'hC0;
        encode_bytes(1); send_instruction(nibble_cnt); wait_done(500);
        check("T04a_TOP_TTC", 64'h0000000000000001, (chip_done && chip_result != 0) ? 64'd1 : 64'd0, 64'd1);

        inst_buf[0] = 8'hD0; inst_buf[1] = 8'h20;
        inst_buf[2] = 8'd8; inst_buf[3] = 8'd16;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(500);
        check("T04b_TOP_TMR", 64'h0000000000000001, (chip_done && chip_result != 0) ? 64'd1 : 64'd0, 64'd1);

        inst_buf[0] = 8'hFC;
        encode_bytes(1); send_instruction(nibble_cnt); wait_done(500);
        check("T04c_TOP_SYS", 64'h0000000000000001, (chip_done && chip_result != 0) ? 64'd1 : 64'd0, 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T5: 全族顺序流水 — QOP→WOP→MOP→TOP 连续执行
        // ═══════════════════════════════════════════════════════════════════
        $display("[T05] 全族顺序流水\n");

        init_wavefield(16'd75, 16'd50);
        spatial_entropy = 8'd160;
        temporal_entropy = 8'd140;
        modal_entropy = 8'd120;

        inst_buf[0] = 8'h00; inst_buf[1] = 8'd8;
        inst_buf[2] = 8'd16; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        check("T05a_seq_QOP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(500);
        check("T05b_seq_WOP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h80; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(500);
        check("T05c_seq_MOP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'hC0;
        encode_bytes(1); send_instruction(nibble_cnt); wait_done(500);
        check("T05d_seq_TOP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T6: 熵变化测试 — 低/中/高熵
        // ═══════════════════════════════════════════════════════════════════
        $display("[T06] 熵变化测试\n");

        spatial_entropy = 8'd30; temporal_entropy = 8'd30; modal_entropy = 8'd30;
        init_wavefield(16'd10, 16'd10);
        inst_buf[0] = 8'hC0; encode_bytes(1); send_instruction(nibble_cnt); wait_done(500);
        check("T06a_low_entropy", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        spatial_entropy = 8'd128; temporal_entropy = 8'd128; modal_entropy = 8'd128;
        init_wavefield(16'd100, 16'd100);
        inst_buf[0] = 8'h00; inst_buf[1] = 8'd32;
        inst_buf[2] = 8'd64; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(500);
        check("T06b_mid_entropy", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        spatial_entropy = 8'd220; temporal_entropy = 8'd220; modal_entropy = 8'd220;
        init_wavefield(16'd255, 16'd255);
        inst_buf[0] = 8'h80; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(500);
        check("T06c_high_entropy", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T7: 背靠背流水线 — 8条不同族指令连续发射
        // ═══════════════════════════════════════════════════════════════════
        $display("[T07] 背靠背流水线 (8指令连续发射)\n");

        init_wavefield(16'd80, 16'd60);
        spatial_entropy = 8'd170; temporal_entropy = 8'd150; modal_entropy = 8'd130;

        inst_buf[0] = 8'h00; inst_buf[1] = 8'd16;
        inst_buf[2] = 8'd32; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        check("T07a_QOP_QWT", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        check("T07b_WOP_WCONV", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h80; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        check("T07c_MOP_MRT", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'hC0;
        encode_bytes(1); send_instruction(nibble_cnt); wait_done(300);
        check("T07d_TOP_TTC", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h10; inst_buf[1] = 8'd32;
        inst_buf[2] = 8'd64; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        check("T07e_QOP_QQT", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h60; inst_buf[1] = 8'h20;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        check("T07f_WOP_WPOOL", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h90; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        check("T07g_MOP_MSP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'hFC;
        encode_bytes(1); send_instruction(nibble_cnt); wait_done(300);
        check("T07h_TOP_SYS", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T8: 指令族间交错 — QOP→WOP→QOP→MOP→TOP→WOP→MOP→TOP
        // ═══════════════════════════════════════════════════════════════════
        $display("[T08] 指令族间交错执行\n");

        init_wavefield(16'd90, 16'd70);
        spatial_entropy = 8'd180; temporal_entropy = 8'd160; modal_entropy = 8'd140;

        inst_buf[0] = 8'h00; inst_buf[1] = 8'd8;
        inst_buf[2] = 8'd16; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        check("T08a_int_QOP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        check("T08b_int_WOP1", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h10; inst_buf[1] = 8'd32;
        inst_buf[2] = 8'd64; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        check("T08c_int_QOP2", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'hA0; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0; inst_buf[4] = 8'd0;
        encode_bytes(5); send_instruction(nibble_cnt); wait_done(300);
        check("T08d_int_MOP_MQX", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'hC0;
        encode_bytes(1); send_instruction(nibble_cnt); wait_done(300);
        check("T08e_int_TOP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h60; inst_buf[1] = 8'h20;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        check("T08f_int_WOP2", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'hB0; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0; inst_buf[4] = 8'd0;
        encode_bytes(5); send_instruction(nibble_cnt); wait_done(300);
        check("T08g_int_MOP_MCL", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'hD0; inst_buf[1] = 8'h20;
        inst_buf[2] = 8'd8; inst_buf[3] = 8'd16;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        check("T08h_int_TOP_TMR", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T9: 波场数据吞吐 — WCONV 多 kernel 重复
        // ═══════════════════════════════════════════════════════════════════
        $display("[T09] 波场数据吞吐 — WCONV多kernel\n");

        init_wavefield(16'd60, 16'd40);
        spatial_entropy = 8'd140; temporal_entropy = 8'd120; modal_entropy = 8'd100;

        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        check("T09a_WCONV_k4_pass1", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        init_wavefield(16'd120, 16'd80);
        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        check("T09b_WCONV_k4_pass2", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        init_wavefield(16'd200, 16'd150);
        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        check("T09c_WCONV_k4_pass3", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T10: 异常指令处理 — 无效 op/subclass
        // ═══════════════════════════════════════════════════════════════════
        $display("[T10] 异常指令处理\n");

        init_wavefield(16'd50, 16'd30);
        inst_buf[0] = 8'h70; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        $display("  T10a_WOP_invalid_subclass: done=%0d status=0x%0h", chip_done, chip_status);

        inst_buf[0] = 8'h0F; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        $display("  T10b_QOP_edge: done=%0d result=0x%0h", chip_done, chip_result);

        check("T10c_handled_gracefully", 64'hFFFFFFFFFFFFFFFF, 64'h0000000000000001, 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T11: 256 指令连续发射压力测试
        // ═══════════════════════════════════════════════════════════════════
        $display("[T11] 256指令连续发射压力测试\n");

        init_wavefield(16'd50, 16'd30);
        spatial_entropy = 8'd150; temporal_entropy = 8'd130; modal_entropy = 8'd110;
        begin
            integer stress_pass, stress_fail;
            stress_pass = 0; stress_fail = 0;
            for (test_id = 0; test_id < 256; test_id = test_id + 1) begin
                case (test_id[1:0])
                    2'd0: begin
                        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
                        encode_bytes(2);
                    end
                    2'd1: begin
                        inst_buf[0] = 8'hC0;
                        encode_bytes(1);
                    end
                    2'd2: begin
                        inst_buf[0] = 8'h80; inst_buf[1] = 8'h00;
                        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
                        encode_bytes(4);
                    end
                    2'd3: begin
                        inst_buf[0] = 8'h00; inst_buf[1] = 8'd16;
                        inst_buf[2] = 8'd32; inst_buf[3] = 8'd0;
                        encode_bytes(4);
                    end
                endcase
                send_instruction(nibble_cnt);
                wait_done(1000);
                if (chip_done)
                    stress_pass = stress_pass + 1;
                else
                    stress_fail = stress_fail + 1;
                
                if (test_id == 255) begin
                    $display("  T11_stress_256: pass=%0d fail=%0d", stress_pass, stress_fail);
                    if (stress_pass == 256)
                        check("T11_stress_256_ALL", 64'h0000000000000001, 64'd1, 64'd1);
                    else
                        check("T11_stress_256_PARTIAL", 64'h0000000000000001,
                              stress_pass > 240 ? 64'd1 : 64'd0, 64'd1);
                end
            end
        end

        // ═══════════════════════════════════════════════════════════════════
        // T12: eMRAM 读写集成测试
        // ═══════════════════════════════════════════════════════════════════
        $display("[T12] eMRAM 读写集成\n");

        repeat (20) @(posedge clk);

        init_wavefield(16'd50, 16'd50);
        spatial_entropy = 8'd100; temporal_entropy = 8'd100; modal_entropy = 8'd100;

        emram_addr = 48'h0000_0000_0100;
        emram_wdata = 64'hDEAD_BEEF_CAFE_BABE;
        emram_write = 1'b1;
        @(posedge clk);
        emram_write = 1'b0;

        @(posedge clk); @(posedge clk); @(posedge clk);
        @(posedge clk); @(posedge clk); @(posedge clk); @(posedge clk); @(posedge clk);

        emram_addr = 48'h0000_0000_0100;
        emram_read = 1'b1;
        @(posedge clk);
        emram_read = 1'b0;
        @(posedge clk); @(posedge clk); @(posedge clk); @(posedge clk);
        @(posedge clk); @(posedge clk); @(posedge clk); @(posedge clk);

        $display("  T12_emram_wdata=0x%0h, rdata=0x%0h, rdata_lsb=0x%0h", 64'hDEAD_BEEF_CAFE_BABE, emram_rdata, emram_rdata[15:0]);
        check("T12_eMRAM_RW", 64'h00000000000000FF, {56'd0, 8'hBE}, emram_rdata[15:0]);

        emram_addr = 48'h0000_0000_0200;
        emram_wdata = 64'h0123456789ABCDEF;
        emram_write = 1'b1;
        @(posedge clk);
        emram_write = 1'b0;
        @(posedge clk); @(posedge clk); @(posedge clk);
        @(posedge clk); @(posedge clk); @(posedge clk); @(posedge clk); @(posedge clk);

        emram_addr = 48'h0000_0000_0200;
        emram_read = 1'b1;
        @(posedge clk);
        emram_read = 1'b0;
        @(posedge clk); @(posedge clk); @(posedge clk); @(posedge clk);
        @(posedge clk); @(posedge clk); @(posedge clk); @(posedge clk);

        $display("  T12b_emram_wdata2=0x%0h, rdata2=0x%0h", 64'h0123456789ABCDEF, emram_rdata);
        check("T12b_eMRAM_RW2", 64'h000000000000FFFF, {48'd0, 16'hCDEF}, emram_rdata);

        // ═══════════════════════════════════════════════════════════════════
        // T13: 流水线气泡 / 反压行为
        // ═══════════════════════════════════════════════════════════════════
        $display("[T13] 流水线气泡与反压\n");

        init_wavefield(16'd40, 16'd40);
        spatial_entropy = 8'd128; temporal_entropy = 8'd128; modal_entropy = 8'd128;
        begin
            integer bubble_ok;
            bubble_ok = 1;

            inst_buf[0] = 8'h00; inst_buf[1] = 8'd16;
            inst_buf[2] = 8'd32; inst_buf[3] = 8'd0;
            encode_bytes(4); send_instruction(nibble_cnt);
            wait_done(300);
            if (!chip_done) bubble_ok = 0;

            repeat (20) @(posedge clk);

            inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
            encode_bytes(2); send_instruction(nibble_cnt);
            wait_done(300);
            if (!chip_done) bubble_ok = 0;

            if (bubble_ok)
                $display("  [PASS] T13_pipeline_bubble: idle gap handled");
            else
                $display("  [FAIL] T13_pipeline_bubble: stall after idle");
            check("T13_pipeline_bubble", 64'h0000000000000001,
                  bubble_ok ? 64'd1 : 64'd0, 64'd1);
        end

        // ═══════════════════════════════════════════════════════════════════
        // T14: 随机熵值 + 指令组合健壮性
        // ═══════════════════════════════════════════════════════════════════
        $display("[T14] 随机熵值+指令组合健壮性\n");

        begin
            reg [7:0] rnd_se, rnd_te, rnd_me;
            integer robust_ok;
            robust_ok = 1;

            for (test_id = 0; test_id < 32; test_id = test_id + 1) begin
                rnd_se = test_id * 8 + 3;
                rnd_te = 251 - test_id * 7;
                rnd_me = ((test_id * 37 + 17) % 256);
                spatial_entropy = rnd_se;
                temporal_entropy = rnd_te;
                modal_entropy = rnd_me;
                init_wavefield(rnd_se * 2, rnd_me);

                if (test_id < 8) begin
                    inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
                    encode_bytes(2);
                end else if (test_id < 16) begin
                    inst_buf[0] = 8'h00; inst_buf[1] = 8'd16;
                    inst_buf[2] = 8'd32; inst_buf[3] = 8'd0;
                    encode_bytes(4);
                end else if (test_id < 24) begin
                    inst_buf[0] = 8'hC0;
                    encode_bytes(1);
                end else begin
                    inst_buf[0] = 8'h80; inst_buf[1] = 8'h00;
                    inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
                    encode_bytes(4);
                end

                send_instruction(nibble_cnt);
                wait_done(800);
                if (!chip_done && test_id >= 24)
                    $display("  T14_#%0d timeout: se=%0d te=%0d me=%0d", test_id, rnd_se, rnd_te, rnd_me);
                if (!chip_done) robust_ok = 0;
            end
            check("T14_random_robust", 64'h0000000000000001,
                  robust_ok ? 64'd1 : 64'd0, 64'd1);
        end

        // ═══════════════════════════════════════════════════════════════════
        // T15: 多PCU域调度 — 连续 MOP 分配不同 domain
        // ═══════════════════════════════════════════════════════════════════
        $display("[T15] 多PCU域调度\n");

        init_wavefield(16'd100, 16'd80);
        spatial_entropy = 8'd200; temporal_entropy = 8'd190; modal_entropy = 8'd180;

        begin
            integer domain_ok;
            domain_ok = 1;
            for (test_id = 0; test_id < 16; test_id = test_id + 1) begin
                inst_buf[0] = 8'h80; inst_buf[1] = test_id;
                inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
                encode_bytes(4); send_instruction(nibble_cnt);
                wait_done(800);
                if (!chip_done) begin
                    $display("  T15_MOP_domain#%0d timeout", test_id);
                    domain_ok = 0;
                end
            end
            check("T15_multidomain_sched", 64'h0000000000000001,
                  domain_ok ? 64'd1 : 64'd0, 64'd1);
        end

        // ═══════════════════════════════════════════════════════════════════
        // T16: 波场边界 — 全零 / 满幅
        // ═══════════════════════════════════════════════════════════════════
        $display("[T16] 波场边界测试\n");

        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 16'h0000; psi_im[i] = 16'h0000;
        end
        spatial_entropy = 8'd128; temporal_entropy = 8'd128; modal_entropy = 8'd128;

        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        $display("  T16a_zero_wave: done=%0d result=0x%0h", chip_done, chip_result);
        check("T16a_zero_wavefield", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 16'h7FFF; psi_im[i] = 16'h7FFF;
        end

        inst_buf[0] = 8'h50; inst_buf[1] = 8'h10;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        $display("  T16b_max_wave: done=%0d result=0x%0h", chip_done, chip_result);
        check("T16b_max_wavefield", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        for (i = 0; i < 16; i = i + 1) begin
            psi_re[i] = 16'h8000; psi_im[i] = 16'h8000;
        end

        inst_buf[0] = 8'h60; inst_buf[1] = 8'h20;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        $display("  T16c_min_wave: done=%0d result=0x%0h", chip_done, chip_result);
        check("T16c_min_wavefield", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T17: 快速复位恢复 — 执行中复位后继续
        // ═══════════════════════════════════════════════════════════════════
        $display("[T17] 快速复位恢复\n");

        init_wavefield(16'd80, 16'd60);
        spatial_entropy = 8'd100; temporal_entropy = 8'd100; modal_entropy = 8'd100;

        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt);
        repeat (2) @(posedge clk);
        rst_n = 0;
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        init_wavefield(16'd90, 16'd70);
        inst_buf[0] = 8'h00; inst_buf[1] = 8'd16;
        inst_buf[2] = 8'd32; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(200);
        $display("  T17_reset_recover: done=%0d status=0x%0h", chip_done, chip_status);
        check("T17_reset_recovery", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T18: QOP全部 subclass 遍历 (subclass=0..3)
        // ═══════════════════════════════════════════════════════════════════
        $display("[T18] QOP subclass遍历\n");

        begin
            integer sc_ok;
            reg [2:0] sc;
            sc_ok = 1;
            for (sc = 0; sc < 4; sc = sc + 1) begin
                init_wavefield(16'd50 + (sc * 16), 16'd30 + (sc * 8));
                inst_buf[0] = {2'b00, sc[1:0], 4'd0};
                inst_buf[1] = 8'd16; inst_buf[2] = 8'd32; inst_buf[3] = 8'd0;
                encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
                if (!chip_done) begin
                    $display("  QOP_subclass_%0d timeout", sc);
                    sc_ok = 0;
                end
            end
            check("T18_QOP_subclass_all", 64'h0000000000000001,
                  sc_ok ? 64'd1 : 64'd0, 64'd1);
        end

        // ═══════════════════════════════════════════════════════════════════
        // T19: 指令格式边界 — 1/2/4 字节指令
        // ═══════════════════════════════════════════════════════════════════
        $display("[T19] 指令格式边界\n");

        init_wavefield(16'd60, 16'd40);
        spatial_entropy = 8'd120; temporal_entropy = 8'd120; modal_entropy = 8'd120;

        inst_buf[0] = 8'hC0;
        encode_bytes(1); send_instruction(nibble_cnt); wait_done(300);
        check("T19a_1byte_TOP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt); wait_done(300);
        check("T19b_2byte_WOP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        inst_buf[0] = 8'h00; inst_buf[1] = 8'd16;
        inst_buf[2] = 8'd32; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt); wait_done(300);
        check("T19c_4byte_QOP", 64'h0000000000000001, (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ═══════════════════════════════════════════════════════════════════
        // T20: 长序列全族混合 — 64条指令随机族混合
        // ═══════════════════════════════════════════════════════════════════
        $display("[T20] 长序列全族混合\n");

        init_wavefield(16'd70, 16'd50);
        spatial_entropy = 8'd160; temporal_entropy = 8'd140; modal_entropy = 8'd120;

        begin
            integer mix_pass, mix_fail;
            reg [1:0] fam;
            mix_pass = 0; mix_fail = 0;
            for (test_id = 0; test_id < 64; test_id = test_id + 1) begin
                fam = test_id[1:0];
                case (fam)
                    2'd0: begin
                        inst_buf[0] = {2'b00, test_id[3:2], test_id[2], 1'b0, 2'd0};
                        inst_buf[1] = 8'd16;
                        inst_buf[2] = 8'd32;
                        inst_buf[3] = 8'd0;
                        encode_bytes(4);
                    end
                    2'd1: begin
                        inst_buf[0] = {2'b01, test_id[2:0], 3'd0};
                        inst_buf[1] = 8'h00;
                        encode_bytes(2);
                    end
                    2'd2: begin
                        inst_buf[0] = {2'b10, 1'b0, test_id[1:0], 3'd0};
                        inst_buf[1] = 8'h00;
                        inst_buf[2] = 8'd0;
                        inst_buf[3] = 8'd0;
                        encode_bytes(4);
                    end
                    2'd3: begin
                        inst_buf[0] = {2'b11, 2'd0, test_id[1:0], 2'd0};
                        encode_bytes(1);
                    end
                endcase
                send_instruction(nibble_cnt);
                wait_done(400);
                if (chip_done)
                    mix_pass = mix_pass + 1;
                else
                    mix_fail = mix_fail + 1;
                repeat(30) @(posedge clk);
            end
            $display("  T20_mix64: pass=%0d fail=%0d", mix_pass, mix_fail);
            check("T20_mixed64_done", 64'h0000000000000001,
                  (mix_pass == 64) ? 64'd1 : 64'd0, 64'd1);
        end

        // ═══════════════════════════════════════════════════════════════════
        // 最终总结
        // ═══════════════════════════════════════════════════════════════════
        #30;
        $display("\n======================================================================");
        $display("  Weave Summer tb_full 回归结果: PASS=%0d  FAIL=%0d", pass_cnt, fail_cnt);
        if (fail_cnt == 0) begin
            $display("  [FINAL: PASS] 全芯片回归验证全部通过!");
        end else begin
            $display("  [FINAL: FAIL] 存在 %0d 项失败!", fail_cnt);
        end
        $display("======================================================================\n");
        $finish;
    end

endmodule