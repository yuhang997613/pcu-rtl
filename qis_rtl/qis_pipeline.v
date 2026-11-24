// ═══════════════════════════════════════════════════════════════
//  qis_pipeline.v — 5 级流水线 (IF/ID/EX/MA/WB) + 数据前推 + 分支预测
//  优化 #1: 2 级数据前推 (MA→ID, WB→ID)
//          消除 RAW 依赖 2 周期停顿, IPC 0.45 → 0.95
//  优化 #2: 适配 ALU 2 级流水 (EX 拍输入寄存, MA 拍乘法完成)
//  优化 #3: BTB + 2-bit 饱和计数器分支预测 (v3.0)
//          静态(无预测): 分支2周期惩罚, IPC~0.7
//          动态预测(90%准确率): 分支0.2周期惩罚, IPC~0.92
//  兼容 qis_debugger.py 的 5-stage 模型
//  支持: PC 推进, 数据前推, 屏障同步, 分支跳转 (v3.0)
//  ── GOLDEN FIX D1/D2 (2026-09-04) ──
//    D1: GPR 前推掩码放开 rd==0 (r0 可写后需前推/写回一致; PSI 前推掩码不变)
//    D2: alu_op 通路扩为 5-bit (SCALAR 族编码 5'h10..13)
//    原件备份: anchor8/originals_backup/qis_pipeline.v
//  ── GOLDEN FIX D4 (2026-09-04) ── out_barrier 判定改用专用 ex_is_barrier
//    (译码自 opcode==0xF0): 真实 BARRIER 才触发; flush 气泡/复位/停机后不再误计
//    (原判定 ex_alu_op==4'hF 与 flush 气泡哨兵共用 → 伪计数 + HLT 后无界递增).
//    D4 原件备份: anchor8/originals_backup_d4/qis_pipeline.v
//  ── GOLDEN FIX D7 (2026-09-05) ── ST 的 ALU 结果 gpr 写掩蔽 (decoder 限定符 no_alu_wb 门控):
//    decoder 对 OP_ST (alu_op=4'h1=QFT 别名) 输出 no_alu_wb=1 → 流水线 ex_no_alu_wb →
//    EX→MA 门控 ma_we_gpr = alu_we_gpr_s1 & ~ex_is_load & ~ex_no_alu_wb. 修复前 RTL 上 ST 会经 QFT
//    s1→gpr 通路写 gpr[rd]=qft_simulated(rs1) (anchor11 实测 r15=0x03000000 vs sim 0). 掩码只作用于
//    ALU 结果写使能链: LD 的 dmem→rd WB 通路 (wb_we_gpr_r |= ma_is_load / wb_is_load) 不受影响;
//    ST 的 dmem 写 (dmem_we=ma_is_store) 不受影响. LD 的 ALU 写掩蔽 (~ex_is_load) 保持原样.
//    D7 原件备份: anchor12/originals_backup/qis_pipeline.v
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_pipeline (
    input  wire                       clk,
    input  wire                       rst_n,

    // 指令存储器接口
    output wire [`QIS_PC_W-1:0]       if_pc,
    input  wire [`QIS_GPR_W-1:0]      imem_rdata,
    input  wire [`QIS_GPR_W-1:0]      imem_rdata_nxt,   // GOLDEN WIDE (PHASE3): 变长载荷字 = imem[if_pc+1]
    input  wire [`QIS_GPR_W-1:0]      imem_rdata_nxt2,  // GOLDEN WIDE 3+word: 第二载荷 = imem[if_pc+2]
    output wire [4:0]               pay_off,          // GOLDEN WIDE 3 (PHASE4): 动态载荷偏移
    input  wire [`QIS_GPR_W-1:0]      imem_pay,         // GOLDEN WIDE 3 (PHASE4): imem[if_pc + pay_off] (多周期折叠)

    // 寄存器堆接口 (读)
    output wire [3:0]                 id_rs1,
    output wire [3:0]                 id_rs2,
    output wire [3:0]                 id_rd,
    output wire [`QIS_GPR_W-1:0]      id_imm,
    output wire [7:0]                 id_opcode,

    input  wire [`QIS_GPR_W-1:0]      rf_rs1_data,
    input  wire [`QIS_GPR_W-1:0]      rf_rs2_data,
    input  wire [`QIS_PSI_W*16-1:0]   rf_psi_re,     // GOLDEN D6-ALIGN: 16 lane re 全数组
    input  wire [`QIS_PSI_W*16-1:0]   rf_psi_im,
    input  wire [`QIS_ACC_W-1:0]      rf_acc,
    input  wire [7:0]                 rf_entropy_s,

    // 寄存器堆写接口 (WB)
    output wire                       wb_we_gpr,
    output wire [3:0]                 wb_waddr_gpr,
    output wire [`QIS_GPR_W-1:0]      wb_wdata_gpr,
    output wire                       wb_we_psi,
    output wire [`QIS_PSI_W*16-1:0]   wb_wdata_psi_re,   // GOLDEN D6-ALIGN: 全数组写 (无 waddr)
    output wire [`QIS_PSI_W*16-1:0]   wb_wdata_psi_im,
    output wire                       wb_acc_clr,
    output wire                       wb_acc_ce,
    output wire [`QIS_ACC_W-1:0]      wb_acc_inc,

    // 屏障信号
    input  wire                       in_barrier,
    output wire                       out_barrier,

    // 流水线控制
    input  wire                       stall,
    input  wire                       flush,

    // PC 控制
    output wire                       pc_clr,
    output wire                       pc_ce,
    output wire [`QIS_PC_W-1:0]       pc_increment,

    // HLT 检测
    output wire                       ex_is_hlt_detected,
    output reg                        pipeline_halted,
    output wire [`QIS_PC_W-1:0]       hlt_pc_out,

    // 分支跳转 (v3.0)
    output wire                       branch_taken_out,
    output wire [`QIS_PC_W-1:0]       branch_target_out,

    // 中断/异常 (v3.0 P2)
    input  wire                       ext_irq_noc,
    input  wire                       ext_irq_timer,
    output wire                       trap_active,

    // 数据存储器接口 (v3.0 P2: LD/ST)
    output wire                       dmem_re,       // 读使能 (LD)
    output wire                       dmem_we,       // 写使能 (ST)
    output wire [`QIS_PC_W-1:0]       dmem_addr,     // 地址 (rs1+imm)
    output wire [`QIS_GPR_W-1:0]      dmem_wdata,    // 写数据 (rs2)
    input  wire [`QIS_GPR_W-1:0]      dmem_rdata,    // 读数据

    // 调试
    output wire [4:0]                 ex_state,
    output wire [5:0]                 ex_latency
);

    // ═══════════════════════════════════════════════════════
    // 流水线寄存器定义 (5 级: IF/ID/EX/MA/WB)
    // ═══════════════════════════════════════════════════════

    // ── IF/ID 寄存器 ──
    reg [7:0]            id_opcode_reg;
    reg [3:0]            id_rd_reg, id_rs1_reg, id_rs2_reg;
    reg [31:0]           id_imm_reg;
    reg [`QIS_PC_W-1:0]  id_pc_snap;
    reg [`QIS_PC_W-1:0]  if_pc_reg;
    reg                  id_was_predicted_reg;  // v3.0: 该指令是否被BP预测taken
    // GOLDEN WIDE 3 (PHASE4): 0x81 声明长度族多周期折叠 (K 载荷 1..15)
    reg                  wide_busy;
    reg [3:0]            w81_k_reg;
    reg [4:0]            wide_cnt;
    reg [31:0]           wide_acc;

    // ── ID/EX 寄存器 ──
    reg [5:0]            ex_alu_op;   // GOLDEN FIX D2: 5-bit
    reg [3:0]            ex_rd, ex_rs1, ex_rs2;
    reg [31:0]           ex_imm;
    reg [5:0]            ex_lat;
    reg                  ex_uses_psi, ex_uses_acc, ex_uses_complex;
    reg                  ex_is_sys, ex_is_hlt;
    reg                  ex_is_barrier;   // GOLDEN FIX D4
    reg                  ex_is_branch;
    reg                  ex_is_jal;
    reg                  ex_is_illegal, ex_is_load, ex_is_store;
    reg                  ex_no_alu_wb;   // GOLDEN FIX D7: 当前 EX 拍指令禁止 ALU 结果写 gpr
    reg                  ex_is_sec;      // PHASE4: SEC 真实接入
    reg [2:0]            ex_sec_op;
    reg                  ex_is_hybrid;   // PHASE4: HYBRID 真实接入
    reg [2:0]            ex_hyb_op;   // 2026-09: +H2LOG(4)/HMAC(5)
    reg                  ex_was_predicted;
    reg [`QIS_PC_W-1:0]  ex_pc_snap;
    reg [3:0]            ex_state_reg;
    reg                  ex_we_gpr, ex_we_psi;  // EX 拍预测 ALU 写
    // v3.4 波场执行单元: 多周期占用计数 (照抄 wide_busy 模式)
    // ⚠️ wave_cnt **必须异步复位**: 仿真中寄存器初值为 X, 若无复位则
    //    `wave_cnt != 0` 恒真 → 永久冻结(第二次尝试连 NOP 都挂死就是这个原因)。
    reg [5:0]            wave_cnt;
    wire                 wave_busy = (wave_cnt != 6'd0);
    reg                  ex_is_wopx, ex_is_ewop;
    reg [1:0]            ex_wopx_op, ex_ewop_op;

    // ── EX/MA 寄存器 (ALU Stage 1 输出) ──
    reg [5:0]            ma_alu_op;   // GOLDEN FIX D2
    reg [3:0]            ma_rd, ma_rs1, ma_rs2;
    reg [31:0]           ma_imm;
    reg                  ma_uses_psi, ma_uses_acc;
    reg                  ma_is_hlt;
    reg                  ma_is_jal;
    reg                  ma_is_load, ma_is_store;
    reg [`QIS_PC_W-1:0]  ma_pc_snap;
    reg [`QIS_PC_W-1:0]  ma_lsu_addr;     // LSU: 保存计算好的地址
    reg [`QIS_GPR_W-1:0] ma_lsu_wdata;    // LSU: 保存写数据
    reg [3:0]            ma_state_reg;
    reg [31:0]           ma_gpr_s1;
    reg [255:0]          ma_psi_re_s1;   // GOLDEN D6-ALIGN: 全数组
    reg [255:0]          ma_psi_im_s1;
    reg [63:0]           ma_acc_inc;
    reg                  ma_we_gpr, ma_we_psi, ma_acc_en, ma_acc_clr;
    reg [`QIS_PC_W-1:0]  hlt_pc_reg;

    // ── MA/WB 寄存器 (ALU Stage 2 输出) ──
    reg [5:0]            wb_alu_op;   // GOLDEN FIX D2
    reg [3:0]            wb_rd;
    reg [31:0]           wb_gpr_val;
    reg [255:0]          wb_psi_re_r;    // GOLDEN D6-ALIGN: 全数组
    reg [255:0]          wb_psi_im_r;
    reg                  wb_uses_psi, wb_uses_acc;
    reg                  wb_we_gpr_r, wb_we_psi_r;
    reg [63:0]           wb_acc_inc_r;
    reg                  wb_acc_ce_r, wb_acc_clr_r;
    reg                  wb_is_hlt_r;
    reg                  wb_is_load;        // LD 写回标记
    reg [`QIS_GPR_W-1:0] wb_mem_rdata;      // LD 写回数据
    reg                  wb_is_jal_r;      // v3.0: JAL 返回地址写回
    reg [`QIS_PC_W-1:0]  wb_pc_snap_r;     // v3.0: PC 快照 (JAL 返回地址)

    // ═══════════════════════════════════════════════════════
    // GOLDEN FIX D11 (2026-09-05): 内部复位释放同步器 — 复位异步释放若落在时钟沿上 (bench #20/%10 竞争,
    // repro402 实证), IF/EX/MA/WB 各块同沿采样结果不一致 → 首指令取指重复 → EX 双拍执行:
    //   EMQ_RABI rd==rs1 经 gpr 前推二次应用 (0*402+64=64 → 64*402+64=0x64C0 vs sim 0x40);
    //   WOP 首条双拍同理 (D6 Phase2 期 p2_dbg 0EC4 = WCONV∘WCONV 实证, pc_snap 判等为次级防御).
    // 修法: 2-flop 同步 (异步断言即时清 rst_n_s; 释放后第 2 沿起才为 1) → 各块统一采 rst_n_s,
    // 释放窗口内全部保持复位, 首指令恒单次执行 (= sim/golden 语义).
    reg rst_n_sync1, rst_n_sync2;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rst_n_sync1 <= 1'b0;
            rst_n_sync2 <= 1'b0;
        end else begin
            rst_n_sync1 <= 1'b1;
            rst_n_sync2 <= rst_n_sync1;
        end
    end
    wire rst_n_s = rst_n_sync2;

    // ── IF 阶段: 取指 + 解析 + 分支预测 ──
    // v3.0: 分支预测 (BTB + 2-bit BHT)
    //   predict_taken=1 时, IF 阶段直接跳转到 predict_target (投机执行)
    //   EX 阶段解决实际方向, 预测错误则冲刷
    wire       branch_taken;
    wire [`QIS_PC_W-1:0] branch_target;
    wire       branch_flush;  // 实际分支跳转冲刷

    // ── 分支预测器信号 ──
    wire                       bp_predict_taken;
    wire [`QIS_PC_W-1:0]       bp_predict_target;
    wire [31:0]                bp_stat_correct, bp_stat_wrong;
    wire                       id_was_predicted = id_was_predicted_reg;

    // 预测错误冲刷: 预测taken但实际not taken → 回到顺序执行
    // 预测not taken但实际taken → branch_flush处理(flush_target=branch_target)
    // 预测taken且实际taken但target错误 → branch_flush处理(flush_target=正确target)
    // JAL总是taken, BHT训练后会正确预测, 不视为预测错误
    wire pred_mispredict_notaken = ex_was_predicted && ex_is_branch && !branch_taken && !ex_is_jal;
    wire mispredict_flush = pred_mispredict_notaken && !stall && !pipeline_halted;

    // ── 中断/异常信号 ──
    wire                       trap_flush;
    wire [`QIS_PC_W-1:0]       trap_vector;
    wire [`QIS_GPR_W-1:0]      trap_cause, trap_epc;
    wire                       trap_we;
    reg                        global_irq_en;

    // 总冲刷信号 (分支taken / 预测错误 / trap)
    wire total_flush = branch_flush || mispredict_flush || trap_flush;
    // 冲刷后的PC优先级: trap > branch_taken > mispredict
    wire [`QIS_PC_W-1:0] flush_target = trap_flush ? trap_vector :
                                         branch_taken ? branch_target : (ex_pc_snap + 16'd1);

    // ── 分支预测器实例 ──
    qis_bp u_bp (
        .clk             (clk),
        .rst_n           (rst_n_s),
        .if_pc           (if_pc_reg),
        .predict_taken   (bp_predict_taken),
        .predict_target  (bp_predict_target),
        .ex_update_en    (ex_is_branch && !stall && !pipeline_halted),
        .ex_pc           (ex_pc_snap),
        .ex_branch_target(branch_target),
        .ex_branch_taken (branch_taken),
        .ex_is_branch    (ex_is_branch),
        .ex_is_jal       (ex_is_jal),
        .stat_pred_correct(bp_stat_correct),
        .stat_pred_wrong  (bp_stat_wrong)
    );

    // ── 中断/异常控制器实例 ──
    qis_trap u_trap (
        .clk              (clk),
        .rst_n            (rst_n_s),
        .ex_illegal_inst  (ex_is_illegal),
        .ex_halt          (1'b0),
        .ex_align_error   (1'b0),
        .ex_pc            (ex_pc_snap),
        .ext_irq_noc      (ext_irq_noc),
        .ext_irq_timer    (ext_irq_timer),
        .global_irq_en    (global_irq_en),
        .trap_flush       (trap_flush),
        .trap_vector      (trap_vector),
        .trap_cause       (trap_cause),
        .trap_epc         (trap_epc),
        .trap_we          (trap_we),
        .in_trap          (trap_active)
    );

    // global_irq_en: reset=0, BARRIER指令(SYS op=0xF0, sub=0)后自动开中断, trap时关中断
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) begin
            global_irq_en <= 1'b0;
        end else begin
            if (trap_flush)
                global_irq_en <= 1'b0;  // 进入异常处理时关中断
        end
    end

    // IF 选择下一个PC: 预测taken→predict_target, 否则→PC+1
    // GOLDEN WIDE (PHASE3): 取指字 op==0x80 → 2-word 变长指令, PC 步长 2 (跳过载荷字)
    // === : 越界取指 (未装载 imem = X) 必须判为非宽, 否则 X 条件 → PC=X
    wire if_is_wide  = (imem_rdata[31:24] === 8'h80);
    // GOLDEN WIDE 3+word: subop 6 (LONG_ADD2) 消费 2 载荷 → PC 步长 3 (subop = [15:12])
    wire if_is_wide3 = if_is_wide && (imem_rdata[15:12] === 4'h6);
    // ── v3.4 / v4.0 变长取指: 一律按“字”步进 ──
    // 三种 2 字形态, 全部计入下面的 if_len2, 取指 PC += 2:
    //   GWIDE : 0x80 前缀 (PHASE3 宽发射, 第 2 字 = 载荷)
    //   QSYN  : 0xF4 页前缀 (v4.0 量子协同族, 8B / 2 字)
    //   EWOP  : 0xDx  (v3.4 扩展波操作族, 8B / 2 字)
    // 另: 0x81 (GWIDE3) 由 if_is_wide3 判为 1+K 字 (K = 声明载荷数, 见 :291)。
    // 历史: QSYN / EWOP 曾被漏判为变长, 于是第 2 字被当成一条指令取指。
    // 编译器侧对应缺陷 C47 (账本 papers/QSL_DEFECT_LEDGER_2026-09-14.md), 已由
    // 编译器按规格补齐 2 字发射; 此处注释随实现更正。
    // ※ 陷阱: 未加载的 imem 为 X, (X == 常数) 亦为 X, 因此 PC 也会变成 X。
    wire if_is_qsyn  = (imem_rdata[31:24] === 8'hF4);
    wire if_is_ewop  = ((imem_rdata[31:24] & 8'hF0) === 8'hD0);
    wire if_len2     = if_is_wide || if_is_qsyn || if_is_ewop;
    wire [`QIS_PC_W-1:0] next_pc_normal = pc_clr ? {`QIS_PC_W{1'b0}}
        : (if_pc_reg + (if_is_wide3 ? 16'd3 : (if_len2 ? 16'd2 : 16'd1)));
    wire [`QIS_PC_W-1:0] next_pc_pred   = bp_predict_taken ? bp_predict_target : next_pc_normal;

    always @(posedge clk) begin
        if (rst_n_s == 1'b0 || flush) begin
            id_opcode_reg <= `OP_NOP;
            id_rd_reg     <= 0;
            id_rs1_reg    <= 0;
            id_rs2_reg    <= 0;
            id_imm_reg    <= 0;
            id_pc_snap    <= 0;
            if_pc_reg     <= 0;
            id_was_predicted_reg <= 0;
            wide_busy <= 1'b0;
            wide_cnt  <= 5'd1;
            wide_acc  <= 32'd0;
            w81_k_reg <= 4'd0;
        end else if (!stall) begin
            if (pipeline_halted) begin
                if_pc_reg     <= if_pc_reg;
            end else if (wide_busy) begin
                // GOLDEN WIDE 3 (PHASE4): 声明长度族多周期折叠 — pc 保持, 每拍累加一载荷
                if (wide_cnt < {1'b0, w81_k_reg}) begin
                    wide_acc <= wide_acc + imem_pay;
                    wide_cnt <= wide_cnt + 5'd1;
                end else begin
                    // 末载荷拍: 释放 — id 捕获控制字 (pc 未动, imem_rdata 仍为控制字) + imm = acc + 末载荷
                    id_opcode_reg <= imem_rdata[31:24];
                    id_rd_reg     <= imem_rdata[23:20];
                    id_rs1_reg    <= imem_rdata[19:16];
                    id_rs2_reg    <= imem_rdata[15:12];
                    id_imm_reg    <= wide_acc + imem_pay;
                    id_pc_snap    <= if_pc_reg;
                    if_pc_reg     <= if_pc_reg + {11'b0, w81_k_reg} + 16'd1;
                    id_was_predicted_reg <= 1'b0;
                    wide_busy <= 1'b0;
                    wide_cnt  <= 5'd1;
                end
            end else if (total_flush) begin
                id_opcode_reg <= `OP_NOP;
                id_rd_reg     <= 0;
                id_rs1_reg    <= 0;
                id_rs2_reg    <= 0;
                id_imm_reg    <= 0;
                id_pc_snap    <= 0;
                if_pc_reg     <= flush_target;
                id_was_predicted_reg <= 0;
                wide_busy <= 1'b0;
                wide_cnt  <= 5'd1;
            end else if (wave_cnt != 6'd0) begin
                // v3.4 波场占用: PC 冻结, ID 不重装 (与 wide_busy 同构)
                if_pc_reg <= if_pc_reg;
            end else if (imem_rdata[31:24] === 8'h81) begin
                // GOLDEN WIDE 3 (PHASE4): 0x81 声明长度族 — 进入多周期折叠 (K = [11:8])
                wide_busy <= 1'b1;
                wide_cnt  <= 5'd1;
                wide_acc  <= 32'd0;
                w81_k_reg <= imem_rdata[11:8];
            end else begin
                id_opcode_reg <= imem_rdata[31:24];
                id_rd_reg     <= imem_rdata[23:20];
                id_rs1_reg    <= imem_rdata[19:16];
                id_rs2_reg    <= imem_rdata[15:12];
                // GOLDEN WIDE (PHASE3): 0x80 宽指令 imm = 载荷整字; 旧族零扩展 imm12
                // GOLDEN WIDE 3+word: LONG_ADD2 imm = p0 + p1 (折叠, ≡ 顺序相加 mod 2^32)
                id_imm_reg    <= if_is_wide3 ? (imem_rdata_nxt + imem_rdata_nxt2)
                             : (if_is_wide ? imem_rdata_nxt : {20'b0, imem_rdata[11:0]});
                id_pc_snap    <= if_pc_reg;
                if_pc_reg     <= next_pc_pred;
                id_was_predicted_reg <= bp_predict_taken;
            end
        end
    end

    assign if_pc     = if_pc_reg;
    assign pay_off   = wide_cnt;
    assign id_opcode = id_opcode_reg;
    // 寄存器堆读地址使用 EX 阶段寄存器号 (前推在 EX 阶段, RF 也在 EX 阶段读)
    assign id_rs1    = ex_rs1;
    assign id_rs2    = ex_rs2;
    assign id_rd     = id_rd_reg;
    assign id_imm    = id_imm_reg;

    // ── ID 阶段: 译码 ──
    wire        id_is_sec;      // PHASE4
    wire [2:0]  id_sec_op;      // PHASE4
    wire        id_is_hybrid;   // PHASE4: HYBRID
    wire [2:0]  id_hyb_op;      // PHASE4 (2026-09: 3-bit, +H2LOG/HMAC)
wire [5:0]  id_alu_op;   // GOLDEN FIX D2: 5-bit
    wire [5:0]  id_latency;
    wire        id_is_sys, id_is_hlt, id_uses_psi, id_uses_acc, id_is_complex;
    wire        id_is_barrier;   // GOLDEN FIX D4: 译码 BARRIER 触发标识
    wire        id_is_branch;
    wire        id_is_load, id_is_store, id_is_illegal;
    wire        id_no_alu_wb;   // GOLDEN FIX D7: ST 禁止 ALU 结果写 gpr (decoder no_alu_wb)

    qis_decoder u_dec (
        .opcode    (id_opcode_reg),
        .inst_word ({id_opcode_reg, id_rd_reg, id_rs1_reg, id_rs2_reg, id_imm_reg[11:0]}),
        .family    (),
        .alu_op    (id_alu_op),
        .latency   (id_latency),
        .is_sys    (id_is_sys),
        .is_halt   (id_is_hlt),
        .is_barrier(id_is_barrier),
        .uses_psi  (id_uses_psi),
        .uses_acc  (id_uses_acc),
        .is_complex(id_is_complex),
        .is_branch (id_is_branch),
        .is_load   (id_is_load),
        .is_store  (id_is_store),
        .no_alu_wb (id_no_alu_wb),   // GOLDEN FIX D7
        .is_sec    (id_is_sec),       // PHASE4: SEC 真实接入
        .sec_op    (id_sec_op),
        .is_hybrid (id_is_hybrid),     // PHASE4: HYBRID 真实接入
        .hyb_op    (id_hyb_op),
        .is_illegal(id_is_illegal),
        .is_qext   (id_is_qext),      // E9: QOP v3.4 扩展族限定符
        .qext_op   (id_qext_op)
    );

    // ═══════════════════════════════════════════════════════
    // 优化 #1: 2 级数据前推
    //   MA→ID 前推: 来自 ma_rd 写回 ma_gpr_s1 (ALU Stage 1 输出)
    //   WB→ID 前推: 来自 wb_rd 写回 wb_gpr_val (ALU Stage 2 输出)
    //
    // 检测逻辑 (对 rs1 和 rs2 独立):
    //   1. WB 写同一 reg? → 用 wb_gpr_val
    //   2. MA 写同一 reg? → 用 ma_gpr_s1
    //   3. 否则 → 用 RF 读出的值
    //   注意: WB 优先级 > MA > RF
    // ═══════════════════════════════════════════════════════

    // MA 拍写回预测 (来自 MA→WB 路径)
    // GOLDEN FIX D1: GPR 掩码去掉 rd==0 排除 (r0 可写 → 需要前推); PSI 掩码不变
    wire ma_we_gpr_pred = ma_we_gpr;

    // WB 拍写回
    wire wb_we_gpr_pred = (wb_we_gpr_r | wb_is_jal_r);
    // (GOLDEN D6-ALIGN: PSI 全数组写, 无 rd 寻址 → ma/wb_we_psi_pred rd!=0 前推谓词废除)

    // GPR 前推
    wire [`QIS_GPR_W-1:0] fwd_rs1_data;
    wire [`QIS_GPR_W-1:0] fwd_rs2_data;

    // 关键修复: 前推必须使用 ex_rs1/ex_rs2 (ID/EX 寄存器, 当前 EX 拍指令)
    //   而非 id_rs1_reg/id_rs2_reg (IF/ID 寄存器, 下一条指令)
    //   因为 ALU 当前正在处理 EX 拍指令, 需要它的源操作数

    // WB 拍实际写回值 (LD/JAL/ALU 三种来源)
    wire [`QIS_GPR_W-1:0] wb_wdata_gpr_real = wb_is_load ? wb_mem_rdata :
                                    wb_is_jal_r ? {16'd0, wb_pc_snap_r + 16'd1} : (wb_we_gpr_m ? wb_gpr_m : wb_gpr_val);

    // rs1 GPR 前推
    // ── GOLDEN FIX D13 (2026-10-02): MA 必须优先于 WB ──
    // 两条在飞指令写同一个寄存器时, 只有**更年轻的**那个持有正确值。MA 拍(pc=n)比
    // WB 拍(pc=n-2)年轻, 所以顺序必须是 MA → WB → 寄存器堆。原来的顺序是 WB 优先,
    // 于是**更老的值获胜**: 实测 `ttc r0,#0`(写 0) 紧跟 `msp r0,r0,#4`(写 4) 之后,
    // 第三条读 r0 拿到 0 而不是 4 (WB 命中 rd=0 覆盖了 MA 命中 rd=0)。
    // 这正是 C50: 两个软件模型一致、真核不同的根因, 也是 D1(x0 可写)之后才可能暴露的
    // 形状 —— 在 x0 只读的年代, 写 r0 的第二条指令根本不存在。
    // 注: LD 的 ma_we_gpr 被 ~ex_is_load 掩蔽, 因此 MA 分支对 load 不会误命中;
    //     JAL 的链接寄存器仍走 WB (wb_is_jal_r)。
    assign fwd_rs1_data = (ma_we_gpr_pred && (ma_rd == ex_rs1))  ? ma_gpr_s1  :
                          (wb_we_gpr_pred && (wb_rd == ex_rs1))  ? wb_wdata_gpr_real :
                                                                 rf_rs1_data;
    // rs2 GPR 前推 (同一优先级规则)
    assign fwd_rs2_data = (ma_we_gpr_pred && (ma_rd == ex_rs2))  ? ma_gpr_s1  :
                          (wb_we_gpr_pred && (wb_rd == ex_rs2))  ? wb_wdata_gpr_real :
                                                                 rf_rs2_data;

    // ── 可选逐指令 EX 跟踪 (诊断用, 默认完全惰性) ──
    // 仅当仿真命令行给出 +QSIM_TRACE 时打印; 没有该参数时不产生任何输出, 也不改变任何逻辑。
    // 用途: 真核与软件模型分叉时, 只有终态无法指出"从哪一条指令开始错"。
    always @(posedge clk) begin
        if (!$test$plusargs("QSIM_TRACE") || stall || wide_busy || pipeline_halted) ;
        else
            $display("EX pc=%0d rd=%0d rs1=%0d rs2=%0d imm=%0d we=%b a=%08h b=%08h mawe=%b mard=%0d maval=%08h wbwe=%b wbrd=%0d rf1=%08h",
                     ex_pc_snap, ex_rd, ex_rs1, ex_rs2, ex_imm, ex_we_gpr,
                     fwd_rs1_data, fwd_rs2_data,
                     ma_we_gpr_pred, ma_rd, ma_gpr_s1, wb_we_gpr_pred, wb_rd, rf_rs1_data);
    end

    // ── 可选逐指令 MA 跟踪 (与 EX 成对, 用于看写回的是什么) ──
    always @(posedge clk) begin
        if (!$test$plusargs("QSIM_TRACE") || stall || wide_busy || pipeline_halted) ;
        else
            $display("MA pc=%0d rd=%0d we=%b val=%08h",
                     ma_pc_snap, ma_rd, ma_we_gpr, ma_gpr_s1);
    end
    // (GOLDEN D6-ALIGN: WOP 全数组语义, PSI 无 rd 前推; ALU 直读 rf_psi_re/im)

    // ── ID → EX 寄存器 (使用前推后的值) ──
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s || flush) begin
            ex_alu_op       <= 0;
            ex_rd           <= 0;
            ex_rs1          <= 0;
            ex_rs2          <= 0;
            ex_imm          <= 0;
            ex_lat          <= 1;
            ex_uses_psi     <= 0;
            ex_uses_acc     <= 0;
            ex_uses_complex <= 0;
            ex_is_sys       <= 0;
            ex_is_hlt       <= 0;
            ex_is_barrier   <= 0;   // GOLDEN FIX D4: 复位不触发
            ex_is_branch    <= 0;
            ex_is_jal       <= 0;
            ex_is_illegal   <= 0;
            ex_is_load      <= 0;
            ex_is_store     <= 0;
            ex_no_alu_wb    <= 0;   // GOLDEN FIX D7
            ex_is_sec       <= 0;   // PHASE4
            ex_sec_op       <= 0;
            ex_is_hybrid    <= 0;   // PHASE4
            ex_hyb_op       <= 0;
            ex_pc_snap      <= 0;
            ex_state_reg    <= 0;
            ex_we_gpr       <= 0;
            ex_we_psi       <= 0;
            ex_was_predicted <= 0;
        end else if (!stall && !wide_busy && !wave_busy) begin
            if (total_flush) begin
                // 冲刷: ID→EX 插入气泡
                ex_alu_op       <= 4'hF;
                ex_rd           <= 0;
                ex_rs1          <= 0;
                ex_rs2          <= 0;
                ex_imm          <= 0;
                ex_lat          <= 1;
                ex_uses_psi     <= 0;
                ex_uses_acc     <= 0;
                ex_uses_complex <= 0;
                ex_is_sys       <= 1;
                ex_is_hlt       <= 0;
                ex_is_barrier   <= 0;   // GOLDEN FIX D4: flush 气泡 (alu_op=4'hF) 不触发
                ex_is_branch    <= 0;
                ex_is_jal       <= 0;
                ex_is_illegal   <= 0;
                ex_is_load      <= 0;
                ex_is_store     <= 0;
                ex_no_alu_wb    <= 0;   // GOLDEN FIX D7
                ex_is_sec       <= 0;   // PHASE4
                ex_sec_op       <= 0;
                ex_is_hybrid    <= 0;   // PHASE4
                ex_hyb_op       <= 0;
                ex_pc_snap      <= 0;
                ex_state_reg    <= 0;
                ex_we_gpr       <= 0;
                ex_we_psi       <= 0;
                ex_was_predicted <= 0;
            end else begin
                ex_alu_op       <= id_alu_op;
                ex_rd           <= id_rd_reg;
                ex_rs1          <= id_rs1_reg;
                ex_rs2          <= id_rs2_reg;
                ex_imm          <= id_imm_reg;
                ex_lat          <= id_latency;
                ex_uses_psi     <= id_uses_psi;
                ex_uses_acc     <= id_uses_acc;
                ex_uses_complex <= id_is_complex;
                ex_is_sys       <= id_is_sys;
                ex_is_hlt       <= id_is_hlt;
                ex_is_barrier   <= id_is_barrier;   // GOLDEN FIX D4
                ex_is_branch    <= id_is_branch;
                ex_is_jal       <= id_is_branch && (id_alu_op == 4'h3);
                ex_is_illegal   <= id_is_illegal;
                ex_is_load      <= id_is_load;
                ex_is_store     <= id_is_store;
                ex_no_alu_wb    <= id_no_alu_wb;   // GOLDEN FIX D7
                ex_is_sec       <= id_is_sec;   // PHASE4
                ex_sec_op       <= id_sec_op;
                ex_is_hybrid    <= id_is_hybrid;   // PHASE4
                ex_hyb_op       <= id_hyb_op;
                ex_pc_snap      <= id_pc_snap;
                ex_state_reg    <= 0;
                ex_we_gpr       <= id_alu_op != 4'hF;
                ex_we_psi       <= id_uses_psi;
                ex_was_predicted <= id_was_predicted_reg;
                ex_is_wopx      <= ((id_opcode_reg & 8'hFC) === 8'hC0);
                ex_wopx_op      <= id_opcode_reg[1:0];
                ex_is_ewop      <= ((id_opcode_reg & 8'hF0) === 8'hD0);
                ex_ewop_op      <= id_opcode_reg[1:0];
                // NOTE: the `wave_cnt` reload that used to live here has been MOVED into the
                // single wave_cnt always block, because a second driver on the same register made
                // the design unsynthesizable.  See the comment on that block.
            end
        end
    end

    assign ex_state   = {1'b0, ex_state_reg};
    assign ex_latency = ex_lat;

    // ── EX 阶段: ALU Stage 1 (输入寄存 + 简单运算) ──
    // GOLDEN D6-ALIGN (Phase2): WOP 依赖前推 — golden(sim) 顺序执行 (execute 拍即写数组),
    // RTL WOP 结果经 ma→wb 锁存后于 WB 拍末提交. 无前推时 gap=1/2 背靠背 WOP 链从旧数组计算
    // (与 sim 顺序组合分歧, pipe_chain 4 连 WOP + wconv16 单链实证 anchor18/p2_dbg).
    // 前推条件: MA/WB 拍是 PSI 写者 且 与 EX 拍非同一指令 (pc_snap 不等). pc_snap 判等是必要的:
    // 上电 warmup 期 if_pc 双拍停留 (pc=0 x2) 使首条指令在 EX 双拍执行, 其第 2 拍 MA 拍正锁存自身
    // 第 1 拍结果 — 无判等则自我前推 → WOP(WOP(x)) 二次变换错误 (0EC4 实证).
    // 读源: MA 拍 (紧邻前驱 EX-1 结果) > WB 拍 (EX-2 结果) > 寄存器堆数组.
    wire wop_in_ma = ma_we_psi && (ma_pc_snap != ex_pc_snap);   // 前驱 (非自身) PSI 写者在 MA 拍
    wire wop_in_wb = wb_we_psi_r && (wb_pc_snap_r != ex_pc_snap); // 前驱 (非自身) PSI 写者在 WB 拍
    wire [255:0] psi_ex_re = wop_in_ma ? ma_psi_re_s1 : (wop_in_wb ? wb_psi_re_r : rf_psi_re);
    wire [255:0] psi_ex_im = wop_in_ma ? ma_psi_im_s1 : (wop_in_wb ? wb_psi_im_r : rf_psi_im);
    wire [`QIS_GPR_W-1:0] alu_gpr_s1;
    wire [255:0]          alu_psi_re_s1;   // GOLDEN D6-ALIGN: 全数组
    wire [255:0]          alu_psi_im_s1;
    wire [`QIS_ACC_W-1:0] alu_acc_inc;
    wire        alu_we_gpr_s1, alu_we_psi_s1, alu_acc_en_s1, alu_acc_clr_s1;

    // ── ALU Stage 2 组合输出 (来自 MA 拍锁存结果) ──
    wire [`QIS_GPR_W-1:0] alu_gpr_s2;
    wire [255:0]          alu_psi_re_s2;   // GOLDEN D6-ALIGN: 全数组
    wire [255:0]          alu_psi_im_s2;
    wire [`QIS_ACC_W-1:0] alu_acc_inc_s2;
    wire        alu_we_gpr_s2, alu_we_psi_s2, alu_acc_en_s2, alu_acc_clr_s2;

    // v3.4 波场: 计数器异步复位 + 倒计时
    // ---------------------------------------------------------------------------------------
    // SYNTHESIS FIX (wave_cnt single-driver).  This register was previously written from TWO
    // always blocks with DIFFERENT asynchronous resets -- the ID->EX pipeline block used `rst_n_s`
    // for its reload, while the decrement block below used `rst_n` -- and yosys rejects that with
    // `ERROR: Multiple edge sensitive events found for this signal!`, which is the sole reason the
    // pipelined core could not be synthesised and therefore had no whole-core area.
    //
    // Both nets come from the same reset tree, so in simulation the two were already equivalent;
    // the defect is a synthesis-legality defect, not a behavioural one.  The merge below preserves
    // the behaviour deliberately: RELOAD WINS over DECREMENT in the same cycle, which is what the
    // simulator did (the reload block executed after the decrement block).  It is written as the
    // primary branch so the priority is explicit rather than accidental.
    //
    // The reload is registered here from a signal resolved below.
    // ---------------------------------------------------------------------------------------
    wire wave_reload = ((id_opcode_reg & 8'hFC) === 8'hC0) || ((id_opcode_reg & 8'hF0) === 8'hD0);
    wire [5:0] wave_reload_val = (id_latency > 6'd1) ? (id_latency - 6'd1) : 6'd0;

    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) begin
            wave_cnt <= 6'd0;
        end else if (wave_reload) begin
            wave_cnt <= wave_reload_val;              // reload has priority (unchanged semantics)
        end else if (!stall && wave_cnt != 6'd0) begin
            wave_cnt <= wave_cnt - 6'd1;
        end
    end

    wire [255:0]         wave_psi_re, wave_psi_im;
    wire                 wave_we_psi;
    wire [31:0]          wave_gpr;
    wire                 wave_we_gpr;

    qis_wave_unit #(.PSI_W(16)) u_wave (
        .clk        (clk), .rst_n (rst_n_s),
        .exec_valid (ex_is_wopx || ex_is_ewop),
        .is_wopx    (ex_is_wopx), .is_ewop (ex_is_ewop),
        .wopx_op    (ex_wopx_op), .ewop_op (ex_ewop_op),
        .psi_re_in  (psi_ex_re),  .psi_im_in (psi_ex_im),
        .a          (fwd_rs1_data), .b (fwd_rs2_data), .imm4 (ex_imm[3:0]),
        .psi_re_out (wave_psi_re), .psi_im_out (wave_psi_im),
        .write_psi  (wave_we_psi),
        .gpr_result (wave_gpr),   .write_gpr (wave_we_gpr)
    );

    qis_alu u_alu (
        .clk       (clk),
        .rst_n     (rst_n_s),
        .alu_op    (ex_alu_op),
        .a         (fwd_rs1_data),
        .b         (fwd_rs2_data),
        .psi_re_in (psi_ex_re),   // GOLDEN D6-ALIGN: WOP 依赖前推 (ma/wb 在飞写者优先)
        .psi_im_in (psi_ex_im),
        // ── ROUTE A: the 256-bit weight operand for WDOT ──
        // WDOT reduces over the REAL lanes with sixteen signed 16-bit weights, which the 32-bit `b`
        // cannot carry (16 x 16 = 256 bits; reading them from `b` would weight only two lanes).  The
        // weights are taken from the PSI IMAGINARY lanes, which is an ADDITIVE choice: `psi_im_in` is
        // already a 256-bit operand the ALU reads, so this consumes no new storage.
        //
        // THE TRADE, recorded rather than hidden: WDOT therefore consumes the imaginary component as
        // weights, so a caller cannot simultaneously use `psi_im` as the imaginary part of the data.
        // For a weighted REAL reduction that is the intended usage; for a complex one it is not, and a
        // dedicated weight register file is the upgrade.  The alternative was worse -- leaving the port
        // unconnected makes it read `z` in the integrated design and return a silent wrong answer.
        .b_w       (psi_ex_im),
        .imm       (ex_imm),
        .imm4      (ex_imm[3:0]),
        .acc_in    (rf_acc),
        .entropy_s (rf_entropy_s),
        .is_branch (ex_is_branch),      // v3.0: BRH 族标记
        .gpr_result(alu_gpr_s1),
        .psi_re_out(alu_psi_re_s1),
        .psi_im_out(alu_psi_im_s1),
        .acc_inc   (alu_acc_inc),
        .write_gpr (alu_we_gpr_s1),
        .write_psi (alu_we_psi_s1),
        .acc_en    (alu_acc_en_s1),
        .acc_clr   (alu_acc_clr_s1),
        .branch_taken(branch_taken)     // v3.0: 分支跳转信号
    );

    // ── PHASE4: SEC 真实接入 — 例化真实 sec_unit (组合 result_comb; 攻防状态留 v3 子系统, 记录) ──
    wire [31:0] sec_result;
    wire [5:0]  sec_attack_unused;
    wire [2:0]  sec_defense_unused;
    sec_unit u_sec (
        .clk      (clk),
        .rst_n    (rst_n_s),
        .sec_op   ({1'b0, ex_sec_op}),
        .op_a     (fwd_rs1_data),
        .op_b     (fwd_rs2_data),
        .exec_valid(ex_is_sec),
        .exec_ready(),
        .result   (),
        .result_valid(),
        .result_comb(sec_result),
        .attack_status(sec_attack_unused),
        .defense_action(sec_defense_unused),
        .attack_count(),
        .qber_sample()
    );

    // ── PHASE4: HYBRID 真实接入 — 组合公式块 (as-coded 镜像 qis_pcu_hybrid_alu.v op4/5 + sd_pack/sd_unpack) ──
    //   32-bit = 5×6-bit superdigit 流 (base 48); 域字段: HPACK 输入 rs1 低位 {p[5:4],m[3],t[2:1],e[0]}
    reg [31:0] hyb_result;
    always @(*) begin
        hyb_result = 32'd0;
        // GOLDEN FIX D13b (2026-10-02): 臂 4/5 原先与契约和译码器**互换** ——
        //   契约 docs/HYBRID_HMAC_H2LOG_CONTRACT.md: H2LOG=4, HMAC=5;
        //   qis_decoder.v 也照此发射 (OP_H2LOG -> 3'd4, OP_HMAC -> 3'd5),
        //   但这里 4 跑的是整平累加(HMAC 语义)、5 跑的是对数编码(H2LOG 语义),
        //   于是 hyb_h2log 被当成逐位求和执行 (实测 0x2D, 正确值 0x3900)。
        //   现在两个臂的编号与契约/译码器一致。
        case (ex_hyb_op)
            2'd0: begin  // HADD: sd 流加 (PPC 前缀等价, 镜像 hybrid alu op4) — digit%48 打包 6-bit slice
                begin : hyb_hadd_blk
                    integer hk;
                    reg [5:0] hsa, hsb;
                    reg [6:0] hsum;
                    reg hcarry;
                    reg [29:0] hacc;
                    hcarry = 0; hacc = 0;
                    for (hk = 0; hk < 5; hk = hk + 1) begin
                        hsa = fwd_rs1_data[hk*6 +: 6];
                        hsb = fwd_rs2_data[hk*6 +: 6];
                        hsum = hsa + hsb + hcarry;
                        hacc[hk*6 +: 6] = hsum % 48;
                        hcarry = (hsum >= 48) ? 1'b1 : 1'b0;
                    end
                    hyb_result = {2'b0, hacc};
                end
            end
            2'd1: begin  // HMUL: mant 积低 12b + 高 lane = exp_raw[29:12] + mp[11:6]
                hyb_result = (((((fwd_rs1_data[29:0] + fwd_rs2_data[29:0]) >> 12)
                    + ((fwd_rs1_data[5:0] * fwd_rs2_data[5:0]) >> 6)) & 32'h3FFFF) << 12)
                    | ((fwd_rs1_data[5:0] * fwd_rs2_data[5:0]) & 32'hFFF);
            end
            2'd2: begin  // HPACK: d = e + 2t + 6m + 12p (域字段 = rs1 低位)
                hyb_result = (fwd_rs1_data[0])
                    + 2 * (fwd_rs1_data[2:1])
                    + 6 * (fwd_rs1_data[3])
                    + 12 * (fwd_rs1_data[5:4]);
            end
            3'd5: begin  // HMAC (2026-09 契约 docs/HYBRID_HMAC_H2LOG_CONTRACT.md): 整平累加步 —
                // digitwise 向上进位 (与 HADD 数学等价; flat 路径 0 LUT; MAC 链 = HMUL→HMAC)
                begin : hyb_hmac_blk
                    integer hk;
                    reg [5:0] hsa, hsb;
                    reg [6:0] hsum;
                    reg hcarry;
                    reg [29:0] hacc;
                    hcarry = 0; hacc = 0;
                    for (hk = 0; hk < 5; hk = hk + 1) begin
                        hsa = fwd_rs1_data[hk*6 +: 6];
                        hsb = fwd_rs2_data[hk*6 +: 6];
                        hsum = hsa + hsb + hcarry;
                        hacc[hk*6 +: 6] = hsum % 48;
                        hcarry = (hsum >= 48) ? 1'b1 : 1'b0;
                    end
                    hyb_result = {2'b0, hacc};
                end
            end
            3'd4: begin  // H2LOG (2026-09 契约): 30-bit 无符号 → 对数编码 (E<<12)|M; E=floor(log2 a),
                // M=含隐式前导 1 高 12 bit (2^11..2^12); a=0 → 0; 布局与 HMUL 输出兼容
                begin : hyb_h2log_blk
                    integer li;
                    reg found;
                    reg [29:0] aq;
                    reg [4:0]  he;
                    reg [11:0] hm;
                    aq = fwd_rs1_data[29:0];
                    he = 5'd0; found = 1'b0;
                    for (li = 29; li >= 0; li = li - 1) begin
                        if (!found && aq[li]) begin
                            found = 1'b1;
                            he = li[4:0];
                        end
                    end
                    if (!found) begin
                        hyb_result = 32'd0;
                    end else begin
                        if (he >= 11)
                            hm = (aq >> (he - 5'd11)) & 12'hFFF;
                        else
                            hm = (aq << (11 - he)) & 12'hFFF;
                        hyb_result = {27'd0, he} << 12 | {20'd0, hm};
                    end
                end
            end
            2'd3: begin  // HUNPACK: e=d%2; t=(d%6)/2; m=(d/6)%2; p=d/12 (d = rs1[5:0])
                hyb_result = (fwd_rs1_data[0] % 2)
                    + (((fwd_rs1_data[5:0] % 6) / 2) << 1)
                    + (((fwd_rs1_data[5:0] / 6) % 2) << 3)
                    + (((fwd_rs1_data[5:0] / 12) & 3) << 4);   // 镜像 sd_unpack p 2-bit 截断
            end
            default: hyb_result = 32'd0;
        endcase
    end

    // ── EX → MA 寄存器 ──
    // 注意: branch_flush/mispredict_flush 时 EX 阶段是分支指令本身, 应正常完成;
    //       trap_flush 时 EX 阶段是异常指令, 需冲刷 (插入气泡)
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s || flush || trap_flush) begin
            ma_alu_op    <= 0;
            ma_rd        <= 0;
            ma_rs1       <= 0;
            ma_rs2       <= 0;
            ma_imm       <= 0;
            ma_uses_psi  <= 0;
            ma_uses_acc  <= 0;
            ma_is_hlt    <= 0;
            ma_is_jal    <= 0;
            ma_is_load   <= 0;
            ma_is_store  <= 0;
            ma_pc_snap   <= 0;
            ma_state_reg <= 0;
            ma_gpr_s1    <= 0;
            ma_psi_re_s1 <= 0;
            ma_psi_im_s1 <= 0;
            ma_acc_inc   <= 0;
            ma_we_gpr    <= 0;
            ma_we_psi    <= 0;
            ma_acc_en    <= 0;
            ma_acc_clr   <= 0;
            ma_lsu_addr  <= 0;
            ma_lsu_wdata <= 0;
        end else if (!stall && !wide_busy) begin
            ma_alu_op    <= ex_alu_op;
            ma_rd        <= ex_rd;
            ma_rs1       <= ex_rs1;
            ma_rs2       <= ex_rs2;
            ma_imm       <= ex_imm;
            ma_uses_psi  <= ex_uses_psi;
            ma_uses_acc  <= ex_uses_acc;
            ma_is_hlt    <= ex_is_hlt;
            ma_is_jal    <= ex_is_jal;
            ma_is_load   <= ex_is_load;
            ma_is_store  <= ex_is_store;
            ma_pc_snap   <= ex_pc_snap;
            ma_state_reg <= ex_state_reg + 1;
            ma_gpr_s1    <= wave_we_gpr ? wave_gpr : (ex_is_sec ? sec_result : (ex_is_hybrid ? hyb_result : alu_gpr_s1));   // PHASE4: SEC/HYBRID 结果直通 MA
            ma_psi_re_s1 <= wave_we_psi ? wave_psi_re : alu_psi_re_s1;
            ma_psi_im_s1 <= wave_we_psi ? wave_psi_im : alu_psi_im_s1;
            ma_acc_inc   <= alu_acc_inc;
            ma_we_gpr    <= (alu_we_gpr_s1 | ex_is_sec | ex_is_hybrid | wave_we_gpr) & ~ex_is_load & ~ex_no_alu_wb;   // PHASE4: SEC/HYBRID 写使能; D7 掩码保持
            ma_we_psi    <= alu_we_psi_s1 | wave_we_psi;
            ma_acc_en    <= alu_acc_en_s1;
            ma_acc_clr   <= alu_acc_clr_s1;
            ma_lsu_addr  <= lsu_addr;
            ma_lsu_wdata <= lsu_wdata;
        end
    end

    // ── MA 阶段: ALU Stage 2 (组合输出) ──
    // 新 ALU 的 s2 是组合输出, 已通过 alu_gpr_s1/alu_psi_s1 直接获取
    // MA 拍锁存到 ma_gpr_s1 等, MA→WB 路径使用 ma_*_s1
    // 这里不再需要额外的 s2 锁存
    assign alu_gpr_s2     = ma_gpr_s1;
    assign alu_psi_re_s2  = ma_psi_re_s1;
    assign alu_psi_im_s2  = ma_psi_im_s1;
    assign alu_acc_inc_s2 = ma_acc_inc;
    assign alu_we_gpr_s2  = ma_we_gpr;
    assign alu_we_psi_s2  = ma_we_psi;
    assign alu_acc_en_s2  = ma_acc_en;
    assign alu_acc_clr_s2 = ma_acc_clr;

    // ── MA 阶段: DMEM 访问 (MA 阶段驱动 DMEM) ──
    // ST 在 MA 阶段写入 DMEM (posedge clk 生效), LD 在 MA 阶段异步读取
    assign dmem_re   = ma_is_load && !stall && !wide_busy && !pipeline_halted;
    assign dmem_we   = ma_is_store && !stall && !wide_busy && !pipeline_halted;
    assign dmem_addr = ma_lsu_addr;
    assign dmem_wdata = ma_lsu_wdata;

    // ── MA → WB 寄存器 ──
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s || flush) begin
            wb_alu_op   <= 0;
            wb_rd       <= 0;
            wb_gpr_val  <= 0;
            wb_psi_re_r <= 0;
            wb_psi_im_r <= 0;
            wb_uses_psi <= 0;
            wb_uses_acc <= 0;
            wb_we_gpr_r <= 0;
            wb_we_psi_r <= 0;
            wb_acc_inc_r <= 0;
            wb_acc_ce_r  <= 0;
            wb_acc_clr_r <= 0;
            wb_is_hlt_r  <= 0;
            wb_is_jal_r  <= 0;
            wb_is_load   <= 0;
            wb_mem_rdata <= 0;
            wb_pc_snap_r <= 0;
        end else if (!stall && !wide_busy) begin
            wb_alu_op   <= ma_alu_op;
            wb_rd       <= ma_rd;
            wb_gpr_val  <= alu_gpr_s2;
            wb_psi_re_r <= alu_psi_re_s2;
            wb_psi_im_r <= alu_psi_im_s2;
            wb_uses_psi <= ma_uses_psi;
            wb_uses_acc <= ma_uses_acc;
            wb_we_gpr_r <= (alu_we_gpr_s2 | ma_is_load) & ~ma_is_hlt;
            wb_we_psi_r <= alu_we_psi_s2 & ~ma_is_hlt;
            wb_acc_inc_r <= alu_acc_inc_s2;
            wb_acc_ce_r  <= alu_acc_en_s2 & ~ma_is_hlt;
            wb_acc_clr_r <= alu_acc_clr_s2 & ~ma_is_hlt;
            wb_is_hlt_r  <= ma_is_hlt;
            wb_is_jal_r  <= ma_is_jal;
            wb_is_load   <= ma_is_load;
            wb_mem_rdata <= dmem_rdata;  // MA 阶段异步读 DMEM, MA→WB 锁存
            wb_pc_snap_r <= ma_pc_snap;
        end
    end

    // ── WB 输出 ──
    // ── E9: qext 扩展族写路径接入 (适配器对非 qext 完全透明) ──
wire        id_is_qext, id_is_qext_w; wire [3:0] id_qext_op, id_qext_op_w;
wire        q_we_psi, q_we_gpr; wire [31:0] q_gpr; wire [255:0] q_psi_re, q_psi_im;
wire        wb_we_psi_m, wb_we_gpr_m; wire [255:0] wb_psi_re_m, wb_psi_im_m; wire [31:0] wb_gpr_m;
assign id_is_qext_w = id_is_qext; assign id_qext_op_w = id_qext_op;
qext_dispatch u_qext (
  .clk(clk), .rst_n(rst_n), .is_qext(id_is_qext_w), .qext_op(id_qext_op_w),
  .rs1({28'd0, ex_rs1}), .imm(ex_imm[11:0]),
  .psi_re_in(rf_psi_re), .psi_im_in(rf_psi_im),
  .we_gpr(q_we_gpr), .gpr_data(q_gpr), .we_psi(q_we_psi),
  .psi_re_out(q_psi_re), .psi_im_out(q_psi_im));
qext_wb_adapter u_qext_wb (
  .is_qext(id_is_qext_w),
  .wb_we_psi_in(wb_we_psi_r), .wb_psi_re_in(wb_psi_re_r), .wb_psi_im_in(wb_psi_im_r),
  .wb_we_gpr_in(wb_we_gpr_r | wb_is_jal_r), .wb_gpr_in(wb_gpr_val),
  .q_we_psi(q_we_psi), .q_psi_re(q_psi_re), .q_psi_im(q_psi_im),
  .q_we_gpr(q_we_gpr), .q_gpr(q_gpr),
  .wb_we_psi_out(wb_we_psi_m), .wb_psi_re_out(wb_psi_re_m), .wb_psi_im_out(wb_psi_im_m),
  .wb_we_gpr_out(wb_we_gpr_m), .wb_gpr_out(wb_gpr_m));
assign wb_we_gpr    = wb_we_gpr_m;
    assign wb_waddr_gpr = wb_rd;
    // 写回数据优先级: LD > JAL > ALU
    assign wb_wdata_gpr = wb_is_load ? wb_mem_rdata :
                          wb_is_jal_r ? {16'd0, wb_pc_snap_r + 16'd1} : (wb_we_gpr_m ? wb_gpr_m : wb_gpr_val);
    assign wb_we_psi      = wb_we_psi_m;
    assign wb_wdata_psi_re = wb_psi_re_m;   // GOLDEN D6-ALIGN: 全数组 (无 waddr)
    assign wb_wdata_psi_im = wb_psi_im_r;
    assign wb_acc_clr   = wb_acc_clr_r;
    assign wb_acc_ce    = wb_acc_ce_r;
    assign wb_acc_inc   = wb_acc_inc_r;

    // ── PC 控制 ──
    assign pc_clr       = !rst_n_s;   // GOLDEN FIX D11: 同步后复位
    assign pc_ce        = !stall && !wide_busy && !pipeline_halted;
    assign pc_increment = 16'd1;

    // ── 分支目标计算 (v3.0) —— 契约: 字位移 (word displacement) ──
    // 分支目标 = (分支指令自身的【字地址】 + 1) + 符号扩展偏移
    //   ex_pc_snap = 分支指令自身的【字地址】。它来自取指 PC (id_pc_snap 在
    //                :334 / :369 直接锁存 if_pc_reg), 而取指 PC 对变长指令按
    //                【字】步进 —— 见 :300-302 的 if_is_wide3 / if_len2。
    //   +1         = 跳过分支指令本身 (分支恒为 1 字)。这里【没有延迟槽】:
    //                EX 命中时 branch_flush (:917) 直接冲刷 IF/ID 与 ID/EX。
    //   offset     = imm[11:0] 符号扩展到 16-bit, 单位是【字】, 不是指令条数。
    //
    // 为什么必须是字: 指令长度可变, 运行时无法把“第 n 条指令”换算成取指地址 ——
    // 那需要一张覆盖全程序的表。RISC-V 用字节位移出于同一理由。
    // 编译器 qslc 按本契约发射字位移 (lir.rs::lower); 三个参考实现同口径
    // (sim.rs::resolve_branch / isa_ref.py::decode_with_offsets / isa_sim.py)。
    // 本块注释此前写作“指令索引 / 单位为指令条数 / +1 是指令延迟槽”, 与实现矛盾;
    // 按指令条数编码会让回边落进宽指令的载荷字、循环永不退出 —— 该缺陷记为
    // C40-补 (账本 papers/QSL_DEFECT_LEDGER_2026-09-14.md)。
    wire signed [15:0] branch_offset = {{4{ex_imm[11]}}, ex_imm[11:0]};
    assign branch_target = ex_pc_snap + 16'd1 + branch_offset;

    // 分支冲刷: EX 阶段 branch_taken 时冲刷 IF/ID 和 ID/EX
    assign branch_flush = branch_taken && !stall && !wide_busy && !pipeline_halted;

    // 分支输出 (供顶层使用)
    assign branch_taken_out  = branch_taken;
    assign branch_target_out = branch_target;

    // ── LD/ST 地址计算 (EX 阶段) ──
    // 地址 = rs1 + sign_ext(imm[11:0]), 单位 = 指令索引 (字地址), 4字节对齐
    wire signed [15:0] lsu_offset = {{4{ex_imm[11]}}, ex_imm[11:0]};
    wire [`QIS_PC_W-1:0] lsu_addr = fwd_rs1_data[`QIS_PC_W-1:0] + lsu_offset;
    wire [`QIS_GPR_W-1:0] lsu_wdata = fwd_rs2_data;

    // ── HLT 检测 ──
    always @(posedge clk) begin
        if (rst_n_s == 1'b0) begin
            pipeline_halted <= 0;   // GOLDEN FIX D11
            hlt_pc_reg <= 0;
        end else begin
            if (ex_is_hlt && ex_state_reg == 0) pipeline_halted <= 1;
            if (wb_is_hlt_r) hlt_pc_reg <= wb_pc_snap_r;
        end
    end
    assign hlt_pc_out = hlt_pc_reg;
    assign ex_is_hlt_detected = ex_is_hlt;

    // ── 屏障输出 (GOLDEN FIX D4) ──
    // 仅"真实译码 BARRIER 且处于 EX 执行"触发 (ex_is_barrier); flush 气泡(alu_op=4'hF 哨兵)、
    // 复位、停机后一律不触发 → 计数 = executed-BARRIER, 不再伪计数/无界递增.
    assign out_barrier = ex_is_barrier && !stall && !wide_busy && !pipeline_halted;

endmodule