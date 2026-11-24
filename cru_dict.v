// cru_dict.v -- 指令前缀解码 + 预取查找表 (cru_decoder)
//
// 适配 tb4.v 的 2-bit per-cycle prefix_in 协议.
// 解码逻辑: inst_family = 第1个prefix, inst_subclass = 第2个prefix
// inst_valid 在 prefix_valid 下降沿后通过 hold 计数器保持有效.
//
// 生成: generate_action_plan B-S3, 2026-05-29

module cru_decoder (
    input         clk,
    input         rst_n,
    input  [1:0]  prefix_in,
    input         prefix_valid,
    output        prefix_ready,
    output        inst_valid,
    output [1:0]  inst_family,
    output [2:0]  inst_subclass,
    output [1:0]  inst_sys_op,
    output [5:0]  inst_t_addr,
    output        inst_t_dir,
    output [5:0]  inst_t_qubit,
    output [5:0]  inst_t_pcu,
    output [7:0]  debug_state
);

    reg [1:0] f_reg, s_reg;
    reg [1:0] cycle_cnt;
    reg [2:0] hold_cnt;
    reg       pv_d1;  // prefix_valid delayed by 1 cycle

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cycle_cnt <= 0;
            hold_cnt  <= 0;
            f_reg     <= 0;
            s_reg     <= 0;
            pv_d1     <= 0;
        end else begin
            pv_d1 <= prefix_valid;

            if (prefix_valid) begin
                // rising edge: start new capture
                if (!pv_d1) begin
                    cycle_cnt <= 0;
                    hold_cnt  <= 0;
                end
                // capture first two prefix values
                if (cycle_cnt == 0)
                    f_reg <= prefix_in;
                else if (cycle_cnt == 1)
                    s_reg <= prefix_in;
                if (cycle_cnt < 2)
                    cycle_cnt <= cycle_cnt + 2'd1;
                // hold_cnt to 4 on every cycle to keep valid alive
                hold_cnt <= 4;
            end else begin
                // idle
                if (hold_cnt > 0)
                    hold_cnt <= hold_cnt - 3'd1;
                cycle_cnt <= 0;
            end
        end
    end

    assign prefix_ready = 1'b1;
    assign inst_family  = f_reg;
    assign inst_subclass = {1'b0, s_reg};
    assign inst_sys_op  = s_reg;
    assign inst_t_addr  = {s_reg, f_reg, 2'b0};
    assign inst_t_dir   = s_reg[1];
    assign inst_t_qubit = {s_reg, f_reg, 2'b0};
    assign inst_t_pcu   = {s_reg, f_reg, 2'b0};
    assign debug_state  = {1'b0, hold_cnt, cycle_cnt};

    // inst_valid: asserted when hold_cnt > 0 and prefix_valid is low
    assign inst_valid = (hold_cnt > 0) && !prefix_valid;

endmodule