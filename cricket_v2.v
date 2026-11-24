/*
 * cricket_v2.v — QISv2 指令前缀解码器 (v2.2 MSB-first字节对齐修复版)
 * 
 * 字节喂入顺序: MSB-first ([7:6],[5:4],[3:2],[1:0])
 * byte_buf重建: {buf[idx*8+1:idx*8], buf[idx*8+3:idx*8+2], buf[idx*8+5:idx*8+4], prefix_in}
 *
 * 状态机时序修复:
 *   - WOP: 增加S_WOP_B2等待b1字节
 *   - SYS: 增加S_SYS_WAIT等待byte_buf[0]捕获完成
 *   - TOP: S_TOP_B0用buf[3:2]代替buf[5:4]提取subclass
 *   - MOP: S_MOP_EXL用byte_buf[0][5:3]代替buf[10:8]提取subclass
 *
 * QISv2 指令格式与字节长度:
 *   QOP: 4B = [b0] [dim_H] [dim_L] [pad]
 *     b0 = [family:2][subclass:2][quant:2][poff:2]
 *   WOP: 2B = [b0] [b1]
 *     b0 = [family:2][subclass:2][head:4]
 *     b1 = [tail:4][param:4]
 *   MOP0-3: 4B = [b0] [b1] [extra_H] [extra_L]
 *     b0 = [family:2][subclass:3][src_hi:3]
 *     b1 = [src_lo:3][dst:3][00]
 *   MOP4-6: 5B = [b0..b3] [kps]
 *   TOP0 (TTC): 1B = [b0]
 *     b0 = [family:2][subclass:2][dir:1][qubit:3]
 *   TOP1 (TMR): 4B = [b0] [addr_L] [dim_H] [dim_L]
 *     b0 = [family:2][subclass:2][addr_hi:4]
 *   TOP2 (TQC): 1B = [b0]
 *     b0 = [family:2][subclass:2][qubit:6]
 *   SYS:  1B = [b0]
 *     b0 = [family:2][subclass:2][sys_op:4]
 */

