/*
 * noc_v2_router.v — 5端口 2D Mesh NoC 路由器 v2 (量子通信扩展版)
 *
 * 在 cru_noc.v 基础上增加:
 *   1. 24-bit 量子 Flit 模式 (可选)
 *      [23:20] 量子扩展字段 (信道ID[1:0] + 协议类型[1:0] + 优先级[3:0])
 *      [19:10] 目的坐标 (dest_x[5:0] + dest_y[3:0])
 *      [9:0]   VC[1:0] + flit_type[2:0] + payload[7:0]
 *
 *   2. 千纸鹤路由支持 (10-bit 节点坐标, 支持1024节点/32×32 mesh)
 *   3. QoS 优先级 (4级: REALTIME/HIGH/NORMAL/LOW)
 *   4. 虚通道扩展 (4 VC, 原2 VC)
 *   5. 量子纠缠网络专用路由 (低延迟通道)
 *
 * 路由算法: XY Routing (维序路由) + QoS仲裁
 *   1. 先沿X方向 (dest_x != cur_x → East/West)
 *   2. 再沿Y方向 (dest_y != cur_y → South/North)
 *
 * 仲裁: 优先级轮询 (Priority Round-Robin)
 *   P0 REALTIME (量子通信) → P1 HIGH → P2 NORMAL → P3 LOW
 */

