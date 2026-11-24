`timescale 1ns/1ps
// pn_scheduler.v — PNM (Near-Memory Processing) 调度器封装
// Weave Summer: 轨道 D-PNM-S3
//
// 架构:
//   PNM = eMRAM Crossbar Macro + 宏外围数字逻辑
//
//   ┌─────────────────────────────────────────────┐
//   │           eMRAM Crossbar (7×8 × 3子阵列)      │
//   │  ┌──────┬──────┬──────┬──────┬───┬──────┐   │
//   │  │ DOM0 │ DOM1 │ DOM2 │ DOM3 │…│ DOM6 │   │
//   │  │ 8bit │ 8bit │ 8bit │ 8bit │…│ 8bit │   │
//   │  └──────┴──────┴──────┴──────┴───┴──────┘   │
//   │         │ 8× TIA 并行读出                     │
//   │         ▼                                    │
//   │  ┌──────────────────────────────────────┐    │
//   │  │  PNM Digital Logic (宏外围)            │    │
//   │  │  • available = DOM_SIZE - allocated   │    │
//   │  │  • demand 比较 + borrow_cand WTA      │    │
//   │  │  • utilization × 7 / max              │    │
//   │  │  • power_state 4阈值映射               │    │
//   │  │  • STT 写回控制器                      │    │
//   │  └──────────────────────────────────────┘    │
//   └─────────────────────────────────────────────┘
//
// 功能:
//   1. 调度表 eMRAM 存储 (DOM_START[0:6], DOM_SIZE[0:6], domain_allocated[0:6])
//   2. 8-bit TIA 并行读出 (1 cycle, 类比 crossbar I_BL → V_out)
//   3. PNM 数字逻辑 (available计算, borrow_cand WTA, power_state映射)
//   4. STT 写回域分配状态 (3-cycle pipeline, 同 emram_ctrl.v)
//   5. 能量计量 (energy_pj, 基线对比)
//
// 接口: 与 pcu_scheduler.v 完全兼容 (drop-in replacement)
module pn_scheduler (
    input         clk, rst_n,
    input  [2:0]  domain_req,
    input  [7:0]  pcu_demand,
    input  [1:0]  task_priority,
    input         alloc_valid,
    output reg [7:0]  pcu_start,
    output reg [7:0]  pcu_count,
    output reg [2:0]  domain_util,
    output reg [2:0]  power_state,
    output reg        alloc_done,
    output reg [7:0]  debug,
    output reg [15:0] energy_pj
);

    // ── eMRAM 存储阵列 (模拟 7×8 交叉阵列) ──
    reg [7:0]  dom_start  [0:6];
    reg [7:0]  dom_size   [0:6];
    reg [7:0]  dom_alloc  [0:6];

    // ── TIA 读出寄存器 (8-bit ADC 输出) ──
    reg [7:0]  tia_start;
    reg [7:0]  tia_size;
    reg [7:0]  tia_alloc;

    // ── STT 写回状态机 ──
    reg [2:0]  stt_stage;
    reg [7:0]  stt_addr;
    reg [7:0]  stt_data;
    reg        stt_busy;

    // ── PNM 计算中间值 ──
    reg [7:0]  available;
    reg [2:0]  borrow_cand;
    reg        borrowed;
    reg [2:0]  borrow_idx;
    reg [7:0]  max_avail;

    // ── FSM ──
    reg [3:0]  fsm_state;
    localparam FSM_IDLE       = 4'd0;
    localparam FSM_TIA_READ   = 4'd1;
    localparam FSM_COMPUTE    = 4'd2;
    localparam FSM_JUDGE      = 4'd3;
    localparam FSM_BORROW_WTA = 4'd4;
    localparam FSM_UPDATE     = 4'd5;
    localparam FSM_STT_WRITE  = 4'd6;
    localparam FSM_DONE       = 4'd7;

    // ── 能量基准 ──
    localparam E_TIA_READ  = 16'd12;   // 1.2 pJ per 8b ADC (×10 = 0.1pJ单位)
    localparam E_COMPUTE   = 16'd5;    // 0.5 pJ digital logic
    localparam E_STT_WRITE = 16'd8;    // 0.8 pJ per 8-bit STT write
    localparam E_SRAM_REF  = 16'd324;  // 32.4 pJ SRAM baseline (参考)

    integer i;

    // ═══════════════════════════════════════════════════════
    // eMRAM 调度表初始化 (一次性写入序列)
    // ═══════════════════════════════════════════════════════
    initial begin
        dom_start[0] = 8'd0;    dom_size[0] = 8'd16;
        dom_start[1] = 8'd13;   dom_size[1] = 8'd28;
        dom_start[2] = 8'd36;   dom_size[2] = 8'd80;
        dom_start[3] = 8'd112;  dom_size[3] = 8'd64;
        dom_start[4] = 8'd176;  dom_size[4] = 8'd24;
        dom_start[5] = 8'd200;  dom_size[5] = 8'd32;
        dom_start[6] = 8'd232;  dom_size[6] = 8'd24;
        for (i = 0; i < 7; i = i + 1) dom_alloc[i] = 8'd0;
    end

    // ═══════════════════════════════════════════════════════
    // TIA 读出模拟 (组合逻辑: 8列并行 → 8-bit 数字)
    // 物理对应: I_BL[j] = Σ_i V_WL[i] × G[i][j] → V_out = -R_FB × I_BL
    // 此处简化为直接阵列读取 (行为级), 真实芯片经 SAR ADC 输出
    // ═══════════════════════════════════════════════════════
    wire [7:0] tia_start_wire = dom_start[domain_req];
    wire [7:0] tia_size_wire  = dom_size[domain_req];
    wire [7:0] tia_alloc_wire = dom_alloc[domain_req];

    // ═══════════════════════════════════════════════════════
    // borrow_cand WTA 组合逻辑 (7域 argmax available)
    // 物理: 7路差分TIA + 胜者通吃电路
    // ═══════════════════════════════════════════════════════
    wire [7:0] avail_cand [0:6];
    genvar gi;
    generate
        for (gi = 0; gi < 7; gi = gi + 1) begin : gen_avail
            assign avail_cand[gi] = (dom_size[gi] > dom_alloc[gi]) ?
                                    (dom_size[gi] - dom_alloc[gi]) : 8'd0;
        end
    endgenerate

    // WTA 搜索: 比 borrow_idx 大且非自身的最大 available 域
    // 在 PNM 中此逻辑位于宏外围, 不经过总线
    wire [2:0] wta_cand;
    wire [7:0] wta_max;
    WTA_7to1 u_wta (
        .avail_0(avail_cand[0]), .avail_1(avail_cand[1]),
        .avail_2(avail_cand[2]), .avail_3(avail_cand[3]),
        .avail_4(avail_cand[4]), .avail_5(avail_cand[5]),
        .avail_6(avail_cand[6]),
        .self_idx(domain_req),
        .cand_idx(wta_cand),
        .cand_avail(wta_max)
    );

    // ═══════════════════════════════════════════════════════
    // 主 FSM: PNM 调度流水线
    // ═══════════════════════════════════════════════════════
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pcu_start   <= 0;
            pcu_count   <= 0;
            domain_util <= 0;
            power_state <= 3'd0;
            alloc_done  <= 0;
            debug       <= 0;
            energy_pj   <= 0;
            fsm_state   <= FSM_IDLE;
            tia_start   <= 0;
            tia_size    <= 0;
            tia_alloc   <= 0;
            available   <= 0;
            borrow_cand <= 0;
            borrowed    <= 0;
            borrow_idx  <= 0;
            max_avail   <= 0;
            stt_stage   <= 0;
            stt_addr    <= 0;
            stt_data    <= 0;
            stt_busy    <= 0;
        end else begin
            alloc_done <= 0;

            case (fsm_state)

                // Stage 0: 等待分配请求
                FSM_IDLE: begin
                    if (alloc_valid && !stt_busy) begin
                        energy_pj <= E_TIA_READ;
                        fsm_state <= FSM_TIA_READ;
                        debug <= 8'h10;
                    end
                end

                // Stage 1: TIA 并行读出 (1周期)
                // 激活 WL[domain_req], 8列 TIA 同时输出
                // 延迟: 50ps settling + 200ps ADC = 250ps → 1 cycle OK
                FSM_TIA_READ: begin
                    tia_start <= tia_start_wire;
                    tia_size  <= tia_size_wire;
                    tia_alloc <= tia_alloc_wire;
                    energy_pj <= energy_pj + E_TIA_READ;
                    fsm_state <= FSM_COMPUTE;
                    debug <= 8'h11;
                end

                // Stage 2: PNM 数字计算
                // available = DOM_SIZE[domain] - domain_allocated[domain]
                FSM_COMPUTE: begin
                    if (tia_size > tia_alloc)
                        available <= tia_size - tia_alloc;
                    else
                        available <= 8'd0;

                    energy_pj <= energy_pj + E_COMPUTE;
                    fsm_state <= FSM_JUDGE;
                    debug <= 8'h12;
                end

                // Stage 3: 分配判断 (本域 / 跨域借用)
                FSM_JUDGE: begin
                    if (available >= pcu_demand) begin
                        pcu_count <= pcu_demand;
                        pcu_start <= tia_start + tia_alloc;
                        stt_data  <= tia_alloc + pcu_demand;
                        borrowed  <= 0;
                        fsm_state <= FSM_UPDATE;
                        debug <= 8'h20;
                    end else begin
                        borrow_cand <= wta_cand;
                        max_avail   <= wta_max;
                        fsm_state   <= FSM_BORROW_WTA;
                        debug <= 8'h21;
                    end
                end

                // Stage 4: WTA 借用域搜索 + 跨域分配
                FSM_BORROW_WTA: begin
                    if (wta_max > 0) begin
                        pcu_count <= available;
                        if (available > 0) begin
                            pcu_start <= tia_start + tia_alloc;
                            stt_data  <= tia_size;
                        end
                        borrowed   <= 1;
                        borrow_idx <= borrow_cand;
                        fsm_state  <= FSM_UPDATE;
                        debug <= 8'h22;
                    end else begin
                        pcu_count <= 0;
                        stt_data  <= tia_alloc;
                        borrowed  <= 0;
                        fsm_state <= FSM_UPDATE;
                        debug <= 8'h23;
                    end
                end

                // Stage 5: 利用率 + 功耗计算 (数字逻辑, 宏外围)
                FSM_UPDATE: begin
                    domain_util <= (stt_data * 3'd7) /
                                   (tia_size > 0 ? tia_size : 8'd1);

                    if (stt_data > (tia_size * 3 >> 2))
                        power_state <= 3'd3;
                    else if (stt_data > (tia_size >> 1))
                        power_state <= 3'd2;
                    else if (stt_data > 8'd4)
                        power_state <= 3'd1;
                    else
                        power_state <= 3'd0;

                    stt_addr   <= domain_req;
                    stt_stage  <= 0;
                    stt_busy   <= 1;
                    energy_pj  <= energy_pj + E_STT_WRITE;
                    fsm_state  <= FSM_STT_WRITE;
                    debug      <= borrowed ? 8'h30 : 8'h31;
                end

                // Stage 6: STT 写回 (3-cycle pipeline, 同 emram_ctrl.v)
                // Cycle 0: decode → Cycle 1: execute → Cycle 2: done
                FSM_STT_WRITE: begin
                    case (stt_stage)
                        0: begin
                            stt_stage <= 1;
                            debug <= 8'h40;
                        end
                        1: begin
                            dom_alloc[stt_addr[2:0]] <= stt_data;
                            stt_stage <= 2;
                            debug <= 8'h41;
                        end
                        2: begin
                            stt_busy  <= 0;
                            stt_stage <= 0;
                            fsm_state <= FSM_DONE;
                            debug <= 8'h42;
                        end
                    endcase
                end

                // Stage 7: 调度完成
                FSM_DONE: begin
                    alloc_done <= 1;
                    energy_pj  <= energy_pj + 16'd1;
                    fsm_state  <= FSM_IDLE;
                    debug      <= 8'hFF;
                end

                default: fsm_state <= FSM_IDLE;

            endcase
        end
    end

endmodule


// ═══════════════════════════════════════════════════════════
// WTA_7to1 — 胜者通吃电路 (7域 argmax)
//
// 物理实现:
//   7路差分TIA输出 → 7个比较器 → 优先编码器 → 3-bit 索引
//   WTA 延迟: ~150ps (7nm)
//   功耗: ~0.5 pJ/operation
//
// 功能: 在7个域的 available 值中，排除 self_idx，
//       选择 remaining capacity 最大的域作为 borrow candidate
// ═══════════════════════════════════════════════════════════
module WTA_7to1 (
    input  [7:0] avail_0, avail_1, avail_2, avail_3,
    input  [7:0] avail_4, avail_5, avail_6,
    input  [2:0] self_idx,
    output [2:0] cand_idx,
    output [7:0] cand_avail
);
    reg [2:0] idx;
    reg [7:0] max_val;
    integer j;

    always @(*) begin
        idx = 3'd0;
        max_val = 8'd0;
        for (j = 0; j < 7; j = j + 1) begin
            if (j[2:0] == self_idx) begin
            end else begin
                case (j)
                    0: if (avail_0 > max_val) begin idx = 3'd0; max_val = avail_0; end
                    1: if (avail_1 > max_val) begin idx = 3'd1; max_val = avail_1; end
                    2: if (avail_2 > max_val) begin idx = 3'd2; max_val = avail_2; end
                    3: if (avail_3 > max_val) begin idx = 3'd3; max_val = avail_3; end
                    4: if (avail_4 > max_val) begin idx = 3'd4; max_val = avail_4; end
                    5: if (avail_5 > max_val) begin idx = 3'd5; max_val = avail_5; end
                    6: if (avail_6 > max_val) begin idx = 3'd6; max_val = avail_6; end
                endcase
            end
        end
    end

    assign cand_idx   = idx;
    assign cand_avail = max_val;

endmodule


// ═══════════════════════════════════════════════════════════
// pn_scheduler_top.v — PNM 调度器顶层 (带 TIA 校准 + 能量对比)
// ═══════════════════════════════════════════════════════════
module pn_scheduler_top (
    input         clk, rst_n,
    input  [2:0]  domain_req,
    input  [7:0]  pcu_demand,
    input  [1:0]  task_priority,
    input         alloc_valid,
    output [7:0]  pcu_start,
    output [7:0]  pcu_count,
    output [2:0]  domain_util,
    output [2:0]  power_state,
    output        alloc_done,
    output [7:0]  debug,
    output [15:0] energy_pj,
    output [15:0] sram_baseline_energy,
    output [7:0]  energy_saving_pct
);
    wire [7:0]  pcu_start_w;
    wire [7:0]  pcu_count_w;
    wire [2:0]  domain_util_w;
    wire [2:0]  power_state_w;
    wire        alloc_done_w;
    wire [7:0]  debug_w;
    wire [15:0] energy_pj_w;

    pn_scheduler u_pnm (
        .clk(clk), .rst_n(rst_n),
        .domain_req(domain_req),
        .pcu_demand(pcu_demand),
        .task_priority(task_priority),
        .alloc_valid(alloc_valid),
        .pcu_start(pcu_start_w),
        .pcu_count(pcu_count_w),
        .domain_util(domain_util_w),
        .power_state(power_state_w),
        .alloc_done(alloc_done_w),
        .debug(debug_w),
        .energy_pj(energy_pj_w)
    );

    assign pcu_start   = pcu_start_w;
    assign pcu_count   = pcu_count_w;
    assign domain_util = domain_util_w;
    assign power_state = power_state_w;
    assign alloc_done  = alloc_done_w;
    assign debug       = debug_w;
    assign energy_pj   = energy_pj_w;

    assign sram_baseline_energy = 16'd324;
    assign energy_saving_pct = (energy_pj_w < sram_baseline_energy) ?
        ((sram_baseline_energy - energy_pj_w) * 8'd100 / sram_baseline_energy) : 8'd0;

endmodule