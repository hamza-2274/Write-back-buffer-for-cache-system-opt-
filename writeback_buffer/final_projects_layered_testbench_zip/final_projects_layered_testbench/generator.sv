//======================================================================================
//-------------------------------- GENERATOR WITH RANDOMIZATION ------------------------
//======================================================================================

`include "transaction.sv"

class generator;

    mailbox #(transaction) gen2drv;
    mailbox #(bit)         drv_done_gen;
    virtual cache_interface vif;

    int trans_count = 0;

    // NEW: Keep last 4 evicted block addresses to bias toward them
    logic [31:0] recent_evicted_blocks[4];
    int evicted_count = 0;  // how many valid entries

    function new(mailbox #(transaction) gen2drv,
                 mailbox #(bit) drv_done_gen,
                 virtual cache_interface vif);
        this.gen2drv      = gen2drv;
        this.drv_done_gen = drv_done_gen;
        this.vif          = vif;
        foreach (recent_evicted_blocks[i]) recent_evicted_blocks[i] = 0;
    endfunction

    task gen_run();
        transaction tr;
        bit dummy;

        forever begin
            tr = new();

            // 30% chance to bias toward a recently evicted block (if any exist)
            if (evicted_count > 0 && $urandom_range(0, 99) < 30) begin
                int idx = $urandom_range(0, evicted_count-1);
                tr.address = recent_evicted_blocks[idx] + ($urandom_range(0, 15) << 2);  // same block, random word
                tr.scenario_type = "wbb_hit_bias";
                assert(tr.randomize() with {
                    read_req == 1;           // prefer read to force WBB check
                    write_req == 0;
                    flush_req == 0;
                });
                tr.display($sformatf("GEN T%0d [wbb_hit_bias]", trans_count+1));
            end else begin


/*
                // Normal mode selection
                int mode = $urandom_range(0, 100);
                if (mode < 80)        normal_random_mode(tr);
                else if (mode < 65)   conflict_hammer_mode(tr);
                else if (mode < 55)   merge_stress_mode(tr);
                else if (mode < 40)                  wbb_fill_mode(tr);
                else if (mode < 30)   flush_stress_mode(tr);
                
*/


                           
                // Normal mode selection
                int mode = $urandom_range(0, 100);
                if (mode < 80)   conflict_hammer_mode(tr);
                else if (mode < 70)        normal_random_mode(tr);
                else if (mode < 50)   merge_stress_mode(tr);
                else if (mode < 40)   flush_stress_mode(tr);
                else                  wbb_fill_mode(tr);




/*
                // Normal mode selection
                int mode = $urandom_range(0, 100);
                if (mode < 80)        normal_random_mode(tr);
                else if (mode < 70)   conflict_hammer_mode(tr);
                else if (mode < 50)   merge_stress_mode(tr);
                else if (mode < 40)   flush_stress_mode(tr);
                else                  wbb_fill_mode(tr);
*/
            end

            gen2drv.put(tr);
            trans_count++;
            tr.display($sformatf("GEN T%0d [%s]", trans_count, tr.scenario_type));

            drv_done_gen.get(dummy);

            //  after write + random chance → assume eviction happened
            if (tr.write_req && $urandom_range(0, 9) < 4) begin  // ~40% chance "evicted"
                logic [31:0] block = tr.address & ~63;  // block-aligned address
                // Add to history 
                if (evicted_count < 4) begin
                    recent_evicted_blocks[evicted_count] = block;
                    evicted_count++;
                end else begin
                    // Shift queue
                    for (int i=0; i<3; i++) recent_evicted_blocks[i] = recent_evicted_blocks[i+1];
                    recent_evicted_blocks[3] = block;
                end
                $display("[GEN] Assumed eviction → added block %h to WBB bias history", block);
            end

            repeat($urandom_range(4, 12)) @(posedge vif.clk);
        end
    endtask


    task normal_random_mode(transaction tr);
        tr.scenario_type     = "normal_rw";
        tr.target_cache_set  = -1;
        tr.read_ratio        = $urandom_range(40,70)/100.0;
        tr.favor_spatial_loc = 1;
        assert(tr.randomize());
    endtask

    task conflict_hammer_mode(transaction tr);
        tr.scenario_type     = "conflict_hammer";
        tr.target_cache_set  = $urandom_range(0, 15);
        tr.read_ratio        = 0.45;
        tr.favor_spatial_loc = 1;
        assert(tr.randomize() with { flush_req == 0; });
    endtask

    task merge_stress_mode(transaction tr);
        tr.scenario_type     = "merge_stress";
        tr.target_cache_set  = -1;
        tr.read_ratio        = 0.2;
        tr.favor_spatial_loc = 1;
        assert(tr.randomize() with {
            write_req == 1;
            flush_req == 0;
        });
    endtask

    task flush_stress_mode(transaction tr);
        tr.scenario_type = "flush_stress";
        assert(tr.randomize() with {
            flush_req == 1;
            read_req  == 0;
            write_req == 0;
        });
    endtask

    task wbb_fill_mode(transaction tr);
        tr.scenario_type     = "wbb_fill";
        tr.target_cache_set  = $urandom_range(0, 3);
        tr.read_ratio        = 0.3;
        tr.favor_spatial_loc = 1;
        assert(tr.randomize() with {
            flush_req == 0;
            write_req dist {1 := 60, 0 := 40};
        });
    endtask

endclass












//======================================================================================
//--------------------------------GENERATOR WITHOUT RANDOMIZATION ----------------------
//======================================================================================






/*
`include "transaction.sv"
class generator;
    mailbox #(transaction) gen2drv;
    mailbox #(bit) drv_done_gen;

    virtual cache_interface vif;

    function new(mailbox #(transaction) gen2drv,mailbox #(bit) drv_done_gen,virtual cache_interface vif);
        this.gen2drv=gen2drv;
        this.drv_done_gen=drv_done_gen;
        this.vif=vif;
    endfunction

    task gen_run();
        transaction tr;
        bit dummy;


//==============================================================
//================= RANDOMIZATION OF CPU SIDE ==================
//==============================================================
    


// TEST 1.1: Write data first (create hit condition)
@(posedge vif.clk);
tr=new();
tr.target_cache_set    = 5;
tr.favor_spatial_loc   = 1;
assert(tr.randomize());
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");


// TEST 1.2: Read same address (should be HIT)
repeat(6) @(posedge vif.clk);
tr=new();
tr.target_cache_set    = 5;
tr.favor_spatial_loc   = 1;
assert(tr.randomize());
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");

// TEST 1.2: Read same address (should be HIT)
repeat(6) @(posedge vif.clk);
tr=new();
tr.target_cache_set    = 5;
tr.favor_spatial_loc   = 1;
assert(tr.randomize());
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");

// TEST 1.2: Read same address (should be HIT)
repeat(6) @(posedge vif.clk);
tr=new();
tr.target_cache_set    = 5;
tr.favor_spatial_loc   = 1;
assert(tr.randomize());
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");

// TEST 1.2: Read same address (should be HIT)
repeat(6) @(posedge vif.clk);
tr=new();
tr.target_cache_set    = 5;
tr.favor_spatial_loc   = 1;
assert(tr.randomize());
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");


//====================================================================
//------------------------------ END Randomization -------------------
//====================================================================






















/*
//====================================================================
//TEST CASE #01 : READ HIT
//====================================================================

// TEST 1.1: Write data first (create hit condition)
@(posedge vif.clk);
tr=new();
tr.read_req=0; 
tr.flush_req=0;
tr.write_req=1;
tr.address=32'h1000_0000;
tr.cpu_to_cache_data=32'hDEAD_BEEF;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("TEST1_WRITE_SETUP");

// TEST 1.2: Read same address (should be HIT)
repeat(6) @(posedge vif.clk);
tr=new();
tr.read_req=1; 
tr.flush_req=0;
tr.write_req=0;
tr.address=32'h1000_0000;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("TEST1_READ_HIT");

//====================================================================
//------------------------------ END TEST CASE #01 -------------------
//====================================================================
*/


/*
//====================================================================
//TEST CASE #02 :  WRITE HIT
//====================================================================

// TEST 2.1: First write (miss or hit depending on state)
@(posedge vif.clk);
tr=new();
tr.read_req=0; 
tr.flush_req=0;
tr.write_req=1;
tr.address=32'h2000_0000;
tr.cpu_to_cache_data=32'hAAAA_1111;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("TEST2_WRITE1");

// TEST 2.2: Second write to same address (should be HIT)
repeat(6) @(posedge vif.clk);
tr=new();
tr.read_req=0; 
tr.flush_req=0;
tr.write_req=1;
tr.address=32'h2000_0000;
tr.cpu_to_cache_data=32'hBBBB_2222;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("TEST2_WRITE_HIT");

//====================================================================
//------------------------------ END TEST CASE #02 -------------------
//====================================================================
*/


/*
//====================================================================
//TEST CASE #03 :  FILLING BUFFER COMPLETELY with 8 ENTRIES
//====================================================================
// Create 9 sequential writes to overflow 8-entry WBB
@(posedge vif.clk);
for (int i = 0; i < 9; i++) begin
    tr=new();
    tr.read_req=0; 
    tr.flush_req=0;
    tr.write_req=1;
    tr.address=32'hA000_0000 + (i * 32'h1000); // Different addresses
    tr.cpu_to_cache_data=32'h1111_0000 + i;
    gen2drv.put(tr);
    drv_done_gen.get(dummy);
    tr.display($sformatf("TEST10_WRITE_%0d_WBB_FULL", i));
    repeat(6) @(posedge vif.clk);
end
//====================================================================
//------------------------------ END TEST CASE #03 -------------------
//====================================================================
*/




/*
//=========================================================
//TEST CASE #04 : MERGING DATA IN WBB
//=========================================================

@(posedge vif.clk);
tr = new();
tr.read_req           = 0;
tr.flush_req          = 0;
tr.write_req          = 1; 
tr.address = 32'hAAAA_0000;
tr.cpu_to_cache_data = 32'hAAAA_1111;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");


repeat(6) @(posedge vif.clk);
tr = new();
tr.read_req           = 0;
tr.flush_req          = 0;
tr.write_req          = 1; 
tr.address = 32'hBBBB_1000;
tr.cpu_to_cache_data = 32'hBBBB_2222;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");


repeat(6) @(posedge vif.clk);
tr = new();
tr.read_req           = 0;
tr.flush_req          = 0;
tr.write_req          = 1; 
tr.address = 32'hAAAA_0000;
tr.cpu_to_cache_data = 32'hAAAA_3333;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");


repeat(6) @(posedge vif.clk);
tr = new();
tr.read_req           = 0;
tr.flush_req          = 0;
tr.write_req          = 1;
tr.address = 32'hBBBB_1000;
tr.cpu_to_cache_data = 32'hBBBB_4444;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");


repeat(6) @(posedge vif.clk);
tr = new();
tr.read_req           = 0;
tr.flush_req          = 0;
tr.write_req          = 1;
tr.address = 32'hDDDD_0000;
tr.cpu_to_cache_data = 32'hAAAA_1010;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");

repeat(6) @(posedge vif.clk);
tr = new();
tr.read_req           = 1;
tr.flush_req          = 0;
tr.write_req          = 0;
tr.address = 32'hDDDD_0000;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("GEN");

//====================================================================
//------------------------------ END TEST CASE #04 -------------------
//====================================================================
*/



/*

//===================================================================
//TEST CASE #05 : Conflict miss – clean victim line (no WB to WBB)
//===================================================================
@(posedge vif.clk);
tr = new();
tr.write_req = 1; tr.read_req = 0; tr.flush_req = 0;
tr.address   = 32'h0000_0000;
tr.cpu_to_cache_data = 32'hAAAA_0000;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T3 Fill first line (clean)");

// 2. Conflict miss – same index, different tag → clean replacement
repeat(6) @(posedge vif.clk);
tr = new();
tr.write_req = 1; 
tr.read_req = 0; 
tr.flush_req = 0;
tr.address   = 32'h1111_0000;           // same index, different tag
tr.cpu_to_cache_data = 32'hBBBB_1111;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T3 Conflict miss clean victim");

// 3. Read new data → should hit
repeat(6) @(posedge vif.clk);
tr = new();
tr.read_req = 1; 
tr.write_req = 0; 
tr.flush_req = 0;
tr.address  = 32'h1111_0000;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T3  Read after clean conflict");

//====================================================================
//------------------------------ END TEST CASE #05 -------------------
//====================================================================


*/


/*
//===================================================================
//TEST CASE #06 : Conflict miss – dirty victim → enqueue to WBB
//===================================================================

// 1. Fill and dirty one line
@(posedge vif.clk);
tr = new();
tr.write_req = 1; 
tr.read_req = 0; 
tr.flush_req = 0;
tr.address   = 32'h0000_4000;
tr.cpu_to_cache_data = 32'hDEAD_BEEF;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T4 Fill & dirty line");

// 2. Conflict miss – same index → dirty eviction
repeat(6) @(posedge vif.clk);
tr = new();
tr.write_req = 1; tr.read_req = 0; tr.flush_req = 0;
tr.address   = 32'hFFFF_4000;           // same index
tr.cpu_to_cache_data = 32'hCAFE_1234;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T4 Dirty conflict miss → WBB enqueue");

//====================================================================
//------------------------------ END TEST CASE #06 -------------------
//====================================================================

*/



/*
//===================================================================
//TEST CASE #07 : Read forwarding from WBB
//===================================================================

// 1. Create dirty line in cache
@(posedge vif.clk);
tr = new();
tr.write_req = 1; 
tr.read_req = 0; 
tr.flush_req = 0;
tr.address   = 32'h0000_6000;
tr.cpu_to_cache_data = 32'hABCD_EF01;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T6  Create dirty line");

// 2. Evict it to WBB
repeat(6) @(posedge vif.clk);
tr = new();
tr.write_req = 1; 
tr.read_req = 0; 
tr.flush_req = 0;
tr.address   = 32'hFFFF_6000;           // conflict
tr.cpu_to_cache_data = 32'h0000_0000;   // dummy
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T6 Evict to WBB");

// 3. Read original address → should forward from WBB
repeat(6) @(posedge vif.clk);
tr = new();
tr.read_req = 1; 
tr.write_req = 0; 
tr.flush_req = 0;
tr.address  = 32'h0000_6000;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T6 Read forwarding from WBB");

//====================================================================
//------------------------------ END TEST CASE #07 -------------------
//====================================================================
*/






////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////

//----------------- Assumption for flush is only dirty bit will be deasserted remaining data still be valid there

///////////////////////////////////////////////////////////////////////////////////////////////////////////////////////







/*
//===================================================================
//TEST CASE #08 : Global flush
//===================================================================

// 1. Create some dirty lines
@(posedge vif.clk);
tr = new();
tr.write_req = 1; 
tr.read_req = 0; 
tr.flush_req = 0;
tr.address   = 32'h0000_7000;
tr.cpu_to_cache_data = 32'hFACE_0000;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T7  Dirty line 1");

repeat(6) @(posedge vif.clk);
tr = new();
tr.write_req = 1; 
tr.read_req = 0; 
tr.flush_req = 0;
tr.address   = 32'h1111_7000;
tr.cpu_to_cache_data = 32'hBABE_1111;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T7 Dirty line 2");

// 2. Flush
repeat(6) @(posedge vif.clk);
tr = new();
tr.flush_req = 1; 
tr.read_req = 0; 
tr.write_req = 0;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T7 Global flush");

//====================================================================
//------------------------------ END TEST CASE #08 -------------------
//====================================================================
*/








/*
//========================================================================================

//TEST CASE #09 : Flush in middle of dirty operations


// ( -----------------------------------------------------------------------------
// Test Case 9 – Flush in middle of dirty state (flush only cache, NOT WBB)
// Goal: Verify flush clears cache dirty state but leaves WBB intact
//       Post-flush write to flushed address → should hit WBB if data was evicted
// -----------------------------------------------------------------------------)

//==========================================================================================

// 1. Create first dirty line in cache (addr = 0x0000a000)
@(posedge vif.clk);
tr = new();
tr.write_req = 1; 
tr.read_req = 0; 
tr.flush_req = 0;
tr.address   = 32'h0000_a000;
tr.cpu_to_cache_data = 32'haaaa_1111;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T9  Dirty line A created in cache");


// 2. Create second dirty line → causes eviction of first line to WBB
repeat(6) @(posedge vif.clk);
tr = new();
tr.write_req = 1; 
tr.read_req = 0; 
tr.flush_req = 0;
tr.address   = 32'h0000_b000;           // same cache index → conflict miss
tr.cpu_to_cache_data = 32'hbbbb_1111;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T9  Dirty line B → evicts line A to WBB");



// At this point:
// - Cache has line B (dirty)
// - WBB has line A (dirty, pending WB)

// 3. Flush request → should clean cache (line B written back or invalidated)
//    but WBB should keep line A
repeat(6) @(posedge vif.clk);
tr = new();
tr.flush_req = 1; 
tr.read_req = 0; 
tr.write_req = 0;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T9  Flush request (only cache, WBB survives)");



// 4. Post-flush write to original address (0x0000a000)
//    Expected: should either:
//      - hit in WBB (forward old aaaa1111, then merge new data)
//      - or clean miss in cache (if flush invalidated line)
repeat(6) @(posedge vif.clk);
tr = new();
tr.write_req = 1; 
tr.read_req = 0; 
tr.flush_req = 0;
tr.address   = 32'h0000_a000;
tr.cpu_to_cache_data = 32'hcccc_1111;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T9  Post-flush write to flushed address (expect WBB hit or clean miss)");



// 5. Optional: read back to confirm what data is visible
repeat(6) @(posedge vif.clk);
tr = new();
tr.read_req = 1; 
tr.write_req = 0; 
tr.flush_req = 0;
tr.address  = 32'h0000_a000;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T9  Final read after post-flush write (check data)");

//====================================================================
//------------------------------ END TEST CASE #10 -------------------
//====================================================================
*/




/*

//===================================================================
//TEST CASE #10 : Global flush
//===================================================================

// 1. Create dirty line
@(posedge vif.clk);
tr = new();
tr.write_req = 1; tr.read_req = 0; tr.flush_req = 0;
tr.address = 32'h0000_C000;
tr.cpu_to_cache_data = 32'hAAAA_1010;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T10 – Pre-flush dirty write");

// 2. Flush
repeat(6) @(posedge vif.clk);
tr = new();
tr.flush_req = 1; tr.read_req = 0; tr.write_req = 0;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T10 – Flush");

// 3. Read same address → should be cold miss
repeat(6) @(posedge vif.clk);
tr = new();
tr.read_req = 1; tr.write_req = 0; tr.flush_req = 0;
tr.address = 32'h0000_C000;
gen2drv.put(tr);
drv_done_gen.get(dummy);
tr.display("T10 – Read after flush (expect cold miss)");

//====================================================================
//------------------------------ END TEST CASE #10 -------------------
//====================================================================



    endtask
endclass

*/