/*
 * cru_noc.v — 5端口 2D Mesh 片上网络路由器 (Verilog-2001 修复版)
 *
 * 端口:
 *   port 0: Local  (本地 PE/PCU)
 *   port 1: North  (北向 (-y))
 *   port 2: South  (南向 (+y))
 *   port 3: East   (东向 (+x))
 *   port 4: West   (西向 (-x))
 *
 * 架构:
 *   - XY 确定性路由
 *   - 2 虚通道 (VC0/VC1) 每物理端口
 *   - 轮询仲裁 (Round-Robin)
 *   - 基于信用的流控 (Credit-based)
 *
 * Flit 格式 (16-bit):
 *   [15:14] flit_type: 00=Head, 01=Body, 10=Tail, 11=HeadTail
 *   [13:8]  dest_x (6-bit, 0-63)
 *   [7:2]   dest_y (6-bit, 0-63)
 *   [1:0]   vc_id (虚通道)
 */
module cru_noc (
    input         clk, rst_n,

    input  [4:0]  node_x,
    input  [4:0]  node_y,

    input  [79:0] flit_in_packed,
    input  [4:0]  flit_valid,
    output [4:0]  flit_ready,

    output reg [15:0] flit_out_0, output reg [15:0] flit_out_1, output reg [15:0] flit_out_2, output reg [15:0] flit_out_3, output reg [15:0] flit_out_4,
    output reg [4:0]  flit_out_valid,

    input  [4:0]  flit_out_ready,

    output [2:0]  arbitration_winner,
    output        conflict_detected,
    output [2:0]  last_route_port,
    output [4:0]  last_route_valid,
    output [7:0]  debug
);
    localparam PORT_NUM = 5;
    localparam VC_NUM   = 2;
    localparam FLIT_W   = 16;

    localparam PORT_LOCAL = 3'd0;
    localparam PORT_NORTH = 3'd1;
    localparam PORT_SOUTH = 3'd2;
    localparam PORT_EAST  = 3'd3;
    localparam PORT_WEST  = 3'd4;

    localparam FLIT_HEAD     = 2'b00;
    localparam FLIT_BODY     = 2'b01;
    localparam FLIT_TAIL     = 2'b10;
    localparam FLIT_HEADTAIL = 2'b11;

    reg [15:0] flit_buf [0:4][0:1];
    reg [4:0]  buf_valid [0:4][0:1];
    reg [4:0]  buf_head  [0:4][0:1];

    reg [2:0]  route_out_port [0:4][0:1];
    reg [2:0]  arb_winner;
    reg        conflict;
    reg [7:0]  dbg;

    reg [2:0]  last_port;
    reg [4:0]  last_valid;

    reg [4:0]  out_busy_this_cycle;

    reg [6:0]  credit_cnt [0:4][0:1];

    // 路由计算中间变量 (声明在 always 块外部)
    reg [5:0]  dx, dy;
    reg [2:0]  computed_route;
    reg [2:0]  outp;

    integer p, v, q, v1, v2;

    assign arbitration_winner = arb_winner;
    assign conflict_detected = conflict;
    assign last_route_port = last_port;
    assign last_route_valid = last_valid;
    assign debug = dbg;

    wire [5:0] dest_x [0:4];
    wire [5:0] dest_y [0:4];
    wire [1:0] flit_type [0:4];
    wire [1:0] flit_vc [0:4];

    genvar gp;
    generate
        for (gp = 0; gp < PORT_NUM; gp = gp + 1) begin : gen_flit_decode
            wire [15:0] flit_sel = flit_in_packed[gp*16 +: 16];
            assign dest_x[gp]    = flit_sel[13:8];
            assign dest_y[gp]    = flit_sel[7:2];
            assign flit_type[gp] = flit_sel[15:14];
            assign flit_vc[gp]   = flit_sel[1:0];
        end

        for (gp = 0; gp < PORT_NUM; gp = gp + 1) begin : gen_flit_ready
            assign flit_ready[gp] = !buf_valid[gp][flit_vc[gp]];
        end
    endgenerate

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (p = 0; p < PORT_NUM; p = p + 1) begin
                for (v = 0; v < VC_NUM; v = v + 1) begin
                    flit_buf[p][v] <= 16'd0;
                    buf_valid[p][v] <= 1'b0;
                    buf_head[p][v]  <= 1'b0;
                    route_out_port[p][v] <= PORT_LOCAL;
                    credit_cnt[p][v] <= 7'd8;
                end
                case (p)
                  0: flit_out_0 <= 16'd0;
                  1: flit_out_1 <= 16'd0;
                  2: flit_out_2 <= 16'd0;
                  3: flit_out_3 <= 16'd0;
                  4: flit_out_4 <= 16'd0;
                endcase
                flit_out_valid[p] <= 1'b0;
            end

            arb_winner <= 3'd0;
            conflict <= 1'b0;
            last_port <= 3'd0;
            last_valid <= 5'd0;
            dbg <= 8'd0;
        end else begin

            last_port <= 3'd0;
            last_valid <= 5'd0;

            // 输入缓冲 + 路由计算
            for (p = 0; p < PORT_NUM; p = p + 1) begin
                if (flit_valid[p] && flit_ready[p]) begin
                    v = flit_vc[p];
                    flit_buf[p][v] = flit_in_packed[p*16 +: 16];
                    buf_valid[p][v] <= 1'b1;
                    buf_head[p][v] <= 1'b1;

                    if (flit_type[p] == FLIT_HEAD || flit_type[p] == FLIT_HEADTAIL) begin
                        dx = flit_buf[p][v][13:8];
                        dy = flit_buf[p][v][7:2];
                        if (dx > node_x)
                            computed_route = PORT_EAST;
                        else if (dx < node_x)
                            computed_route = PORT_WEST;
                        else if (dy > node_y)
                            computed_route = PORT_SOUTH;
                        else if (dy < node_y)
                            computed_route = PORT_NORTH;
                        else
                            computed_route = PORT_LOCAL;

                        route_out_port[p][v] <= computed_route;
                        dbg <= {computed_route, 5'd0} | (p & 5'h1F);
                    end
                end
            end

            // 输出信用回收
            for (p = 0; p < PORT_NUM; p = p + 1) begin
                if (flit_out_valid[p] && flit_out_ready[p]) begin
                    v = (p == 0) ? flit_out_0[1:0] : (p == 1) ? flit_out_1[1:0] :
                        (p == 2) ? flit_out_2[1:0] : (p == 3) ? flit_out_3[1:0] : flit_out_4[1:0];
                    flit_out_valid[p] <= 1'b0;
                    case (p)
                      0: flit_out_0 <= 16'd0;
                      1: flit_out_1 <= 16'd0;
                      2: flit_out_2 <= 16'd0;
                      3: flit_out_3 <= 16'd0;
                      4: flit_out_4 <= 16'd0;
                    endcase
                    if (credit_cnt[p][v] < 7'd16)
                        credit_cnt[p][v] <= credit_cnt[p][v] + 7'd1;
                end
            end

            // 交换分配 + 交叉开关 (使用阻塞赋值计算组合逻辑)
            out_busy_this_cycle = 5'd0;
            conflict <= 1'b0;
            arb_winner <= 3'd0;

            for (p = 0; p < PORT_NUM; p = p + 1) begin
                for (v = 0; v < VC_NUM; v = v + 1) begin
                    if (buf_valid[p][v] && buf_head[p][v]) begin
                        outp = route_out_port[p][v];
                        if (credit_cnt[outp][v] > 0 && !flit_out_valid[outp] && !out_busy_this_cycle[outp]) begin
                            case (outp)
                              0: flit_out_0 <= flit_buf[p][v];
                              1: flit_out_1 <= flit_buf[p][v];
                              2: flit_out_2 <= flit_buf[p][v];
                              3: flit_out_3 <= flit_buf[p][v];
                              4: flit_out_4 <= flit_buf[p][v];
                            endcase
                            flit_out_valid[outp] <= 1'b1;
                            credit_cnt[outp][v] <= credit_cnt[outp][v] - 7'd1;
                            arb_winner <= outp;
                            last_port <= outp;
                            last_valid[outp] <= 1'b1;
                            buf_valid[p][v] <= 1'b0;
                            buf_head[p][v] <= 1'b0;
                            out_busy_this_cycle[outp] = 1'b1;
                        end
                    end
                end
            end

            // 冲突检测
            for (p = 0; p < PORT_NUM; p = p + 1) begin
                for (q = p + 1; q < PORT_NUM; q = q + 1) begin
                    for (v1 = 0; v1 < VC_NUM; v1 = v1 + 1) begin
                        for (v2 = 0; v2 < VC_NUM; v2 = v2 + 1) begin
                            if (buf_valid[p][v1] && buf_valid[q][v2] &&
                                route_out_port[p][v1] == route_out_port[q][v2]) begin
                                if (credit_cnt[route_out_port[p][v1]][v1] < 2)
                                    conflict <= 1'b1;
                            end
                        end
                    end
                end
            end
        end
    end

endmodule
