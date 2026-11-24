`timescale 1ns/1ps
// pcu_scheduler.v — 全域PCU算力池化调度器 (O-06 升级版)
// 对应Python模块: global_pool_scheduler.py
//
// 功能:
//   1. 7域PCU分配/回收 (QUANTUM/RENDER/COMPUTE/NET/STORAGE/TRANSLATE/SYSTEM)
//   2. 跨域PCU借用 (低负载域→高负载域)
//   3. 隧穿通道分配 (QIS互连通道管理)
//   4. 功耗状态管理 (ACTIVE_HIGH/MEDIUM/LOW/IDLE/GATED)
//   5. O-06: 共享 DOMAIN_CFG 广播 (1 份表多份副本)
//
// 接口:
//   domain_req[2:0]    — 请求域
//   pcu_demand[7:0]    — 需求PCU数
//   task_priority[1:0] — 优先级: 0=CRIT, 1=HIGH, 2=MED, 3=LOW
//   alloc_valid        — 分配请求有效
//
// 输出:
//   pcu_start[7:0]     — 分配的PCU起始编号
//   pcu_count[7:0]     — 实际分配数
//   domain_util[2:0]   — 域利用率 (0=0%, 7=100%)
//   power_state[2:0]   — 功耗档位
//   ── O-06 新增 ──
//   target_domain[2:0] — 切换目标域 (→ pcu_runtime_switch)
//   switch_req         — 切换请求 (1 周期脉冲)
//   alloc_bcast[31:0]  — 32-bit DOMAIN_CFG 广播
//   cfg_bcast_valid    — 广播有效
module pcu_scheduler (
    input         clk, rst_n,
    input  [2:0]  domain_req,      // 0-6: 7域
    input  [7:0]  pcu_demand,
    input  [1:0]  task_priority,
    input         alloc_valid,
    output reg [7:0]  pcu_start,
    output reg [7:0]  pcu_count,
    output reg [2:0]  domain_util,
    output reg [2:0]  power_state,
    output reg        alloc_done,
    output reg [7:0]  debug,

    // ── O-06: pcu_runtime_switch 接口 ──
    output reg [2:0]  target_domain,    // 切换目标域
    output reg        switch_req,       // 切换请求
    output reg [31:0] alloc_bcast,      // DOMAIN_CFG 广播
    output reg        cfg_bcast_valid   // 广播有效
);
    // ── 7域PCU范围 (256 PCU) ──
    wire [7:0] DOM_START [0:6];
    assign DOM_START[0] = 8'd0;   assign DOM_START[1] = 8'd13;
    assign DOM_START[2] = 8'd36;  assign DOM_START[3] = 8'd112;
    assign DOM_START[4] = 8'd176; assign DOM_START[5] = 8'd200;
    assign DOM_START[6] = 8'd232;

    wire [7:0] DOM_SIZE [0:6];
    assign DOM_SIZE[0] = 8'd16;   assign DOM_SIZE[1] = 8'd28;
    assign DOM_SIZE[2] = 8'd80;   assign DOM_SIZE[3] = 8'd64;
    assign DOM_SIZE[4] = 8'd24;   assign DOM_SIZE[5] = 8'd32;
    assign DOM_SIZE[6] = 8'd24;

    reg [7:0] domain_allocated [0:6];
    reg [7:0] domain_max [0:6];
    reg [2:0] stage;
    reg [2:0] domain_idx;
    reg [7:0] available;
    reg       borrowed;
    reg [2:0] src_domain;
    reg [2:0] borrow_cand;

    integer i;

    always @(*) begin
        borrow_cand = 7;
        for (i = 0; i < 7; i = i + 1) begin
            if (i != domain_idx &&
                domain_max[i] > domain_allocated[i])
                borrow_cand = i[2:0];
        end
        for (i = 6; i >= 0; i = i - 1) begin
            if (i != domain_idx &&
                domain_max[i] > domain_allocated[i] &&
                (domain_max[i] - domain_allocated[i]) >=
                (domain_max[borrow_cand] - domain_allocated[borrow_cand]))
                borrow_cand = i[2:0];
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pcu_start  <= 0; pcu_count <= 0;
            domain_util <= 0; power_state <= 3'd2;
            alloc_done <= 0; debug <= 0; stage <= 0;
            available  <= 0; borrowed <= 0; src_domain <= 0;
            domain_idx <= 0;
            // O-06: 初始化域配置广播信号
            target_domain   <= 3'd2;  // 默认 COMPUTE
            switch_req      <= 1'b0;
            alloc_bcast     <= 32'h0000_0002;
            cfg_bcast_valid <= 1'b0;
            for (i = 0; i < 7; i = i + 1) begin
                domain_allocated[i] <= 0;
                domain_max[i] <= DOM_SIZE[i];
            end
        end else begin
            alloc_done <= 0;
            switch_req <= 1'b0;       // 默认拉低 (1 周期脉冲)
            cfg_bcast_valid <= 1'b0;  // 默认拉低
            case (stage)
                // Stage 0: 接收请求, 计算可用
                0: begin
                    if (alloc_valid) begin
                        available <= (domain_max[domain_req] >
                                     domain_allocated[domain_req]) ?
                                     (domain_max[domain_req] - domain_allocated[domain_req]) : 8'd0;
                        stage <= 1; debug <= 1; borrowed <= 0;
                        // O-06: 在 stage 0 锁存目标域, 准备广播
                        target_domain <= domain_req;
                    end
                end

                // Stage 1: 分配判断 (本域 → 跨域借用)
                1: begin
                    if (available >= pcu_demand) begin
                        pcu_count <= pcu_demand;
                        pcu_start <= DOM_START[domain_req] + domain_allocated[domain_req];
                        domain_allocated[domain_req] <=
                            domain_allocated[domain_req] + pcu_demand;
                        borrowed <= 0;
                        debug <= 2;
                    end else begin
                        src_domain <= borrow_cand;
                        pcu_count <= available;
                        pcu_start <= DOM_START[domain_req] + domain_allocated[domain_req];
                        domain_allocated[domain_req] <= domain_max[domain_req];
                        borrowed <= 1;
                        debug <= 3;
                    end
                    stage <= 2;
                end

                // Stage 2: 利用率/功耗输出 + O-06 广播触发
                2: begin
                    domain_util <= domain_allocated[domain_req] * 3'd7 /
                                   domain_max[domain_req];

                    // 功耗: 按比例映射
                    if (domain_allocated[domain_req] >
                        (domain_max[domain_req] * 3 >> 2))
                        power_state <= 3'd3;
                    else if (domain_allocated[domain_req] >
                            (domain_max[domain_req] >> 1))
                        power_state <= 3'd2;
                    else if (domain_allocated[domain_req] > 8'd4)
                        power_state <= 3'd1;
                    else
                        power_state <= 3'd0;

                    debug <= borrowed ? 8'd8 : 8'd4;

                    // O-06: 触发 DOMAIN_CFG 广播 + switch_req 脉冲
                    // 32-bit 打包: [2:0]=domain_id, 其余域配置由 pcu_runtime_switch
                    // 内的 cfg_shadow 填充; 此处仅打 domain_id 占位
                    alloc_bcast     <= {29'd0, target_domain};
                    switch_req      <= 1'b1;        // 1 周期脉冲
                    cfg_bcast_valid <= 1'b1;        // 广播有效
                    stage <= 3;
                end

                // Stage 3: 完成
                3: begin
                    alloc_done <= 1;
                    stage <= 0; debug <= 5;
                end
            endcase
        end
    end
endmodule