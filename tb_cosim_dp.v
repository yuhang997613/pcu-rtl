// Datapath-level co-simulation: ordered top against wave top, same stimulus.
//
// The controller-level co-simulation compared cadence.  This one compares the
// datapath: both tops instantiate the same five domain modules, so the question is
// whether the ordered design and the wave design drive those modules to the same
// place under identical external stimulus.
`timescale 1ns/1ps
`include "qis_pkg_v3.vh"

module tb_cosim_dp;
    reg clk = 0, rst_n = 0;
    reg pcu_active = 0;

    // ------------------------------------------------ ordered top (qis_pcu_v3)
    reg         sram_we = 0;
    reg  [5:0]  sram_waddr = 6'd0;
    reg  [`QIS_GPR_W-1:0] sram_wdata = {`QIS_GPR_W{1'b0}};
    wire [`QIS_GPR_W-1:0] sram_rdata;
    wire [23:0] noc_out_l, noc_out_n, noc_out_s, noc_out_e, noc_out_w;
    wire [4:0]  noc_out_valid, noc_in_ready;
    wire [7:0]  sar_dout;
    wire        sar_valid;
    wire [15:0] o_p_eh;
    wire        o_p_coh;
    wire [7:0]  o_em_h_eff, o_em_rabi;
    wire        o_emq_active, o_emq_pi;
    wire [`QIS_GPR_W-1:0] o_emq_result;
    wire [7:0]  o_th_temp;
    wire        o_th_high, o_th_crit, o_th_stable;
    wire [3:0]  o_fsm_state, o_fsm_step;
    wire        o_fsm_busy;
    wire [63:0] o_obs;
    wire        o_halted;
    wire [`QIS_GPR_W*16-1:0] o_gpr;
    wire [`QIS_PSI_W*16-1:0] o_psi;
    wire [`QIS_ACC_W-1:0]    o_acc;
    wire [`QIS_PC_W-1:0]     o_pc;
    wire [7:0]  o_pcu_id;
    wire [2:0]  o_task_domain;

    qis_pcu_v3 u_ord (
        .clk(clk), .rst_n(rst_n), .pcu_active(pcu_active),
        .sram_we(sram_we), .sram_waddr(sram_waddr), .sram_wdata(sram_wdata),
        .sram_rdata(sram_rdata),
        .noc_in_local(24'd0), .noc_in_n(24'd0), .noc_in_s(24'd0), .noc_in_e(24'd0),
        .noc_in_w(24'd0), .noc_in_valid(5'd0), .noc_in_ready(noc_in_ready),
        .noc_out_local(noc_out_l), .noc_out_n(noc_out_n), .noc_out_s(noc_out_s),
        .noc_out_e(noc_out_e), .noc_out_w(noc_out_w),
        .noc_out_valid(noc_out_valid), .noc_out_ready(5'd0),
        .tia_in_p(8'd40), .tia_in_n(8'd0), .tia_enable(1'b1),
        .sar_dout(sar_dout), .sar_valid(sar_valid), .sar_start(1'b1),
        .photo_enable(1'b1), .photo_wl_sel(2'd2), .photo_power_dbm(power_from_wave),
        .pop_op(3'd0), .p_e_h_pairs(o_p_eh), .p_coherent(o_p_coh),
        .emq_pulse_shape(3'd4), .emq_rabi_freq(rabi_from_wave), .emq_pulse_dur_ns(16'd5000),
        .emq_drag_alpha(8'd0), .em_h_eff(o_em_h_eff), .em_omega_rabi(o_em_rabi),
        .emq_active(o_emq_active), .emq_rabi_pi(o_emq_pi), .emq_result(o_emq_result),
        .th_microchannel_on(1'b1), .th_coolant_flow(4'd6), .th_ambient_temp(8'd27),
        .th_trip_high(8'd85), .th_trip_crit(8'd105), .th_temperature(o_th_temp),
        .th_alarm_high(o_th_high), .th_alarm_crit(o_th_crit), .th_stable(o_th_stable),
        .coupling_mode(2'd2),
        .fsm_5d_state_out(o_fsm_state), .fsm_5d_step_out(o_fsm_step),
        .fsm_5d_busy(o_fsm_busy), .obs_sel(4'd0), .obs_bus(o_obs),
        .bias_v(8'd80), .spin_torque_x(8'd10), .spin_torque_y(8'd10),
        .pcu_halted(o_halted), .gpr_dump(o_gpr), .psi_dump(o_psi),
        .acc_out(o_acc), .pc_out(o_pc), .pcu_id_out(o_pcu_id),
        .task_domain_out(o_task_domain)
    );

    // ------------------------------------------------ wave top
    reg         w_enable = 0;
    wire [15:0] w_eh;
    wire [7:0]  w_temp, w_h_eff, w_psw;
    wire [15:0] w_read, w_mx;
    wire        w_ckpt;
    wire [3:0]  w_round;
    wire        w_init, w_fb;
    wire signed [15:0] c_ph, c_el, c_mg, c_qt, c_th;

    qis_pcu_wave_fb u_wave (
        .clk(clk), .rst_n(rst_n), .enable(w_enable),
        .m_e_h_pair_count(w_eh), .m_temperature(w_temp), .m_h_eff(w_h_eff),
        .m_read_current(w_read), .m_mx(w_mx), .m_switching_prob(w_psw),
        .checkpoint(w_ckpt), .round_cnt(w_round), .init_done(w_init), .fb_active(w_fb),
        .c_ph(c_ph), .c_el(c_el), .c_mg(c_mg), .c_qt(c_qt), .c_th(c_th)
    );

    always #5 clk = ~clk;

    // Quantify the divergence: drive the ordered top's active-path commands from the
    // wave controller's model outputs instead of constants.  If the gap closes, the
    // difference was purely command-driven; if it survives, the two controllers
    // genuinely drive the datapath differently.
    reg [7:0] power_from_wave;
    reg [7:0] rabi_from_wave;
    always @* begin
        power_from_wave = (c_ph[15:8] > 8'sd63) ? 8'd63 : c_ph[15:8];
        rabi_from_wave  = (c_qt[15:8] == 8'd0) ? 8'd100 : c_qt[15:8];
    end

    integer cycles = 0, order_matches = 0, order_differs = 0, f;
    always @(posedge clk) begin
        if (pcu_active || w_enable) begin
            cycles = cycles + 1;
            // compare the one monitor both tops expose with the same semantics
            if (o_th_temp === w_temp) order_matches = order_matches + 1;
            else order_differs = order_differs + 1;
        end
    end

    initial begin
        f = $fopen("cosim_dp_trace.txt", "w");
        repeat (4) @(posedge clk);
        rst_n = 1;
        pcu_active = 1;
        w_enable = 1;
        repeat (600) @(posedge clk);
        $fwrite(f, "cycles=%0d temp_match=%0d temp_diff=%0d ord_temp=%0d wave_temp=%0d ord_eh=%0d wave_eh=%0d ord_heff=%0d wave_heff=%0d ord_fsm_state=%0d\n",
                cycles, order_matches, order_differs, o_th_temp, w_temp, o_p_eh, w_eh,
                o_em_h_eff, w_h_eff, o_fsm_state);
        $fclose(f);
        $display("COSIM_DP cycles=%0d match=%0d diff=%0d", cycles, order_matches, order_differs);
        $finish;
    end
endmodule
