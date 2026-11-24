// ═══════════════════════════════════════════════════════════════
//  testchip_pkg.vh — 16-PCU Testchip 参数包
//
//  基于 qis_rtl/qis_pkg.vh 精简:
//    - PCU 数 = 16 (4x4 mesh)
//    - 5 指令族 (QOP/WOP/MOP/BRH/LSU, 共 17 条), 去除 SEC/POP
//    - 2 CU/PCU (vs 4 CU/PCU production)
//    - 1KB IRAM + 16KB eMRAM (vs 16KB IRAM + 64KB eMRAM production)
//    - 3 端口 NoC router (N/S/Local, 去除 E/W 节省面积)
//
//  用途: PEMQT 论文补强 — 7nm MPW tapeout 候选 testchip
// ═══════════════════════════════════════════════════════════════

`ifndef TESTCHIP_PKG_VH
`define TESTCHIP_PKG_VH

// ── 寄存器宽度 ──
`define TC_GPR_W    32       // GPR 宽度
`define TC_PSI_W    16       // PSI 宽度 (复数 8+8)
`define TC_ACC_W    64       // 累加器宽度
`define TC_PC_W     12       // PC 宽度 (4K 指令空间)
`define TC_BC_W     8        // barrier 计数器

// ── PCU 阵列规模 ──
`define TC_PCU_N    16       // 16 PCU (4x4 mesh)
`define TC_MESH_W   4        // mesh 宽度
`define TC_MESH_H   4        // mesh 高度
`define TC_COORD_W  3        // 坐标位宽 (0..3)

// ── PCU 内部 ──
`define TC_CU_N     2        // 2 CU/PCU (vs 4 production)
`define TC_IRAM_SZ  1024     // 1KB IRAM (256 × 32-bit)
`define TC_IRAM_AW  8        // IRAM 地址宽度 (256 条)
`define TC_EMRAM_SZ 16384    // 16KB eMRAM (4K × 32-bit)
`define TC_EMRAM_AW 12       // eMRAM 地址宽度 (4K 条)

// ── NoC 参数 ──
`define TC_NOC_FLIT_W  32    // 32-bit flit (vs 24-bit production)
`define TC_NOC_VC_N    2     // 2 虚通 (VC0/VC1)
`define TC_NOC_BUF_D   8     // 8 entry buffer
`define TC_NOC_PORT_N  3     // 3 端口 (N/S/Local)
`define TC_NOC_CREDIT  8     // 信用流控初值

// ── 外部 eMRAM 接口 ──
`define TC_EXT_BANK_N  4     // 4 bank
`define TC_EXT_BANK_SZ 1048576 // 1MB/bank

// ── UART 参数 ──
`define TC_UART_BAUD   115200
`define TC_UART_FIFO_D 16    // 16 entry RX/TX FIFO

// ── 指令编码 (高 4 位 = 族, 低 4 位 = 操作) ──
// 17 条指令 (5 族), 去除 SEC/POP/TOP/EMQ/SCALAR
// ── QOP 量子四元 (4 条) ──
`define TC_OP_QQ       8'h00   // QOP 量子四元
`define TC_OP_QFT      8'h04   // QOP 量子傅里叶
`define TC_OP_QWT      8'h08   // QOP 量子小波
`define TC_OP_QENT     8'h0C   // QOP 量子纠缠

// ── WOP 波算子 (4 条) ──
`define TC_OP_WCONV    8'h10   // WOP 波卷积
`define TC_OP_WATT     8'h14   // WOP 波注意力
`define TC_OP_WPOOL    8'h18   // WOP 波池化
`define TC_OP_WNORM    8'h1C   // WOP 波归一化

// ── MOP 矩阵 (4 条) ──
`define TC_OP_MSP      8'h20   // MOP 矩阵分片
`define TC_OP_MRT      8'h24   // MOP MoE 路由
`define TC_OP_MAC      8'h28   // MOP 矩阵乘加
`define TC_OP_MMA      8'h2C   // MOP 矩阵乘累

// ── BRH 分支/跳转 (4 条) ──
`define TC_OP_BEQ      8'h60   // BRH 条件跳转 (rs1==rs2)
`define TC_OP_BNE      8'h64   // BRH 条件跳转 (rs1!=rs2)
`define TC_OP_JMP      8'h68   // BRH 无条件跳转
`define TC_OP_JAL      8'h6C   // BRH 跳转并链接

// ── LSU 加载/存储 (2 条) ──
`define TC_OP_LD       8'h70   // LSU 加载 rd = mem[rs1+imm]
`define TC_OP_ST       8'h74   // LSU 存储 mem[rs1+imm] = rs2

// ── SYS 系统 (3 条, 非核心但必须) ──
`define TC_OP_BARRIER  8'hF0   // SYS 屏障
`define TC_OP_NOP      8'hF1   // SYS 空操作
`define TC_OP_HLT      8'hFF   // SYS 停机

