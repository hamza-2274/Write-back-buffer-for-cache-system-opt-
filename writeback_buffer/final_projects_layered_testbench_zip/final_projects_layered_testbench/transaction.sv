`ifndef TRANSACTION_SV
`define TRANSACTION_SV

class transaction;     

    string tag = "";

    // ========================================================================
    //                  CPU <--> CACHE INTERFACE SIGNALS
    // ========================================================================
    rand bit        write_req;
    rand bit        read_req;
    rand bit        flush_req;

    rand logic [31:0] address;
    rand logic [31:0] cpu_to_cache_data;

    // Returned / observed signals
    logic [31:0] cache_to_cpu_data;
    logic        stall;
    logic        flush_done;

    // ========================================================================
    //                  CACHE <--> MAIN MEMORY INTERFACE
    // ========================================================================
    logic [255:0] main_mem_to_cache_data;

    // ========================================================================
    //                  WBB <--> MEMORY INTERFACE
    // ========================================================================
    logic        bus_free;
    logic        mem_ack;

    // ========================================================================
    //                  CACHE <--> WBB SNOOP INTERFACE
    // ========================================================================
    logic         wb_check_rq;             
    logic [31:0]  wb_check_addr;            
    logic         wb_check_hit;             
    logic [255:0] wb_check_data; 

    // Dummy/monitor signal
    bit           wb_valid;

    // ========================================================================
    //                  CONTROL FIELDS (set by generator)
    // ========================================================================
    string   scenario_type      = "normal";     // "normal", "conflict_hammer", "merge_stress", "flush_stress", "wbb_fill"
    int      target_cache_set   = -1;           // -1 = no force, else force address[11:5]
    real     read_ratio         = 0.5;          // 0.0 = all writes, 1.0 = all reads
    bit      favor_spatial_loc  = 1;            // enable spatial locality

    // Used by spatial locality constraint
    static logic [31:0] previous_addr = 0;

    // ========================================================================
    //                          CONSTRAINTS
    // ========================================================================

    // 1. Only one request type can be active at a time
    constraint req_exclusive_c {
        read_req + write_req + flush_req == 1;
        soft flush_req == 0;                        // flush rare unless forced
    }

    // 2. Address constrained to 64 KiB memory space (0 to 0xFFFF)
    constraint addr_range_64KiB_c {
        address inside {[32'h0000_0000 : 32'h0000_FFFF]};
        address[1:0] == 2'b00;                      // word-aligned (32-bit accesses)
    }

    // 3. Conflict control – force all transactions to one specific cache set
    constraint conflict_control_c {
        if (target_cache_set != -1) {
            address[11:5] == target_cache_set;
        }
    }

    // 4. Spatial locality – same cache line more often
    constraint spatial_locality_c {
        if (favor_spatial_loc) {
            address[31:5] dist {
                previous_addr[31:5] := 95,   // 80% same line — strong but not extreme
                [0:2047]            := 20    // 20% jump to different line
            };
        }
    }

    // 5. Read vs Write ratio – controlled by read_ratio field
    constraint rw_ratio_c {
        solve read_req before write_req;
        read_req dist {
            1 := int'(read_ratio * 100),
            0 := int'((1.0 - read_ratio) * 100)
        };
    }

    // 6. Flush is rare by default
    constraint flush_rare_default_c {
        flush_req dist {0 := 95, 1 := 5};
    }

    // 7. Flush stress mode – high flush probability
    constraint flush_scenario_c {
        if (scenario_type == "flush_stress") {
            flush_req dist {1 := 40, 0 := 60};
            read_req  == 0;
            write_req == 0;
        }
    }

    // 8. Merge stress mode – repeated writes to same **set** (fixed to avoid conflict)
    constraint merge_stress_c {
        if (scenario_type == "merge_stress") {
            address[11:5] == previous_addr[11:5];   // same set → high merge chance
            write_req == 1;
            flush_req == 0;
        }
    }

    // 9. Favor writes during merge stress
    constraint post_miss_write_c {
        if (scenario_type == "merge_stress") {
            write_req dist {1 := 80, 0 := 20};
        }
    }

    // 10. Eviction hammer mode – concentrate on few sets
    constraint eviction_hammer_c {
        if (scenario_type == "conflict_hammer") {
            address[11:5] inside {[0:15]};      // only first 16 sets
        }
    }

    // 11. Prevent illegal flush + read/write combination
    constraint no_mixed_flush_c {
        !(flush_req && (read_req || write_req));
    }

    // 12. Avoid trivial / debug-unfriendly data patterns
    constraint data_reasonable_c {
        soft cpu_to_cache_data != 32'h0000_0000;
        soft cpu_to_cache_data != 32'hFFFF_FFFF;
    }

    // ========================================================================
    //                          METHODS
    // ========================================================================

    function new(string name = "transaction");
        tag = name;
    endfunction

    // Update previous address for next transaction's spatial constraint
    function void post_randomize();
        previous_addr = address;
    endfunction

    // Display function – improved formatting
    task display(string prefix = "TR");
        string req;
        if (flush_req)      req = "FLUSH";
        else if (read_req)  req = "READ";
        else                req = "WRITE";

        $display("[%s] %s @ %h = %h   (set=%0d)   scenario=%s",
                 prefix, req, address, cpu_to_cache_data,
                 address[11:5], scenario_type);

        if (wb_valid)
            $display("       WBB snoop: rq=%0b addr=%h hit=%0b data=%h",
                     wb_check_rq, wb_check_addr, wb_check_hit, wb_check_data);
    endtask

