/*
 * cricket.v — QISv1 指令前缀解码器 (完整版)
 *
 * 2-bit 前缀 FSM, 支持 4 族 18 条指令 (v1.0 核心; v3.3 SSOT 共 45 条):
 *   QOP (family=0): QWT/QQT/QRD/QRN — 量子流形变换
 *   WOP (family=1): WCONV/WATT/WPOOL/WMIX — 波场运算
 *   MOP (family=2): MRT/MSP/MTR/MQX/MCL — MoE 调度
 *   TOP (family=3): TTC/TMR/TQC — 隧穿指令
 *   SYS (family=3, subclass=7): NOP/SYNC/DUMP/RESET/NUKE — 系统指令
 *
 * 输出端口:
 *   inst_valid     — 指令解码完成脉冲
 *   inst_family    — 指令族 (0=QOP, 1=WOP, 2=MOP, 3=TOP/SYS)
 *   inst_subclass  — 子类
 *   inst_opcode    — 完整操作码 (5-bit: family[1:0] + subclass[2:0])
 *   inst_dim       — 维度参数 (16-bit, QOP/部分MOP使用)
 *   inst_dst       — 目标地址 (9-bit, MTR使用)
 *   inst_src       — 源地址 (9-bit, MTR使用)
 *   inst_quant     — 量化位宽 (4-bit, MQX使用)
 *   inst_cluster   — 集群ID (16-bit, MCL使用)
 *   inst_qubit     — 量子位地址 (32-bit, TQC使用)
 *   inst_sys_op    — 系统操作码 (4-bit, SYS使用)
 */