module cricket_v2 (
    input        clk,
    input        rst_n,
    input  [1:0] prefix_in,
    input        prefix_valid,
    output reg   prefix_ready,
    input        direct_inst_valid,
    input  [1:0] direct_inst_family,
    input  [2:0] direct_inst_subclass,
    input  [7:0] direct_inst_opA,
    input  [7:0] direct_inst_opB,
    input  [7:0] direct_inst_opC,
    output reg   inst_valid,
    output reg [1:0] inst_family,
    output reg [2:0] inst_subclass,
    output reg [7:0] inst_opA,
    output reg [7:0] inst_opB,
    output reg [7:0] inst_opC,
    output [7:0] debug_state
);

    localparam S_IDLE     = 4'd0;
    localparam S_FAMILY   = 4'd1;

    localparam S_QOP_B1   = 4'd2;
    localparam S_QOP_DIMH = 4'd3;
    localparam S_QOP_DIML = 4'd4;
    localparam S_QOP_READY= 4'd5;

    localparam S_WOP_B1   = 4'd6;
    localparam S_WOP_B2   = 4'd7;
    localparam S_WOP_READY= 4'd8;

    localparam S_MOP_B1   = 4'd9;
    localparam S_MOP_EXH  = 4'd10;
    localparam S_MOP_EXL  = 4'd11;
    localparam S_MOP_KPS  = 4'd12;
    localparam S_MOP_READY= 4'd13;

    localparam S_TOP_FAMILY = 4'd14;
    localparam S_TOP_B0   = 4'd15;
    localparam S_TOP_ADRH = 5'd16;
    localparam S_TOP_ADRL = 5'd17;
    localparam S_TOP_DIMH = 5'd18;
    localparam S_TOP_DIML = 5'd19;
    localparam S_TOP_READY= 5'd20;

    localparam S_SYS      = 5'd21;
    localparam S_SYS_WAIT  = 5'd22;

    reg [4:0]  state, next_state;
    reg [39:0] inst_buf;
    reg [5:0]  bit_ptr;
    reg [7:0]  byte_buf [0:4];
    reg [1:0]  direct_timer;

    assign debug_state = {3'd0, state};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_IDLE;
            inst_buf        <= 40'd0;
            bit_ptr    <= 6'd0;
            inst_valid <= 1'b0;
            prefix_ready <= 1'b1;
            direct_timer <= 2'd0;
        end else begin
            state <= next_state;

            if (direct_inst_valid && state == S_IDLE && direct_timer == 2'd0) begin
                direct_timer <= 2'd2;
                inst_valid <= 1'b1;
                prefix_ready <= 1'b0;
                inst_buf     <= 40'd0;
                bit_ptr <= 6'd0;
                $display("CRICKET_DBG: DIRECT mode fam=%0d sub=%0d opA=0x%02X opB=0x%02X cyc=%0t",
                         direct_inst_family, direct_inst_subclass,
                         direct_inst_opA, direct_inst_opB, $time);

            end else if (direct_timer == 2'd2) begin
                direct_timer <= 2'd1;
                inst_valid <= 1'b1;
                prefix_ready <= 1'b0;

            end else if (direct_timer == 2'd1) begin
                direct_timer <= 2'd0;
                inst_valid <= 1'b0;
                prefix_ready <= 1'b1;

            end else begin
                inst_valid <= 1'b0;

                if (next_state == S_IDLE && (state == S_QOP_READY || state == S_WOP_READY ||
                     state == S_MOP_READY || state == S_TOP_READY || state == S_SYS_WAIT)) begin
                    inst_buf     <= 40'd0;
                    bit_ptr <= 6'd0;
                end else if (prefix_valid && prefix_ready) begin
                    inst_buf[bit_ptr+1 -:2] <= prefix_in;
                    bit_ptr <= bit_ptr + 6'd2;
                end

                case (next_state)
                    S_QOP_READY, S_WOP_READY, S_MOP_READY,
                    S_TOP_READY, S_SYS_WAIT: begin
                        inst_valid <= 1'b1;
                        prefix_ready <= 1'b0;
                    end
                    S_IDLE: begin
                        if (state == S_QOP_READY || state == S_WOP_READY ||
                            state == S_MOP_READY || state == S_TOP_READY ||
                            state == S_SYS_WAIT) begin
                            inst_valid <= 1'b1;
                        end
                        prefix_ready <= 1'b1;
                    end
                    default: begin
                        prefix_ready <= 1'b1;
                    end
                endcase

                if (prefix_valid || state != S_IDLE) begin
                    $display("CRICKET_DBG: st=%0d nxt=%0d bp=%0d pv=%0d pr=%0d buf[1:0]=%0b cyc=%0t",
                             state, next_state, bit_ptr, prefix_valid, prefix_ready, inst_buf[1:0], $time);
                end
            end
        end
    end

    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i < 5; i = i + 1)
                byte_buf[i] <= 8'd0;
        end else if (next_state == S_IDLE) begin
            for (i = 0; i < 5; i = i + 1)
                byte_buf[i] <= 8'd0;
        end else if (prefix_valid && prefix_ready) begin
            if (bit_ptr[2:0] == 3'd6) begin
                byte_buf[bit_ptr[5:3]] <= {inst_buf[bit_ptr-3'd5 -:2], inst_buf[bit_ptr-3'd3 -:2], inst_buf[bit_ptr-3'd1 -:2], prefix_in};
            end
        end
    end

    always @(*) begin
        next_state = state;
        case (state)
            S_IDLE: if (prefix_valid) next_state = S_FAMILY;

            S_FAMILY: if (prefix_valid) begin
                case (inst_buf[1:0])
                    2'd0: next_state = S_QOP_B1;
                    2'd1: next_state = S_WOP_B1;
                    2'd2: next_state = S_MOP_B1;
                    2'd3: next_state = S_TOP_FAMILY;
                endcase
            end

            S_TOP_FAMILY: if (bit_ptr >= 4) begin
                if (inst_buf[3:2] == 2'd3)
                    next_state = S_SYS;
                else
                    next_state = S_TOP_B0;
            end

            S_QOP_B1:    if (bit_ptr >= 8)  next_state = S_QOP_DIMH;
            S_QOP_DIMH:  if (bit_ptr >= 16) next_state = S_QOP_DIML;
            S_QOP_DIML:  if (bit_ptr >= 32) next_state = S_QOP_READY;
            S_QOP_READY: next_state = S_IDLE;

            S_WOP_B1:    if (bit_ptr >= 8)  next_state = S_WOP_B2;
            S_WOP_B2:    if (bit_ptr >= 16) next_state = S_WOP_READY;
            S_WOP_READY: next_state = S_IDLE;

            S_MOP_B1:    if (bit_ptr >= 8)  next_state = S_MOP_EXH;
            S_MOP_EXH:   if (bit_ptr >= 16) next_state = S_MOP_EXL;
            S_MOP_EXL:   if (bit_ptr >= 32) begin
                case (byte_buf[0][5:3])
                    3'd4, 3'd5, 3'd6: next_state = S_MOP_KPS;
                    default:           next_state = S_MOP_READY;
                endcase
            end
            S_MOP_KPS:   if (bit_ptr >= 40) next_state = S_MOP_READY;
            S_MOP_READY: next_state = S_IDLE;

            S_TOP_B0: begin
                if (bit_ptr >= 8) begin
                    case (inst_buf[3:2])
                        2'd1: next_state = S_TOP_ADRH;
                        default: next_state = S_TOP_READY;
                    endcase
                end
            end
            S_TOP_ADRH:  if (bit_ptr >= 16) next_state = S_TOP_ADRL;
            S_TOP_ADRL:  if (bit_ptr >= 24) next_state = S_TOP_DIMH;
            S_TOP_DIMH:  if (bit_ptr >= 32) next_state = S_TOP_READY;
            S_TOP_READY: next_state = S_IDLE;

            S_SYS:       if (bit_ptr >= 8)  next_state = S_SYS_WAIT;
            S_SYS_WAIT:  next_state = S_IDLE;

            default: next_state = S_IDLE;
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            inst_family   <= 2'd0;
            inst_subclass <= 3'd0;
            inst_opA      <= 8'd0;
            inst_opB      <= 8'd0;
            inst_opC      <= 8'd0;
        end else if (direct_inst_valid && state == S_IDLE && direct_timer == 2'd0) begin
            inst_family   <= direct_inst_family;
            inst_subclass <= direct_inst_subclass;
            inst_opA      <= direct_inst_opA;
            inst_opB      <= direct_inst_opB;
            inst_opC      <= direct_inst_opC;
        end else if (direct_timer != 2'd0) begin
        end else begin
            case (next_state)
                S_QOP_READY: begin
                    inst_family   <= 2'd0;
                    inst_subclass <= byte_buf[0][5:4];
                    inst_opA      <= byte_buf[1];
                    inst_opB      <= byte_buf[2];
                    inst_opC      <= 8'd0;
                end

                S_WOP_READY: begin
                    inst_family   <= 2'd1;
                    inst_subclass <= byte_buf[0][5:4];
                    inst_opA      <= byte_buf[1];
                    inst_opB      <= 8'd0;
                    inst_opC      <= 8'd0;
                end

                S_MOP_READY: begin
                    inst_family   <= 2'd2;
                    inst_subclass <= byte_buf[0][5:3];
                    inst_opA      <= byte_buf[2];
                    inst_opB      <= byte_buf[3];
                    inst_opC      <= (byte_buf[0][5:3] >= 3'd4) ? byte_buf[4] : 8'd0;
                end

                S_TOP_READY: begin
                    inst_family   <= 2'd3;
                    inst_subclass <= byte_buf[0][5:4];
                    case (byte_buf[0][5:4])
                        2'd1: begin
                            inst_opA <= byte_buf[1];
                            inst_opB <= byte_buf[2];
                            inst_opC <= byte_buf[3];
                        end
                        default: begin
                            inst_opA <= 8'd0;
                            inst_opB <= 8'd0;
                            inst_opC <= 8'd0;
                        end
                    endcase
                end

                S_SYS_WAIT: begin
                    inst_family   <= 2'd3;
                    inst_subclass <= 3'd3;
                    inst_opA      <= byte_buf[0][3:0];
                    inst_opB      <= 8'd0;
                    inst_opC      <= 8'd0;
                end

                default: begin
                    inst_family   <= 2'd0;
                    inst_subclass <= 3'd0;
                    inst_opA      <= 8'd0;
                    inst_opB      <= 8'd0;
                    inst_opC      <= 8'd0;
                end
            endcase
        end
    end

endmodule