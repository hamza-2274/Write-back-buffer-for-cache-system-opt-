`timescale 1ns/1ps

module tb_system_top;

    // ----------------------- Parameters -----------------------
    localparam ADDR_WIDTH = 32;
    localparam DATA_WIDTH = 256;

    // ----------------------- DUT Signals -----------------------
    logic clk, rst;

    // CPU Interface (Only visible ports)
    logic read_req, write_req, flush_req;
    logic [31:0] address;
    logic [31:0] cpu_to_cache_data;
    logic [31:0] cache_to_cpu_data;
    logic stall, flush_done;

    // ----------------------- Instantiation -----------------------
    system_top dut (
        .clk(clk),
        .rst(rst),
        .read_req(read_req),
        .write_req(write_req),
        .flush_req(flush_req),
        .address(address),
        .cpu_to_cache_data(cpu_to_cache_data),
        .cache_to_cpu_data(cache_to_cpu_data),
        .stall(stall),
        .flush_done(flush_done)
    );

    // ----------------------- Clock -----------------------
    initial begin
        clk = 0;
        forever #5 clk = ~clk; // 100MHz
    end

    // ----------------------- Helper Tasks -----------------------
    
    // Task: CPU Write
    task cpu_write(input [31:0] addr, input [31:0] data);
        begin
            wait(!stall);
            @(posedge clk);
            address = addr;
            cpu_to_cache_data = data;
            write_req = 1;
            read_req = 0;
            @(posedge clk);
            write_req = 0;
            // Wait for cache processing
            wait(!stall);
            repeat(2) @(posedge clk);
        end
    endtask

    // Task: CPU Read
    task cpu_read(input [31:0] addr, input [31:0] expected_data);
        begin
            wait(!stall);
            @(posedge clk);
            address = addr;
            read_req = 1;
            write_req = 0;
            @(posedge clk);
            read_req = 0;
            
            // Wait for data
            wait(!stall);
            repeat(2) @(posedge clk); 
            
            if (cache_to_cpu_data === expected_data)
                $display("[PASS] Read Addr %h | Got: %h", addr, cache_to_cpu_data);
            else
                $display("[FAIL] Read Addr %h | Exp: %h | Got: %h", addr, expected_data, cache_to_cpu_data);
        end
    endtask

    // Task: Force Eviction (Write to X, then Write to Y at same index)
    task force_eviction(input [31:0] addr_dirty, input [31:0] data_dirty, input [31:0] addr_conflict);
        begin
            // 1. Write the Data to make it Dirty
            cpu_write(addr_dirty, data_dirty);
            // 2. Access Conflict Address to force eviction
            cpu_write(addr_conflict, 32'hDEAD_BEEF);
        end
    endtask

    // ----------------------- TEST SCENARIOS -----------------------
    initial begin
        // Init
        rst = 1;
        read_req = 0; write_req = 0; flush_req = 0;
        address = 0; cpu_to_cache_data = 0;
        #20 rst = 0;
        
        $display("\n=== STARTING COMPLETE SYSTEM VERIFICATION ===");

 // ============================================================
        // TEST 1: Normal Eviction (Cache -> WB -> Memory)
        // ============================================================
        $display("\n--- Test 1: Normal Eviction (Cache -> WB -> Memory) ---");
        
        // 1. Trigger the Eviction (0x1200 goes to WB)
        force_eviction(32'h0000_1200, 32'hAAAA_AAAA, 32'h0000_3200);
        
        // 2. WAIT for Write Buffer to drain COMPLETELY.
        // We wait until buffer count is 0 AND the bus is free.
        $display("   [TB] Waiting for Write Buffer to drain...");
        
        // Wait until count is 0
        wait(dut.u_wb_datapath.buffer_count == 0);
        
        // CRITICAL: Even if count is 0, the Memory might still be processing 
        // the last cycle of the write. Wait for the Bus to be truly free.
        wait(dut.u_memory.bus_free == 1);
        
        // Add safety padding to ensure 'remove_entry' logic is fully settled
        #200; 

        // 3. NOW Read. 
        // At this point, the Buffer is empty. Snoop will MISS.
        // The Cache MUST go to Memory. If Memory is 0, then the Write Failed.
        $display("   [TB] Reading back 0x1200 (Must come from MEMORY)...");
        cpu_read(32'h0000_1200, 32'hAAAA_AAAA);


        // ============================================================
        // TEST 2: Coalescing (Merging Updates)
        // ============================================================
        $display("\n--- Test 2: Coalescing (Write A -> B -> A) ---");
        
        // ** FORCE BUSY ** to hold entries in buffer
        $display("[CTRL] Forcing Bus Busy to accumulate entries...");
        force dut.u_memory.bus_free = 0; 

        // 1. Evict Address A (0x4000) - Index 0x00
        $display("1. Evicting A (0x4000) Data=0x1111...");
        force_eviction(32'h0000_4000, 32'h1111_1111, 32'h0000_6000); // 0x6000 conflicts 0x4000
        
        // Check Buffer Count (Should be 1)
        if (dut.u_wb_datapath.buffer_count == 1) $display("[PASS] Buffer Count is 1.");
        else $display("[FAIL] Buffer Count is %d", dut.u_wb_datapath.buffer_count);

        // 2. Evict Address B (0x4020) - Index 0x01 (Different Index)
        $display("2. Evicting B (0x4020) Data=0x2222...");
        force_eviction(32'h0000_4020, 32'h2222_2222, 32'h0000_6020);

        // Check Buffer Count (Should be 2)
        if (dut.u_wb_datapath.buffer_count == 2) $display("[PASS] Buffer Count is 2.");
        else $display("[FAIL] Buffer Count is %d", dut.u_wb_datapath.buffer_count);

        // 3. Evict Address A AGAIN (0x4000) with NEW Data
        $display("3. Evicting A' (0x4000) Data=0x3333... (Should Coalesce)");
        force_eviction(32'h0000_4000, 32'h3333_3333, 32'h0000_6000);

        // Check Buffer Count (Should REMAIN 2)
        if (dut.u_wb_datapath.buffer_count == 2) $display("[PASS] Coalescing Success! Count stayed 2.");
        else $display("[FAIL] Coalescing Failed! Count is %d", dut.u_wb_datapath.buffer_count);


        // ============================================================
        // TEST 3: Snooping (Read Miss Check)
        // ============================================================
        $display("\n--- Test 3: Snooping (Reading 0x4000 from WB) ---");
        // 0x4000 is currently in the Write Buffer with value 0x3333_3333.
        // It is NOT in the Cache (we evicted it).
        // It is NOT in Memory (Bus is forced 0).
        
        cpu_read(32'h0000_4000, 32'h3333_3333);


        // ============================================================
        // TEST 4: FIFO Full & Stall
        // ============================================================
        $display("\n--- Test 4: FIFO Full & Stall Logic ---");
        // Current Count = 2. Depth = 8. We need to fill 6 more.
        
        for (int i=0; i<6; i++) begin
            // Use Index 0x10 + i to avoid conflicts with previous test data
            // Addr X: 0x8000 + offset
            // Addr Y: 0xA000 + offset
            force_eviction(32'h0000_8000 + (i*32), 32'hF0F0_0000 + i, 32'h0000_A000 + (i*32));
        end

        #10;
        if (dut.u_wb_datapath.buffer_count == 8) $display("[PASS] Buffer is Full (8/8).");
        else $display("[FAIL] Buffer not full. Count: %d", dut.u_wb_datapath.buffer_count);

        // Trigger 9th Eviction -> Should Stall
        $display("Triggering 9th Eviction (Should Stall)...");
        
        fork
            begin
                // This call should block
                force_eviction(32'h0000_9000, 32'h9999_9999, 32'h0000_B000);
                $display("[PASS] Stall Released, Write Completed.");
            end
            begin
                #100;
                if (stall) $display("[PASS] Stall Detected High.");
                else $display("[FAIL] Stall Signal missing!");
                
                // RELEASE THE BUS
                $display("[CTRL] Releasing Bus Force...");
                release dut.u_memory.bus_free;
            end
        join

        // Wait for buffer to drain
        #500;
        if (dut.u_wb_datapath.buffer_count == 0) $display("[PASS] Buffer Drained Completely.");
        else $display("[FAIL] Buffer did not drain. Count: %d", dut.u_wb_datapath.buffer_count);

        $display("\n=== ALL TESTS COMPLETED ===");
        $finish;
    end

endmodule