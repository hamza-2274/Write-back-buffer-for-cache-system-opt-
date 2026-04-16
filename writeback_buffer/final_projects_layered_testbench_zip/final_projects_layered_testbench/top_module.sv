`include "programe_automatic.sv"
module tetbench_top;

    logic clk;
    logic rst;


    initial begin
        clk=0;
        forever #5 clk=~clk;
    end

    cache_interface cif();
    assign cif.clk = clk;

    system_top dut(
        .clk(clk),
        .rst(rst),
        .cif(cif)
    );

    test t1(cif);


    initial begin
        cif.rst=1;
        #10;
        cif.rst=0;
    end

endmodule