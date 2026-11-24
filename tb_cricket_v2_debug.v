`timescale 1ns / 1ps

module tb_cricket_v2_debug;

    reg        clk;
    reg        rst_n;
    reg  [1:0] prefix_in;
    reg        prefix_valid;
    wire       prefix_ready;
    wire       inst_valid;
    wire [1:0] inst_family;
    wire [2:0] inst_subclass;
    wire [7:0] inst_opA;
    wire [7:0] inst_opB;
    wire [7:0] inst_opC;
    wire [7:0] debug_state;

    cricket_v2 dut (
        .clk(clk), .rst_n(rst_n),
        .prefix_in(prefix_in), .prefix_valid(prefix_valid),
        .prefix_ready(prefix_ready),
        .inst_valid(inst_valid), .inst_family(inst_family),
        .inst_subclass(inst_subclass),
        .inst_opA(inst_opA), .inst_opB(inst_opB), .inst_opC(inst_opC),
        .debug_state(debug_state)
    );

    initial clk = 0;
    always #5 clk = ~clk;

    integer cycle;

    always @(posedge clk) begin
        if (rst_n) cycle <= cycle + 1;
    end

    task feed_2bit;
        input [1:0] bits;
        begin
            prefix_in = bits;
            prefix_valid = 1'b1;
            @(posedge clk);
            while (!prefix_ready) @(posedge clk);
        end
    endtask

    task feed_byte;
        input [7:0] byte_val;
        begin
            feed_2bit(byte_val[7:6]);
            feed_2bit(byte_val[5:4]);
            feed_2bit(byte_val[3:2]);
            feed_2bit(byte_val[1:0]);
        end
    endtask

    always @(posedge clk) begin
        if (inst_valid && rst_n) begin
            $display("[%0d] inst_valid=1 state=%0d family=%0d sub=%0d opA=0x%02x opB=0x%02x opC=0x%02x",
                $time/10, debug_state[3:0], inst_family, inst_subclass,
                inst_opA, inst_opB, inst_opC);
        end
    end

    initial begin
        rst_n = 0;
        prefix_valid = 0;
        prefix_in = 0;
        cycle = 0;
        #20;
        rst_n = 1;
        #10;

        $display("=== Debug: QOP sub=0 q=1 p=0 dim=64 ===");

        feed_byte(8'h04);
        feed_byte(8'h00);
        feed_byte(8'h40);
        feed_byte(8'h00);

        @(posedge clk);
        $display("[%0d] After feed: inst_valid=%0d family=%0d sub=%0d opA=0x%02x opB=0x%02x opC=0x%02x",
            $time/10, inst_valid, inst_family, inst_subclass,
            inst_opA, inst_opB, inst_opC);

        // Wait for inst_valid
        while (!inst_valid) @(posedge clk);
        $display("[%0d] Got inst_valid: family=%0d sub=%0d opA=0x%02x opB=0x%02x opC=0x%02x",
            $time/10, inst_family, inst_subclass,
            inst_opA, inst_opB, inst_opC);

        #100;
        $display("=== Debug: second test sub=1 dim=256 ===");

        feed_byte(8'h15);
        feed_byte(8'h01);
        feed_byte(8'h00);
        feed_byte(8'h00);

        while (!inst_valid) @(posedge clk);
        $display("[%0d] Got inst_valid: family=%0d sub=%0d opA=0x%02x opB=0x%02x opC=0x%02x",
            $time/10, inst_family, inst_subclass,
            inst_opA, inst_opB, inst_opC);

        #100;
        $finish;
    end

endmodule