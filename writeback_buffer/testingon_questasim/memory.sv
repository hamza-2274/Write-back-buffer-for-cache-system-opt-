// memory.sv - Main memory module
module memory #(
    parameter int MEM_SIZE_KB = 64,
    parameter int DATA_WIDTH = 256,
    parameter int ADDR_WIDTH = 32,
    parameter int READ_LATENCY = 2,
    parameter int WRITE_LATENCY = 2
)(
    input  logic clk,
    input  logic rst,
    
    // ------------------- Read Interface -------------------
    input  logic                    read_mem_req,
    input  logic [ADDR_WIDTH-1:0]   read_block_address,
    output logic [DATA_WIDTH-1:0]   main_mem_to_cache_data,
    output logic                    read_mem_ack,
    
    // ------------------- Write Interface -------------------
    input  logic                    mem_req,
    input  logic [ADDR_WIDTH-1:0]   mem_addr,
    input  logic [DATA_WIDTH-1:0]   mem_data,
    input  logic [31:0]             mem_be,
    output logic                    mem_ack,
    
    // ------------------- Bus Status -------------------
    output logic                    bus_free
);

    // Memory Storage Calculation
    localparam int NUM_ENTRIES = (MEM_SIZE_KB * 1024) / 32;
    localparam int ADDR_LSB = 5; // 32 bytes = 2^5

    logic [DATA_WIDTH-1:0] mem_array [0:NUM_ENTRIES-1];

    // State Machines
    typedef enum logic [1:0] { READ_IDLE, READ_PROCESSING, READ_DONE } read_state_t;
    read_state_t read_state, read_next_state;
    
    typedef enum logic [1:0] { WRITE_IDLE, WRITE_PROCESSING, WRITE_DONE } write_state_t;
    write_state_t write_state, write_next_state;

    // Registers
    logic [ADDR_WIDTH-1:0] read_addr_reg;
    logic [DATA_WIDTH-1:0] read_data_reg;
    logic [$clog2(READ_LATENCY+1)-1:0] read_counter;

    logic [ADDR_WIDTH-1:0] write_addr_reg;
    logic [DATA_WIDTH-1:0] write_data_reg;
    logic [31:0]           write_be_reg;
    logic [$clog2(WRITE_LATENCY+1)-1:0] write_counter;

    // Bus Status
    assign bus_free = (read_state == READ_IDLE) && (write_state == WRITE_IDLE);

    // =========================================================================
    // READ FSM
    // =========================================================================
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            read_state <= READ_IDLE;
            read_addr_reg <= '0;
            read_data_reg <= '0;
            read_counter <= '0;
            main_mem_to_cache_data <= '0;
            read_mem_ack <= 0;
        end else begin
            read_state <= read_next_state;
            
            case (read_state)
                READ_IDLE: begin
                    read_mem_ack <= 0;
                    if (read_mem_req && (write_state == WRITE_IDLE)) begin
                        read_addr_reg <= read_block_address;
                        read_counter <= '0;
                    end
                end
                
                READ_PROCESSING: begin
                    read_counter <= read_counter + 1;
                    if (read_counter == READ_LATENCY - 1) begin
                        logic [ADDR_WIDTH-1:0] mem_index;
                        mem_index = read_addr_reg >> ADDR_LSB;
                        if (mem_index < NUM_ENTRIES)
                            read_data_reg <= mem_array[mem_index];
                        else
                            read_data_reg <= '0; 
                    end
                end
                
                READ_DONE: begin
                    main_mem_to_cache_data <= read_data_reg;
                    read_mem_ack <= 1;
                end
            endcase
        end
    end

    always_comb begin
        read_next_state = read_state;
        case (read_state)
            READ_IDLE: if (read_mem_req && (write_state == WRITE_IDLE)) read_next_state = READ_PROCESSING;
            READ_PROCESSING: if (read_counter == READ_LATENCY - 1) read_next_state = READ_DONE;
            READ_DONE: read_next_state = READ_IDLE;
        endcase
    end

    // =========================================================================
    // WRITE FSM (With Initialization moved to Reset)
    // =========================================================================
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            write_state <= WRITE_IDLE;
            write_addr_reg <= '0;
            write_data_reg <= '0;
            write_be_reg <= '0;
            write_counter <= '0;
            mem_ack <= 0;
            
            // --- FIX: Initialize Memory Here (Single Driver) ---
            for (int i = 0; i < NUM_ENTRIES; i++) begin
                mem_array[i] <= {8{i[31:0]}}; // Pattern Init
            end
            
        end else begin
            write_state <= write_next_state;
            
            case (write_state)
                WRITE_IDLE: begin
                    mem_ack <= 0;
                    if (mem_req) begin
                        write_addr_reg <= mem_addr;
                        write_data_reg <= mem_data;
                        write_be_reg   <= mem_be;
                        write_counter  <= '0;
                    end
                end
                
                WRITE_PROCESSING: begin
                    write_counter <= write_counter + 1;
                    if (write_counter == WRITE_LATENCY - 1) begin
                        logic [ADDR_WIDTH-1:0] mem_index;
                        mem_index = write_addr_reg >> ADDR_LSB;
                        
                        if (mem_index < NUM_ENTRIES) begin
                            for (int i = 0; i < 32; i++) begin
                                if (write_be_reg[i]) begin
                                    mem_array[mem_index][(i*8) +: 8] <= write_data_reg[(i*8) +: 8];
                                end
                            end
                        end
                    end
                end
            
                WRITE_DONE: begin
                    mem_ack <= 1;
                end
            endcase
        end
    end

    always_comb begin
        write_next_state = write_state;
        case (write_state)
            WRITE_IDLE: if (mem_req) write_next_state = WRITE_PROCESSING;
            WRITE_PROCESSING: if (write_counter == WRITE_LATENCY - 1) write_next_state = WRITE_DONE;
            WRITE_DONE: write_next_state = WRITE_IDLE;
        endcase
    end

    // REMOVED the 'initial' block to prevent multiple drivers error!

endmodule