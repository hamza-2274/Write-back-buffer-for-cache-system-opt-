module wb_fifo_controller(
    input  logic clk,
    input  logic rst,

    // From datapath
    input  logic same_addr_exist,
    input  logic mem_ack_out,
    input  logic buffer_empty,
    input  logic bus_free,
    input  logic entry_exists,

    // To datapath
    output logic do_coalesce,
    output logic issue_write,
    output logic remove_entry,
    output logic wait_mem_ack
);

                // ===========================================================
                // ------------------ State Encoding -------------------------
                // ===========================================================

    typedef enum logic [2:0] {
        IDLE         = 3'b000,
        CHECK_ENTRY  = 3'b001,
        COALESCE     = 3'b010,
        ISSUE_WRITE  = 3'b011,
        WAIT_FOR_ACK = 3'b100,
        REMOVE_ENTRY = 3'b101
    } state_t;

    state_t state, next_state;

                // ==========================================================
                // ================ Next State logic ============ ===========
                // ==========================================================

    always_comb begin
        // Default outputs
        do_coalesce = 1'b0;
        issue_write = 1'b0;
        remove_entry = 1'b0;
        wait_mem_ack = 1'b0;

        next_state = state;

        case (state)

                // =====================================================
                //  IDLE - Nothing to do
                // =====================================================

            IDLE: begin
                //$display("IN IDLE STATE WBB_CONTROLLER");
                if (!buffer_empty)
                    next_state = CHECK_ENTRY;
            end

                // =====================================================
                //  CHECK_ENTRY - Check if coalesce required
                // =====================================================

            CHECK_ENTRY: begin
                //$display("IN WBB_CONTROLLER  ::::::::: bus_free=%0b",bus_free);
                //$display("IN CHECK_ENTRY STATE WBB_CONTROLLER");
                if (same_addr_exist) begin
                    do_coalesce = 1'b1;
                    next_state = COALESCE;
                end
                else begin
                    // No coalesce → issue write
                    if (bus_free) next_state = ISSUE_WRITE;
                end
            end

                // =====================================================
                //  COALESCE - Perform merge
                // =====================================================

            COALESCE: begin
                //$display("IN  COALESCE STATE WBB_CONTROLLER");
                do_coalesce = 1'b1;
                
                // OLD CODE: Rushed to write immediately
                // if (entry_exists && bus_free)
                //    next_state = ISSUE_WRITE;

                // NEW CODE: Go back to CHECK to see if MORE data is coming (A+B+C...)
                next_state = CHECK_ENTRY; 
            end

                // =====================================================
                //  ISSUE_WRITE - Assert mem_req (via datapath)
                // =====================================================

            ISSUE_WRITE: begin
            //$display("IN ISSUE WRITE STATE WBB_CONTROLLER");

                issue_write = 1'b1;

                if (!bus_free) begin
                    // Cannot issue → go back
                    next_state = IDLE;
                end
                else begin
                    next_state = WAIT_FOR_ACK;
                end
            end

                // =====================================================
                //  WAIT_FOR_ACK - memory has accepted the command
                // =====================================================

            WAIT_FOR_ACK: begin
                //$display("IN WAIT_FOR_ACK STATE WBB_CONTROLLER");
                wait_mem_ack = 1'b1;
                //$display(" WBB_CONTROLLER ::::::: mem_ack_out=%0b",mem_ack_out);

                if (mem_ack_out) begin
                    next_state = REMOVE_ENTRY;
                end
            end

                // =====================================================
                //  REMOVE_ENTRY - dequeue and return to idle
                // =====================================================

            REMOVE_ENTRY: begin
                //$display("IN REMOVE_ENTRY STATE WBB_CONTROLLER");
                remove_entry = 1'b1;
                next_state = IDLE;
            end

        endcase
    end


                // ===========================================================
                // ================== Current state logic ====================
                // ===========================================================

    always_ff @(posedge clk or posedge rst) begin
        if (rst)
            state <= IDLE;
        else
            state <= next_state;
    end

endmodule

