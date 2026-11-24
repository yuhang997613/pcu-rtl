/*
 * uart_rx.v — UART 8N1 接收器
 *
 * 参数:
 *   CLK_FREQ  — 系统时钟频率 (Hz), 默认 100_000_000 (100MHz)
 *   BAUD_RATE — 波特率, 默认 115200
 *
 * 接口:
 *   clk, rst_n
 *   rx        — UART RX 引脚
 *   data      — 接收到的字节
 *   valid     — 数据有效 (脉冲)
 *   ready     — 接收器就绪 (流水线用)
 *   error     — 帧错误 / 溢出
 */
module uart_rx #(
    parameter CLK_FREQ  = 100_000_000,
    parameter BAUD_RATE = 115_200
) (
    input         clk, rst_n,
    input         rx,
    output reg [7:0] data,
    output reg       valid,
    output reg       ready,
    output reg       error
);

    localparam HALF_BIT = CLK_FREQ / (BAUD_RATE * 2);

    localparam S_IDLE   = 3'd0;
    localparam S_START  = 3'd1;
    localparam S_DATA   = 3'd2;
    localparam S_STOP   = 3'd3;
    localparam S_DONE   = 3'd4;

    reg [2:0]  state;
    reg [15:0] bit_timer;
    reg [3:0]  bit_idx;
    reg [7:0]  shift_reg;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state    <= S_IDLE;
            bit_timer<= 0;
            bit_idx  <= 0;
            shift_reg<= 0;
            data     <= 0;
            valid    <= 0;
            ready    <= 1;
            error    <= 0;
        end else begin
            valid <= 0;
            error <= 0;

            case (state)
                S_IDLE: begin
                    ready <= 1;
                    if (!rx) begin
                        state <= S_START;
                        bit_timer <= 0;
                        ready <= 0;
                    end
                end

                S_START: begin
                    ready <= 0;
                    if (bit_timer < HALF_BIT) begin
                        bit_timer <= bit_timer + 1;
                    end else begin
                        if (!rx) begin
                            state <= S_DATA;
                            bit_timer <= 0;
                            bit_idx <= 0;
                        end else begin
                            state <= S_IDLE;
                            error <= 1;
                        end
                    end
                end

                S_DATA: begin
                    if (bit_timer < HALF_BIT * 2) begin
                        bit_timer <= bit_timer + 1;
                    end else begin
                        shift_reg[bit_idx] <= rx;
                        bit_timer <= 0;
                        if (bit_idx < 7) begin
                            bit_idx <= bit_idx + 1;
                        end else begin
                            state <= S_STOP;
                        end
                    end
                end

                S_STOP: begin
                    if (bit_timer < HALF_BIT * 2) begin
                        bit_timer <= bit_timer + 1;
                    end else begin
                        if (rx) begin
                            state <= S_DONE;
                        end else begin
                            state <= S_DONE;
                            error <= 1;
                        end
                    end
                end

                S_DONE: begin
                    data  <= shift_reg;
                    valid <= 1;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule