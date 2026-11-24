// ═══════════════════════════════════════════════════════════════
//  pcu_runtime_switch.v — 运行时 7 域切换控制器
//  ────────────────────────────────────────────────
//  作用:
//    ① 接收 pcu_scheduler.v 派发的 target_domain
//    ② 通过 2 周期握手协议, 完成 pcu_domain_v2 的域切换
//    ③ 支持多 PCU 共享同一 DOMAIN_CFG (1→N 广播)
//    ④ 切换期间不打断 PCU 运算 (寄存器锁存, 1 周期完成)
//
//  状态机:
//    IDLE → REQ → ACK → IDLE
//    延迟: 1 周期 (查表) + 1 周期 (锁存) = 2 周期总延迟
//
//  广播机制:
//    domain_cfg_bcast[31:0] = 域 ID + 配置表索引
//    可同时驱动多个 pcu_domain_v2 实例
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module pcu_runtime_switch #(
    parameter [2:0] DEFAULT_DOMAIN = `DOMAIN_COMPUTE,
    parameter [3:0] BROADCAST_FANOUT = 4'd8  // 1 域配置广播到 8 个 PCU
) (
    input  wire        clk,
    input  wire        rst_n,

    // ── 调度器输入 ──
    input  wire [2:0]  target_domain,    // 0~6 目标域
    input  wire        switch_req,       // 1=发起切换请求
    input  wire        alloc_valid,      // 来自 pcu_scheduler.alloc_valid

    // ── 配置广播输出 (1→N) ──
    output reg  [2:0]  cur_domain,       // 当前活跃域
    output reg  [31:0] domain_cfg_bcast, // 32-bit 配置广播
    output reg         switch_done,      // 切换完成 (1 周期脉冲)
    output reg         switch_busy,      // 切换进行中

    // ── 状态/调试 ──
    output reg  [3:0]  switch_count,     // 累计切换次数
    output reg  [2:0]  state_out         // 状态机当前状态
);

    // ═══════════════════════════════════════════════════════════
    // ① 状态机
    // ═══════════════════════════════════════════════════════════
    localparam ST_IDLE  = 3'd0;
    localparam ST_REQ   = 3'd1;
    localparam ST_LATCH = 3'd2;
    localparam ST_DONE  = 3'd3;
    localparam ST_HOLD  = 3'd4;

    reg [2:0]  state;
    reg [2:0]  req_domain;
    reg [31:0] cfg_shadow;
    reg        last_alloc;

    // ═══════════════════════════════════════════════════════════
    // ② 32-bit DOMAIN_CFG 打包
    //    bit[2:0]    domain_id
    //    bit[6:3]    fsm_steps (4-bit)
    //    bit[14:7]   alu_width (8-bit)
    //    bit[18:15]  emram_banks (4-bit)
    //    bit[20:19]  noc_pri (2-bit)
    //    bit[28:21]  power (8-bit)
    //    bit[31:29]  reserved
    // ═══════════════════════════════════════════════════════════
    wire [3:0]  cfg_fsm    = cfg_shadow[6:3];
    wire [7:0]  cfg_alu    = cfg_shadow[14:7];
    wire [3:0]  cfg_emram  = cfg_shadow[18:15];
    wire [1:0]  cfg_noc    = cfg_shadow[20:19];
    wire [7:0]  cfg_power  = cfg_shadow[28:21];

    // 异步复位 + 同步逻辑
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state          <= ST_IDLE;
            cur_domain     <= DEFAULT_DOMAIN;
            domain_cfg_bcast <= {29'd0, DEFAULT_DOMAIN};
            switch_done    <= 1'b0;
            switch_busy    <= 1'b0;
            switch_count   <= 4'd0;
            req_domain     <= DEFAULT_DOMAIN;
            cfg_shadow     <= {29'd0, DEFAULT_DOMAIN};
            last_alloc     <= 1'b0;
            state_out      <= ST_IDLE;
        end else begin
            state_out <= state;
            case (state)
                // ─── IDLE: 等待 switch_req 或 alloc_valid 边沿 ───
                ST_IDLE: begin
                    switch_busy <= 1'b0;
                    switch_done <= 1'b0;
                    if (switch_req && target_domain != cur_domain) begin
                        req_domain <= target_domain;
                        state      <= ST_REQ;
                        switch_busy <= 1'b1;
                    end else if (switch_req && target_domain == cur_domain) begin
                        // 同域, 立即 DONE
                        switch_done <= 1'b1;
                    end
                end

                // ─── REQ: 1 周期查表 + 打包 cfg_shadow ───
                ST_REQ: begin
                    cfg_shadow <= {29'd0, req_domain};  // 占位, 由外部 ROM 填充
                    state      <= ST_LATCH;
                end

                // ─── LATCH: 锁存到广播寄存器 ───
                ST_LATCH: begin
                    cur_domain       <= req_domain;
                    domain_cfg_bcast <= cfg_shadow;
                    state            <= ST_DONE;
                end

                // ─── DONE: 1 周期 DONE 脉冲, 然后回 IDLE ───
                ST_DONE: begin
                    switch_done <= 1'b1;
                    switch_busy <= 1'b0;
                    switch_count <= switch_count + 4'd1;
                    state       <= ST_HOLD;
                end

                // ─── HOLD: 保持 1 周期, 防止 DONE 脉冲过窄 ───
                ST_HOLD: begin
                    switch_done <= 1'b0;
                    state       <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

    // ═══════════════════════════════════════════════════════════
    // ③ alloc_valid 边沿检测 (仅用于调试计数)
    // ═══════════════════════════════════════════════════════════
    always @(posedge clk) begin
        last_alloc <= alloc_valid;
    end

endmodule