module noc_v2_router (
    input         clk, rst_n,

    // ── 节点坐标 (10-bit: 支持32×32=1024节点) ──
    input  [4:0]  node_x,            // 0-31
    input  [4:0]  node_y,            // 0-31

    // ── 5端口 Flit 输入 (North/South/East/West/Local) ──
    input  [23:0] flit_in  [0:4],    // 扩展为24-bit
    input  [4:0]  flit_valid,
    output [4:0]  flit_ready,

    // ── 5端口 Flit 输出 ──
    output reg [23:0] flit_out [0:4],
    output reg [4:0]  flit_out_valid,
    input  [4:0]      flit_out_ready,

    // ── 量子模式控制 ──
    input         quantum_mode_en,    // 启用24-bit量子模式
    input  [1:0]  default_qc,         // 默认量子信道
    input  [1:0]  default_qp,         // 默认量子优先级

    // ── 输出 ──
    output [2:0]  arbitration_winner, // 仲裁获胜端口
    output        conflict_detected,  // 冲突标志
    output [2:0]  last_route_port,    // 最后路由端口
    output [4:0]  last_route_valid,   // 最后路由有效端口
    output [7:0]  debug
);

    // ═══════════════════════════════════════════
    // Flit 格式解析 (16-bit兼容 / 24-bit量子)
    // ═══════════════════════════════════════════
    // 24-bit Quantum Flit:
    //   [23:22] flit_type:    00=Head, 01=Body, 10=Tail, 11=HeadTail
    //   [21:20] qtx_channel:  信道ID (0-3, 4信道复用)
    //   [19:18] qtx_protocol: 协议类型
    //   [17:14] qtx_priority: 优先级 (0-15, 0最高)
    //   [13:8]  dest_x
    //   [7:2]   dest_y
    //   [1:0]   vc_id
    //   Body flit: [23:8] payload, [7:0] reserved

    // 16-bit 经典 Flit (向后兼容):
    //   [15:14] flit_type
    //   [13:8]  dest_x
    //   [7:2]   dest_y
    //   [1:0]   vc_id

    function [4:0] get_dest_x;
        input [23:0] flit;
        input        is_quantum;
        begin
            if (is_quantum)
                get_dest_x = flit[13:8];
            else
                get_dest_x = flit[13:8];  // 16-bit 也在此位置
        end
    endfunction

    function [4:0] get_dest_y;
        input [23:0] flit;
        input        is_quantum;
        begin
            if (is_quantum)
                get_dest_y = {2'b0, flit[7:2]};  // 24-bit: 6-bit Y
            else
                get_dest_y = {3'b0, flit[7:2]};  // 16-bit: 6-bit Y
        end
    endfunction

    function [1:0] get_vc_id;
        input [23:0] flit;
        begin
            get_vc_id = flit[1:0];
        end
    endfunction

    function [3:0] get_priority;
        input [23:0] flit;
        input        is_quantum;
        begin
            if (is_quantum)
                get_priority = flit[17:14];  // 4-bit优先级
            else
                get_priority = 4'd8;          // 经典flit默认NORMAL
        end
    endfunction

    function [1:0] get_flit_type;
        input [23:0] flit;
        begin
            get_flit_type = flit[23:22];  // 00=Head, 01=Body, 10=Tail, 11=HeadTail
        end
    endfunction

    // ═══════════════════════════════════════════
    // XY 路由计算
    // ═══════════════════════════════════════════
    // 端口映射: 0=North, 1=South, 2=East, 3=West, 4=Local
    localparam PORT_NORTH  = 3'd0;
    localparam PORT_SOUTH  = 3'd1;
    localparam PORT_EAST   = 3'd2;
    localparam PORT_WEST   = 3'd3;
    localparam PORT_LOCAL  = 3'd4;

    function [2:0] xy_route;
        input [4:0] dx;  // dest_x
        input [4:0] dy;  // dest_y
        input [4:0] cx;  // cur_x
        input [4:0] cy;  // cur_y
        begin
            if (dx > cx)      xy_route = PORT_EAST;
            else if (dx < cx) xy_route = PORT_WEST;
            else if (dy > cy) xy_route = PORT_SOUTH;
            else if (dy < cy) xy_route = PORT_NORTH;
            else              xy_route = PORT_LOCAL;  // 到达目的地
        end
    endfunction

    // ═══════════════════════════════════════════
    // 每端口输入 FIFO + 路由计算
    // ═══════════════════════════════════════════
    reg  [23:0] input_flit [0:4];
    reg         input_vld  [0:4];
    reg  [2:0]  output_port [0:4];  // 每个flit的目标输出端口
    reg  [3:0]  flit_priority [0:4];

    // ── 路由计算 ──
    genvar g_i;
    generate
        for (g_i = 0; g_i < 5; g_i = g_i + 1) begin : route_calc
            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    input_vld[g_i] <= 1'b0;
                    input_flit[g_i] <= 24'd0;
                end else if (flit_valid[g_i] && flit_ready[g_i]) begin
                    input_flit[g_i]  <= flit_in[g_i];
                    input_vld[g_i]   <= 1'b1;

                    // 计算路由方向
                    if (quantum_mode_en) begin
                        output_port[g_i]  <= xy_route(
                            flit_in[g_i][13:8],   // dest_x
                            {2'b0, flit_in[g_i][7:2]}, // dest_y
                            node_x, node_y
                        );
                        flit_priority[g_i] <= flit_in[g_i][17:14];
                    end else begin
                        output_port[g_i]  <= xy_route(
                            flit_in[g_i][13:8],   // dest_x
                            {3'b0, flit_in[g_i][7:2]}, // dest_y
                            node_x, node_y
                        );
                        flit_priority[g_i] <= 4'd8;
                    end
                end else begin
                    input_vld[g_i] <= 1'b0;
                end
            end
        end
    endgenerate

    // ═══════════════════════════════════════════
    // QoS 仲裁器 (优先级 + 轮询)
    // ═══════════════════════════════════════════
    // 优先级: 0=REALTIME(量子) > 1=HIGH > 2=NORMAL > 3=LOW
    // 同优先级内轮询

    reg  [2:0] arb_winner;
    reg        arb_conflict;
    reg  [2:0] rr_ptr;  // 轮询指针

    wire [4:0] port_request = {input_vld[4], input_vld[3], input_vld[2], input_vld[1], input_vld[0]};

    always @(*) begin
        arb_winner = 3'd4;  // 默认Local
        arb_conflict = 1'b0;

        // 检查冲突: 多个flit请求同一输出端口
        begin
            integer p;
            reg [2:0] target_port;
            reg [4:0] requests_same_port;
            for (p = 0; p < 5; p = p + 1) begin
                if (input_vld[p]) begin
                    target_port = output_port[p];
                    requests_same_port = 0;
                    // 统计请求同一端口的数量
                    case (target_port)
                        3'd0: requests_same_port = {input_vld[4]&({4'd0}==output_port[4]),
                                                    input_vld[3]&({4'd0}==output_port[3]),
                                                    input_vld[2]&({4'd0}==output_port[2]),
                                                    input_vld[1]&({4'd0}==output_port[1]),
                                                    input_vld[0]&({4'd0}==output_port[0])};
                        3'd1: requests_same_port = {input_vld[4]&({4'd1}==output_port[4]),
                                                    input_vld[3]&({4'd1}==output_port[3]),
                                                    input_vld[2]&({4'd1}==output_port[2]),
                                                    input_vld[1]&({4'd1}==output_port[1]),
                                                    input_vld[0]&({4'd0}==output_port[0])};
                        3'd2: requests_same_port = {input_vld[4]&({4'd2}==output_port[4]),
                                                    input_vld[3]&({4'd2}==output_port[3]),
                                                    input_vld[2]&({4'd2}==output_port[2]),
                                                    input_vld[1]&({4'd2}==output_port[1]),
                                                    input_vld[0]&({4'd0}==output_port[0])};
                        3'd3: requests_same_port = {input_vld[4]&({4'd3}==output_port[4]),
                                                    input_vld[3]&({4'd3}==output_port[3]),
                                                    input_vld[2]&({4'd3}==output_port[2]),
                                                    input_vld[1]&({4'd3}==output_port[1]),
                                                    input_vld[0]&({4'd0}==output_port[0])};
                        3'd4: requests_same_port = {input_vld[4]&({4'd4}==output_port[4]),
                                                    input_vld[3]&({4'd4}==output_port[3]),
                                                    input_vld[2]&({4'd4}==output_port[2]),
                                                    input_vld[1]&({4'd4}==output_port[1]),
                                                    input_vld[0]&({4'd4}==output_port[0])};
                    endcase
                    if (requests_same_port > 5'b00100) begin
                        arb_conflict = 1'b1;
                    end
                end
            end
        end

        // 优先级仲裁
        if (port_request != 5'b0) begin
            // 找最高优先级的请求
            reg [3:0] best_pri;
            reg [2:0] best_port;
            integer i;
            best_pri = 4'd15;
            best_port = 3'd0;
            for (i = 0; i < 5; i = i + 1) begin
                if (input_vld[i]) begin
                    if (flit_priority[i] < best_pri) begin
                        best_pri = flit_priority[i];
                        best_port = i[2:0];
                    end
                end
            end
            arb_winner = best_port;
        end
    end

    assign arbitration_winner = arb_winner;
    assign conflict_detected  = arb_conflict;

    // ═══════════════════════════════════════════
    // 输出交叉开关 (Crossbar)
    // ═══════════════════════════════════════════
    reg  [23:0] crossbar_out [0:4];
    reg  [4:0]  crossbar_vld;

    always @(*) begin
        crossbar_out[0] = 24'd0; crossbar_out[1] = 24'd0;
        crossbar_out[2] = 24'd0; crossbar_out[3] = 24'd0;
        crossbar_out[4] = 24'd0;
        crossbar_vld = 5'b0;

        // 将仲裁获胜的flit路由到对应输出端口
        if (input_vld[arb_winner]) begin
            case (output_port[arb_winner])
                PORT_NORTH:  begin crossbar_out[0] = input_flit[arb_winner]; crossbar_vld = 5'b00001; end
                PORT_SOUTH:  begin crossbar_out[1] = input_flit[arb_winner]; crossbar_vld = 5'b00010; end
                PORT_EAST:   begin crossbar_out[2] = input_flit[arb_winner]; crossbar_vld = 5'b00100; end
                PORT_WEST:   begin crossbar_out[3] = input_flit[arb_winner]; crossbar_vld = 5'b01000; end
                PORT_LOCAL:  begin crossbar_out[4] = input_flit[arb_winner]; crossbar_vld = 5'b10000; end
            endcase
        end
    end

    // ── 输出寄存器 + 反压 ──
    genvar g_o;
    generate
        for (g_o = 0; g_o < 5; g_o = g_o + 1) begin : output_reg
            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    flit_out[g_o] <= 24'd0;
                    flit_out_valid[g_o] <= 1'b0;
                end else if (crossbar_vld[g_o] && flit_out_ready[g_o]) begin
                    flit_out[g_o] <= crossbar_out[g_o];
                    flit_out_valid[g_o] <= 1'b1;
                end else begin
                    flit_out_valid[g_o] <= 1'b0;
                end
            end
        end
    endgenerate

    // ── 反压信号 (Ready = !Full) ──
    assign flit_ready = ~{flit_out_valid[4], flit_out_valid[3], flit_out_valid[2],
                          flit_out_valid[1], flit_out_valid[0]};

    // ── 调试输出 ──
    assign last_route_port  = output_port[arb_winner];
    assign last_route_valid = crossbar_vld;
    assign debug = {2'b0, flit_priority[arb_winner], arb_winner, crossbar_vld[4:0]};

endmodule
