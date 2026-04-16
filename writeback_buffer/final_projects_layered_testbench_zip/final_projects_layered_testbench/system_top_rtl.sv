module system_top (
    input  logic clk,
    input  logic rst,
    cache_interface cif
);

    // =========================================================================
    // Internal Interconnects
    // =========================================================================

    // 5. Write Buffer Internal Controls
    logic same_addr_exist;
    logic buffer_empty;
    logic mem_ack_out; 
    logic do_coalesce;
    logic issue_write;
    logic remove_entry;
    logic wait_mem_ack;

    // =========================================================================
    // Cache Controller
    // =========================================================================
    cache_controller u_cache (
        .clk(cif.clk),
        .rst(cif.rst),

        // CPU interface
        .read_req(cif.read_req),
        .write_req(cif.write_req),
        .flush_req(cif.flush_req),
        .address(cif.address),
        .cpu_to_cache_data(cif.cpu_to_cache_data),
        .cache_to_cpu_data(cif.cache_to_cpu_data),
        .stall(cif.stall),
        .flush_done(cif.flush_done),

        // Memory read interface
        .main_mem_to_cache_data(cif.main_mem_to_cache_data),
        .read_mem_ack(cif.read_mem_ack),
        .read_mem_req(cif.read_mem_req),
        .read_block_address(cif.read_block_address),

        // Write-back enqueue (NOT memory write)
        .cache_to_main_mem_data(cif.wb_enq_data),
        .write_mem_req(cif.wb_enq_valid),
        .block_address(cif.wb_enq_addr),
        .byte_enable(cif.wb_byte_enable),
        .wb_full(cif.wb_full),
 
        // Snooping interface
        .wb_check_rq(cif.wb_check_rq),
        .wb_check_addr(cif.wb_check_addr),
        .wb_check_hit(cif.wb_check_hit),
        .wb_check_data(cif.wb_check_data)
    );

    // =========================================================================
    // Write Buffer Datapath
    // =========================================================================
    wb_fifo_datapath #(
        .DEPTH(8),
        .DATA_WIDTH(256),
        .ADDR_WIDTH(32),
        .BYTE_ENABLE_WIDTH(32)
    ) u_wb_datapath (
        .clk(cif.clk),
        .rst(cif.rst),

        // Snooping interface
        .wb_check_rq(cif.wb_check_rq),
        .wb_check_addr(cif.wb_check_addr),
        .wb_check_hit(cif.wb_check_hit),
        .wb_check_data(cif.wb_check_data),

        // Enqueue from cache 
        .wb_enq_data(cif.wb_enq_data),
        .wb_enq_addr(cif.wb_enq_addr),
        .byte_enable(cif.wb_byte_enable),
        .wb_enq_valid(cif.wb_enq_valid),

        // Control signals from FSM
        .do_coalesce(do_coalesce),
        .issue_write(issue_write),
        .remove_entry(remove_entry),
        .wait_mem_ack(wait_mem_ack),

        // Status outputs
        .same_addr_exist(same_addr_exist),
        .buffer_empty(buffer_empty),
        .wb_full(cif.wb_full), 
        .mem_ack_out(mem_ack_out),

        // Memory interface (real write) 
        .mem_req(cif.mem_req),
        .mem_addr(cif.mem_addr),
        .mem_data(cif.mem_data),
        .mem_be(cif.mem_be),
        .mem_ack(cif.mem_ack),
        .bus_free(cif.bus_free)
    );

    // =========================================================================
    // Write Buffer Controller (FSM)
    // =========================================================================
    wb_fifo_controller u_wb_controller (
        .clk(cif.clk),
        .rst(cif.rst),

        .same_addr_exist(same_addr_exist),
        .mem_ack_out(mem_ack_out),
        .buffer_empty(buffer_empty),
        .bus_free(cif.bus_free),
        .entry_exists(~buffer_empty),

        .do_coalesce(do_coalesce),
        .issue_write(issue_write),
        .remove_entry(remove_entry),
        .wait_mem_ack(wait_mem_ack)
    );

    // =========================================================================
    // Main Memory
    // =========================================================================

    memory #(
        .MEM_SIZE_KB(64),
        .DATA_WIDTH(256),
        .ADDR_WIDTH(32)
    ) u_memory (
        .clk(cif.clk),
        .rst(cif.rst),

        // Read Port (connect to cache)
        .read_mem_req(cif.read_mem_req),
        .read_block_address(cif.read_block_address),
        .main_mem_to_cache_data(cif.main_mem_to_cache_data),
        .read_mem_ack(cif.read_mem_ack),

        // Write Port (connect to WBB) 
        .mem_req(cif.mem_req),
        .mem_addr(cif.mem_addr),
        .mem_data(cif.mem_data),
        .mem_be(cif.mem_be),
        .mem_ack(cif.mem_ack),

        // Bus status
        .bus_free(cif.bus_free),
        .wb_full(cif.wb_full)
    );

endmodule