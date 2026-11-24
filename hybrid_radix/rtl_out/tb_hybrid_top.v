// tb_hybrid_top.v - unified super-radix top testbench
`timescale 1ns/1ps
`include "hybrid_radix_pkg.vh"

module tb_hybrid_top;
    reg clk = 0;
    reg rst_n = 0;
    reg [3:0] op = 0;
    reg [6*8-1:0] a = 0;
    reg [6*8-1:0] b = 0;
    reg [5:0] scalar = 0;
    wire [6*8-1:0] result;
    wire [5:0] carry_out;
    wire done;

    wire pe;
    wire [1:0] pt;
    wire pm;
    wire [1:0] pp;
    wire [5:0] pack_d;
    sd_pack u_pack (.e(1'b1), .t(2'd2), .m(1'b1), .p(2'd3), .d(pack_d));
    sd_unpack u_unpack (.d(pack_d), .e(pe), .t(pt), .m(pm), .p(pp));

    reg [8-1:0] e_dom;
    reg [16-1:0] t_dom;
    reg [8-1:0] m_dom;
    reg [16-1:0] p_dom;
    wire [48-1:0] stream;
    sd_align #(.N(8)) u_align (
        .e_dom(e_dom), .t_dom(t_dom), .m_dom(m_dom), .p_dom(p_dom),
        .stream(stream));

    qis_hybrid_top #(.N(8)) u_top (
        .clk(clk), .rst_n(rst_n), .op(op),
        .a(a), .b(b), .scalar(scalar),
        .result(result), .carry_out(carry_out), .done(done));

    always #5 clk = ~clk;

    integer errors = 0;

    task check(input [255:0] name, input cond);
        begin
            if (cond) $display("  [PASS] %0s", name);
            else begin $display("  [FAIL] %0s", name); errors = errors + 1; end
        end
    endtask

    initial begin
        #20 rst_n = 1;
        #10;
        check("pack(1,2,1,3)=47", pack_d == 6'd47);
        check("unpack(47)=(1,2,1,3)", pe == 1 && pt == 2 && pm == 1 && pp == 3);

        // ADD: A=12345=[9,17,5,0...], B=6789=[21,45,2,0...]
        a = {8{6'd0}};
        a[5:0]   = 6'd9;
        a[11:6]  = 6'd17;
        a[17:12] = 6'd5;
        b = {8{6'd0}};
        b[5:0]   = 6'd21;
        b[11:6]  = 6'd45;
        b[17:12] = 6'd2;
        op = 4'd1;
        #20;
        check("ADD sd[0]=30", result[5:0] == 6'd30);
        check("ADD sd[1]=14", result[11:6] == 6'd14);
        check("ADD sd[2]=8",  result[17:12] == 6'd8);
        check("ADD carry=0", carry_out == 0);

        // MUL: A x 7
        op = 4'd2; scalar = 6'd7;
        #20;
        check("MUL sd[0]=15", result[5:0] == 6'd15);
        check("MUL sd[1]=24", result[11:6] == 6'd24);
        check("MUL sd[2]=37", result[17:12] == 6'd37);

        // MAX: sd-wise max
        op = 4'd3;
        #20;
        check("MAX sd[0]=21", result[5:0] == 6'd21);
        check("MAX sd[1]=45", result[11:6] == 6'd45);
        check("MAX sd[2]=5",  result[17:12] == 6'd5);

        // align: 42 -> sd[0]=pack(E0=0,T0=0,M0=0,P0=2)=24, sd[1]=pack(1,2,1,2)=35
        // 逐位赋值 (LSB 在前: k=0 是 bit 0)
        e_dom = 0; e_dom[0]=0; e_dom[1]=1; e_dom[2]=0; e_dom[3]=1; e_dom[4]=0; e_dom[5]=1; e_dom[6]=0; e_dom[7]=0;
        t_dom = 0; t_dom[1:0]=2'd0; t_dom[3:2]=2'd2; t_dom[5:4]=2'd1; t_dom[7:6]=2'd1; t_dom[9:8]=2'd0; t_dom[11:10]=2'd0;
        m_dom = 0; m_dom[0]=0; m_dom[1]=1; m_dom[2]=0; m_dom[3]=1; m_dom[4]=0; m_dom[5]=1; m_dom[6]=0; m_dom[7]=0;
        p_dom = 0; p_dom[1:0]=2'd2; p_dom[3:2]=2'd2; p_dom[5:4]=2'd2; p_dom[7:6]=2'd0;
        #20;
        check("align sd[0]=24", stream[5:0] == 6'd24);
        check("align sd[1]=35", stream[11:6] == 6'd35);

        if (errors == 0) $display("  [TB] ALL TESTS PASSED");
        else $display("  [TB] %0d ERRORS", errors);
        $finish;
    end
endmodule
