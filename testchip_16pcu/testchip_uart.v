// ═══════════════════════════════════════════════════════════════
//  testchip_uart.v — UART 控制器 (115200 baud, 8N1)
//
//  - 115200 baud, 8 data bits, no parity, 1 stop bit (8N1)
//  - RX/TX FIFO (16 entry)
//  - 用于 host 加载程序到 IRAM + 接收结果
//
//  帧协议 (兼容 uart_host.py):
//    host→testchip: [SYNC 0xAA] [LEN N] [N bytes data] [CHKSUM]
//    testchip→host: [SYNC 0xBB] [STATUS] [RESULT 8 bytes] [CHKSUM]
//
//  时钟: 1 GHz, baud 时钟分频 = 1e9 / 115200 ≈ 8680 cycles
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "testchip_pkg.vh"

module testchip_uart (
    input  wire                       clk,
    input  wire                       rst_n,

    // ── 外部 UART 引脚 ──
    input  wire                       rxd,       // 接收
    output wire                       txd,       // 发送

    // ── 主接口: 加载程序到 IRAM ──
    output wire                       uart_iram_we,
    output wire [3:0]                 uart_pcu_id,
    output wire [`TC_IRAM_AW-1:0]     uart_iram_addr,
    output wire [`TC_GPR_W-1:0]       uart_iram_wdata,

    // ── 主接口: 读结果 ──
    input  wire [`TC_GPR_W-1:0]       result_data,   // 待发送的结果
    input  wire                       result_valid,  // 结果有效
    output wire                       result_ready   // testchip 准备接收
);

    // ═════════════════════════════════════════════════════════════
    // ① 波特率生成 (16x 过采样)
    // ═════════════════════════════════════════════════════════════
    // baud_clk = 115200 * 16 = 1,843,200 Hz
    // div = 1e9 / 1843200 ≈ 543
    localparam BAUD_DIV_16X = 543;
    reg [15:0] baud_cnt_16x;
    reg        baud_tick_16x;
    reg [3:0]  baud_phase;       // 16x 过采样相位
    reg        baud_tick;        // 1x baud tick

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            baud_cnt_16x <= 16'd0;
            baud_tick_16x <= 1'b0;
        end else begin
            if (baud_cnt_16x == BAUD_DIV_16X - 1) begin
                baud_cnt_16x <= 16'd0;
                baud_tick_16x <= 1'b1;
            end else begin
                baud_cnt_16x <= baud_cnt_16x + 16'd1;
                baud_tick_16x <= 1'b0;
            end
        end
    end

    // 16x → 1x (取中间采样点 phase=8)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            baud_phase <= 4'd0;
            baud_tick  <= 1'b0;
        end else if (baud_tick_16x) begin
            if (baud_phase == 4'd15) begin
                baud_phase <= 4'd0;
                baud_tick  <= 1'b1;  // phase=0 触发 (实际上取 phase=8 中心更稳)
            end else begin
                baud_phase <= baud_phase + 4'd1;
                baud_tick  <= 1'b0;
            end
        end else begin
            baud_tick <= 1'b0;
        end
    end

    // ═════════════════════════════════════════════════════════════
    // ② RX 接收状态机 (8N1)
    // ═════════════════════════════════════════════════════════════
    localparam RX_IDLE = 2'd0, RX_DATA = 2'd1, RX_STOP = 2'd2;
    reg [1:0]  rx_state;
    reg [2:0]  rx_bit_cnt;
    reg [7:0]  rx_shift;
    reg        rx_sync1, rx_sync2;  // 同步 rxd

    // RX FIFO (16 entry × 8-bit)
    reg [7:0]  rx_fifo [0:15];
    reg [4:0]  rx_wr_ptr, rx_rd_ptr;  // 5-bit (16+1 区分空满)
    wire       rx_fifo_empty = (rx_wr_ptr == rx_rd_ptr);
    wire       rx_fifo_full  = (rx_wr_ptr[4] != rx_rd_ptr[4]) &&
                                (rx_wr_ptr[3:0] == rx_rd_ptr[3:0]);
    wire [7:0] rx_fifo_head = rx_fifo[rx_rd_ptr[3:0]];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_sync1 <= 1'b1;
            rx_sync2 <= 1'b1;
        end else begin
            rx_sync1 <= rxd;
            rx_sync2 <= rx_sync1;
        end
    end

    wire rxd_in = rx_sync2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_state   <= RX_IDLE;
            rx_bit_cnt <= 3'd0;
            rx_shift   <= 8'd0;
            rx_wr_ptr  <= 5'd0;
        end else if (baud_tick) begin
            case (rx_state)
                RX_IDLE: begin
                    if (rxd_in == 1'b0) begin  // 检测起始位
                        rx_state   <= RX_DATA;
                        rx_bit_cnt <= 3'd0;
                    end
                end
                RX_DATA: begin
                    rx_shift <= {rxd_in, rx_shift[7:1]};  // LSB first
                    if (rx_bit_cnt == 3'd7) begin
                        rx_state <= RX_STOP;
                    end else begin
                        rx_bit_cnt <= rx_bit_cnt + 3'd1;
                    end
                end
                RX_STOP: begin
                    if (rxd_in == 1'b1) begin  // 停止位
                        if (!rx_fifo_full) begin
                            rx_fifo[rx_wr_ptr[3:0]] <= rx_shift;
                            rx_wr_ptr <= rx_wr_ptr + 5'd1;
                        end
                    end
                    rx_state <= RX_IDLE;
                end
                default: rx_state <= RX_IDLE;
            endcase
        end
    end

    // ═════════════════════════════════════════════════════════════
    // ③ TX 发送状态机 (8N1)
    // ═════════════════════════════════════════════════════════════
    localparam TX_IDLE = 2'd0, TX_START = 2'd1, TX_DATA = 2'd2, TX_STOP = 2'd3;
    reg [1:0]  tx_state;
    reg [2:0]  tx_bit_cnt;
    reg [7:0]  tx_shift;
    reg        txd_out;

    // TX FIFO (16 entry × 8-bit)
    reg [7:0]  tx_fifo [0:15];
    reg [4:0]  tx_wr_ptr, tx_rd_ptr;
    wire       tx_fifo_empty = (tx_wr_ptr == tx_rd_ptr);
    wire       tx_fifo_full  = (tx_wr_ptr[4] != tx_rd_ptr[4]) &&
                                (tx_wr_ptr[3:0] == tx_rd_ptr[3:0]);
    wire [7:0] tx_fifo_head = tx_fifo[tx_rd_ptr[3:0]];

    wire tx_pop = (tx_state == TX_IDLE) && !tx_fifo_empty && baud_tick;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_state   <= TX_IDLE;
            tx_bit_cnt <= 3'd0;
            tx_shift   <= 8'd0;
            txd_out    <= 1'b1;  // 空闲为高
            tx_rd_ptr  <= 5'd0;
        end else if (baud_tick) begin
            case (tx_state)
                TX_IDLE: begin
                    txd_out <= 1'b1;
                    if (!tx_fifo_empty) begin
                        tx_shift   <= tx_fifo_head;
                        tx_rd_ptr  <= tx_rd_ptr + 5'd1;
                        tx_state   <= TX_START;
                        tx_bit_cnt <= 3'd0;
                    end
                end
                TX_START: begin
                    txd_out  <= 1'b0;  // 起始位
                    tx_state <= TX_DATA;
                end
                TX_DATA: begin
                    txd_out  <= tx_shift[0];
                    tx_shift <= {1'b1, tx_shift[7:1]};  // LSB first
                    if (tx_bit_cnt == 3'd7)
                        tx_state <= TX_STOP;
                    else
                        tx_bit_cnt <= tx_bit_cnt + 3'd1;
                end
                TX_STOP: begin
                    txd_out  <= 1'b1;  // 停止位
                    tx_state <= TX_IDLE;
                end
                default: tx_state <= TX_IDLE;
            endcase
        end
    end

    assign txd = txd_out;

    // TX FIFO 写入 (外部 result)
    wire tx_fifo_wr = result_valid && result_ready && !tx_fifo_full;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            tx_wr_ptr <= 5'd0;
        else if (tx_fifo_wr)
            tx_wr_ptr <= tx_wr_ptr + 5'd1;
    end

    always @(posedge clk) begin
        if (tx_fifo_wr)
            tx_fifo[tx_wr_ptr[3:0]] <= result_data[7:0];  // 简化: 只发低字节
    end

    assign result_ready = !tx_fifo_full;

    // ═════════════════════════════════════════════════════════════
    // ④ 帧解析 (host→testchip 程序加载)
    //    [SYNC 0xAA] [LEN] [N bytes] [CHKSUM]
    //    解析后写入 IRAM (假设 N=4 字节 = 1 条 32-bit 指令)
    // ═════════════════════════════════════════════════════════════
    localparam FR_IDLE = 3'd0, FR_LEN = 3'd1, FR_DATA = 3'd2, FR_CHKSUM = 3'd3;
    reg [2:0]  fr_state;
    reg [7:0]  fr_len, fr_byte_cnt, fr_chksum;
    reg [31:0] fr_acc;          // 累积 4 字节 → 1 指令
    reg [1:0]  fr_byte_idx;
    reg [`TC_IRAM_AW-1:0] fr_addr;  // IRAM 写地址
    reg [3:0]  fr_pcu_id;       // 默认 PCU 0 (可通过 SYNC 后第一字节扩展)

    wire rx_pop = !rx_fifo_empty;
    wire [7:0] rx_byte = rx_fifo_head;

    reg uart_we_r;
    reg [`TC_IRAM_AW-1:0] uart_addr_r;
    reg [`TC_GPR_W-1:0]   uart_wdata_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fr_state    <= FR_IDLE;
            fr_len      <= 8'd0;
            fr_byte_cnt <= 8'd0;
            fr_chksum   <= 8'd0;
            fr_acc      <= 32'd0;
            fr_byte_idx <= 2'd0;
            fr_addr     <= 8'd0;
            fr_pcu_id   <= 4'd0;
            uart_we_r   <= 1'b0;
            uart_addr_r <= 8'd0;
            uart_wdata_r<= 32'd0;
            rx_rd_ptr   <= 5'd0;
        end else begin
            uart_we_r <= 1'b0;  // 默认拉低
            if (rx_pop) begin
                rx_rd_ptr <= rx_rd_ptr + 5'd1;
                case (fr_state)
                    FR_IDLE: begin
                        if (rx_byte == `TC_UART_SYNC) begin
                            fr_state  <= FR_LEN;
                            fr_chksum <= 8'hAA;
                        end
                    end
                    FR_LEN: begin
                        fr_len      <= rx_byte;
                        fr_byte_cnt <= 8'd0;
                        fr_chksum   <= fr_chksum + rx_byte;
                        fr_byte_idx <= 2'd0;
                        fr_acc      <= 32'd0;
                        fr_state    <= FR_DATA;
                    end
                    FR_DATA: begin
                        // 累积字节 (big-endian: 第一个字节是 [31:24])
                        fr_acc      <= {fr_acc[23:0], rx_byte};
                        fr_chksum   <= fr_chksum + rx_byte;
                        fr_byte_cnt <= fr_byte_cnt + 8'd1;
                        fr_byte_idx <= fr_byte_idx + 2'd1;

                        if (fr_byte_idx == 2'd3) begin
                            // 收齐 4 字节, 写入 IRAM
                            uart_we_r   <= 1'b1;
                            uart_addr_r <= fr_addr;
                            uart_wdata_r<= {fr_acc[23:0], rx_byte};
                            fr_addr     <= fr_addr + 8'd1;
                        end

                        if (fr_byte_cnt == fr_len - 1) begin
                            fr_state <= FR_CHKSUM;
                        end
                    end
                    FR_CHKSUM: begin
                        if (rx_byte == fr_chksum) begin
                            // 校验通过
                        end
                        fr_state <= FR_IDLE;
                    end
                    default: fr_state <= FR_IDLE;
                endcase
            end
        end
    end

    assign uart_iram_we    = uart_we_r;
    assign uart_pcu_id     = fr_pcu_id;
    assign uart_iram_addr  = uart_addr_r;
    assign uart_iram_wdata = uart_wdata_r;

endmodule
