
module WB #(
    parameter MEM_BLOCK_IN = 5,
    parameter MEM_BLOCK_OUT = 8,
    parameter SIZE = 1024
)(
    input clk,
    input rst_n,
    input start,
    
    output reg done,

    input [15:0] gain_in,

    output wire mem_req_we,
    output wire [23:0] mem_req_addr,
     
    input [15:0] mem_rsp_rdata,
    output wire [15:0] mem_req_wdata

);

    localparam IDLE = 3'd0;
    localparam BUSY = 3'd1;

    // pipeline:
    //      R   X   W 
    //          R   X   W
    //             NOP NOP  R   X   W  
    // cnt  0   1   2   3   0   1   2
    reg [15:0] gain;

    reg [9:0] read_x;
    reg [9:0] read_y;
    reg [9:0] write_x;
    reg [9:0] write_y;

    wire [31:0] product;
    wire [17:0] quant;
    reg [15:0] result;

    reg [1:0] cnt;

    reg [2:0] state;
    reg [2:0] next_state;

    wire [3:0] mem_block_in, mem_block_out;
    assign mem_block_in = MEM_BLOCK_IN;
    assign mem_block_out = MEM_BLOCK_OUT;

    assign product = mem_rsp_rdata * gain + (1 << 13);
    assign quant = product[31:14];
    assign mem_req_wdata = result;
    assign mem_req_we = (cnt[1])? 1 : 0;
    assign mem_req_addr = (cnt[1])? {MEM_BLOCK_OUT, write_y, write_x} : {MEM_BLOCK_IN, read_y, read_x};

    always @* begin
        next_state = state;
        done = 0;
        case (state)
            IDLE: begin
                if (start) begin
                    next_state = BUSY;
                end else begin
                    next_state = IDLE;
                end
            end
            BUSY: begin
                if (cnt == 2'd3 && write_x == SIZE-1 && write_y == SIZE - 1) begin
                    next_state = IDLE;
                    done = 1;
                end else begin
                    next_state = BUSY;
                end
            end
            default: begin
                next_state = state;
            end
        endcase
    end

    always @(posedge clk) begin
        if (~rst_n) begin
            read_x <= 0;
            read_y <= 0;
        end else begin
            if (state == BUSY && ~cnt[1]) begin
                read_x <= read_x + 1;
                read_y <= (read_x == 1023)? read_y + 1 : read_y;
            end else begin
                read_x <= read_x;
                read_y <= read_y;
            end
        end
    end

    always @(posedge clk) begin
        if (~rst_n) begin
            write_x <= 0;
            write_y <= 0;
        end else begin
            if (state == BUSY && cnt[1]) begin
                write_x <= write_x + 1;
                write_y <= (write_x == 1023)? write_y + 1 : write_y;
            end else begin
                write_x <= write_x;
                write_y <= write_y;
            end
        end
    end

    always @(posedge clk) begin
        if (~rst_n) begin
            gain <= 0;
        end else begin
            if (state == IDLE && start) begin
                gain <= gain_in;
            end else begin
                gain <= gain;
            end
        end
    end

    always @(posedge clk) begin
        if (~rst_n) begin
            state <= IDLE;
        end else begin
            state <= next_state;
        end
    end
    
    always @(posedge clk) begin
        if (~rst_n) begin
            cnt <= 0;
        end else begin
            if (state == IDLE) begin
                cnt <= 0;
            end else if (state == BUSY) begin
                cnt <= cnt + 1;
            end else begin
                cnt <= cnt;
            end
        end
    end

    always @(posedge clk) begin
        if (~rst_n) begin
            result <= 0;
        end else begin
            result <= (quant >= 65536)? 65535 : quant; 
        end
    end

endmodule