// dewdrop.v — 复数量子化运算单元 (2 级 FSM: IDLE/COMPUTE)
// 修正: 使用 (real, imag) 复数对表示, 替代无物理意义的幅度+相位加法
// 4 种运算: pass/add/mul/max
module dewdrop(
    input         clk, rst_n,
    input  [15:0] a_re, a_im,
    input  [15:0] b_re, b_im,
    input  [2:0]  op,
    input         vld,
    output        rdy,
    output reg [15:0] out_re, out_im,
    output reg    done
);
    reg [15:0] ar, ai, br, bi;
    reg st; // 0=IDLE, 1=COMPUTE
    reg vld_d; // 2026-08: vld 上升沿检测, 防芯片撤销同拍的误重触发

    assign rdy = (st == 0);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= 0; done <= 0;
            out_re <= 0; out_im <= 0;
        end else begin
            done <= 0;
            vld_d <= vld;
            case (st)
                0: if (vld && !vld_d) begin  // 上升沿触发
                    ar <= a_re; ai <= a_im;
                    br <= b_re; bi <= b_im;
                    st <= 1;
                end
                1: begin
                    case (op)
                        // PASS: out = a
                        0: begin out_re <= ar; out_im <= ai; end
                        // ADD: out = a + b (complex add)
                        1: begin out_re <= ar + br; out_im <= ai + bi; end
                        // MUL: out = a * b (complex multiply, Q8.8 scaling)
                        // 注: 32-bit 符号扩展中间量, 避免 16-bit 乘法截断 (256*256=65536 截断为 0 的 bug)
                        2: begin
                            out_re <= (($signed({{16{ar[15]}}, ar}) * $signed({{16{br[15]}}, br}) -
                                        $signed({{16{ai[15]}}, ai}) * $signed({{16{bi[15]}}, bi})) >>> 8);
                            out_im <= (($signed({{16{ar[15]}}, ar}) * $signed({{16{bi[15]}}, bi}) +
                                        $signed({{16{ai[15]}}, ai}) * $signed({{16{br[15]}}, br})) >>> 8);
                        end
                        // MAX: output the one with larger |a| vs |b|
                        3: begin
                            if (($signed({{16{ar[15]}}, ar}) * $signed({{16{ar[15]}}, ar}) +
                                 $signed({{16{ai[15]}}, ai}) * $signed({{16{ai[15]}}, ai})) >=
                                ($signed({{16{br[15]}}, br}) * $signed({{16{br[15]}}, br}) +
                                 $signed({{16{bi[15]}}, bi}) * $signed({{16{bi[15]}}, bi})))
                                begin out_re <= ar; out_im <= ai; end
                            else
                                begin out_re <= br; out_im <= bi; end
                        end
                        default: begin out_re <= ar; out_im <= ai; end
                    endcase
                    done <= 1; st <= 0;
                end
            endcase
        end
    end
endmodule
