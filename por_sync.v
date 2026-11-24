// ═══════════════════════════════════════════════════════════════
//  por_sync.v — Power-on-Reset (上电复位) 同步器
//  ─────────────────────────────────────────────────────────────
//  功能: 将外部异步上电复位信号 por_rst_n_async 同步到 clk 域,
//        并产生稳定后置 1 的全局同步复位信号 por_out
//
//  实现:
//    - 第 1 级: 异步复位 DFF (FDCP, 复位立刻生效)
//    - 第 2~N 级: 同步复位 DFF (FDR, 时钟化复位传播)
//    - 稳定判定: 3 级以上 DFF 都为 1 → por_stable = 1
//    - por_out (高有效) 在 por_stable 后变 1
//
//  目标: 替换 12,288 个 DFF 的异步复位, 降低复位毛刺风险
//  面积: ~3-5 cells + 4 DFF (典型 7nm 工艺)
//  延迟: 3 个 clk 周期 (默认), 可由 por_stages 参数配置
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps

module por_sync (
    input  wire clk,
    input  wire por_rst_n_async,   // 外部异步上电复位 (低有效)
    input  wire [3:0] por_stages,  // 同步级数 (默认 3, 实际级数 = min(por_stages, 4))
    output reg  por_out,           // 同步后的全局复位 (高, 稳定后变 1)
    output wire por_stable         // 稳定标志 (3 级以上 DFF 全 1)
);

    // ── 内部: 4 级 DFF 链 (异步复位第 1 级, 同步复位后级) ──
    reg por_sync_1, por_sync_2, por_sync_3, por_sync_4;

    // 第 1 级: 异步复位 DFF (FDCP: 异步清零, 优先级最高)
    always @(posedge clk or negedge por_rst_n_async) begin
        if (!por_rst_n_async)
            por_sync_1 <= 1'b0;
        else
            por_sync_1 <= 1'b1;
    end

    // 第 2 级: 同步复位 DFF (FDR)
    always @(posedge clk) begin
        if (!por_rst_n_async)
            por_sync_2 <= 1'b0;
        else
            por_sync_2 <= por_sync_1;
    end

    // 第 3 级: 同步复位 DFF (FDR)
    always @(posedge clk) begin
        if (!por_rst_n_async)
            por_sync_3 <= 1'b0;
        else
            por_sync_3 <= por_sync_2;
    end

    // 第 4 级: 同步复位 DFF (FDR, 用于可配置级数 4)
    always @(posedge clk) begin
        if (!por_rst_n_async)
            por_sync_4 <= 1'b0;
        else
            por_sync_4 <= por_sync_3;
    end

    // ── 稳定判定: 3 级以上 DFF 全为 1 ──
    // 默认 3 级, 可由 por_stages 配置为 4 级
    wire stable_3 = por_sync_1 & por_sync_2 & por_sync_3;
    wire stable_4 = stable_3 & por_sync_4;
    assign por_stable = (por_stages >= 4'd4) ? stable_4 : stable_3;

    // ── 输出: 高有效全局复位 (稳定后变 1) ──
    // 默认 3 级延迟, 4 级模式由 por_stages[2] 控制
    reg [1:0] stable_count;
    always @(posedge clk or negedge por_rst_n_async) begin
        if (!por_rst_n_async) begin
            por_out      <= 1'b0;
            stable_count <= 2'd0;
        end else begin
            if (por_stable) begin
                if (stable_count == 2'd3)
                    por_out <= 1'b1;
                else
                    stable_count <= stable_count + 1;
            end else begin
                stable_count <= 2'd0;
                por_out      <= 1'b0;
            end
        end
    end

endmodule
