// ═══════════════════════════════════════════════════════════════
//  testchip_top.v — 16-PCU Testchip 顶层
//
//  集成:
//    - 16 个 PCU (4×4 mesh, testchip_pcu)
//    - 4×4 Mesh NoC (testchip_noc_mesh)
//    - JTAG 控制器 (testchip_jtag)
//    - UART 控制器 (testchip_uart)
//    - PLL 占位 (testchip_pll, 50MHz→1GHz)
//    - POR (Power-On Reset)
//    - 外部 eMRAM 接口 (4 bank × 1MB)
//
//  面积估计: ~0.36 mm² @ 7nm (含 pad ring)
//  目标: 7nm MPW tapeout 候选
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "testchip_pkg.vh"

module testchip_top (
    // ── 外部时钟/复位 ──
    input  wire   ext_clk,        // 50 MHz 外部时钟
    input  wire   ext_rst_n,      // 外部复位 (低有效)

    // ── JTAG ──
    input  wire   tck,
    input  wire   tms,
    input  wire   tdi,
    output wire   tdo,
    input  wire   trst_n,

    // ── UART ──
    input  wire   rxd,
    output wire   txd,

    // ── 外部 eMRAM 接口 (4 bank × 1MB) ──
    output wire [1:0]                 emram_bank_sel,
    output wire [`TC_EMRAM_AW-1:0]   emram_addr,
    output wire [`TC_GPR_W-1:0]      emram_wdata,
    output wire                      emram_we,
    input  wire [`TC_GPR_W-1:0]      emram_rdata,

    // ── 状态输出 ──
    output wire                      clk_core,       // 1 GHz core 时钟 (观察)
    output wire                      pll_locked,     // PLL 锁定
    output wire [`TC_PCU_N-1:0]      pcu_halted,     // 各 PCU 停机状态
    output wire [31:0]               dbg_status      // 调试状态
);

    // ═════════════════════════════════════════════════════════════
    // ① PLL + 时钟复位
    // ═════════════════════════════════════════════════════════════
    wire core_clk;
    wire pll_locked_w;

    testchip_pll u_pll (
        .ref_clk  (ext_clk),
        .rst_n    (ext_rst_n),
        .clk_out  (core_clk),
        .locked   (pll_locked_w)
    );

    assign clk_core    = core_clk;
    assign pll_locked  = pll_locked_w;

    // POR: PLL 锁定后释放复位
    reg [15:0] por_cnt;
    reg        por_done;
    wire       core_rst_n = ext_rst_n & pll_locked_w & por_done;

    always @(posedge core_clk or negedge ext_rst_n) begin
        if (!ext_rst_n) begin
            por_cnt  <= 16'd0;
            por_done <= 1'b0;
        end else if (!por_done) begin
            if (por_cnt == 16'hFFFF) begin
                por_done <= 1'b1;
            end else begin
                por_cnt <= por_cnt + 16'd1;
            end
        end
    end

    // ═════════════════════════════════════════════════════════════
    // ② JTAG 控制器
    // ═════════════════════════════════════════════════════════════
    wire                       jtag_iram_we;
    wire [3:0]                 jtag_pcu_id;
    wire [`TC_IRAM_AW-1:0]     jtag_iram_addr;
    wire [`TC_GPR_W-1:0]       jtag_iram_wdata;

    wire [`TC_PC_W-1:0]        jtag_pcu_pc     [0:`TC_PCU_N-1];
    wire [`TC_GPR_W-1:0]       jtag_pcu_gpr0   [0:`TC_PCU_N-1];
    wire                       jtag_pcu_halted [0:`TC_PCU_N-1];

    testchip_jtag u_jtag (
        .tck            (tck),
        .tms            (tms),
        .tdi            (tdi),
        .tdo            (tdo),
        .trst_n         (trst_n),
        .clk            (core_clk),
        .rst_n          (core_rst_n),
        .jtag_iram_we   (jtag_iram_we),
        .jtag_pcu_id    (jtag_pcu_id),
        .jtag_iram_addr (jtag_iram_addr),
        .jtag_iram_wdata(jtag_iram_wdata),
        .jtag_pcu_pc    (jtag_pcu_pc),
        .jtag_pcu_gpr0  (jtag_pcu_gpr0),
        .jtag_pcu_halted(jtag_pcu_halted),
        .bs_chain_out   (),
        .bs_chain_in    (32'd0)
    );

    // ═════════════════════════════════════════════════════════════
    // ③ UART 控制器
    // ═════════════════════════════════════════════════════════════
    wire                       uart_iram_we;
    wire [3:0]                 uart_pcu_id;
    wire [`TC_IRAM_AW-1:0]     uart_iram_addr;
    wire [`TC_GPR_W-1:0]       uart_iram_wdata;

    // UART 结果读取: 从 PCU 0 的 GPR[1] 读取
    wire [`TC_GPR_W-1:0]       uart_result_data;
    wire                       uart_result_valid;
    wire                       uart_result_ready;

    // 简化: 当 PCU 0 执行 ST 到地址 0xFFE 时, 触发结果发送
    reg result_pending;
    always @(posedge core_clk or negedge core_rst_n) begin
        if (!core_rst_n)
            result_pending <= 1'b0;
        else if (uart_result_valid && uart_result_ready)
            result_pending <= 1'b0;
        else if (jtag_pcu_halted[0])
            result_pending <= 1'b1;
    end

    assign uart_result_data  = jtag_pcu_gpr0[0];  // PCU 0 的 GPR[1]
    assign uart_result_valid = result_pending;

    testchip_uart u_uart (
        .clk            (core_clk),
        .rst_n          (core_rst_n),
        .rxd            (rxd),
        .txd            (txd),
        .uart_iram_we   (uart_iram_we),
        .uart_pcu_id    (uart_pcu_id),
        .uart_iram_addr (uart_iram_addr),
        .uart_iram_wdata(uart_iram_wdata),
        .result_data    (uart_result_data),
        .result_valid   (uart_result_valid),
        .result_ready   (uart_result_ready)
    );

    // ═════════════════════════════════════════════════════════════
    // ④ 外部 eMRAM 接口仲裁
    //    PCU 0-15 的 LSU 访问通过 round-robin 仲裁到外部 eMRAM
    //    简化: PCU 0 有最高优先级 (host 通信), 其他 PCU 共享
    // ═════════════════════════════════════════════════════════════
    wire [`TC_EMRAM_AW-1:0]  pcu_emram_addr  [0:`TC_PCU_N-1];
    wire [`TC_GPR_W-1:0]     pcu_emram_wdata [0:`TC_PCU_N-1];
    wire                     pcu_emram_we    [0:`TC_PCU_N-1];
    wire [`TC_GPR_W-1:0]     pcu_emram_rdata [0:`TC_PCU_N-1];

    // 简化仲裁: 固定优先级 PCU 0 > 1 > ... > 15
    reg  [3:0]                emram_sel;
    reg  [`TC_EMRAM_AW-1:0]   emram_addr_r;
    reg  [`TC_GPR_W-1:0]      emram_wdata_r;
    reg                       emram_we_r;
    reg  [`TC_GPR_W-1:0]      emram_rdata_r;

    integer pi;
    always @(*) begin
        emram_sel = 4'd0;
        for (pi = `TC_PCU_N - 1; pi >= 0; pi = pi - 1) begin
            if (pcu_emram_we[pi] || pcu_emram_addr[pi] != 0) begin
                emram_sel = pi[3:0];
            end
        end
    end

    always @(*) begin
        emram_addr_r  = pcu_emram_addr[emram_sel];
        emram_wdata_r = pcu_emram_wdata[emram_sel];
        emram_we_r    = pcu_emram_we[emram_sel];
    end

    assign emram_bank_sel = emram_addr_r[`TC_EMRAM_AW-1:`TC_EMRAM_AW-2];
    assign emram_addr     = emram_addr_r;
    assign emram_wdata    = emram_wdata_r;
    assign emram_we       = emram_we_r;

    // 广播 eMRAM 读数据到所有 PCU (各 PCU 自行忽略非己请求)
    assign emram_rdata_r = emram_rdata;

    genvar ei;
    generate
        for (ei = 0; ei < `TC_PCU_N; ei = ei + 1) begin: emram_fanout
            assign pcu_emram_rdata[ei] = emram_rdata_r;
        end
    endgenerate

    // ═════════════════════════════════════════════════════════════
    // ⑤ 16 PCU 阵列 + 4×4 Mesh NoC
    // ═════════════════════════════════════════════════════════════
    // NoC mesh 本地端口
    wire [`TC_NOC_FLIT_W*`TC_PCU_N-1:0] noc_local_in_flit;
    wire [`TC_PCU_N-1:0]                 noc_local_in_valid;
    wire [`TC_PCU_N-1:0]                 noc_local_in_ready;
    wire [`TC_NOC_FLIT_W*`TC_PCU_N-1:0]  noc_local_out_flit;
    wire [`TC_PCU_N-1:0]                 noc_local_out_valid;
    wire [`TC_PCU_N-1:0]                 noc_local_out_ready;

    // 屏障信号
    wire [`TC_PCU_N-1:0] barrier_arrived;
    wire [`TC_PCU_N-1:0] pcu_halted_w;

    // IRAM 加载仲裁: JTAG 优先于 UART
    wire [`TC_PCU_N-1:0] iram_we_pcu;     // 每 PCU 的写使能
    wire [`TC_IRAM_AW-1:0] iram_addr_pcu;
    wire [`TC_GPR_W-1:0]   iram_wdata_pcu;

    assign iram_addr_pcu  = jtag_iram_we ? jtag_iram_addr  : uart_iram_addr;
    assign iram_wdata_pcu = jtag_iram_we ? jtag_iram_wdata : uart_iram_wdata;

    genvar gi2;
    generate
        for (gi2 = 0; gi2 < `TC_PCU_N; gi2 = gi2 + 1) begin: iram_decode
            assign iram_we_pcu[gi2] = (jtag_iram_we && (jtag_pcu_id == gi2[3:0])) ||
                                      (uart_iram_we && (uart_pcu_id == gi2[3:0]));
        end
    endgenerate

    // PCU 实例化
    genvar pi2;
    generate
        for (pi2 = 0; pi2 < `TC_PCU_N; pi2 = pi2 + 1) begin: pcu_array
            // 用 localparam 使其成为编译时常量, 可用于参数传递
            localparam [2:0] PX = pi2[1:0];
            localparam [2:0] PY = pi2[3:2];

            // PCU 的 3 端口 NoC: Local ↔ mesh, N/S 直连 (旁路 mesh)
            // 简化: N/S 端口连接到上下邻居 PCU 的对应端口 (Y 维直连)
            wire [`TC_NOC_FLIT_W-1:0] pcu_n_in, pcu_s_in;
            wire [`TC_NOC_FLIT_W-1:0] pcu_n_out, pcu_s_out;
            wire [2:0]                pcu_n_in_valid, pcu_s_in_valid;
            wire [2:0]                pcu_n_out_valid, pcu_s_out_valid;

            testchip_pcu #(
                .PCU_ID  (pi2[7:0]),
                .X_COORD (PX),
                .Y_COORD (PY)
            ) u_pcu (
                .clk             (core_clk),
                .rst_n           (core_rst_n),
                .iram_we         (iram_we_pcu[pi2]),
                .iram_waddr      (iram_addr_pcu),
                .iram_wdata      (iram_wdata_pcu),
                .noc_in_n        (pcu_n_in),
                .noc_in_s        (pcu_s_in),
                .noc_in_local    (noc_local_out_flit[pi2*`TC_NOC_FLIT_W +: `TC_NOC_FLIT_W]),
                .noc_in_valid    (pcu_n_in_valid),
                .noc_in_ready    (),
                .noc_out_n       (pcu_n_out),
                .noc_out_s       (pcu_s_out),
                .noc_out_local   (noc_local_in_flit[pi2*`TC_NOC_FLIT_W +: `TC_NOC_FLIT_W]),
                .noc_out_valid   (pcu_n_out_valid),
                .noc_out_ready   ({1'b1, 1'b1, noc_local_in_ready[pi2]}),
                .ext_emram_addr  (pcu_emram_addr[pi2]),
                .ext_emram_wdata (pcu_emram_wdata[pi2]),
                .ext_emram_we    (pcu_emram_we[pi2]),
                .ext_emram_rdata (pcu_emram_rdata[pi2]),
                .out_barrier     (barrier_arrived[pi2]),
                .pcu_arrived_mask(barrier_arrived),
                .stall_in        (1'b0),
                .pcu_halted      (pcu_halted_w[pi2]),
                .pc_out          (jtag_pcu_pc[pi2]),
                .pcu_id_out      (),
                .dbg_gpr0        (jtag_pcu_gpr0[pi2]),
                .dbg_gpr1        (),
                .acc_out         ()
            );

            // PCU N/S 直连: 节点 idx 的 N 输入 = 节点 idx-4 的 S 输出
            // (在 Y 维上直连, 跳过 mesh router, 用于低延迟通信)
            // 简化: 暂不连接 N/S 直连 (PCU 内部路由器仍工作, 但无外部邻居)
            assign pcu_n_in = 32'd0;
            assign pcu_s_in = 32'd0;
            assign pcu_n_in_valid = 3'b000;
            assign pcu_s_in_valid = 3'b000;

            // PCU 的 Local 输出 → mesh 的 Local 输入
            assign noc_local_in_valid[pi2]  = pcu_n_out_valid[0];  // Local 输出 valid
            // mesh 的 Local 输出 → PCU 的 Local 输入 (通过 noc_in_local 上面已连)
            assign noc_local_out_ready[pi2] = 1'b1;  // 简化: 总是接收
        end
    endgenerate

    // NoC Mesh 实例化
    testchip_noc_mesh u_noc (
        .clk              (core_clk),
        .rst_n            (core_rst_n),
        .local_in_flit    (noc_local_in_flit),
        .local_in_valid   (noc_local_in_valid),
        .local_in_ready   (noc_local_in_ready),
        .local_out_flit   (noc_local_out_flit),
        .local_out_valid  (noc_local_out_valid),
        .local_out_ready  (noc_local_out_ready)
    );

    // ═════════════════════════════════════════════════════════════
    // ⑥ 状态输出
    // ═════════════════════════════════════════════════════════════
    assign pcu_halted = pcu_halted_w;

    // 调试状态: PCU 0 的 PC + halted
    assign dbg_status = {pcu_halted_w[0], 3'd0, jtag_pcu_pc[0][11:0],
                         12'd0, pll_locked_w, por_done, 1'b0, 1'b0};

    // JTAG 调试: halted 数组
    genvar hi;
    generate
        for (hi = 0; hi < `TC_PCU_N; hi = hi + 1) begin: halt_dump
            assign jtag_pcu_halted[hi] = pcu_halted_w[hi];
        end
    endgenerate

endmodule
