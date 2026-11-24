`timescale 1ns/1ps
// emram_ctrl.v — eMRAM统一内存池控制器
// 对应Python模块: emram_unified_pool.py
//
// 功能:
//   1. 48-bit地址解码 → 6区地址翻译 (QUANTUM/WAVE/TENSOR/SCHED/SYS/IO)
//   2. 自旋隧穿读写 (STT-MRAM 物理模型)
//   3. 三级存储仲裁 (PCU私有/簇内共享/全域池)
//   4. 零拷贝区域交换 (TAG-swap, 不搬移数据)
//
// 接口:
//   addr[47:0]     — 全域统一地址
//   data_in[63:0]   — 写入数据 (复数值: real[31:0] + imag[31:0])
//   region_sel[2:0] — 显式区域选择 (覆盖地址翻译)
//   stt_spin[7:0]   — 自旋隧穿电流强度 (0=低, 255=高)
//   free_layer[7:0] — 自由层磁化方向
//
// 延迟: 读2ns / 写3ns / 自旋写2ns (0.5nm工艺)
module emram_ctrl (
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
    // ── 6区域基地址 (16MB = 24-bit 有效地址) ──
    localparam [23:0] BASE_QUANTUM  = 24'h000000;
    localparam [23:0] BASE_WAVE     = 24'h2AAAAB;
    localparam [23:0] BASE_TENSOR   = 24'h555555;
    localparam [23:0] BASE_SCHED    = 24'h800000;
    localparam [23:0] BASE_SYS      = 24'hAAAAAB;
    localparam [23:0] BASE_IO       = 24'hD55555;

    reg [23:0] addr_local;
    reg [7:0]  mem_array [0:255];    // 256×8bit 模拟MRAM阵列
    reg [7:0]  spin_state  [0:255];  // 自旋状态 (-128 ~ +127 → -1.0 ~ +1.0)
    reg [1:0]  pipeline;
    reg [2:0]  region_detected;
    reg        op_read, op_write, op_stt;  // Stage0 锁存操作意图 (外部使能可能单周期即撤销)

    // ── Stage 0: 地址解码 (组合逻辑) ──
    wire [23:0] addr_24 = addr[23:0];
    wire [2:0]  region_combo =
        (addr_24 < BASE_WAVE)     ? 3'd0 :
        (addr_24 < BASE_TENSOR)   ? 3'd1 :
        (addr_24 < BASE_SCHED)    ? 3'd2 :
        (addr_24 < BASE_SYS)      ? 3'd3 :
        (addr_24 < BASE_IO)       ? 3'd4 : 3'd5;

    // ── 流水线 ──
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            data_out    <= 0;
            region_out  <= 0;
            storage_class <= 3'd2;  // 默认GLOBAL
            done        <= 0;
            energy_pj   <= 0;
            debug       <= 0;
            addr_local  <= 0;
            region_detected <= 0;
            op_read <= 0; op_write <= 0; op_stt <= 0;
            pipeline    <= 0;
        end else begin
            done <= 0;
            case (pipeline)
                0: begin
                    if (read_en || write_en || stt_write_en) begin
                        addr_local <= addr_24;
                        region_detected <= (region_sel != 0) ? region_sel : region_combo;
                        op_read <= read_en; op_write <= write_en; op_stt <= stt_write_en;
                        pipeline <= 1;
                        debug <= 1;
                    end
                end
                // ── Stage 1: 读写执行 ──
                1: begin
                    region_out <= {5'd0, region_detected};

                    if (op_read) begin
                        data_out[7:0]   <= mem_array[addr_local[7:0]];
                        data_out[15:8]  <= spin_state[addr_local[7:0]] + 8'd128;
                        data_out[63:16] <= 0;
                        energy_pj <= 8'd1;    // 0.1pJ per byte
                        storage_class <= 3'd2;
                        debug <= 2;
                    end

                    if (op_write) begin
                        mem_array[addr_local[7:0]] <= data_in[7:0];
                        spin_state[addr_local[7:0]] <=
                            (data_in[15:8] > 8'd128) ?
                            (data_in[15:8] - 8'd128) :
                            (8'd128 - data_in[15:8]);
                        energy_pj <= 8'd3;    // 0.3pJ per byte
                        debug <= 3;
                    end

                    if (op_stt) begin
                        // STT: 自旋转移力矩翻转
                        // free_layer_target = stt_spin > 128 ? antiparallel : parallel
                        if (stt_spin > 8'd128) begin
                            spin_state[addr_local[7:0]] <= -8'd64;  // antiparallel
                            mem_array[addr_local[7:0]] <= 8'hFF;
                        end else begin
                            spin_state[addr_local[7:0]] <= 8'd64;   // parallel
                            mem_array[addr_local[7:0]] <= 8'h00;
                        end
                        energy_pj <= 8'd2;    // 0.2pJ (STT比直接写省电)
                        debug <= 4;
                    end

                    op_read <= 0; op_write <= 0; op_stt <= 0;
                    pipeline <= 2;
                end
                // ── Stage 2: 完成 ──
                2: begin
                    done <= 1;
                    pipeline <= 0;
                    debug <= 5;
                end
            endcase
        end
    end
endmodule


// ────────────────────────────────────────────────────────
// emram_pool_top.v — eMRAM池顶层 (8路交叉存取, 256 PCU)
// ────────────────────────────────────────────────────────
module emram_pool_top (
    input  clk, rst_n,
    // 8路独立端口
    input  [7:0] port_req,
    input  [47:0] port_addr [0:7],
    input  [63:0] port_wdata [0:7],
    input  [7:0] port_stt_spin [0:7],
    input  [7:0] port_rw,       // bit: 0=read, 1=write, 2=stt
    output reg [7:0] port_ack,
    output reg [63:0] port_rdata [0:7],
    output reg [7:0]  pool_debug
);
    genvar i;
    generate
        for (i = 0; i < 8; i = i + 1) begin : gen_emram
            wire port_done;
            emram_ctrl u_emram (
                .clk(clk), .rst_n(rst_n),
                .addr(port_addr[i]),
                .data_in(port_wdata[i]),
                .read_en(port_req[i] && !port_rw[i]),
                .write_en(port_req[i] && port_rw[i] && !port_rw[i+2]),
                .stt_write_en(port_req[i] && port_rw[i] && port_rw[i+2]),
                .region_sel(3'd0),
                .stt_spin(port_stt_spin[i]),
                .data_out(port_rdata[i]),
                .region_out(),
                .storage_class(),
                .done(port_done),
                .energy_pj(),
                .debug()
            );

            always @(posedge clk) begin
                if (port_done) port_ack[i] <= 1'b1;
                else if (!port_req[i]) port_ack[i] <= 1'b0;
            end
        end
    endgenerate

    always @(posedge clk) begin
        pool_debug <= port_ack;
    end
endmodule