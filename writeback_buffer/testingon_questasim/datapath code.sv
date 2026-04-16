module wb_fifo_datapath #(
    parameter int DEPTH              = 8,
    parameter int DATA_WIDTH         = 256,       // 256-bit Cache Line (32 Bytes)
    parameter int ADDR_WIDTH         = 32,
    parameter int BYTE_ENABLE_WIDTH  = 32         // 32 bits (1 bit per Byte)
) (
    input  logic  clk,
    input  logic  rst,

    // ---------------------------------------------------------
    // Snooping / Forwarding Interface (Check FIFO for Read Miss)
    // ---------------------------------------------------------
    input  logic                      wb_check_rq,   // Cache wants to check buffer
    input  logic [ADDR_WIDTH-1:0]     wb_check_addr, // The address to check
    output logic                      wb_check_hit,  // 1 = Found in buffer
    output logic [DATA_WIDTH-1:0]     wb_check_data, // The data found

    // ---------------------------------------------------------
    // From Cache (Enqueue Interface)
    // ---------------------------------------------------------
    input  logic [DATA_WIDTH-1:0]        wb_enq_data,
    input  logic [ADDR_WIDTH-1:0]        wb_enq_addr,
    input  logic [BYTE_ENABLE_WIDTH-1:0] byte_enable,
    input  logic                         wb_enq_valid,
    
    // ---------------------------------------------------------
    // Inputs from FSM (Controller)
    // ---------------------------------------------------------
    input  logic                         do_coalesce,
    input  logic                         issue_write,
    input  logic                         remove_entry,
    input  logic                         wait_mem_ack,
    
    // ---------------------------------------------------------
    // Outputs to FSM (Controller)
    // ---------------------------------------------------------
    output logic                         same_addr_exist,
    output logic                         buffer_empty,
    output logic                         wb_full,
    output logic                         mem_ack_out,
    
    // ---------------------------------------------------------
    // To Memory Controller - direct outputs (registered)
    // ---------------------------------------------------------
    output logic                         mem_req,
    output logic [ADDR_WIDTH-1:0]        mem_addr,
    output logic [DATA_WIDTH-1:0]        mem_data,
    output logic [BYTE_ENABLE_WIDTH-1:0] mem_be,
    input  logic                         mem_ack,      // write accepted
    input  logic                         bus_free      // memory bus available
);

    //---------------------------- internal signals -------------------------------
    localparam int PTR_WIDTH = $clog2(DEPTH);

    // =====================================================================
    // ---------------------------- Storage arrays -------------------------
    // =====================================================================
    logic [DATA_WIDTH-1:0]        data_memory [0:DEPTH-1];
    logic [ADDR_WIDTH-1:0]        addr_memory [0:DEPTH-1];
    logic [BYTE_ENABLE_WIDTH-1:0] be_memory   [0:DEPTH-1];
    logic                         valid_memory[0:DEPTH-1];

    logic [PTR_WIDTH-1:0]       write_pointer;
    logic [PTR_WIDTH-1:0]       read_pointer;
    logic [$clog2(DEPTH+1)-1:0] buffer_count;  

    // =====================================================================
    // Helper Signals (Declared here to avoid syntax errors)
    // =====================================================================
    logic [PTR_WIDTH-1:0] hit_index;
    logic [PTR_WIDTH-1:0] idx;
    logic [PTR_WIDTH-1:0] check_idx; // <--- MOVED HERE (Fixes Error 13069)

    // =====================================================================
    // Coalescing Detection Logic
    // =====================================================================
    always_comb begin
        same_addr_exist = 1'b0;
        hit_index       = '0;
        idx             = '0; // Default to avoid latch inference warnings
        for (int i=0 ; i < DEPTH ; i++) begin
            idx = (read_pointer + i[PTR_WIDTH-1:0]) % DEPTH;
            
            // Search valid entries relative to read pointer
            // Added wb_enq_valid check to prevent stale address matches
            if (wb_enq_valid && buffer_count > i && valid_memory[idx] && addr_memory[idx] == wb_enq_addr) begin
                same_addr_exist = 1'b1;
                hit_index       = idx;
                break; 
            end
        end
    end

    // =====================================================================
    // Snooping / Forwarding Logic (Read Miss Handling)
    // =====================================================================
    always_comb begin
        wb_check_hit  = 1'b0;
        wb_check_data = '0; 
        check_idx     = '0; // Default to avoid latch inference warnings
        
        // Only search if request is valid and buffer is not empty
        if (wb_check_rq && buffer_count > 0) begin
            // Loop from Oldest (k=0) to Newest (k=count-1)
            // If duplicate addresses exist (due to busy controller previously), 
            // the latest one will overwrite wb_check_data, returning the freshest value.
            for (int k = 0; k < DEPTH; k++) begin
                if (k < buffer_count) begin
                    // FIX: Removed declaration from here, using the one at top
                    check_idx = (read_pointer + k[PTR_WIDTH-1:0]) % DEPTH;

                    if (valid_memory[check_idx] && addr_memory[check_idx] == wb_check_addr) begin
                        wb_check_hit  = 1'b1;
                        wb_check_data = data_memory[check_idx]; 
                    end
                end
            end
        end
    end

    // ================================================================================
    // Sequential Logic: Enqueue, Dequeue, State Updates
    // ================================================================================
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            write_pointer <= '0;
            read_pointer  <= '0;
            buffer_count  <= '0;
            for (int i = 0; i < DEPTH; i++) begin
                data_memory[i] <= '0;
                addr_memory[i] <= '0;
                be_memory[i]   <= '0;
                valid_memory[i]<= 1'b0;
            end
        end else begin

            // ==================== 1. DATA WRITE LOGIC ====================
            if (wb_enq_valid) begin

                // Priority 1: Coalesce (Merge)
                if (same_addr_exist && do_coalesce) begin 
                    be_memory[hit_index] <= be_memory[hit_index] | byte_enable;
                    
                    // Merge data byte-by-byte based on the 32-bit enable signal
                    // This handles 256 bits correctly without hardcoding ranges
                    for (int b = 0; b < BYTE_ENABLE_WIDTH; b++) begin
                        if (byte_enable[b]) begin
                            // 'indexed part-select': start at b*8, take 8 bits
                            data_memory[hit_index][(b*8) +: 8] <= wb_enq_data[(b*8) +: 8];
                        end
                    end
                end 
                
                // Priority 2: Create New Entry
                // Write as new entry if address is unique OR if controller is too busy to coalesce
                else if ((!same_addr_exist || !do_coalesce) && buffer_count < DEPTH) begin
                    data_memory[write_pointer]  <= wb_enq_data;
                    addr_memory[write_pointer]  <= wb_enq_addr;
                    be_memory[write_pointer]    <= byte_enable;
                    valid_memory[write_pointer] <= 1'b1;
                    
                    write_pointer <= write_pointer + 1'b1;
                end
            end

            // ==================== 2. DATA READ POINTER UPDATE ====================
            if (remove_entry && buffer_count > 0) begin
                valid_memory[read_pointer] <= 1'b0;
                read_pointer <= read_pointer + 1'b1;
            end

            // ==================== 3. BUFFER COUNT UPDATE ====================
            // Handles Race Condition: Push + Pop in same cycle
            if (wb_enq_valid && (!same_addr_exist || !do_coalesce) && buffer_count < DEPTH && remove_entry && buffer_count > 0) begin
                // Push and Pop cancel out -> Count stays same
                buffer_count <= buffer_count; 
            end
            else if (wb_enq_valid && (!same_addr_exist || !do_coalesce) && buffer_count < DEPTH) begin
                // Only Push -> Count + 1
                buffer_count <= buffer_count + 1;
            end
            else if (remove_entry && buffer_count > 0) begin
                // Only Pop -> Count - 1
                buffer_count <= buffer_count - 1;
            end

        end
    end

    // =====================================================================
    // Memory Issue Logic - Send oldest entry when bus is free
    // =====================================================================
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            mem_req  <= 1'b0;
            mem_addr <= '0;
            mem_data <= '0;
            mem_be   <= '0;
        end 
        else begin
            if (issue_write && buffer_count > 0 && bus_free) begin 
                mem_addr <= addr_memory[read_pointer];
                mem_data <= data_memory[read_pointer];
                mem_be   <= be_memory  [read_pointer];
                mem_req  <= 1'b1;
            end
            else if (wait_mem_ack || !bus_free) begin
                mem_req <= 1'b0;
            end
        end
    end

    // =====================================================================
    // Status Outputs 
    // =====================================================================
    assign wb_full       = (buffer_count == DEPTH);
    assign buffer_empty  = (buffer_count == 0);
    assign mem_ack_out   = mem_ack;

endmodule