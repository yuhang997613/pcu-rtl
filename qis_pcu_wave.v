// Five-domain top with the wave controller driving the real datapath.
//
// The ordered design drives the five QTM domain modules from FSM_5D's twelve
// beats.  This top replaces that controller with the wave controller
// (qis_fsm_5d_wave_q24): every domain advances on the same cycle, with a
// per-domain fixed-point state and a momentum term, and its actuation outputs
// are wired to the actual module ports.
//
// The controller holds a model of the plant; its state vector becomes the
// command for each domain (a model-based feed-forward), and the datapath's
// sensor outputs are exposed for monitoring and for the conformance trace.

`include "qis_pkg_v3.vh"

module qis_pcu_wave (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        enable,

    // domain monitors (what the datapath actually produced)
    output wire [15:0] m_e_h_pair_count,
    output wire [7:0]  m_temperature,
    output wire [7:0]  m_h_eff,
    output wire [15:0] m_read_current,
    output wire [15:0] m_mx,
    output wire [7:0]  m_switching_prob,

    // control state
    output wire        checkpoint,
    output wire [3:0]  round_cnt,
    output wire signed [15:0] c_ph,
    output wire signed [15:0] c_el,
    output wire signed [15:0] c_mg,
    output wire signed [15:0] c_qt,
    output wire signed [15:0] c_th
);
    // ------------------------------------------------------------ controller
    wire signed [15:0] x_ph, x_el, x_mg, x_qt, x_th;

    qis_fsm_5d_wave_q24 #(.ROUNDS(12)) u_wave (
        .clk(clk), .rst_n(rst_n), .enable(enable),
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

    // command: the controller's photonic deviation drives the laser power
    wire [7:0] power_cmd = (x_ph[15:8] > 8'd63) ? 8'd63 : x_ph[15:8];

    qtm_photonic u_qtm_p (
        .clk(clk), .rst_n(rst_n),
        .photo_enable(enable),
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

    qtm_thermal u_qtm_th (
        .clk(clk), .rst_n(rst_n),
        .delta_t_optical(x_ph[15:8]),
        .delta_t_joule(x_el[15:8]),
        .microchannel_on((x_th > 16'sd0) && enable),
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
        .rabi_freq(8'd100),
        .pulse_dur_ns(16'd5000),
        .drag_alpha(8'd0),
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

endmodule
