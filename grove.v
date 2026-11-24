/* Weave PCU Array — 大规模同构阵列
 * 参数化: N 个 PCU, 每个含 4 CU + MoE 门控核心
 * generate ×N, 可综合
 *
 * 修复: debug 位宽从 gi (1-bit) 改为 gi*32+:32 (32-bit)
 */
module grove #(parameter N = 16) (
    input clk, rst_n,
    input  [N*8-1:0] qis_stream,  // N × 4 CU × 2bit = N*8bit
    input  [15:0] eeg_adc,
    output [N*32-1:0] debug
);
    genvar gi;
    generate for (gi=0; gi<N; gi=gi+1) begin : pcu
        wire [31:0] p0, p1; wire qtm_done;
        qtm_core u_qtm(.clk(clk), .rst_n(rst_n),
            .start(1'b1), .n_steps(8'd64),
            .moe_gate_sel0(4'd1), .moe_gate_sel1(4'd1),
            .moe_cell_map0(6'd0), .moe_cell_map1(6'd0),
            .moe_phi_out0(p0), .moe_phi_out1(p1),
            .done(qtm_done), .debug());
        // 修复: 32-bit 对齐赋值
        assign debug[gi*32 +: 32] = p0;
    end endgenerate
endmodule
