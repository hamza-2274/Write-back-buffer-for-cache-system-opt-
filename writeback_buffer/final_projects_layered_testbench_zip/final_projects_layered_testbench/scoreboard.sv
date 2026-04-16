`include "transaction.sv"

class scoreboard;
    
    //------------------- TWO SEPARATE MAILBOXES ------------------------
    mailbox #(transaction) mon2scr_cpu;    // CPU transactions
    mailbox #(transaction) mon2scr_wbb;    // WBB transactions

    //------------------- Interface -----------------------
    virtual cache_interface vif;

    //---------------------- Success/Failure ---------------
    int success,failure;
    int cpu_trans_count = 0;
    int wbb_trans_count = 0;

    //------------------- Reference model signals -------------------------
    logic [255:0] data_storage [0:127];
    logic [19:0] tag_storage [0:127]; 
    logic valid_storage [0:127]; 
    logic dirty_storage [0:127]; 

    logic hit;
    logic miss;

    logic [31:0]  cache_to_cpu_data_expected;
    logic [255:0] cache_to_main_mem_data_expected; 
    logic flush_done_expected;
    logic read_mem_req_expected;
    logic write_mem_req_expected;
    logic [31:0] cpu_to_cache_data_expected;
    logic wb_full_expected;


    // ----------------- WBB Reference model storages -----------------------
    localparam WBB_DEPTH = 8;
    logic [31:0]  wbb_addr [0:WBB_DEPTH-1];
    logic [255:0] wbb_data [0:WBB_DEPTH-1];
    logic [31:0]  wbb_be   [0:WBB_DEPTH-1];
    logic         wbb_valid[0:WBB_DEPTH-1];
    logic [2:0]   wbb_wp = 0;      // Write pointer (0-7)
    logic [2:0]   wbb_rp = 0;      // Read pointer (0-7)
    logic [3:0]   wbb_count = 0;   // Number of valid entries (0-8)

    int hit_idx;
    bit wb_inflight;


    // ------------------------------- Remove entry signals ------------------
    logic [31:0]       pop_addr;
    logic [255:0]      pop_data;
    logic [31:0]       pop_be;
    logic [31:0]       addr_to_mem;
    logic [255:0]      data_to_mem;
    logic [31:0]       be_to_mem;

    // ------------------------ Internalaly prepared signals ------------------
    logic [31:0] evicted_block_addr;
    logic [255:0] evicted_data;
    logic [31:0] evicted_be;

    int word_offset;
    int bit_offset;
    int byte_offset;
    int search_idx;
    int logical_idx;


    //------------------- PENDING TRANSACTION BUFFERS -------------------------
    // Store CPU transactions waiting for WBB response
    transaction pending_cpu_trans[$];
    // Store WBB responses waiting for CPU transaction  
    transaction pending_wbb_trans[$];



covergroup cg_cache_operations with function sample(
    bit         read_req,
    bit         write_req,
    bit         flush_req,
    bit         flush_done,
    logic [31:0] addr,
    bit         wb_check_rq,
    bit         wb_check_hit,
    bit         hit_val,
    bit         miss_val,
    bit         line_valid,
    bit         line_dirty
);
    option.name       = "cg_cache_operations";
    option.per_instance = 1;
    option.at_least   = 3;

    cp_req_type: coverpoint {read_req, write_req, flush_req} {
        bins read   = {3'b100};
        bins write  = {3'b010};
        bins flush  = {3'b001};
        bins idle   = {3'b000};
    }

    cp_hit_miss: coverpoint hit_val {
        bins hit  = {1};
        bins miss = {0};
    }

    cp_miss_type: coverpoint {miss_val, line_valid, line_dirty} iff (miss_val) {
        bins cold_miss           = {3'b100};
        bins conflict_clean      = {3'b101};
        bins conflict_dirty      = {3'b111};
    }

    cp_wb_triggered: coverpoint line_dirty iff (miss_val && line_valid && !flush_req);

    cp_wbb_hit:        coverpoint wb_check_hit iff (wb_check_rq);
    cp_wbb_merge_write: coverpoint (wb_check_hit && write_req) iff (wb_check_rq);

    cp_flush:      coverpoint flush_req;
    cp_flush_done: coverpoint flush_done iff (flush_req);

    cp_offset: coverpoint addr[4:2] {
        bins all_words[] = {0,1,2,3,4,5,6,7};
    }

    cr_hitmiss_x_req:     cross cp_hit_miss, cp_req_type;
    cr_miss_type_x_req:   cross cp_miss_type, cp_req_type;
    cr_wbb_x_write:       cross cp_wbb_hit,   cp_req_type;
endgroup : cg_cache_operations


covergroup cg_wbb_state with function sample(
    logic [3:0] count,
    logic [2:0] wp,
    logic [2:0] rp,
    bit         inflight
);
    option.name       = "cg_wbb_state";
    option.per_instance = 1;

    cp_count: coverpoint count {
        bins empty       = {0};
        bins partial     = {[1:6]};
        bins almost_full = {7};
        bins full        = {8};
    }

    cp_wp: coverpoint wp;
    cp_rp: coverpoint rp;
    cp_inflight: coverpoint inflight;

    cr_fullness_x_inflight: cross cp_count, cp_inflight;
endgroup : cg_wbb_state



    //---------------------------- CONSTRUCTOR ----------------------------
    function new(mailbox #(transaction) mon2scr_cpu, mailbox #(transaction) mon2scr_wbb, virtual cache_interface vif);
        this.vif = vif;
        this.mon2scr_cpu = mon2scr_cpu;
        this.mon2scr_wbb = mon2scr_wbb;

         // Initialize WBB circular buffer
        for (int i = 0; i < 8; i++) begin
            wbb_addr[i] = '0;
            wbb_data[i] = '0;
            wbb_be[i]   = '0;
            wbb_valid[i] = 1'b0;
        end
        wbb_wp = 0;
        wbb_rp = 0;
        wbb_count = 0;


        //cache storages initialization
        for (int i = 0; i < 128; i++) begin
            valid_storage[i] = 0;
            dirty_storage[i] = 0;
            tag_storage[i]   = '0;
            data_storage[i]  = '0;
        end

        //internal signals initializations
        
        hit_idx                    = -1;
        hit                        = 0;
        miss                       = 0;
        success                    = 0;
        failure                    = 0;
        cache_to_cpu_data_expected = '0;
        flush_done_expected        = 0;
        read_mem_req_expected      = 0;
        write_mem_req_expected     = 0;
        wb_full_expected           = 0;
        cpu_to_cache_data_expected = 0;
        wb_inflight                = 0;
        
        // Clear pending buffers
        pending_cpu_trans.delete();
        pending_wbb_trans.delete();

        cg_cache_operations = new();
        cg_wbb_state        = new();

    endfunction




    //-------------------------------- SCOREBOARD RUN TASK -----------------------
    task scr_run();
        transaction tr;
        bit transaction_processed;
        transaction wbb_tr;
        transaction cpu_copy;
        transaction cpu_tr;
        transaction combined_tr;
        transaction wbb_copy;
        int i,j;
        int wbb_idx;
        bit wbb_found;
        bit cpu_found;
        int cpu_idx;

        int index;
        logic [19:0] current_tag;
        logic current_valid;

       
        forever begin
            transaction_processed = 0;
            
            // STEP 1: FIRST CHECK IF WE CAN MATCH PENDING TRANSACTIONS
            if (pending_cpu_trans.size() > 0 && pending_wbb_trans.size() > 0) begin
                // Try to match pending CPU with pending WBB
                for ( i = 0; i < pending_cpu_trans.size(); i++) begin
                    for ( j = 0; j < pending_wbb_trans.size(); j++) begin
                        if (pending_cpu_trans[i].address[31:5] == pending_wbb_trans[j].wb_check_addr[31:5]) begin
                            //$display("\n[SCR] MATCH FOUND: CPU addr=%h with WBB addr=%h", 
                                     //pending_cpu_trans[i].address, pending_wbb_trans[j].wb_check_addr);
                            
                            // Create combined transaction
                            tr = new();
                            
                            // Copy CPU fields
                            tr.read_req = pending_cpu_trans[i].read_req;
                            tr.write_req = pending_cpu_trans[i].write_req;
                            tr.flush_req = pending_cpu_trans[i].flush_req;
                            tr.address = pending_cpu_trans[i].address;
                            tr.cpu_to_cache_data = pending_cpu_trans[i].cpu_to_cache_data;
                            tr.cache_to_cpu_data = pending_cpu_trans[i].cache_to_cpu_data;
                            tr.main_mem_to_cache_data = pending_cpu_trans[i].main_mem_to_cache_data;
                            tr.stall = pending_cpu_trans[i].stall;
                            tr.flush_done = pending_cpu_trans[i].flush_done;
                            
                            // Copy WBB fields
                            tr.wb_check_rq = pending_wbb_trans[j].wb_check_rq;
                            tr.wb_check_addr = pending_wbb_trans[j].wb_check_addr;
                            tr.wb_check_hit = pending_wbb_trans[j].wb_check_hit;
                            tr.wb_check_data = pending_wbb_trans[j].wb_check_data;
                            
                            // Process combined transaction
                            process_combined_transaction(tr);
                            
                            // Remove matched transactions
                            pending_cpu_trans.delete(i);
                            pending_wbb_trans.delete(j);
                            transaction_processed = 1;
                            break;
                        end
                    end
                    if (transaction_processed) break;
                end
            end
            
            // STEP 2: IF NO MATCH, CHECK CPU MAILBOX
            if (!transaction_processed && mon2scr_cpu.num() > 0) begin
                mon2scr_cpu.get(tr);

            //============================ PRIORITY FOR GLOBAL FLUSH OPERATION ==========================================

                if(tr.flush_req) begin
                $display("GLOBEL FLUSH REQUEST RECEIVED");
                    flush_done_expected=1;
                    $display("flush_done_expected =%0b",flush_done_expected);

                    
                        //====================== COMPARISON (RM VS DUT )==========================
                        if(flush_done_expected==tr.flush_done) begin
                            success++;
                            $display("expected=%0b actual=%0b success=%0b",flush_done_expected,tr.flush_done,success);
                            $display("=============================================================================");
                            $display("FLUSH SUCCESSFULLY");
                            $display("=============================================================================");

                        end
                        else begin
                            failure++;
                            $display("expected=%0b actual=%0b failure=%0b",flush_done_expected,tr.flush_done,failure);
                        end
                        //========================================================================


                    for(int i=0;i<128;i++) begin
                        if(dirty_storage[i] && valid_storage[i]) begin
                            dirty_storage[i] = 0;
                            flush_done_expected=0;
                        end
                    end
                end
                

            //===============================================================================================

                transaction_processed = 1;
                cpu_trans_count++;
                //$display("\n[SCR] CPU Transaction #%0d received: wr=%0d rd=%0d addr=%h",cpu_trans_count, tr.write_req, tr.read_req, tr.address);
                
                // Check if this is likely a HIT (no WBB needed)
                index = tr.address[11:5];
                current_tag = tag_storage[index];
                current_valid = valid_storage[index];
                
                // Check if it's a HIT (tag matches and valid)
                if(tr.address[31:12] == current_tag && current_valid) begin
                    //$display("[SCR] Direct HIT detected! Processing immediately.");
                    
                    // For HIT, we don't need WBB - set default values
                    tr.wb_check_rq = 0;
                    tr.wb_check_addr = '0;
                    tr.wb_check_hit = 0;
                    tr.wb_check_data = '0;
                    
                    // Process as combined transaction
                    process_combined_transaction(tr);
                    transaction_processed = 1;
                end
                else begin
                    //$display("[SCR] MISS detected, need WBB response.");
                    
                    // Check if we have WBB response for this address
                    wbb_found = 0;
                    wbb_idx = -1;
                    
                    for ( i = 0; i < pending_wbb_trans.size(); i++) begin
                        if (pending_wbb_trans[i].wb_check_addr == tr.address) begin
                            wbb_found = 1;
                            wbb_tr = pending_wbb_trans[i];
                            wbb_idx = i;
                            break;
                        end
                    end
                    
                    if (wbb_found) begin
                        //$display("[SCR] Found matching WBB response for address %h", tr.address);
                        
                        // Add WBB fields to CPU transaction
                        tr.wb_check_rq = wbb_tr.wb_check_rq;
                        tr.wb_check_addr = wbb_tr.wb_check_addr;
                        tr.wb_check_hit = wbb_tr.wb_check_hit;
                        tr.wb_check_data = wbb_tr.wb_check_data;
                        
                        // Process combined transaction
                        process_combined_transaction(tr);
                        
                        // Remove used WBB response
                        pending_wbb_trans.delete(wbb_idx);
                    end
                    else begin
                        //$display("[SCR] No WBB response yet - storing CPU transaction");
                        
                        // Store CPU transaction for later
                        cpu_copy = new();
                        cpu_copy.read_req = tr.read_req;
                        cpu_copy.write_req = tr.write_req;
                        cpu_copy.flush_req = tr.flush_req;
                        cpu_copy.address = tr.address;
                        cpu_copy.cpu_to_cache_data = tr.cpu_to_cache_data;
                        cpu_copy.cache_to_cpu_data = tr.cache_to_cpu_data;
                        cpu_copy.main_mem_to_cache_data = tr.main_mem_to_cache_data;
                        cpu_copy.stall = tr.stall;
                        cpu_copy.flush_done = tr.flush_done;
                        pending_cpu_trans.push_back(cpu_copy);
                    end
                    transaction_processed = 1;
                end
            end
            
            // STEP 3: IF NO CPU, CHECK WBB MAILBOX
            if (!transaction_processed && mon2scr_wbb.num() > 0) begin
                mon2scr_wbb.get(tr);
                wbb_trans_count++;
                //$display("\n[SCR] WBB Transaction #%0d received", wbb_trans_count);
                //$display("[SCR] WBB: rq=%0b addr=%h hit=%0b data=%h",tr.wb_check_rq, tr.wb_check_addr, tr.wb_check_hit, tr.wb_check_data);
                
                // Check if we have CPU transaction for this address
                cpu_found = 0;
                cpu_idx = -1;
                
                for ( i = 0; i < pending_cpu_trans.size(); i++) begin
                    if (pending_cpu_trans[i].address == tr.wb_check_addr) begin
                        cpu_found = 1;
                        cpu_tr = pending_cpu_trans[i];
                        cpu_idx = i;
                        break;
                    end
                end
                
                if (cpu_found) begin
                    //$display("[SCR] Found matching CPU transaction for address %h", tr.wb_check_addr);
                    
                    // Create combined transaction
                    combined_tr = new();
                    
                    // Copy CPU fields
                    combined_tr.read_req = cpu_tr.read_req;
                    combined_tr.write_req = cpu_tr.write_req;
                    combined_tr.flush_req = cpu_tr.flush_req;
                    combined_tr.address = cpu_tr.address;
                    combined_tr.cpu_to_cache_data = cpu_tr.cpu_to_cache_data;
                    combined_tr.cache_to_cpu_data = cpu_tr.cache_to_cpu_data;
                    combined_tr.main_mem_to_cache_data = cpu_tr.main_mem_to_cache_data;
                    combined_tr.stall = cpu_tr.stall;
                    combined_tr.flush_done = cpu_tr.flush_done;
                    
                    // Copy WBB fields
                    combined_tr.wb_check_rq = tr.wb_check_rq;
                    combined_tr.wb_check_addr = tr.wb_check_addr;
                    combined_tr.wb_check_hit = tr.wb_check_hit;
                    combined_tr.wb_check_data = tr.wb_check_data;
                    
                    // Process combined transaction
                    process_combined_transaction(combined_tr);
                    
                    // Remove used CPU transaction
                    pending_cpu_trans.delete(cpu_idx);
                end
                else begin
                    //$display("[SCR] No CPU transaction yet - storing WBB response");
                    
                    // Store WBB response for later
                    wbb_copy = new();
                    wbb_copy.wb_check_rq = tr.wb_check_rq;
                    wbb_copy.wb_check_addr = tr.wb_check_addr;
                    wbb_copy.wb_check_hit = tr.wb_check_hit;
                    wbb_copy.wb_check_data = tr.wb_check_data;
                    pending_wbb_trans.push_back(wbb_copy);
                end
                transaction_processed = 1;
            end
            
            // STEP 4: IF NO TRANSACTIONS AT ALL, WAIT
            if (!transaction_processed) begin
                @(posedge vif.clk);
            end
        end
    endtask

    // ============================================================
    // PROCESS COMBINED TRANSACTION 
    // ============================================================
    task process_combined_transaction(transaction tr);


//===========================================================================================
//========================= START OF (DATA CACHE) REFERENCE MODEL ===========================
//===========================================================================================




                // cache hit senario
                if(tr.address[31:12]==tag_storage[tr.address[11:5]] && valid_storage[tr.address[11:5]]) hit=1;
                else hit=0;

                // cache miss senario
                if(!hit && (tr.read_req || tr.write_req)) miss=1;
                else miss=0;


                if(hit) begin
                    $display("ITS HIT.....");
                    if(tr.read_req) begin
                        $display("This is read req case.......");
                        cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];

                        //--------------------------
                        if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
                        success++;
                        $display("expected=%0h actual=%0h success=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
                        $display("READ HIT");
                        $display("======= DIRECT HIT==========");
                        end
                        else begin
                             failure++;
                             $display("expected=%0h actual=%0h failure=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
                        end
                        //--------------------------

                    end
                    else if(tr.write_req) begin
                        $display("This is write req case ......");
                        data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;
                        cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                        $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);

                        if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
                            success++;
                            $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
                        end
                        else begin
                                failure++;
                                $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
                        end

                        $display("HERE DATA COMMING FROM CPU IS WRITTEN SUCCESSFULLY =%0h  THIS IS THE ACTUAL DATA COMMING FROM CPU=%0h",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32],tr.cpu_to_cache_data);
                        dirty_storage[tr.address[11:5]] = 1;
                        $display("Here DIRTY BIT is also set to 1 cuz data is just written = %0b",dirty_storage[tr.address[11:5]]);
                        $display("WRITE HIT");
                        $display("======== DIRECT HIT==========");
                    end
                end

                if(miss) begin
                    if(!valid_storage[tr.address[11:5]]) begin //cold miss as data is not valid so no need for write back just overwrite it
                        $display("This is the cold miss with valid 0 .....");

//===========================================================================================
//====================================== SNOOPING LOGIC (cache_allocate) ====================
//===========================================================================================

                            $display("[SCR] : : : : :  : tr.wb_check_rq=%0b",tr.wb_check_rq);
                            $display("[SCR] : : : : :  : tr.wb_check_addr=%0h",tr.wb_check_addr);
                            $display("[SCR] : : : : :  : tr.wb_check_hit=%0b",tr.wb_check_hit);
                            $display("[SCR] : : : : :  : tr.wb_check_data=%0h",tr.wb_check_data);

                                if (tr.wb_check_hit) begin
                                    data_storage[tr.address[11:5]]  = tr.wb_check_data;
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 1 .......");
                                end
                                else begin
                                    data_storage[tr.address[11:5]]  = tr.main_mem_to_cache_data;
                                    $display("tr.main_mem_to_cache_data=%0h",tr.main_mem_to_cache_data);
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 0 .......");
                                end
//--------------------------------------------------------------------------------------------
                           


    //===============================================================================================
    // =============================== Process request logic ========================================
    //===============================================================================================
                            if(tr.read_req) begin
                                $display("Its read_req = %0b",tr.read_req);
                                    cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                    $display("cache_to_cpu_data_expected=%0d",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32]);
                                //--------------------------
                                if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
                                success++;
                                $display("expected=%0d actual=%0d success=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
                                $display("READ HIT finally");
                                $display("============FIRST MISS Then HIT=======");
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0d actual=%0d failure=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
                                end
                                //--------------------------

                            end
                            else if(tr.write_req) begin
                                $display("tr.write_re =%0b",tr.write_req);
                                data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;

                                cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);

                                if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
                                    success++;
                                    $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
                                end

                                $display("data_storage for data to be written =%0h  data_from_cpu=%0h",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32],tr.cpu_to_cache_data);
                                $display("dirty_storage when write_req is asserted befor data written  =%0b",dirty_storage[tr.address[11:5]]);
                                dirty_storage[tr.address[11:5]] = 1;
                                $display("dirty_storage_when write_req is asserted after data written  =%0b",dirty_storage[tr.address[11:5]]);
                                $display("WRITE HIT finally");
                                $display("============FIRST MISS Then HIT=======");
                            end
                    end
                    else if (valid_storage[tr.address[11:5]] && !dirty_storage[tr.address[11:5]]) begin  //Conflict Miss, Clean Line as data is dirty no need to write back overwrite it
                        $display("This is also conflict miss with valid 1 and dirty 0 ..........");
                        
//===========================================================================================
//====================================== SNOOPING LOGIC (cache_allocate) ====================
//===========================================================================================

                            $display("[SCR] : : : : :  : tr.wb_check_rq=%0b",tr.wb_check_rq);
                            $display("[SCR] : : : : :  : tr.wb_check_addr=%0h",tr.wb_check_addr);
                            $display("[SCR] : : : : :  : tr.wb_check_hit=%0b",tr.wb_check_hit);
                            $display("[SCR] : : : : :  : tr.wb_check_data=%0h",tr.wb_check_data);
                                if (tr.wb_check_hit) begin
                                    data_storage[tr.address[11:5]]  = tr.wb_check_data;
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 1 .......");
                                end
                                else begin
                                    data_storage[tr.address[11:5]]  = tr.main_mem_to_cache_data;
                                    $display("tr.main_mem_to_cache_data=%0h",tr.main_mem_to_cache_data);
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 0 .......");
                                end


    //===============================================================================================
    // =============================== Process request logic ========================================
    //===============================================================================================

                            if(tr.read_req) begin
                                $display("Its read_req = %0b",tr.read_req);
                                    cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                    $display("cache_to_cpu_data_expected=%0d",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32]);                      
                                //--------------------------
                                if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
                                success++;
                                $display("expected=%0b actual=%0b success=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
                                $display("READ HIT finally");
                                $display("============FIRST MISS Then HIT=======");
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0b actual=%0b failure=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
                                end
                                //--------------------------



                            end
                            else if(tr.write_req) begin
                                $display("tr.write_re =%0b",tr.write_req);
                                data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;
                                cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);

                                if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
                                    success++;
                                    $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
                                end
                                
                                $display("dirty_storage when write_req is asserted befor data written  =%0b",dirty_storage[tr.address[11:5]]);
                                dirty_storage[tr.address[11:5]] = 1;
                                $display("dirty_storage_when write_req is asserted after data written  =%0b",dirty_storage[tr.address[11:5]]);
                                $display("WRITE HIT finally");
                                $display("============FIRST MISS Then HIT=======");

                            end
                    end
                    else if(valid_storage[tr.address[11:5]] && dirty_storage[tr.address[11:5]])  begin //Conflict Miss, Dirty Line write back the line then bring new ine from mem and serve cpu
                        $display("THIS is also the conflict miss with VALID 1and DIRTY 1 .......");
                        if(!tr.flush_req) begin
                            $display("MISS with VALID 1 and DIRTY 1 and flush_req 0 ...........");

                             //----------------------------------------------------------------------------------------

                            evicted_block_addr = {tag_storage[tr.address[11:5]],tr.address[11:5],5'b0};
                            evicted_data = data_storage[tr.address[11:5]];
                            evicted_be   = 32'hFFFF_FFFF;       // all f's

                            //----------------------------------------------------------------------------
                            cache_to_main_mem_data_expected = evicted_data;
                            $display("cache_to_main_mem_data_expected=0x%h  evicted_data=0x%h",cache_to_main_mem_data_expected, evicted_data );

                            


//===========================================================================================
//====================================== SNOOPING LOGIC (cache_allocate) ====================
//===========================================================================================

                            //SNOOPING LOGIC (cache_allocate) 
                            $display("[SCR] : : : : :  : tr.wb_check_rq=%0b",tr.wb_check_rq);
                            $display("[SCR] : : : : :  : tr.wb_check_addr=%0h",tr.wb_check_addr);
                            $display("[SCR] : : : : :  : tr.wb_check_hit=%0b",tr.wb_check_hit);
                            $display("[SCR] : : : : :  : tr.wb_check_data=%0h",tr.wb_check_data);
                                if (tr.wb_check_hit) begin
                                    data_storage[tr.address[11:5]]  = tr.wb_check_data;
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("REDED FORM BUFFER with wb_check_hit 1 .....");
                                end
                                else begin
                                    data_storage[tr.address[11:5]]  = tr.main_mem_to_cache_data;
                                    $display("tr.main_mem_to_cache_data=%0d data_storage[tr.address[11:5]]=%0d",tr.main_mem_to_cache_data,data_storage[tr.address[11:5]]);
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("REDED FORM BUFFER with wb_check_hit 0 .....");
                                end
//========================================================================================================
                            
                            
                             


//====================================================================================================
//------------------------------------- Write Back Buffer Reference Model ----------------------------
//====================================================================================================

    if (tr.wb_check_hit && tr.write_req) begin
        $display("Scoreboard: WRITE MERGE detected - WBB hit during write");
        $display("  WBB returned OLD data: 0x%h", tr.wb_check_data);
        $display("  Cache writing NEW data: 0x%h", tr.cpu_to_cache_data);
        
        hit_idx = -1;
        for (int i = 0; i < WBB_DEPTH; i++) begin
            search_idx = (wbb_rp + i) % WBB_DEPTH;
            if (wbb_valid[search_idx] && wbb_addr[search_idx] == tr.wb_check_addr) begin
                hit_idx = search_idx;
                break;
            end
        end
        
        if(hit_idx != -1) begin

            logical_idx = -1;
            for (int i = 0; i < wbb_count; i++) begin
                int temp_idx;
                temp_idx = (wbb_rp + i) % WBB_DEPTH;
                if (temp_idx == hit_idx) begin
                    logical_idx = i;
                    break;
                end
            end
            
            //$display("hit_idx =%0d (Physical), Logical=%0d", hit_idx, logical_idx);
            $display("hit_idx =%0d", hit_idx);
            $display("Merging NEW CPU data into WBB entry...");
            
            word_offset = tr.wb_check_addr[4:2];  
            bit_offset = word_offset * 32;       
            byte_offset = word_offset * 4;       
            
            wbb_data[hit_idx][bit_offset +: 32] = tr.cpu_to_cache_data;
            
            for(int b=0; b<4; b++) begin
                wbb_be[hit_idx][byte_offset + b] = 1'b1;
            end
            
            $display("MERGED NEW data 0x%h at word offset %0d", tr.cpu_to_cache_data, word_offset);
        end else begin
            $display("ERROR: WBB reported hit but no entry found in scoreboard!");
        end
    end 

    if (evicted_block_addr != 0) begin
        
        $display("Scoreboard: Handling EVICTION for addr=0x%h", evicted_block_addr);
        
        hit_idx = -1;
        for (int i = 0; i < WBB_DEPTH; i++) begin
            int search_idx;
            search_idx = (wbb_rp + i) % WBB_DEPTH;
            if (wbb_valid[search_idx] && wbb_addr[search_idx] == evicted_block_addr) begin
                hit_idx = search_idx;
                break;
            end
        end
        
        if(hit_idx != -1) begin
            int logical_idx = -1;
            for (int i = 0; i < wbb_count; i++) begin
                int temp_idx;
                temp_idx = (wbb_rp + i) % WBB_DEPTH;
                if (temp_idx == hit_idx) begin
                    logical_idx = i;
                    break;
                end
            end
            
            $display("  Updating existing WBB entry (Physical %0d, Logical %0d) with evicted data", 
                    hit_idx, logical_idx);

            wbb_data[hit_idx] = evicted_data;
            wbb_be[hit_idx] = evicted_be;  
            
            $display("  UPDATED with evicted cache line");
        end
        else begin
            if (wbb_count < WBB_DEPTH) begin
                wbb_addr[wbb_wp] = evicted_block_addr;
                wbb_data[wbb_wp] = evicted_data;
                wbb_be[wbb_wp]   = evicted_be;
                wbb_valid[wbb_wp] = 1'b1;
                
                $display("  NEW_SLOT_ALLOCATED for eviction at wp=%0d", wbb_wp);
                $display("  WBB NEW SLOT: RM_PREPARED.....");
                $display("    ADDR = 0x%h", evicted_block_addr);
                $display("    DATA = 0x%h", evicted_data);
                $display("    BE   = 0x%h", evicted_be);
                
                wbb_wp = (wbb_wp + 1);
                wbb_count = wbb_count + 1;

            end else begin
                $display("  WBB FULL - overwriting oldest entry at rp=%0d", wbb_rp);

                wbb_addr[wbb_rp] = evicted_block_addr;
                wbb_data[wbb_rp] = evicted_data;
                wbb_be[wbb_rp]   = evicted_be;
                wbb_valid[wbb_rp] = 1'b1;
                wbb_rp = (wbb_rp + 1);
            end
        end
        evicted_block_addr = 0;
    end


    // ------------------------------------------------------------
    // 3. DEBUG: FULL WBB STATE (CIRCULAR BUFFER)
    // ------------------------------------------------------------
    $display("-------- WBB STATE (RM) -----");
    $display("Read Pointer: %0d, Write Pointer: %0d, Count: %0d", 
            wbb_rp, wbb_wp, wbb_count);

    // First show physical slots in order
    for (int i = 0; i < WBB_DEPTH; i++) begin
        if (wbb_valid[i]) begin
            $display("Physical Slot %0d: ADDR=0x%h DATA=0x%h BE=0x%h",
                    i, wbb_addr[i], wbb_data[i], wbb_be[i]);
        end else begin
            $display("Physical Slot %0d: EMPTY", i);
        end
    end

    ////////////////////////////////////////////////////////


    //===============================================================================================
    // =================== Issue write (remove oldest entry at read pointer)  =======================
    //===============================================================================================

    $display("[SCR] tr.bus_free=%0b", tr.bus_free);

    // Issue write (remove oldest entry at read pointer)
    wb_inflight = 0; // Reset at beginning of each cycle
    if (tr.bus_free && !wb_inflight && wbb_count > 0) begin
        addr_to_mem = wbb_addr[wbb_rp];
        data_to_mem = wbb_data[wbb_rp];
        be_to_mem   = wbb_be[wbb_rp];
        wb_inflight = 1;
        
        $display("WBB ISSUE WRITE → ADDR=0x%h (Physical idx %0d, Logical 0)", 
                addr_to_mem, wbb_rp);
        $display("ISSUE WRITE DONE");
        
        $display("======= ISSUE WRITE STEP ======");
        $display("addr_to_mem = 0x%h", addr_to_mem);
        $display("data_to_mem = 0x%h", data_to_mem);
        $display("be_to_mem   = 0x%h", be_to_mem);
    end

    /////////////////////////////////////////////////////////////////////////////////////
    


    //===============================================================================================
    // =============================== Remove entry on memory ack ===================================
    //===============================================================================================
    
    $display("[SCR] tr.mem_ack=%0b", tr.mem_ack);

    if (tr.mem_ack && wb_inflight) begin
        // Get data before removing
        pop_addr = wbb_addr[wbb_rp];
        pop_data = wbb_data[wbb_rp];
        pop_be   = wbb_be[wbb_rp];
        
        // Mark current read pointer entry as invalid
        wbb_valid[wbb_rp] = 1'b0;
        
        // Update dirty storage
        dirty_storage[pop_addr[11:5]] = 0;
        
        // Move read pointer (circular)
        wbb_rp = (wbb_rp + 1) % WBB_DEPTH;
        wbb_count = wbb_count - 1;
        wb_inflight = 0;
        
        $display("========= REMOVING STEP ========");
        $display("Removed entry at physical idx %0d", 
                (wbb_rp == 0) ? WBB_DEPTH-1 : wbb_rp-1);
        $display("poped address = 0x%h", pop_addr);
        $display("poped data = 0x%h", pop_data);
        $display("poped byte enable = 0x%h", pop_be);
        $display("entry removed");
    end

    /////////////////////////////////////////////////////////////////////////////////////////////////////



    //===============================================================================================
    // =============================== Process request logic ========================================
    //===============================================================================================


        if(tr.read_req) begin
            cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
            $display("cache_to_cpu_data_expected=%0h",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32]);

        //===================================================================================
        if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
        success++;
        $display("expected=%0h actual=%0h success=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
        $display("READ_HIT finally huhu");
        $display("===== FIRST MISS THEN HIT =======");
        end
        else begin
                failure++;
                $display("expected=%0h actual=%0h failure=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
        end
        //===================================================================================
        
        end
        else if(tr.write_req) begin
            data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;
            cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
            $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);
        //===================================================================================
            if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
            success++;
            $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
        end
        else begin
                failure++;
                $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
        end
        //===================================================================================
            dirty_storage[tr.address[11:5]] = 1;
            $display("WRITE HIT");
            $display("======= FIRST MISS THEN HIT======");
        end

    /////////////////////////////////////////////////////////////////////////////////////////////////////

        end
    end
end



    cg_cache_operations.sample(
        tr.read_req,
        tr.write_req,
        tr.flush_req,
        tr.flush_done,
        tr.address,
        tr.wb_check_rq,
        tr.wb_check_hit,
        hit,
        miss,
        valid_storage[tr.address[11:5]],
        dirty_storage[tr.address[11:5]]
    );

    cg_wbb_state.sample(
        wbb_count,
        wbb_wp,
        wbb_rp,
        wb_inflight
    );





    //===============================================================================================
    // =============================== END OF (WBB & CACHE) REFERENCE MODEL =========================
    //===============================================================================================



    //===============================================================================================
    // =============================== SCOREBOARD VISUALIZATIONS ====================================
    //===============================================================================================
        
    $display("--------------------------------------------------------------------------------");
        $display(
    "@%0t | ADDR=0x%08h | TAG=0x%05h IDX=0x%02h OFF=%0d | RD=%0b WR=%0b FLUSH=%0b",
    $time,
    tr.address,
    tr.address[31:12],
    tr.address[11:5],
    tr.address[4:2],
    tr.read_req,
    tr.write_req,
    tr.flush_req
    );
    
        $display(
    "CPU->CACHE DATA = 0x%08h | MEM->CACHE DATA = 0x%032h",
    tr.cpu_to_cache_data,
    tr.main_mem_to_cache_data
    );
    
        $display(
    "VALID=%0b DIRTY=%0b | STORED_TAG=0x%05h | HIT=%0b MISS=%0b",
    valid_storage[tr.address[11:5]],
    dirty_storage[tr.address[11:5]],
    tag_storage[tr.address[11:5]],
    hit,
    miss
    );
    
        $display(
    "CACHE_LINE = 0x%032h",
    data_storage[tr.address[11:5]]
    );
    
        $display(
    "EXPECTED: CACHE->CPU = 0x%08h | CACHE->MEM = 0x%032h | FLUSH_DONE=%0b",
    cache_to_cpu_data_expected,
    cache_to_main_mem_data_expected,
    flush_done_expected
    );
    
    $display("--------------------------------------------------------------------------------\n");
    endtask

    // optional - call from test finish
function void report_coverage();
    $display("\n=== Functional Coverage Report ===");
    $display("Cache Operations Coverage : %.2f%% (inst)", cg_cache_operations.get_inst_coverage());
    $display("WBB State Coverage        : %.2f%% (inst)", cg_wbb_state.get_inst_coverage());
    $display("==================================\n");
endfunction
endclass





















/*
`include "transaction.sv"

