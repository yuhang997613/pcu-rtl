// Single-domain controller with a momentum term.
//
// Same structure as qis_ctrl_1dom.v, plus the velocity register and the beta*v
// term of the momentum schedule (u_total = delta + beta * v).  beta is a
// constant (0.25) so the multiply folds into a shift; the register is the real
// cost.

module qis_ctrl_1dom_mom #(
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
    localparam signed [W-1:0] KP = 16'sd49152;   // 0.75
    localparam signed [W-1:0] KI = 16'sd4096;    // 0.0625

    reg [1:0]          state;
    reg signed [W-1:0] err;
    reg signed [W-1:0] integ;
    reg signed [W-1:0] vel;          // momentum state
    reg signed [2*W-1:0] prod;
    reg signed [2*W-1:0] mom;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            err   <= {W{1'b0}};
            integ <= {W{1'b0}};
            vel   <= {W{1'b0}};
            prod  <= {(2*W){1'b0}};
            mom   <= {(2*W){1'b0}};
            act   <= {W{1'b0}};
            busy  <= 1'b0;
            done  <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                IDLE: begin
                    busy <= 1'b0;
                    if (enable) begin
                        busy  <= 1'b1;
                        state <= MEASURE;
                    end
                end
                MEASURE: begin
                    err   <= sample - target;
                    state <= UPDATE;
                end
                UPDATE: begin
                    integ <= integ + err;
                    prod  <= (err * KP) + (integ * KI);
                    mom   <= (vel * 16'sd16384);      // beta = 0.25
                    state <= APPLY;
                end
                APPLY: begin
                    vel   <= prod[W-1:0] + mom[W-1:0];   // momentum state
                    act   <= vel;                        // act trails vel by one cycle
                    done  <= 1'b1;
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
