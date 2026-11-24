// QTM Gate Matrix — 完整 2x2 复数门矩阵
// Q格式: 8-bit 定点, 1.7 格式 (1符号位, 7小数位)
// 0x7F ≈ +1.0, 0x80 ≈ -1.0, 0x5A ≈ +0.707 (1/√2)
module qtm_gates (
    input  [3:0] gate_sel,
    output reg [7:0] matrix_00_re, matrix_00_im,
    output reg [7:0] matrix_01_re, matrix_01_im,
    output reg [7:0] matrix_10_re, matrix_10_im,
    output reg [7:0] matrix_11_re, matrix_11_im
);
    always @(*) begin
        // 默认: I 门 [[1,0],[0,1]]
        matrix_00_re = 8'h7F; matrix_00_im = 8'h00;
        matrix_01_re = 8'h00; matrix_01_im = 8'h00;
        matrix_10_re = 8'h00; matrix_10_im = 8'h00;
        matrix_11_re = 8'h7F; matrix_11_im = 8'h00;
        case (gate_sel)
            4'd0: ; // I = [[1,0],[0,1]]
            4'd1: begin // H = (1/√2)[[1,1],[1,-1]]
                matrix_00_re = 8'h5A; // +0.707
                matrix_01_re = 8'h5A;
                matrix_10_re = 8'h5A;
                matrix_11_re = 8'hA6; // -0.707 (补码)
            end
            4'd2: begin // X = [[0,1],[1,0]]
                matrix_00_re = 8'h00;
                matrix_01_re = 8'h7F;
                matrix_10_re = 8'h7F;
                matrix_11_re = 8'h00;
            end
            4'd3: begin // Y = [[0,-i],[i,0]]
                matrix_00_re = 8'h00; matrix_00_im = 8'h00;
                matrix_01_re = 8'h00; matrix_01_im = 8'h80; // -i
                matrix_10_re = 8'h00; matrix_10_im = 8'h7F; // +i
                matrix_11_re = 8'h00; matrix_11_im = 8'h00;
            end
            4'd4: begin // Z = [[1,0],[0,-1]]
                matrix_00_re = 8'h7F;
                matrix_01_re = 8'h00;
                matrix_10_re = 8'h00;
                matrix_11_re = 8'h80; // -1 (补码)
            end
            default: ; // 未知门 = I
        endcase
    end
endmodule
