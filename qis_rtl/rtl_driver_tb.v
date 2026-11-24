// rtl_driver_tb.v — 参数化 RTL 驱动 testbench
// 用法: iverilog -g2012 -o rtl_driver.vvp rtl_driver_tb.v qis_*.v
//        vvp rtl_driver.vvp  (程序来自 rtl_prog.mem, 每行 32-bit hex)
// 输出: 单行 "RESULT: ..." 供 Python 解析 (RTL 驱动桥)
`timescale 1ns/1ps
`include "qis_pkg.vh"

module rtl_driver_tb;

    reg clk = 0;
    reg rst_n = 0;

    reg                    prog_we = 0;
    reg  [7:0]             prog_addr = 0;
    reg  [`QIS_GPR_W-1:0]  prog_wdata = 0;
    reg  [3:0]             prog_pcu_id = 0;

    wire [`QIS_PCU_N-1:0] barrier_arrived;
    wire [7:0]             barrier_cnt;
    wire [31:0]            dbg_reg_val;
    wire [15:0]            dbg_psi_val;
    wire [63:0]            dbg_acc_val;
    wire [7:0]             dbg_pc_val;
    wire [15:0]            dbg_hlt_pc;
    wire                   dbg_halted;
    wire                   halted;

    qis_top u_dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .prog_we        (prog_we),
        .prog_addr      (prog_addr),
        .prog_wdata     (prog_wdata),
        .prog_pcu_id    (prog_pcu_id),
        .barrier_arrived(barrier_arrived),
        .barrier_cnt    (barrier_cnt),
        .dbg_pcu_id     (4'd0),
        .dbg_reg_id     (4'd0),
        .dbg_reg_val    (dbg_reg_val),
        .dbg_psi_val    (dbg_psi_val),
        .dbg_acc_val    (dbg_acc_val),
        .dbg_pc_val     (dbg_pc_val),
        .dbg_hlt_pc     (dbg_hlt_pc),
        .dbg_halted     (dbg_halted),
        .halted         (halted)
    );

    integer i;
    integer n_insts;
    reg [31:0] prog_mem [0:255];
    integer cycle_count = 0;
    integer halt_cycle = 0;

    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (rst_n) cycle_count = cycle_count + 1;
        if (cycle_count > 2000) begin
            $display("RESULT: n_insts=%0d pc=0x%02h halted=%b barrier=%0d acc=0x%016h cycles=%0d",
                     n_insts, dbg_pc_val, halted, barrier_cnt, dbg_acc_val, cycle_count);
            $finish;
        end
    end

    initial begin
        $dumpfile("rtl_driver.vcd");
        $dumpvars(0, rtl_driver_tb);
        n_insts = 0;
        for (i = 0; i < 256; i = i + 1)
            prog_mem[i] = 32'hFFFFFFFF;
        $readmemh("rtl_prog.mem", prog_mem);
        for (i = 0; i < 256; i = i + 1) begin
            if (prog_mem[i] !== 32'hFFFFFFFF)
                n_insts = i + 1;
        end
        rst_n = 0;
        prog_we = 0;
        prog_addr = 0;
        prog_wdata = 0;
        prog_pcu_id = 0;
        #20;
        for (i = 0; i < n_insts; i = i + 1) begin
            @(posedge clk);
            prog_we    <= 1;
            prog_addr  <= i[7:0];
            prog_wdata <= prog_mem[i];
            @(posedge clk);
            prog_we    <= 0;
        end
        #20;
        rst_n = 1;
        $display("[RTL] program=%0d insts loaded, execution starts", n_insts);
        wait (halted);
        halt_cycle = cycle_count;
        repeat (6) @(posedge clk);   // let HLT reach WB so hlt_pc_reg is captured
        $write("STATE: n_insts=%0d hlt_pc=0x%04h pc=0x%02h halted=%b barrier=%0d cycles=%0d acc=0x%016h",
               n_insts, dbg_hlt_pc, dbg_pc_val, halted, barrier_cnt, halt_cycle, dbg_acc_val);
        for (i = 0; i < 16; i = i + 1)
            $write(" gpr%d=0x%08h", i, u_dut.gpr_dumps[0][i*32 +: 32]);
        for (i = 0; i < 16; i = i + 1)
            $write(" psi_re%d=0x%04h", i, u_dut.psi_dumps[0][i*16 +: 16]);
        for (i = 0; i < 16; i = i + 1)
            $write(" psi_im%d=0x%04h", i, u_dut.psi_dumps[0][256+i*16 +: 16]);
        $write("\n");
        $display("RESULT: n_insts=%0d pc=0x%02h halted=%b barrier=%0d acc=0x%016h cycles=%0d",
                 n_insts, dbg_pc_val, halted, barrier_cnt, dbg_acc_val, cycle_count);
        $finish;
    end

endmodule
