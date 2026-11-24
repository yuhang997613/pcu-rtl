/*
 * cru_noc_3d_soc_top.v — 系统级 3D NoC top (2x2x2 阵列, Yosys 综合版)
 *
 * 系统集成层: 8 个 cru_noc_3d 路由器 (2x2x2 mesh, 层间 TSV),
 * 每个节点挂 kernel 域注入端口 (LOCAL):
 *   - kernel_id[2:0]: 0=QFT 1=MoE 2=WATT 3=Gate
 *   - domain 位由 kernel 表自动绑定 (QFT/MoE -> sensitive VC1, WATT/Gate -> classical VC0)
 *   - 交付侧聚合: 每节点输出交付计数 + 域违例计数
 *
 * 端口 (packed, Yosys 兼容):
 *   inj_flit_packed[159:0] = 8 x 20-bit (idx = x + 2*y + 4*z)
 *   kernel_id_packed[23:0]  = 8 x 3-bit
 *   del_flit_packed[159:0], delivered_count_packed[511:0] = 8 x 64-bit
 *   domain_viol_all[55:0]   = 8 节点 x 7 端口
 *
 * 与论文 \S4 kernel 域混合 (KERNEL_DOMAINS) 对接: 域绑定硬件化, 违例在 RTL 可观测。
 * 综合: yosys -p "read_verilog -sv cru_noc_3d_synth.v cru_noc_3d_soc_top.v; synth -top cru_noc_3d_soc_top"
 */
