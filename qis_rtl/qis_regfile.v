// ═══════════════════════════════════════════════════════════════
//  qis_regfile.v — 寄存器堆 (GPR 16×32 + PSI 16×16) + ACC 64
//  ── GOLDEN FIX D1 (2026-09-04) ── GPR r0 放开写通路 (golden: qslc sim 视 r0 为普通寄存器):
//     we_gpr 写不再排除 waddr==0; gpr_dump 回读 r0 实际值 (不再硬连线 0). PSI[0] 保持抑制.
//     影响评估: 此前依赖 x0 写抑制的既有程序 (若有 rd=0 指令) 终态 r0 将变为实际写入值,
//     与 golden sim 一致; 已知受影响: test_moe_routing (MSP rd=0). 原件备份: anchor8/originals_backup/
//  优化 #3: 读端口用 2 级 4-to-1 mux (替代 16-to-1 mux)
//          关键路径: 4-mux ~0.5ns 替代 16-mux ~2-3ns
//  优化 #4: PSI 寄存器 BRAM-style 优化
//  同步读 (1 周期延迟) 替代平铺寄存器
//  ── GOLDEN D6-ALIGN (2026-09-05, Phase2, anchor18) ── PSI 存储改 16 lane × (re:u16, im:u16):
//     原 16×16-bit 打包 {im8,re8} 寄存器 ISA (rd 寻址/rd≠0 掩码) → sim 全波场数组语义:
//     全数组读 (psi_re_out/psi_im_out 256b) + 全数组写 (we_psi + 512b), 无 rd 掩码 (lane0 可变换);
//     psi_dump 512b {im lanes[511:256], re lanes[255:0]}. GPR/ACC 零改动.
//     原件备份: anchor18/originals_backup_p2/qis_regfile.v
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "qis_pkg.vh"

