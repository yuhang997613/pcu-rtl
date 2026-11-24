// ═══════════════════════════════════════════════════════════════
//  testchip_pll.v — PLL 占位 (Black Box)
//
//  输入: 50 MHz 外部时钟
//  输出: 1 GHz testchip 时钟 (非 5 GHz production)
//
//  此模块为 black box, 实际 tapeout 时替换为 TSMC N7 PLL IP
//  (如 TSMC N7 PLL4D / PLL6D 系列, 占面积 ~4500 μm²)
//
//  synthesis black_box
// ═══════════════════════════════════════════════════════════════

`timescale 1ns/1ps
`include "testchip_pkg.vh"

module testchip_pll (
    input  wire   ref_clk,      // 50 MHz 参考时钟
    input  wire   rst_n,        // PLL 复位
    output wire   clk_out,      // 1 GHz 输出时钟
    output wire   locked        // PLL 锁定指示 (高有效)
);

    // ── Black box 占位 ──
    // synthesis black_box
    // 实际综合时此模块将被替换为 TSMC N7 PLL IP
    //
    // 时序模型:
    //   - 输入: 50 MHz (T=20ns)
    //   - 输出: 1 GHz (T=1ns)
    //   - 倍频比: 20x
    //   - 锁定时间: ~100 μs (typical)
    //   - jitter: < 1 ps RMS
    //   - 功耗: ~3 mW @ 1 GHz / 0.9V
    //   - 面积: 4500 μm² (含滤波电容)

    // 仿真占位: 简单分频 (实际为 IP, 不可综合)
`ifndef SYNTHESIS
    // 仿真模式: 用 50MHz 输入直接作为 1GHz (功能占位)
    // 真实 tapeout 替换为 PLL IP
    reg locked_r;
    initial begin
        locked_r = 1'b0;
        #1000 locked_r = 1'b1;  // 1 μs 后锁定
    end

    assign clk_out = ref_clk;
    assign locked  = locked_r;
`else
    // 综合模式: black box, 由 PDK IP 替换
    assign clk_out = ref_clk;
    assign locked  = 1'b1;
`endif

endmodule
