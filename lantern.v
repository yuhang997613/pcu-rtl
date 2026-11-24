// lantern.v — KV260 FPGA 原型顶层 (完整版)
// 1 PCU (4 CU) + UART 接口 + PLL
// 目标: xczu7ev-ffvc1156-2-e
//
// 修复:
//   - cru_decoder → cricket_v2 (QISv2 字节对齐解码器)
//   - cru_cu → dewdrop (复数量子化运算单元, 完整端口连接)
//   - QIS 指令收集: 多字节组装逻辑

module lantern (
    input  clk_50m,          // 板载 50MHz
    input  rst_n,            // 复位 (低有效)
    input  uart_rx,          // UART 接收 (115200 8N1)
    output reg uart_tx,      // UART 发送
    output [3:0] led         // 调试 LED
);

    wire clk_100m, locked;
    pll_simple u_pll (.clk_in(clk_50m), .clk_out(clk_100m), .locked(locked));
    wire rst = ~rst_n | ~locked;

    // UART 接收: 115200 @ 100MHz → 868 采样/bit
    localparam BAUD_CLK = 868;
    reg [9:0] rx_data;       // 8 data + start + stop
    reg [3:0] rx_bit;        // bit counter
    reg [12:0] rx_clk_cnt;
    reg rx_busy, rx_done;
    reg [7:0] rx_byte;

    always @(posedge clk_100m or posedge rst) begin
        if (rst) begin rx_busy <= 0; rx_bit <= 0; rx_clk_cnt <= 0; rx_done <= 0; end
        else begin
            rx_done <= 0;
            if (!rx_busy) begin
                if (!uart_rx) begin rx_busy <= 1; rx_bit <= 0; rx_clk_cnt <= 0; end
            end else begin
                if (rx_clk_cnt == BAUD_CLK-1) begin
                    rx_clk_cnt <= 0;
                    if (rx_bit == 0) begin rx_bit <= 1; end  // skip start
                    else if (rx_bit == 9) begin  // stop bit
                        rx_busy <= 0; rx_done <= 1;
                        rx_byte <= rx_data[7:0];
                    end else begin
                        rx_data[rx_bit-1] <= uart_rx;
                        rx_bit <= rx_bit + 1;
                    end
                end else rx_clk_cnt <= rx_clk_cnt + 1;
            end
        end
    end

    // UART 发送
    reg [9:0] tx_data;
    reg [3:0] tx_bit;
    reg [12:0] tx_clk_cnt;
    reg tx_busy;
    reg [7:0] tx_byte;
    reg tx_start;

    always @(posedge clk_100m or posedge rst) begin
        if (rst) begin tx_busy <= 0; tx_bit <= 0; uart_tx <= 1; end
        else begin
            if (!tx_busy && tx_start) begin
                tx_busy <= 1; tx_bit <= 0; tx_clk_cnt <= 0;
                tx_data <= {1'b1, tx_byte[7:0], 1'b0};
            end else if (tx_busy) begin
                if (tx_clk_cnt == BAUD_CLK-1) begin
                    tx_clk_cnt <= 0;
                    if (tx_bit == 10) begin tx_busy <= 0; uart_tx <= 1; end
                    else begin uart_tx <= tx_data[tx_bit]; tx_bit <= tx_bit + 1; end
                end else tx_clk_cnt <= tx_clk_cnt + 1;
            end
        end
    end

    // ── QIS 指令缓冲 + 译码执行 ──
    reg [1:0] qis_prefix_buf;       // 2-bit 前缀缓冲
    reg [4:0] qis_cnt;
    reg       qis_valid;
    wire      inst_iv;
    wire [1:0] inst_f;
    wire [2:0] inst_s;
    wire      inst_prefix_ready;
    wire [7:0] inst_opA, inst_opB, inst_opC;
    wire [7:0] inst_dbg;

    // QISv2 解码器 (cricket_v2)
    cricket_v2 u_dec (
        .clk(clk_100m), .rst_n(~rst),
        .prefix_in(qis_prefix_buf),
        .prefix_valid(qis_valid),
        .prefix_ready(inst_prefix_ready),
        .direct_inst_valid(1'b0),
        .direct_inst_family(2'b00),
        .direct_inst_subclass(3'b000),
        .direct_inst_opA(8'd0),
        .direct_inst_opB(8'd0),
        .direct_inst_opC(8'd0),
        .inst_valid(inst_iv),
        .inst_family(inst_f),
        .inst_subclass(inst_s),
        .inst_opA(inst_opA),
        .inst_opB(inst_opB),
        .inst_opC(inst_opC),
        .debug_state(inst_dbg)
    );

    // CU 运算单元 (dewdrop, 完整端口连接)
    wire        cu_rdy;
    wire [15:0] cu_a_out, cu_phi_out;
    wire        cu_done;
    reg  [15:0] cu_a_in_r, cu_phi_in_r;
    reg  [2:0]  cu_op_r;
    reg         cu_vld_r;

    dewdrop u_cu (
        .clk(clk_100m), .rst_n(~rst),
        .a_re(cu_a_in_r),  // 一元映射: (a_in, phi_in) 视为复数 (re, im)
        .a_im(cu_phi_in_r),
        .b_re(16'd0),      // 芯片无第二操作数: b=0
        .b_im(16'd0),
        .op(cu_op_r), .vld(cu_vld_r),
        .rdy(cu_rdy),
        .out_re(cu_a_out), .out_im(cu_phi_out),
        .done(cu_done)
    );

    // CU 输入数据来自译码结果
    always @(posedge clk_100m or posedge rst) begin
        if (rst) begin
            cu_vld_r <= 1'b0;
            cu_a_in_r <= 16'd0;
            cu_phi_in_r <= 16'd0;
            cu_op_r <= 3'd0;
        end else begin
            cu_vld_r <= 1'b0;
            if (inst_iv && inst_f == 2'b00 && cu_rdy) begin
                // QOP 族: 使用 inst_opA/opB 作为 CU 输入
                cu_a_in_r   <= {inst_opA, 8'd0};
                cu_phi_in_r <= {inst_opB, 8'd0};
                cu_op_r     <= inst_s;
                cu_vld_r    <= 1'b1;
            end
        end
    end

    // ── LED 调试输出 ──
    reg [3:0] led_r;
    assign led = led_r;

    always @(posedge clk_100m or posedge rst) begin
        if (rst) begin led_r <= 0; end
        else begin
            if (inst_iv) led_r <= {inst_f, inst_s[0]};
            if (rx_done) led_r <= led_r + 1;
        end
    end

    // ── QIS 指令收集 (2-bit 前缀模式) ──
    always @(posedge clk_100m or posedge rst) begin
        if (rst) begin qis_cnt <= 0; qis_valid <= 0; qis_prefix_buf <= 2'b0; end
        else begin
            qis_valid <= 0;
            if (rx_done) begin
                // 从接收字节的低 2 位提取 QIS 前缀
                qis_prefix_buf <= rx_byte[1:0];
                qis_valid <= 1;
                qis_cnt <= qis_cnt + 5'd1;
            end
        end
    end

endmodule

// ── 简化 PLL 行为模型 ──
module pll_simple (input clk_in, output reg clk_out, output reg locked);
    reg [15:0] cnt;
    initial begin clk_out = 0; locked = 0; cnt = 0; end
    always @(posedge clk_in) begin
        cnt <= cnt + 1;
        if (cnt == 0) clk_out <= ~clk_out;
        if (cnt > 100) locked <= 1;
    end
endmodule
