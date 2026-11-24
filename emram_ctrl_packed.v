/*
 * emram_ctrl_packed.v — emram_ctrl.v 的 Yosys 综合友好版本
 * 内部 unpacked array 替换为 packed 宽总线
 * 不含 emram_pool_top（综合流程不需要）
 */
module emram_ctrl_packed (
    input         clk, rst_n,
    input  [47:0] addr,
    input  [63:0] data_in,
    input         read_en, write_en, stt_write_en,
    input  [2:0]  region_sel,
    input  [7:0]  stt_spin,
    output reg [63:0] data_out,
    output reg [7:0]  region_out,
    output reg [2:0]  storage_class,
    output reg        done,
    output reg [7:0]  energy_pj,
    output reg [7:0]  debug
);
    localparam [23:0] BASE_QUANTUM  = 24'h000000;
    localparam [23:0] BASE_WAVE     = 24'h2AAAAB;
    localparam [23:0] BASE_TENSOR   = 24'h555555;
    localparam [23:0] BASE_SCHED    = 24'h800000;
    localparam [23:0] BASE_SYS      = 24'hAAAAAB;
    localparam [23:0] BASE_IO       = 24'hD55555;

    reg [23:0] addr_local;
    reg [2047:0] mem_array_flat;
    reg [2047:0] spin_state_flat;
    reg [1:0]  pipeline;
    reg [2:0]  region_detected;

    wire [23:0] addr_24 = addr[23:0];
    wire [2:0]  region_combo =
        (addr_24 < BASE_WAVE)     ? 3'd0 :
        (addr_24 < BASE_TENSOR)   ? 3'd1 :
        (addr_24 < BASE_SCHED)    ? 3'd2 :
        (addr_24 < BASE_SYS)      ? 3'd3 :
        (addr_24 < BASE_IO)       ? 3'd4 : 3'd5;

    wire [10:0] byte_offset = {addr_local[7:0], 3'd0};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            data_out    <= 0;
            region_out  <= 0;
            storage_class <= 3'd2;
            done        <= 0;
            energy_pj   <= 0;
            debug       <= 0;
            addr_local  <= 0;
            region_detected <= 0;
            pipeline    <= 0;
        end else begin
            done <= 0;
            case (pipeline)
                0: begin
                    if (read_en || write_en || stt_write_en) begin
                        addr_local <= addr_24;
                        region_detected <= (region_sel != 0) ? region_sel : region_combo;
                        pipeline <= 1;
                        debug <= 1;
                    end
                end
                1: begin
                    region_out <= {5'd0, region_detected};

                    if (read_en) begin
                        data_out[7:0]   <= mem_array_flat[byte_offset +: 8];
                        data_out[15:8]  <= spin_state_flat[byte_offset +: 8] + 8'd128;
                        data_out[63:16] <= 0;
                        energy_pj <= 8'd1;
                        storage_class <= 3'd2;
                        debug <= 2;
                    end

                    if (write_en) begin
                        mem_array_flat[byte_offset +: 8] <= data_in[7:0];
                        spin_state_flat[byte_offset +: 8] <=
                            (data_in[15:8] > 8'd128) ?
                            (data_in[15:8] - 8'd128) :
                            (8'd128 - data_in[15:8]);
                        energy_pj <= 8'd3;
                        debug <= 3;
                    end

                    if (stt_write_en) begin
                        if (stt_spin > 8'd128) begin
                            spin_state_flat[byte_offset +: 8] <= -8'd64;
                            mem_array_flat[byte_offset +: 8] <= 8'hFF;
                        end else begin
                            spin_state_flat[byte_offset +: 8] <= 8'd64;
                            mem_array_flat[byte_offset +: 8] <= 8'h00;
                        end
                        energy_pj <= 8'd2;
                        debug <= 4;
                    end

                    pipeline <= 2;
                end
                2: begin
                    done <= 1;
                    pipeline <= 0;
                    debug <= 5;
                end
            endcase
        end
    end
endmodule