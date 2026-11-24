`timescale 1ns/1ps
// cru_tunnel.v — TTC/TMR/TQC 三指令复合隧道层 (Verilog-2001)
// M理论核心: 跨膜势垒穿透 T = exp(-2κd)
// 3级流水线: 势垒查表 → 隧穿计算 → 输出归一化
module cru_tunnel (
    input clk, rst_n,
    input op_valid,
    input [1:0] op_code,
    input [15:0] q_in_re, q_in_im,
    output reg [15:0] q_out_re, q_out_im,
    output reg done,
    input  [7:0] barrier_h,
    input  [7:0] barrier_w,
    output reg [7:0] tunnel_current,
    output reg [2:0] precision,
    output reg [7:0] debug
);
    reg [15:0] qr, qi;
    reg [7:0] T;                  // transmission probability (0-255)
    reg [1:0] op;
    reg [2:0] pipeline;
    reg [15:0] acc_re, acc_im;
    reg [31:0] phase_acc;

    // ── Stage 0: 指令锁存 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            qr <= 0; qi <= 0; op <= 0;
            pipeline <= 0; done <= 0;
            acc_re <= 0; acc_im <= 0; phase_acc <= 0;
            tunnel_current <= 0; precision <= 3'd4; debug <= 0;
            done <= 0;
        end else begin
            done <= 0;
            case (pipeline)
                0: begin
                    if (op_valid) begin
                        qr <= q_in_re; qi <= q_in_im;
                        op <= op_code;
                        pipeline <= 1;
                        debug <= 2;
                    end
                end
                // ── Stage 1: 势垒查表 → T(transmission) ──
                1: begin
                    case ({barrier_h[7:5], barrier_w[7:5]})
                        6'd0:  T <= 8'd200;  // 低势垒, 高透射
                        6'd1:  T <= 8'd180;
                        6'd2:  T <= 8'd155;
                        6'd3:  T <= 8'd128;
                        6'd4:  T <= 8'd100;
                        6'd5:  T <= 8'd75;
                        6'd6:  T <= 8'd50;
                        6'd7:  T <= 8'd30;
                        6'd8:  T <= 8'd16;
                        6'd9:  T <= 8'd8;    // 高势垒, 低透射
                        6'd10: T <= 8'd4;
                        6'd11: T <= 8'd2;
                        6'd12: T <= 8'd1;
                        default: T <= 8'd128;
                    endcase
                    // 精度映射: 低T→高精度 / 高T→低精度
                    if (T <= 8'd4)       precision <= 3'd6;
                    else if (T <= 8'd16) precision <= 3'd5;
                    else if (T <= 8'd75) precision <= 3'd4;
                    else if (T <= 8'd155) precision <= 3'd3;
                    else                 precision <= 3'd2;
                    pipeline <= 2;
                    debug <= 4;
                end
                // ── Stage 2: 隧穿计算 (3路并行) ──
                2: begin
                    case (op)
                        // TTC: 量子态 → 隧穿电流/电压双向转换
                        2'd0: begin
                            // |psi| → I_tunnel = I_0 * |beta|^2 * T
                            acc_re <= (qr * qr + qi * qi) >> 8;
                            // phase → V_classical = V_ref * |alpha|^2 * T
                            acc_im <= (16'h7FFF - ((qr * qr + qi * qi) >> 8));
                            tunnel_current <= (T * qr[15:8]) >> 4;
                        end
                        // TMR: 隧道电流读取 → 恢复量子态
                        2'd1: begin
                            // I_tunnel → |psi| recovery
                            acc_re <= (qr * T) >> 6;
                            acc_im <= (qi * T) >> 6;
                            tunnel_current <= T;
                        end
                        // TQC: 双量子比特隧穿耦合
                        2'd2: begin
                            // 耦合相位 = arctan(im/re) * T
                            acc_re <= (qr * qi) >> 7;
                            acc_im <= ((qr * qr) >> 8) - ((qi * qi) >> 8);
                            phase_acc <= (qr * 16'd181) >> 7;
                            tunnel_current <= (T * qi[15:8]) >> 4;
                        end
                        default: begin
                            acc_re <= qr; acc_im <= qi;
                        end
                    endcase
                    pipeline <= 3;
                    debug <= 6;
                end
                // ── Stage 3: 输出归一化 ──
                3: begin
                    case (op)
                        2'd0: begin
                            q_out_re <= {8'd0, T};
                            q_out_im <= acc_re[15:0];
                        end
                        2'd1: begin
                            q_out_re <= acc_re[15:0];
                            q_out_im <= acc_im[15:0];
                        end
                        2'd2: begin
                            q_out_re <= acc_re[15:0];
                            q_out_im <= phase_acc[15:0];
                        end
                        default: begin
                            q_out_re <= acc_re[15:0];
                            q_out_im <= acc_im[15:0];
                        end
                    endcase
                    done <= 1;
                    pipeline <= 0;
                    debug <= 7;
                end
            endcase
        end
    end
endmodule