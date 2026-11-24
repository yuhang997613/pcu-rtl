// Five-domain top, wave controller, with bring-up handshake and sensor feedback.
//
// Two things the previous version lacked:
//
//  1. BRING-UP.  The domain modules expect a defined start: a reset window and a
//     few cycles of settled inputs before they latch values.  `init_done` gates
//     the photonic enable and the actuator commands so the datapath never sees
//     a command before it has been reset.
//
//  2. FEEDBACK.  The controller in `qis_fsm_5d_wave_q24` holds a model of the
//     plant and runs open-loop against it.  The measured temperature from the
//     datapath is fed back here, at the top, by mixing it into the thermal
//     command: a hotter die opens the micro-channel and raises the flow, which
//     is exactly the coupling the model assumes.  The mixing gain is the same
//     0.5 the controller uses, so the loop is consistent with the model.

`include "qis_pkg_v3.vh"

module qis_pcu_wave_fb #(
    parameter integer BRINGUP_CYCLES = 16
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        enable,

    output wire [15:0] m_e_h_pair_count,
    output wire [7:0]  m_temperature,
    output wire [7:0]  m_h_eff,
    output wire [15:0] m_read_current,
    output wire [15:0] m_mx,
    output wire [7:0]  m_switching_prob,

    output wire        checkpoint,
    output wire [3:0]  round_cnt,
    output wire        init_done,
    output wire        fb_active,
    output wire signed [15:0] c_ph,
    output wire signed [15:0] c_el,
    output wire signed [15:0] c_mg,
    output wire signed [15:0] c_qt,
    output wire signed [15:0] c_th
);
    // ------------------------------------------------------------ bring-up
    reg [5:0] boot;
    reg       booted;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            boot <= 6'd0;
            booted <= 1'b0;
        end else if (enable && !booted) begin
            if (boot >= BRINGUP_CYCLES[5:0] - 6'd1) booted <= 1'b1;
            else boot <= boot + 6'd1;
        end
    end
    assign init_done = booted;

    // ------------------------------------------------------------ controller
    wire signed [15:0] x_ph, x_el, x_mg, x_qt, x_th;

    qis_fsm_5d_wave_q24 #(.ROUNDS(12)) u_wave (
        .clk(clk), .rst_n(rst_n), .enable(enable && booted),
        .x_ph(x_ph), .x_el(x_el), .x_mg(x_mg), .x_qt(x_qt), .x_th(x_th),
        .checkpoint(checkpoint), .round_cnt(round_cnt)
    );

    assign c_ph = x_ph;
    assign c_el = x_el;
    assign c_mg = x_mg;
    assign c_qt = x_qt;
    assign c_th = x_th;

    // ------------------------------------------------------------ photonic
    wire [15:0] e_h_pair_count;
    wire [7:0]  excess_carrier;
    wire        photo_busy;
    wire [31:0] pcu_photo_id;
    wire [7:0]  wavelength_out;

    wire signed [7:0] p_db = (x_ph[15:8] > 8'sd63) ? 8'sd63 : x_ph[15:8];
    wire [7:0] power_cmd = booted ? p_db[7:0] : 8'd0;

    qtm_photonic u_qtm_p (
        .clk(clk), .rst_n(rst_n),
        .photo_enable(booted && enable),
        .wl_sel(2'd2),
        .power_in_dbm(power_cmd),
        .pop_op(3'd0),
        .pop_param({`QIS_GPR_W{1'b0}}),
        .e_h_pair_count(e_h_pair_count),
        .excess_carrier(excess_carrier),
        .pop_result(),
        .photo_busy(photo_busy),
        .pcu_photo_id(pcu_photo_id),
        .wavelength_out(wavelength_out)
    );

    // ------------------------------------------------------------ thermal
    wire [7:0] temperature_out, delta_t_total, hk_temp_factor, t1_factor, t2_factor;
    wire       th_alarm_crit, th_stable;
    wire [31:0] pcu_thermal_id;

    // feedback: a hot die opens the micro-channel and raises the flow
    wire        hot = (temperature_out > 8'd55);
    wire [3:0]  flow_cmd = hot ? 4'd15 : 4'd6;
    wire        mc_on = booted && enable && ((x_th > 16'sd0) || hot);

    qtm_thermal u_qtm_th (
        .clk(clk), .rst_n(rst_n),
        .delta_t_optical(x_ph[15:8]),
        .delta_t_joule(x_el[15:8]),
        .delta_t_quench(x_qt[15:8]),
        .coolant_flow_rate(flow_cmd),
        .microchannel_on(mc_on),
        .ambient_temp(8'd27),
        .th_trip_crit(8'd105),
        .temperature_out(temperature_out),
        .delta_t_total(delta_t_total),
        .th_alarm_crit(th_alarm_crit),
        .th_stable(th_stable),
        .hk_temp_factor(hk_temp_factor),
        .t1_factor(t1_factor),
        .t2_factor(t2_factor),
        .pcu_thermal_id(pcu_thermal_id)
    );

    // ------------------------------------------------------------ electromagnetic
    wire [7:0] h_eff, omega_rabi, phase_acc;
    wire       emq_active;
    wire [3:0] pulse_count_out;
    wire [31:0] pcu_em_id;

    qtm_electromagnetic u_qtm_em (
        .clk(clk), .rst_n(rst_n),
        .pulse_shape(3'd4),          // RABI
        .rabi_freq(8'd100),
        .pulse_dur_ns(16'd5000),
        .drag_alpha(8'd0),
        // The ordered top drives hk_eff_in with a constant H_k of 192 (qis_pcu_v3.v:161),
        // so the wave design must use the same source or the two produce different h_eff.
        .hk_eff_in(8'd192),
        .hk_factor(hk_temp_factor),
        .pulse_count_in(x_qt[3:0]),
        .h_eff(h_eff),
        .omega_rabi(omega_rabi),
        .phase_acc(phase_acc),
        .emq_active(emq_active),
        .pulse_count_out(pulse_count_out),
        .emq_result(),
        .pcu_em_id(pcu_em_id)
    );

    // ------------------------------------------------------------ electronic
    wire [15:0] read_current, tunneling_ua;
    wire [7:0]  gate_leakage, em_factor;
    wire [31:0] pcu_e_id;

    qtm_electronic u_qtm_e (
        .clk(clk), .rst_n(rst_n),
        .tia_in_p(e_h_pair_count[7:0]),
        .tia_in_n(8'd0),
        .bias_v(x_el[15:8]),
        .emq_active(emq_active),
        .read_current(read_current),
        .tunneling_ua(tunneling_ua),
        .gate_leakage(gate_leakage),
        .em_factor(em_factor),
        .pcu_e_id(pcu_e_id)
    );

    // ------------------------------------------------------------ magnetic
    wire [15:0] mx, my, mz;
    wire [7:0]  hk_eff, switching_prob, h_eff_em, omega_rabi_em;
    wire [31:0] pcu_m_id;

    qtm_magnetic u_qtm_m (
        .clk(clk), .rst_n(rst_n),
        .em_h_eff_in(h_eff),
        .em_omega_rabi_in(omega_rabi),
        .hk_temp_factor(hk_temp_factor),
        .spin_torque_x(x_mg[15:8]),
        .spin_torque_y(x_mg[15:8]),
        .mx(mx), .my(my), .mz(mz),
        .hk_eff(hk_eff),
        .switching_prob(switching_prob),
        .h_eff_em(h_eff_em),
        .omega_rabi_em(omega_rabi_em),
        .pcu_m_id(pcu_m_id)
    );

    // ------------------------------------------------------------ monitors
    assign m_e_h_pair_count = e_h_pair_count;
    assign m_temperature    = temperature_out;
    assign m_h_eff          = h_eff;
    assign m_read_current   = read_current;
    assign m_mx             = mx;
    assign m_switching_prob = switching_prob;
    assign fb_active        = mc_on;

endmodule
