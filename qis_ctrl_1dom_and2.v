// Single-domain controller with two-step Anderson acceleration.
//
// Keeps the last two images G(z_{k-1}), G(z_{k-2}) and their residuals, computes
// the scalar coefficient gamma = (dF . f) / (dF . dF) (one division), and emits
//     act = gamma * G_{k-2} + (1 - gamma) * G_{k-1}.
// The division and the two extra MACs are the cost of adaptivity; this module
// exists to measure that cost against the momentum register.

module qis_ctrl_1dom_and2 #(
    parameter integer W = 16
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         enable,
    input  wire signed [W-1:0] sample,
    input  wire signed [W-1:0] target,
    output reg  signed [W-1:0] act,
    output reg          busy,
    output reg          done
);

    localparam integer IDLE = 2'd0, MEASURE = 2'd1, UPDATE = 2'd2, APPLY = 2'd3;
    localparam signed [W-1:0] KP = 16'sd49152;
    localparam signed [W-1:0] KI = 16'sd4096;

    reg [1:0]            state;
    reg signed [W-1:0]   err;
    reg signed [W-1:0]   integ;
    reg signed [W-1:0]   g_prev, g_prev2;      // last two images
    reg signed [W-1:0]   f_prev, f_prev2;      // their residuals
    reg signed [2*W-1:0] prod;
    reg signed [2*W-1:0] dF, num, den, gamma;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            err <= {W{1'b0}};
            integ <= {W{1'b0}};
            g_prev <= {W{1'b0}};
            g_prev2 <= {W{1'b0}};
            f_prev <= {W{1'b0}};
            f_prev2 <= {W{1'b0}};
            prod <= {(2*W){1'b0}};
            dF <= {(2*W){1'b0}};
            num <= {(2*W){1'b0}};
            den <= {(2*W){1'b0}};
            gamma <= {(2*W){1'b0}};
            act <= {W{1'b0}};
            busy <= 1'b0;
            done <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                IDLE: begin
                    busy <= 1'b0;
                    if (enable) begin
                        busy <= 1'b1;
                        state <= MEASURE;
                    end
                end
                MEASURE: begin
                    err <= sample - target;
                    state <= UPDATE;
                end
                UPDATE: begin
                    integ <= integ + err;
                    prod <= (err * KP) + (integ * KI);
                    dF   <= f_prev - f_prev2;
                    num  <= (f_prev - f_prev2) * f_prev;
                    den  <= (f_prev - f_prev2) * (f_prev - f_prev2) + 16'sd1;
                    state <= APPLY;
                end
                APPLY: begin
                    gamma <= (den != 0) ? ((num <<< W) / den) : {(2*W){1'b0}};
                    act   <= g_prev2 + ((gamma[W-1:0] * (g_prev - g_prev2)) >>> W);
                    g_prev2 <= g_prev;
                    g_prev  <= prod[W-1:0];
                    f_prev2 <= f_prev;
                    f_prev  <= err;
                    done    <= 1'b1;
                    state   <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