// ── 指令族判断 (高 4 位) ──
`define TC_FAM_QOP     4'h0   // 0x0x
`define TC_FAM_WOP     4'h1   // 0x1x
`define TC_FAM_MOP     4'h2   // 0x2x
`define TC_FAM_BRH     4'h6   // 0x6x
`define TC_FAM_LSU     4'h7   // 0x7x
`define TC_FAM_SYS     4'hF   // 0xFx

// ── 延迟表 (周期, 1 GHz 时钟) ──
`define TC_LAT_QQ      3
`define TC_LAT_QFT     8
`define TC_LAT_QWT     6
`define TC_LAT_QENT    2
`define TC_LAT_WCONV   4
`define TC_LAT_WATT    8
`define TC_LAT_WPOOL   3
`define TC_LAT_WNORM   2
`define TC_LAT_MSP     5
`define TC_LAT_MRT     4
`define TC_LAT_MAC     12
`define TC_LAT_MMA     16
`define TC_LAT_BEQ     1
`define TC_LAT_BNE     1
`define TC_LAT_JMP     1
`define TC_LAT_JAL     1
`define TC_LAT_LD      2
`define TC_LAT_ST      1
`define TC_LAT_BARRIER 1
`define TC_LAT_NOP     1
`define TC_LAT_HLT     1

// ── CU 运算单元 (复数量子化) ──
`define TC_CU_OP_PASS  2'd0   // out = a
`define TC_CU_OP_ADD   2'd1   // out = a + b (complex add)
`define TC_CU_OP_MUL   2'd2   // out = a * b (complex mul, Q8.8)
`define TC_CU_OP_MAX   2'd3   // out = max(|a|, |b|)

// ── 5 级流水线阶段 ──
`define TC_ST_IF       3'd0   // Instruction Fetch
`define TC_ST_ID       3'd1   // Instruction Decode
`define TC_ST_EX       3'd2   // Execute
`define TC_ST_MEM      3'd3   // Memory Access
`define TC_ST_WB       3'd4   // Write Back

// ── JTAG 指令寄存器编码 (IEEE 1149.1) ──
`define TC_JTAG_IR_W       4
`define TC_JTAG_EXTEST     4'b0000
`define TC_JTAG_SAMPLE     4'b0001
`define TC_JTAG_PRELOAD    4'b0010
`define TC_JTAG_BYPASS     4'b1111
`define TC_JTAG_DEBUG      4'b1000   // 自定义: 程序加载 + 调试读

// ── TAP 状态机编码 (16 状态) ──
`define TC_TAP_TEST_LOGIC_RESET   4'd0
`define TC_TAP_RUN_TEST_IDLE      4'd1
`define TC_TAP_SELECT_DR_SCAN     4'd2
`define TC_TAP_CAPTURE_DR         4'd3
`define TC_TAP_SHIFT_DR           4'd4
`define TC_TAP_EXIT1_DR           4'd5
`define TC_TAP_PAUSE_DR           4'd6
`define TC_TAP_EXIT2_DR           4'd7
`define TC_TAP_UPDATE_DR          4'd8
`define TC_TAP_SELECT_IR_SCAN     4'd9
`define TC_TAP_CAPTURE_IR         4'd10
`define TC_TAP_SHIFT_IR           4'd11
`define TC_TAP_EXIT1_IR           4'd12
`define TC_TAP_PAUSE_IR           4'd13
`define TC_TAP_EXIT2_IR           4'd14
`define TC_TAP_UPDATE_IR          4'd15

// ── UART 帧 ──
`define TC_UART_CLK_DIV  8'd217  // 1GHz / (115200 * 4x oversample) ≈ 217
`define TC_UART_SYNC     8'hAA   // host→testchip 同步字

// ── eMRAM bank 选择 ──
`define TC_EMRAM_BANK_AW  2     // 4 bank 选择位

// ── 面积估计 (7nm, μm²) ──
`define TC_AREA_PCU       18000   // 简化 PCU 面积 (vs 31,856 production)
`define TC_AREA_NOC_NODE  850     // 3 端口 NoC 节点
`define TC_AREA_JTAG      1200    // JTAG 控制器
`define TC_AREA_UART      900     // UART + FIFO
`define TC_AREA_PLL       4500    // PLL 占位
`define TC_AREA_EMRAM_IF  1800    // 4-bank eMRAM I/F
`define TC_AREA_PAD       3500    // pad ring 估计

`endif  // TESTCHIP_PKG_VH
