`timescale 1ns/1ps

module tb_fifo_full_cases;

    // ----------------------- Parameters -----------------------
    localparam DEPTH      = 8;
    localparam DATA_WIDTH = 128;
    localparam ADDR_WIDTH = 32;
    localparam BE_WIDTH   = 4;

    // ----------------------- Signals -----------------------
    logic clk, rst;
    logic [DATA_WIDTH-1:0]        wb_enq_data;
    logic [ADDR_WIDTH-1:0]        wb_enq_addr;
    logic [BE_WIDTH-1:0]          byte_enable;
    logic                         wb_enq_valid;

    // Outputs
    logic same_addr_exist, buffer_empty, entry_exist, wb_full, mem_ack_out;
    logic mem_req, mem_ack, bus_free;
    logic [ADDR_WIDTH-1:0] mem_addr;
    logic [DATA_WIDTH-1:0] mem_data;
    logic [BE_WIDTH-1:0]   mem_be;

    // Controller <-> Datapath
    logic do_coalesce, issue_write, remove_entry, wait_mem_ack;

    // ----------------------- Instantiation -----------------------
    wb_fifo_datapath #(
        .DEPTH(DEPTH)
    ) datapath_inst (
        .clk(clk), .rst(rst),
        .wb_enq_data(wb_enq_data), .wb_enq_addr(wb_enq_addr),
        .byte_enable(byte_enable), .wb_enq_valid(wb_enq_valid),
        .same_addr_exist(same_addr_exist), .buffer_empty(buffer_empty),
        .entry_exist(entry_exist), .wb_full(wb_full), .mem_ack_out(mem_ack_out),
        .mem_req(mem_req), .mem_addr(mem_addr), .mem_data(mem_data), .mem_be(mem_be),
        .mem_ack(mem_ack), .bus_free(bus_free),
        // Control signals
        .do_coalesce(do_coalesce), .issue_write(issue_write),
        .remove_entry(remove_entry), .wait_mem_ack(wait_mem_ack),
        .select_entry(1'b0) 
    );

    wb_fifo_controller controller_inst (
        .clk(clk), .rst(rst),
        .same_addr_exists(same_addr_exist), .mem_ack_out(mem_ack_out),
        .buffer_empty(buffer_empty), .bus_free(bus_free), .entry_exists(entry_exist),
        .do_coalesce(do_coalesce), .issue_write(issue_write),
        .remove_entry(remove_entry), .wait_mem_ack(wait_mem_ack)
    );

    // ----------------------- Clock & Reset -----------------------
    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    // ----------------------- Memory Simulation -----------------------
    // Force BUSY so FIFO fills up
    initial bus_free = 0; 

    // ----------------------- Tasks -----------------------
    task automatic enqueue(input [ADDR_WIDTH-1:0] addr, input [DATA_WIDTH-1:0] data, input [BE_WIDTH-1:0] be);
        begin
            wb_enq_addr  = addr;
            wb_enq_data  = data;
            byte_enable  = be;
            wb_enq_valid = 1;
            @(posedge clk);
            wb_enq_valid = 0;
            wb_enq_addr  = '0; 
            @(posedge clk);
        end
    endtask

    task automatic check_full_status(input logic expect_full);
        begin
            if (wb_full === expect_full) 
                $display("[PASS] wb_full is %b as expected.", wb_full);
            else 
                $display("[FAIL] wb_full is %b, expected %b!", wb_full, expect_full);
        end
    endtask

    // ----------------------- TEST SCENARIOS -----------------------
    initial begin
        rst = 1;
        wb_enq_valid = 0;
        wb_enq_data = 0;
        wb_enq_addr = 0;
        byte_enable = 0;
        #20 rst = 0;

        // ============================================================
        // CASE 2: FIFO FULL -> COALESCE WITH 5th ENTRY (Index 4)
        // ============================================================
        $display("\n=== CASE 2: Fill FIFO & Coalesce with 5th Entry ===");

        // 1. Fill FIFO with 8 unique entries
        // Addresses: 0x1000, 0x1004, 0x1008, 0x100C, 0x1010 (5th), ...
        for (int i=0; i<8; i++) begin
            enqueue(32'h1000 + (i*4), 128'hA, 4'b1111);
        end

        // 2. Verify Full
        #1;
        check_full_status(1'b1);

        // 3. Target the 5th Entry
        // 5th entry is Index 4. Address = 1000 + (4*4) = 1010
        $display("Attempting 9th write (Targeting 5th Entry: 0x1010)...");
        // Write 'B' pattern to overwrite
        enqueue(32'h1010, 128'hB, 4'b1111);

        // 4. Verify Coalesce
        if (datapath_inst.buffer_count == 8)
            $display("[PASS] Buffer count is still 8 (No new entry created).");
        else
            $display("[FAIL] Buffer count changed!");

        // 5. Inspect Memory at Index 4
        $display("Checking internal memory at index 4...");
        if (datapath_inst.data_memory[4][3:0] == 4'hB) 
            $display("[PASS] Data merged successfully at Index 4! Value is %h", datapath_inst.data_memory[4]);
        else
            $display("[FAIL] Data at Index 4 not updated! Value is %h", datapath_inst.data_memory[4]);

        #20;
        $finish;
    end

endmodule