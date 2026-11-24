/*
 * uart_tx.v — UART 8N1 发送器
 *
 * 参数:
 *   CLK_FREQ  — 系统时钟频率 (Hz)
 *   BAUD_RATE — 波特率
 *
 * 接口:
 *   clk, rst_n
 *   tx        — UART TX 引脚
 *   data      — 要发送的字节
 *   send      — 发送请求 (脉冲置1)
 *   busy      — 正在发送中
 */
module uart_tx #(
    parameter CLK_FREQ  = 100_000_000,
    parameter BAUD_RATE = 115_200
) (
    input         clk, rst_n,
    output reg    tx,
    input  [7:0]  data,
    input         send,
    output reg    busy
);

    localparam BIT_WIDTH = CLK_FREQ / BAUD_RATE;

    localparam S_IDLE   = 2'd0;
    localparam S_START  = 2'd1;
    localparam S_DATA   = 2'd2;
    localparam S_STOP   = 2'd3;

    reg [1:0]  state;
    reg [15:0] bit_timer;
    reg [3:0]  bit_idx;
    reg [7:0]  shift_reg;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state    <= S_IDLE;
            bit_timer<= 0;
            bit_idx  <= 0;
            shift_reg<= 0;
            tx       <= 1'b1;
            busy     <= 0;
        end else begin
            case (state)
                S_IDLE: begin
                    tx   <= 1'b1;
                    busy <= 0;
                    if (send) begin
                        state     <= S_START;
                        shift_reg <= data;
                        bit_idx   <= 0;
                        bit_timer <= 0;
                        busy      <= 1;
                    end
                end

                S_START: begin
                    tx <= 1'b0;
                    if (bit_timer < BIT_WIDTH - 1) begin
                        bit_timer <= bit_timer + 1;
                    end else begin
                        state     <= S_DATA;
                        bit_timer <= 0;
                    end
                end

                S_DATA: begin
                    tx <= shift_reg[bit_idx];
                    if (bit_timer < BIT_WIDTH - 1) begin
                        bit_timer <= bit_timer + 1;
                    end else begin
                        bit_timer <= 0;
                        if (bit_idx < 7) begin
                            bit_idx <= bit_idx + 1;
                        end else begin
                            state <= S_STOP;
                        end
                    end
                end

                S_STOP: begin
                    tx <= 1'b1;
                    if (bit_timer < BIT_WIDTH - 1) begin
                        bit_timer <= bit_timer + 1;
                    end else begin
                        state <= S_IDLE;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule