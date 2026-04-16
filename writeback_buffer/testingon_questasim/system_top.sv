module system_top #(
    parameter ADDR_WIDTH = 32,
    parameter DATA_WIDTH = 256
)(
    input  logic clk,
    input  logic rst,

    // ------------------- CPU Interface (Only visible ports) -------------------
    input  logic                    read_req,
    input  logic                    write_req,
    input  logic                    flush_req,
    input  logic [31:0]             address,
    input  logic [31:0]             cpu_to_cache_data,
    output logic [31:0]             cache_to_cpu_data,
    output logic                    stall,
    output logic                    flush_done
);

    // =========================================================================
    // Internal Interconnects
    // =========================================================================

    // 1. Cache <-> Write Buffer (Enqueue)
    logic [255:0] wb_enq_data;
    logic [31:0]  wb_enq_addr;
    logic [31:0]  wb_byte_enable;
    logic         wb_enq_valid;
    logic         wb_full;

    // 2. Cache <-> Write Buffer (Snoop)
    logic         wb_check_rq;
    logic [31:0]  wb_check_addr;
    logic         wb_check_hit;
    logic [255:0] wb_check_data;

    // 3. Write Buffer <-> Memory (Write Interface)
    logic         mem_req;
    logic [31:0]  mem_addr;
    logic [255:0] mem_data;
    logic [31:0]  mem_be;
    logic         mem_ack;
    logic         bus_free;

    // 4. Memory <-> Cache (Read Interface)
    logic [255:0] main_mem_to_cache_data;
    logic         read_mem_ack;
    logic         read_mem_req;
    logic [31:0]  read_block_address;

    // 5. Write Buffer Internal Controls
    logic same_addr_exist;
    logic buffer_empty;
    logic mem_ack_out; 
    logic do_coalesce;
    logic issue_write;
    logic remove_entry;
    logic wait_mem_ack;

    // =========================================================================
    // Instantiations
    // =========================================================================

    // 1. CACHE CONTROLLER
    cache_controller u_cache (
        .clk(clk),
        .rst(rst),
        // CPU
        .read_req(read_req),
        .write_req(write_req),
        .flush_req(flush_req),
        .address(address),
        .cpu_to_cache_data(cpu_to_cache_data),
        .cache_to_cpu_data(cache_to_cpu_data),
        .stall(stall),
        .flush_done(flush_done),
        // Mem Read (Inputs from Memory Module)
        .main_mem_to_cache_data(main_mem_to_cache_data), // Input 0 of MUX handled inside Cache
        .read_mem_ack(read_mem_ack),
        .read_mem_req(read_mem_req),
        .read_block_address(read_block_address),
        // WB Enqueue
        .cache_to_main_mem_data(wb_enq_data),
        .write_mem_req(wb_enq_valid),
        .write_mem_ack(1'b1), 
        .block_address(wb_enq_addr),
        .byte_enable(wb_byte_enable),
        .wb_full(wb_full),
        // WB Snoop
        .wb_check_rq(wb_check_rq),
        .wb_check_addr(wb_check_addr),
        .wb_check_hit(wb_check_hit),
        .wb_check_data(wb_check_data)
    );

    // 2. WRITE BUFFER DATAPATH
    wb_fifo_datapath #(
        .DEPTH(8),
        .DATA_WIDTH(256),
        .ADDR_WIDTH(32),
        .BYTE_ENABLE_WIDTH(32)
    ) u_wb_datapath (
        .clk(clk),
        .rst(rst),
        // Snoop
        .wb_check_rq(wb_check_rq),
        .wb_check_addr(wb_check_addr),
        .wb_check_hit(wb_check_hit),
        .wb_check_data(wb_check_data),
        // Enqueue
        .wb_enq_data(wb_enq_data),
        .wb_enq_addr(wb_enq_addr),
        .byte_enable(wb_byte_enable),
        .wb_enq_valid(wb_enq_valid),
        // Control
        .do_coalesce(do_coalesce),
        .issue_write(issue_write),
        .remove_entry(remove_entry),
        .wait_mem_ack(wait_mem_ack),
        // Status
        .same_addr_exist(same_addr_exist),
        .buffer_empty(buffer_empty),
        .wb_full(wb_full),
        .mem_ack_out(mem_ack_out),
        // Memory Output
        .mem_req(mem_req),
        .mem_addr(mem_addr),
        .mem_data(mem_data),
        .mem_be(mem_be),
        .mem_ack(mem_ack),
        .bus_free(bus_free)
    );

    // 3. WRITE BUFFER CONTROLLER
    wb_fifo_controller u_wb_controller (
        .clk(clk),
        .rst(rst),
        .same_addr_exists(same_addr_exist),
        .mem_ack_out(mem_ack_out),
        .buffer_empty(buffer_empty),
        .bus_free(bus_free),
        .entry_exists(!buffer_empty), 
        .do_coalesce(do_coalesce),
        .issue_write(issue_write),
        .remove_entry(remove_entry),
        .wait_mem_ack(wait_mem_ack)
    );

    // 4. MAIN MEMORY (The New Module)
    memory #(
        .MEM_SIZE_KB(64),
        .DATA_WIDTH(256),
        .ADDR_WIDTH(32)
    ) u_memory (
        .clk(clk),
        .rst(rst),
        // Read Port (Connects to Cache)
        .read_mem_req(read_mem_req),
        .read_block_address(read_block_address),
        .main_mem_to_cache_data(main_mem_to_cache_data),
        .read_mem_ack(read_mem_ack),
        // Write Port (Connects to Write Buffer)
        .mem_req(mem_req),
        .mem_addr(mem_addr),
        .mem_data(mem_data),
        .mem_be(mem_be),
        .mem_ack(mem_ack),
        // Bus Status
        .bus_free(bus_free)
    );

endmodule