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
    output  logic [255:0] cache_to_main_mem_data,
    output  logic write_mem_req,                   
    output  logic [31:0] block_address,             
    output  logic [31:0] byte_enable,               
    input   logic wb_full,                          

    // ------------------- SNOOPING INTERFACE -------------------
    output  logic         wb_check_rq,              
    output  logic [31:0]  wb_check_addr,            
    input   logic         wb_check_hit,             
    input   logic [255:0] wb_check_data             
);

//===============-----------===============----------------===============------------============----========


//==================================================================================================
//------------------------------------ INTERNAL SIGNALS --------------------------------------------
//==================================================================================================

    logic [19:0] tag_bits;   
    logic [6:0]  index_bits; 
    logic [4:0]  offset_bits; 

    assign tag_bits    = address[31:12];
    assign index_bits  = address[11:5];
    assign offset_bits = address[4:0];

    // Cache Arrays
    logic [255:0] data_array [0:127]; 
    logic [19:0]  tag_array [0:127];  
    logic         valid [0:127];      
    logic         dirty [0:127];      

    // Internal Status
    logic cache_hit;
    logic cache_miss;

    // Latched Requests
    logic latched_read_req;
    logic latched_write_req;
    logic latched_flush_req;
    logic [31:0] req_address;
    logic [19:0] req_tag;
    logic [6:0]  req_index;
    logic [4:0]  req_offset;
    logic [31:0] req_cpu_data;

    // Write-back Capture
    logic [6:0]   wb_index;
    logic [19:0]  wb_tag;
    logic [255:0] wb_data_reg;
    logic         wb_active;

    // Flush Logic signals
    logic [127:0] dirty_vec;
    logic [6:0]   flush_victim_index;
    logic         any_dirty;

    // Internal logic signal to avoid reading from memory
    logic no_mem_check;

//================-----------=============------------=============----------=========----------=========
//----------------------------- INTERNAL SIGNALS SECTION END --------------------------------------------
//================-----------=============------------=============----------=========----------=========




//==================================================================================================
//------------------------------------ DATA CACHE CONTROLLERS FSM ----------------------------------
//==================================================================================================
    typedef enum logic [2:0] {
        IDLE, PROCESS_REQUEST, CACHE_ALLOCATE,SNOOP_RES, WRITE_BACK, FLUSH
    } state_t;
    state_t current_state, next_state;

//==================================================================================================
//------------------------------------ FSM SECTION END ---------------------------------------------
//==================================================================================================



//==================================================================================================
//------------------------------------ COUNT LEADING ZERO LOGIC (CLZ) ------------------------------
//==================================================================================================
    //making dirty (1 x 128) to dirty_vec(128 x 1)
    always_comb begin
        dirty_vec = '0;
        for (int i = 0; i < 128; i++) begin
            dirty_vec[i] = dirty[i] & valid[i];
        end
        any_dirty = |dirty_vec;
    end

    function automatic [6:0] find_first_set (input [127:0] vec);  //Tracing from LSB TO MSB
        for (int i = 0; i < 128; i++) begin
            if (vec[i]) return i[6:0];
        end
        return 7'd127; 
    endfunction

    assign flush_victim_index = find_first_set(dirty_vec);
    assign byte_enable = 32'hFFFFFFFF; 

//==================================================================================================
//------------------------------------ CLZ IMPLIMENTATION SECTION END ------------------------------
//==================================================================================================






