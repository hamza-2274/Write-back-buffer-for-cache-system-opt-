`timescale 1ns/1ps

module tb_readmiss;

    // ----------------------- Parameters -----------------------
    localparam DEPTH      = 8;
    localparam DATA_WIDTH = 128;
    localparam ADDR_WIDTH = 32;
    localparam BE_WIDTH   = 4;

    // ----------------------- Signals -----------------------
    logic clk, rst;
    
    // Enqueue Interface
    logic [DATA_WIDTH-1:0]        wb_enq_data;
    logic [ADDR_WIDTH-1:0]        wb_enq_addr;
    logic [BE_WIDTH-1:0]          byte_enable;
    logic                         wb_enq_valid;

    // Snooping Interface (NEW)
    logic                         wb_check_rq;
    logic [ADDR_WIDTH-1:0]        wb_check_addr;
    logic                         wb_check_hit;
    logic [DATA_WIDTH-1:0]        wb_check_data;

    // Standard Outputs (ignored for this specific test)
    logic same_addr_exist, buffer_empty, entry_exist, wb_full, mem_ack_out;
    logic mem_req, mem_ack, bus_free;
    logic [ADDR_WIDTH-1:0] mem_addr;
    logic [DATA_WIDTH-1:0] mem_data;
    logic [BE_WIDTH-1:0]   mem_be;

    // Controller Interface
    logic do_coalesce, issue_write, remove_entry, wait_mem_ack;

    // ----------------------- Instantiation -----------------------
    wb_fifo_datapath #(
        .DEPTH(DEPTH),
        .DATA_WIDTH(DATA_WIDTH),
        .ADDR_WIDTH(ADDR_WIDTH),
        .BYTE_ENABLE_WIDTH(BE_WIDTH)
    ) datapath_inst (
        .clk(clk), .rst(rst),
        
        // Connect Snoop Interface
        .wb_check_rq(wb_check_rq),
        .wb_check_addr(wb_check_addr),
        .wb_check_hit(wb_check_hit),
        .wb_check_data(wb_check_data),

        // Connect Enqueue Interface
        .wb_enq_data(wb_enq_data),
        .wb_enq_addr(wb_enq_addr),
        .byte_enable(byte_enable),
        .wb_enq_valid(wb_enq_valid),

        // Connect Control/Status (Standard)
        .same_addr_exist(same_addr_exist), .buffer_empty(buffer_empty),
        .entry_exist(entry_exist), .wb_full(wb_full), .mem_ack_out(mem_ack_out),
        .mem_req(mem_req), .mem_addr(mem_addr), .mem_data(mem_data), .mem_be(mem_be),
        .mem_ack(mem_ack), .bus_free(bus_free),
        .do_coalesce(do_coalesce), .issue_write(issue_write),
        .remove_entry(remove_entry), .wait_mem_ack(wait_mem_ack),
        .select_entry(1'b0)
    );

    // Using Controller just to keep state valid (though we force bus busy)
    wb_fifo_controller controller_inst (
        .clk(clk), .rst(rst),
        .same_addr_exists(same_addr_exist), .mem_ack_out(mem_ack_out),
        .buffer_empty(buffer_empty), .bus_free(bus_free), .entry_exists(entry_exist),
        .do_coalesce(do_coalesce), .issue_write(issue_write),
        .remove_entry(remove_entry), .wait_mem_ack(wait_mem_ack)
    );

    // ----------------------- Clock & Setup -----------------------
    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    // Force Bus BUSY so items stay in FIFO for us to snoop
    initial bus_free = 0; 

    // ----------------------- Helper Task -----------------------
    task automatic enqueue(input [ADDR_WIDTH-1:0] addr, input [DATA_WIDTH-1:0] data);
        begin
            wb_enq_addr  = addr;
            wb_enq_data  = data;
            byte_enable  = 4'b1111;
            wb_enq_valid = 1;
            @(posedge clk);
            wb_enq_valid = 0;
           // wb_enq_addr  = '0;
            @(posedge clk);
        end
    endtask

    // ----------------------- TEST SCENARIOS -----------------------
    initial begin
        // Init
        rst = 1;
        wb_enq_valid = 0;
        wb_check_rq = 0;
        wb_check_addr = 0;
        wb_enq_data = 0;
        
        #20 rst = 0;
        $display("\n=== STARTING SNOOP/FORWARDING TEST ===");

        // 1. Fill FIFO with some data
        // Entry 0: Addr 0x1000, Data 0xA...A
        // Entry 1: Addr 0x2000, Data 0xB...B
        enqueue(32'h1000, 128'hAAAA_AAAA_AAAA_AAAA_AAAA_AAAA_AAAA_AAAA);
        enqueue(32'h2000, 128'hBBBB_BBBB_BBBB_BBBB_BBBB_BBBB_BBBB_BBBB);

        $display("FIFO Loaded. Buffer Count: %0d", datapath_inst.buffer_count);

        // ============================================================
        // TEST 1: CACHE HIT (Address exists in FIFO)
        // ============================================================
        $display("\n--- Test 1: Snoop HIT (Addr 0x1000) ---");
        
        // Apply Snoop Request
        wb_check_addr = 32'h1000;
        wb_check_rq   = 1'b1;
        
        #5; // Wait for combinatorial logic
        
        // Verify Hit Signal
        if (wb_check_hit === 1'b1) 
            $display("[PASS] Hit detected for 0x1000.");
        else 
            $display("[FAIL] No Hit detected for 0x1000!");

        // Verify Data
        if (wb_check_data === 128'hAAAA_AAAA_AAAA_AAAA_AAAA_AAAA_AAAA_AAAA)
            $display("[PASS] Data matches 0xA...A");
        else
            $display("[FAIL] Data Mismatch! Got: %h", wb_check_data);


        // ============================================================
        // TEST 2: CACHE MISS (Address NOT in FIFO)
        // ============================================================
        $display("\n--- Test 2: Snoop MISS (Addr 0x9999) ---");
        
        // Change Address
        wb_check_addr = 32'h9999; // Random empty address
        wb_check_rq   = 1'b1;
        
        #5;
        
        if (wb_check_hit === 1'b0)
            $display("[PASS] Miss detected correctly for 0x9999.");
        else
            $display("[FAIL] False HIT detected for 0x9999!");


        // ============================================================
        // TEST 3: LATEST DATA CHECK (Duplicate Addresses)
        // ============================================================
        $display("\n--- Test 3: Check Latest Data (Addr 0x3000 written twice) ---");
        
        // Reset check rq
        wb_check_rq = 0;
        @(posedge clk);

        // Write Old Value (C)
        enqueue(32'h3000, 128'hCCCC_CCCC_CCCC_CCCC_CCCC_CCCC_CCCC_CCCC);
        
        // Write New Value (D) - Assume Controller was busy so it didn't coalesce
        // We force it by just enqueuing again since bus is locked and controller is slow
        enqueue(32'h3000, 128'hDDDD_DDDD_DDDD_DDDD_DDDD_DDDD_DDDD_DDDD);
        
        // Now snoop 0x3000. It should return D, not C.
        wb_check_addr = 32'h3000;
        wb_check_rq   = 1'b1;

        #5;
        
        if (wb_check_hit === 1'b1 && wb_check_data === 128'hDDDD_DDDD_DDDD_DDDD_DDDD_DDDD_DDDD_DDDD)
            $display("[PASS] Returned LATEST data (0xD...D).");
        else
            $display("[FAIL] Returned WRONG data (likely old 0xC...C). Got: %h", wb_check_data);

        #20;
        $finish;
    end

endmodule