module wb_fifo_datapath #(
    parameter int DEPTH              = 8,
    parameter int DATA_WIDTH         = 256,
    parameter int ADDR_WIDTH         = 32,
    parameter int BYTE_ENABLE_WIDTH  = 32
) (
    input  logic  clk,
    input  logic  rst,

    // =========================================================
    // Snooping / Forwarding Interface (Check FIFO for Read Miss)
    // =========================================================
    input  logic                      wb_check_rq,
    input  logic [ADDR_WIDTH-1:0]     wb_check_addr,
    output logic                      wb_check_hit,
    output logic [DATA_WIDTH-1:0]     wb_check_data,

    // =========================================================
    // From Cache (Enqueue Interface)
    // =========================================================
    input  logic [DATA_WIDTH-1:0]        wb_enq_data,
    input  logic [ADDR_WIDTH-1:0]        wb_enq_addr,
    input  logic [BYTE_ENABLE_WIDTH-1:0] byte_enable,
    input  logic                         wb_enq_valid,
    
    // =========================================================
    // Inputs from FSM (Controller)
    // =========================================================
    input  logic                         do_coalesce,
    input  logic                         issue_write,
    input  logic                         remove_entry,
    input  logic                         wait_mem_ack,
    
    // =========================================================
    // Outputs to FSM (Controller)
    // =========================================================
    output logic                         same_addr_exist,
    output logic                         buffer_empty,
    output logic                         wb_full,
    output logic                         mem_ack_out,
    
    // =========================================================
    // To Memory Controller - direct outputs (registered)
    // =========================================================
    output logic                mem_req,
    output logic [31:0]         mem_addr,
    output logic [255:0]        mem_data,
    output logic [31:0]         mem_be,
    input  logic                mem_ack,
    input  logic                bus_free
);

    // =====================================================================================
    // ================================ INTERNAL SIGNALS ===================================
    // =====================================================================================

    localparam int PTR_WIDTH = $clog2(DEPTH);

    logic [DATA_WIDTH-1:0]        data_memory [0:DEPTH-1];
    logic [ADDR_WIDTH-1:0]        addr_memory [0:DEPTH-1];
    logic [BYTE_ENABLE_WIDTH-1:0] be_memory   [0:DEPTH-1];
    logic                         valid_memory[0:DEPTH-1];

    logic [PTR_WIDTH-1:0]       write_pointer;
    logic [PTR_WIDTH-1:0]       read_pointer;
    logic [$clog2(DEPTH+1)-1:0] buffer_count;  

    logic [PTR_WIDTH-1:0] hit_index;
    logic [PTR_WIDTH-1:0] idx;
    
    logic slot_merged, slot_allocated;

    // =====================================================================
    // Coalescing Detection Logic
    // =====================================================================
    
    always_comb begin
        same_addr_exist = 1'b0;
        hit_index       = '0;
        idx             = '0;
        for (int i = 0; i < DEPTH; i++) begin
            idx = (read_pointer + i[PTR_WIDTH-1:0]) % DEPTH;
            if (wb_enq_valid && buffer_count > i && valid_memory[idx] && addr_memory[idx] == wb_enq_addr) begin
                same_addr_exist = 1'b1;
                hit_index       = idx;
                //$display("WBB :: : : : :same_address_exist=%0b addr_mem[idx]=%0h hit_index=%0b",same_addr_exist,addr_memory[idx],hit_index);
                break;
            end
        end
    end



    // =====================================================================
    // COMBINATIONAL Snooping Logic (Fixes timing issues)
    // =====================================================================
    always_comb begin
        wb_check_hit = 1'b0;
        wb_check_data = '0;
        
        //$display(" WBB SNOOP: wb_check_rq=%0b, addr=%0h, buffer_count=%0d", wb_check_rq, wb_check_addr, buffer_count);
        
        if (wb_check_rq && buffer_count > 0) begin
            //$display("WBB ::::::::::::::: wb_check_rq=%0b",wb_check_rq);
            // Search from oldest (read_pointer) to newest
            for (int k = 0; k < DEPTH; k++) begin
                if (k < buffer_count) begin
                    logic [PTR_WIDTH-1:0] check_idx;
                    check_idx = (read_pointer + k[PTR_WIDTH-1:0]) % DEPTH;
                    
                    //$display(" WBB SNOOP: Checking idx=%0d: valid=%0b, addr=%0h vs check_addr=%0h",check_idx, valid_memory[check_idx], addr_memory[check_idx], wb_check_addr);
                    
                    if (valid_memory[check_idx] && addr_memory[check_idx] == wb_check_addr) begin
                        wb_check_hit = 1'b1;
                        wb_check_data = data_memory[check_idx];
                        //$display(" WBB SNOOP: HIT at idx=%0d, data=0x%0h", check_idx, data_memory[check_idx]);
                        break;
                    end
                end
            end
            
            if (!wb_check_hit) begin
                //$display(" WBB SNOOP: NO HIT for addr=%0h", wb_check_addr);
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
            slot_allocated <= 0;
            slot_merged    <= 0;
            for (int i = 0; i < DEPTH; i++) begin
                data_memory[i] <= '0;
                addr_memory[i] <= '0;
                be_memory[i]   <= '0;
                valid_memory[i] <= 1'b0;
            end
        end else begin
            slot_allocated <= 0;
            slot_merged    <= 0;

            // ==================== 1. DATA WRITE LOGIC ====================
            if (wb_enq_valid) begin
                //$display(" WBB ENQ: Valid request, addr=%0h, data=0x%0h", wb_enq_addr, wb_enq_data);
                //$display("WBB ::: : : : : do_coalesce=%0b",do_coalesce);
                //$display("WBB :: :: : : : : same_address_exist=%0b",same_addr_exist);

                // =====================================================================
                // ====================== Coalesce (Merge) =============================
                // =====================================================================

                
                if (same_addr_exist && do_coalesce) begin
                    be_memory[hit_index] <= be_memory[hit_index] | byte_enable;
                    
                    for (int b = 0; b < BYTE_ENABLE_WIDTH; b++) begin
                        if (byte_enable[b]) begin
                            data_memory[hit_index][(b*8) +: 8] <= wb_enq_data[(b*8) +: 8];
                            //$display("Merged data=%0h",data_memory[hit_index]);
                        end
                    end
                    slot_merged <= 1;
                    
                    //$display(" WBB ENQ: MERGED at idx=%0d", hit_index);
                end 
                

                // =====================================================================
                // ====================== Create New Entry =============================
                // =====================================================================

                else if ((!same_addr_exist || !do_coalesce) && buffer_count < DEPTH) begin
                    data_memory[write_pointer]  <= wb_enq_data;
                    addr_memory[write_pointer]  <= wb_enq_addr;
                    be_memory[write_pointer]    <= byte_enable;
                    valid_memory[write_pointer] <= 1'b1;
                    slot_allocated <= 1;
                    
                    //$display(" WBB ENQ: NEW ENTRY at wp=%0d, addr=%0h", write_pointer, wb_enq_addr);
                    
                    write_pointer <= write_pointer + 1'b1;
                end
            end

            // =====================================================================
            // ==================  Remove Entry Update =============================
            // =====================================================================

            if (remove_entry && buffer_count > 0) begin
                //$display(" WBB DEQ: Removing entry at rp=%0d", read_pointer);
                valid_memory[read_pointer] <= 1'b0;
                read_pointer <= read_pointer + 1'b1;
            end


            // =====================================================================
            // ==================  Buffer Count Update =============================
            // =====================================================================


            // Handles Race Condition: Push + Pop in same cycle
            if (wb_enq_valid && (!same_addr_exist || !do_coalesce) && buffer_count < DEPTH && remove_entry && buffer_count > 0) begin
                // Push and Pop cancel out -> Count stays same
                buffer_count <= buffer_count; 
            end
            else if (wb_enq_valid && (!same_addr_exist || !do_coalesce) && buffer_count < DEPTH) begin
                // Only Push -> Count + 1
                buffer_count <= buffer_count + 1;
                //$display(" WBB COUNT: Incremented to %0d", buffer_count + 1);
            end
            else if (remove_entry && buffer_count > 0) begin
                // Only Pop -> Count - 1
                buffer_count <= buffer_count - 1;
                //$display(" WBB COUNT: Decremented to %0d", buffer_count - 1);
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
                    mem_be   <= be_memory[read_pointer];
                    mem_req  <= 1'b1;
                    //$display(" WBB MEM: Issuing write for addr=%0h", addr_memory[read_pointer]);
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


    logic wb_full_check;
    always_comb begin
        wb_full_check=wb_full;
        //$display("WBB :::::::: wb_full_check=%0b",wb_full);        
    end



/*

    // =====================================================================
    // Debug: Print buffer state periodically
    // =====================================================================
    always_ff @(posedge clk) begin
        if (!rst) begin
            if (wb_enq_valid || remove_entry || wb_check_rq) begin
                $display(" -------- WBB STATE from RTL  -----");
                for (int i = 0; i < DEPTH; i++) begin
                    if (valid_memory[i]) begin
                        $display(" Entry %0d: ADDR=%0h DATA=0x%0h BE=%0h", 
                                 i, addr_memory[i], data_memory[i], be_memory[i]);
                    end
                end
                $display(" ---------------------");
            end
        end
    end
*/

endmodule