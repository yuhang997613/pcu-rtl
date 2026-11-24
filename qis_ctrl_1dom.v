// Single-domain control sequencer: the alternative to a five-domain PCU.
//
// This is what a die with per-domain peripherals instantiates five times: each
// block owns one physical domain, keeps its own integrator and gains, and runs
// its own small state machine.  It has no notion of the other domains, so the
// five copies are exactly the "five independent loops" of the case study.
//
// The module is small on purpose: area here is the *control* cost per domain,
// so five copies can be compared against one FSM_5D (which is what the paper
// measures at 15,851 um^2 in sky130).

module qis_ctrl_1dom #(
    parameter integer W = 16
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         enable,        // this domain wants service
    input  wire signed [W-1:0] sample, // measured value
    input  wire signed [W-1:0] target, // operating point
    output reg  signed [W-1:0] act,    // actuation toward the domain
    output reg          busy,
    output reg          done
);

    localparam integer IDLE = 2'd0, MEASURE = 2'd1, UPDATE = 2'd2, APPLY = 2'd3;

    // Constant gains: a real per-domain loop hard-wires them, so the multiply
    // folds into shifts and adds.  kp = 3/4, ki = 1/16 (Q0.16 fixed point).
    localparam signed [W-1:0] KP = 16'sd49152;   // 0.75
    localparam signed [W-1:0] KI = 16'sd4096;    // 0.0625

    reg [1:0]       state;
    reg signed [W-1:0] err;
    reg signed [W-1:0] integ;
    reg signed [2*W-1:0] prod;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            err   <= {W{1'b0}};
            integ <= {W{1'b0}};
            prod  <= {(2*W){1'b0}};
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
                    state <= APPLY;
                end
                APPLY: begin
                    act   <= prod[W-1:0];
                    done  <= 1'b1;
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
