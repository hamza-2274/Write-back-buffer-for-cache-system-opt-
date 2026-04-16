`include "transaction.sv"
class driver;
    mailbox #(transaction) gen2drv;
    mailbox #(bit) drv_done_gen;
    mailbox #(bit) drv_done_mon;

    virtual cache_interface vif;

    function new(virtual cache_interface vif,mailbox #(transaction) gen2drv,mailbox #(bit) drv_done_gen,mailbox #(bit) drv_done_mon);
        this.vif=vif;
        this.gen2drv=gen2drv;
        this.drv_done_gen=drv_done_gen;
        this.drv_done_mon=drv_done_mon;
    endfunction


    task drv_run();
        transaction tr;

        forever begin
            gen2drv.get(tr);
            @(posedge vif.clk);
            vif.write_req                =tr.write_req;
            vif.read_req                 =tr.read_req;
            vif.flush_req                =tr.flush_req;
            vif.address                  =tr.address;
            vif.cpu_to_cache_data        =tr.cpu_to_cache_data;


            repeat (2) @(posedge vif.clk);
            vif.read_req = 0;
            vif.write_req = 0;
            vif.flush_req = 0;

            drv_done_gen.put(1);
            drv_done_mon.put(1);
            
            tr.display("DRV");
        end
    endtask
endclass