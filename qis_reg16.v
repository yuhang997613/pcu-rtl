// 16-bit register bank: the marginal cost of one momentum/state register.
module qis_reg16 (input wire clk, input wire rst_n, input wire [15:0] d, output reg [15:0] q);
    always @(posedge clk or negedge rst_n) if (!rst_n) q <= 16'd0; else q <= d;
endmodule