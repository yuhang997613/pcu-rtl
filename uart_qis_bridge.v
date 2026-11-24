/*
 * uart_qis_bridge.v — UART ↔ QIS 协议桥
 *
 * 将 UART 字节流转换为 QIS 2-bit nibble 指令输入 cru_chip,
 * 并将 chip_result 通过 UART 发回主机。
 *
 * 主机→FPGA 帧格式:
 *   [SYNC 0xAA] [LEN N] [N bytes of QIS data] [CHKSUM]
 *
 *   QIS 数据字节到 nibble 映射: 每个字节 = 4 nibble = 4周期
 *     byte[7:6] → nibble 0
 *     byte[5:4] → nibble 1
 *     byte[3:2] → nibble 2
 *     byte[1:0] → nibble 3
 *
 * FPGA→主机 帧格式:
 *   [SYNC 0xBB] [STATUS] [RESULT[63:56]] ... [RESULT[7:0]]
 *
 * 时钟域:
 *   所有模块共享 clk (建议 100MHz)
 */
module uart_qis_bridge #(
    parameter CLK_FREQ  = 100_000_000,
    parameter BAUD_RATE = 115_200
) (
    input         clk, rst_n,

    input         uart_rx,
    output        uart_tx,

    output [1:0]  qis_prefix,
    output        qis_valid,
    input         qis_ready,

    input  [63:0] chip_result,
    input         chip_done,
    input  [7:0]  chip_status,

    output        qis_sent,
    output [7:0]  debug_byte
);

    wire [7:0] rx_data;
    wire       rx_valid, rx_ready, rx_error;

    uart_rx #(.CLK_FREQ(CLK_FREQ), .BAUD_RATE(BAUD_RATE))
        u_rx (.clk(clk), .rst_n(rst_n), .rx(uart_rx),
              .data(rx_data), .valid(rx_valid), .ready(rx_ready), .error(rx_error));

    wire       tx_busy;
    reg        tx_send;
    reg  [7:0] tx_data;

    uart_tx #(.CLK_FREQ(CLK_FREQ), .BAUD_RATE(BAUD_RATE))
        u_tx (.clk(clk), .rst_n(rst_n), .tx(uart_tx),
              .data(tx_data), .send(tx_send), .busy(tx_busy));

    localparam BRIDGE_IDLE    = 3'd0;
    localparam BRIDGE_SYNC    = 3'd1;
    localparam BRIDGE_LEN     = 3'd2;
    localparam BRIDGE_DATA    = 3'd3;
    localparam BRIDGE_CHECK   = 3'd4;
    localparam BRIDGE_NIBBLE  = 3'd5;

    localparam TX_IDLE    = 3'd0;
    localparam TX_HDR     = 3'd1;
    localparam TX_RESULT  = 3'd2;
    localparam TX_STATUS  = 3'd3;
    localparam TX_END     = 3'd4;

    reg [2:0]  rx_state;
    reg [7:0]  data_len;
    reg [7:0]  data_cnt;
    reg [7:0]  checksum;
    reg [7:0]  rx_byte_buf;
    reg [7:0]  frame_byte;
    reg [3:0]  nib_idx;
    reg [1:0]  nibble;
    reg        rx_frame_done;
    reg        rx_frame_error;

    reg [2:0]  tx_state;
    reg [3:0]  tx_idx;
    reg        tx_pending;

    assign debug_byte = rx_byte_buf;
    assign qis_sent = nib_idx > 0;

    reg synced;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_state <= BRIDGE_IDLE;
            data_len <= 0;
            data_cnt <= 0;
            checksum <= 0;
            rx_byte_buf <= 0;
            nib_idx  <= 0;
            nibble   <= 0;
            rx_frame_done <= 0;
            rx_frame_error <= 0;
            synced <= 0;
        end else begin
            case (rx_state)
                BRIDGE_IDLE: begin
                    nib_idx <= 0;
                    rx_frame_done <= 0;
                    rx_frame_error <= 0;
                    data_cnt <= 0;
                    checksum <= 0;
                    if (rx_valid && rx_data == 8'hAA) begin
                        rx_state <= BRIDGE_LEN;
                        synced <= 1;
                    end
                end

                BRIDGE_LEN: begin
                    if (rx_valid) begin
                        data_len <= rx_data;
                        checksum <= rx_data;
                        rx_state <= (rx_data > 0) ? BRIDGE_DATA : BRIDGE_CHECK;
                        data_cnt <= 0;
                    end
                end

                BRIDGE_DATA: begin
                    if (rx_valid) begin
                        checksum <= checksum + rx_data;
                        rx_byte_buf <= rx_data;
                        rx_state <= BRIDGE_NIBBLE;
                        nib_idx <= 0;
                    end
                end

                BRIDGE_NIBBLE: begin
                    case (nib_idx)
                        0: nibble <= rx_byte_buf[7:6];
                        1: nibble <= rx_byte_buf[5:4];
                        2: nibble <= rx_byte_buf[3:2];
                        3: nibble <= rx_byte_buf[1:0];
                        default: nibble <= 0;
                    endcase
                    nib_idx <= nib_idx + 1;
                    if (nib_idx >= 3) begin
                        data_cnt <= data_cnt + 1;
                        if (data_cnt + 1 < data_len)
                            rx_state <= BRIDGE_DATA;
                        else
                            rx_state <= BRIDGE_CHECK;
                    end
                end

                BRIDGE_CHECK: begin
                    if (rx_valid) begin
                        if (rx_data == checksum[7:0])
                            rx_frame_done <= 1;
                        else
                            rx_frame_error <= 1;
                        rx_state <= BRIDGE_IDLE;
                    end
                end

                default: rx_state <= BRIDGE_IDLE;
            endcase
        end
    end

    assign qis_valid = (rx_state == BRIDGE_NIBBLE);
    assign qis_prefix = nibble;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_state  <= TX_IDLE;
            tx_idx    <= 0;
            tx_send   <= 0;
            tx_data   <= 0;
            tx_pending<= 0;
        end else begin
            tx_send <= 0;

            case (tx_state)
                TX_IDLE: begin
                    tx_idx <= 0;
                    if (chip_done && !tx_busy) begin
                        tx_state <= TX_HDR;
                        tx_pending <= 1;
                    end
                end

                TX_HDR: begin
                    if (!tx_busy) begin
                        tx_data <= 8'hBB;
                        tx_send <= 1;
                        tx_state <= TX_STATUS;
                    end
                end

                TX_STATUS: begin
                    if (!tx_busy) begin
                        tx_data <= chip_status;
                        tx_send <= 1;
                        tx_state <= TX_RESULT;
                        tx_idx  <= 7;
                    end
                end

                TX_RESULT: begin
                    if (!tx_busy) begin
                        tx_data <= chip_result[(tx_idx)*8 +:8];
                        tx_send <= 1;
                        if (tx_idx == 0) begin
                            tx_state <= TX_END;
                        end else begin
                            tx_idx <= tx_idx - 1;
                        end
                    end
                end

                TX_END: begin
                    if (!tx_busy) begin
                        tx_pending <= 0;
                        tx_state <= TX_IDLE;
                    end
                end

                default: tx_state <= TX_IDLE;
            endcase
        end
    end

endmodule