/*
 * cru_fpga_top_synth.v — cru_fpga_top.v 的 Yosys 综合友好版本
 * 消除所有 unpacked array，替换为 packed 宽总线
 *
 * 目标 FPGA: KV260 (xczu7ev) / Artix-7 / Kintex-7 / Zynq
 */

module cru_fpga_top_synth (
    input         clk_100m,
    input         btn_reset,

    input         uart_rx,
    output        uart_tx,

    input  [1:0]  sw,
    output [3:0]  led,

    output [7:0]  gpio_debug
);

    wire        clk, rst_n;
    wire [1:0]  qis_prefix;
    wire        qis_valid, qis_ready;
    wire [63:0] chip_result;
    wire        chip_done;
    wire [7:0]  chip_status;
    wire        qis_sent;
    wire [7:0]  debug_byte;

    reg [31:0]  reset_counter;
    reg         reset_synced;

    assign clk = clk_100m;

    always @(posedge clk) begin
        reset_synced <= btn_reset;
    end

    always @(posedge clk) begin
        if (!reset_synced) begin
            reset_counter <= 0;
        end else begin
            if (reset_counter < 32'h00FF)
                reset_counter <= reset_counter + 1;
        end
    end

    assign rst_n = reset_counter > 32'h00F0;

    reg  [1:0]  sw_sync;
    always @(posedge clk) begin
        sw_sync <= sw;
    end

    wire       fifo_uart_qis_valid;
    wire [1:0] fifo_uart_qis_prefix;

    reg  [1:0]  mode_qis_prefix;
    reg         mode_qis_valid;
    reg         buildin_qis_valid;
    reg  [1:0]  buildin_qis_prefix;
    reg  [5:0]  buildin_cnt;
    reg  [7:0]  buildin_byte;
    reg  [2:0]  buildin_nib;

    wire [31:0] buildin_bytes_flat = 32'h00000000;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            buildin_qis_valid <= 0;
            buildin_qis_prefix <= 0;
            buildin_cnt <= 0;
            buildin_nib <= 0;
        end else begin
            case (sw_sync)
                2'b01: begin
                    if (buildin_cnt < 4) begin
                        case (buildin_nib)
                            0: buildin_qis_prefix <= buildin_bytes_flat[buildin_cnt*8 + 7 -: 2];
                            1: buildin_qis_prefix <= buildin_bytes_flat[buildin_cnt*8 + 5 -: 2];
                            2: buildin_qis_prefix <= buildin_bytes_flat[buildin_cnt*8 + 3 -: 2];
                            3: buildin_qis_prefix <= buildin_bytes_flat[buildin_cnt*8 + 1 -: 2];
                        endcase
                        buildin_qis_valid <= 1;
                        if (buildin_nib < 3) begin
                            buildin_nib <= buildin_nib + 1;
                        end else begin
                            buildin_nib <= 0;
                            buildin_cnt <= buildin_cnt + 1;
                        end
                    end else begin
                        buildin_qis_valid <= 0;
                    end
                end
                default: begin
                    buildin_qis_valid <= 0;
                end
            endcase
        end
    end

    always @(*) begin
        case (sw_sync)
            2'b00: begin
                mode_qis_valid  = qis_valid;
                mode_qis_prefix = qis_prefix;
            end
            2'b01: begin
                mode_qis_valid  = buildin_qis_valid;
                mode_qis_prefix = buildin_qis_prefix;
            end
            default: begin
                mode_qis_valid  = 0;
                mode_qis_prefix = 0;
            end
        endcase
    end

    uart_qis_bridge #(.CLK_FREQ(100_000_000), .BAUD_RATE(115_200))
        u_bridge (
            .clk(clk), .rst_n(rst_n),
            .uart_rx(uart_rx),
            .uart_tx(uart_tx),
            .qis_prefix(qis_prefix),
            .qis_valid(qis_valid),
            .qis_ready(qis_ready),
            .chip_result(chip_result),
            .chip_done(chip_done),
            .chip_status(chip_status),
            .qis_sent(qis_sent),
            .debug_byte(debug_byte)
        );

    wire [47:0] emram_addr;
    wire [63:0] emram_wdata;
    wire [63:0] emram_rdata;
    wire        emram_read, emram_write;

    wire [7:0]  spatial_entropy;
    wire [7:0]  temporal_entropy;
    wire [7:0]  modal_entropy;

    wire [255:0] psi_re_in_flat;
    wire [255:0] psi_im_in_flat;

    reg  [255:0] wave_phase_flat;
    reg  [7:0]   wave_freq_sel;

    reg  [255:0] sine_lut_flat;
    integer li;
    always @(*) begin
        sine_lut_flat = {
            16'hCF05, 16'h8000, 16'h89BF, 16'hA57E,
            16'h0000, 16'h30FB, 16'h5A82, 16'h7641,
            16'h7FFF, 16'h7641, 16'h5A82, 16'h30FB,
            16'h0000, 16'hCF05, 16'hA57E, 16'h89BF
        };
    end

    genvar gi;
    generate
        for (gi = 0; gi < 16; gi = gi + 1) begin : wave_gen
            localparam [15:0] PHASE_STEP = 16'd256 + (gi * 16'd341);
            wire [3:0] phase_idx = wave_phase_flat[gi*16 + 15 -: 4];
            wire [3:0] phase_cos = phase_idx + 4'd4;
            assign psi_re_in_flat[gi*16 +: 16] = sine_lut_flat[phase_idx*16 +: 16];
            assign psi_im_in_flat[gi*16 +: 16] = sine_lut_flat[phase_cos*16 +: 16];
        end
    endgenerate

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wave_freq_sel <= 0;
            for (li = 0; li < 16; li = li + 1)
                wave_phase_flat[li*16 +: 16] <= li * 16'h1000;
        end else begin
            wave_freq_sel <= wave_freq_sel + 1;
            for (li = 0; li < 16; li = li + 1)
                wave_phase_flat[li*16 +: 16] <= wave_phase_flat[li*16 +: 16] + 16'd256 + (li * 16'd341);
        end
    end

    assign emram_addr  = 48'd0;
    assign emram_wdata = 64'd0;
    assign emram_read  = 0;
    assign emram_write = 0;

    reg [7:0]  entropy_counter;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            entropy_counter <= 0;
        else
            entropy_counter <= entropy_counter + 1;
    end
    assign spatial_entropy  = entropy_counter;
    assign temporal_entropy = ~entropy_counter;
    assign modal_entropy    = {entropy_counter[3:0], entropy_counter[7:4]};

    cru_chip_packed u_chip (
        .clk(clk), .rst_n(rst_n),
        .qis_prefix(mode_qis_prefix),
        .qis_valid(mode_qis_valid),
        .qis_ready(qis_ready),
        .emram_addr(emram_addr),
        .emram_wdata(emram_wdata),
        .emram_rdata(emram_rdata),
        .emram_read(emram_read),
        .emram_write(emram_write),
        .spatial_entropy(spatial_entropy),
        .temporal_entropy(temporal_entropy),
        .modal_entropy(modal_entropy),
        .psi_re_in_flat(psi_re_in_flat),
        .psi_im_in_flat(psi_im_in_flat),
        .chip_result(chip_result),
        .chip_done(chip_done),
        .chip_status(chip_status)
    );

    reg [25:0] led_counter;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            led_counter <= 0;
        else
            led_counter <= led_counter + 1;
    end

    assign led[0] = led_counter[25];
    assign led[1] = rst_n;
    assign led[2] = chip_done;
    assign led[3] = qis_sent;

    assign gpio_debug = chip_status;

endmodule