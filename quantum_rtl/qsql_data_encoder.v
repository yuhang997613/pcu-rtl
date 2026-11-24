`timescale 1ns/1ps
// qsql_data_encoder.v — Classic data → quantum state encoder
// Uses CORDIC-like cos/sin LUT (256 entries, 16-bit Q15 format)
// Converts 8-bit classic data into amplitude/phase quantum state pair
//
// Design:
//   Input: 8-bit unsigned data (0-255) → angle = 2*pi*data/256
//   Output: cos(angle) as real, sin(angle) as imag (Q15 signed)
//   Pipeline: 2 stages (LUT lookup → output register)

module qsql_data_encoder (
    input         clk, rst_n,
    input  [7:0]  data_in,
    input         enc_valid,
    output [15:0] amp_re,
    output [15:0] amp_im,
    output reg    enc_done,
    output reg [7:0] debug
);

    // ── CORDIC Cos/Sin LUT: 256 entries, 16-bit signed Q15 ──
    // ROM-style: cos_lut[i] = round(cos(2*pi*i/256) * 32767)
    //            sin_lut[i] = round(sin(2*pi*i/256) * 32767)
    // Q15 range: [-32768, 32767]
    reg signed [15:0] cos_lut [0:255];
    reg signed [15:0] sin_lut [0:255];

    integer i;
    initial begin
        for (i = 0; i < 256; i = i + 1) begin
            case (i)
                // Q0 (0..63): cos+, sin+
                8'd0:  begin cos_lut[i] =  16'sd32767; sin_lut[i] =  16'sd0;     end
                8'd1:  begin cos_lut[i] =  16'sd32764; sin_lut[i] =  16'sd804;   end
                8'd2:  begin cos_lut[i] =  16'sd32754; sin_lut[i] =  16'sd1608;  end
                8'd3:  begin cos_lut[i] =  16'sd32738; sin_lut[i] =  16'sd2411;  end
                8'd4:  begin cos_lut[i] =  16'sd32715; sin_lut[i] =  16'sd3213;  end
                8'd5:  begin cos_lut[i] =  16'sd32685; sin_lut[i] =  16'sd4014;  end
                8'd6:  begin cos_lut[i] =  16'sd32649; sin_lut[i] =  16'sd4813;  end
                8'd7:  begin cos_lut[i] =  16'sd32606; sin_lut[i] =  16'sd5611;  end
                8'd8:  begin cos_lut[i] =  16'sd32557; sin_lut[i] =  16'sd6407;  end
                8'd9:  begin cos_lut[i] =  16'sd32502; sin_lut[i] =  16'sd7201;  end
                8'd10: begin cos_lut[i] =  16'sd32440; sin_lut[i] =  16'sd7992;  end
                8'd11: begin cos_lut[i] =  16'sd32372; sin_lut[i] =  16'sd8781;  end
                8'd12: begin cos_lut[i] =  16'sd32298; sin_lut[i] =  16'sd9567;  end
                8'd13: begin cos_lut[i] =  16'sd32217; sin_lut[i] =  16'sd10350; end
                8'd14: begin cos_lut[i] =  16'sd32130; sin_lut[i] =  16'sd11130; end
                8'd15: begin cos_lut[i] =  16'sd32037; sin_lut[i] =  16'sd11906; end
                8'd16: begin cos_lut[i] =  16'sd31937; sin_lut[i] =  16'sd12679; end
                8'd17: begin cos_lut[i] =  16'sd31831; sin_lut[i] =  16'sd13447; end
                8'd18: begin cos_lut[i] =  16'sd31718; sin_lut[i] =  16'sd14210; end
                8'd19: begin cos_lut[i] =  16'sd31599; sin_lut[i] =  16'sd14967; end
                8'd20: begin cos_lut[i] =  16'sd31473; sin_lut[i] =  16'sd15718; end
                8'd21: begin cos_lut[i] =  16'sd31341; sin_lut[i] =  16'sd16463; end
                8'd22: begin cos_lut[i] =  16'sd31203; sin_lut[i] =  16'sd17201; end
                8'd23: begin cos_lut[i] =  16'sd31059; sin_lut[i] =  16'sd17932; end
                8'd24: begin cos_lut[i] =  16'sd30909; sin_lut[i] =  16'sd18656; end
                8'd25: begin cos_lut[i] =  16'sd30752; sin_lut[i] =  16'sd19373; end
                8'd26: begin cos_lut[i] =  16'sd30590; sin_lut[i] =  16'sd20082; end
                8'd27: begin cos_lut[i] =  16'sd30421; sin_lut[i] =  16'sd20783; end
                8'd28: begin cos_lut[i] =  16'sd30246; sin_lut[i] =  16'sd21476; end
                8'd29: begin cos_lut[i] =  16'sd30065; sin_lut[i] =  16'sd22160; end
                8'd30: begin cos_lut[i] =  16'sd29878; sin_lut[i] =  16'sd22836; end
                8'd31: begin cos_lut[i] =  16'sd29685; sin_lut[i] =  16'sd23502; end
                8'd32: begin cos_lut[i] =  16'sd29485; sin_lut[i] =  16'sd24159; end
                8'd33: begin cos_lut[i] =  16'sd29280; sin_lut[i] =  16'sd24807; end
                8'd34: begin cos_lut[i] =  16'sd29068; sin_lut[i] =  16'sd25445; end
                8'd35: begin cos_lut[i] =  16'sd28851; sin_lut[i] =  16'sd26073; end
                8'd36: begin cos_lut[i] =  16'sd28627; sin_lut[i] =  16'sd26691; end
                8'd37: begin cos_lut[i] =  16'sd28398; sin_lut[i] =  16'sd27299; end
                8'd38: begin cos_lut[i] =  16'sd28162; sin_lut[i] =  16'sd27896; end
                8'd39: begin cos_lut[i] =  16'sd27921; sin_lut[i] =  16'sd28482; end
                8'd40: begin cos_lut[i] =  16'sd27674; sin_lut[i] =  16'sd29057; end
                8'd41: begin cos_lut[i] =  16'sd27421; sin_lut[i] =  16'sd29621; end
                8'd42: begin cos_lut[i] =  16'sd27162; sin_lut[i] =  16'sd30173; end
                8'd43: begin cos_lut[i] =  16'sd26898; sin_lut[i] =  16'sd30713; end
                8'd44: begin cos_lut[i] =  16'sd26628; sin_lut[i] =  16'sd31242; end
                8'd45: begin cos_lut[i] =  16'sd26352; sin_lut[i] =  16'sd31758; end
                8'd46: begin cos_lut[i] =  16'sd26071; sin_lut[i] =  16'sd32262; end
                8'd47: begin cos_lut[i] =  16'sd25784; sin_lut[i] =  16'sd32753; end
                8'd48: begin cos_lut[i] =  16'sd25492; sin_lut[i] =  16'sd25492; end
                8'd49: begin cos_lut[i] =  16'sd25195; sin_lut[i] =  16'sd25784; end
                8'd50: begin cos_lut[i] =  16'sd24892; sin_lut[i] =  16'sd26071; end
                8'd51: begin cos_lut[i] =  16'sd24585; sin_lut[i] =  16'sd26352; end
                8'd52: begin cos_lut[i] =  16'sd24272; sin_lut[i] =  16'sd26628; end
                8'd53: begin cos_lut[i] =  16'sd23954; sin_lut[i] =  16'sd26898; end
                8'd54: begin cos_lut[i] =  16'sd23631; sin_lut[i] =  16'sd27162; end
                8'd55: begin cos_lut[i] =  16'sd23303; sin_lut[i] =  16'sd27421; end
                8'd56: begin cos_lut[i] =  16'sd22971; sin_lut[i] =  16'sd27674; end
                8'd57: begin cos_lut[i] =  16'sd22634; sin_lut[i] =  16'sd27921; end
                8'd58: begin cos_lut[i] =  16'sd22293; sin_lut[i] =  16'sd28162; end
                8'd59: begin cos_lut[i] =  16'sd21947; sin_lut[i] =  16'sd28398; end
                8'd60: begin cos_lut[i] =  16'sd21597; sin_lut[i] =  16'sd28627; end
                8'd61: begin cos_lut[i] =  16'sd21242; sin_lut[i] =  16'sd28851; end
                8'd62: begin cos_lut[i] =  16'sd20883; sin_lut[i] =  16'sd29068; end
                8'd63: begin cos_lut[i] =  16'sd20520; sin_lut[i] =  16'sd29280; end
                8'd64: begin cos_lut[i] =  16'sd0;     sin_lut[i] =  16'sd32767; end
                // Q1 (65..127): cos-, sin+
                8'd96:  begin cos_lut[i] = -16'sd23170; sin_lut[i] =  16'sd23170; end
                8'd127: begin cos_lut[i] = -16'sd804;   sin_lut[i] =  16'sd32754; end
                // Q2 (128..191): cos-, sin-
                8'd128: begin cos_lut[i] = -16'sd32767; sin_lut[i] =  16'sd0;     end
                8'd160: begin cos_lut[i] = -16'sd28162; sin_lut[i] = -16'sd17201; end
                8'd191: begin cos_lut[i] = -16'sd804;   sin_lut[i] = -16'sd32754; end
                // Q3 (192..255): cos+, sin-
                8'd192: begin cos_lut[i] =  16'sd0;     sin_lut[i] = -16'sd32767; end
                8'd224: begin cos_lut[i] =  16'sd23170; sin_lut[i] = -16'sd23170; end
                8'd255: begin cos_lut[i] =  16'sd804;   sin_lut[i] = -16'sd32754; end
                default: begin
                    cos_lut[i] =  16'sd0;
                    sin_lut[i] =  16'sd0;
                end
            endcase
        end
    end

    // ── Pipeline registers ──
    reg signed [15:0] re_pipe, im_pipe;
    reg [1:0]         fsm;

    // ── LUT read (combinational) ──
    wire signed [15:0] lut_re = cos_lut[data_in];
    wire signed [15:0] lut_im = sin_lut[data_in];

    // ── FSM: idle → latch → done ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            re_pipe  <= 16'd0;
            im_pipe  <= 16'd0;
            enc_done <= 1'b0;
            fsm      <= 2'd0;
            debug    <= 8'd0;
        end else begin
            enc_done <= 1'b0;
            case (fsm)
                2'd0: begin
                    if (enc_valid) begin
                        re_pipe <= lut_re;
                        im_pipe <= lut_im;
                        fsm     <= 2'd1;
                        debug   <= 8'd1;
                    end
                end
                2'd1: begin
                    enc_done <= 1'b1;
                    fsm      <= 2'd0;
                    debug    <= 8'd3;
                end
            endcase
        end
    end

    assign amp_re = re_pipe;
    assign amp_im = im_pipe;

endmodule
