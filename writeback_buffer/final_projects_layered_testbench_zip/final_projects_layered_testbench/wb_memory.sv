// memory_1cycle.sv - Main memory module with 1-cycle latency
module memory #(
    parameter int MEM_SIZE_KB = 64,
    parameter int DATA_WIDTH = 256,
    parameter int ADDR_WIDTH = 32
)(
    input  logic clk,
    input  logic rst,
    
    // =========================================================
    // ================= Read Signals =========================
    // =========================================================
    input  logic                    read_mem_req,
    input  logic [ADDR_WIDTH-1:0]   read_block_address,
    output logic [DATA_WIDTH-1:0]   main_mem_to_cache_data,
    output logic                    read_mem_ack,
    
    // =========================================================
    // ================= Write Signals =========================
    // =========================================================
    input  logic                    mem_req,
    input  logic [ADDR_WIDTH-1:0]   mem_addr,
    input  logic [DATA_WIDTH-1:0]   mem_data,
    input  logic [31:0]             mem_be,
    output logic                    mem_ack,
    input logic                     wb_full,
    
    // =========================================================
    // ================= Bus Status ============================
    // =========================================================
    output logic                    bus_free
);

    // =======================================================================================
    // =================================== Internal Signals ==================================
    // =======================================================================================

    localparam int NUM_ENTRIES = (MEM_SIZE_KB * 1024) / 32; // Organized as 2048 entries × 256 bits = 2^11
    localparam int ADDR_LSB = 5; // 32 bytes = 2^5
    localparam int MEM_BYTES = MEM_SIZE_KB * 1024;

    logic [DATA_WIDTH-1:0] mem_array [0:NUM_ENTRIES-1];
    logic [ADDR_WIDTH-1:0] mem_index;
    logic [ADDR_WIDTH-1:0] read_addr_reg;
    logic wb_full_check;
    logic read_ack;
    logic [255:0] data_from_main_mem;

    //write side
    logic [ADDR_WIDTH-1:0] write_addr_reg;
    logic [DATA_WIDTH-1:0] write_data_reg;
    logic [31:0] write_be_reg;
    logic mem_ack_check;
    logic [DATA_WIDTH-1:0] write_data;

    // =========================================================================
    // Bus Status
    // =========================================================================
    assign bus_free = 0;

    /*
    always_comb begin
        bus_free = (wb_full==0) ? 0 : 1;
        //$display(" [MEM] bus_free=%0b",bus_free);
    end
    */
    
    
    always_comb begin
    wb_full_check=wb_full;
    //$display("MEM :::::::::::::: wb_full_check=%0b",wb_full);
    end

    // =========================================================================
    // =============================== READ LOGIC ==============================
    // =========================================================================

    
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            main_mem_to_cache_data <= '0;
            read_mem_ack <= 0;
        end else begin
            if (read_mem_req) begin
                mem_index = (read_block_address[15:5] ^ read_block_address[31:21]) % NUM_ENTRIES;//from 32 bit adress to 11 bit adress
                if (mem_index < NUM_ENTRIES) begin
                    main_mem_to_cache_data <= mem_array[mem_index];
                end
                else begin
                    main_mem_to_cache_data <= '0;
                end
                read_mem_ack <= 1;
            end else begin
                read_mem_ack <= 0;
            end
        end
    end 

always_comb begin
read_ack=read_mem_ack;
data_from_main_mem=main_mem_to_cache_data;
//$display("MEMORY : read_ack=%0b   data_from_main_mem=%0h",read_ack,data_from_main_mem);
end




    // =========================================================================
    // =============================== WRITE LOGIC =============================
    // =========================================================================
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            mem_ack <= 0;
            // Initialize memory with a pattern
            for (int i = 0; i < NUM_ENTRIES; i++) begin
                mem_array[i] <= {8{i[31:0]}};
            end
        end else begin
            if (mem_req) begin
                write_addr_reg <= mem_addr;
                write_data_reg <= mem_data;
                write_be_reg   <= mem_be;

              //$display(" [MEM] write_addr_reg=%0h",write_addr_reg );
              mem_index = (write_addr_reg[15:5] ^ write_addr_reg[31:21]) % NUM_ENTRIES;
              //$display("[MEM] mem_index=%0h",mem_index);
                if (mem_index < NUM_ENTRIES) begin
                    for (int i = 0; i < 32; i++) begin
                        if (write_be_reg[i])
                            mem_array[mem_index][(i*8) +: 8] = write_data_reg[(i*8) +: 8];
                    end
                end
                //$display("[MEM] mem_array[mem_index]=%0h",mem_array[mem_index]);

                mem_ack <= 1;
            end else begin
                mem_ack <= 0;
            end

        end
    end

always_comb begin
mem_ack_check=mem_ack;
write_data=write_data_reg;
//$display("[MEM] written_data=%0h",write_data);
//$display("[MEM] : mem_ack_check=%0b",mem_ack_check);
end

endmodule