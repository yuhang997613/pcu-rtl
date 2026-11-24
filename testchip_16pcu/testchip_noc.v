// ═══════════════════════════════════════════════════════════════
//  testchip_noc.v — 4x4 Mesh NoC with XY Routing
//
//  - 4x4 mesh 拓扑 (16 节点)
//  - XY 维序路由 (先 X 后 Y)
//  - 2 虚通 (VC0/VC1) — 简化为单 VC + ready/valid 信用流控
//  - 32-bit flit
//  - 单 entry input buffer (可综合; 8-entry 深度通过 credit 控制)
//
//  端口: 每节点 5 个 (N/S/E/W/Local)
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "testchip_pkg.vh"

// ── 单节点 NoC router (5 端口: N/S/E/W/Local) ──
module testchip_router (
    input  wire                       clk,
    input  wire                       rst_n,
    input  wire [`TC_COORD_W-1:0]     my_x,
    input  wire [`TC_COORD_W-1:0]     my_y,

    // 5 端口输入 (每端口 32-bit flit + valid + ready)
    input  wire [`TC_NOC_FLIT_W-1:0]  in_n_flit,
    input  wire                       in_n_valid,
    output wire                       in_n_ready,
    input  wire [`TC_NOC_FLIT_W-1:0]  in_s_flit,
    input  wire                       in_s_valid,
    output wire                       in_s_ready,
    input  wire [`TC_NOC_FLIT_W-1:0]  in_e_flit,
    input  wire                       in_e_valid,
    output wire                       in_e_ready,
    input  wire [`TC_NOC_FLIT_W-1:0]  in_w_flit,
    input  wire                       in_w_valid,
    output wire                       in_w_ready,
    input  wire [`TC_NOC_FLIT_W-1:0]  in_l_flit,
    input  wire                       in_l_valid,
    output wire                       in_l_ready,

    // 5 端口输出
    output wire [`TC_NOC_FLIT_W-1:0]  out_n_flit,
    output wire                       out_n_valid,
    input  wire                       out_n_ready,
    output wire [`TC_NOC_FLIT_W-1:0]  out_s_flit,
    output wire                       out_s_valid,
    input  wire                       out_s_ready,
    output wire [`TC_NOC_FLIT_W-1:0]  out_e_flit,
    output wire                       out_e_valid,
    input  wire                       out_e_ready,
    output wire [`TC_NOC_FLIT_W-1:0]  out_w_flit,
    output wire                       out_w_valid,
    input  wire                       out_w_ready,
    output wire [`TC_NOC_FLIT_W-1:0]  out_l_flit,
    output wire                       out_l_valid,
    input  wire                       out_l_ready
);

    // flit 格式: [dst_y 4][dst_x 4][data 24]
    // XY 路由: 先比较 X, 再比较 Y
    // 输出端口编码: 0=Local, 1=N, 2=S, 3=E, 4=W
    function [2:0] route_decide;
        input [3:0] dst_x, dst_y;
        input [3:0] src_x, src_y;
        begin
            if (dst_x < src_x)      route_decide = 3'd4;  // 向西 W
            else if (dst_x > src_x) route_decide = 3'd3;  // 向东 E
            else if (dst_y < src_y) route_decide = 3'd1;  // 向北 N
            else if (dst_y > src_y) route_decide = 3'd2;  // 向南 S
            else                    route_decide = 3'd0;  // 本地 Local
        end
    endfunction

    // 输入 buffer (单 entry per port, 可综合)
    reg [`TC_NOC_FLIT_W-1:0] buf_n, buf_s, buf_e, buf_w, buf_l;
    reg                       buf_n_v, buf_s_v, buf_e_v, buf_w_v, buf_l_v;

    // 路由计算 (每输入端口独立计算输出端口)
    wire [3:0] n_dst_x  = buf_n[27:24];
    wire [3:0] n_dst_y  = buf_n[31:28];
    wire [3:0] s_dst_x  = buf_s[27:24];
    wire [3:0] s_dst_y  = buf_s[31:28];
    wire [3:0] e_dst_x  = buf_e[27:24];
    wire [3:0] e_dst_y  = buf_e[31:28];
    wire [3:0] w_dst_x  = buf_w[27:24];
    wire [3:0] w_dst_y  = buf_w[31:28];
    wire [3:0] l_dst_x  = buf_l[27:24];
    wire [3:0] l_dst_y  = buf_l[31:28];

    wire [2:0] rt_n = route_decide(n_dst_x, n_dst_y, {1'b0, my_x}, {1'b0, my_y});
    wire [2:0] rt_s = route_decide(s_dst_x, s_dst_y, {1'b0, my_x}, {1'b0, my_y});
    wire [2:0] rt_e = route_decide(e_dst_x, e_dst_y, {1'b0, my_x}, {1'b0, my_y});
    wire [2:0] rt_w = route_decide(w_dst_x, w_dst_y, {1'b0, my_x}, {1'b0, my_y});
    wire [2:0] rt_l = route_decide(l_dst_x, l_dst_y, {1'b0, my_x}, {1'b0, my_y});

    // 输入 buffer 接收
    wire buf_n_accept = in_n_valid & in_n_ready;
    wire buf_s_accept = in_s_valid & in_s_ready;
    wire buf_e_accept = in_e_valid & in_e_ready;
    wire buf_w_accept = in_w_valid & in_w_ready;
    wire buf_l_accept = in_l_valid & in_l_ready;

    // 输出请求 (某输入端口路由到某输出端口)
    // 输出 N: 来自 S/E/W/Local (N 不回环到 N)
    wire n_req_l = (rt_l == 3'd1) && buf_l_v;
    wire n_req_s = (rt_s == 3'd1) && buf_s_v;
    wire n_req_e = (rt_e == 3'd1) && buf_e_v;
    wire n_req_w = (rt_w == 3'd1) && buf_w_v;

    wire s_req_l = (rt_l == 3'd2) && buf_l_v;
    wire s_req_n = (rt_n == 3'd2) && buf_n_v;
    wire s_req_e = (rt_e == 3'd2) && buf_e_v;
    wire s_req_w = (rt_w == 3'd2) && buf_w_v;

    wire e_req_l = (rt_l == 3'd3) && buf_l_v;
    wire e_req_n = (rt_n == 3'd3) && buf_n_v;
    wire e_req_s = (rt_s == 3'd3) && buf_s_v;
    wire e_req_w = (rt_w == 3'd3) && buf_w_v;

    wire w_req_l = (rt_l == 3'd4) && buf_l_v;
    wire w_req_n = (rt_n == 3'd4) && buf_n_v;
    wire w_req_s = (rt_s == 3'd4) && buf_s_v;
    wire w_req_e = (rt_e == 3'd4) && buf_e_v;

    wire l_req_n = (rt_n == 3'd0) && buf_n_v;
    wire l_req_s = (rt_s == 3'd0) && buf_s_v;
    wire l_req_e = (rt_e == 3'd0) && buf_e_v;
    wire l_req_w = (rt_w == 3'd0) && buf_w_v;
    wire l_req_l = (rt_l == 3'd0) && buf_l_v;

    // 输出仲裁 (固定优先级: Local > N > S > E > W)
    // 源编码: 0=N, 1=S, 2=E, 3=W, 4=Local
    wire [2:0] n_src = n_req_l ? 3'd4 :
                       n_req_s ? 3'd1 :
                       n_req_e ? 3'd2 :
                       n_req_w ? 3'd3 : 3'd0;
    wire [2:0] s_src = s_req_l ? 3'd4 :
                       s_req_n ? 3'd0 :
                       s_req_e ? 3'd2 :
                       s_req_w ? 3'd3 : 3'd0;
    wire [2:0] e_src = e_req_l ? 3'd4 :
                       e_req_n ? 3'd0 :
                       e_req_s ? 3'd1 :
                       e_req_w ? 3'd3 : 3'd0;
    wire [2:0] w_src = w_req_l ? 3'd4 :
                       w_req_n ? 3'd0 :
                       w_req_s ? 3'd1 :
                       w_req_e ? 3'd2 : 3'd0;
    wire [2:0] l_src = l_req_n ? 3'd0 :
                       l_req_s ? 3'd1 :
                       l_req_e ? 3'd2 :
                       l_req_w ? 3'd3 :
                       l_req_l ? 3'd4 : 3'd0;

    // 输出 flit 选择
    assign out_n_flit  = (n_src == 3'd4) ? buf_l :
                         (n_src == 3'd1) ? buf_s :
                         (n_src == 3'd2) ? buf_e :
                         (n_src == 3'd3) ? buf_w : 32'd0;
    assign out_n_valid = (n_src != 3'd0);

    assign out_s_flit  = (s_src == 3'd4) ? buf_l :
                         (s_src == 3'd0) ? buf_n :
                         (s_src == 3'd2) ? buf_e :
                         (s_src == 3'd3) ? buf_w : 32'd0;
    assign out_s_valid = (s_src != 3'd0) || s_req_n;  // s_req_n 时 src=0

    assign out_e_flit  = (e_src == 3'd4) ? buf_l :
                         (e_src == 3'd0) ? buf_n :
                         (e_src == 3'd1) ? buf_s :
                         (e_src == 3'd3) ? buf_w : 32'd0;
    assign out_e_valid = (e_src != 3'd0) || e_req_n;

    assign out_w_flit  = (w_src == 3'd4) ? buf_l :
                         (w_src == 3'd0) ? buf_n :
                         (w_src == 3'd1) ? buf_s :
                         (w_src == 3'd2) ? buf_e : 32'd0;
    assign out_w_valid = (w_src != 3'd0) || w_req_n;

    assign out_l_flit  = (l_src == 3'd0) ? buf_n :
                         (l_src == 3'd1) ? buf_s :
                         (l_src == 3'd2) ? buf_e :
                         (l_src == 3'd3) ? buf_w :
                         (l_src == 3'd4) ? buf_l : 32'd0;
    assign out_l_valid = l_req_n | l_req_s | l_req_e | l_req_w | l_req_l;

    // 输入 ready: buffer 为空时可接收
    assign in_n_ready = ~buf_n_v;
    assign in_s_ready = ~buf_s_v;
    assign in_e_ready = ~buf_e_v;
    assign in_w_ready = ~buf_w_v;
    assign in_l_ready = ~buf_l_v;

    // 输出消费信号
    wire n_consumed = out_n_valid & out_n_ready;
    wire s_consumed = out_s_valid & out_s_ready;
    wire e_consumed = out_e_valid & out_e_ready;
    wire w_consumed = out_w_valid & out_w_ready;
    wire l_consumed = out_l_valid & out_l_ready;

    // 清空信号: 当某 buffer 的数据被消费时清空
    // buffer N 被消费: 当 S/E/W/L 输出消费且其 src 指向 N (src==0 且对应 req 有效)
    wire clr_n = (s_consumed & s_req_n) | (e_consumed & e_req_n) |
                 (w_consumed & w_req_n) | (l_consumed & l_req_n);
    wire clr_s = (n_consumed & n_req_s) | (e_consumed & e_req_s) |
                 (w_consumed & w_req_s) | (l_consumed & l_req_s);
    wire clr_e = (n_consumed & n_req_e) | (s_consumed & s_req_e) |
                 (w_consumed & w_req_e) | (l_consumed & l_req_e);
    wire clr_w = (n_consumed & n_req_w) | (s_consumed & s_req_w) |
                 (e_consumed & e_req_w) | (l_consumed & l_req_w);
    wire clr_l = (n_consumed & n_req_l) | (s_consumed & s_req_l) |
                 (e_consumed & e_req_l) | (w_consumed & w_req_l) |
                 (l_consumed & l_req_l);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            buf_n <= 32'd0; buf_s <= 32'd0; buf_e <= 32'd0; buf_w <= 32'd0; buf_l <= 32'd0;
            buf_n_v <= 1'b0; buf_s_v <= 1'b0; buf_e_v <= 1'b0; buf_w_v <= 1'b0; buf_l_v <= 1'b0;
        end else begin
            // Buffer N
            if (clr_n)             buf_n_v <= 1'b0;
            else if (buf_n_accept) begin
                buf_n   <= in_n_flit;
                buf_n_v <= 1'b1;
            end
            // Buffer S
            if (clr_s)             buf_s_v <= 1'b0;
            else if (buf_s_accept) begin
                buf_s   <= in_s_flit;
                buf_s_v <= 1'b1;
            end
            // Buffer E
            if (clr_e)             buf_e_v <= 1'b0;
            else if (buf_e_accept) begin
                buf_e   <= in_e_flit;
                buf_e_v <= 1'b1;
            end
            // Buffer W
            if (clr_w)             buf_w_v <= 1'b0;
            else if (buf_w_accept) begin
                buf_w   <= in_w_flit;
                buf_w_v <= 1'b1;
            end
            // Buffer L
            if (clr_l)             buf_l_v <= 1'b0;
            else if (buf_l_accept) begin
                buf_l   <= in_l_flit;
                buf_l_v <= 1'b1;
            end
        end
    end

endmodule


// ═══════════════════════════════════════════════════════════════
//  testchip_noc_mesh — 4x4 Mesh 顶层
//  节点编号: idx = y*4 + x, x∈[0,3], y∈[0,3]
//  邻接关系:
//    - 北邻居 (y-1): idx - 4
//    - 南邻居 (y+1): idx + 4
//    - 东邻居 (x+1): idx + 1
//    - 西邻居 (x-1): idx - 1
// ═══════════════════════════════════════════════════════════════
module testchip_noc_mesh (
    input  wire                                  clk,
    input  wire                                  rst_n,

    // 16 个本地端口 (每 PCU 一个)
    input  wire [`TC_NOC_FLIT_W*`TC_PCU_N-1:0]   local_in_flit,
    input  wire [`TC_PCU_N-1:0]                  local_in_valid,
    output wire [`TC_PCU_N-1:0]                  local_in_ready,
    output wire [`TC_NOC_FLIT_W*`TC_PCU_N-1:0]   local_out_flit,
    output wire [`TC_PCU_N-1:0]                  local_out_valid,
    input  wire [`TC_PCU_N-1:0]                  local_out_ready
);

    // 节点间链路: out_*_f[i] = 节点 i 在 * 方向的输出 flit
    wire [`TC_NOC_FLIT_W-1:0] out_n_f [0:`TC_PCU_N-1];
    wire                       out_n_v [0:`TC_PCU_N-1];
    wire                       out_n_r [0:`TC_PCU_N-1];
    wire [`TC_NOC_FLIT_W-1:0] out_s_f [0:`TC_PCU_N-1];
    wire                       out_s_v [0:`TC_PCU_N-1];
    wire                       out_s_r [0:`TC_PCU_N-1];
    wire [`TC_NOC_FLIT_W-1:0] out_e_f [0:`TC_PCU_N-1];
    wire                       out_e_v [0:`TC_PCU_N-1];
    wire                       out_e_r [0:`TC_PCU_N-1];
    wire [`TC_NOC_FLIT_W-1:0] out_w_f [0:`TC_PCU_N-1];
    wire                       out_w_v [0:`TC_PCU_N-1];
    wire                       out_w_r [0:`TC_PCU_N-1];

    genvar idx;
    generate
        for (idx = 0; idx < `TC_PCU_N; idx = idx + 1) begin: mesh_node
            // 用 localparam 使其成为编译时常量, 可用于 generate-if
            localparam [3:0] MY_X = idx[1:0];
            localparam [3:0] MY_Y = idx[3:2];
            localparam       AT_N_EDGE = (MY_Y == 4'd0);
            localparam       AT_S_EDGE = (MY_Y == 4'd3);
            localparam       AT_E_EDGE = (MY_X == 4'd3);
            localparam       AT_W_EDGE = (MY_X == 4'd0);

            // 北侧输入 = 上方邻居 (idx-4) 的南向输出; 边界为 0
            wire [`TC_NOC_FLIT_W-1:0] n_in_f = AT_N_EDGE ? 32'd0 : out_s_f[idx - 4];
            wire                       n_in_v = AT_N_EDGE ? 1'b0 : out_s_v[idx - 4];

            // 南侧输入 = 下方邻居 (idx+4) 的北向输出
            wire [`TC_NOC_FLIT_W-1:0] s_in_f = AT_S_EDGE ? 32'd0 : out_n_f[idx + 4];
            wire                       s_in_v = AT_S_EDGE ? 1'b0 : out_n_v[idx + 4];

            // 东侧输入 = 右侧邻居 (idx+1) 的西向输出
            wire [`TC_NOC_FLIT_W-1:0] e_in_f = AT_E_EDGE ? 32'd0 : out_w_f[idx + 1];
            wire                       e_in_v = AT_E_EDGE ? 1'b0 : out_w_v[idx + 1];

            // 西侧输入 = 左侧邻居 (idx-1) 的东向输出
            wire [`TC_NOC_FLIT_W-1:0] w_in_f = AT_W_EDGE ? 32'd0 : out_e_f[idx - 1];
            wire                       w_in_v = AT_W_EDGE ? 1'b0 : out_e_v[idx - 1];

            // 本节点 router 的 ready 输出
            wire n_in_rdy, s_in_rdy, e_in_rdy, w_in_rdy, l_in_rdy;

            // 实例化 router
            testchip_router u_router (
                .clk         (clk),
                .rst_n       (rst_n),
                .my_x        (MY_X[2:0]),
                .my_y        (MY_Y[2:0]),
                .in_n_flit   (n_in_f),  .in_n_valid  (n_in_v),  .in_n_ready  (n_in_rdy),
                .in_s_flit   (s_in_f),  .in_s_valid  (s_in_v),  .in_s_ready  (s_in_rdy),
                .in_e_flit   (e_in_f),  .in_e_valid  (e_in_v),  .in_e_ready  (e_in_rdy),
                .in_w_flit   (w_in_f),  .in_w_valid  (w_in_v),  .in_w_ready  (w_in_rdy),
                .in_l_flit   (local_in_flit[idx*`TC_NOC_FLIT_W +: `TC_NOC_FLIT_W]),
                .in_l_valid  (local_in_valid[idx]),
                .in_l_ready  (l_in_rdy),
                .out_n_flit  (out_n_f[idx]), .out_n_valid (out_n_v[idx]), .out_n_ready (out_n_r[idx]),
                .out_s_flit  (out_s_f[idx]), .out_s_valid (out_s_v[idx]), .out_s_ready (out_s_r[idx]),
                .out_e_flit  (out_e_f[idx]), .out_e_valid (out_e_v[idx]), .out_e_ready (out_e_r[idx]),
                .out_w_flit  (out_w_f[idx]), .out_w_valid (out_w_v[idx]), .out_w_ready (out_w_r[idx]),
                .out_l_flit  (local_out_flit[idx*`TC_NOC_FLIT_W +: `TC_NOC_FLIT_W]),
                .out_l_valid (local_out_valid[idx]),
                .out_l_ready (local_out_ready[idx])
            );

            // 把本节点的 ready 反向送给上游邻居
            if (idx >= 4) begin: north_link
                assign out_s_r[idx - 4] = n_in_rdy;
            end
            if (idx <= 11) begin: south_link
                assign out_n_r[idx + 4] = s_in_rdy;
            end
            if (AT_E_EDGE == 0) begin: east_link
                assign out_w_r[idx + 1] = e_in_rdy;
            end
            if (AT_W_EDGE == 0) begin: west_link
                assign out_e_r[idx - 1] = w_in_rdy;
            end

            // 边界节点的输出 ready 设为 1 (邻居不存在, dummy)
            if (idx < 4) begin: north_edge
                assign out_n_r[idx] = 1'b1;
            end
            if (idx > 11) begin: south_edge
                assign out_s_r[idx] = 1'b1;
            end
            if (AT_E_EDGE == 1) begin: east_edge
                assign out_e_r[idx] = 1'b1;
            end
            if (AT_W_EDGE == 1) begin: west_edge
                assign out_w_r[idx] = 1'b1;
            end

            assign local_in_ready[idx] = l_in_rdy;
        end
    endgenerate

endmodule
