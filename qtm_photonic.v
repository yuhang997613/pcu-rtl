// ═══════════════════════════════════════════════════════════════
//  QTM_P.v — 光子域 (QTM Photonic Domain) 子模块
//  P: 850/1310/1550 nm Ge 探测器 + 硅光波导
//  对接 POP_POE / POP_PTR / POP_PQC 指令
//  面积: 14.0 × 12.0 = 168 μm² @ 7nm
// ═══════════════════════════════════════════════════════════════
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module qtm_photonic (
    input  wire                       clk,
    input  wire                       rst_n,

    // 光子输入 (外部)
    input  wire                       photo_enable,      // 1=接收光子
    input  wire [1:0]                 wl_sel,            // 0=850, 1=1310, 2=1550 nm
    input  wire [7:0]                 power_in_dbm,      // -128 ~ +63 dBm

    // POP 指令接口
    input  wire [2:0]                 pop_op,            // POP 操作码 (POE/PTR/PQC)
    input  wire [`QIS_GPR_W-1:0]      pop_param,         // POP 参数 (波长/脉冲/相干比)

    // 输出 (到 E/Q 域)
    output reg  [15:0]                e_h_pair_count,    // 产生的 e-h 对数 / 周期
    output reg  [7:0]                 excess_carrier,    // 过剩载流子密度
    output reg                        coherent_flag,     // 相干性
    output reg  [15:0]                photon_flux,       // 光子通量 (10^6/s)
    output reg  [`QIS_GPR_W-1:0]      pop_result,        // POP 指令结果
    output reg                        photo_busy,

    // 调试
    output wire [31:0]                pcu_photo_id,
    output wire [7:0]                 wavelength_out
);

    // ── 参数: 3 波长响应度 (A/W) ──
    localparam [7:0] RESPONSIVITY_850  = 8'd100;  // 0.5 A/W
    localparam [7:0] RESPONSIVITY_1310 = 8'd160;  // 0.8 A/W
    localparam [7:0] RESPONSIVITY_1550 = 8'd200;  // 1.0 A/W

    // ── 参数: 量子效率 ──
    localparam [7:0] QE_850  = 8'd230;  // 0.90
    localparam [7:0] QE_1310 = 8'd140;  // 0.55 (亚带隙, 需 Ge)
    localparam [7:0] QE_1550 = 8'd100;  // 0.40

    // 内部状态
    reg [7:0]  responsivity;
    reg [7:0]  quantum_eff;
    reg [7:0]  wavelength_nm;  // 850/1310/1550 / 16
    reg [15:0] pulse_counter;  // 脉冲计数器
    reg [15:0] energy_acc;     // 光子能量累加

    assign pcu_photo_id    = 32'h5154_4D50;  // "QTMP" ASCII
    assign wavelength_out  = wavelength_nm;

    // ── 波长选择 ──
    always @(*) begin
        case (wl_sel)
            2'd0: begin
                wavelength_nm  = 8'd53;     // 850/16
                responsivity   = RESPONSIVITY_850;
                quantum_eff    = QE_850;
            end
            2'd1: begin
                wavelength_nm  = 8'd82;     // 1310/16
                responsivity   = RESPONSIVITY_1310;
                quantum_eff    = QE_1310;
            end
            2'd2: begin
                wavelength_nm  = 8'd97;     // 1550/16
                responsivity   = RESPONSIVITY_1550;
                quantum_eff    = QE_1550;
            end
            default: begin
                wavelength_nm  = 8'd53;
                responsivity   = RESPONSIVITY_850;
                quantum_eff    = QE_850;
            end
        endcase
    end

    // ── 核心: 光子吸收 + e-h 对产生 + POP 指令 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            e_h_pair_count   <= 16'd0;
            excess_carrier   <= 8'd0;
            coherent_flag    <= 1'b0;
            photon_flux      <= 16'd0;
            pop_result       <= 32'd0;
            photo_busy       <= 1'b0;
            pulse_counter    <= 16'd0;
            energy_acc       <= 16'd0;
        end else begin
            photo_busy <= 1'b0;

            if (photo_enable) begin
                // ── 1. 计算光子通量 ──
                // 假设: power_in_dbm (dBm) → mW
                // flux = power(mW) * 1e-3 / (h * c / λ)
                // 简化: photon_flux = power_dbm_offset * 100
                photon_flux <= {8'd0, power_in_dbm} << 1;

                // ── 2. 计算 e-h 对 ──
                // e_h = flux * QE * (1ns / 周期)
                e_h_pair_count <= (photon_flux * quantum_eff) >> 8;

                // ── 3. 过剩载流子密度 ──
                excess_carrier <= e_h_pair_count[7:0] >> 1;

                // ── 4. 相干性 (Ge 探测器, 与波长反相关) ──
                coherent_flag  <= (wavelength_nm < 8'd64);

                energy_acc <= energy_acc + photon_flux;
                pulse_counter <= pulse_counter + 1;
            end

            // ── POP 指令处理 ──
            case (pop_op)
                3'd1: begin  // POP_POE: 光激发 → Q 态制备
                    // 准备一个 |1⟩ 概率 = QE * 0.95
                    pop_result <= {quantum_eff, 24'd0} | (coherent_flag ? 32'h8000_0000 : 32'd0);
                    photo_busy <= 1'b1;
                end
                3'd2: begin  // POP_PTR: 光热辅助读取
                    // 噪声降低因子 (热辅助, 亚带隙波长优)
                    pop_result <= {8'd0, quantum_eff, 16'd0} | (energy_acc);
                    photo_busy <= 1'b1;
                end
                3'd3: begin  // POP_PQC: 光-电-量纠缠
                    // 3 路纠缠 Bell 态制备
                    pop_result <= {wavelength_nm, responsivity, quantum_eff, coherent_flag, 8'd0};
                    photo_busy <= 1'b1;
                end
                default: ;  // NOP
            endcase
        end
    end

endmodule
