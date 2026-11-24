/*
 * tb_cru_noc_3d_soc.v — 系统级 kernel 流量验证 (2x2x2 3D NoC + kernel 域绑定)
 *
 * kernel 域映射 (KERNEL_DOMAINS 硬件化):
 *   QFT(0)/MoE(1) -> sensitive (domain=1, VC1)   [photonic/EM 偏置]
 *   WATT(2)/Gate(3) -> classical (domain=0, VC0)
 *
 * 测试:
 *   S1: 跨层 kernel 流量 (QFT node0->node7, WATT node7->node0, 含 2 次 TSV)
 *   S2: 同层 kernel 流量 (MoE node3->node4 纯垂直, Gate node4->node3 纯垂直)
 *   S3: 域绑定正确性: 交付 flit 的 domain 位与 kernel 表一致, 无违例标志
 *   S4: 交付计数聚合
 */
`timescale 1ns/1ps
module tb_cru_noc_3d_soc;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    reg  [159:0] inj_flit_packed;
    reg  [7:0]   inj_valid;
    wire [7:0]   inj_ready;
    reg  [23:0]  kernel_id_packed;
    wire [159:0] del_flit_packed;
    wire [7:0]   del_valid;
    reg  [7:0]   del_ready;
    wire [55:0]  domain_viol_all;
    wire [7:0]   conflict_all;
    wire [511:0] delivered_count_packed;
    wire [7:0]   soc_status;

    cru_noc_3d_soc_top u_soc (
        .clk(clk), .rst_n(rst_n),
        .inj_flit_packed(inj_flit_packed), .inj_valid(inj_valid), .inj_ready(inj_ready),
        .kernel_id_packed(kernel_id_packed),
        .del_flit_packed(del_flit_packed), .del_valid(del_valid), .del_ready(del_ready),
        .domain_viol_all(domain_viol_all), .conflict_all(conflict_all),
        .delivered_count_packed(delivered_count_packed), .soc_status(soc_status)
    );

    // 解码
    function [19:0] inj_f; input integer k; inj_f = inj_flit_packed[k*20 +: 20]; endfunction
    function [19:0] del_f; input integer k; del_f = del_flit_packed[k*20 +: 20]; endfunction
    function [63:0] dcnt; input integer k; dcnt = delivered_count_packed[k*64 +: 64]; endfunction

    integer got[0:7];
    reg [19:0] got_data[0:7];
    integer cycle_cnt;
    always @(posedge clk) begin
        if (rst_n) begin
            cycle_cnt = cycle_cnt + 1;
            for (integer k = 0; k < 8; k = k + 1) begin
                if (del_valid[k] && del_ready[k]) begin
                    got[k] = got[k] + 1;
                    got_data[k] = del_f(k);
                end
            end
        end
    end

    task inject;
        input integer node;
        input [19:0] flit;
        begin
            @(posedge clk);
            inj_flit_packed[node*20 +: 20] = flit;
            inj_valid[node] = 1'b1;
            while (!inj_ready[node]) @(posedge clk);
            @(posedge clk);
            inj_valid[node] = 1'b0;
        end
    endtask

    integer i, j, total, ok;
    reg [19:0] flit;
    reg [5:0] dx, dy; reg [3:0] dz;
    initial begin
        for (i = 0; i < 8; i = i + 1) begin
            got[i] = 0; got_data[i] = 0; inj_valid[i] = 0;
        end
        inj_flit_packed = 0;
        kernel_id_packed = 0;
        del_ready = 8'hFF;
        cycle_cnt = 0;
        repeat (4) @(posedge clk);
        rst_n = 1;
        repeat (4) @(posedge clk);

        // ---- kernel 配置: node0=QFT(0), node1=MoE(1), node2=WATT(2), node3=Gate(3),
        //      node4=QFT, node5=MoE, node6=WATT, node7=Gate ----
        for (i = 0; i < 8; i = i + 1) kernel_id_packed[i*3 +: 3] = i[2:0] % 4;

        $display("=== S1: 跨层 kernel 流量 (QFT node0->node7, WATT node7->node0) ===");
        // node0 (0,0,0) -> node7 (1,1,1): 3 跳含 2 次水平 + 1 TSV; QFT -> sensitive VC1
        flit = 20'b11_000001_000001_0001_00;
        inject(0, flit);
        // node7 (1,1,1) -> node0 (0,0,0): 反向 3 跳; WATT -> classical VC0
        flit = 20'b11_000000_000000_0000_00;
        inject(7, flit);
        for (i = 0; i < 80 && (got[7] < 1 || got[0] < 1); i = i + 1) @(posedge clk);
        if (got[7] >= 1 && got[0] >= 1)
            $display("PASS: 跨层双向交付 (cyc=%0d) viol=%h", cycle_cnt, domain_viol_all);
        else $display("FAIL: got7=%0d got0=%0d", got[7], got[0]);

        $display("=== S2: 跨象限 kernel 流量 (Gate node3->node4, QFT node4->node3) ===");
        // node3 (1,1,0) -> node4 (0,0,1): 3 跳 (含 1 TSV); node3=Gate -> classical VC0
        flit = 20'b11_000000_000000_0001_00;
        inject(3, flit);
        // node4 (0,0,1) -> node3 (1,1,0): 反向; node4=QFT -> sensitive VC1
        flit = 20'b11_000001_000001_0000_00;
        inject(4, flit);
        for (i = 0; i < 80 && (got[4] < 1 || got[3] < 1); i = i + 1) @(posedge clk);
        if (got[4] >= 1 && got[3] >= 1)
            $display("PASS: 垂直双向交付 (cyc=%0d)", cycle_cnt);
        else $display("FAIL: got4=%0d got3=%0d", got[4], got[3]);

        $display("=== S3: 域绑定一致性 ===");
        // 交付 flit 的 domain 位 = kernel 表绑定:
        //   node7 收到 QFT flit -> domain=1; node0 收到 WATT flit -> domain=0
        ok = 1;
        if (got_data[7][1] != 1'b1) begin $display("FAIL: QFT flit 交付 domain 位=%b (期望 1)", got_data[7][1]); ok = 0; end
        if (got_data[0][1] != 1'b0) begin $display("FAIL: WATT flit 交付 domain 位=%b (期望 0)", got_data[0][1]); ok = 0; end
        if (got_data[4][1] != 1'b0) begin $display("FAIL: Gate flit 交付 domain 位=%b (期望 0)", got_data[4][1]); ok = 0; end
        if (got_data[3][1] != 1'b1) begin $display("FAIL: QFT flit 交付 domain 位=%b (期望 1)", got_data[3][1]); ok = 0; end
        if (domain_viol_all != 0) begin $display("FAIL: 违例标志非零 %h", domain_viol_all); ok = 0; end
        if (ok) $display("PASS: 4/4 kernel 域绑定一致, 0 违例");

        $display("=== S4: 交付计数聚合 ===");
        // 有流量的节点 (0,7,3,4) 各 1 次; 无流量节点 (1,2,5,6) 为 0
        ok = 1;
        for (i = 0; i < 8; i = i + 1) begin
            if ((i == 0 || i == 7 || i == 3 || i == 4)) begin
                if (dcnt(i) != 1) begin $display("FAIL: node%0d delivered=%0d (期望 1)", i, dcnt(i)); ok = 0; end
            end else begin
                if (dcnt(i) != 0) begin $display("FAIL: node%0d delivered=%0d (期望 0)", i, dcnt(i)); ok = 0; end
            end
        end
        if (ok) $display("PASS: 交付计数正确 (4 有流量节点 x 1, 4 空闲节点 x 0)");
        $display("soc_status=%b", soc_status);
        $display("ALL SOC TESTS DONE");
        $finish;
    end
endmodule
