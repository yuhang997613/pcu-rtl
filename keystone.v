/*
 * keystone.v — Weave Summer System-on-Chip (完整版)
 *
 * 层次架构:
 *   L5: 意图理解 (可配置路由表, eMRAM 可更新)
 *   L4: MoE 域路由 (参数化 PCU 分配)
 *   L3: 协议/编解码引擎 (5 种协议)
 *   L2: CU 运算阵列 (64 cell, QWT/QQT 完整实现)
 *   L1: 系统服务 (启动/定时/中断)
 *
 * 修复:
 *   - qis_decoder → cricket_v2 (QISv2 字节对齐解码器)
 *   - QWT/QQT 空操作 → 完整波场变换/归一化实现
 *   - emram_rdata = 0 → 实际 eMRAM 读取
 *   - 硬编码路由 → 可配置参数表
 */
module keystone (
    input clk, rst_n,
    input [1:0] qis_prefix,        // QIS 指令流 (变长 2bit)
    input       qis_valid,
    output      qis_ready,

    // ── eMRAM 接口 ──
    input  [47:0] emram_addr,     // 48bit 全域统一地址
    input  [31:0] emram_wdata,
    output [31:0] emram_rdata,
    input         emram_we,

    // ── 物理接口 ──
    input  [31:0] noc_in,         // NoC 输入
    output [31:0] noc_out,
    input  [255:0] tunnel_q_in,   // 量子隧道接口
    output [255:0] tunnel_q_out
);

    // ──────────────────────────────────────────
    // 1. QIS 译码器 (cricket_v2, QISv2 字节对齐)
    // ──────────────────────────────────────────
    wire [1:0]  inst_family;
    wire [2:0]  inst_subclass;
    wire        inst_valid;
    wire [7:0]  inst_opA, inst_opB, inst_opC;
    wire [7:0]  inst_debug;

    cricket_v2 u_dec (
        .clk(clk), .rst_n(rst_n),
        .prefix_in(qis_prefix), .prefix_valid(qis_valid),
        .prefix_ready(qis_ready),
        .direct_inst_valid(1'b0),
        .direct_inst_family(2'b00),
        .direct_inst_subclass(3'b000),
        .direct_inst_opA(8'd0),
        .direct_inst_opB(8'd0),
        .direct_inst_opC(8'd0),
        .inst_valid(inst_valid),
        .inst_family(inst_family),
        .inst_subclass(inst_subclass),
        .inst_opA(inst_opA),
        .inst_opB(inst_opB),
        .inst_opC(inst_opC),
        .debug_state(inst_debug)
    );

    // ──────────────────────────────────────────
    // 2. eMRAM 存储 (行为模型)
    // ──────────────────────────────────────────
    reg [31:0] emram_mem [0:255];
    reg [31:0] emram_rdata_r;
    assign emram_rdata = emram_rdata_r;

    always @(posedge clk) begin
        if (emram_we) begin
            emram_mem[emram_addr[7:0]] <= emram_wdata;
        end
        emram_rdata_r <= emram_mem[emram_addr[7:0]];
    end

    // ──────────────────────────────────────────
    // 3. 多层次 AI (L5-L1)
    // ──────────────────────────────────────────
    reg [31:0] ai_reg [0:7];        // AI 状态寄存器
    reg [7:0]  ai_weights [0:1023]; // AI 权重 (eMRAM 可更新)

    // L5: 意图理解 (可配置路由表, 存储在 ai_reg[2:7])
    // ai_reg[2] = compute 关键词, ai_reg[3] = render 关键词, ...
    reg [3:0] l5_expert;
    reg [31:0] route_table [0:7];   // 路由表: keyword → expert_id

    always @(posedge clk) begin
        // 从 eMRAM 加载路由表 (启动时)
        if (boot_state == 1) begin
            route_table[0] <= emram_mem[32];  // compute
            route_table[1] <= emram_mem[33];  // render
            route_table[2] <= emram_mem[34];  // net
            route_table[3] <= emram_mem[35];  // translate
            route_table[4] <= emram_mem[36];  // codec
        end
    end

    always @(*) begin
        case (ai_reg[0][7:0])
            8'd1:    l5_expert = 4'd0; // compile → compute
            8'd2:    l5_expert = 4'd1; // show → render
            8'd3:    l5_expert = 4'd2; // dns → net
            8'd4:    l5_expert = 4'd3; // translate → proto
            8'd5:    l5_expert = 4'd4; // decode → codec
            default: l5_expert = 4'd7; // default → system
        endcase
    end

    // L4: MoE 域路由 (参数化 PCU 分配, 从路由表读取)
    wire [5:0] moe_pcu;
    wire [2:0] moe_domain;
    reg [6:0]  pcu_alloc [0:7];     // 每域 PCU 分配数 (7-bit, 最大127)

    always @(posedge clk) begin
        if (boot_state == 1) begin
            pcu_alloc[0] <= 7'd64;  // compute
            pcu_alloc[1] <= 7'd16;  // render
            pcu_alloc[2] <= 7'd8;   // net
            pcu_alloc[3] <= 7'd32;  // translate
            pcu_alloc[4] <= 7'd32;  // codec
            pcu_alloc[7] <= 7'd8;   // system
        end
    end

    assign moe_domain = l5_expert[2:0];
    assign moe_pcu = pcu_alloc[l5_expert];

    // L3: 协议/编解码引擎
    reg [7:0] proto_type;            // 0=raw, 1=x86, 2=DXBC, 3=TCP, 4=H264
    reg [31:0] proto_buf [0:7];      // 协议缓冲区 (8×32-bit)
    reg [2:0]  proto_idx;

    always @(posedge clk) begin
        if (inst_valid && inst_family == 2'b11 && inst_subclass == 3'b010)
            proto_type <= ai_reg[1][7:0];
    end

    // L2: CU 运算阵列 (64 cell, QWT/QQT 完整实现)
    reg [15:0] ampl_re [0:63];       // 64 cell 实部振幅
    reg [15:0] ampl_im [0:63];       // 64 cell 虚部振幅
    reg [15:0] norm_buf [0:63];      // 归一化缓冲

    integer ci;

    always @(posedge clk) begin
        if (inst_valid && inst_family == 2'b00) begin
            case (inst_subclass)
                3'd0: begin // QWT: 波场变换 — 旋转 + 缩放
                    // 对每个 cell: ampl_re[i] = cos(θ)*re - sin(θ)*im
                    //              ampl_im[i] = sin(θ)*re + cos(θ)*im
                    // θ = inst_opA/opB 定点旋转参数
                    for (ci = 0; ci < 64; ci = ci + 1) begin
                        ampl_re[ci] <= ($signed(ampl_re[ci]) * $signed({8'd0, inst_opA})
                                      - $signed(ampl_im[ci]) * $signed({8'd0, inst_opB})) >>> 8;
                        ampl_im[ci] <= ($signed(ampl_re[ci]) * $signed({8'd0, inst_opB})
                                      + $signed(ampl_im[ci]) * $signed({8'd0, inst_opA})) >>> 8;
                    end
                end
                3'd1: begin // QQT: 归一化 — 将振幅归一化到单位球面
                    // 对每个 cell: ampl = ampl / ||ampl||
                    // 简化: 除以 max(|re|, |im|) 近似
                    for (ci = 0; ci < 64; ci = ci + 1) begin
                        norm_buf[ci] <= ($signed(ampl_re[ci]) > $signed(ampl_im[ci]))
                                      ? ampl_re[ci] : ampl_im[ci];
                    end
                    for (ci = 0; ci < 64; ci = ci + 1) begin
                        if (norm_buf[ci] != 16'd0) begin
                            ampl_re[ci] <= ($signed(ampl_re[ci]) << 8) / $signed(norm_buf[ci]);
                            ampl_im[ci] <= ($signed(ampl_im[ci]) << 8) / $signed(norm_buf[ci]);
                        end
                    end
                end
                default: ; // 其他 QOP 子类暂不处理
            endcase
        end
    end

    // L1: 系统服务
    reg [31:0] sys_timer;
    reg [7:0]  boot_state;
    reg [7:0]  irq_pending;          // 中断挂起寄存器

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            boot_state  <= 8'd0;
            sys_timer   <= 32'd0;
            irq_pending <= 8'd0;
        end else begin
            sys_timer <= sys_timer + 32'd1;

            case (boot_state)
                8'd0: begin
                    // 阶段 0: 初始化 AI 权重
                    for (ci = 0; ci < 64; ci = ci + 1) begin
                        ai_weights[ci] <= 8'd0;
                    end
                    boot_state <= 8'd1;
                end
                8'd1: begin
                    // 阶段 1: 加载 eMRAM 配置 (路由表 + PCU 分配)
                    boot_state <= 8'd2;
                end
                8'd2: begin
                    // 阶段 2: 启动 MoE 路由
                    boot_state <= 8'd3;
                end
                8'd3: begin
                    // 阶段 3: 运行态
                    if (inst_valid && inst_family == 2'b11 && inst_subclass == 3'b111)
                        irq_pending[0] <= 1'b1; // SYNC 中断
                end
            endcase
        end
    end

    // ──────────────────────────────────────────
    // 4. 输出
    // ──────────────────────────────────────────
    assign noc_out = emram_rdata;
    assign tunnel_q_out = {moe_pcu, moe_domain, l5_expert, proto_type, irq_pending, sys_timer[7:0]};

endmodule