module qis_regfile (
    input  wire                       clk,
    input  wire                       rst_n,

    // ── 读端口 1 ──
    input  wire [3:0]                 raddr1_gpr,
    input  wire [3:0]                 raddr_acc,   // 0=A, 1=B, 2=C, 3=D
    output wire [`QIS_GPR_W-1:0]      rdata1_gpr,
    output wire [`QIS_ACC_W-1:0]      rdata_acc,

    // ── 读端口 2 (供分支 / 双操作数指令) ──
    input  wire [3:0]                 raddr2_gpr,
    output wire [`QIS_GPR_W-1:0]      rdata2_gpr,

    // ── 写端口 ──
    input  wire [3:0]                 waddr_gpr,
    input  wire                       we_gpr,
    input  wire [`QIS_GPR_W-1:0]      wdata_gpr,

    // ── PSI 全数组口 (GOLDEN D6-ALIGN: 16 lane × (re:u16, im:u16), 无 rd 寻址/无 rd≠0 掩码) ──
    output wire [`QIS_PSI_W*16-1:0]   psi_re_out,   // lane l at [16l +: 16]
    output wire [`QIS_PSI_W*16-1:0]   psi_im_out,
    input  wire                       we_psi,
    input  wire [`QIS_PSI_W*16-1:0]   psi_re_w,
    input  wire [`QIS_PSI_W*16-1:0]   psi_im_w,

    input  wire                       we_acc,
    input  wire                       acc_clr,
    input  wire [`QIS_ACC_W-1:0]      wdata_acc,

    // ── 旁路接口 (流水线前推用) ──
    input  wire [3:0]                 bypass_rd_addr,
    input  wire [`QIS_GPR_W-1:0]      bypass_rd_val,
    input  wire                       bypass_rd_we,

    // ── 调试 (只读) ──
    output wire [`QIS_GPR_W*16-1:0]   gpr_dump,
    output wire [`QIS_PSI_W*32-1:0]   psi_dump   // 512b: {im lanes[511:256], re lanes[255:0]}
);

    // ═══════════════════════════════════════════════════════
    // GPR 16 × 32-bit 寄存器
    // ═══════════════════════════════════════════════════════
    reg [`QIS_GPR_W-1:0]              gpr [0:15];

    integer gpr_i;
    initial begin
        for (gpr_i = 0; gpr_i < 16; gpr_i = gpr_i + 1) gpr[gpr_i] = 32'd0;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (gpr_i = 0; gpr_i < 16; gpr_i = gpr_i + 1)
                gpr[gpr_i] <= 32'd0;
        end else if (we_gpr) begin
            gpr[waddr_gpr] <= wdata_gpr;   // GOLDEN FIX D1: 允许写 r0 (x0 不再只读)
        end
    end

    // ── 优化: 16-input 读 mux → 2 级 4-to-1 mux ──
    // 第 1 级: 4 组 (0-3, 4-7, 8-11, 12-15)
    // 第 2 级: 4 组间选 1
    // 关键路径: 2 级 mux × 0.5ns = 1ns (vs 16-mux 4 级 2ns)
    wire [`QIS_GPR_W-1:0] gpr_group_q1 [0:3];
    wire [`QIS_GPR_W-1:0] gpr_group_q2 [0:3];

    // 读端口 1 - 第 1 级
    assign gpr_group_q1[0] = (raddr1_gpr[1:0] == 2'd0) ? gpr[0]  :
                              (raddr1_gpr[1:0] == 2'd1) ? gpr[1]  :
                              (raddr1_gpr[1:0] == 2'd2) ? gpr[2]  : gpr[3];
    assign gpr_group_q1[1] = (raddr1_gpr[1:0] == 2'd0) ? gpr[4]  :
                              (raddr1_gpr[1:0] == 2'd1) ? gpr[5]  :
                              (raddr1_gpr[1:0] == 2'd2) ? gpr[6]  : gpr[7];
    assign gpr_group_q1[2] = (raddr1_gpr[1:0] == 2'd0) ? gpr[8]  :
                              (raddr1_gpr[1:0] == 2'd1) ? gpr[9]  :
                              (raddr1_gpr[1:0] == 2'd2) ? gpr[10] : gpr[11];
    assign gpr_group_q1[3] = (raddr1_gpr[1:0] == 2'd0) ? gpr[12] :
                              (raddr1_gpr[1:0] == 2'd1) ? gpr[13] :
                              (raddr1_gpr[1:0] == 2'd2) ? gpr[14] : gpr[15];
    // 读端口 1 - 第 2 级
    assign rdata1_gpr = gpr_group_q1[raddr1_gpr[3:2]];

    // 读端口 2 - 第 1 级
    assign gpr_group_q2[0] = (raddr2_gpr[1:0] == 2'd0) ? gpr[0]  :
                              (raddr2_gpr[1:0] == 2'd1) ? gpr[1]  :
                              (raddr2_gpr[1:0] == 2'd2) ? gpr[2]  : gpr[3];
    assign gpr_group_q2[1] = (raddr2_gpr[1:0] == 2'd0) ? gpr[4]  :
                              (raddr2_gpr[1:0] == 2'd1) ? gpr[5]  :
                              (raddr2_gpr[1:0] == 2'd2) ? gpr[6]  : gpr[7];
    assign gpr_group_q2[2] = (raddr2_gpr[1:0] == 2'd0) ? gpr[8]  :
                              (raddr2_gpr[1:0] == 2'd1) ? gpr[9]  :
                              (raddr2_gpr[1:0] == 2'd2) ? gpr[10] : gpr[11];
    assign gpr_group_q2[3] = (raddr2_gpr[1:0] == 2'd0) ? gpr[12] :
                              (raddr2_gpr[1:0] == 2'd1) ? gpr[13] :
                              (raddr2_gpr[1:0] == 2'd2) ? gpr[14] : gpr[15];
    // 读端口 2 - 第 2 级
    assign rdata2_gpr = gpr_group_q2[raddr2_gpr[3:2]];

    // ═══════════════════════════════════════════════════════
    // PSI 16 lane × (re:u16, im:u16) 全数组 (GOLDEN D6-ALIGN, Phase2)
    // ═══════════════════════════════════════════════════════
    reg [`QIS_PSI_W-1:0]              psi_re [0:15];
    reg [`QIS_PSI_W-1:0]              psi_im [0:15];

    integer psi_i;
    initial begin
        for (psi_i = 0; psi_i < 16; psi_i = psi_i + 1) begin
            psi_re[psi_i] = 16'd0;
            psi_im[psi_i] = 16'd0;
        end
    end

    // 全数组写: lane0 可写 (sim lane0 可变换; 原 rd!=0 掩码废除)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (psi_i = 0; psi_i < 16; psi_i = psi_i + 1) begin
                psi_re[psi_i] <= 16'd0;
                psi_im[psi_i] <= 16'd0;
            end
        end else if (we_psi) begin
            for (psi_i = 0; psi_i < 16; psi_i = psi_i + 1) begin
                psi_re[psi_i] <= psi_re_w[psi_i*16 +: 16];
                psi_im[psi_i] <= psi_im_w[psi_i*16 +: 16];
            end
        end
    end

    // 全数组读 (组合, lane l at [16l +: 16])
    genvar psi_l;
    generate
        for (psi_l = 0; psi_l < 16; psi_l = psi_l + 1) begin : g_psi_out
            assign psi_re_out[psi_l*16 +: 16] = psi_re[psi_l];
            assign psi_im_out[psi_l*16 +: 16] = psi_im[psi_l];
            assign psi_dump[psi_l*16 +: 16] = psi_re[psi_l];
            assign psi_dump[256 + psi_l*16 +: 16] = psi_im[psi_l];
        end
    endgenerate

    // ═══════════════════════════════════════════════════════
    // ACC 4 × 64-bit 累加器
    // ═══════════════════════════════════════════════════════
    reg [`QIS_ACC_W-1:0]              acc [0:3];

    integer acc_i;
    initial begin
        for (acc_i = 0; acc_i < 4; acc_i = acc_i + 1) acc[acc_i] = 64'd0;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (acc_i = 0; acc_i < 4; acc_i = acc_i + 1)
                acc[acc_i] <= 64'd0;
        end else if (acc_clr) begin
            for (acc_i = 0; acc_i < 4; acc_i = acc_i + 1)
                acc[acc_i] <= 64'd0;
        end else if (we_acc) begin
            // GOLDEN FIX D9: 累加语义 (sim MAC/MMA: acc = acc + inc, running sum); 原为替换 (丢历史)
            acc[0] <= acc[0] + wdata_acc;  // 默认写 ACC[0]
        end
    end

    assign rdata_acc = acc[raddr_acc];

    // ═══════════════════════════════════════════════════════
    // 旁路网络 (前推支持)
    //   写端口写的同时, 读端口也立即可见 (前推)
    //   write-first 策略, 消除 1 周期停顿
    // ═══════════════════════════════════════════════════════
    wire [`QIS_GPR_W-1:0] rdata1_gpr_fwd;
    wire [`QIS_GPR_W-1:0] rdata2_gpr_fwd;

    assign rdata1_gpr_fwd = (we_gpr && (waddr_gpr == raddr1_gpr) && (waddr_gpr != 4'h0)) ?
                             wdata_gpr : rdata1_gpr;
    assign rdata2_gpr_fwd = (we_gpr && (waddr_gpr == raddr2_gpr) && (waddr_gpr != 4'h0)) ?
                             wdata_gpr : rdata2_gpr;

    // (Pipeline 阶段 ID 处的旁路选择由 pipeline 负责)

    // ═══════════════════════════════════════════════════════
    // 调试输出 (只读, gpr_dump/psi_dump)
    //   GOLDEN FIX D1: gpr_dump 回读真实 gpr[0] (r0 可写后不再硬连线 0)
    //   psi_dump 512b 由上方 PSI generate 块驱动 ({im lanes[511:256], re lanes[255:0]})
    // ═══════════════════════════════════════════════════════
    genvar di;
    generate
        for (di = 0; di < 16; di = di + 1) begin: dump_gen
            assign gpr_dump[di*`QIS_GPR_W +: `QIS_GPR_W] = gpr[di];
        end
    endgenerate

endmodule
