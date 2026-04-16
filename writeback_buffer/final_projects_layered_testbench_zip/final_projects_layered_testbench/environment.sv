`include "transaction.sv"
`include "generator.sv"
`include "driver.sv"
`include "monitor.sv"
`include "scoreboard.sv"

class environment;

    mailbox #(transaction) gen2drv,mon2scr_wbb,mon2scr_cpu,mon2scr;
    mailbox #(bit) drv_done_gen,drv_done_mon;

    virtual cache_interface vif;

    generator gen;
    driver drv;
    monitor mon;
    scoreboard scr;

    function new(virtual cache_interface vif);
        this.vif=vif;

        gen2drv=new();
        mon2scr=new();
        mon2scr_cpu=new();
        mon2scr_wbb=new();
        drv_done_gen=new();
        drv_done_mon=new();

        gen=new(gen2drv,drv_done_gen,vif);
        drv=new(vif,gen2drv,drv_done_gen,drv_done_mon);
        mon=new(vif,mon2scr_cpu,mon2scr_wbb,drv_done_mon);
        scr=new(mon2scr_cpu,mon2scr_wbb,vif);
    endfunction


    task env_run();
        fork
            gen.gen_run();
            drv.drv_run();
            mon.mon_run();
            scr.scr_run();
        join_none
    endtask
endclass