endclass

`endif














/*
`ifndef TRANSACTION_SV
`define TRANSACTION_SV
class transaction;     

    string tag = "";

    //======================== CPU <--> CACHE ===========================
    rand bit write_req;
    rand bit read_req;
    rand bit flush_req;
    rand logic [31:0] address;
    rand logic [31:0] cpu_to_cache_data;

    logic [31:0] cache_to_cpu_data;
    logic stall;
    logic flush_done;

    //======================== CACHE <--> MEM ==========================
    logic [255:0] main_mem_to_cache_data;
    //====================== WBB <--> MEM ==============================
    logic bus_free;
    logic mem_ack;
    //====================== CACHE <--> WBB =============================
    logic         wb_check_rq;             
    logic [31:0]  wb_check_addr;            
    logic         wb_check_hit;             
    logic [255:0] wb_check_data; 

    //============== dummy signal to be observed in monitor =============
    bit        wb_valid; 








    //===================================================================================
    //================================= CONSTRAINED =====================================
    //===================================================================================


    // internals constrained variables

    int      target_cache_set   = -1;           // -1 = no force, else force address[11:5] to this set
    bit      favor_spatial_loc  = 1; 

    // Previous transaction address (for spatial locality constraint)
    static logic [31:0] previous_addr = 0;














    // -------------------------------------------------------------------------
    // Core legality constraints (always active)
    // -------------------------------------------------------------------------


    // 1. Only 1 req should be active at a time and flush can be overriden in generator based on necessity.
    constraint req_exclusive_c {
        read_req + write_req + flush_req == 1;      // exactly one request type
        soft flush_req == 0;                        // flush is rare unless forced
    }




    // -------------------------------------------------------------------------
    // Address constraints
    // -------------------------------------------------------------------------


    // 2. address should be in meaningfull range from (0 - 64 Kib) 
    constraint addr_range_c {
    address inside {[32'h0000_0000 : 32'h0000_FFFF]};  // exactly 64 KiB (0 to 65535)
    // Keep word alignment 
    address[1:0] == 2'b00;
    }
     
    // 3. Control conflict rate
    constraint conflict_control_c {
        if (target_cache_set != -1) {
            address[11:5] == target_cache_set;
        }
    }

    // 4. spatial_locality_c
    constraint spatial_locality_c {
        if (favor_spatial_loc) {
            address[11:6] dist { previous_addr[11:6] := 70, [0:63] := 30 };  // same line 70%
        }
    }





    //===================================================================================
    //================================= END CONSTRAINED Section =========================
    //===================================================================================




                    // ================================================
                    // ================ Display task ==================
                    // ================================================

    task display(string name="TR");
        $display("[%s] write_req=%0b read_req=%0b flush_req=%0b addr=%0h cpu_data=%0h cache_to_cpu=%0h stall=%0b flush_done=%0b",
                 name, write_req, read_req, flush_req, address, cpu_to_cache_data, cache_to_cpu_data, stall, flush_done);
        if (wb_valid)
            $display("[%s] WBB snoop: rq=%0b addr=%0h hit=%0b data=%0h", name, wb_check_rq, wb_check_addr, wb_check_hit, wb_check_data);
    endtask


endclass
`endif
*/