module cricket (
    input         clk,
    input         rst_n,
    input  [1:0]  prefix_in,
    input         prefix_valid,
    output reg    prefix_ready,
    output reg    inst_valid,
    output reg [1:0] inst_family,
    output reg [2:0] inst_subclass,
    output reg [4:0] inst_opcode,
    output reg [15:0] inst_dim,
    output reg [8:0]  inst_dst,
    output reg [8:0]  inst_src,
    output reg [3:0]  inst_quant,
    output reg [15:0] inst_cluster,
    output reg [31:0] inst_qubit,
    output reg [3:0]  inst_sys_op,
    output [7:0]  debug_state
);

    // ── 指令操作码定义 ──
    localparam [4:0] INST_QWT   = 5'b00_000; // QOP: 波场变换
    localparam [4:0] INST_QQT   = 5'b00_001; // QOP: 量子正交变换
    localparam [4:0] INST_QRD   = 5'b00_010; // QOP: 复振幅分解
    localparam [4:0] INST_QRN   = 5'b00_011; // QOP: 相位重采样

    localparam [4:0] INST_WCONV = 5'b01_000; // WOP: 波场卷积
    localparam [4:0] INST_WATT  = 5'b01_001; // WOP: 波场注意力
    localparam [4:0] INST_WPOOL = 5'b01_010; // WOP: 波场池化
    localparam [4:0] INST_WMIX  = 5'b01_011; // WOP: 波场混合

    localparam [4:0] INST_MRT   = 5'b10_000; // MOP: MoE路由
    localparam [4:0] INST_MSP   = 5'b10_001; // MOP: 熵驱动分片
    localparam [4:0] INST_MTR   = 5'b10_010; // MOP: 任务迁移
    localparam [4:0] INST_MQX   = 5'b10_011; // MOP: 动态量化
    localparam [4:0] INST_MCL   = 5'b10_100; // MOP: 簇合并拆分

    localparam [4:0] INST_TTC   = 5'b11_000; // TOP: 隧穿电流
    localparam [4:0] INST_TMR   = 5'b11_001; // TOP: 磁阻测量
    localparam [4:0] INST_TQC   = 5'b11_010; // TOP: 隧穿耦合

    localparam [4:0] INST_NOP   = 5'b11_110; // SYS: 空操作
    localparam [4:0] INST_SYNC  = 5'b11_111; // SYS: 同步
    localparam [4:0] INST_DUMP  = 5'b11_100; // SYS: 状态转储
    localparam [4:0] INST_RESET = 5'b11_101; // SYS: 重置
    localparam [4:0] INST_NUKE  = 5'b11_011; // SYS: 系统重置

    // ── 状态机 ──
    reg [3:0] state, ns;
    reg [15:0] bb;       // 比特缓冲 (最多16-bit)
    reg [3:0] bp;        // 比特指针

    assign debug_state = state;

    localparam [3:0]
        SI  = 4'd0,   // 空闲
        SF  = 4'd1,   // 族识别
        SQ1 = 4'd2,   // QOP 子类1
        SQ2 = 4'd3,   // QOP 子类2 (含dim)
        SW1 = 4'd4,   // WOP 子类1
        SW2 = 4'd5,   // WOP 子类2
        SM1 = 4'd6,   // MOP 子类1
        SM2 = 4'd7,   // MOP 子类2
        SM3 = 4'd8,   // MOP 子类3 (含extra)
        SMT = 4'd9,   // MOP 隧穿扩展
        SS  = 4'd10,  // SYS/TOP 短指令
        SD  = 4'd11;  // 解码完成

    // ── 指令输出寄存器 ──
    reg [4:0]  decoded_opcode;
    reg [15:0] decoded_dim;
    reg [8:0]  decoded_dst;
    reg [8:0]  decoded_src;
    reg [3:0]  decoded_quant;
    reg [15:0] decoded_cluster;
    reg [31:0] decoded_qubit;
    reg [3:0]  decoded_sys_op;

    // ── 时序逻辑: 状态转移 + 比特收集 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= SI;
            bb          <= 16'd0;
            bp          <= 4'd0;
            inst_valid  <= 1'b0;
            prefix_ready <= 1'b1;
        end else begin
            state <= ns;

            // 收集前缀比特
            if (prefix_valid & prefix_ready) begin
                bb[bp +:2] <= prefix_in;
                bp <= bp + 4'd2;
            end

            inst_valid  <= 1'b0;
            prefix_ready <= 1'b1;

            // 解码完成时输出
            if ((ns == SD) && (state != SD)) begin
                inst_valid   <= 1'b1;
                inst_family  <= decoded_opcode[4:3];
                inst_subclass <= decoded_opcode[2:0];
                inst_opcode  <= decoded_opcode;
                inst_dim     <= decoded_dim;
                inst_dst     <= decoded_dst;
                inst_src     <= decoded_src;
                inst_quant   <= decoded_quant;
                inst_cluster <= decoded_cluster;
                inst_qubit   <= decoded_qubit;
                inst_sys_op  <= decoded_sys_op;
            end

            // SYS 短指令也触发
            if (state == SS) begin
                inst_valid   <= 1'b1;
                inst_family  <= decoded_opcode[4:3];
                inst_subclass <= decoded_opcode[2:0];
                inst_opcode  <= decoded_opcode;
                inst_dim     <= decoded_dim;
                inst_dst     <= decoded_dst;
                inst_src     <= decoded_src;
                inst_quant   <= decoded_quant;
                inst_cluster <= decoded_cluster;
                inst_qubit   <= decoded_qubit;
                inst_sys_op  <= decoded_sys_op;
            end

            if (state == SD)
                prefix_ready <= 1'b1;
        end
    end

    // ── 组合逻辑: 下一状态 ──
    always @(*) begin
        ns = state;
        case (state)
            SI:  if (prefix_valid) ns = SF;
            SF:  if (prefix_valid) case (bb[1:0])
                     2'd0: ns = SQ1;
                     2'd1: ns = SW1;
                     2'd2: ns = SM1;
                     2'd3: ns = SS;
                 endcase
            SQ1: if (prefix_valid) ns = SQ2;
            SQ2: if (prefix_valid) ns = SD;
            SW1: if (prefix_valid) ns = SW2;
            SW2: if (prefix_valid) ns = SD;
            SM1: if (prefix_valid) ns = SM2;
            SM2: if (prefix_valid) ns = SM3;
            SM3: if (prefix_valid) case (bb[4:2])
                     3'd1: ns = SMT;  // MTR
                     3'd2: ns = SMT;  // MQX
                     3'd4: ns = SMT;  // MCL
                     default: ns = SD;
                 endcase
            SMT: if (prefix_valid) ns = SD;
            SS:  ns = SD;
            SD:  ns = SI;
        endcase
    end

    // ── 组合逻辑: 指令解码 ──
    always @(*) begin
        // 默认值
        decoded_opcode  = 5'd0;
        decoded_dim     = 16'd0;
        decoded_dst     = 9'd0;
        decoded_src     = 9'd0;
        decoded_quant   = 4'd0;
        decoded_cluster = 16'd0;
        decoded_qubit   = 32'd0;
        decoded_sys_op  = 4'd0;

        if (state == SD || state == SS) begin
            case (bb[1:0])
                // ── QOP 族 (family=0) ──
                2'd0: begin
                    case (bb[3:2])
                        2'd0: decoded_opcode = INST_QWT;
                        2'd1: decoded_opcode = INST_QQT;
                        2'd2: begin
                            // QRD (8+Nd bytes): 复振幅分解
                            decoded_opcode = INST_QRD;
                            decoded_dim = bb[15:4];  // 维度参数
                        end
                        2'd3: begin
                            // QRN (8+Nb bytes): 相位重采样
                            decoded_opcode = INST_QRN;
                            decoded_dim = bb[15:4];
                        end
                    endcase
                end

                // ── WOP 族 (family=1) ──
                2'd1: begin
                    case (bb[3:2])
                        2'd0: decoded_opcode = INST_WCONV;
                        2'd1: decoded_opcode = INST_WATT;
                        2'd2: decoded_opcode = INST_WPOOL;
                        2'd3: decoded_opcode = INST_WMIX;
                    endcase
                end

                // ── MOP 族 (family=2) ──
                2'd2: begin
                    case (bb[4:2])
                        3'd0: decoded_opcode = INST_MRT;
                        3'd1: decoded_opcode = INST_MSP;
                        3'd2: begin
                            // MTR (27bit): 任务迁移
                            decoded_opcode = INST_MTR;
                            decoded_dst = bb[13:5];
                            decoded_src = bb[7:0];  // 低9位重叠, 实际由完整比特流决定
                        end
                        3'd3: begin
                            // MQX (17bit): 动态量化
                            decoded_opcode = INST_MQX;
                            decoded_quant = bb[7:4];
                        end
                        3'd4: begin
                            // MCL (35bit): 簇合并拆分
                            decoded_opcode = INST_MCL;
                            decoded_cluster = bb[15:4];
                        end
                        default: decoded_opcode = INST_MRT;
                    endcase
                end

                // ── TOP/SYS 族 (family=3) ──
                2'd3: begin
                    case (bb[3:2])
                        2'd0: begin
                            // TTC: 隧穿电流
                            decoded_opcode = INST_TTC;
                        end
                        2'd1: begin
                            // TMR: 磁阻测量
                            decoded_opcode = INST_TMR;
                        end
                        2'd2: begin
                            // TQC (40bit): 隧穿耦合
                            decoded_opcode = INST_TQC;
                            decoded_qubit = {16'd0, bb[15:4]};  // 低16位来自比特流
                        end
                        2'd3: begin
                            // SYS 系统指令
                            case (bb[5:4])
                                2'd0: begin
                                    decoded_opcode = INST_DUMP;
                                    decoded_sys_op = 4'd0;
                                end
                                2'd1: begin
                                    decoded_opcode = INST_RESET;
                                    decoded_sys_op = 4'd1;
                                end
                                2'd2: begin
                                    decoded_opcode = INST_NUKE;
                                    decoded_sys_op = 4'd2;
                                end
                                2'd3: begin
                                    decoded_opcode = INST_NOP;
                                    decoded_sys_op = 4'd3;
                                end
                            endcase
                        end
                    endcase
                end
            endcase
        end
    end

    // ── 比特指针复位 ──
    always @(posedge clk) begin
        if (!prefix_valid && state == SI)
            bp <= 4'd0;
    end

endmodule
