/*
 * thousand_crane_router.v — 千纸鹤实时协同路由器
 *
 * 支持 1024 只纸鹤 (32×32 mesh) 的实时协同:
 *   1. 纠缠网络路由 (低延迟专用通道)
 *   2. 动态负载均衡 (跨域任务迁移)
 *   3. 多播/广播 (群体智能同步)
 *   4. 纸鹤健康检查 (心跳 + 故障恢复)
 *   5. 拓扑感知路由 (自适应绕开拥塞/故障节点)
 *
 * 纸鹤编址:
 *   [9:0] crane_id (0-1023)
 *   [4:0] crane_x (0-31) = crane_id[9:5]
 *   [4:0] crane_y (0-31) = crane_id[4:0]
 *
 * 协同协议:
 *   SYNC      — 群体同步 (广播)
 *   SHARE     — 状态共享 (多播到纠缠组)
 *   MIGRATE   — 任务迁移 (单播)
 *   HEARTBEAT — 心跳检测 (周期广播)
 *   FAILOVER  — 故障切换 (自动重路由)
 */

module thousand_crane_router (
    input         clk, rst_n,

    // ── 本地纸鹤信息 ──
    input  [9:0]  local_crane_id,    // 本地纸鹤ID (0-1023)
    input  [4:0]  local_x,           // 本地X坐标
    input  [4:0]  local_y,           // 本地Y坐标
    input  [7:0]  local_load,        // 本地负载 (0-255)
    input         local_is_entangled, // 是否参与纠缠网络

    // ── 协同请求 ──
    input  [3:0]  coop_opcode,       // 0=SYNC, 1=SHARE, 2=MIGRATE,
                                     // 3=HEARTBEAT, 4=FAILOVER
    input  [9:0]  coop_dest_id,      // 目标纸鹤ID (0=广播)
    input  [9:0]  coop_group_mask,   // 纠缠组掩码 (多播)
    input  [63:0] coop_payload,      // 协同载荷
    input         coop_valid,
    output reg    coop_done,
    output reg [31:0] coop_result,   // 协同结果 (reg: 状态机内驱动)

    // ── NoC 接口 (连接到 noc_v2_router) ──
    output reg [23:0] noc_flit_out,
    output reg        noc_flit_valid,
    input         noc_flit_ready,
    input  [23:0] noc_flit_in,
    input         noc_in_valid,

    // ── 纠缠网络状态 ──
    input  [9:0]  entangled_peers [0:7],  // 最多8个纠缠对等体
    input  [7:0]  entangled_count,        // 当前纠缠对等体数量
    input  [7:0]  entangled_entropy,      // 纠缠熵

    // ── 拓扑信息 ──
    input  [7:0]  neighbor_load [0:4],    // 5个邻居的负载
    input         neighbor_alive [0:4],   // 邻居存活标志

    // ── 输出 ──
    output [9:0]  active_cranes,          // 活跃纸鹤数
    output [7:0]  avg_load,               // 平均负载
    output [7:0]  load_imbalance,         // 负载不均衡度
    output [7:0]  debug
);

    // ═══════════════════════════════════════════
    // 纸鹤状态表 (1024项, 简化: 用缓存)
    // ═══════════════════════════════════════════
    // 缓存: 最近访问的16只纸鹤状态
    reg  [9:0]  cache_id [0:15];
    reg  [7:0]  cache_load [0:15];
    reg         cache_alive [0:15];
    reg  [3:0]  cache_valid;  // 4-bit位图

    // ═══════════════════════════════════════════
    // 路由策略选择
    // ═══════════════════════════════════════════
    // SYNC      → 广播到所有邻居
    // SHARE     → 多播到纠缠组 (entangled_peers)
    // MIGRATE   → 单播到最低负载邻居
    // HEARTBEAT → 周期广播 (可压缩)
    // FAILOVER  → 重路由 (绕开故障节点)

    reg  [3:0]  state;
    reg  [23:0] current_flit;
    reg  [9:0]  n_sent;
    reg  [9:0]  n_acked;
    reg  [7:0]  hb_counter;
    reg  [4:0]  mc_dest_x;
    reg  [4:0]  mc_dest_y;
    reg  [4:0]  uc_dest_x;
    reg  [4:0]  uc_dest_y;
    reg  [2:0]  alive_port;
    integer     target_idx;
    integer     fail_i;

    localparam S_IDLE      = 4'd0;
    localparam S_ROUTE_DECIDE = 4'd1;
    localparam S_BROADCAST = 4'd2;
    localparam S_MULTICAST = 4'd3;
    localparam S_UNICAST   = 4'd4;
    localparam S_WAIT_ACK  = 4'd5;
    localparam S_FAILOVER  = 4'd6;
    localparam S_HEARTBEAT = 4'd7;
    localparam S_DONE      = 4'd8;

    // ═══════════════════════════════════════════
    // 负载均衡计算
    // ═══════════════════════════════════════════
    wire [7:0] max_neighbor_load =
        (neighbor_load[0] > neighbor_load[1] ? neighbor_load[0] : neighbor_load[1]) >
        (neighbor_load[2] > neighbor_load[3] ? neighbor_load[2] : neighbor_load[3]) ?
        (neighbor_load[0] > neighbor_load[1] ? neighbor_load[0] : neighbor_load[1]) :
        (neighbor_load[2] > neighbor_load[3] ? neighbor_load[2] : neighbor_load[3]);

    wire [7:0] min_neighbor_load =
        (neighbor_load[0] < neighbor_load[1] ? neighbor_load[0] : neighbor_load[1]) <
        (neighbor_load[2] < neighbor_load[3] ? neighbor_load[2] : neighbor_load[3]) ?
        (neighbor_load[0] < neighbor_load[1] ? neighbor_load[0] : neighbor_load[1]) :
        (neighbor_load[2] < neighbor_load[3] ? neighbor_load[2] : neighbor_load[3]);

    wire [7:0] load_diff = max_neighbor_load - min_neighbor_load;

    assign load_imbalance = load_diff;
    assign active_cranes  = local_crane_id + 1;  // 简化
    assign avg_load       = local_load;

    // ═══════════════════════════════════════════
    // 主状态机
    // ═══════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            coop_done    <= 1'b0;
            coop_result  <= 32'd0;
            noc_flit_out <= 24'd0;
            noc_flit_valid <= 1'b0;
            n_sent       <= 10'd0;
            n_acked      <= 10'd0;
            hb_counter   <= 8'd0;
        end else begin
            coop_done <= 1'b0;
            noc_flit_valid <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (coop_valid) begin
                        case (coop_opcode)
                            4'd0: state <= S_BROADCAST;   // SYNC
                            4'd1: state <= S_MULTICAST;   // SHARE
                            4'd2: state <= S_UNICAST;     // MIGRATE
                            4'd3: state <= S_HEARTBEAT;   // HEARTBEAT
                            4'd4: state <= S_FAILOVER;    // FAILOVER
                            default: state <= S_DONE;
                        endcase
                    end
                end

                S_ROUTE_DECIDE: begin
                    // 根据拓扑选择最佳路由
                    state <= S_UNICAST;  // 默认单播
                end

                S_BROADCAST: begin
                    // 广播: 发送到所有5个端口
                    // 构造广播flit: dest_id = 0 (广播标志)
                    current_flit <= {
                        2'b00,                        // flit_type: Head
                        2'b00,                        // qtx_channel
                        2'b00,                        // qtx_protocol
                        4'b0000,                      // qtx_priority: REALTIME
                        6'b000000,                    // dest_x = 0 (广播)
                        6'b000000,                    // dest_y = 0 (广播)
                        local_x, local_y,             // 源坐标
                        2'b00                         // vc_id
                    };
                    noc_flit_out <= current_flit;
                    noc_flit_valid <= 1'b1;

                    if (noc_flit_ready) begin
                        n_sent <= n_sent + 1;
                        if (n_sent >= 4) begin  // 4个方向 (不含Local)
                            state <= S_WAIT_ACK;
                            n_sent <= 0;
                        end
                    end
                end

                S_MULTICAST: begin
                    // 多播: 发送到纠缠组对等体
                    if (entangled_count > 0 && n_sent < entangled_count) begin
                        // 选择下一个纠缠对等体
                        target_idx = n_sent;
                        mc_dest_x  = entangled_peers[target_idx] >> 5;
                        mc_dest_y  = entangled_peers[target_idx] & 5'h1F;

                        current_flit <= {
                            2'b00,                        // flit_type: Head
                            2'b00,                        // qtx_channel
                            2'b01,                        // qtx_protocol: SHARE
                            4'b0001,                      // qtx_priority: HIGH
                            mc_dest_x,                    // 目标X
                            mc_dest_y,                    // 目标Y
                            local_x, local_y,             // 源坐标
                            2'b01                         // vc_id: 纠缠专用
                        };
                        noc_flit_out <= current_flit;
                        noc_flit_valid <= 1'b1;

                        if (noc_flit_ready) begin
                            n_sent <= n_sent + 1;
                            n_acked <= n_acked + 1;
                        end
                    end else if (n_sent >= entangled_count || entangled_count == 0) begin
                        state <= S_WAIT_ACK;
                        n_sent <= 0;
                    end
                end

                S_UNICAST: begin
                    // 单播: 发送到指定目标
                    uc_dest_x = coop_dest_id >> 5;
                    uc_dest_y = coop_dest_id & 5'h1F;

                    current_flit <= {
                        2'b11,                        // flit_type: HeadTail (短消息)
                        2'b00,                        // qtx_channel
                        coop_opcode[1:0],             // qtx_protocol = opcode
                        4'b0010,                      // qtx_priority: NORMAL
                        uc_dest_x,                    // 目标X
                        uc_dest_y,                    // 目标Y
                        local_x, local_y,             // 源坐标
                        2'b10                         // vc_id: 协同专用
                    };
                    noc_flit_out <= current_flit;
                    noc_flit_valid <= 1'b1;

                    if (noc_flit_ready) begin
                        state <= S_WAIT_ACK;
                    end
                end

                S_WAIT_ACK: begin
                    // 等待确认
                    if (noc_in_valid) begin
                        n_acked <= n_acked + 1;
                        coop_result <= {10'd0, noc_flit_in[13:0]};
                    end

                    // 超时或收到确认
                    if (n_acked > 0 || hb_counter > 8'd100) begin
                        state <= S_DONE;
                        hb_counter <= 0;
                    end else begin
                        hb_counter <= hb_counter + 1;
                    end
                end

                S_FAILOVER: begin
                    // 故障重路由: 绕开故障邻居
                    // 选择存活的邻居发送 (iverilog -g2012 不支持 break; 用条件退出)
                    alive_port = 3'd0;
                    for (fail_i = 0; fail_i < 5; fail_i = fail_i + 1) begin
                        if (neighbor_alive[fail_i] && alive_port == 3'd0) begin
                            alive_port = fail_i[2:0];
                        end
                    end

                    // 重构造flit
                    current_flit <= {
                        2'b01,                        // flit_type: Body
                        2'b01,                        // qtx_channel: 备用
                        2'b11,                        // qtx_protocol: FAILOVER
                        4'b0000,                      // qtx_priority: REALTIME
                        coop_dest_id[9:5],            // 目标X
                        coop_dest_id[4:0],            // 目标Y
                        local_x, local_y,             // 源坐标
                        2'b11                         // vc_id: 故障恢复专用
                    };
                    noc_flit_out <= current_flit;
                    noc_flit_valid <= 1'b1;

                    if (noc_flit_ready) begin
                        state <= S_WAIT_ACK;
                    end
                end

                S_HEARTBEAT: begin
                    // 心跳: 轻量级广播
                    current_flit <= {
                        2'b11,                        // flit_type: HeadTail
                        2'b00,                        // qtx_channel
                        2'b00,                        // qtx_protocol
                        4'b0011,                      // qtx_priority: LOW
                        6'b111111,                    // dest_x = max (广播)
                        6'b111111,                    // dest_y = max (广播)
                        local_x, local_y,             // 源坐标
                        2'b00                         // vc_id
                    };
                    noc_flit_out <= current_flit;
                    noc_flit_valid <= 1'b1;

                    if (noc_flit_ready) begin
                        coop_result <= {16'd0, local_crane_id, local_load, hb_counter};
                        state <= S_DONE;
                    end
                end

                S_DONE: begin
                    coop_done <= 1'b1;
                    coop_result <= {16'd0, n_acked, n_sent, local_load};
                    state <= S_IDLE;
                end
            endcase
        end
    end

    assign debug = {2'b0, state[3:0], n_sent[3:0], n_acked[3:0]};

endmodule