class scoreboard;
    
    //------------------- TWO SEPARATE MAILBOXES ------------------------
    mailbox #(transaction) mon2scr_cpu;    // CPU transactions
    mailbox #(transaction) mon2scr_wbb;    // WBB transactions

    //------------------- Interface -----------------------
    virtual cache_interface vif;

    //---------------------- Success/Failure ---------------
    int success,failure;
    int cpu_trans_count = 0;
    int wbb_trans_count = 0;

    //------------------- Reference model signals -------------------------
    logic [255:0] data_storage [0:127];
    logic [19:0] tag_storage [0:127]; 
    logic valid_storage [0:127]; 
    logic dirty_storage [0:127]; 

    logic hit;
    logic miss;

    logic [31:0]  cache_to_cpu_data_expected;
    logic [255:0] cache_to_main_mem_data_expected; 
    logic flush_done_expected;
    logic read_mem_req_expected;
    logic write_mem_req_expected;
    logic [31:0] cpu_to_cache_data_expected;
    logic wb_full_expected;


    // ----------------- WBB Reference model storages -----------------------
    localparam WBB_DEPTH = 8;
    logic [31:0]  wbb_addr [0:WBB_DEPTH-1];
    logic [255:0] wbb_data [0:WBB_DEPTH-1];
    logic [31:0]  wbb_be   [0:WBB_DEPTH-1];
    logic         wbb_valid[0:WBB_DEPTH-1];
    logic [2:0]   wbb_wp = 0;      // Write pointer (0-7)
    logic [2:0]   wbb_rp = 0;      // Read pointer (0-7)
    logic [3:0]   wbb_count = 0;   // Number of valid entries (0-8)

    int hit_idx;
    bit wb_inflight;


    // ------------------------------- Remove entry signals ------------------
    logic [31:0]       pop_addr;
    logic [255:0]      pop_data;
    logic [31:0]       pop_be;
    logic [31:0]       addr_to_mem;
    logic [255:0]      data_to_mem;
    logic [31:0]       be_to_mem;

    // ------------------------ Internalaly prepared signals ------------------
    logic [31:0] evicted_block_addr;
    logic [255:0] evicted_data;
    logic [31:0] evicted_be;

    int word_offset;
    int bit_offset;
    int byte_offset;
    int search_idx;
    int logical_idx;


    //------------------- PENDING TRANSACTION BUFFERS -------------------------
    // Store CPU transactions waiting for WBB response
    transaction pending_cpu_trans[$];
    // Store WBB responses waiting for CPU transaction  
    transaction pending_wbb_trans[$];



