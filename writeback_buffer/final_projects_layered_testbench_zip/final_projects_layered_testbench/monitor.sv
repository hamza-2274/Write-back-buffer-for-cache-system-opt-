`include "transaction.sv"

class monitor;

    // -----------------------------------
    // SEPARATE MAILBOXES for different transaction types
    // -----------------------------------
    mailbox #(transaction) mon2scr_cpu;    // CPU transactions
    mailbox #(transaction) mon2scr_wbb;    // WBB snoop transactions
    mailbox #(bit)         drv_done_mon;   // Driver completion

    // -----------------------------------
    // Virtual Interface
    // -----------------------------------
    virtual cache_interface vif;
    
    // -----------------------------------
    // Debug counters
    // -----------------------------------
    int cpu_trans_count = 0;
    int wbb_trans_count = 0;

    // -----------------------------------
    // Constructor
    // -----------------------------------
    function new(
        virtual cache_interface vif,
        mailbox #(transaction) mon2scr_cpu,
        mailbox #(transaction) mon2scr_wbb,
        mailbox #(bit) drv_done_mon
    );
        this.vif           = vif;
        this.mon2scr_cpu   = mon2scr_cpu;
        this.mon2scr_wbb   = mon2scr_wbb;
        this.drv_done_mon  = drv_done_mon;
        this.cpu_trans_count = 0;
        this.wbb_trans_count = 0;
    endfunction

    // -----------------------------------
    // Main Monitor Task
    // -----------------------------------
    task mon_run();
        //$display("[MON] Starting all monitor threads");
        fork
            monitor_cpu_side();
            monitor_wbb_snoop();
        join_any
    endtask

    // ============================================================
    // THREAD 1: CPU <-> Cache interface monitoring
    // ============================================================
task monitor_cpu_side();
    forever begin
        transaction tr;
        @(posedge vif.clk);  
        
        // Wait for new request
        if (!vif.rst && (vif.read_req || vif.write_req || vif.flush_req)) begin

            // Save initial request info
            bit current_read = vif.read_req;
            bit current_write = vif.write_req;
            bit current_flush = vif.flush_req;
            bit [31:0] current_addr = vif.address;
            bit [31:0] current_cpu_data = vif.cpu_to_cache_data;

            // Wait for transaction completion (stall to go low)
            wait (vif.stall == 1'b1);
            wait (vif.stall == 1'b0);
            
            // Now create transaction with COMPLETE information
            tr = new();

            tr.mem_ack = vif.mem_ack;
            tr.bus_free = vif.bus_free;
            //$display(" [MON] tr.buss_free=%0b  mem_ack=%0b",tr.bus_free,tr.mem_ack);
        
            // Use the ORIGINAL request signals (captured at start)
            tr.read_req = current_read;
            tr.write_req = current_write;
            tr.flush_req = current_flush;
            tr.address = current_addr;
            tr.cpu_to_cache_data = current_cpu_data;
        
            // Capture response signals NOW (after stall clears)
            tr.cache_to_cpu_data = vif.cache_to_cpu_data;
            tr.stall = vif.stall;  // Should be 0 now
            //$display("[DEBUG] stall=%0b, time=%0t", vif.stall, $time);
            tr.flush_done = vif.flush_done;
            tr.main_mem_to_cache_data = vif.main_mem_to_cache_data;
            
            cpu_trans_count++;
            mon2scr_cpu.put(tr);
            drv_done_mon.put(1'b1);
            tr.display("MON");
            @(posedge vif.clk);
        end
    end
endtask


    task monitor_wbb_snoop();
    int local_cycle_count = 0;
    
    //$display("[MON][WBB] WBB snoop monitor thread STARTED");
    
    forever begin
        transaction tr;
        @(posedge vif.clk);
        local_cycle_count++;
        
        // Capture when wb_check_rq is 1
        if (vif.wb_check_rq == 1'b1) begin
            wbb_trans_count++;
            
            tr = new();
            tr.wb_check_rq = 1'b1;
            tr.wb_check_addr = vif.wb_check_addr;
            tr.wb_check_hit = vif.wb_check_hit;
            tr.wb_check_data = vif.wb_check_data;
            
            // Capture current CPU state for context
            tr.address = vif.address;
            tr.read_req = vif.read_req;
            tr.write_req = vif.write_req;
            
            mon2scr_wbb.put(tr);
            drv_done_mon.put(1'b1);
            tr.display("MON");
        end
    end
endtask
endclass