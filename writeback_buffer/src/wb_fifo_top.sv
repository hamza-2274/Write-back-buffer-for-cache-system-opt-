`timescale 1ns/1ps

module tb_wb_fifo_final;

    // ----------------------- Parameters -----------------------
    localparam DEPTH      = 8;
    localparam DATA_WIDTH = 128;
    localparam ADDR_WIDTH = 32;
    localparam BE_WIDTH   = 4;

    // ----------------------- Signals -----------------------
    logic clk;
    logic rst;
    
    // Datapath Inputs
    logic [DATA_WIDTH-1:0]        wb_enq_data;
    logic [ADDR_WIDTH-1:0]        wb_enq_addr;
    logic [BE_WIDTH-1:0]          byte_enable;
    logic                         wb_enq_valid;

    // Datapath Outputs
    logic same_addr_exist;
    logic buffer_empty;
    logic entry_exist;
    logic wb_full;
    logic mem_ack_out;

    // Memory Interface
    logic mem_req;
    logic [ADDR_WIDTH-1:0] mem_addr;
    logic [DATA_WIDTH-1:0] mem_data;
    logic [BE_WIDTH-1:0]   mem_be;
    logic mem_ack;
    logic bus_free;

    // Controller <-> Datapath Interconnects
    logic do_coalesce;
    logic issue_write;
    logic remove_entry;
    logic wait_mem_ack;

    // ----------------------- Instantiation -----------------------
    wb_fifo_datapath #(
        .DEPTH(DEPTH),
        .DATA_WIDTH(DATA_WIDTH),
        .ADDR_WIDTH(ADDR_WIDTH),
        .BYTE_ENABLE_WIDTH(BE_WIDTH)
    ) datapath_inst (
        .clk(clk),
        .rst(rst),
        .wb_enq_data(wb_enq_data),
        .wb_enq_addr(wb_enq_addr),
        .byte_enable(byte_enable),
        .wb_enq_valid(wb_enq_valid),
        
        .same_addr_exist(same_addr_exist),
        .buffer_empty(buffer_empty),
        .entry_exist(entry_exist),
        .wb_full(wb_full),
        .mem_ack_out(mem_ack_out),
        
        .mem_req(mem_req),
        .mem_addr(mem_addr),
        .mem_data(mem_data),
        .mem_be(mem_be),
        .mem_ack(mem_ack),
        .bus_free(bus_free),

        .do_coalesce(do_coalesce),
        .issue_write(issue_write),
        .remove_entry(remove_entry),
        .wait_mem_ack(wait_mem_ack),
        .select_entry(1'b0) // Not used in this version
    );

    wb_fifo_controller controller_inst (
        .clk(clk),
        .rst(rst),
        .same_addr_exists(same_addr_exist),
        .mem_ack_out(mem_ack_out),
        .buffer_empty(buffer_empty),
        .bus_free(bus_free),
        .entry_exists(entry_exist),
        .do_coalesce(do_coalesce),
        .issue_write(issue_write),
        .remove_entry(remove_entry),
        .wait_mem_ack(wait_mem_ack)
    );

    // ----------------------- Clock Generation -----------------------
    initial begin
        clk = 0;
        forever #5 clk = ~clk; // 100 MHz
    end

    // ----------------------- Memory Ack Simulation -----------------------
    // Generates ACK 1 cycle after REQ
    always_ff @(posedge clk) begin
        if (mem_req)
            mem_ack <= 1;
        else
            mem_ack <= 0;
    end

    // ----------------------- Tasks -----------------------
    task automatic enqueue(input [ADDR_WIDTH-1:0] addr, input [DATA_WIDTH-1:0] data, input [BE_WIDTH-1:0] be);
        begin
            wb_enq_addr  = addr;
            wb_enq_data  = data;
            byte_enable  = be;
            wb_enq_valid = 1;
            @(posedge clk);
            wb_enq_valid = 0;
            //wb_enq_addr  = '0; //
            @(posedge clk);
        end
    endtask

    task automatic drain_fifo();
        begin
            // Release bus to let everything drain out
            bus_free = 1;
            wait(buffer_empty == 1);
            repeat(5) @(posedge clk); // extra safety margin
        end
    endtask

    // ----------------------- MAIN TEST PROCEDURE -----------------------
    initial begin
        // --- 0. Initialization ---
        rst = 1;
        wb_enq_valid = 0;
        wb_enq_data = 0;
        wb_enq_addr = 0;
        byte_enable = 0;
        bus_free = 1; 
        
        #20 rst = 0;
        $display("\n================ STARTING TESTS ================");

        // ==========================================================
        // CASE 1: Single Enqueue
        // ==========================================================
        $display("\n--- CASE 1: Single Enqueue (Bus Free) ---");
        bus_free = 1; // Allow immediate processing

        enqueue(32'h1000, 128'hAAAA_AAAA_AAAA_AAAA, 4'b1111);
        
        repeat(6) @(posedge clk); // Wait for drain
        if (buffer_empty) $display("[PASS] Case 1: FIFO drained successfully.");
        else $display("[FAIL] Case 1: FIFO did not drain!");

        // ==========================================================
        // CASE 2: Different Addresses
        // ==========================================================
        $display("\n--- CASE 2: Different Addresses (Bus Free) ---");
        bus_free = 1;

        enqueue(32'h2000, 128'h1111_1111_1111_1111, 4'b1111);
        enqueue(32'h3000, 128'h2222_2222_2222_2222, 4'b1111);
        
        drain_fifo();
        $display("[PASS] Case 2: Multi-write drained successfully.");

        // ==========================================================
        // CASE 3: Coalescing Scenarios
        // Note: bus_free = 0 to force items to wait and merge
        // ==========================================================
        $display("\n--- CASE 3a: 3 Writes Same Address (Bus Locked) ---");
        bus_free = 0; // LOCK BUS

        // Write 3 times to 0x4000

enqueue(32'h4000, 128'h0000_0000_0000_0000_0000_0000_AAAA_0000, 4'b0001); 

enqueue(32'h4000, 128'h0000_0000_0000_0000_BBBB_0000_0000_0000, 4'b0010); 
enqueue(32'h4000, 128'hDDDD_0000_CCCC_0000_0000_0000_0000_0000, 4'b1100);// d0c0b0a0
        #10;
        if (datapath_inst.buffer_count == 1) 
            $display("[PASS] 3 Writes Merged into 1 entry.");
        else 
            $display("[FAIL] Count is %0d (expected 1).", datapath_inst.buffer_count);

        drain_fifo(); // Release bus to clear for next sub-case

        // --- Sub-case: A, B, A ---
        $display("\n--- CASE 3b: Coalescing A-B-A (Bus Locked) ---");
        bus_free = 0; // LOCK BUS

        enqueue(32'h5000, 128'hAAAA_AAAA_AAAA_AAAA, 4'b1111); // A
        enqueue(32'h6000, 128'hBBBB_BBBB_BBBB_BBBB, 4'b1111); // B
        enqueue(32'h5000, 128'hCCCC_CCCC_CCCC_CCCC, 4'b1111); // A (Should merge with first A)

        #10;
        // Expecting 2 entries: [0]=A(merged), [1]=B
        if (datapath_inst.buffer_count == 2) 
            $display("[PASS] A-B-A resulted in 2 entries.");
        else 
            $display("[FAIL] Count is %0d (expected 2).", datapath_inst.buffer_count);

        drain_fifo();

        // ==========================================================
        // CASE 4: FIFO Full Conditions
        // ==========================================================
        $display("\n--- CASE 4a: FIFO Full - 9th Entry Different (Bus Locked) ---");
        bus_free = 0; // LOCK BUS to fill FIFO

        // 1. Fill FIFO (8 Entries) manually
        enqueue(32'h1000, 128'h1, 4'b1111);
        enqueue(32'h1004, 128'h2, 4'b1111);
        enqueue(32'h1008, 128'h3, 4'b1111);
        enqueue(32'h100C, 128'h4, 4'b1111);
        enqueue(32'h1010, 128'h5, 4'b1111); // This is the 5th entry (Index 4)
        enqueue(32'h1014, 128'h6, 4'b1111);
        enqueue(32'h1018, 128'h7, 4'b1111);
        enqueue(32'h101C, 128'h8, 4'b1111);

        #10;
        if (wb_full) $display("[INFO] FIFO is Full (8 entries).");

        // 2. Try 9th Unique Entry (Should be Rejected)
        enqueue(32'h9999, 128'hDEAD, 4'b1111);

        #10;
        if (datapath_inst.buffer_count == 8) 
            $display("[PASS] 9th Unique Entry Rejected (Count stayed 8).");
        else 
            $display("[FAIL] Count changed to %0d!", datapath_inst.buffer_count);

        drain_fifo();

        

        // ==========================================================
        // FINISH
        // ==========================================================
        $display("\n================ ALL TESTS COMPLETED ================");
        #50;
        $finish;
    end

endmodule