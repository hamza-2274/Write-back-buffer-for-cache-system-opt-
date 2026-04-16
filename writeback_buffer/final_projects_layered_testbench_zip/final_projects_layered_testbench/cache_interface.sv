interface cache_interface;
    // ================= Clock & Reset ============================
    logic clk;
    logic rst;

    // ================= CPU <--> Cache ===========================
    logic        read_req;
    logic        write_req;
    logic        flush_req;
    logic [31:0] address;
    logic [31:0] cpu_to_cache_data;
    logic [31:0] cache_to_cpu_data;
    logic        stall;
    logic        flush_done;

    // ================= CACHE <--> Memory (Read) ===================
    logic [255:0] main_mem_to_cache_data;
    logic         read_mem_ack;
    logic         read_mem_req;
    logic [31:0]  read_block_address;

    // =========== WBB_CONTROLLER <-- MEMORY (Bus Status) ===========
    logic         bus_free;

    // ================ CACHE <--> WBB (snoop signals) ===============
    logic         wb_check_rq;             
    logic [31:0]  wb_check_addr;            
    logic         wb_check_hit;             
    logic [255:0] wb_check_data; 


    //==================CACHE <--> WBB (enqueue signals) ========================

    //CACHE SIDE
    logic [255:0] cache_to_main_mem_data;
    logic         write_mem_req;
    logic [31:0]  block_address;
    logic [31:0]  byte_enable;
    
    //WBB SIDE
    logic [255:0]     wb_enq_data;
    logic [31:0]      wb_enq_addr;
    logic             wb_enq_valid;
    logic [31:0]      wb_byte_enable;

    // ================= WBB <--> Memory (Write) =====================
    logic                    mem_req;
    logic [31:0]             mem_addr;
    logic [255:0]            mem_data;
    logic [31:0]             mem_be;
    logic                    mem_ack;
    logic                    wb_full;

    logic [255:0] wb_data_reg;
endinterface
