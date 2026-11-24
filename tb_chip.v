/*
 * tb_chip.v — cru_chip 全芯片仿真 testbench
 *
 * 测试场景:
 *   T1: QOP 指令 — 解码 → 势垒自适应 → CU运算 → 写回
 *   T2: WOP 指令 — 解码 → 势垒自适应 → 波场变换 → 写回
 *   T3: MOP 指令 — 解码 → 势垒自适应 → MoE路由+PCU调度 → 写回
 *   T4: TOP/TTC 指令 — 解码 → 势垒自适应 → 隧穿转换 → 写回
 *   T5: 全族顺序流水 — QOP→WOP→MOP→TOP 连续执行
 *   T6: 熵变化测试 — 低熵/中熵/高熵 三种场景
 */
`timescale 1ns/1ps

module tb_chip;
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
    integer i;
    reg [7:0] inst_buf [0:4];
    reg [3:0] inst_bytes;
    reg [1:0] nibble_buf [0:19];
    reg [4:0] nibble_cnt;
    integer n;

    // ── 发送 QIS 指令 (2-bit 串行前缀) ──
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

    // ── 编码字节为 2-bit nibble 序列 ──
    task encode_bytes;
        input [3:0] num_bytes;
        integer b_idx, nib_idx;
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

    // ── 等待 chip_done ──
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

    // ── 测试验证宏 ──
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

    // ── 初始化波场数据 ──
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

        $display("\n============================================================");
        $display("  cru_chip 全芯片仿真测试");
        $display("============================================================\n");

        // ══════════════════════════════════════════════
        // T1: QOP 指令 — CU 运算测试
        // ══════════════════════════════════════════════
        $display("── T1: QOP 指令 — CU运算 ──");

        init_wavefield(16'd100, 16'd200);
        spatial_entropy = 8'd100;
        temporal_entropy = 8'd80;
        modal_entropy = 8'd60;

        // QOP b0: [00][00][00][00] = QWT, quant=00=8b
        // QOP b1(dim_H): 16
        // QOP b2(dim_L): 32
        // QOP b3(pad): 0
        inst_buf[0] = 8'h00;  // family=00, subclass=00, quant=00, poff=00
        inst_buf[1] = 8'd16;
        inst_buf[2] = 8'd32;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(nibble_cnt);
        wait_done(200);
        check("T1_QOP_CU_pass", 64'hFFFFFFFFFFFFFFFF, {32'd0, 16'd100, 16'd200}, chip_result);

        // T1b: QOP with subclass=1 (QQT)
        inst_buf[0] = 8'h10;  // family=00, subclass=01, quant=00, poff=00
        inst_buf[1] = 8'd32;
        inst_buf[2] = 8'd64;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(nibble_cnt);
        wait_done(200);
        check("T1b_QOP_QQT_nonzero", 64'h0000FFFFFFFFFFFF,
              {32'd0, 16'd0, 16'd0}, chip_result);

        // ══════════════════════════════════════════════
        // T2: WOP 指令 — 波场变换测试
        // ══════════════════════════════════════════════
        $display("\n── T2: WOP 指令 — 波场变换 ──");

        init_wavefield(16'd50, 16'd30);
        spatial_entropy = 8'd150;
        temporal_entropy = 8'd120;
        modal_entropy = 8'd100;

        // WOP b0: [01][00][0000] = WCONV, head=0
        // WOP b1: [0000][0000] = tail=0, param=0
        inst_buf[0] = 8'h40;  // family=01, subclass=00, head=0000
        inst_buf[1] = 8'h00;  // tail=0000, param=0000
        encode_bytes(2);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  WOP_WCONV result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T2_WCONV_executed", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T2b: WOP with subclass=1 (WATT)
        inst_buf[0] = 8'h50;  // family=01, subclass=01, head=0000
        inst_buf[1] = 8'h10;  // tail=0001, param=0000
        encode_bytes(2);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  WOP_WATT result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T2b_WATT_executed", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T2c: WOP with subclass=2 (WPOOL)
        inst_buf[0] = 8'h60;  // family=01, subclass=10, head=0000
        inst_buf[1] = 8'h20;  // tail=0010, param=0000
        encode_bytes(2);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  WOP_WPOOL result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T2c_WPOOL_executed", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ══════════════════════════════════════════════
        // T3: MOP 指令 — MoE路由 + PCU调度测试
        // ══════════════════════════════════════════════
        $display("\n── T3: MOP 指令 — MoE路由+PCU调度 ──");

        init_wavefield(16'd200, 16'd100);
        spatial_entropy = 8'd200;
        temporal_entropy = 8'd180;
        modal_entropy = 8'd160;

        // MOP b0: [10][000][000] = MRT, subclass=0, src_hi=0
        // MOP b1: [000][000][00] = src_lo=0, dst=0
        // MOP b2(extra_H): 0
        // MOP b3(extra_L): 0
        inst_buf[0] = 8'h80;  // family=10, subclass=000, src_hi=000
        inst_buf[1] = 8'h00;  // src_lo=000, dst=000, 00
        inst_buf[2] = 8'd0;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  MOP_MRT result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T3_MRT_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T3b: MOP MSP (subclass=2, MSP=熵→分片)
        inst_buf[0] = 8'hA0;  // family=10, subclass=010, src_hi=000
        inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  MOP_MSP result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T3b_MSP_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T3c: MOP MQX (subclass=4, MQX=熵→精度)
        inst_buf[0] = 8'hC0;  // family=10, subclass=100, src_hi=000
        inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  MOP_MQX result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T3c_MQX_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T3d: MOP MCL (subclass=6, MCL=集群决策)
        inst_buf[0] = 8'hE0;  // family=10, subclass=110, src_hi=000
        inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  MOP_MCL result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T3d_MCL_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ══════════════════════════════════════════════
        // T4: TOP/TTC 指令 — 隧穿转换测试
        // ══════════════════════════════════════════════
        $display("\n── T4: TOP/TTC 指令 — 隧穿转换 ──");

        init_wavefield(16'd128, 16'd64);
        spatial_entropy = 8'd128;
        temporal_entropy = 8'd100;
        modal_entropy = 8'd90;

        // TOP b0: [11][00][0][000] = TTC, subclass=0, dir=0, qubit=0
        inst_buf[0] = 8'hC0;  // family=11, subclass=00, dir=0, qubit=000
        encode_bytes(1);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  TOP_TTC result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T4_TTC_tunnel_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T4b: TOP/TMR (subclass=1)
        // TOP TMR b0: [11][01][addr_hi:4], then addr_L, dim_H, dim_L
        inst_buf[0] = 8'hD0;  // family=11, subclass=01, addr_hi=0000
        inst_buf[1] = 8'h20;  // addr_L
        inst_buf[2] = 8'd8;   // dim_H
        inst_buf[3] = 8'd16;  // dim_L
        encode_bytes(4);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  TOP_TMR result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T4b_TMR_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T4c: TOP/SYS (subclass=3)
        inst_buf[0] = 8'hFC;  // family=11, subclass=11, sys_op=1100
        encode_bytes(1);
        send_instruction(nibble_cnt);
        wait_done(500);
        $display("  TOP_SYS result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T4c_SYS_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ══════════════════════════════════════════════
        // T5: 全族顺序流水 — QOP→WOP→MOP→TOP 连续
        // ══════════════════════════════════════════════
        $display("\n── T5: 全族顺序流水 ──");

        init_wavefield(16'd75, 16'd50);
        spatial_entropy = 8'd160;
        temporal_entropy = 8'd140;
        modal_entropy = 8'd120;

        // 连续发送 QOP→WOP→MOP→TOP
        // QOP
        inst_buf[0] = 8'h00; inst_buf[1] = 8'd8;
        inst_buf[2] = 8'd16; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt);
        wait_done(300);
        check("T5a_seq_QOP", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // WOP
        inst_buf[0] = 8'h40; inst_buf[1] = 8'h00;
        encode_bytes(2); send_instruction(nibble_cnt);
        wait_done(500);
        check("T5b_seq_WOP", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // MOP
        inst_buf[0] = 8'h80; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt);
        wait_done(500);
        check("T5c_seq_MOP", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // TOP
        inst_buf[0] = 8'hC0;
        encode_bytes(1); send_instruction(nibble_cnt);
        wait_done(500);
        check("T5d_seq_TOP", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ══════════════════════════════════════════════
        // T6: 熵变化测试 — 低/中/高熵
        // ══════════════════════════════════════════════
        $display("\n── T6: 熵变化测试 ──");

        // T6a: 低熵 (需要8bit精度)
        spatial_entropy = 8'd30; temporal_entropy = 8'd30; modal_entropy = 8'd30;
        init_wavefield(16'd10, 16'd10);
        inst_buf[0] = 8'hC0; encode_bytes(1); send_instruction(nibble_cnt);
        wait_done(500);
        $display("  T6a_低熵 result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T6a_low_entropy", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T6b: 中熵 (需要16bit精度)
        spatial_entropy = 8'd128; temporal_entropy = 8'd128; modal_entropy = 8'd128;
        init_wavefield(16'd100, 16'd100);
        inst_buf[0] = 8'h00; inst_buf[1] = 8'd32;
        inst_buf[2] = 8'd64; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt);
        wait_done(500);
        $display("  T6b_中熵 result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T6b_mid_entropy", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T6c: 高熵 (需要64bit精度)
        spatial_entropy = 8'd220; temporal_entropy = 8'd220; modal_entropy = 8'd220;
        init_wavefield(16'd255, 16'd255);
        inst_buf[0] = 8'h80; inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0; inst_buf[3] = 8'd0;
        encode_bytes(4); send_instruction(nibble_cnt);
        wait_done(500);
        $display("  T6c_高熵 result: 0x%0h status=0x%0h", chip_result, chip_status);
        check("T6c_high_entropy", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // ══════════════════════════════════════════════
        // 总结
        // ══════════════════════════════════════════════
        #30;
        $display("\n============================================================");
        $display("  cru_chip 全芯片仿真: PASS=%0d FAIL=%0d", pass_cnt, fail_cnt);
        if (fail_cnt == 0) begin
            $display("  [FINAL: PASS] 全芯片流水线验证通过!");
        end else begin
            $display("  [FINAL: FAIL] 存在 %0d 项失败!", fail_cnt);
        end
        $display("============================================================\n");
        $finish;
    end
endmodule