`include "environment.sv"
program automatic test(cache_interface vif);
environment env;

initial begin
    env=new(vif);
    env.env_run();
    wait (env.gen.trans_count > 10000);
    env.scr.report_coverage();
    #50;
    $finish;
end
endprogram