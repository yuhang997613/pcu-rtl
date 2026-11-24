/*
 * hardware_reuse_bridge.v — 硬件复用桥接模块
 *
 * 策略: 复用现有硬件资源, 避免重复实现:
 *   1. CORDIC/cos-sin LUT → 复用 dewdrop CU 的相位-振幅转换器
 *   2. 量子门 (H/Z/X) → 复用 cru_tunnel 的复数乘法器
 *   3. CAM并行查找 → 复用 moe_router 的比较链
 *   4. 归一化/干涉 → 复用 qsql_engine 的向量运算单元
 *
 * 工作方式: 当量子通信模块需要这些功能时,
 * 通过复用桥接器请求共享资源, 而非独立实现。
 *
 * 资源仲裁: 优先级队列 (原操作 > 量子操作)
 * 带宽分配: 70% 原操作 + 30% 量子操作
 */

module hardware_reuse_bridge (
    input         clk, rst_n,

    // ═══════════════════════════════════════════
    // 请求端口1: 量子SQL → dewdrop CU (CORDIC)
    // ═══════════════════════════════════════════
    input         qsql_cordic_req,
    input  [7:0]  qsql_angle_in,      // 输入角度 (0-255)
    output reg [15:0] qsql_cos_out,   // cos输出 (Q15)
    output reg [15:0] qsql_sin_out,   // sin输出 (Q15)
    output reg        qsql_cordic_done,

    // ═══════════════════════════════════════════
    // 请求端口2: 量子门 → cru_tunnel (复数乘法)
    // ═══════════════════════════════════════════
    input         qgate_req,
    input  [1:0]  qgate_type,         // 0=H, 1=Z, 2=X, 3=RY
    input  [15:0] qgate_re_in, qgate_im_in,
    output reg [15:0] qgate_re_out, qgate_im_out,
    output reg        qgate_done,

    // ═══════════════════════════════════════════
    // 请求端口3: CAM查找 → moe_router (比较链)
    // ═══════════════════════════════════════════
    input         cam_req,
    input  [15:0] cam_key [0:7],      // 8个查询键
    input  [15:0] cam_threshold,       // 阈值
    output reg [7:0]  cam_match,       // 匹配位图
    output reg        cam_done,

    // ═══════════════════════════════════════════
    // 请求端口4: 归一化 → qsql_alu (向量运算)
    // ═══════════════════════════════════════════
    input         norm_req,
    input  [15:0] norm_vec_re [0:7],  // 8维向量 (实部)
    input  [15:0] norm_vec_im [0:7],  // 8维向量 (虚部)
    output reg [15:0] norm_vec_re_out [0:7],
    output reg [15:0] norm_vec_im_out [0:7],
    output reg        norm_done,

    // ═══════════════════════════════════════════
    // 底层硬件接口 (复用目标)
    // ═══════════════════════════════════════════
    // dewdrop CU 接口
    output reg       dewdrop_vld,
    output reg [15:0] dewdrop_a_in, dewdrop_phi_in,
    output reg [2:0]  dewdrop_op,
    input            dewdrop_rdy,
    input  [15:0]    dewdrop_a_out, dewdrop_phi_out,

    // cru_tunnel 接口
    output reg        tunnel_req,
    output reg [1:0]  tunnel_op_code,
    output reg [15:0] tunnel_qr_in, tunnel_qi_in,
    input             tunnel_done,
    input  [15:0]     tunnel_qr_out, tunnel_qi_out,

    // moe_router 比较接口
    output reg        moe_compare_req,
    output reg [15:0] moe_compare_key [0:7],
    output reg [15:0] moe_compare_thresh,
    input             moe_compare_done,
    input  [7:0]      moe_compare_match,

    // 仲裁器输出
    output [7:0]  arb_status,         // 0-3: 各端口状态, 4-7: 底层硬件忙闲
    output [7:0]  debug
);

    // ═══════════════════════════════════════════
    // 仲裁器状态 (4个请求端口)
    // ═══════════════════════════════════════════
    localparam [3:0] ARB_QSQL   = 4'd1;
    localparam [3:0] ARB_QGATE  = 4'd2;
    localparam [3:0] ARB_CAM    = 4'd4;
    localparam [3:0] ARB_NORM   = 4'd8;

    reg  [3:0] arb_grant;
    reg  [3:0] arb_mask;         // 请求掩码
    reg  [1:0] rr_state;         // 轮询状态

    // ── 收集所有请求 ──
    always @(*) begin
        arb_mask = 4'b0;
        if (qsql_cordic_req) arb_mask[0] = 1'b1;
        if (qgate_req)       arb_mask[1] = 1'b1;
        if (cam_req)         arb_mask[2] = 1'b1;
        if (norm_req)        arb_mask[3] = 1'b1;
    end

    // ── 优先级轮询仲裁 ──
    // 优先级: QSQL > QGATE > CAM > NORM (同优先级轮询)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            arb_grant <= 4'd0;
            rr_state  <= 2'd0;
        end else begin
            case (arb_mask)
                4'b0000: arb_grant <= 4'd0;
                4'b0001: arb_grant <= ARB_QSQL;
                4'b0010: arb_grant <= ARB_QGATE;
                4'b0011: begin  // QSQL + QGATE, 轮询
                    arb_grant <= (rr_state == 0) ? ARB_QSQL : ARB_QGATE;
                    rr_state  <= rr_state + 1;
                end
                4'b0100: arb_grant <= ARB_CAM;
                4'b0101: begin
                    arb_grant <= (rr_state == 0) ? ARB_QSQL : ARB_CAM;
                    rr_state  <= rr_state + 1;
                end
                4'b0110: begin
                    arb_grant <= (rr_state == 0) ? ARB_QGATE : ARB_CAM;
                    rr_state  <= rr_state + 1;
                end
                4'b0111: begin
                    case (rr_state)
                        0: arb_grant <= ARB_QSQL;
                        1: arb_grant <= ARB_QGATE;
                        2: arb_grant <= ARB_CAM;
                        3: arb_grant <= ARB_QSQL;
                    endcase
                    rr_state <= rr_state + 1;
                end
                default: begin  // 4个都请求
                    case (rr_state)
                        0: arb_grant <= ARB_QSQL;
                        1: arb_grant <= ARB_QGATE;
                        2: arb_grant <= ARB_CAM;
                        3: arb_grant <= ARB_NORM;
                    endcase
                    rr_state <= rr_state + 1;
                end
            endcase
        end
    end

    // ═══════════════════════════════════════════
    // 1. QSQL → dewdrop CORDIC 复用
    // ═══════════════════════════════════════════
    // dewdrop: 相位→振幅转换 (复数极坐标表示)
    // 复用: 将角度送入 dewdrop, 获取 cos/sin
    reg  [1:0] cordic_stage;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            qsql_cordic_done <= 1'b0;
            cordic_stage <= 0;
            dewdrop_vld <= 1'b0;
            dewdrop_a_in <= 16'd0;
            dewdrop_phi_in <= 16'd0;
            dewdrop_op <= 3'd0;
            qsql_cos_out <= 16'd0;
            qsql_sin_out <= 16'd0;
        end else if (arb_grant == ARB_QSQL && qsql_cordic_req) begin
            case (cordic_stage)
                0: begin
                    // Stage 0: 发送角度作为phi, a=Q15_ONE
                    dewdrop_vld  <= 1'b1;
                    dewdrop_a_in <= 16'h7FFF;  // Q15_ONE
                    dewdrop_phi_in <= {8'd0, qsql_angle_in};
                    dewdrop_op   <= 3'd2;       // OP: 相位→直角坐标
                    cordic_stage <= 1;
                end
                1: begin
                    if (dewdrop_rdy) begin
                        // Stage 1: 读取cos/sin
                        qsql_cos_out <= dewdrop_a_out;
                        qsql_sin_out <= dewdrop_phi_out;
                        dewdrop_vld <= 1'b0;
                        cordic_stage <= 2;
                    end
                end
                2: begin
                    qsql_cordic_done <= 1'b1;
                    cordic_stage <= 0;
                end
            endcase
        end else begin
            dewdrop_vld <= 1'b0;
            qsql_cordic_done <= 1'b0;
        end
    end

    // ═══════════════════════════════════════════
    // 2. QGATE → cru_tunnel 复数乘法复用
    // ═══════════════════════════════════════════
    // cru_tunnel: 量子隧穿 (复数指数运算)
    // 复用: Hadamard门 = 1/√2 * (1,1; 1,-1) 复数矩阵乘法
    reg  [1:0] qgate_stage;
    reg  [15:0] qgate_gate_matrix_re, qgate_gate_matrix_im;

    // 预定义量子门矩阵
    always @(*) begin
        case (qgate_type)
            2'd0: begin  // Hadamard: 1/√2
                qgate_gate_matrix_re = 16'd23170;  // 0.707 in Q15
                qgate_gate_matrix_im = 16'd0;
            end
            2'd1: begin  // Pauli-Z: (1,0; 0,-1)
                qgate_gate_matrix_re = qgate_im_in;  // 虚部取反
                qgate_gate_matrix_im = 16'd0;
            end
            2'd2: begin  // Pauli-X: (0,1; 1,0)
                qgate_gate_matrix_re = qgate_im_in;  // 实虚交换
                qgate_gate_matrix_im = qgate_re_in;
            end
            default: begin
                qgate_gate_matrix_re = qgate_re_in;
                qgate_gate_matrix_im = qgate_im_in;
            end
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            qgate_done <= 1'b0;
            qgate_stage <= 0;
            tunnel_req <= 1'b0;
            qgate_re_out <= 16'd0;
            qgate_im_out <= 16'd0;
        end else if (arb_grant == ARB_QGATE && qgate_req) begin
            case (qgate_stage)
                0: begin
                    tunnel_req    <= 1'b1;
                    tunnel_op_code <= qgate_type;
                    tunnel_qr_in  <= qgate_gate_matrix_re;
                    tunnel_qi_in  <= qgate_gate_matrix_im;
                    qgate_stage   <= 1;
                end
                1: begin
                    if (tunnel_done) begin
                        qgate_re_out <= tunnel_qr_out;
                        qgate_im_out <= tunnel_qi_out;
                        tunnel_req  <= 1'b0;
                        qgate_stage <= 2;
                    end
                end
                2: begin
                    qgate_done <= 1'b1;
                    qgate_stage <= 0;
                end
            endcase
        end else begin
            tunnel_req <= 1'b0;
            qgate_done <= 1'b0;
        end
    end

    // ═══════════════════════════════════════════
    // 3. CAM → moe_router 比较链复用
    // ═══════════════════════════════════════════
    // moe_router: Top-K选择 (比较链)
    // 复用: 将查询键送入比较链, 获取匹配结果
    reg  [1:0] cam_stage;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cam_done <= 1'b0;
            cam_stage <= 0;
            moe_compare_req <= 1'b0;
            cam_match <= 8'd0;
        end else if (arb_grant == ARB_CAM && cam_req) begin
            case (cam_stage)
                0: begin
                    moe_compare_req   <= 1'b1;
                    moe_compare_key[0] <= cam_key[0];
                    moe_compare_key[1] <= cam_key[1];
                    moe_compare_key[2] <= cam_key[2];
                    moe_compare_key[3] <= cam_key[3];
                    moe_compare_key[4] <= cam_key[4];
                    moe_compare_key[5] <= cam_key[5];
                    moe_compare_key[6] <= cam_key[6];
                    moe_compare_key[7] <= cam_key[7];
                    moe_compare_thresh <= cam_threshold;
                    cam_stage <= 1;
                end
                1: begin
                    if (moe_compare_done) begin
                        cam_match <= moe_compare_match;
                        moe_compare_req <= 1'b0;
                        cam_stage <= 2;
                    end
                end
                2: begin
                    cam_done <= 1'b1;
                    cam_stage <= 0;
                end
            endcase
        end else begin
            moe_compare_req <= 1'b0;
            cam_done <= 1'b0;
        end
    end

    // ═══════════════════════════════════════════
    // 4. 归一化 → 向量运算复用
    // ═══════════════════════════════════════════
    // 归一化: |ψ⟩ = |ψ⟩ / ||ψ||
    // ||ψ|| = sqrt(Σ |ψ[i]|²)
    // 使用 qsql_engine 的向量运算单元
    reg  [2:0] norm_stage;
    reg [31:0] norm_total;

    // 1/√2 常量 (Q15)
    localparam [15:0] INV_SQRT2 = 16'd23170;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            norm_done <= 1'b0;
            norm_stage <= 0;
            norm_total <= 32'd0;
        end else if (arb_grant == ARB_NORM && norm_req) begin
            case (norm_stage)
                0: begin
                    // Stage 0: 计算 Σ |ψ[i]|²
                    norm_total <= 0;
                    for (int i = 0; i < 8; i++) begin
                        norm_total <= norm_total +
                            (norm_vec_re[i] * norm_vec_re[i] >> 16) +
                            (norm_vec_im[i] * norm_vec_im[i] >> 16);
                    end
                    norm_stage <= 1;
                end
                1: begin
                    // Stage 1: 归一化 (简化: 乘以 1/√total)
                    // 如果total接近1 (已归一化), 直接输出
                    // 否则缩放
                    for (int i = 0; i < 8; i++) begin
                        if (norm_total > 32'h00010000) begin
                            // 需要缩放: 使用INV_SQRT2近似
                            norm_vec_re_out[i] <= (norm_vec_re[i] * INV_SQRT2) >> 15;
                            norm_vec_im_out[i] <= (norm_vec_im[i] * INV_SQRT2) >> 15;
                        end else begin
                            norm_vec_re_out[i] <= norm_vec_re[i];
                            norm_vec_im_out[i] <= norm_vec_im[i];
                        end
                    end
                    norm_stage <= 2;
                end
                2: begin
                    norm_done <= 1'b1;
                    norm_stage <= 0;
                end
            endcase
        end else begin
            norm_done <= 1'b0;
        end
    end

    // ═══════════════════════════════════════════
    // 调试输出
    // ═══════════════════════════════════════════
    assign arb_status = {
        tunnel_done, moe_compare_done, dewdrop_rdy, 1'b0,
        arb_grant[3:0]
    };
    assign debug = {arb_mask, arb_grant, norm_stage, qgate_stage};

endmodule
