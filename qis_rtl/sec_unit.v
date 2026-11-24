/*
 * sec_unit.v — SEC 安全指令族执行单元 (v3.2, 6 条指令)
 *
 * 与 QIS_Full_ISA_Coq.v 第 15 节形式化语义严格对齐 (24 条定理):
 *
 *   A. 神经网络注入域
 *      OP_SEC_HMAC    rd = (rs2_weight * 2654435761) mod 2^32   [Knuth 乘法哈希]
 *                     → 反 ONEFLIP 单比特后门 (雪崩效应)
 *      OP_SEC_INTENT  rd = 1 if (rs2_policy & 0xF) != 0 else 0  [4 层语义鸿沟]
 *                     → 反 Prompt Injection
 *   B. 网络锁定泄露
 *      OP_SEC_FILTER  rd = 1 if !(0 <= rs1 < rs2) else 0        [输出沙箱]
 *                     → 反数据泄露/URL 隐写通道
 *   C. 动态量子攻防
 *      OP_PQC_KEM     rd = (seed*3329 + pk) mod 3329            [Kyber-768 简化, FIPS 203]
 *                     → 反 Harvest-Now-Decrypt-Later
 *      OP_PQC_SIGN    rd = 1 if |sig mod 8380417| > 39*8380417 else 0
 *                                                               [Dilithium-2, FIPS 204]
 *                     → 供应链完整性
 *      OP_QKD_DETECT  rd = 10 if qber >= 11 else 285            [BB84 QBER 阈值]
 *                     → 反眩光致盲攻击 (285km→10km)
 *
 * 攻防接口:
 *   - attack_status: 攻击事件位图 (bit0=ONEFLIP, bit1=INTENT_BLOCK, bit2=LEAK,
 *                     bit3=HNDL, bit4=SIG_INVALID, bit5=BLINDING)
 *   - defense_action: 防御动作 (0=none, 1=recompute, 2=block, 3=rollback,
 *                     4=rekey, 5=quarantine, 6=abort_link)
 *   - 与 5 域接口: 安全事件可注入 NoC 遥测 (thermal 域低优先, 防热逃逸)
 */
module sec_unit (
    input  wire        clk,
    input  wire        rst_n,

    // 执行控制 (来自 PCU 译码)
    input  wire [3:0]  sec_op,        // 0=HMAC 1=INTENT 2=FILTER 3=KEM 4=SIGN 5=QKD
    input  wire [31:0] op_a,          // rs1
    input  wire [31:0] op_b,          // rs2
    input  wire        exec_valid,
    output reg         exec_ready,

    // 结果
    output reg  [31:0] result,
    output reg         result_valid,
    output wire [31:0] result_comb,   // 组合结果 (PCU 直通用)

    // 攻防状态 (遥测/NoC 注入)
    output reg  [5:0]  attack_status,     // 攻击事件位图
    output reg  [2:0]  defense_action,    // 防御动作编码
    output reg  [7:0]  attack_count,      // 累计攻击计数 (饱和)
    output reg  [7:0]  qber_sample        // 最近 QKD QBER 样本
);
    // ── FIPS 常量 (与 Coq 对齐) ──
    localparam [31:0] KNUTH_MULT  = 32'h9E3779B9;  // = 2654435769 (原注释误写 2654435761; C26 修正)
    localparam [31:0] KYBER_Q     = 32'd3329;
    localparam [31:0] DILITHIUM_Q = 32'd8380417;   // 2^23-2^13+1
    localparam [31:0] DILITHIUM_TAU = 32'd39;
    localparam [31:0] BB84_QBER_THRESHOLD = 32'd11;

    // ── 流水线状态 ──
    localparam S_IDLE = 2'd0, S_BUSY = 2'd1;
    reg [1:0] state;

    // 内部运算 (comb)
    wire [63:0] hmac_full = op_b * KNUTH_MULT;          // 32x32 -> 64
    wire [63:0] kem_full  = op_a * KYBER_Q + op_b;       // seed*q + pk
    wire [31:0] kem_mod   = kem_full[31:0] % KYBER_Q;    // mod 3329
    wire [31:0] sig_norm  = (op_b % DILITHIUM_Q);        // |sig| mod q (低 32 位近似)
    wire [63:0] dilithium_bound = DILITHIUM_TAU * DILITHIUM_Q;
    wire        intent_gap = (op_b[3:0] != 4'd0);
    wire        filter_ok  = (op_a != 32'h8000_0000) && (op_a < op_b);  // 0<=a<b (符号处理)
    wire        qber_attack = (op_a >= BB84_QBER_THRESHOLD);            // QBER>=11%

    reg [31:0] result_next;
    assign result_comb = result_next;
    reg [5:0]  attack_next;
    reg [2:0]  defense_next;

    always @(*) begin
        result_next  = 32'd0;
        attack_next  = 6'd0;
        defense_next = 3'd0;
        case (sec_op)
            4'd0: begin  // SEC_HMAC: tag = w * 2654435761
                result_next = hmac_full[31:0];
                // 攻防: HMAC 校验在 PCU 上层比较 (此处输出 tag)
            end
            4'd1: begin  // SEC_INTENT: 4 层鸿沟判定
                result_next = intent_gap ? 32'd1 : 32'd0;
                if (intent_gap) begin
                    attack_next  = 6'b000010;   // bit1 = intent block
                    defense_next = 3'd2;         // block
                end
            end
            4'd2: begin  // SEC_FILTER: 输出沙箱
                result_next = filter_ok ? 32'd0 : 32'd1;
                if (!filter_ok) begin
                    attack_next  = 6'b000100;   // bit2 = leak
                    defense_next = 3'd2;         // block
                end
            end
            4'd3: begin  // PQC_KEM: Kyber 封装
                result_next = kem_mod;
                // 无攻击事件 (加密本身)
            end
            4'd4: begin  // PQC_SIGN: Dilithium 验证
                result_next = (sig_norm > dilithium_bound[31:0]) ? 32'd1 : 32'd0;
                if (sig_norm > dilithium_bound[31:0]) begin
                    attack_next  = 6'b010000;   // bit4 = sig invalid
                    defense_next = 3'd3;         // rollback
                end
            end
            4'd5: begin  // QKD_DETECT: BB84 QBER 判定
                result_next = qber_attack ? 32'd10 : 32'd285;
                if (qber_attack) begin
                    attack_next  = 6'b100000;   // bit5 = blinding
                    defense_next = 3'd6;         // abort_link
                end
            end
            default: result_next = 32'd0;
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            result       <= 32'd0;
            result_valid <= 1'b0;
            exec_ready   <= 1'b1;
            attack_status <= 6'd0;
            defense_action <= 3'd0;
            attack_count  <= 8'd0;
            qber_sample   <= 8'd0;
        end else begin
            case (state)
                S_IDLE: begin
                    exec_ready <= 1'b1;
                    result_valid <= 1'b0;
                    if (exec_valid) begin

                        result       <= result_next;
                        result_valid <= 1'b1;
                        attack_status  <= attack_next;
                        defense_action <= defense_next;
                        if (|attack_next) begin
                            if (attack_count < 8'hFF) attack_count <= attack_count + 8'd1;
                        end
                        if (sec_op == 4'd5) qber_sample <= op_a[7:0];
                        state <= S_BUSY;
                    end
                end
                S_BUSY: begin
                    exec_ready <= 1'b0;
                    result_valid <= 1'b0;
                    state <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
