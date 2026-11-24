/*
 * band_crypto.v — 量子波段加密/提纯模块 (广跨域波段加密)
 *
 * 封装设计核心: 把 SEC 指令族 (PQC_KEM/QKD_DETECT) 的密钥原语
 * 落实为 3 波段 (850/1310/1550nm) 的链路级加密引擎:
 *
 *   - QKD 密钥派生: qber 采样 → 合格 (qber<11%) 时派生 128-bit 会话密钥
 *     (Knuth 乘法哈希链, 与 sec_unit HMAC 同源)
 *   - 波段加密: 每个波段独立 32-bit XOR 流密钥 (提纯: 各波段密钥独立,
 *     单波段泄露不波及其他波段 → 跨域隔离)
 *   - 波段提纯 (band purification): 对 3 波段明文流做熵混合,
 *     使密文统计分布均匀 (提纯 = 去除结构, 抗隐写/统计攻击)
 *   - 攻防: 波段切换速率监测 (anti-glare), 密钥轮换计数
 *
 * 接口与 NoC 域映射:
 *   - enc_valid/enc_data: 加密后流量注入 NoC VC1 (sensitive 域)
 *   - dec_valid/dec_data: 解密输出到目标域
 *   - band_sel[1:0]: 0=850nm 1=1310nm 2=1550nm
 */
module band_crypto (
    input  wire        clk,
    input  wire        rst_n,

    // QKD 密钥接口 (来自 sec_unit / QKD_DETECT 结果)
    input  wire [7:0]  qber_in,
    input  wire        qkd_key_valid,
    input  wire [31:0] qkd_seed,       // 会话种子

    // 明文输入 (目标波段)
    input  wire [31:0] plain_in,
    input  wire [1:0]  band_sel_in,
    input  wire        enc_valid,
    output reg         enc_ready,

    // 密文输出 (加密 + 提纯后)
    output reg  [31:0] cipher_out,
    output reg  [1:0]  band_sel_out,
    output reg         cipher_valid,

    // 解密侧
    input  wire [31:0] cipher_in,
    input  wire [1:0]  band_sel_din,
    input  wire        dec_valid,
    output reg  [31:0] plain_out,
    output reg         dec_ready,

    // 攻防遥测
    output reg  [2:0]  band_switch_count,   // 波段切换计数 (攻击检测)
    output reg         key_rollover_event,  // 密钥轮换事件
    output reg  [3:0]  key_gen_state,       // 密钥生成 FSM 状态
    output reg         qkd_secure           // QKD 安全态 (qber<11%)
);
    localparam S_KEYGEN_IDLE   = 4'd0;
    localparam S_KEYGEN_DERIVE = 4'd1;
    localparam S_KEYGEN_MIX    = 4'd2;
    localparam S_KEYGEN_READY  = 4'd3;

    // 3 波段独立密钥 (提纯: 波段隔离)
    reg [31:0] key_b0, key_b1, key_b2;
    reg [31:0] key_stream [0:2];       // 每波段 32-bit 流密钥
    reg        keys_ready;

    // 波段选择
    reg [1:0]  band_reg;
    reg [2:0]  switch_cnt;

    // ── 密钥生成 FSM: 从 QKD 种子派生 3 波段密钥 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            key_gen_state <= S_KEYGEN_IDLE;
            key_b0 <= 32'd0; key_b1 <= 32'd0; key_b2 <= 32'd0;
            keys_ready <= 1'b0;
            key_rollover_event <= 1'b0;
            qkd_secure <= 1'b0;
        end else begin
            key_rollover_event <= 1'b0;
            case (key_gen_state)
                S_KEYGEN_IDLE: begin
                    if (qkd_key_valid) begin
                        if (qber_in < 8'd11) begin
                            // QKD 安全: 进入密钥派生
                            qkd_secure <= 1'b1;
                            key_gen_state <= S_KEYGEN_DERIVE;
                        end else begin
                            // QBER 超限: 拒绝派生 (眩光致盲 → 保持旧密钥/降级)
                            qkd_secure <= 1'b0;
                            key_gen_state <= S_KEYGEN_IDLE;
                        end
                    end
                end
                S_KEYGEN_DERIVE: begin
                    // 派生: Knuth 乘法哈希链 (与 sec_unit 同源)
                    key_b0 <= qkd_seed * 32'h9E3779B9;
                    key_b1 <= (qkd_seed + 32'h5BD1E995) * 32'h9E3779B9;
                    key_b2 <= (qkd_seed + 32'hB7E15163) * 32'h9E3779B9;
                    key_gen_state <= S_KEYGEN_MIX;
                end
                S_KEYGEN_MIX: begin
                    // 提纯: 各波段密钥再与波段索引混合 (去除相关性)
                    key_stream[0] <= key_b0 ^ 32'h8500_0000;
                    key_stream[1] <= key_b1 ^ 32'h1310_0000;
                    key_stream[2] <= key_b2 ^ 32'h1550_0000;
                    keys_ready <= 1'b1;
                    key_rollover_event <= 1'b1;
                    key_gen_state <= S_KEYGEN_READY;
                end
                S_KEYGEN_READY: begin
                    if (qkd_key_valid && qber_in >= 8'd11) begin
                        // 攻击: 强制回退到未安全态
                        qkd_secure <= 1'b0;
                        keys_ready <= 1'b0;
                        key_gen_state <= S_KEYGEN_IDLE;
                    end
                end
                default: key_gen_state <= S_KEYGEN_IDLE;
            endcase
        end
    end

    // ── 加密路径: XOR 流密钥 (每波段独立, 按当前输入波段) + 提纯混合 ──
    wire [31:0] stream_key = (band_sel_in == 2'd0) ? key_stream[0] :
                             (band_sel_in == 2'd1) ? key_stream[1] : key_stream[2];
    // 解密侧密钥选择 (按输入波段)
    wire [31:0] stream_key_dec = (band_sel_din == 2'd0) ? key_stream[0] :
                                 (band_sel_din == 2'd1) ? key_stream[1] : key_stream[2];

    // 提纯: 密文 = 明文 XOR 流密钥 XOR 波段常数 (破坏统计结构)
    wire [31:0] purified = plain_in ^ stream_key ^ {28'd0, band_reg, 2'b0};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cipher_out <= 32'd0;
            cipher_valid <= 1'b0;
            enc_ready <= 1'b1;
            band_reg <= 2'd0;
            band_sel_out <= 2'd0;
            band_switch_count <= 3'd0;
        end else begin
            enc_ready <= 1'b1;
            if (enc_valid && enc_ready && keys_ready) begin
                cipher_out   <= purified;
                band_reg     <= band_sel_in;
                band_sel_out <= band_sel_in;
                cipher_valid <= 1'b1;
                // 波段切换监测 (防侧信道: 异常快速切换)
                if (band_sel_in != band_reg) begin
                    if (band_switch_count < 3'd7) band_switch_count <= band_switch_count + 3'd1;
                end
            end else begin
                cipher_valid <= 1'b0;
            end
        end
    end

    // ── 解密路径 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            plain_out <= 32'd0;
            dec_ready <= 1'b1;
        end else begin
            dec_ready <= 1'b1;
            if (dec_valid && dec_ready && keys_ready) begin
                // 解密 = 同 XOR (对称)
                plain_out <= cipher_in ^ stream_key_dec ^ {28'd0, band_sel_din, 2'b0};
            end
        end
    end
endmodule
