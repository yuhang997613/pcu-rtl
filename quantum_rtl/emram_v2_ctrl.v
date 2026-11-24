/*
 * emram_v2_ctrl.v — eMRAM 控制器 v2 (量子通信扩展版)
 *
 * 在 emram_ctrl.v 基础上新增 8 个量子专用区域 (13MB):
 *   QSQL_DATA    @0x1000000 — 4MB   量子SQL数据表
 *   QSQL_CACHE   @0x1400000 — 1MB   QSQL行缓存
 *   QTX_BUFFER   @0x1800000 — 2MB   传输缓冲区 (8信道)
 *   QTX_ECC      @0x1A00000 — 1MB   纠错编码缓冲区
 *   QVC_BRANCH   @0x1C00000 — 2MB   分支状态存储 (16分支)
 *   QVC_LOG      @0x1E00000 — 1MB   提交历史FIFO
 *   QPROTO_SESSION @0x2000000 — 1MB 会话状态表
 *   QPROTO_PACKET  @0x2100000 — 2MB 数据包缓冲区
 *
 * 区域检测: 32-bit addr[23:0] → 14区域 (6原有+8新)
 * 读写: 64-bit data, 2-3周期延迟
 * STT: Spin-Transfer Torque 写入 (量子态持久化)
 */

