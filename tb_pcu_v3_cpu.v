`timescale 1ns/1ps

module tb_pcu_v3_cpu;
    reg clk = 0;
    reg rst_n = 0;
    reg pcu_active = 0;
    reg sram_we = 0;
    reg [5:0] sram_waddr = 0;
    reg [31:0] sram_wdata = 0;

    wire [31:0] sram_rdata;
    wire pcu_halted;
    wire [511:0] gpr_dump;
    wire [255:0] psi_dump;
    wire [63:0] acc_out;
    wire [15:0] pc_out;

    qis_pcu_v3 #(
        .PCU_ID(8'd7)
    ) dut (
        .clk(clk),
        .rst_n(rst_n),
        .pcu_active(pcu_active),
        .sram_we(sram_we),
        .sram_waddr(sram_waddr),
        .sram_wdata(sram_wdata),
        .sram_rdata(sram_rdata),
        .noc_in_local(24'd0),
        .noc_in_n(24'd0),
        .noc_in_s(24'd0),
        .noc_in_e(24'd0),
        .noc_in_w(24'd0),
        .noc_in_valid(5'd0),
        .noc_out_local(),
        .noc_out_n(),
        .noc_out_s(),
        .noc_out_e(),
        .noc_out_w(),
        .noc_out_valid(),
        .noc_out_ready(5'b11111),
        .tia_in_p(8'd0),
        .tia_in_n(8'd0),
        .tia_enable(1'b0),
        .sar_dout(),
        .sar_valid(),
        .sar_start(1'b0),
        .photo_enable(1'b0),
        .photo_wl_sel(2'd0),
        .photo_power_dbm(8'd0),
        .pop_op(3'd0),
        .pop_param(32'd0),
        .p_e_h_pairs(),
        .p_coherent(),
        .p_result(),
        .emq_pulse_shape(3'd0),
        .emq_rabi_freq(8'd0),
        .emq_pulse_dur_ns(16'd0),
        .emq_drag_alpha(8'd0),
        .em_h_eff(),
        .em_omega_rabi(),
        .emq_active(),
        .emq_rabi_pi(),
        .emq_result(),
        .th_microchannel_on(1'b0),
        .th_coolant_flow(4'd0),
        .th_ambient_temp(8'd0),
        .th_trip_high(8'd0),
        .th_trip_crit(8'd0),
        .th_temperature(),
        .th_alarm_high(),
        .th_alarm_crit(),
        .th_stable(),
        .coupling_mode(2'd0),
        .fsm_5d_state_out(),
        .fsm_5d_step_out(),
        .fsm_5d_busy(),
        .bias_v(8'd0),
        .spin_torque_x(8'd0),
        .spin_torque_y(8'd0),
        .pcu_halted(pcu_halted),
        .gpr_dump(gpr_dump),
        .psi_dump(psi_dump),
        .acc_out(acc_out),
        .pc_out(pc_out),
        .pcu_id_out(),
        .task_domain_out()
    );

    always #5 clk = ~clk;

    task load_instr(input [5:0] addr, input [31:0] word);
        begin
            @(posedge clk);
            sram_we <= 1'b1;
            sram_waddr <= addr;
            sram_wdata <= word;
            @(posedge clk);
            sram_we <= 1'b0;
        end
    endtask

    initial begin
        // 加载程序: ADD r3=r1+r2; HLT
        // SCALAR ADD opcode=0x94, rd=3, rs1=1, rs2=2, imm=0
        load_instr(6'd0, {8'h94, 4'd3, 4'd1, 4'd2, 12'd0});
        load_instr(6'd1, {8'hFF, 24'd0});

        // 复位释放
        @(posedge clk);
        rst_n <= 1'b1;
        @(posedge clk);

        // 预置寄存器: GPR[1]=5, GPR[2]=7
        // 放在复位释放之后, 避免与 BRAM initial 块的时序竞争
        dut.u_gpr_bram.mem[1] = 32'd5;
        dut.u_gpr_bram.mem[2] = 32'd7;

        // 启动 CPU
        @(posedge clk);
        pcu_active <= 1'b1;

        // 等待停机
        wait (pcu_halted);
        #20;

        $display("PCU halted. pc_out=%d", pc_out);
        $display("GPR[3] = %d (expected 12)", dut.u_gpr_bram.mem[3]);
        if (dut.u_gpr_bram.mem[3] == 32'd12 && pcu_halted)
            $display("TEST PASSED");
        else
            $display("TEST FAILED");
        $finish;
    end
endmodule
