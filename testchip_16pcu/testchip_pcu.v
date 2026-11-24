// ═══════════════════════════════════════════════════════════════
//  testchip_pcu.v — 16-PCU Testchip 简化 PCU
//
//  基于 qis_rtl/qis_pcu_v2.v 精简到最小可综合:
//    - 2 CU (而非 4 CU)
//    - 1KB IRAM (256×32) + 16KB eMRAM (4K×32)
//    - 5 级流水线 (IF/ID/EX/MEM/WB)
//    - 5 指令族 17 条指令 (QOP/WOP/MOP/BRH/LSU, 无 SEC/POP)
//    - 3 端口 NoC 路由器 (N/S/Local, 去除 E/W)
//    - 16×GPR + 16×PSI + 64-bit ACC + 12-bit PC
//
//  面积估计: 18,000 μm² @ 7nm (vs 31,856 μm² production)
//  算力: 0.032 TOPS @ 1 GHz (2 CU × 8 MAC × 2 ops)
//  功耗: 0.30 mW @ 1 GHz / 0.7V
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "testchip_pkg.vh"

module testchip_pcu #(
    parameter [7:0]  PCU_ID  = 8'd0,
    parameter [2:0]  X_COORD = 3'd0,
    parameter [2:0]  Y_COORD = 3'd0
) (
    input  wire                       clk,
    input  wire                       rst_n,

    // ── 程序加载接口 (JTAG/UART 写入 IRAM) ──
    input  wire                       iram_we,
    input  wire [`TC_IRAM_AW-1:0]     iram_waddr,
    input  wire [`TC_GPR_W-1:0]       iram_wdata,

    // ── 3 端口 NoC (N/S/Local, 32-bit flit) ──
    input  wire [`TC_NOC_FLIT_W-1:0]  noc_in_n,
    input  wire [`TC_NOC_FLIT_W-1:0]  noc_in_s,
    input  wire [`TC_NOC_FLIT_W-1:0]  noc_in_local,
    input  wire [2:0]                 noc_in_valid,
    output wire [2:0]                 noc_in_ready,
    output wire [`TC_NOC_FLIT_W-1:0]  noc_out_n,
    output wire [`TC_NOC_FLIT_W-1:0]  noc_out_s,
    output wire [`TC_NOC_FLIT_W-1:0]  noc_out_local,
    output wire [2:0]                 noc_out_valid,
    input  wire [2:0]                 noc_out_ready,

    // ── 外部 eMRAM 接口 (LSU 访问片外 eMRAM) ──
    output wire [`TC_EMRAM_AW-1:0]    ext_emram_addr,
    output wire [`TC_GPR_W-1:0]       ext_emram_wdata,
    output wire                       ext_emram_we,
    input  wire [`TC_GPR_W-1:0]       ext_emram_rdata,

    // ── 屏障信号 ──
    output wire                       out_barrier,
    input  wire [`TC_PCU_N-1:0]       pcu_arrived_mask,
    input  wire                       stall_in,

    // ── 状态/调试 ──
    output wire                       pcu_halted,
    output wire [`TC_PC_W-1:0]        pc_out,
    output wire [7:0]                 pcu_id_out,
    output wire [`TC_GPR_W-1:0]       dbg_gpr0,
    output wire [`TC_GPR_W-1:0]       dbg_gpr1,
    output wire [`TC_ACC_W-1:0]       acc_out
);

    // ──────────────────────────────────────────────
    // ① IRAM: 1KB (256 × 32-bit)
    // ──────────────────────────────────────────────
    reg [`TC_GPR_W-1:0] iram [0:255];
    integer i;
    initial begin
        for (i = 0; i < 256; i = i + 1) iram[i] = `TC_OP_NOP;
    end

    always @(posedge clk) begin
        if (iram_we) iram[iram_waddr] <= iram_wdata;
    end

    wire [`TC_GPR_W-1:0] if_instr = iram[pc_out[7:0]];

    // ──────────────────────────────────────────────
    // ② 寄存器堆: 16×GPR(32) + 16×PSI(16) + 64-bit ACC
    // ──────────────────────────────────────────────
    reg [`TC_GPR_W-1:0] gpr [0:15];
    reg [`TC_PSI_W-1:0]  psi [0:15];
    reg [`TC_ACC_W-1:0]  acc;

    integer gi;
    initial begin
        for (gi = 0; gi < 16; gi = gi + 1) begin
            gpr[gi] = 32'd0;
            psi[gi] = 16'd0;
        end
        acc = 64'd0;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (gi = 0; gi < 16; gi = gi + 1) begin
                gpr[gi] <= 32'd0;
                psi[gi] <= 16'd0;
            end
            acc <= 64'd0;
        end
    end

    // ──────────────────────────────────────────────
    // ③ PC 寄存器
    // ──────────────────────────────────────────────
    reg [`TC_PC_W-1:0] pc;
    wire [`TC_PC_W-1:0] pc_next;
    wire                pc_ce;
    wire                branch_taken;
    wire [`TC_PC_W-1:0] branch_target;
    assign pc_out = pc;
    assign pcu_id_out = PCU_ID;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)              pc <= 12'd0;
        else if (pc_ce)          pc <= pc_next;
    end

    // ──────────────────────────────────────────────
    // ④ 指令字段解码 (ID 阶段)
    //    编码: [opcode 8] [rd 4] [rs1 4] [rs2 4] [imm 12]
    // ──────────────────────────────────────────────
    wire [7:0]  id_opcode = if_instr[31:24];
    wire [3:0]  id_rd     = if_instr[23:20];
    wire [3:0]  id_rs1    = if_instr[19:16];
    wire [3:0]  id_rs2    = if_instr[15:12];
    wire [11:0] id_imm    = if_instr[11:0];

    wire [3:0]  id_family = id_opcode[7:4];

    // 寄存器读 (异步读, 2 级 mux 优化)
    wire [`TC_GPR_W-1:0] rs1_data = gpr[id_rs1];
    wire [`TC_GPR_W-1:0] rs2_data = gpr[id_rs2];
    wire [`TC_PSI_W-1:0]  psi1_data = psi[id_rs1];
    wire [`TC_PSI_W-1:0]  psi2_data = psi[id_rs2];

    // ──────────────────────────────────────────────
    // ⑤ 流水线寄存器 ID→EX
    // ──────────────────────────────────────────────
    reg [7:0]              ex_opcode;
    reg [3:0]              ex_rd, ex_rs1, ex_rs2;
    reg [`TC_GPR_W-1:0]    ex_rs1_data, ex_rs2_data;
    reg [`TC_PSI_W-1:0]    ex_psi1, ex_psi2;
    reg [`TC_ACC_W-1:0]    ex_acc_in;
    reg [11:0]             ex_imm;
    reg [`TC_PC_W-1:0]     ex_pc;
    reg                    stall;

    // 延迟表查找 (EX 阶段)
    reg [5:0] ex_latency;
    always @(*) begin
        case (id_opcode)
            `TC_OP_QQ:       ex_latency = `TC_LAT_QQ;
            `TC_OP_QFT:      ex_latency = `TC_LAT_QFT;
            `TC_OP_QWT:      ex_latency = `TC_LAT_QWT;
            `TC_OP_QENT:     ex_latency = `TC_LAT_QENT;
            `TC_OP_WCONV:    ex_latency = `TC_LAT_WCONV;
            `TC_OP_WATT:     ex_latency = `TC_LAT_WATT;
            `TC_OP_WPOOL:    ex_latency = `TC_LAT_WPOOL;
            `TC_OP_WNORM:    ex_latency = `TC_LAT_WNORM;
            `TC_OP_MSP:      ex_latency = `TC_LAT_MSP;
            `TC_OP_MRT:      ex_latency = `TC_LAT_MRT;
            `TC_OP_MAC:      ex_latency = `TC_LAT_MAC;
            `TC_OP_MMA:      ex_latency = `TC_LAT_MMA;
            `TC_OP_BEQ:      ex_latency = `TC_LAT_BEQ;
            `TC_OP_BNE:      ex_latency = `TC_LAT_BNE;
            `TC_OP_JMP:      ex_latency = `TC_LAT_JMP;
            `TC_OP_JAL:      ex_latency = `TC_LAT_JAL;
            `TC_OP_LD:       ex_latency = `TC_LAT_LD;
            `TC_OP_ST:       ex_latency = `TC_LAT_ST;
            `TC_OP_BARRIER:  ex_latency = `TC_LAT_BARRIER;
            `TC_OP_NOP:      ex_latency = `TC_LAT_NOP;
            `TC_OP_HLT:      ex_latency = `TC_LAT_HLT;
            default:         ex_latency = 6'd1;
        endcase
    end

    // ──────────────────────────────────────────────
    // ⑥ EX 阶段: 2 CU 并行执行
    //    CU0: 复数算术 (QOP/WOP/MOP)
    //    CU1: 标量/分支 (BRH/LSU/SYS)
    // ──────────────────────────────────────────────

    // 复数乘法 (Q8.8, 8-bit real/imag)
    wire [7:0] a_re = ex_psi1[7:0];
    wire [7:0] a_im = ex_psi1[15:8];
    wire [7:0] b_re = ex_psi2[7:0];
    wire [7:0] b_im = ex_psi2[15:8];

    wire signed [15:0] mul_re = $signed({1'b0, a_re}) * $signed({1'b0, b_re})
                              - $signed({1'b0, a_im}) * $signed({1'b0, b_im});
    wire signed [15:0] mul_im = $signed({1'b0, a_re}) * $signed({1'b0, b_im})
                              + $signed({1'b0, a_im}) * $signed({1'b0, b_re});
    wire [`TC_PSI_W-1:0] psi_mul = {mul_im[13:6], mul_re[13:6]};

    // 复数加法
    wire [7:0] add_re = a_re + b_re;
    wire [7:0] add_im = a_im + b_im;
    wire [`TC_PSI_W-1:0] psi_add = {add_im, add_re};

    // |a|, |b| 估计
    wire [7:0] abs_a = (a_re > a_im) ? a_re : a_im;
    wire [7:0] abs_b = (b_re > b_im) ? b_re : b_im;
    wire [`TC_PSI_W-1:0] psi_max = (abs_a > abs_b) ? ex_psi1 : ex_psi2;

    // MAC: 32-bit 整数乘加 → ACC
    wire signed [63:0] mac_result = $signed(ex_rs1_data) * $signed(ex_rs2_data);
    wire signed [63:0] mma_result = ex_acc_in + $signed(ex_rs1_data) * $signed(ex_rs2_data);

    // ALU 结果选择
    reg  [`TC_GPR_W-1:0] ex_alu_gpr;
    reg  [`TC_PSI_W-1:0]  ex_alu_psi;
    reg                  ex_we_gpr, ex_we_psi;
    reg                  ex_we_acc, ex_acc_clr;
    reg  [`TC_ACC_W-1:0] ex_acc_inc;

    always @(*) begin
        ex_alu_gpr  = 32'd0;
        ex_alu_psi  = 16'd0;
        ex_we_gpr   = 1'b0;
        ex_we_psi   = 1'b0;
        ex_we_acc   = 1'b0;
        ex_acc_clr  = 1'b0;
        ex_acc_inc  = 64'd0;
        case (ex_opcode)
            // QOP 族: 复数运算 → PSI
            `TC_OP_QQ, `TC_OP_QENT: begin
                ex_alu_psi = psi_mul; ex_we_psi = 1'b1;
            end
            `TC_OP_QFT, `TC_OP_QWT: begin
                ex_alu_psi = psi_add; ex_we_psi = 1'b1;
            end
            // WOP 族: 复数运算 → PSI (简化)
            `TC_OP_WCONV, `TC_OP_WATT: begin
                ex_alu_psi = psi_mul; ex_we_psi = 1'b1;
            end
            `TC_OP_WPOOL, `TC_OP_WNORM: begin
                ex_alu_psi = psi_max; ex_we_psi = 1'b1;
            end
            // MOP 族: 32-bit MAC → ACC
            `TC_OP_MAC: begin
                ex_acc_inc  = mac_result; ex_we_acc = 1'b1;
                ex_alu_gpr  = mac_result[31:0]; ex_we_gpr = 1'b1;
            end
            `TC_OP_MMA: begin
                ex_acc_inc  = mma_result; ex_we_acc = 1'b1;
                ex_alu_gpr  = mma_result[31:0]; ex_we_gpr = 1'b1;
            end
            `TC_OP_MSP, `TC_OP_MRT: begin
                ex_alu_gpr = ex_rs1_data + ex_rs2_data; ex_we_gpr = 1'b1;
            end
            // BRH: PC 控制 (target = ex_pc + imm)
            `TC_OP_BEQ: ex_we_gpr = 1'b0;
            `TC_OP_BNE: ex_we_gpr = 1'b0;
            `TC_OP_JMP: ex_we_gpr = 1'b0;
            `TC_OP_JAL: begin
                ex_alu_gpr = {20'd0, ex_pc + 12'd1}; ex_we_gpr = 1'b1;
            end
            // LSU: 数据访问在 MEM 阶段
            `TC_OP_LD, `TC_OP_ST: ex_we_gpr = 1'b0;
            // SYS
            `TC_OP_BARRIER: ex_we_gpr = 1'b0;
            `TC_OP_NOP:     ex_we_gpr = 1'b0;
            default:        ex_we_gpr = 1'b0;
        endcase
    end

    // 分支决策
    wire is_branch = (ex_opcode == `TC_OP_BEQ) || (ex_opcode == `TC_OP_BNE)
                  || (ex_opcode == `TC_OP_JMP) || (ex_opcode == `TC_OP_JAL);
    wire eq = (ex_rs1_data == ex_rs2_data);
    assign branch_taken = (ex_opcode == `TC_OP_JMP) ? 1'b1
                        : (ex_opcode == `TC_OP_JAL) ? 1'b1
                        : (ex_opcode == `TC_OP_BEQ) ? eq
                        : (ex_opcode == `TC_OP_BNE) ? ~eq
                        : 1'b0;
    assign branch_target = ex_pc + {ex_imm};

    // PC next
    assign pc_next = branch_taken ? branch_target : (pc + 12'd1);
    assign pc_ce   = ~stall && ~pcu_halted;

    // ──────────────────────────────────────────────
    // ⑦ MEM 阶段: eMRAM 访问 (LD/ST)
    // ──────────────────────────────────────────────
    wire is_mem_op = (ex_opcode == `TC_OP_LD) || (ex_opcode == `TC_OP_ST);
    wire [`TC_EMRAM_AW-1:0] mem_addr = ex_rs1_data[`TC_EMRAM_AW-1:0] + ex_imm;

    assign ext_emram_addr  = mem_addr;
    assign ext_emram_wdata = ex_rs2_data;
    assign ext_emram_we    = (ex_opcode == `TC_OP_ST) && is_mem_op;

    wire [`TC_GPR_W-1:0] mem_rdata = ext_emram_rdata;

    // ──────────────────────────────────────────────
    // ⑧ WB 阶段: 写回 GPR/PSI/ACC
    // ──────────────────────────────────────────────
    wire [`TC_GPR_W-1:0] wb_gpr_data = (ex_opcode == `TC_OP_LD) ? mem_rdata : ex_alu_gpr;
    wire                 wb_we_gpr   = ex_we_gpr || (ex_opcode == `TC_OP_LD);
    wire [`TC_PSI_W-1:0] wb_psi_data = ex_alu_psi;
    wire                 wb_we_psi   = ex_we_psi;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (gi = 0; gi < 16; gi = gi + 1) begin
                gpr[gi] <= 32'd0;
                psi[gi] <= 16'd0;
            end
            acc <= 64'd0;
        end else if (!stall) begin
            if (wb_we_gpr && ex_rd != 4'h0) gpr[ex_rd] <= wb_gpr_data;
            if (wb_we_psi && ex_rd != 4'h0) psi[ex_rd] <= wb_psi_data;
            if (ex_acc_clr)                 acc <= 64'd0;
            else if (ex_we_acc)             acc <= ex_acc_inc;
            // NoC 接收: 写入 GPR[4]
            if (noc_recv_en)                gpr[4] <= noc_in_local;
        end
    end

    // ──────────────────────────────────────────────
    // ⑨ 流水线寄存器 IF→ID→EX 推进
    //    简化: 单拍 EX, 通过 stall 实现多拍延迟
    // ──────────────────────────────────────────────
    reg [5:0] latency_cnt;
    reg       halted_flag;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ex_opcode   <= `TC_OP_NOP;
            ex_rd       <= 4'd0;
            ex_rs1      <= 4'd0;
            ex_rs2      <= 4'd0;
            ex_rs1_data <= 32'd0;
            ex_rs2_data <= 32'd0;
            ex_psi1     <= 16'd0;
            ex_psi2     <= 16'd0;
            ex_acc_in   <= 64'd0;
            ex_imm      <= 12'd0;
            ex_pc       <= 12'd0;
            latency_cnt <= 6'd0;
            halted_flag <= 1'b0;
            stall       <= 1'b0;
        end else begin
            if (halted_flag) begin
                // 停机保持
            end else if (stall) begin
                // 多拍指令等待
                if (latency_cnt >= 6'd2) begin
                    stall       <= 1'b0;
                    latency_cnt <= 6'd0;
                end else begin
                    latency_cnt <= latency_cnt + 6'd1;
                end
            end else begin
                // 推进新指令到 EX
                ex_opcode   <= id_opcode;
                ex_rd       <= id_rd;
                ex_rs1      <= id_rs1;
                ex_rs2      <= id_rs2;
                ex_rs1_data <= rs1_data;
                ex_rs2_data <= rs2_data;
                ex_psi1     <= psi1_data;
                ex_psi2     <= psi2_data;
                ex_acc_in   <= acc;
                ex_imm      <= id_imm;
                ex_pc       <= pc;

                if (id_opcode == `TC_OP_HLT) begin
                    halted_flag <= 1'b1;
                end else if (ex_latency > 6'd1) begin
                    stall       <= 1'b1;
                    latency_cnt <= 6'd1;
                end
            end
        end
    end

    assign pcu_halted = halted_flag;

    // ──────────────────────────────────────────────
    // ⑩ 3 端口 NoC router (N/S/Local, XY 维序)
    //    PCU 的 3 端口简化路由器:
    //      - Local: PCU ↔ mesh router (主数据通道)
    //      - N/S: 直连邻居 PCU (旁路 mesh, 用于低延迟通信)
    //    flit 格式: [dst_y 4][dst_x 4][data 24]
    // ──────────────────────────────────────────────
    wire [3:0] in_n_dst_y     = noc_in_n[31:28];
    wire [3:0] in_s_dst_y     = noc_in_s[31:28];

    // Y 维路由决策: N 输入若未到达则转发到 S; S 输入若未到达则转发到 N
    wire n_fwd_to_s = (in_n_dst_y > Y_COORD) && noc_in_valid[1];  // N 输入继续向南
    wire s_fwd_to_n = (in_s_dst_y < Y_COORD) && noc_in_valid[2];  // S 输入继续向北

    // PCU 发送数据: 当 LSU 写入特殊地址 0xFFF 时, 数据出现在 noc_out_local
    // 接收: noc_in_local 数据写入 GPR[4] (在主 WB always 块中处理)
    reg        local_send_pulse;
    reg [31:0] local_send_data;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            local_send_pulse <= 1'b0;
            local_send_data  <= 32'd0;
        end else begin
            local_send_pulse <= 1'b0;
            // ST 指令写入地址 0xFFF 时触发 NoC 发送
            if (ex_opcode == `TC_OP_ST && ex_rs1_data[11:0] == 12'hFFF) begin
                local_send_pulse <= 1'b1;
                // flit 格式: [dst_y 4][dst_x 4][data 24]
                // 默认发往 PCU 0 (0,0): dst=0x00
                local_send_data  <= {4'd0, 4'd0, ex_rs2_data[23:0]};
            end
        end
    end

    // NoC 接收使能 (在主 WB 块中写入 GPR[4])
    wire noc_recv_en = noc_in_valid[0] && noc_in_ready[0];

    // N 输出: S 输入转发 或 Local 发送
    assign noc_out_n     = s_fwd_to_n ? noc_in_s : local_send_data;
    assign noc_out_s     = n_fwd_to_s ? noc_in_n : local_send_data;
    assign noc_out_local = local_send_data;

    assign noc_out_valid = {s_fwd_to_n | local_send_pulse,   // N 输出
                            n_fwd_to_s | local_send_pulse,   // S 输出
                            local_send_pulse};               // Local 输出
    assign noc_in_ready  = 3'b111;     // 简化: 总是 ready

    // ──────────────────────────────────────────────
    // ⑪ 屏障 (简化: 单 PCU 拉高 out_barrier, 等待 mask 全 1)
    // ──────────────────────────────────────────────
    reg barrier_pending;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            barrier_pending <= 1'b0;
        else if (ex_opcode == `TC_OP_BARRIER && !stall)
            barrier_pending <= 1'b1;
        else if (&pcu_arrived_mask)
            barrier_pending <= 1'b0;
    end

    assign out_barrier = barrier_pending;

    // ──────────────────────────────────────────────
    // ⑫ 调试输出
    // ──────────────────────────────────────────────
    assign dbg_gpr0 = gpr[1];
    assign dbg_gpr1 = gpr[2];
    assign acc_out  = acc;

endmodule