// ────────────────────────────────────────────────
    //   FUNCTIONAL COVERAGE  —  argument-based version
    // ────────────────────────────────────────────────

    covergroup cg_cache_operations with function sample(
        bit         read_req,
        bit         write_req,
        bit         flush_req,
        bit         flush_done,
        logic [31:0] addr,
        bit         wb_check_rq,
        bit         wb_check_hit,
        bit         hit_val,
        bit         miss_val,
        bit         line_valid,
        bit         line_dirty
    );

        option.name       = "cg_cache_operations";
        option.per_instance = 1;
        option.at_least   = 3;

        cp_req_type: coverpoint {read_req, write_req, flush_req} {
            bins read        = {3'b100};
            bins write       = {3'b010};
            bins flush       = {3'b001};
            bins idle        = {3'b000};
            illegal_bins bad = default;
        }

        cp_hit_miss: coverpoint hit_val {
            bins hit  = {1};
            bins miss = {0};
        }

        cp_miss_type: coverpoint {miss_val, line_valid, line_dirty} iff (miss_val) {
            bins cold_miss      = {3'b100};
            bins conflict_clean = {3'b101};
            bins conflict_dirty = {3'b111};
            illegal_bins others = default;
        }

        cp_wb_triggered: coverpoint line_dirty iff (miss_val && line_valid && !flush_req) {
            bins should_wb = {1};
        }

        cp_wbb_hit:        coverpoint wb_check_hit iff (wb_check_rq);
        cp_wbb_merge_write: coverpoint (wb_check_hit && write_req) iff (wb_check_rq);

        cp_flush:      coverpoint flush_req;
        cp_flush_done: coverpoint flush_done iff (flush_req);

        cp_offset: coverpoint addr[4:2] {
            bins all_words[] = {0,1,2,3,4,5,6,7};
        }

        cr_hitmiss_x_req:     cross cp_hit_miss, cp_req_type;
        cr_miss_type_x_req:   cross cp_miss_type, cp_req_type;
        cr_wbb_x_write:       cross cp_wbb_hit,   cp_req_type;

    endgroup : cg_cache_operations


    covergroup cg_wbb_state with function sample(
        logic [3:0] count,
        logic [2:0] wp,
        logic [2:0] rp,
        bit         inflight
    );

        option.name       = "cg_wbb_state";
        option.per_instance = 1;

        cp_count: coverpoint count {
            bins empty       = {0};
            bins partial     = {[1:6]};
            bins almost_full = {7};
            bins full        = {8};
        }

        cp_wp: coverpoint wp;
        cp_rp: coverpoint rp;
        cp_inflight: coverpoint inflight;

        cr_fullness_x_inflight: cross cp_count, cp_inflight;

    endgroup : cg_wbb_state



    //---------------------------- CONSTRUCTOR ----------------------------
    function new(mailbox #(transaction) mon2scr_cpu, mailbox #(transaction) mon2scr_wbb, virtual cache_interface vif);
        this.vif = vif;
        this.mon2scr_cpu = mon2scr_cpu;
        this.mon2scr_wbb = mon2scr_wbb;

         // Initialize WBB circular buffer
        for (int i = 0; i < 8; i++) begin
            wbb_addr[i] = '0;
            wbb_data[i] = '0;
            wbb_be[i]   = '0;
            wbb_valid[i] = 1'b0;
        end
        wbb_wp = 0;
        wbb_rp = 0;
        wbb_count = 0;


        //cache storages initialization
        for (int i = 0; i < 128; i++) begin
            valid_storage[i] = 0;
            dirty_storage[i] = 0;
            tag_storage[i]   = '0;
            data_storage[i]  = '0;
        end

        //internal signals initializations
        
        hit_idx                    = -1;
        hit                        = 0;
        miss                       = 0;
        success                    = 0;
        failure                    = 0;
        cache_to_cpu_data_expected = '0;
        flush_done_expected        = 0;
        read_mem_req_expected      = 0;
        write_mem_req_expected     = 0;
        wb_full_expected           = 0;
        cpu_to_cache_data_expected = 0;
        wb_inflight                = 0;
        
        // Clear pending buffers
        pending_cpu_trans.delete();
        pending_wbb_trans.delete();

        cg_cache_operations = new();
        cg_wbb_state        = new();

    endfunction




    //-------------------------------- SCOREBOARD RUN TASK -----------------------
    task scr_run();
        transaction tr;
        bit transaction_processed;
        transaction wbb_tr;
        transaction cpu_copy;
        transaction cpu_tr;
        transaction combined_tr;
        transaction wbb_copy;
        int i,j;
        int wbb_idx;
        bit wbb_found;
        bit cpu_found;
        int cpu_idx;

        int index;
        logic [19:0] current_tag;
        logic current_valid;

       
        forever begin
            transaction_processed = 0;
            
            // STEP 1: FIRST CHECK IF WE CAN MATCH PENDING TRANSACTIONS
            if (pending_cpu_trans.size() > 0 && pending_wbb_trans.size() > 0) begin
                // Try to match pending CPU with pending WBB
                for ( i = 0; i < pending_cpu_trans.size(); i++) begin
                    for ( j = 0; j < pending_wbb_trans.size(); j++) begin
                        if (pending_cpu_trans[i].address[31:5] == pending_wbb_trans[j].wb_check_addr[31:5]) begin
                            //$display("\n[SCR] MATCH FOUND: CPU addr=%h with WBB addr=%h", 
                                     //pending_cpu_trans[i].address, pending_wbb_trans[j].wb_check_addr);
                            
                            // Create combined transaction
                            tr = new();
                            
                            // Copy CPU fields
                            tr.read_req = pending_cpu_trans[i].read_req;
                            tr.write_req = pending_cpu_trans[i].write_req;
                            tr.flush_req = pending_cpu_trans[i].flush_req;
                            tr.address = pending_cpu_trans[i].address;
                            tr.cpu_to_cache_data = pending_cpu_trans[i].cpu_to_cache_data;
                            tr.cache_to_cpu_data = pending_cpu_trans[i].cache_to_cpu_data;
                            tr.main_mem_to_cache_data = pending_cpu_trans[i].main_mem_to_cache_data;
                            tr.stall = pending_cpu_trans[i].stall;
                            tr.flush_done = pending_cpu_trans[i].flush_done;
                            
                            // Copy WBB fields
                            tr.wb_check_rq = pending_wbb_trans[j].wb_check_rq;
                            tr.wb_check_addr = pending_wbb_trans[j].wb_check_addr;
                            tr.wb_check_hit = pending_wbb_trans[j].wb_check_hit;
                            tr.wb_check_data = pending_wbb_trans[j].wb_check_data;
                            
                            // Process combined transaction
                            process_combined_transaction(tr);
                            
                            // Remove matched transactions
                            pending_cpu_trans.delete(i);
                            pending_wbb_trans.delete(j);
                            transaction_processed = 1;
                            break;
                        end
                    end
                    if (transaction_processed) break;
                end
            end
            
            // STEP 2: IF NO MATCH, CHECK CPU MAILBOX
            if (!transaction_processed && mon2scr_cpu.num() > 0) begin
                mon2scr_cpu.get(tr);

            //============================ PRIORITY FOR GLOBAL FLUSH OPERATION ==========================================

                if(tr.flush_req) begin
                $display("GLOBEL FLUSH REQUEST RECEIVED");
                    flush_done_expected=1;
                    $display("flush_done_expected =%0b",flush_done_expected);

                    
                        //====================== COMPARISON (RM VS DUT )==========================
                        if(flush_done_expected==tr.flush_done) begin
                            success++;
                            $display("expected=%0b actual=%0b success=%0b",flush_done_expected,tr.flush_done,success);
                            $display("=============================================================================");
                            $display("FLUSH SUCCESSFULLY");
                            $display("=============================================================================");

                        end
                        else begin
                            failure++;
                            $display("expected=%0b actual=%0b failure=%0b",flush_done_expected,tr.flush_done,failure);
                        end
                        //========================================================================


                    for(int i=0;i<128;i++) begin
                        if(dirty_storage[i] && valid_storage[i]) begin
                            dirty_storage[i] = 0;
                            flush_done_expected=0;
                        end
                    end
                end
                

            //===============================================================================================

                transaction_processed = 1;
                cpu_trans_count++;
                //$display("\n[SCR] CPU Transaction #%0d received: wr=%0d rd=%0d addr=%h",cpu_trans_count, tr.write_req, tr.read_req, tr.address);
                
                // Check if this is likely a HIT (no WBB needed)
                index = tr.address[11:5];
                current_tag = tag_storage[index];
                current_valid = valid_storage[index];
                
                // Check if it's a HIT (tag matches and valid)
                if(tr.address[31:12] == current_tag && current_valid) begin
                    //$display("[SCR] Direct HIT detected! Processing immediately.");
                    
                    // For HIT, we don't need WBB - set default values
                    tr.wb_check_rq = 0;
                    tr.wb_check_addr = '0;
                    tr.wb_check_hit = 0;
                    tr.wb_check_data = '0;
                    
                    // Process as combined transaction
                    process_combined_transaction(tr);
                    transaction_processed = 1;
                end
                else begin
                    //$display("[SCR] MISS detected, need WBB response.");
                    
                    // Check if we have WBB response for this address
                    wbb_found = 0;
                    wbb_idx = -1;
                    
                    for ( i = 0; i < pending_wbb_trans.size(); i++) begin
                        if (pending_wbb_trans[i].wb_check_addr == tr.address) begin
                            wbb_found = 1;
                            wbb_tr = pending_wbb_trans[i];
                            wbb_idx = i;
                            break;
                        end
                    end
                    
                    if (wbb_found) begin
                        //$display("[SCR] Found matching WBB response for address %h", tr.address);
                        
                        // Add WBB fields to CPU transaction
                        tr.wb_check_rq = wbb_tr.wb_check_rq;
                        tr.wb_check_addr = wbb_tr.wb_check_addr;
                        tr.wb_check_hit = wbb_tr.wb_check_hit;
                        tr.wb_check_data = wbb_tr.wb_check_data;
                        
                        // Process combined transaction
                        process_combined_transaction(tr);
                        
                        // Remove used WBB response
                        pending_wbb_trans.delete(wbb_idx);
                    end
                    else begin
                        //$display("[SCR] No WBB response yet - storing CPU transaction");
                        
                        // Store CPU transaction for later
                        cpu_copy = new();
                        cpu_copy.read_req = tr.read_req;
                        cpu_copy.write_req = tr.write_req;
                        cpu_copy.flush_req = tr.flush_req;
                        cpu_copy.address = tr.address;
                        cpu_copy.cpu_to_cache_data = tr.cpu_to_cache_data;
                        cpu_copy.cache_to_cpu_data = tr.cache_to_cpu_data;
                        cpu_copy.main_mem_to_cache_data = tr.main_mem_to_cache_data;
                        cpu_copy.stall = tr.stall;
                        cpu_copy.flush_done = tr.flush_done;
                        pending_cpu_trans.push_back(cpu_copy);
                    end
                    transaction_processed = 1;
                end
            end
            
            // STEP 3: IF NO CPU, CHECK WBB MAILBOX
            if (!transaction_processed && mon2scr_wbb.num() > 0) begin
                mon2scr_wbb.get(tr);
                wbb_trans_count++;
                //$display("\n[SCR] WBB Transaction #%0d received", wbb_trans_count);
                //$display("[SCR] WBB: rq=%0b addr=%h hit=%0b data=%h",tr.wb_check_rq, tr.wb_check_addr, tr.wb_check_hit, tr.wb_check_data);
                
                // Check if we have CPU transaction for this address
                cpu_found = 0;
                cpu_idx = -1;
                
                for ( i = 0; i < pending_cpu_trans.size(); i++) begin
                    if (pending_cpu_trans[i].address == tr.wb_check_addr) begin
                        cpu_found = 1;
                        cpu_tr = pending_cpu_trans[i];
                        cpu_idx = i;
                        break;
                    end
                end
                
                if (cpu_found) begin
                    //$display("[SCR] Found matching CPU transaction for address %h", tr.wb_check_addr);
                    
                    // Create combined transaction
                    combined_tr = new();
                    
                    // Copy CPU fields
                    combined_tr.read_req = cpu_tr.read_req;
                    combined_tr.write_req = cpu_tr.write_req;
                    combined_tr.flush_req = cpu_tr.flush_req;
                    combined_tr.address = cpu_tr.address;
                    combined_tr.cpu_to_cache_data = cpu_tr.cpu_to_cache_data;
                    combined_tr.cache_to_cpu_data = cpu_tr.cache_to_cpu_data;
                    combined_tr.main_mem_to_cache_data = cpu_tr.main_mem_to_cache_data;
                    combined_tr.stall = cpu_tr.stall;
                    combined_tr.flush_done = cpu_tr.flush_done;
                    
                    // Copy WBB fields
                    combined_tr.wb_check_rq = tr.wb_check_rq;
                    combined_tr.wb_check_addr = tr.wb_check_addr;
                    combined_tr.wb_check_hit = tr.wb_check_hit;
                    combined_tr.wb_check_data = tr.wb_check_data;
                    
                    // Process combined transaction
                    process_combined_transaction(combined_tr);
                    
                    // Remove used CPU transaction
                    pending_cpu_trans.delete(cpu_idx);
                end
                else begin
                    //$display("[SCR] No CPU transaction yet - storing WBB response");
                    
                    // Store WBB response for later
                    wbb_copy = new();
                    wbb_copy.wb_check_rq = tr.wb_check_rq;
                    wbb_copy.wb_check_addr = tr.wb_check_addr;
                    wbb_copy.wb_check_hit = tr.wb_check_hit;
                    wbb_copy.wb_check_data = tr.wb_check_data;
                    pending_wbb_trans.push_back(wbb_copy);
                end
                transaction_processed = 1;
            end
            
            // STEP 4: IF NO TRANSACTIONS AT ALL, WAIT
            if (!transaction_processed) begin
                @(posedge vif.clk);
            end
        end
    endtask

    // ============================================================
    // PROCESS COMBINED TRANSACTION 
    // ============================================================
    task process_combined_transaction(transaction tr);


//===========================================================================================
//========================= START OF (DATA CACHE) REFERENCE MODEL ===========================
//===========================================================================================




                // cache hit senario
                if(tr.address[31:12]==tag_storage[tr.address[11:5]] && valid_storage[tr.address[11:5]]) hit=1;
                else hit=0;

                // cache miss senario
                if(!hit && (tr.read_req || tr.write_req)) miss=1;
                else miss=0;


                if(hit) begin
                    $display("ITS HIT.....");
                    if(tr.read_req) begin
                        $display("This is read req case.......");
                        cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];

                        //--------------------------
                        if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
                        success++;
                        $display("expected=%0h actual=%0h success=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
                        $display("READ HIT");
                        $display("======= DIRECT HIT==========");
                        end
                        else begin
                             failure++;
                             $display("expected=%0h actual=%0h failure=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
                        end
                        //--------------------------

                    end
                    else if(tr.write_req) begin
                        $display("This is write req case ......");
                        data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;
                        cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                        $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);

                        if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
                            success++;
                            $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
                        end
                        else begin
                                failure++;
                                $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
                        end

                        $display("HERE DATA COMMING FROM CPU IS WRITTEN SUCCESSFULLY =%0h  THIS IS THE ACTUAL DATA COMMING FROM CPU=%0h",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32],tr.cpu_to_cache_data);
                        dirty_storage[tr.address[11:5]] = 1;
                        $display("Here DIRTY BIT is also set to 1 cuz data is just written = %0b",dirty_storage[tr.address[11:5]]);
                        $display("WRITE HIT");
                        $display("======== DIRECT HIT==========");
                    end
                end

                if(miss) begin
                    if(!valid_storage[tr.address[11:5]]) begin //cold miss as data is not valid so no need for write back just overwrite it
                        $display("This is the cold miss with valid 0 .....");

//===========================================================================================
//====================================== SNOOPING LOGIC (cache_allocate) ====================
//===========================================================================================

                            $display("[SCR] : : : : :  : tr.wb_check_rq=%0b",tr.wb_check_rq);
                            $display("[SCR] : : : : :  : tr.wb_check_addr=%0h",tr.wb_check_addr);
                            $display("[SCR] : : : : :  : tr.wb_check_hit=%0b",tr.wb_check_hit);
                            $display("[SCR] : : : : :  : tr.wb_check_data=%0h",tr.wb_check_data);

                                if (tr.wb_check_hit) begin
                                    data_storage[tr.address[11:5]]  = tr.wb_check_data;
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 1 .......");
                                end
                                else begin
                                    data_storage[tr.address[11:5]]  = tr.main_mem_to_cache_data;
                                    $display("tr.main_mem_to_cache_data=%0h",tr.main_mem_to_cache_data);
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 0 .......");
                                end
//--------------------------------------------------------------------------------------------
                           


    //===============================================================================================
    // =============================== Process request logic ========================================
    //===============================================================================================
                            if(tr.read_req) begin
                                $display("Its read_req = %0b",tr.read_req);
                                    cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                    $display("cache_to_cpu_data_expected=%0d",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32]);
                                //--------------------------
                                if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
                                success++;
                                $display("expected=%0d actual=%0d success=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
                                $display("READ HIT finally");
                                $display("============FIRST MISS Then HIT=======");
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0d actual=%0d failure=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
                                end
                                //--------------------------

                            end
                            else if(tr.write_req) begin
                                $display("tr.write_re =%0b",tr.write_req);
                                data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;

                                cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);

                                if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
                                    success++;
                                    $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
                                end

                                $display("data_storage for data to be written =%0h  data_from_cpu=%0h",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32],tr.cpu_to_cache_data);
                                $display("dirty_storage when write_req is asserted befor data written  =%0b",dirty_storage[tr.address[11:5]]);
                                dirty_storage[tr.address[11:5]] = 1;
                                $display("dirty_storage_when write_req is asserted after data written  =%0b",dirty_storage[tr.address[11:5]]);
                                $display("WRITE HIT finally");
                                $display("============FIRST MISS Then HIT=======");
                            end
                    end
                    else if (valid_storage[tr.address[11:5]] && !dirty_storage[tr.address[11:5]]) begin  //Conflict Miss, Clean Line as data is dirty no need to write back overwrite it
                        $display("This is also conflict miss with valid 1 and dirty 0 ..........");
                        
//===========================================================================================
//====================================== SNOOPING LOGIC (cache_allocate) ====================
//===========================================================================================

                            $display("[SCR] : : : : :  : tr.wb_check_rq=%0b",tr.wb_check_rq);
                            $display("[SCR] : : : : :  : tr.wb_check_addr=%0h",tr.wb_check_addr);
                            $display("[SCR] : : : : :  : tr.wb_check_hit=%0b",tr.wb_check_hit);
                            $display("[SCR] : : : : :  : tr.wb_check_data=%0h",tr.wb_check_data);
                                if (tr.wb_check_hit) begin
                                    data_storage[tr.address[11:5]]  = tr.wb_check_data;
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 1 .......");
                                end
                                else begin
                                    data_storage[tr.address[11:5]]  = tr.main_mem_to_cache_data;
                                    $display("tr.main_mem_to_cache_data=%0h",tr.main_mem_to_cache_data);
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 0 .......");
                                end


    //===============================================================================================
    // =============================== Process request logic ========================================
    //===============================================================================================

                            if(tr.read_req) begin
                                $display("Its read_req = %0b",tr.read_req);
                                    cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                    $display("cache_to_cpu_data_expected=%0d",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32]);                      
                                //--------------------------
                                if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
                                success++;
                                $display("expected=%0b actual=%0b success=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
                                $display("READ HIT finally");
                                $display("============FIRST MISS Then HIT=======");
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0b actual=%0b failure=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
                                end
                                //--------------------------



                            end
                            else if(tr.write_req) begin
                                $display("tr.write_re =%0b",tr.write_req);
                                data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;
                                cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);

                                if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
                                    success++;
                                    $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
                                end
                                
                                $display("dirty_storage when write_req is asserted befor data written  =%0b",dirty_storage[tr.address[11:5]]);
                                dirty_storage[tr.address[11:5]] = 1;
                                $display("dirty_storage_when write_req is asserted after data written  =%0b",dirty_storage[tr.address[11:5]]);
                                $display("WRITE HIT finally");
                                $display("============FIRST MISS Then HIT=======");

                            end
                    end
                    else if(valid_storage[tr.address[11:5]] && dirty_storage[tr.address[11:5]])  begin //Conflict Miss, Dirty Line write back the line then bring new ine from mem and serve cpu
                        $display("THIS is also the conflict miss with VALID 1and DIRTY 1 .......");
                        if(!tr.flush_req) begin
                            $display("MISS with VALID 1 and DIRTY 1 and flush_req 0 ...........");

                             //----------------------------------------------------------------------------------------

                            evicted_block_addr = {tag_storage[tr.address[11:5]],tr.address[11:5],5'b0};
                            evicted_data = data_storage[tr.address[11:5]];
                            evicted_be   = 32'hFFFF_FFFF;       // all f's

                            //----------------------------------------------------------------------------
                            cache_to_main_mem_data_expected = evicted_data;
                            $display("cache_to_main_mem_data_expected=0x%h  evicted_data=0x%h",cache_to_main_mem_data_expected, evicted_data );

                            


//===========================================================================================
//====================================== SNOOPING LOGIC (cache_allocate) ====================
//===========================================================================================

                            //SNOOPING LOGIC (cache_allocate) 
                            $display("[SCR] : : : : :  : tr.wb_check_rq=%0b",tr.wb_check_rq);
                            $display("[SCR] : : : : :  : tr.wb_check_addr=%0h",tr.wb_check_addr);
                            $display("[SCR] : : : : :  : tr.wb_check_hit=%0b",tr.wb_check_hit);
                            $display("[SCR] : : : : :  : tr.wb_check_data=%0h",tr.wb_check_data);
                                if (tr.wb_check_hit) begin
                                    data_storage[tr.address[11:5]]  = tr.wb_check_data;
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("REDED FORM BUFFER with wb_check_hit 1 .....");
                                end
                                else begin
                                    data_storage[tr.address[11:5]]  = tr.main_mem_to_cache_data;
                                    $display("tr.main_mem_to_cache_data=%0d data_storage[tr.address[11:5]]=%0d",tr.main_mem_to_cache_data,data_storage[tr.address[11:5]]);
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("REDED FORM BUFFER with wb_check_hit 0 .....");
                                end
//========================================================================================================
                            
                            
                             


//====================================================================================================
//------------------------------------- Write Back Buffer Reference Model ----------------------------
//====================================================================================================

    if (tr.wb_check_hit && tr.write_req) begin
        $display("Scoreboard: WRITE MERGE detected - WBB hit during write");
        $display("  WBB returned OLD data: 0x%h", tr.wb_check_data);
        $display("  Cache writing NEW data: 0x%h", tr.cpu_to_cache_data);
        
        hit_idx = -1;
        for (int i = 0; i < WBB_DEPTH; i++) begin
            search_idx = (wbb_rp + i) % WBB_DEPTH;
            if (wbb_valid[search_idx] && wbb_addr[search_idx] == tr.wb_check_addr) begin
                hit_idx = search_idx;
                break;
            end
        end
        
        if(hit_idx != -1) begin

            logical_idx = -1;
            for (int i = 0; i < wbb_count; i++) begin
                int temp_idx;
                temp_idx = (wbb_rp + i) % WBB_DEPTH;
                if (temp_idx == hit_idx) begin
                    logical_idx = i;
                    break;
                end
            end
            
            //$display("hit_idx =%0d (Physical), Logical=%0d", hit_idx, logical_idx);
            $display("hit_idx =%0d", hit_idx);
            $display("Merging NEW CPU data into WBB entry...");
            
            word_offset = tr.wb_check_addr[4:2];  
            bit_offset = word_offset * 32;       
            byte_offset = word_offset * 4;       
            
            wbb_data[hit_idx][bit_offset +: 32] = tr.cpu_to_cache_data;
            
            for(int b=0; b<4; b++) begin
                wbb_be[hit_idx][byte_offset + b] = 1'b1;
            end
            
            $display("MERGED NEW data 0x%h at word offset %0d", tr.cpu_to_cache_data, word_offset);
        end else begin
            $display("ERROR: WBB reported hit but no entry found in scoreboard!");
        end
    end 

    if (evicted_block_addr != 0) begin
        
        $display("Scoreboard: Handling EVICTION for addr=0x%h", evicted_block_addr);
        
        hit_idx = -1;
        for (int i = 0; i < WBB_DEPTH; i++) begin
            int search_idx;
            search_idx = (wbb_rp + i) % WBB_DEPTH;
            if (wbb_valid[search_idx] && wbb_addr[search_idx] == evicted_block_addr) begin
                hit_idx = search_idx;
                break;
            end
        end
        
        if(hit_idx != -1) begin
            int logical_idx = -1;
            for (int i = 0; i < wbb_count; i++) begin
                int temp_idx;
                temp_idx = (wbb_rp + i) % WBB_DEPTH;
                if (temp_idx == hit_idx) begin
                    logical_idx = i;
                    break;
                end
            end
            
            $display("  Updating existing WBB entry (Physical %0d, Logical %0d) with evicted data", 
                    hit_idx, logical_idx);

            wbb_data[hit_idx] = evicted_data;
            wbb_be[hit_idx] = evicted_be;  
            
            $display("  UPDATED with evicted cache line");
        end
        else begin
            if (wbb_count < WBB_DEPTH) begin
                wbb_addr[wbb_wp] = evicted_block_addr;
                wbb_data[wbb_wp] = evicted_data;
                wbb_be[wbb_wp]   = evicted_be;
                wbb_valid[wbb_wp] = 1'b1;
                
                $display("  NEW_SLOT_ALLOCATED for eviction at wp=%0d", wbb_wp);
                $display("  WBB NEW SLOT: RM_PREPARED.....");
                $display("    ADDR = 0x%h", evicted_block_addr);
                $display("    DATA = 0x%h", evicted_data);
                $display("    BE   = 0x%h", evicted_be);
                
                wbb_wp = (wbb_wp + 1);
                wbb_count = wbb_count + 1;

            end else begin
                $display("  WBB FULL - overwriting oldest entry at rp=%0d", wbb_rp);

                wbb_addr[wbb_rp] = evicted_block_addr;
                wbb_data[wbb_rp] = evicted_data;
                wbb_be[wbb_rp]   = evicted_be;
                wbb_valid[wbb_rp] = 1'b1;
                wbb_rp = (wbb_rp + 1);
            end
        end
        evicted_block_addr = 0;
    end


    // ------------------------------------------------------------
    // 3. DEBUG: FULL WBB STATE (CIRCULAR BUFFER)
    // ------------------------------------------------------------
    $display("-------- WBB STATE (RM) -----");
    $display("Read Pointer: %0d, Write Pointer: %0d, Count: %0d", 
            wbb_rp, wbb_wp, wbb_count);

    // First show physical slots in order
    for (int i = 0; i < WBB_DEPTH; i++) begin
        if (wbb_valid[i]) begin
            $display("Physical Slot %0d: ADDR=0x%h DATA=0x%h BE=0x%h",
                    i, wbb_addr[i], wbb_data[i], wbb_be[i]);
        end else begin
            $display("Physical Slot %0d: EMPTY", i);
        end
    end

    ////////////////////////////////////////////////////////


    //===============================================================================================
    // =================== Issue write (remove oldest entry at read pointer)  =======================
    //===============================================================================================

    $display("[SCR] tr.bus_free=%0b", tr.bus_free);

    // Issue write (remove oldest entry at read pointer)
    wb_inflight = 0; // Reset at beginning of each cycle
    if (tr.bus_free && !wb_inflight && wbb_count > 0) begin
        addr_to_mem = wbb_addr[wbb_rp];
        data_to_mem = wbb_data[wbb_rp];
        be_to_mem   = wbb_be[wbb_rp];
        wb_inflight = 1;
        
        $display("WBB ISSUE WRITE → ADDR=0x%h (Physical idx %0d, Logical 0)", 
                addr_to_mem, wbb_rp);
        $display("ISSUE WRITE DONE");
        
        $display("======= ISSUE WRITE STEP ======");
        $display("addr_to_mem = 0x%h", addr_to_mem);
        $display("data_to_mem = 0x%h", data_to_mem);
        $display("be_to_mem   = 0x%h", be_to_mem);
    end

    /////////////////////////////////////////////////////////////////////////////////////
    


    //===============================================================================================
    // =============================== Remove entry on memory ack ===================================
    //===============================================================================================
    
    $display("[SCR] tr.mem_ack=%0b", tr.mem_ack);

    if (tr.mem_ack && wb_inflight) begin
        // Get data before removing
        pop_addr = wbb_addr[wbb_rp];
        pop_data = wbb_data[wbb_rp];
        pop_be   = wbb_be[wbb_rp];
        
        // Mark current read pointer entry as invalid
        wbb_valid[wbb_rp] = 1'b0;
        
        // Update dirty storage
        dirty_storage[pop_addr[11:5]] = 0;
        
        // Move read pointer (circular)
        wbb_rp = (wbb_rp + 1) % WBB_DEPTH;
        wbb_count = wbb_count - 1;
        wb_inflight = 0;
        
        $display("========= REMOVING STEP ========");
        $display("Removed entry at physical idx %0d", 
                (wbb_rp == 0) ? WBB_DEPTH-1 : wbb_rp-1);
        $display("poped address = 0x%h", pop_addr);
        $display("poped data = 0x%h", pop_data);
        $display("poped byte enable = 0x%h", pop_be);
        $display("entry removed");
    end

    /////////////////////////////////////////////////////////////////////////////////////////////////////



    //===============================================================================================
    // =============================== Process request logic ========================================
    //===============================================================================================


        if(tr.read_req) begin
            cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
            $display("cache_to_cpu_data_expected=%0h",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32]);

        //===================================================================================
        if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
        success++;
        $display("expected=%0h actual=%0h success=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
        $display("READ_HIT finally huhu");
        $display("===== FIRST MISS THEN HIT =======");
        end
        else begin
                failure++;
                $display("expected=%0h actual=%0h failure=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
        end
        //===================================================================================
        
        end
        else if(tr.write_req) begin
            data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;
            cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
            $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);
        //===================================================================================
            if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
            success++;
            $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
        end
        else begin
                failure++;
                $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
        end
        //===================================================================================
            dirty_storage[tr.address[11:5]] = 1;
            $display("WRITE HIT");
            $display("======= FIRST MISS THEN HIT======");
        end

    /////////////////////////////////////////////////////////////////////////////////////////////////////

        end
    end
end



    // ─── SAMPLE COVERAGE ───
    cg_cache_operations.sample(
                .read_req     (tr.read_req),
                .write_req    (tr.write_req),
                .flush_req    (tr.flush_req),
                .flush_done   (tr.flush_done),
                .addr         (tr.address),
                .wb_check_rq  (tr.wb_check_rq),
                .wb_check_hit (tr.wb_check_hit),
                .hit_val      (hit),
                .miss_val     (miss),
                .line_valid   (valid_storage[tr.address[11:5]]),
                .line_dirty   (dirty_storage[tr.address[11:5]])
            );

            cg_wbb_state.sample(
                .count    (wbb_count),
                .wp       (wbb_wp),
                .rp       (wbb_rp),
                .inflight (wb_inflight)
            );





    //===============================================================================================
    // =============================== END OF (WBB & CACHE) REFERENCE MODEL =========================
    //===============================================================================================



    //===============================================================================================
    // =============================== SCOREBOARD VISUALIZATIONS ====================================
    //===============================================================================================
        
    $display("--------------------------------------------------------------------------------");
        $display(
    "@%0t | ADDR=0x%08h | TAG=0x%05h IDX=0x%02h OFF=%0d | RD=%0b WR=%0b FLUSH=%0b",
    $time,
    tr.address,
    tr.address[31:12],
    tr.address[11:5],
    tr.address[4:2],
    tr.read_req,
    tr.write_req,
    tr.flush_req
    );
    
        $display(
    "CPU->CACHE DATA = 0x%08h | MEM->CACHE DATA = 0x%032h",
    tr.cpu_to_cache_data,
    tr.main_mem_to_cache_data
    );
    
        $display(
    "VALID=%0b DIRTY=%0b | STORED_TAG=0x%05h | HIT=%0b MISS=%0b",
    valid_storage[tr.address[11:5]],
    dirty_storage[tr.address[11:5]],
    tag_storage[tr.address[11:5]],
    hit,
    miss
    );
    
        $display(
    "CACHE_LINE = 0x%032h",
    data_storage[tr.address[11:5]]
    );
    
        $display(
    "EXPECTED: CACHE->CPU = 0x%08h | CACHE->MEM = 0x%032h | FLUSH_DONE=%0b",
    cache_to_cpu_data_expected,
    cache_to_main_mem_data_expected,
    flush_done_expected
    );
    
    $display("--------------------------------------------------------------------------------\n");
    endtask

    // optional - call from test finish
    function void report_coverage();
        $display("\n=== Functional Coverage Report ===");
        $display("Cache ops  : %3.2f %%", cg_cache_operations.get_inst_coverage());
        $display("WBB states : %3.2f %%", cg_wbb_state.get_inst_coverage());
        $display("===================================\n");
    endfunction
endclass
*/























/*

`include "transaction.sv"

class scoreboard;
    
    //------------------- TWO SEPARATE MAILBOXES ------------------------
    mailbox #(transaction) mon2scr_cpu;    // CPU transactions
    mailbox #(transaction) mon2scr_wbb;    // WBB transactions

    //------------------- Interface -----------------------
    virtual cache_interface vif;

    //---------------------- Success/Failure ---------------
    int success,failure;
    int cpu_trans_count = 0;
    int wbb_trans_count = 0;

    //------------------- Reference model signals -------------------------
    logic [255:0] data_storage [0:127];
    logic [19:0] tag_storage [0:127]; 
    logic valid_storage [0:127]; 
    logic dirty_storage [0:127]; 

    logic hit;
    logic miss;

    logic [31:0]  cache_to_cpu_data_expected;
    logic [255:0] cache_to_main_mem_data_expected; 
    logic flush_done_expected;
    logic read_mem_req_expected;
    logic write_mem_req_expected;
    logic [31:0] cpu_to_cache_data_expected;
    logic wb_full_expected;


    // ----------------- WBB Reference model storages -----------------------
    localparam WBB_DEPTH = 8;
    logic [31:0]  wbb_addr [0:WBB_DEPTH-1];
    logic [255:0] wbb_data [0:WBB_DEPTH-1];
    logic [31:0]  wbb_be   [0:WBB_DEPTH-1];
    logic         wbb_valid[0:WBB_DEPTH-1];
    logic [2:0]   wbb_wp = 0;      // Write pointer (0-7)
    logic [2:0]   wbb_rp = 0;      // Read pointer (0-7)
    logic [3:0]   wbb_count = 0;   // Number of valid entries (0-8)

    int hit_idx;
    bit wb_inflight;


    // ------------------------------- Remove entry signals ------------------
    logic [31:0]       pop_addr;
    logic [255:0]      pop_data;
    logic [31:0]       pop_be;
    logic [31:0]       addr_to_mem;
    logic [255:0]      data_to_mem;
    logic [31:0]       be_to_mem;

    // ------------------------ Internalaly prepared signals ------------------
    logic [31:0] evicted_block_addr;
    logic [255:0] evicted_data;
    logic [31:0] evicted_be;

    int word_offset;
    int bit_offset;
    int byte_offset;
    int search_idx;
    int logical_idx;


    //------------------- PENDING TRANSACTION BUFFERS -------------------------
    // Store CPU transactions waiting for WBB response
    transaction pending_cpu_trans[$];
    // Store WBB responses waiting for CPU transaction  
    transaction pending_wbb_trans[$];



    //---------------------------- CONSTRUCTOR ----------------------------
    function new(mailbox #(transaction) mon2scr_cpu, mailbox #(transaction) mon2scr_wbb, virtual cache_interface vif);
        this.vif = vif;
        this.mon2scr_cpu = mon2scr_cpu;
        this.mon2scr_wbb = mon2scr_wbb;

         // Initialize WBB circular buffer
        for (int i = 0; i < 8; i++) begin
            wbb_addr[i] = '0;
            wbb_data[i] = '0;
            wbb_be[i]   = '0;
            wbb_valid[i] = 1'b0;
        end
        wbb_wp = 0;
        wbb_rp = 0;
        wbb_count = 0;


        //cache storages initialization
        for (int i = 0; i < 128; i++) begin
            valid_storage[i] = 0;
            dirty_storage[i] = 0;
            tag_storage[i]   = '0;
            data_storage[i]  = '0;
        end

        //internal signals initializations
        
        hit_idx                    = -1;
        hit                        = 0;
        miss                       = 0;
        success                    = 0;
        failure                    = 0;
        cache_to_cpu_data_expected = '0;
        flush_done_expected        = 0;
        read_mem_req_expected      = 0;
        write_mem_req_expected     = 0;
        wb_full_expected           = 0;
        cpu_to_cache_data_expected = 0;
        wb_inflight                = 0;
        
        // Clear pending buffers
        pending_cpu_trans.delete();
        pending_wbb_trans.delete();
    endfunction




    //-------------------------------- SCOREBOARD RUN TASK -----------------------
    task scr_run();
        transaction tr;
        bit transaction_processed;
        transaction wbb_tr;
        transaction cpu_copy;
        transaction cpu_tr;
        transaction combined_tr;
        transaction wbb_copy;
        int i,j;
        int wbb_idx;
        bit wbb_found;
        bit cpu_found;
        int cpu_idx;

        int index;
        logic [19:0] current_tag;
        logic current_valid;

       
        forever begin
            transaction_processed = 0;
            
            // STEP 1: FIRST CHECK IF WE CAN MATCH PENDING TRANSACTIONS
            if (pending_cpu_trans.size() > 0 && pending_wbb_trans.size() > 0) begin
                // Try to match pending CPU with pending WBB
                for ( i = 0; i < pending_cpu_trans.size(); i++) begin
                    for ( j = 0; j < pending_wbb_trans.size(); j++) begin
                        if (pending_cpu_trans[i].address[31:5] == pending_wbb_trans[j].wb_check_addr[31:5]) begin
                            //$display("\n[SCR] MATCH FOUND: CPU addr=%h with WBB addr=%h", 
                                     //pending_cpu_trans[i].address, pending_wbb_trans[j].wb_check_addr);
                            
                            // Create combined transaction
                            tr = new();
                            
                            // Copy CPU fields
                            tr.read_req = pending_cpu_trans[i].read_req;
                            tr.write_req = pending_cpu_trans[i].write_req;
                            tr.flush_req = pending_cpu_trans[i].flush_req;
                            tr.address = pending_cpu_trans[i].address;
                            tr.cpu_to_cache_data = pending_cpu_trans[i].cpu_to_cache_data;
                            tr.cache_to_cpu_data = pending_cpu_trans[i].cache_to_cpu_data;
                            tr.main_mem_to_cache_data = pending_cpu_trans[i].main_mem_to_cache_data;
                            tr.stall = pending_cpu_trans[i].stall;
                            tr.flush_done = pending_cpu_trans[i].flush_done;
                            
                            // Copy WBB fields
                            tr.wb_check_rq = pending_wbb_trans[j].wb_check_rq;
                            tr.wb_check_addr = pending_wbb_trans[j].wb_check_addr;
                            tr.wb_check_hit = pending_wbb_trans[j].wb_check_hit;
                            tr.wb_check_data = pending_wbb_trans[j].wb_check_data;
                            
                            // Process combined transaction
                            process_combined_transaction(tr);
                            
                            // Remove matched transactions
                            pending_cpu_trans.delete(i);
                            pending_wbb_trans.delete(j);
                            transaction_processed = 1;
                            break;
                        end
                    end
                    if (transaction_processed) break;
                end
            end
            
            // STEP 2: IF NO MATCH, CHECK CPU MAILBOX
            if (!transaction_processed && mon2scr_cpu.num() > 0) begin
                mon2scr_cpu.get(tr);

            //============================ PRIORITY FOR GLOBAL FLUSH OPERATION ==========================================

                if(tr.flush_req) begin
                $display("GLOBEL FLUSH REQUEST RECEIVED");
                    flush_done_expected=1;
                    $display("flush_done_expected =%0b",flush_done_expected);

                    
                        //====================== COMPARISON (RM VS DUT )==========================
                        if(flush_done_expected==tr.flush_done) begin
                            success++;
                            $display("expected=%0b actual=%0b success=%0b",flush_done_expected,tr.flush_done,success);
                            $display("=============================================================================");
                            $display("FLUSH SUCCESSFULLY");
                            $display("=============================================================================");

                        end
                        else begin
                            failure++;
                            $display("expected=%0b actual=%0b failure=%0b",flush_done_expected,tr.flush_done,failure);
                        end
                        //========================================================================


                    for(int i=0;i<128;i++) begin
                        if(dirty_storage[i] && valid_storage[i]) begin
                            dirty_storage[i] = 0;
                            flush_done_expected=0;
                        end
                    end
                end
                

            //===============================================================================================

                transaction_processed = 1;
                cpu_trans_count++;
                //$display("\n[SCR] CPU Transaction #%0d received: wr=%0d rd=%0d addr=%h",cpu_trans_count, tr.write_req, tr.read_req, tr.address);
                
                // Check if this is likely a HIT (no WBB needed)
                index = tr.address[11:5];
                current_tag = tag_storage[index];
                current_valid = valid_storage[index];
                
                // Check if it's a HIT (tag matches and valid)
                if(tr.address[31:12] == current_tag && current_valid) begin
                    //$display("[SCR] Direct HIT detected! Processing immediately.");
                    
                    // For HIT, we don't need WBB - set default values
                    tr.wb_check_rq = 0;
                    tr.wb_check_addr = '0;
                    tr.wb_check_hit = 0;
                    tr.wb_check_data = '0;
                    
                    // Process as combined transaction
                    process_combined_transaction(tr);
                    transaction_processed = 1;
                end
                else begin
                    //$display("[SCR] MISS detected, need WBB response.");
                    
                    // Check if we have WBB response for this address
                    wbb_found = 0;
                    wbb_idx = -1;
                    
                    for ( i = 0; i < pending_wbb_trans.size(); i++) begin
                        if (pending_wbb_trans[i].wb_check_addr == tr.address) begin
                            wbb_found = 1;
                            wbb_tr = pending_wbb_trans[i];
                            wbb_idx = i;
                            break;
                        end
                    end
                    
                    if (wbb_found) begin
                        //$display("[SCR] Found matching WBB response for address %h", tr.address);
                        
                        // Add WBB fields to CPU transaction
                        tr.wb_check_rq = wbb_tr.wb_check_rq;
                        tr.wb_check_addr = wbb_tr.wb_check_addr;
                        tr.wb_check_hit = wbb_tr.wb_check_hit;
                        tr.wb_check_data = wbb_tr.wb_check_data;
                        
                        // Process combined transaction
                        process_combined_transaction(tr);
                        
                        // Remove used WBB response
                        pending_wbb_trans.delete(wbb_idx);
                    end
                    else begin
                        //$display("[SCR] No WBB response yet - storing CPU transaction");
                        
                        // Store CPU transaction for later
                        cpu_copy = new();
                        cpu_copy.read_req = tr.read_req;
                        cpu_copy.write_req = tr.write_req;
                        cpu_copy.flush_req = tr.flush_req;
                        cpu_copy.address = tr.address;
                        cpu_copy.cpu_to_cache_data = tr.cpu_to_cache_data;
                        cpu_copy.cache_to_cpu_data = tr.cache_to_cpu_data;
                        cpu_copy.main_mem_to_cache_data = tr.main_mem_to_cache_data;
                        cpu_copy.stall = tr.stall;
                        cpu_copy.flush_done = tr.flush_done;
                        pending_cpu_trans.push_back(cpu_copy);
                    end
                    transaction_processed = 1;
                end
            end
            
            // STEP 3: IF NO CPU, CHECK WBB MAILBOX
            if (!transaction_processed && mon2scr_wbb.num() > 0) begin
                mon2scr_wbb.get(tr);
                wbb_trans_count++;
                //$display("\n[SCR] WBB Transaction #%0d received", wbb_trans_count);
                //$display("[SCR] WBB: rq=%0b addr=%h hit=%0b data=%h",tr.wb_check_rq, tr.wb_check_addr, tr.wb_check_hit, tr.wb_check_data);
                
                // Check if we have CPU transaction for this address
                cpu_found = 0;
                cpu_idx = -1;
                
                for ( i = 0; i < pending_cpu_trans.size(); i++) begin
                    if (pending_cpu_trans[i].address == tr.wb_check_addr) begin
                        cpu_found = 1;
                        cpu_tr = pending_cpu_trans[i];
                        cpu_idx = i;
                        break;
                    end
                end
                
                if (cpu_found) begin
                    //$display("[SCR] Found matching CPU transaction for address %h", tr.wb_check_addr);
                    
                    // Create combined transaction
                    combined_tr = new();
                    
                    // Copy CPU fields
                    combined_tr.read_req = cpu_tr.read_req;
                    combined_tr.write_req = cpu_tr.write_req;
                    combined_tr.flush_req = cpu_tr.flush_req;
                    combined_tr.address = cpu_tr.address;
                    combined_tr.cpu_to_cache_data = cpu_tr.cpu_to_cache_data;
                    combined_tr.cache_to_cpu_data = cpu_tr.cache_to_cpu_data;
                    combined_tr.main_mem_to_cache_data = cpu_tr.main_mem_to_cache_data;
                    combined_tr.stall = cpu_tr.stall;
                    combined_tr.flush_done = cpu_tr.flush_done;
                    
                    // Copy WBB fields
                    combined_tr.wb_check_rq = tr.wb_check_rq;
                    combined_tr.wb_check_addr = tr.wb_check_addr;
                    combined_tr.wb_check_hit = tr.wb_check_hit;
                    combined_tr.wb_check_data = tr.wb_check_data;
                    
                    // Process combined transaction
                    process_combined_transaction(combined_tr);
                    
                    // Remove used CPU transaction
                    pending_cpu_trans.delete(cpu_idx);
                end
                else begin
                    //$display("[SCR] No CPU transaction yet - storing WBB response");
                    
                    // Store WBB response for later
                    wbb_copy = new();
                    wbb_copy.wb_check_rq = tr.wb_check_rq;
                    wbb_copy.wb_check_addr = tr.wb_check_addr;
                    wbb_copy.wb_check_hit = tr.wb_check_hit;
                    wbb_copy.wb_check_data = tr.wb_check_data;
                    pending_wbb_trans.push_back(wbb_copy);
                end
                transaction_processed = 1;
            end
            
            // STEP 4: IF NO TRANSACTIONS AT ALL, WAIT
            if (!transaction_processed) begin
                @(posedge vif.clk);
            end
        end
    endtask

    // ============================================================
    // PROCESS COMBINED TRANSACTION 
    // ============================================================
    task process_combined_transaction(transaction tr);


//===========================================================================================
//========================= START OF (DATA CACHE) REFERENCE MODEL ===========================
//===========================================================================================




                // cache hit senario
                if(tr.address[31:12]==tag_storage[tr.address[11:5]] && valid_storage[tr.address[11:5]]) hit=1;
                else hit=0;

                // cache miss senario
                if(!hit && (tr.read_req || tr.write_req)) miss=1;
                else miss=0;


                if(hit) begin
                    $display("ITS HIT.....");
                    if(tr.read_req) begin
                        $display("This is read req case.......");
                        cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];

                        //--------------------------
                        if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
                        success++;
                        $display("expected=%0h actual=%0h success=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
                        $display("READ HIT");
                        $display("======= DIRECT HIT==========");
                        end
                        else begin
                             failure++;
                             $display("expected=%0h actual=%0h failure=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
                        end
                        //--------------------------

                    end
                    else if(tr.write_req) begin
                        $display("This is write req case ......");
                        data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;
                        cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                        $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);

                        if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
                            success++;
                            $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
                        end
                        else begin
                                failure++;
                                $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
                        end

                        $display("HERE DATA COMMING FROM CPU IS WRITTEN SUCCESSFULLY =%0h  THIS IS THE ACTUAL DATA COMMING FROM CPU=%0h",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32],tr.cpu_to_cache_data);
                        dirty_storage[tr.address[11:5]] = 1;
                        $display("Here DIRTY BIT is also set to 1 cuz data is just written = %0b",dirty_storage[tr.address[11:5]]);
                        $display("WRITE HIT");
                        $display("======== DIRECT HIT==========");
                    end
                end

                if(miss) begin
                    if(!valid_storage[tr.address[11:5]]) begin //cold miss as data is not valid so no need for write back just overwrite it
                        $display("This is the cold miss with valid 0 .....");

//===========================================================================================
//====================================== SNOOPING LOGIC (cache_allocate) ====================
//===========================================================================================

                            $display("[SCR] : : : : :  : tr.wb_check_rq=%0b",tr.wb_check_rq);
                            $display("[SCR] : : : : :  : tr.wb_check_addr=%0h",tr.wb_check_addr);
                            $display("[SCR] : : : : :  : tr.wb_check_hit=%0b",tr.wb_check_hit);
                            $display("[SCR] : : : : :  : tr.wb_check_data=%0h",tr.wb_check_data);

                                if (tr.wb_check_hit) begin
                                    data_storage[tr.address[11:5]]  = tr.wb_check_data;
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 1 .......");
                                end
                                else begin
                                    data_storage[tr.address[11:5]]  = tr.main_mem_to_cache_data;
                                    $display("tr.main_mem_to_cache_data=%0h",tr.main_mem_to_cache_data);
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 0 .......");
                                end
//--------------------------------------------------------------------------------------------
                           


    //===============================================================================================
    // =============================== Process request logic ========================================
    //===============================================================================================
                            if(tr.read_req) begin
                                $display("Its read_req = %0b",tr.read_req);
                                    cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                    $display("cache_to_cpu_data_expected=%0d",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32]);
                                //--------------------------
                                if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
                                success++;
                                $display("expected=%0d actual=%0d success=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
                                $display("READ HIT finally");
                                $display("============FIRST MISS Then HIT=======");
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0d actual=%0d failure=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
                                end
                                //--------------------------

                            end
                            else if(tr.write_req) begin
                                $display("tr.write_re =%0b",tr.write_req);
                                data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;

                                cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);

                                if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
                                    success++;
                                    $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
                                end

                                $display("data_storage for data to be written =%0h  data_from_cpu=%0h",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32],tr.cpu_to_cache_data);
                                $display("dirty_storage when write_req is asserted befor data written  =%0b",dirty_storage[tr.address[11:5]]);
                                dirty_storage[tr.address[11:5]] = 1;
                                $display("dirty_storage_when write_req is asserted after data written  =%0b",dirty_storage[tr.address[11:5]]);
                                $display("WRITE HIT finally");
                                $display("============FIRST MISS Then HIT=======");
                            end
                    end
                    else if (valid_storage[tr.address[11:5]] && !dirty_storage[tr.address[11:5]]) begin  //Conflict Miss, Clean Line as data is dirty no need to write back overwrite it
                        $display("This is also conflict miss with valid 1 and dirty 0 ..........");
                        
//===========================================================================================
//====================================== SNOOPING LOGIC (cache_allocate) ====================
//===========================================================================================

                            $display("[SCR] : : : : :  : tr.wb_check_rq=%0b",tr.wb_check_rq);
                            $display("[SCR] : : : : :  : tr.wb_check_addr=%0h",tr.wb_check_addr);
                            $display("[SCR] : : : : :  : tr.wb_check_hit=%0b",tr.wb_check_hit);
                            $display("[SCR] : : : : :  : tr.wb_check_data=%0h",tr.wb_check_data);
                                if (tr.wb_check_hit) begin
                                    data_storage[tr.address[11:5]]  = tr.wb_check_data;
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 1 .......");
                                end
                                else begin
                                    data_storage[tr.address[11:5]]  = tr.main_mem_to_cache_data;
                                    $display("tr.main_mem_to_cache_data=%0h",tr.main_mem_to_cache_data);
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("READED FORM BUFFER with wb_check_hit 0 .......");
                                end


    //===============================================================================================
    // =============================== Process request logic ========================================
    //===============================================================================================

                            if(tr.read_req) begin
                                $display("Its read_req = %0b",tr.read_req);
                                    cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                    $display("cache_to_cpu_data_expected=%0d",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32]);                      
                                //--------------------------
                                if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
                                success++;
                                $display("expected=%0b actual=%0b success=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
                                $display("READ HIT finally");
                                $display("============FIRST MISS Then HIT=======");
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0b actual=%0b failure=%0b",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
                                end
                                //--------------------------



                            end
                            else if(tr.write_req) begin
                                $display("tr.write_re =%0b",tr.write_req);
                                data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;
                                cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
                                $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);

                                if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
                                    success++;
                                    $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
                                end
                                else begin
                                     failure++;
                                     $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
                                end
                                
                                $display("dirty_storage when write_req is asserted befor data written  =%0b",dirty_storage[tr.address[11:5]]);
                                dirty_storage[tr.address[11:5]] = 1;
                                $display("dirty_storage_when write_req is asserted after data written  =%0b",dirty_storage[tr.address[11:5]]);
                                $display("WRITE HIT finally");
                                $display("============FIRST MISS Then HIT=======");

                            end
                    end
                    else if(valid_storage[tr.address[11:5]] && dirty_storage[tr.address[11:5]])  begin //Conflict Miss, Dirty Line write back the line then bring new ine from mem and serve cpu
                        $display("THIS is also the conflict miss with VALID 1and DIRTY 1 .......");
                        if(!tr.flush_req) begin
                            $display("MISS with VALID 1 and DIRTY 1 and flush_req 0 ...........");

                             //----------------------------------------------------------------------------------------

                            evicted_block_addr = {tag_storage[tr.address[11:5]],tr.address[11:5],5'b0};
                            evicted_data = data_storage[tr.address[11:5]];
                            evicted_be   = 32'hFFFF_FFFF;       // all f's

                            //----------------------------------------------------------------------------
                            cache_to_main_mem_data_expected = evicted_data;
                            $display("cache_to_main_mem_data_expected=0x%h  evicted_data=0x%h",cache_to_main_mem_data_expected, evicted_data );

                            


//===========================================================================================
//====================================== SNOOPING LOGIC (cache_allocate) ====================
//===========================================================================================

                            //SNOOPING LOGIC (cache_allocate) 
                            $display("[SCR] : : : : :  : tr.wb_check_rq=%0b",tr.wb_check_rq);
                            $display("[SCR] : : : : :  : tr.wb_check_addr=%0h",tr.wb_check_addr);
                            $display("[SCR] : : : : :  : tr.wb_check_hit=%0b",tr.wb_check_hit);
                            $display("[SCR] : : : : :  : tr.wb_check_data=%0h",tr.wb_check_data);
                                if (tr.wb_check_hit) begin
                                    data_storage[tr.address[11:5]]  = tr.wb_check_data;
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("REDED FORM BUFFER with wb_check_hit 1 .....");
                                end
                                else begin
                                    data_storage[tr.address[11:5]]  = tr.main_mem_to_cache_data;
                                    $display("tr.main_mem_to_cache_data=%0d data_storage[tr.address[11:5]]=%0d",tr.main_mem_to_cache_data,data_storage[tr.address[11:5]]);
                                    tag_storage[tr.address[11:5]]   = tr.address[31:12];
                                    valid_storage[tr.address[11:5]] = 1;
                                    $display("REDED FORM BUFFER with wb_check_hit 0 .....");
                                end
//========================================================================================================
                            
                            
                             


//====================================================================================================
//------------------------------------- Write Back Buffer Reference Model ----------------------------
//====================================================================================================

    if (tr.wb_check_hit && tr.write_req) begin
        $display("Scoreboard: WRITE MERGE detected - WBB hit during write");
        $display("  WBB returned OLD data: 0x%h", tr.wb_check_data);
        $display("  Cache writing NEW data: 0x%h", tr.cpu_to_cache_data);
        
        hit_idx = -1;
        for (int i = 0; i < WBB_DEPTH; i++) begin
            search_idx = (wbb_rp + i) % WBB_DEPTH;
            if (wbb_valid[search_idx] && wbb_addr[search_idx] == tr.wb_check_addr) begin
                hit_idx = search_idx;
                break;
            end
        end
        
        if(hit_idx != -1) begin

            logical_idx = -1;
            for (int i = 0; i < wbb_count; i++) begin
                int temp_idx;
                temp_idx = (wbb_rp + i) % WBB_DEPTH;
                if (temp_idx == hit_idx) begin
                    logical_idx = i;
                    break;
                end
            end
            
            //$display("hit_idx =%0d (Physical), Logical=%0d", hit_idx, logical_idx);
            $display("hit_idx =%0d", hit_idx);
            $display("Merging NEW CPU data into WBB entry...");
            
            word_offset = tr.wb_check_addr[4:2];  
            bit_offset = word_offset * 32;       
            byte_offset = word_offset * 4;       
            
            wbb_data[hit_idx][bit_offset +: 32] = tr.cpu_to_cache_data;
            
            for(int b=0; b<4; b++) begin
                wbb_be[hit_idx][byte_offset + b] = 1'b1;
            end
            
            $display("MERGED NEW data 0x%h at word offset %0d", tr.cpu_to_cache_data, word_offset);
        end else begin
            $display("ERROR: WBB reported hit but no entry found in scoreboard!");
        end
    end 

    if (evicted_block_addr != 0) begin
        
        $display("Scoreboard: Handling EVICTION for addr=0x%h", evicted_block_addr);
        
        hit_idx = -1;
        for (int i = 0; i < WBB_DEPTH; i++) begin
            int search_idx;
            search_idx = (wbb_rp + i) % WBB_DEPTH;
            if (wbb_valid[search_idx] && wbb_addr[search_idx] == evicted_block_addr) begin
                hit_idx = search_idx;
                break;
            end
        end
        
        if(hit_idx != -1) begin
            int logical_idx = -1;
            for (int i = 0; i < wbb_count; i++) begin
                int temp_idx;
                temp_idx = (wbb_rp + i) % WBB_DEPTH;
                if (temp_idx == hit_idx) begin
                    logical_idx = i;
                    break;
                end
            end
            
            $display("  Updating existing WBB entry (Physical %0d, Logical %0d) with evicted data", 
                    hit_idx, logical_idx);

            wbb_data[hit_idx] = evicted_data;
            wbb_be[hit_idx] = evicted_be;  
            
            $display("  UPDATED with evicted cache line");
        end
        else begin
            if (wbb_count < WBB_DEPTH) begin
                wbb_addr[wbb_wp] = evicted_block_addr;
                wbb_data[wbb_wp] = evicted_data;
                wbb_be[wbb_wp]   = evicted_be;
                wbb_valid[wbb_wp] = 1'b1;
                
                $display("  NEW_SLOT_ALLOCATED for eviction at wp=%0d", wbb_wp);
                $display("  WBB NEW SLOT: RM_PREPARED.....");
                $display("    ADDR = 0x%h", evicted_block_addr);
                $display("    DATA = 0x%h", evicted_data);
                $display("    BE   = 0x%h", evicted_be);
                
                wbb_wp = (wbb_wp + 1);
                wbb_count = wbb_count + 1;

            end else begin
                $display("  WBB FULL - overwriting oldest entry at rp=%0d", wbb_rp);

                wbb_addr[wbb_rp] = evicted_block_addr;
                wbb_data[wbb_rp] = evicted_data;
                wbb_be[wbb_rp]   = evicted_be;
                wbb_valid[wbb_rp] = 1'b1;
                wbb_rp = (wbb_rp + 1);
            end
        end
        evicted_block_addr = 0;
    end


    // ------------------------------------------------------------
    // 3. DEBUG: FULL WBB STATE (CIRCULAR BUFFER)
    // ------------------------------------------------------------
    $display("-------- WBB STATE (RM) -----");
    $display("Read Pointer: %0d, Write Pointer: %0d, Count: %0d", 
            wbb_rp, wbb_wp, wbb_count);

    // First show physical slots in order
    for (int i = 0; i < WBB_DEPTH; i++) begin
        if (wbb_valid[i]) begin
            $display("Physical Slot %0d: ADDR=0x%h DATA=0x%h BE=0x%h",
                    i, wbb_addr[i], wbb_data[i], wbb_be[i]);
        end else begin
            $display("Physical Slot %0d: EMPTY", i);
        end
    end

    ////////////////////////////////////////////////////////


    //===============================================================================================
    // =================== Issue write (remove oldest entry at read pointer)  =======================
    //===============================================================================================

    $display("[SCR] tr.bus_free=%0b", tr.bus_free);

    // Issue write (remove oldest entry at read pointer)
    wb_inflight = 0; // Reset at beginning of each cycle
    if (tr.bus_free && !wb_inflight && wbb_count > 0) begin
        addr_to_mem = wbb_addr[wbb_rp];
        data_to_mem = wbb_data[wbb_rp];
        be_to_mem   = wbb_be[wbb_rp];
        wb_inflight = 1;
        
        $display("WBB ISSUE WRITE → ADDR=0x%h (Physical idx %0d, Logical 0)", 
                addr_to_mem, wbb_rp);
        $display("ISSUE WRITE DONE");
        
        $display("======= ISSUE WRITE STEP ======");
        $display("addr_to_mem = 0x%h", addr_to_mem);
        $display("data_to_mem = 0x%h", data_to_mem);
        $display("be_to_mem   = 0x%h", be_to_mem);
    end

    /////////////////////////////////////////////////////////////////////////////////////
    


    //===============================================================================================
    // =============================== Remove entry on memory ack ===================================
    //===============================================================================================
    
    $display("[SCR] tr.mem_ack=%0b", tr.mem_ack);

    if (tr.mem_ack && wb_inflight) begin
        // Get data before removing
        pop_addr = wbb_addr[wbb_rp];
        pop_data = wbb_data[wbb_rp];
        pop_be   = wbb_be[wbb_rp];
        
        // Mark current read pointer entry as invalid
        wbb_valid[wbb_rp] = 1'b0;
        
        // Update dirty storage
        dirty_storage[pop_addr[11:5]] = 0;
        
        // Move read pointer (circular)
        wbb_rp = (wbb_rp + 1) % WBB_DEPTH;
        wbb_count = wbb_count - 1;
        wb_inflight = 0;
        
        $display("========= REMOVING STEP ========");
        $display("Removed entry at physical idx %0d", 
                (wbb_rp == 0) ? WBB_DEPTH-1 : wbb_rp-1);
        $display("poped address = 0x%h", pop_addr);
        $display("poped data = 0x%h", pop_data);
        $display("poped byte enable = 0x%h", pop_be);
        $display("entry removed");
    end

    /////////////////////////////////////////////////////////////////////////////////////////////////////



    //===============================================================================================
    // =============================== Process request logic ========================================
    //===============================================================================================


        if(tr.read_req) begin
            cache_to_cpu_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
            $display("cache_to_cpu_data_expected=%0h",data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32]);

        //===================================================================================
        if(cache_to_cpu_data_expected==tr.cache_to_cpu_data) begin
        success++;
        $display("expected=%0h actual=%0h success=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,success);
        $display("READ_HIT finally huhu");
        $display("===== FIRST MISS THEN HIT =======");
        end
        else begin
                failure++;
                $display("expected=%0h actual=%0h failure=%0d",cache_to_cpu_data_expected , tr.cache_to_cpu_data,failure);
        end
        //===================================================================================
        
        end
        else if(tr.write_req) begin
            data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32] = tr.cpu_to_cache_data;
            cpu_to_cache_data_expected = data_storage[tr.address[11:5]][(tr.address[4:2]*32) +: 32];
            $display("cpu_to_cache_data_expected=%0h",cpu_to_cache_data_expected);
        //===================================================================================
            if(cpu_to_cache_data_expected==tr.cpu_to_cache_data) begin
            success++;
            $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,success);
        end
        else begin
                failure++;
                $display("expected=%0h actual=%0h success=%0b",cpu_to_cache_data_expected , tr.cpu_to_cache_data,failure);
        end
        //===================================================================================
            dirty_storage[tr.address[11:5]] = 1;
            $display("WRITE HIT");
            $display("======= FIRST MISS THEN HIT======");
        end

    /////////////////////////////////////////////////////////////////////////////////////////////////////

        end
    end
end


    //===============================================================================================
    // =============================== END OF (WBB & CACHE) REFERENCE MODEL =================================
    //===============================================================================================



    //===============================================================================================
    // =============================== SCOREBOARD VISUALIZATIONS ====================================
    //===============================================================================================
        
    $display("--------------------------------------------------------------------------------");
        $display(
    "@%0t | ADDR=0x%08h | TAG=0x%05h IDX=0x%02h OFF=%0d | RD=%0b WR=%0b FLUSH=%0b",
    $time,
    tr.address,
    tr.address[31:12],
    tr.address[11:5],
    tr.address[4:2],
    tr.read_req,
    tr.write_req,
    tr.flush_req
    );
    
        $display(
    "CPU->CACHE DATA = 0x%08h | MEM->CACHE DATA = 0x%032h",
    tr.cpu_to_cache_data,
    tr.main_mem_to_cache_data
    );
    
        $display(
    "VALID=%0b DIRTY=%0b | STORED_TAG=0x%05h | HIT=%0b MISS=%0b",
    valid_storage[tr.address[11:5]],
    dirty_storage[tr.address[11:5]],
    tag_storage[tr.address[11:5]],
    hit,
    miss
    );
    
        $display(
    "CACHE_LINE = 0x%032h",
    data_storage[tr.address[11:5]]
    );
    
        $display(
    "EXPECTED: CACHE->CPU = 0x%08h | CACHE->MEM = 0x%032h | FLUSH_DONE=%0b",
    cache_to_cpu_data_expected,
    cache_to_main_mem_data_expected,
    flush_done_expected
    );
    
    $display("--------------------------------------------------------------------------------\n");
    endtask
endclass

*/