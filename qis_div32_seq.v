// Sequential 32-bit unsigned divider: shift-subtract, one bit per cycle.
//
// This is the realistic cost of the division that two-step Anderson needs for
// its coefficient (gamma = (dF.f) / (dF.dF)).  Yosys' techmap instantiates a
// `_90_div` submodule whose area is not included in the flattened top-level
// count, so the divider has to be measured on its own.

module qis_div32_seq (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire [31:0] num,
    input  wire [31:0] den,
    output reg  [31:0] quo,
    output reg         done
);
    reg [4:0]  i;
    reg [31:0] rem;
    reg [31:0] d;
    reg [31:0] q;
    reg        busy;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            i <= 5'd0; rem <= 32'd0; d <= 32'd0; q <= 32'd0;
            busy <= 1'b0; done <= 1'b0; quo <= 32'd0;
        end else begin
            done <= 1'b0;
            if (start && !busy) begin
                i <= 5'd0;
                rem <= 32'd0;
                d <= den;
                q <= num;
                busy <= 1'b1;
            end else if (busy) begin
                if (rem >= d) begin
                    rem <= (rem - d) + {q[31], 1'b0};
                    q   <= {q[30:0], 1'b1};
                end else begin
                    rem <= {rem[30:0], q[31]};
                    q   <= {q[30:0], 1'b0};
                end
                i <= i + 5'd1;
                if (i == 5'd31) begin
                    busy <= 1'b0;
                    done <= 1'b1;
                    quo  <= q;
                end
            end
        end
    end
endmodule