//==================================================================================================
//------------------ COMBINATIONAL AND SEQUENTIAL LOGIC OF Data CACHE ------------------------------
//==================================================================================================

                    //=========================================================
                    // ===================== CURRENT STATE LOGIC ==============
                    //=========================================================

    
    always_ff @(posedge clk) begin
        if (rst) begin
            current_state <= IDLE;
            latched_read_req <= 0; latched_write_req <= 0; latched_flush_req <= 0;
            cache_to_cpu_data <= 0; 
            flush_done <= 0;
            req_address <= 0; req_tag <= 0; req_index <= 0; req_offset <= 0; req_cpu_data <= 0;
            wb_index <= 0; wb_tag <= 0; wb_data_reg <= 0; wb_active <= 0;
            no_mem_check<=0;
            
            for (int i = 0; i < 128; i++) begin
                data_array[i] <= '0; tag_array[i] <= '0; valid[i] <= 0; dirty[i] <= 0;
            end
        end
        else begin
            current_state <= next_state;
            flush_done <= 0;
            no_mem_check<=0;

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
                    
            PROCESS_REQUEST: begin //dealing with cpu
                if (latched_read_req && cache_hit) begin
                    cache_to_cpu_data <= data_array[req_index][(req_offset[4:2] * 32) +: 32];
                    //$display("latched_read :::::::::::::::::::::cache_to_cpu_data=%0h  data_array[req_index]=%0h",cache_to_cpu_data,data_array[req_index]);
                    latched_read_req <= 0;
                end
                else if (latched_write_req && cache_hit) begin
                    data_array[req_index][(req_offset[4:2] * 32) +: 32] <= req_cpu_data; //to select 32 bit slot in array
                    //$display("latched_write ::::::::::::::: data_array[req_index]=%0h  req_cpu_data=%0h",data_array[req_index],req_cpu_data);
                    dirty[req_index] <= 1;
                    latched_write_req <= 0;
                end
            end
            CACHE_ALLOCATE: begin //requesting WBB and mem and reading WBB only
                //$display(" ======= ======== ======= CACHE_ALLOCATE : wb_check_hit=%0b  wb_check_data=%0h ===================",wb_check_hit,wb_check_data);
                if (wb_check_hit) begin
                    //$display("============= IN THE WBB HIT SECTION =============");
                    data_array[req_index] <= wb_check_data;
                    tag_array[req_index]  <= req_tag;
                    valid[req_index]      <= 1;
                    no_mem_check          <= 1;
                end
            end

            SNOOP_RES: begin // reading mem only
                //$display("in snoop res :::::::::::: no_mem_check=%0b",no_mem_check);
                if (read_mem_ack && !no_mem_check) begin
                    //$display(" =======............===================== IN MEM SECTION ======================================");
                    data_array[req_index] <= main_mem_to_cache_data;
                    tag_array[req_index]  <= req_tag;
                    valid[req_index]      <= 1;
                end
            end

            WRITE_BACK: begin // writing dirty data in WBB 
                if (wb_active && !wb_full) begin
                    dirty[wb_index] <= 0;
                    wb_active <= 0;
                end
            end
            
            FLUSH: begin // making dirty line clean
                if (!any_dirty) begin
                    latched_flush_req <= 0;
                    flush_done <= 1;
                end
            end
            endcase
        end
    end






                    //=========================================================
                    // ===================== NEXT STATE LOGIC ==============
                    //=========================================================



    always_comb begin
        next_state = current_state;
        cache_hit = 0; 
        cache_miss = 0;
        read_mem_req = 0; 
        write_mem_req = 0;
        wb_check_rq = 0;
        wb_check_addr = '0;
        read_block_address = '0;
        block_address = '0;
        

        case (current_state)
        IDLE: begin
            //$display("========= IDLE: Waiting for request =========");
            if (latched_flush_req) next_state = FLUSH;
            else if (latched_read_req || latched_write_req) next_state = PROCESS_REQUEST;
            //$display("======== IDLE: REQUEST LATCHED =========");
        end
        
        PROCESS_REQUEST: begin
            //$display("IN PROCESS_REQUEST");
            if (valid[req_index] && (req_tag == tag_array[req_index])) begin
                cache_hit = 1;
                //$display(" =========== Cache HIT =======");
            end
            else begin
                cache_hit = 0;
                //$display("=========== Cache MISS ========");
            end

            if ((latched_read_req || latched_write_req) && !cache_hit) begin
                cache_miss = 1;
                if (!valid[req_index] || !dirty[req_index]) begin
                    //$display(" ======== Invalid/clean block - going to CACHE_ALLOCATE =======");
                    next_state = CACHE_ALLOCATE;
                end
                else begin
                    //$display(" ======== Dirty block - going to WRITE_BACK ============");
                    next_state = WRITE_BACK;
                end
            end 
            else if (cache_hit) begin
                next_state = IDLE;
            end
        end
        
        CACHE_ALLOCATE: begin
                wb_check_rq=1;
                wb_check_addr = {req_tag, req_index, 5'b00000};

                if(wb_check_hit) begin
                    //$display("========= here done with wb_chek_hit going to IDLE ========");
                    next_state=PROCESS_REQUEST;
                end
                else begin
                read_mem_req = 1;
                read_block_address = {req_tag, req_index, 5'b00000};
                //$display(" ======== REQUEST TO BUUFER SENT .......");
                //$display(" ======== REQUEST TO MEMORY SENT .......");
                //$display("=========================   read_block_address=%0h ==========",read_block_address);
            next_state = SNOOP_RES;
        end
    end

        SNOOP_RES: begin
            //$display("IN SNOOP_RES");
            if (read_mem_ack) begin
                if(!no_mem_check)begin
                    //$display("AS BUFFER NEVER WINS SO NOW MEMORY WINS");
                    next_state = PROCESS_REQUEST;
                end
                else begin
                    //$display("========= HERE MEM IGNORED AS WBB ALREADY HIT ===========");
                    next_state = IDLE;
                end
            end
            else begin
                next_state = SNOOP_RES;
            end
        end

        
        WRITE_BACK: begin
            //$display("IN WRITE BACK");
            //$display("wb_full in cache=%0b",wb_full);
            block_address = {wb_tag, wb_index, 5'b00000};
            //$display("[CACHE] block_address=%0h",block_address);
            if (wb_active && !wb_full) begin
                write_mem_req = 1;
                if (!latched_flush_req) begin
                    //$display("WRITE_BACK: Complete - going to CACHE_ALLOCATE");
                    next_state = CACHE_ALLOCATE;
                end
                else begin
                    //$display("WRITE_BACK: Complete - going to FLUSH");
                    next_state = FLUSH;
                end
            end
            else begin
                //$display("WRITE_BACK: Waiting for buffer space");
                next_state = WRITE_BACK;
            end
        end
        
        FLUSH: begin
            //$display("IN FLUSH");
            if (any_dirty) begin
                //$display("FLUSH: Dirty blocks found - going to WRITE_BACK");
                next_state = WRITE_BACK;
            end
            else begin
                //$display("FLUSH: No dirty blocks - going to IDLE");
                next_state = IDLE;
            end
        end
        
        default: begin
            //$display("DEFAULT: Going to IDLE");
            next_state = IDLE;
        end 
        endcase
    end

                    //=========================================================
                    // ===================== CONTINUOUS ASSIGNMENTS ===========
                    //=========================================================

    assign stall = (current_state != IDLE) || 
                   ((latched_read_req || latched_write_req) && !cache_hit);

    assign cache_to_main_mem_data = wb_data_reg; 

endmodule