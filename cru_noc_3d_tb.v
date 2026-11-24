/*
 * cru_noc_3d_tb.v — 2x2x2 3D Mesh 阵列验证 (iverilog -g2012)
 * 测试: ①3D 维度序路由 ②TSV 垂直跳 ③域隔离 ④域违例检测 ⑤对角转置突发
 * 端口: 0=LOCAL 1=NORTH(-y) 2=SOUTH(+y) 3=EAST(+x) 4=WEST(-x) 5=UP(-z) 6=DOWN(+z)
 * Flit[19:0]: [19:18]type [17:12]dx [11:6]dy [5:2]dz [1]domain [0]vc
 */
`timescale 1ns/1ps
module cru_noc_3d_tb;
    localparam X = 2, Y = 2, Z = 2, N = 8;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    // ---- 每节点每端口: 输入数据/有效/就绪, 输出数据/有效/就绪 ----
    wire [19:0] iD [0:6][0:7]; wire iV [0:6][0:7]; wire iR [0:6][0:7];
    wire [19:0] oD [0:6][0:7]; wire oV [0:6][0:7]; wire oR [0:6][0:7];

    // 本地注入 / 交付 (port 0)
    reg  [19:0] inj_data[0:7];
    reg         inj_val[0:7];
    wire        inj_rdy[0:7];
    wire [19:0] del_data[0:7];
    wire        del_val[0:7];
    reg         del_rdy[0:7];
    wire [6:0]  dom_viol[0:7];

    genvar n;
    generate
        for (n = 0; n < N; n = n + 1) begin : gen_net
            localparam integer nx = n % 2;
            localparam integer ny = (n / 2) % 2;
            localparam integer nz = n / 4;
            localparam integer nE = (nx < X-1) ? n + 1 : -1;
            localparam integer nW = (nx > 0)   ? n - 1 : -1;
            localparam integer nN = (ny > 0)   ? n - 2 : -1;
            localparam integer nS = (ny < Y-1) ? n + 2 : -1;
            localparam integer nU = (nz > 0)   ? n - 4 : -1;
            localparam integer nD = (nz < Z-1) ? n + 4 : -1;

            cru_noc_3d u_router (
                .clk(clk), .rst_n(rst_n),
                .node_x(nx[4:0]), .node_y(ny[4:0]), .node_z(nz[1:0]),
                .flit_in_packed({iD[6][n], iD[5][n], iD[4][n], iD[3][n], iD[2][n], iD[1][n], inj_data[n]}),
                .flit_valid({iV[6][n], iV[5][n], iV[4][n], iV[3][n], iV[2][n], iV[1][n], inj_val[n]}),
                .flit_ready({iR[6][n], iR[5][n], iR[4][n], iR[3][n], iR[2][n], iR[1][n], inj_rdy[n]}),
                .flit_out_0(del_data[n]), .flit_out_1(oD[1][n]), .flit_out_2(oD[2][n]),
                .flit_out_3(oD[3][n]), .flit_out_4(oD[4][n]), .flit_out_5(oD[5][n]), .flit_out_6(oD[6][n]),
                .flit_out_valid({oV[6][n], oV[5][n], oV[4][n], oV[3][n], oV[2][n], oV[1][n], del_val[n]}),
                .flit_out_ready({oR[6][n], oR[5][n], oR[4][n], oR[3][n], oR[2][n], oR[1][n], del_rdy[n]}),
                .domain_violation(dom_viol[n])
            );

            // ---- 链路: 每个方向双向驱动 (n 的端口 out -> 邻居对应端口 in; 邻居 out -> n 的端口 in) ----
            if (nN >= 0) begin : link_n
                // n NORTH out (port1) -> nN SOUTH in (port2)
                assign iD[2][nN] = oD[1][n];  assign iV[2][nN] = oV[1][n];  assign oR[1][n] = iR[2][nN];
                // nN SOUTH out (port2) -> n NORTH in (port1)
                assign iD[1][n] = oD[2][nN];  assign iV[1][n] = oV[2][nN];  assign oR[2][nN] = iR[1][n];
            end
            if (nS >= 0) begin : link_s
                // n SOUTH out (port2) -> nS NORTH in (port1)
                assign iD[1][nS] = oD[2][n];  assign iV[1][nS] = oV[2][n];  assign oR[2][n] = iR[1][nS];
                // nS NORTH out (port1) -> n SOUTH in (port2)
                assign iD[2][n] = oD[1][nS];  assign iV[2][n] = oV[1][nS];  assign oR[1][nS] = iR[2][n];
            end
            if (nE >= 0) begin : link_e
                // n EAST out (port3) -> nE WEST in (port4)
                assign iD[4][nE] = oD[3][n];  assign iV[4][nE] = oV[3][n];  assign oR[3][n] = iR[4][nE];
                // nE WEST out (port4) -> n EAST in (port3)
                assign iD[3][n] = oD[4][nE];  assign iV[3][n] = oV[4][nE];  assign oR[4][nE] = iR[3][n];
            end
            if (nW >= 0) begin : link_w
                // n WEST out (port4) -> nW EAST in (port3)
                assign iD[3][nW] = oD[4][n];  assign iV[3][nW] = oV[4][n];  assign oR[4][n] = iR[3][nW];
                // nW EAST out (port3) -> n WEST in (port4)
                assign iD[4][n] = oD[3][nW];  assign iV[4][n] = oV[3][nW];  assign oR[3][nW] = iR[4][n];
            end
            if (nU >= 0) begin : link_u
                // n UP out (port5) -> nU DOWN in (port6)
                assign iD[6][nU] = oD[5][n];  assign iV[6][nU] = oV[5][n];  assign oR[5][n] = iR[6][nU];
                // nU DOWN out (port6) -> n UP in (port5)
                assign iD[5][n] = oD[6][nU];  assign iV[5][n] = oV[6][nU];  assign oR[6][nU] = iR[5][n];
            end
            if (nD >= 0) begin : link_d
                // n DOWN out (port6) -> nD UP in (port5)
                assign iD[5][nD] = oD[6][n];  assign iV[5][nD] = oV[6][n];  assign oR[6][n] = iR[5][nD];
                // nD UP out (port5) -> n DOWN in (port6)
                assign iD[6][n] = oD[5][nD];  assign iV[6][n] = oV[5][nD];  assign oR[5][nD] = iR[6][n];
            end
            // ---- 边界端口: 输入无流量, 输出就绪 ----
            if (nN < 0) assign oR[1][n] = 1'b1;
            if (nS < 0) assign oR[2][n] = 1'b1;
            if (nE < 0) assign oR[3][n] = 1'b1;
            if (nW < 0) assign oR[4][n] = 1'b1;
            if (nU < 0) assign oR[5][n] = 1'b1;
            if (nD < 0) assign oR[6][n] = 1'b1;
        end
    endgenerate

    // ---- 交付监视 ----
    integer got[0:7];
    reg [19:0] got_data[0:7];
    integer cycle_cnt;
    always @(posedge clk) begin
        if (rst_n) begin
            cycle_cnt = cycle_cnt + 1;
            for (integer k = 0; k < N; k = k + 1) begin
                if (del_val[k] && del_rdy[k]) begin
                    got[k] = got[k] + 1;
                    got_data[k] = del_data[k];
                end
            end
        end
    end

    // ---- 注入任务 ----
    task inject;
        input integer node;
        input [19:0] flit;
        begin
            @(posedge clk);
            inj_data[node] = flit;
            inj_val[node] = 1;
            // 等待路由器接受 (ready 拉低 = 已锁存), 避免清零竞态
            while (inj_rdy[node]) @(posedge clk);
            @(posedge clk);
            inj_val[node] = 0;
        end
    endtask

    integer i, j, total, ok;
    reg [19:0] flit;
    reg [5:0] mx, my; reg [3:0] mz;
    initial begin
        for (i = 0; i < N; i = i + 1) begin
            got[i] = 0; got_data[i] = 0; inj_data[i] = 0; inj_val[i] = 0; del_rdy[i] = 1;
        end
        cycle_cnt = 0;
        repeat (4) @(posedge clk);
        rst_n = 1;
        repeat (4) @(posedge clk);

        $display("=== TB1: 3D 维度序路由 (0,0,0)->(1,1,1) ===");
        flit = 20'b11_000001_000001_0001_0_0;
        inject(0, flit);
        for (i = 0; i < 60 && got[7] == 0; i = i + 1) @(posedge clk);
        if (got[7] == 1 && got_data[7] == flit)
            $display("PASS: node7 收到 %h (cyc=%0d)", got_data[7], cycle_cnt);
        else $display("FAIL: node7 got=%0d data=%h", got[7], got_data[7]);

        $display("=== TB2: TSV 垂直跳 (0,0,1)->(0,0,0) ===");
        flit = 20'b11_000000_000000_0000_0_0;
        inject(4, flit);
        for (i = 0; i < 60 && got[0] == 0; i = i + 1) @(posedge clk);
        if (got[0] == 1 && got_data[0] == flit)
            $display("PASS: node0 收到 (TSV UP, cyc=%0d)", cycle_cnt);
        else $display("FAIL: TSV got=%0d data=%h", got[0], got_data[0]);

        $display("=== TB3: 域隔离 sensitive->VC1 ===");
        flit = 20'b11_000001_000001_0001_1_1;
        inject(0, flit);
        for (i = 0; i < 60 && got[7] < 2; i = i + 1) @(posedge clk);
        if (got[7] == 2 && got_data[7] == flit && dom_viol[0] == 0)
            $display("PASS: sensitive flit 经 VC1 交付, 无违例 (cyc=%0d)", cycle_cnt);
        else $display("FAIL: got[7]=%0d data=%h viol=%b", got[7], got_data[7], dom_viol[0]);

        $display("=== TB4: 域违例检测 (domain=1 但 vc=0) ===");
        flit = 20'b11_000001_000001_0001_1_0;   // domain=1, vc=0 -> 违例
        // 手动注入 (与 inject 任务等效, 但每周期 dump)
        @(posedge clk);
        inj_data[0] = flit;
        inj_val[0] = 1;
        for (i = 0; i < 25 && dom_viol[0][0] == 0; i = i + 1) begin
            $display("  cyc=%0d val=%b rdy=%b viol=%b flit=%h", cycle_cnt, inj_val[0], inj_rdy[0], dom_viol[0], inj_data[0]);
            @(posedge clk);
        end
        inj_val[0] = 0;
        if (dom_viol[0][0] == 1'b1) $display("PASS: 域违例已标记 dom_viol[0]=%b (cyc=%0d)", dom_viol[0], cycle_cnt);
        else $display("FAIL: 未检测到违例 (%b) - 注入节点0 flag", dom_viol[0]);

        $display("=== TB5: 对角转置突发 (8 节点同时注入) ===");
        // 排空网络: TB4 残留 flit (目标 node7) 交付完毕后网络为空, 固定 30 周期
        repeat (30) @(posedge clk);
        for (i = 0; i < N; i = i + 1) got[i] = 0;
        for (i = 0; i < N; i = i + 1) begin
            mx = (X-1) - (i % 2);
            my = (Y-1) - ((i/2) % 2);
            mz = (Z-1) - (i/4);
            flit = {2'b11, mx[5:0], my[5:0], mz[3:0], 2'b00};
            inject(i, flit);
        end
        total = 0;
        for (i = 0; i < 200 && total < 8; i = i + 1) begin
            @(posedge clk);
            total = 0;
            for (j = 0; j < N; j = j + 1) total = total + got[j];
            if (i < 40) $display("  TB5 cyc=%0d got=[%0d %0d %0d %0d %0d %0d %0d %0d]", cycle_cnt,
                got[0], got[1], got[2], got[3], got[4], got[5], got[6], got[7]);
        end
        ok = 1;
        for (i = 0; i < N; i = i + 1) begin
            mx = (X-1) - (i % 2);
            my = (Y-1) - ((i/2) % 2);
            mz = (Z-1) - (i/4);
            j = mx + 2*my + 4*mz;
            if (got[j] != 1) begin
                $display("FAIL: node%0d 未收到镜像 flit (got=%0d)", j, got[j]);
                ok = 0;
            end
        end
        if (ok) $display("PASS: 8/8 镜像交付完成 (cyc=%0d)", cycle_cnt);

        $display("=== 汇总 ===");
        $display("dom_viol flags: %b %b %b %b %b %b %b %b", dom_viol[0], dom_viol[1], dom_viol[2], dom_viol[3], dom_viol[4], dom_viol[5], dom_viol[6], dom_viol[7]);
        $display("ALL TESTS DONE");
        $finish;
    end
endmodule
