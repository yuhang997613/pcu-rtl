/*
 * tb_chip_focus.v -- focus on the T3b→T4 failure cascade
 */
`timescale 1ns/1ps

module tb_chip_focus;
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

    reg [31:0] cycle_cnt;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) cycle_cnt <= 0;
        else cycle_cnt <= cycle_cnt + 1;
    end

    // monitor cricket state every cycle in T3→T4 window
    always @(posedge clk) begin
        if (cycle_cnt >= 20 && cycle_cnt <= 600) begin
            $display("MON[%0d]: qis_val=%0d qis_ready=%0d chip_done=%0d",
                     cycle_cnt, u_dut.qis_valid, u_dut.qis_ready, u_dut.chip_done);
        end
    end

    integer pass_cnt, fail_cnt;
    integer i, j;
    reg [7:0] inst_buf [0:4];
    reg [1:0] nibble_buf [0:19];
    reg [4:0] nibble_cnt;
    integer cyc;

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
        $display("DBG: wait_done exits @ cyc=%0d chip_done=%0d", cyc, chip_done);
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
            $display("  [FAIL] %0s: expected(masked)=0x%0h got=0x%0h (chip_done=%0d)",
                     test_name, expected_val & expected_mask, actual_val, chip_done);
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

        $display("\n============================================================");
        $display("  cru_chip FOCUS — T3b MOP MSP → T4 TOP TTC cascade test");
        $display("============================================================\n");

        // T3 MRT first (to set up same state as original test)
        $display("── T3: MOP MRT (setup) ──");
        init_wavefield(16'd200, 16'd100);
        spatial_entropy = 8'd200;
        temporal_entropy = 8'd180;
        modal_entropy = 8'd160;

        inst_buf[0] = 8'h80;
        inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(nibble_cnt);
        wait_done(500);
        check("T3_MRT_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T3b MOP MSP
        $display("\n── T3b: MOP MSP ──");
        inst_buf[0] = 8'h90;
        inst_buf[1] = 8'h00;
        inst_buf[2] = 8'd0;
        inst_buf[3] = 8'd0;
        encode_bytes(4);
        send_instruction(nibble_cnt);
        wait_done(500);
        check("T3b_MSP_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        // T4 TOP TTC
        $display("\n── T4: TOP TTC ──");
        init_wavefield(16'd128, 16'd64);
        spatial_entropy = 8'd128;
        temporal_entropy = 8'd100;
        modal_entropy = 8'd90;

        inst_buf[0] = 8'hC0;
        encode_bytes(1);
        send_instruction(nibble_cnt);
        wait_done(500);
        check("T4_TTC_done", 64'h0000000000000001,
              (chip_done ? 64'd1 : 64'd0), 64'd1);

        #50;
        $display("\n============================================================");
        $display("  FOCUS: PASS=%0d FAIL=%0d", pass_cnt, fail_cnt);
        $display("============================================================\n");
        $finish;
    end
endmodule