module cru_noc_3d_soc_top (
    input         clk, rst_n,

    input  [159:0] inj_flit_packed,
    input  [7:0]   inj_valid,
    output [7:0]   inj_ready,

    input  [23:0]  kernel_id_packed,

    output [159:0] del_flit_packed,
    output [7:0]   del_valid,
    input  [7:0]   del_ready,

    output [55:0]  domain_viol_all,
    output [7:0]   conflict_all,
    output [511:0] delivered_count_packed,
    output [7:0]   soc_status
);

    wire [19:0] inj_flit [0:7];
    wire [2:0]  kernel_id [0:7];
    wire [19:0] del_flit [0:7];
    wire [63:0] delivered_count [0:7];

    genvar gd;
    generate
        for (gd = 0; gd < 8; gd = gd + 1) begin : gen_io_pack
            assign inj_flit[gd] = inj_flit_packed[gd*20 +: 20];
            assign kernel_id[gd] = kernel_id_packed[gd*3 +: 3];
            assign del_flit_packed[gd*20 +: 20] = del_flit[gd];
            assign delivered_count_packed[gd*64 +: 64] = delivered_count[gd];
        end
    endgenerate

    wire [6:0]  dom_viol [0:7];

    // ---- 内部链路: 每端口每节点 输入/输出 数据+有效+就绪 ----
    wire [19:0] iD [0:6][0:7]; wire iV [0:6][0:7]; wire iR [0:6][0:7];
    wire [19:0] oD [0:6][0:7]; wire oV [0:6][0:7]; wire oR [0:6][0:7];

    genvar n;
    generate
        for (n = 0; n < 8; n = n + 1) begin : gen_soc
            localparam integer nx = n % 2;
            localparam integer ny = (n / 2) % 2;
            localparam integer nz = n / 4;
            localparam integer nE = (nx < 1) ? n + 1 : -1;
            localparam integer nW = (nx > 0) ? n - 1 : -1;
            localparam integer nN = (ny > 0) ? n - 2 : -1;
            localparam integer nS = (ny < 1) ? n + 2 : -1;
            localparam integer nU = (nz > 0) ? n - 4 : -1;
            localparam integer nD = (nz < 1) ? n + 4 : -1;

            // kernel -> domain 绑定 (硬件化 KERNEL_DOMAINS):
            //   QFT(0)/MoE(1) 偏 photonic/EM -> sensitive (domain=1, VC1)
            //   WATT(2)/Gate(3) -> classical (domain=0, VC0)
            wire dom_k = (kernel_id[n] == 3'd0) || (kernel_id[n] == 3'd1);
            wire vc_k  = dom_k;   // domain 位即 VC 位 (VC-domain 绑定)
            wire [19:0] inj_kernel = {inj_flit[n][19:2], dom_k, vc_k};

            cru_noc_3d u_rt (
                .clk(clk), .rst_n(rst_n),
                .node_x(nx[4:0]), .node_y(ny[4:0]), .node_z(nz[1:0]),
                .flit_in_packed({iD[6][n], iD[5][n], iD[4][n], iD[3][n], iD[2][n], iD[1][n], inj_kernel}),
                .flit_valid({iV[6][n], iV[5][n], iV[4][n], iV[3][n], iV[2][n], iV[1][n], inj_valid[n]}),
                .flit_ready({iR[6][n], iR[5][n], iR[4][n], iR[3][n], iR[2][n], iR[1][n], inj_ready[n]}),
                .flit_out_0(del_flit[n]),
                .flit_out_1(oD[1][n]), .flit_out_2(oD[2][n]), .flit_out_3(oD[3][n]),
                .flit_out_4(oD[4][n]), .flit_out_5(oD[5][n]), .flit_out_6(oD[6][n]),
                .flit_out_valid({oV[6][n], oV[5][n], oV[4][n], oV[3][n], oV[2][n], oV[1][n], del_valid[n]}),
                .flit_out_ready({oR[6][n], oR[5][n], oR[4][n], oR[3][n], oR[2][n], oR[1][n], del_ready[n]}),
                .domain_violation(dom_viol[n])
            );

            // ---- 链路双向接线 ----
            if (nN >= 0) begin : lk_n
                assign iD[2][nN] = oD[1][n];  assign iV[2][nN] = oV[1][n];  assign oR[1][n] = iR[2][nN];
                assign iD[1][n] = oD[2][nN];  assign iV[1][n] = oV[2][nN];  assign oR[2][nN] = iR[1][n];
            end
            if (nS >= 0) begin : lk_s
                assign iD[1][nS] = oD[2][n];  assign iV[1][nS] = oV[2][n];  assign oR[2][n] = iR[1][nS];
                assign iD[2][n] = oD[1][nS];  assign iV[2][n] = oV[1][nS];  assign oR[1][nS] = iR[2][n];
            end
            if (nE >= 0) begin : lk_e
                assign iD[4][nE] = oD[3][n];  assign iV[4][nE] = oV[3][n];  assign oR[3][n] = iR[4][nE];
                assign iD[3][n] = oD[4][nE];  assign iV[3][n] = oV[4][nE];  assign oR[4][nE] = iR[3][n];
            end
            if (nW >= 0) begin : lk_w
                assign iD[3][nW] = oD[4][n];  assign iV[3][nW] = oV[4][n];  assign oR[4][n] = iR[3][nW];
                assign iD[4][n] = oD[3][nW];  assign iV[4][n] = oV[3][nW];  assign oR[3][nW] = iR[4][n];
            end
            if (nU >= 0) begin : lk_u
                assign iD[6][nU] = oD[5][n];  assign iV[6][nU] = oV[5][n];  assign oR[5][n] = iR[6][nU];
                assign iD[5][n] = oD[6][nU];  assign iV[5][n] = oV[6][nU];  assign oR[6][nU] = iR[5][n];
            end
            if (nD >= 0) begin : lk_d
                assign iD[5][nD] = oD[6][n];  assign iV[5][nD] = oV[6][n];  assign oR[6][n] = iR[5][nD];
                assign iD[6][n] = oD[5][nD];  assign iV[6][n] = oV[5][nD];  assign oR[5][nD] = iR[6][n];
            end
            // 边界: 输入无流量, 输出就绪
            if (nN < 0) assign oR[1][n] = 1'b1;
            if (nS < 0) assign oR[2][n] = 1'b1;
            if (nE < 0) assign oR[3][n] = 1'b1;
            if (nW < 0) assign oR[4][n] = 1'b1;
            if (nU < 0) assign oR[5][n] = 1'b1;
            if (nD < 0) assign oR[6][n] = 1'b1;
        end
    endgenerate

    // ---- 诊断聚合 ----
    genvar p2;
    generate
        for (p2 = 0; p2 < 8; p2 = p2 + 1) begin : gen_viol_pack
            assign domain_viol_all[p2*7 +: 7] = dom_viol[p2];
        end
    endgenerate
    assign conflict_all[0] = |dom_viol[0];
    assign conflict_all[1] = |dom_viol[1];
    assign conflict_all[2] = |dom_viol[2];
    assign conflict_all[3] = |dom_viol[3];
    assign conflict_all[4] = |dom_viol[4];
    assign conflict_all[5] = |dom_viol[5];
    assign conflict_all[6] = |dom_viol[6];
    assign conflict_all[7] = |dom_viol[7];

    // ---- 交付计数 ----
    reg [63:0] dcount [0:7];
    genvar q2;
    generate
        for (q2 = 0; q2 < 8; q2 = q2 + 1) begin : gen_dcount
            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) dcount[q2] <= 64'd0;
                else if (del_valid[q2] && del_ready[q2]) dcount[q2] <= dcount[q2] + 64'd1;
            end
            assign delivered_count[q2] = dcount[q2];
        end
    endgenerate

    reg [7:0] status;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) status <= 8'd0;
        else status <= {1'b0, (|dom_viol[0]), (|dom_viol[1]), (|dom_viol[2]), (|dom_viol[3]), (|dom_viol[4]), (|dom_viol[5]), (|dom_viol[6])};
    end
    assign soc_status = status;
endmodule