module emram_v2_ctrl (
    input         clk, rst_n,

    // ── 地址/数据接口 ──
    input  [31:0] addr,
    input  [63:0] data_in,
    input         read_en,
    input         write_en,
    input         stt_write_en,       // STT写入 (量子态持久化)
    input  [2:0]  region_sel,         // 强制区域选择 (调试用)
    input  [7:0]  stt_spin,           // STT自旋极化电流

    // ── 输出 ──
    output reg [63:0] data_out,
    output reg [3:0]  region_out,     // 扩展为14区域 (4-bit)
    output reg [2:0]  storage_class,
    output reg        done,
    output reg [7:0]  energy_pj,
    output reg [7:0]  debug
);

    // ═══════════════════════════════════════════
    // 区域基地址 (24-bit, 对应 addr[23:0])
    // ═══════════════════════════════════════════
    localparam [23:0] BASE_QUANTUM      = 24'h000000;
    localparam [23:0] BASE_WAVE         = 24'h2AAAAB;
    localparam [23:0] BASE_TENSOR       = 24'h555555;
    localparam [23:0] BASE_SCHED        = 24'h800000;
    localparam [23:0] BASE_SYS          = 24'hAAAAAB;
    localparam [23:0] BASE_IO           = 24'hD55555;

    // 新增量子区域
    localparam [23:0] BASE_QSQL_DATA    = 24'h100000;
    localparam [23:0] BASE_QSQL_CACHE   = 24'h140000;
    localparam [23:0] BASE_QTX_BUFFER   = 24'h180000;
    localparam [23:0] BASE_QTX_ECC      = 24'h1A0000;
    localparam [23:0] BASE_QVC_BRANCH   = 24'h1C0000;
    localparam [23:0] BASE_QVC_LOG      = 24'h1E0000;
    localparam [23:0] BASE_QPROTO_SESSION = 24'h200000;
    localparam [23:0] BASE_QPROTO_PACKET  = 24'h210000;

    // ── 区域编码 ──
    localparam [3:0] REG_QUANTUM        = 4'd0;
    localparam [3:0] REG_WAVE           = 4'd1;
    localparam [3:0] REG_TENSOR         = 4'd2;
    localparam [3:0] REG_SCHED          = 4'd3;
    localparam [3:0] REG_SYS            = 4'd4;
    localparam [3:0] REG_IO             = 4'd5;
    // 新增区域编码
    localparam [3:0] REG_QSQL_DATA      = 4'd6;
    localparam [3:0] REG_QSQL_CACHE     = 4'd7;
    localparam [3:0] REG_QTX_BUFFER     = 4'd8;
    localparam [3:0] REG_QTX_ECC        = 4'd9;
    localparam [3:0] REG_QVC_BRANCH     = 4'd10;
    localparam [3:0] REG_QVC_LOG        = 4'd11;
    localparam [3:0] REG_QPROTO_SESSION = 4'd12;
    localparam [3:0] REG_QPROTO_PACKET  = 4'd13;

    // ═══════════════════════════════════════════
    // 地址 → 区域解码器
    // ═══════════════════════════════════════════
    wire [23:0] addr_24 = addr[23:0];

    wire [3:0] region_detected =
        (addr_24 < BASE_WAVE)         ? REG_QUANTUM :
        (addr_24 < BASE_QSQL_DATA)    ? REG_WAVE    :
        (addr_24 < BASE_QSQL_CACHE)   ? REG_QSQL_DATA :
        (addr_24 < BASE_QTX_BUFFER)   ? REG_QSQL_CACHE :
        (addr_24 < BASE_QTX_ECC)      ? REG_QTX_BUFFER :
        (addr_24 < BASE_QVC_BRANCH)   ? REG_QTX_ECC :
        (addr_24 < BASE_QVC_LOG)      ? REG_QVC_BRANCH :
        (addr_24 < BASE_QPROTO_SESSION)? REG_QVC_LOG :
        (addr_24 < BASE_QPROTO_PACKET)? REG_QPROTO_SESSION :
        (addr_24 < BASE_TENSOR)       ? REG_QPROTO_PACKET :
        (addr_24 < BASE_SCHED)        ? REG_TENSOR  :
        (addr_24 < BASE_SYS)          ? REG_SCHED   :
        (addr_24 < BASE_IO)           ? REG_SYS     :
                                        REG_IO;

    wire [3:0] active_region = (region_sel != 3'd0) ? {1'b0, region_sel} : region_detected;

    // ═══════════════════════════════════════════
    // eMRAM 存储阵列 (简化: 用寄存器模拟)
    // ═══════════════════════════════════════════
    // 原有区域: 16MB (4096页 × 4KB)
    reg [63:0] mem_bank [0:4095];

    // 量子区域: 13MB (3328页 × 4KB)
    reg [63:0] quantum_mem_bank [0:3327];

    // ── 地址偏移计算 ──
    function [11:0] get_page_offset;
        input [31:0] addr_in;
        input [3:0] region;
        reg [23:0] base;
        begin
            case (region)
                REG_QUANTUM:        base = BASE_QUANTUM;
                REG_WAVE:           base = BASE_WAVE;
                REG_QSQL_DATA:      base = BASE_QSQL_DATA;
                REG_QSQL_CACHE:     base = BASE_QSQL_CACHE;
                REG_QTX_BUFFER:     base = BASE_QTX_BUFFER;
                REG_QTX_ECC:        base = BASE_QTX_ECC;
                REG_QVC_BRANCH:     base = BASE_QVC_BRANCH;
                REG_QVC_LOG:        base = BASE_QVC_LOG;
                REG_QPROTO_SESSION: base = BASE_QPROTO_SESSION;
                REG_QPROTO_PACKET:  base = BASE_QPROTO_PACKET;
                REG_TENSOR:         base = BASE_TENSOR;
                REG_SCHED:          base = BASE_SCHED;
                REG_SYS:            base = BASE_SYS;
                REG_IO:             base = BASE_IO;
                default:            base = BASE_QUANTUM;
            endcase
            get_page_offset = (addr_in[23:0] - base) >> 2;  // 4字节对齐
        end
    endfunction

    function integer is_quantum_region;
        input [3:0] region;
        begin
            is_quantum_region = (region >= REG_QSQL_DATA && region <= REG_QPROTO_PACKET) ? 1 : 0;
        end
    endfunction

    // ═══════════════════════════════════════════
    // 区域属性表
    // ═══════════════════════════════════════════
    function [2:0] get_storage_class;
        input [3:0] region;
        begin
            case (region)
                REG_QUANTUM:        get_storage_class = 3'd0; // STT-MRAM (慢, 持久)
                REG_WAVE:           get_storage_class = 3'd1; // SLC (快, 波场)
                REG_TENSOR:         get_storage_class = 3'd0; // STT-MRAM (模型权重)
                REG_SCHED:          get_storage_class = 3'd2; // SRAM (极快, 调度)
                REG_SYS:            get_storage_class = 3'd3; // EEPROM (系统, 持久)
                REG_IO:             get_storage_class = 3'd4; // 缓冲 (临时)
                // 量子区域: 统一使用 STT-MRAM (量子态持久化)
                REG_QSQL_DATA:      get_storage_class = 3'd0;
                REG_QSQL_CACHE:     get_storage_class = 3'd2; // 缓存用SRAM
                REG_QTX_BUFFER:     get_storage_class = 3'd2;
                REG_QTX_ECC:        get_storage_class = 3'd2;
                REG_QVC_BRANCH:     get_storage_class = 3'd0;
                REG_QVC_LOG:        get_storage_class = 3'd0;
                REG_QPROTO_SESSION: get_storage_class = 3'd2;
                REG_QPROTO_PACKET:  get_storage_class = 3'd2;
                default:            get_storage_class = 3'd0;
            endcase
        end
    endfunction

    function [7:0] get_access_energy;
        input [3:0] region;
        input         is_write;
        begin
            case (region)
                REG_QUANTUM,
                REG_QSQL_DATA,
                REG_QVC_BRANCH,
                REG_QVC_LOG:
                    get_access_energy = is_write ? 8'd45 : 8'd12; // STT写入45pJ, 读12pJ
                REG_WAVE,
                REG_TENSOR:
                    get_access_energy = is_write ? 8'd30 : 8'd8;
                REG_SCHED:
                    get_access_energy = is_write ? 8'd5 : 8'd2;  // SRAM极快
                REG_SYS:
                    get_access_energy = is_write ? 8'd60 : 8'd15;
                REG_IO,
                REG_QSQL_CACHE,
                REG_QTX_BUFFER,
                REG_QTX_ECC,
                REG_QPROTO_SESSION,
                REG_QPROTO_PACKET:
                    get_access_energy = is_write ? 8'd10 : 8'd3;
                default:
                    get_access_energy = 8'd20;
            endcase
        end
    endfunction

    // ═══════════════════════════════════════════
    // 读写状态机 (3周期: ADDR → READ/WRITE → DONE)
    // ═══════════════════════════════════════════
    reg [1:0] state;
    reg [31:0] latch_addr;
    reg [63:0] latch_data;
    reg        latch_read, latch_write, latch_stt;
    reg [3:0]  latch_region;

    localparam S_IDLE   = 2'd0;
    localparam S_ACCESS = 2'd1;
    localparam S_DONE   = 2'd2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= S_IDLE;
            data_out    <= 64'd0;
            done        <= 1'b0;
            region_out  <= 4'd0;
            storage_class <= 3'd0;
            energy_pj   <= 8'd0;
            debug       <= 8'd0;
        end else begin
            done <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (read_en || write_en || stt_write_en) begin
                        latch_addr  <= addr;
                        latch_data  <= data_in;
                        latch_read  <= read_en;
                        latch_write <= write_en | stt_write_en;
                        latch_stt   <= stt_write_en;
                        latch_region<= active_region;
                        region_out  <= active_region;
                        storage_class <= get_storage_class(active_region);
                        state       <= S_ACCESS;
                        debug       <= active_region;
                    end
                end

                S_ACCESS: begin
                    // 根据区域类型确定延迟
                    // STT-MRAM: 3周期, SRAM: 2周期
                    if (latch_region >= REG_QSQL_DATA && latch_region <= REG_QPROTO_PACKET) begin
                        // 量子区域: SRAM缓存 → 2周期
                        if (latch_region == REG_QSQL_CACHE ||
                            latch_region == REG_QTX_BUFFER ||
                            latch_region == REG_QTX_ECC ||
                            latch_region == REG_QPROTO_SESSION ||
                            latch_region == REG_QPROTO_PACKET) begin
                            state <= S_DONE;
                        end else begin
                            // STT-MRAM → 额外1周期
                            state <= S_DONE;  // 简化为同周期完成
                        end
                    end else begin
                        state <= S_DONE;
                    end
                end

                S_DONE: begin
                    if (latch_read) begin
                        // 读操作
                        if (is_quantum_region(latch_region)) begin
                            // 量子区域读
                            data_out <= quantum_mem_bank[get_page_offset(latch_addr, latch_region) % 3328];
                        end else begin
                            // 原有区域读
                            data_out <= mem_bank[get_page_offset(latch_addr, latch_region) % 4096];
                        end
                    end

                    if (latch_write) begin
                        // 写操作 (普通写入)
                        if (is_quantum_region(latch_region)) begin
                            quantum_mem_bank[get_page_offset(latch_addr, latch_region) % 3328] <= latch_data;
                        end else begin
                            mem_bank[get_page_offset(latch_addr, latch_region) % 4096] <= latch_data;
                        end
                    end

                    if (latch_stt) begin
                        // STT写入 (量子态持久化, 需要额外能量)
                        if (is_quantum_region(latch_region)) begin
                            quantum_mem_bank[get_page_offset(latch_addr, latch_region) % 3328] <= latch_data;
                        end
                        energy_pj <= get_access_energy(latch_region, 1'b1) + (stt_spin >> 4);
                    end else begin
                        energy_pj <= get_access_energy(latch_region, latch_write);
                    end

                    done <= 1'b1;
                    state <= S_IDLE;
                end
            endcase
        end
    end

endmodule
