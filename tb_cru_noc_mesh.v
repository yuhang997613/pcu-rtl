/*
 * tb_cru_noc_mesh.v -- 2x2 Mesh NoC 多跳路由验证平台
 * XY确定性路由: 先X后Y
 * M1本地环回, M2单跳X, M3单跳Y, M4双跳XY, M5反向双跳
 *
 * 用法:
 *   iverilog -g2012 -o tb_cru_noc_mesh.out cru_noc.v tb_cru_noc_mesh.v
 *   vvp tb_cru_noc_mesh.out
 */

`timescale 1ns / 1ps

module tb_cru_noc_mesh;

    reg clk, rst_n;

    localparam PORT_LOCAL = 3'd0;
    localparam PORT_NORTH = 3'd1;
    localparam PORT_SOUTH = 3'd2;
    localparam PORT_EAST  = 3'd3;
    localparam PORT_WEST  = 3'd4;
    localparam FLIT_HEADTAIL = 2'b11;

    reg  [4:0]  nx00, ny00, nx10, ny10, nx01, ny01, nx11, ny11;

    reg  [15:0] flit_in00 [0:4];
    reg  [15:0] flit_in10 [0:4];
    reg  [15:0] flit_in01 [0:4];
    reg  [15:0] flit_in11 [0:4];

    reg  [4:0]  fv00, fv10, fv01, fv11;
    wire [4:0]  fr00, fr10, fr01, fr11;

    wire [15:0] flit_out00 [0:4];
    wire [15:0] flit_out10 [0:4];
    wire [15:0] flit_out01 [0:4];
    wire [15:0] flit_out11 [0:4];

    wire [4:0]  fov00, fov10, fov01, fov11;
    reg  [4:0]  for00, for10, for01, for11;

    cru_noc u00 (.clk(clk), .rst_n(rst_n), .node_x(nx00), .node_y(ny00),
        .flit_in(flit_in00), .flit_valid(fv00), .flit_ready(fr00),
        .flit_out(flit_out00), .flit_out_valid(fov00), .flit_out_ready(for00),
        .arbitration_winner(), .conflict_detected(), .last_route_port(), .last_route_valid(), .debug());
    cru_noc u10 (.clk(clk), .rst_n(rst_n), .node_x(nx10), .node_y(ny10),
        .flit_in(flit_in10), .flit_valid(fv10), .flit_ready(fr10),
        .flit_out(flit_out10), .flit_out_valid(fov10), .flit_out_ready(for10),
        .arbitration_winner(), .conflict_detected(), .last_route_port(), .last_route_valid(), .debug());
    cru_noc u01 (.clk(clk), .rst_n(rst_n), .node_x(nx01), .node_y(ny01),
        .flit_in(flit_in01), .flit_valid(fv01), .flit_ready(fr01),
        .flit_out(flit_out01), .flit_out_valid(fov01), .flit_out_ready(for01),
        .arbitration_winner(), .conflict_detected(), .last_route_port(), .last_route_valid(), .debug());
    cru_noc u11 (.clk(clk), .rst_n(rst_n), .node_x(nx11), .node_y(ny11),
        .flit_in(flit_in11), .flit_valid(fv11), .flit_ready(fr11),
        .flit_out(flit_out11), .flit_out_valid(fov11), .flit_out_ready(for11),
        .arbitration_winner(), .conflict_detected(), .last_route_port(), .last_route_valid(), .debug());

    always #5 clk = ~clk;

    function [15:0] make_flit;
        input [5:0] dest_x;
        input [5:0] dest_y;
        begin
            make_flit = {FLIT_HEADTAIL, dest_x, dest_y, 2'b00};
        end
    endfunction

    always @(*) begin
        flit_in00[1] = 16'd0; fv00[1] = 1'b0;
        flit_in00[2] = 16'd0; fv00[2] = 1'b0;
        flit_in00[3] = 16'd0; fv00[3] = 1'b0;
        flit_in00[4] = 16'd0; fv00[4] = 1'b0;

        flit_in10[1] = 16'd0; fv10[1] = 1'b0;
        flit_in10[2] = 16'd0; fv10[2] = 1'b0;
        flit_in10[3] = 16'd0; fv10[3] = 1'b0;
        flit_in10[4] = 16'd0; fv10[4] = 1'b0;

        flit_in01[1] = 16'd0; fv01[1] = 1'b0;
        flit_in01[2] = 16'd0; fv01[2] = 1'b0;
        flit_in01[3] = 16'd0; fv01[3] = 1'b0;
        flit_in01[4] = 16'd0; fv01[4] = 1'b0;

        flit_in11[1] = 16'd0; fv11[1] = 1'b0;
        flit_in11[2] = 16'd0; fv11[2] = 1'b0;
        flit_in11[3] = 16'd0; fv11[3] = 1'b0;
        flit_in11[4] = 16'd0; fv11[4] = 1'b0;

        for00 = 5'b11111; for10 = 5'b11111;
        for01 = 5'b11111; for11 = 5'b11111;

        flit_in00[3] = flit_out10[4]; fv00[3] = fov10[4];
        flit_in10[4] = flit_out00[3]; fv10[4] = fov00[3];

        flit_in01[3] = flit_out11[4]; fv01[3] = fov11[4];
        flit_in11[4] = flit_out01[3]; fv11[4] = fov01[3];

        flit_in00[2] = flit_out01[1]; fv00[2] = fov01[1];
        flit_in01[1] = flit_out00[2]; fv01[1] = fov00[2];

        flit_in10[2] = flit_out11[1]; fv10[2] = fov11[1];
        flit_in11[1] = flit_out10[2]; fv11[1] = fov10[2];
    end

    integer pass_cnt, fail_cnt;

    initial begin
        clk = 0; rst_n = 0;
        pass_cnt = 0; fail_cnt = 0;

        nx00 = 5'd0; ny00 = 5'd0;
        nx10 = 5'd1; ny10 = 5'd0;
        nx01 = 5'd0; ny01 = 5'd1;
        nx11 = 5'd1; ny11 = 5'd1;

        flit_in00[0] = 16'd0; flit_in10[0] = 16'd0;
        flit_in01[0] = 16'd0; flit_in11[0] = 16'd0;
        fv00 = 5'd0; fv10 = 5'd0; fv01 = 5'd0; fv11 = 5'd0;

        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        $display("");
        $display("========================================");
        $display("  tb_cru_noc_mesh: 2x2 Mesh NoC 多跳路由");
        $display("  XY路由 + 2虚通道 + Credit流控");
        $display("========================================");

        // ═══════════════════════════════════════════════════════
        // M1: 本地环回 (0,0)->(0,0) 0跳
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f, fout;
            reg ok;
            integer t;

            $display("");
            $display("=== M1: (0,0)->(0,0) 0-hop ===");

            f = make_flit(6'd0, 6'd0);
            while (!fr00[0]) @(posedge clk);
            flit_in00[0] = f; fv00[0] = 1'b1;
            @(posedge clk);
            fv00[0] = 1'b0;
            @(posedge clk);

            ok = 0; fout = 16'd0; t = 100;
            while (t > 0 && !fov00[0]) begin @(posedge clk); t = t - 1; end
            if (fov00[0]) begin fout = flit_out00[0]; ok = 1; @(posedge clk); end

            if (ok) begin
                $display("  [PASS] M1: local loopback flit=0x%04X", fout);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M1: timeout");
                fail_cnt = fail_cnt + 1;
            end
            repeat (10) @(posedge clk);
        end

        // ═══════════════════════════════════════════════════════
        // M2: 单跳东向 (0,0)->(1,0) 1跳 X-hop
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f, fout;
            reg ok;
            integer t;

            $display("");
            $display("=== M2: (0,0)->(1,0) 1-hop X ===");

            f = make_flit(6'd1, 6'd0);
            while (!fr00[0]) @(posedge clk);
            flit_in00[0] = f; fv00[0] = 1'b1;
            @(posedge clk);
            fv00[0] = 1'b0;
            @(posedge clk);

            ok = 0; fout = 16'd0; t = 100;
            while (t > 0 && !fov10[0]) begin @(posedge clk); t = t - 1; end
            if (fov10[0]) begin fout = flit_out10[0]; ok = 1; @(posedge clk); end

            if (ok) begin
                $display("  [PASS] M2: X-hop (0,0)->(1,0) flit=0x%04X", fout);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M2: timeout");
                fail_cnt = fail_cnt + 1;
            end
            repeat (10) @(posedge clk);
        end

        // ═══════════════════════════════════════════════════════
        // M3: 单跳南向 (0,0)->(0,1) 1跳 Y-hop
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f, fout;
            reg ok;
            integer t;

            $display("");
            $display("=== M3: (0,0)->(0,1) 1-hop Y ===");

            f = make_flit(6'd0, 6'd1);
            while (!fr00[0]) @(posedge clk);
            flit_in00[0] = f; fv00[0] = 1'b1;
            @(posedge clk);
            fv00[0] = 1'b0;
            @(posedge clk);

            ok = 0; fout = 16'd0; t = 100;
            while (t > 0 && !fov01[0]) begin @(posedge clk); t = t - 1; end
            if (fov01[0]) begin fout = flit_out01[0]; ok = 1; @(posedge clk); end

            if (ok) begin
                $display("  [PASS] M3: Y-hop (0,0)->(0,1) flit=0x%04X", fout);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M3: timeout");
                fail_cnt = fail_cnt + 1;
            end
            repeat (10) @(posedge clk);
        end

        // ═══════════════════════════════════════════════════════
        // M4: 双跳对角 (0,0)->(1,1) 2跳 XY-hop
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f, fout;
            reg ok;
            integer t;

            $display("");
            $display("=== M4: (0,0)->(1,1) 2-hop XY ===");

            f = make_flit(6'd1, 6'd1);
            while (!fr00[0]) @(posedge clk);
            flit_in00[0] = f; fv00[0] = 1'b1;
            @(posedge clk);
            fv00[0] = 1'b0;
            @(posedge clk);

            ok = 0; fout = 16'd0; t = 100;
            while (t > 0 && !fov11[0]) begin @(posedge clk); t = t - 1; end
            if (fov11[0]) begin fout = flit_out11[0]; ok = 1; @(posedge clk); end

            if (ok) begin
                $display("  [PASS] M4: XY-hop (0,0)->(1,1) flit=0x%04X", fout);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M4: timeout");
                fail_cnt = fail_cnt + 1;
            end
            repeat (10) @(posedge clk);
        end

        // ═══════════════════════════════════════════════════════
        // M5: 反向双跳 (1,1)->(0,0) 2跳 reverse
        // ═══════════════════════════════════════════════════════
        begin
            reg [15:0] f, fout;
            reg ok;
            integer t;

            $display("");
            $display("=== M5: (1,1)->(0,0) 2-hop reverse ===");

            f = make_flit(6'd0, 6'd0);
            while (!fr11[0]) @(posedge clk);
            flit_in11[0] = f; fv11[0] = 1'b1;
            @(posedge clk);
            fv11[0] = 1'b0;
            @(posedge clk);

            ok = 0; fout = 16'd0; t = 100;
            while (t > 0 && !fov00[0]) begin @(posedge clk); t = t - 1; end
            if (fov00[0]) begin fout = flit_out00[0]; ok = 1; @(posedge clk); end

            if (ok) begin
                $display("  [PASS] M5: reverse (1,1)->(0,0) flit=0x%04X", fout);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  [FAIL] M5: timeout");
                fail_cnt = fail_cnt + 1;
            end
            repeat (10) @(posedge clk);
        end

        $display("");
        $display("========================================");
        $display("  2x2 Mesh NoC: PASS=%0d FAIL=%0d", pass_cnt, fail_cnt);
        if (fail_cnt == 0)
            $display("  [FINAL: PASS] 2x2 Mesh多跳路由验证通过!");
        else
            $display("  [FINAL: FAIL] %0d 项失败!", fail_cnt);
        $display("========================================");

        $finish;
    end

endmodule