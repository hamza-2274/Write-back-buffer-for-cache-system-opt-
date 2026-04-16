module cache_controller (
    input  logic clk,
    input  logic rst,
    
    // ------------------- CPU INTERFACE -------------------
    input  logic read_req,
    input  logic write_req,
    input  logic flush_req,
    input  logic [31:0] address,
    input  logic [31:0] cpu_to_cache_data,
    output logic [31:0] cache_to_cpu_data,
    output logic stall,
    output logic flush_done,
    
    // ------------------- MEMORY READ INTERFACE -------------------
    input   logic [255:0] main_mem_to_cache_data,
    input   logic read_mem_ack,
    output  logic read_mem_req,
    output  logic [31:0] read_block_address,
    
    // ------------------- WRITE BUFFER INTERFACE -------------------
    output  logic [255:0] cache_to_main_mem_data, // Controlled by 'assign' at bottom
    output  logic write_mem_req,
    input   logic write_mem_ack,                    
    output  logic [31:0] block_address,             
    output  logic [31:0] byte_enable,               
    input   logic wb_full,                          

    // ------------------- SNOOPING INTERFACE -------------------
    output  logic         wb_check_rq,              
    output  logic [31:0]  wb_check_addr,            
    input   logic         wb_check_hit,             
    input   logic [255:0] wb_check_data             
);

    // Internal signals
    logic [18:0] tag_bits;   
    logic [7:0]  index_bits; 
    logic [4:0]  offset_bits; 

    assign tag_bits    = address[31:13];
    assign index_bits  = address[12:5];
    assign offset_bits = address[4:0];

    // Cache Arrays
    logic [255:0] data_array [0:255]; 
    logic [18:0]  tag_array [0:255];  
    logic         valid [0:255];      
    logic         dirty [0:255];      

    // Internal Status
    logic cache_hit;
    logic cache_miss;

    // Latched Requests
    logic latched_read_req;
    logic latched_write_req;
    logic latched_flush_req;

    logic [31:0] req_address;
    logic [18:0] req_tag;
    logic [7:0]  req_index;
    logic [4:0]  req_offset;
    logic [31:0] req_cpu_data;

    // Write-back Capture
    logic [7:0]   wb_index;
    logic [18:0]  wb_tag;
    logic [255:0] wb_data_reg;
    logic         wb_active;

    // Data MUX (Memory vs Snoop)
    logic [255:0] refill_data;
    assign refill_data = (wb_check_hit) ? wb_check_data : main_mem_to_cache_data;

    // FSM
    typedef enum logic [2:0] {
        IDLE, PROCESS_REQUEST, CACHE_ALLOCATE, WRITE_BACK, FLUSH
    } state_t;
    state_t current_state, next_state;

    // Flush Logic
    logic [255:0] dirty_vec;
    logic [7:0]   flush_victim_index;
    logic         any_dirty;

    always_comb begin
        dirty_vec = '0;
        for (int i = 0; i < 256; i++) begin
            dirty_vec[i] = dirty[i] & valid[i];
        end
        any_dirty = |dirty_vec;
    end

    function automatic [7:0] count_leading_zero(input [255:0] vec);
        for (int i = 0; i < 256; i++) begin
            if (vec[i]) return i[7:0];
        end
        return 8'd255; 
    endfunction

    assign flush_victim_index = count_leading_zero(dirty_vec);
    assign byte_enable = 32'hFFFFFFFF; 

    // -------------------------------------------------------------------------
    // SYNCHRONOUS LOGIC
    // -------------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (rst) begin
            current_state <= IDLE;
            latched_read_req <= 0; latched_write_req <= 0; latched_flush_req <= 0;
            cache_to_cpu_data <= 0; 
            // REMOVED: cache_to_main_mem_data <= 0; 
            flush_done <= 0;
            req_address <= 0; req_tag <= 0; req_index <= 0; req_offset <= 0; req_cpu_data <= 0;
            wb_index <= 0; wb_tag <= 0; wb_data_reg <= 0; wb_active <= 0;
            
            for (int i = 0; i < 256; i++) begin
                data_array[i] <= '0; tag_array[i] <= '0; valid[i] <= 0; dirty[i] <= 0;
            end
        end
        else begin
            current_state <= next_state;
            flush_done <= 0;
            
            // REMOVED: cache_to_main_mem_data <= 256'b0; (Default assignment caused the error)

            // Write Back Capture
            if (current_state != WRITE_BACK && next_state == WRITE_BACK) begin
                wb_index <= (current_state == FLUSH) ? flush_victim_index : req_index;
                wb_tag   <= tag_array[(current_state == FLUSH) ? flush_victim_index : req_index];
                wb_data_reg  <= data_array[(current_state == FLUSH) ? flush_victim_index : req_index];
                wb_active <= 1'b1;
            end
            
            case (current_state)
            
            IDLE: begin
                if (read_req) begin
                    latched_read_req <= 1; latched_write_req <= 0; latched_flush_req <= 0;
                    req_address <= address; req_tag <= tag_bits; req_index <= index_bits; 
                    req_offset <= offset_bits; req_cpu_data <= cpu_to_cache_data;
                end
                else if (write_req) begin
                    latched_write_req <= 1; latched_read_req <= 0; latched_flush_req <= 0;
                    req_address <= address; req_tag <= tag_bits; req_index <= index_bits;
                    req_offset <= offset_bits; req_cpu_data <= cpu_to_cache_data;
                end
                else if (flush_req) begin
                    latched_flush_req <= 1; latched_read_req <= 0; latched_write_req <= 0;
                end
            end
                    
            PROCESS_REQUEST: begin
                if (latched_read_req && cache_hit) begin
                    cache_to_cpu_data <= data_array[req_index][(req_offset[4:2] * 32) +: 32];
                    latched_read_req <= 0;
                end
                else if (latched_write_req && cache_hit) begin
                    data_array[req_index][(req_offset[4:2] * 32) +: 32] <= req_cpu_data;
                    dirty[req_index] <= 1;
                    latched_write_req <= 0;
                end
            end

            CACHE_ALLOCATE: begin
                if (wb_check_hit || read_mem_ack) begin
                    data_array[req_index] <= refill_data;
                    tag_array[req_index]  <= req_tag;
                    valid[req_index]      <= 1;
                    
                    if (latched_write_req) begin
                        data_array[req_index][(req_offset[4:2] * 32) +: 32] <= req_cpu_data;
                        dirty[req_index] <= 1;
                    end else begin
                        dirty[req_index] <= 0;
                    end
                end
            end

            WRITE_BACK: begin
                // REMOVED: cache_to_main_mem_data <= wb_data_reg; (Conflict caused error)
                
                if (!wb_full && wb_active) begin
                    dirty[wb_index] <= 0;
                    wb_active <= 0;
                end
            end
            
            FLUSH: begin
                if (!any_dirty) begin
                    latched_flush_req <= 0;
                    flush_done <= 1;
                end
            end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // NEXT STATE LOGIC
    // -------------------------------------------------------------------------
    always_comb begin
        next_state = current_state;
        cache_hit = 0; cache_miss = 0;
        read_mem_req = 0; write_mem_req = 0;
        read_block_address = 0; block_address = 0;
        wb_check_rq = 0; wb_check_addr = 0;

        case (current_state)
        IDLE: begin
            if (latched_flush_req) next_state = FLUSH;
            else if (latched_read_req || latched_write_req) next_state = PROCESS_REQUEST;
            else next_state = IDLE;
        end
        
        PROCESS_REQUEST: begin
            if (valid[req_index] && (req_tag == tag_array[req_index])) cache_hit = 1;
            else cache_hit = 0;

            if ((latched_read_req || latched_write_req) && !cache_hit) begin
                cache_miss = 1;
                if (!valid[req_index] || !dirty[req_index]) next_state = CACHE_ALLOCATE;
                else next_state = WRITE_BACK;
            end 
            else if (cache_hit) next_state = IDLE;
        end
        
        CACHE_ALLOCATE: begin
            wb_check_rq   = 1;
            wb_check_addr = {req_tag, req_index, 5'b00000};
            
            if (wb_check_hit) begin
                next_state = PROCESS_REQUEST;
            end
            else begin
                read_mem_req = 1;
                read_block_address = {req_tag, req_index, 5'b00000};
                if (read_mem_ack) next_state = PROCESS_REQUEST;
                else next_state = CACHE_ALLOCATE;
            end
        end
        
        WRITE_BACK: begin
            block_address = wb_active ? {wb_tag, wb_index, 5'b00000} : 32'b0;
            if (wb_active && !wb_full) begin
                write_mem_req = 1;
                if (!latched_flush_req) next_state = CACHE_ALLOCATE;
                else next_state = FLUSH;
            end
            else next_state = WRITE_BACK;
        end
        
        FLUSH: begin
            if (any_dirty) next_state = WRITE_BACK;
            else next_state = IDLE;
        end
        default: next_state = IDLE;
        endcase
    end

    // -------------------------------------------------------------------------
    // CONTINUOUS ASSIGNMENTS (This fixes the data delay bug)
    // -------------------------------------------------------------------------
    assign stall = (current_state != IDLE) || wb_full;
    
    // Valid immediately when in WRITE_BACK, ensuring data aligns with write_mem_req
    assign cache_to_main_mem_data = wb_data_reg; 

endmodule