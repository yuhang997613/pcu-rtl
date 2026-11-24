# cru_fpga_top.xdc — Weave Summer FPGA 约束文件
# 目标: KV260 (xczu7ev) / 通用 Xilinx 7-series +
#
# 端口映射:
#   clk_100m    → 板上 100MHz 晶振
#   btn_reset   → 用户按钮 (低有效)
#   uart_rx/tx  → PMOD/UART 串口
#   sw[1:0]     → DIP 开关
#   led[3:0]    → LED 指示灯
#   gpio_debug[7:0] → GPIO 调试输出

# ── 时钟约束 ──
create_clock -period 10.000 -name sys_clk [get_ports clk_100m]
set_clock_uncertainty 0.200 -setup [get_clocks sys_clk]
set_clock_uncertainty 0.100 -hold  [get_clocks sys_clk]

# ── 输入延迟 ──
set_input_delay -clock sys_clk -max 2.000 [get_ports {uart_rx}]
set_input_delay -clock sys_clk -min 0.500 [get_ports {uart_rx}]
set_input_delay -clock sys_clk -max 3.000 [get_ports {sw[*]}]
set_input_delay -clock sys_clk -min 0.500 [get_ports {sw[*]}]
set_input_delay -clock sys_clk -max 3.000 [get_ports btn_reset]

# ── 输出延迟 ──
set_output_delay -clock sys_clk -max 3.000 [get_ports {uart_tx}]
set_output_delay -clock sys_clk -min 0.500 [get_ports {uart_tx}]
set_output_delay -clock sys_clk -max 3.000 [get_ports {led[*]}]
set_output_delay -clock sys_clk -min 0.500 [get_ports {led[*]}]
set_output_delay -clock sys_clk -max 3.000 [get_ports {gpio_debug[*]}]

# ── UART 异步处理 ──
set_false_path -from [get_ports uart_rx]
set_false_path -to   [get_ports uart_tx]

# ── 关键路径约束 ──
# uart_qis_bridge → cru_chip (nibble 至 decode path)
set_max_delay -datapath_only -from [get_cells u_bridge/*] -to [get_cells u_chip/*] 5.000

# cru_chip pipeline: DECODE → BARRIER → TUNNEL → COMPUTE → SCHEDULE
set_max_delay -datapath_only -from [get_cells u_chip/*] -to [get_cells u_chip/*] 8.000

# ── 跨时钟域忽略 ──
# 所有模块共享 clk，此处为安全声明
set_false_path -from [get_ports btn_reset]

# ── 综合选项 ──
set_property PACKAGE_PIN U18 [get_ports clk_100m]       ;# 根据实际板卡调整
set_property IOSTANDARD LVCMOS33 [get_ports clk_100m]

set_property PACKAGE_PIN K19 [get_ports btn_reset]       ;# 板上复位按钮
set_property IOSTANDARD LVCMOS33 [get_ports btn_reset]

set_property PACKAGE_PIN G20 [get_ports uart_rx]         ;# UART RX
set_property IOSTANDARD LVCMOS33 [get_ports uart_rx]
set_property PACKAGE_PIN F21 [get_ports uart_tx]         ;# UART TX
set_property IOSTANDARD LVCMOS33 [get_ports uart_tx]

set_property PACKAGE_PIN C19 [get_ports {sw[0]}]         ;# DIP 0
set_property PACKAGE_PIN D19 [get_ports {sw[1]}]         ;# DIP 1
set_property IOSTANDARD LVCMOS33 [get_ports {sw[*]}]

set_property PACKAGE_PIN R14 [get_ports {led[0]}]        ;# LED 0 (HB)
set_property PACKAGE_PIN P14 [get_ports {led[1]}]        ;# LED 1 (reset)
set_property PACKAGE_PIN N16 [get_ports {led[2]}]        ;# LED 2 (chip_done)
set_property PACKAGE_PIN M16 [get_ports {led[3]}]        ;# LED 3 (qis_sent)
set_property IOSTANDARD LVCMOS33 [get_ports {led[*]}]

set_property PACKAGE_PIN A14 [get_ports {gpio_debug[0]}]
set_property PACKAGE_PIN A15 [get_ports {gpio_debug[1]}]
set_property PACKAGE_PIN B14 [get_ports {gpio_debug[2]}]
set_property PACKAGE_PIN B15 [get_ports {gpio_debug[3]}]
set_property PACKAGE_PIN C14 [get_ports {gpio_debug[4]}]
set_property PACKAGE_PIN C15 [get_ports {gpio_debug[5]}]
set_property PACKAGE_PIN D14 [get_ports {gpio_debug[6]}]
set_property PACKAGE_PIN D15 [get_ports {gpio_debug[7]}]
set_property IOSTANDARD LVCMOS33 [get_ports {gpio_debug[*]}]

# ── UART 引脚约束 ──
set_property SLEW SLOW [get_ports uart_tx]
set_property DRIVE 8    [get_ports uart_tx]
set_property PULLUP TRUE [get_ports uart_rx]

# ── 综合策略 ──
set_property STRATEGY "Performance_ExplorePostRoutePhysOpt" [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY rebuilt [get_runs synth_1]