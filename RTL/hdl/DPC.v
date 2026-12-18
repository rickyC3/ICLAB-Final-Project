
module DPC #(
    parameter THRESHOLD = 160,
    parameter SIZE = 1024
)(
    input clk,
    input rst_n,
    input start,

    output reg done,

    // mem interface
    output reg mem_req_we,
    output reg [23:0] mem_req_addr,
    // read
    input mem_rsp_valid,
    input [15:0] mem_rsp_rdata,
    // write
    output reg mem_req_valid,
    input  mem_req_ready,
    output wire [15:0] mem_req_wdata
);

    localparam IDLE = 4'd0;
    localparam DUMMY = 4'd15;
    localparam INIT = 4'd1;
    localparam CAL_1  = 4'd2; // Sort same RGB
    localparam CAL_2 = 4'd3;  // Sort 8 neighbor
    localparam CAL_3 = 4'd4;
    localparam WRITE = 4'd5;
    localparam READ_DUMMY = 4'd14;
    localparam READ = 4'd6;
    localparam PADDING_DUMMY = 4'd13;
    localparam PADDING0 = 4'd7;
    localparam PADDING1 = 4'd8;
    

    reg [3:0] state;
    reg [3:0] next_state;
    // cal x, y (local_buf center)
    reg [9:0] now_x, now_y;
    // read, write addr
    reg [9:0] addr_x, addr_y;
    // virtual addr
    reg [2:0] dx, dy;
    reg [2:0] dx_d, dy_d;
    // cnt
    reg flag;
    reg [2:0] cnt;
    reg cnt_en;
    reg cnt_rst;

    // buf 
    reg [1:0] buf_opr; // 0: unchange, 1: left, 2: right, 3: up
    reg [15:0] local_buf [0:4][0:4];

    // cal median
    reg [15:0] neighbor [0:7];
    reg [15:0] channel  [0:7];
    wire [15:0] median [0:1];
    reg [15:0] neighbor_max, neighbor_min;
    wire sort_busy, sort_done;
    reg sort_valid;

    reg [16:0] RGB_median;
    reg [15:0] RGB_max, RGB_min;
    // reg [16:0] neighbor_median;
    wire [15:0] sort_max, sort_min;
    wire [15:0] rgb_max, rgb_min;

    wire hot, cold;
    wire [15:0] cold_threshold;
    assign hot = ((local_buf[2][2] > (RGB_max + THRESHOLD)) && (neighbor_max < (local_buf[2][2] / 4)));
    assign cold_threshold = (RGB_min < THRESHOLD)? 0 : (RGB_min - THRESHOLD);
    // wire debug;
    // assign debug = (RGB_min < THRESHOLD);
    assign cold = (local_buf[2][2] < cold_threshold);


    reg [15:0] result;

    assign mem_req_wdata = result;

    sorter_8x16 u_DPC_sorter(
        .clk(clk),
        .rst_n(rst_n),
        .busy(sort_busy),
        .valid(sort_valid),

        .din0(neighbor[0]),
        .din1(neighbor[1]),
        .din2(neighbor[2]),
        .din3(neighbor[3]),
        .din4(neighbor[4]),
        .din5(neighbor[5]),
        .din6(neighbor[6]),
        .din7(neighbor[7]),

        .ch0(channel[0]),
        .ch1(channel[1]),
        .ch2(channel[2]),
        .ch3(channel[3]),
        .ch4(channel[4]),
        .ch5(channel[5]),
        .ch6(channel[6]),
        .ch7(channel[7]),

        .done(sort_done),
        
        .dout0(sort_min),
        .chout0(rgb_min),
        .chout3(median[0]),
        .chout4(median[1]),
        .dout7(sort_max),
        .chout7(rgb_max)
    );

    // control signal

    always @* begin
        next_state = state;
        cnt_rst = 0;
        cnt_en = 0;

        done = 0;
        mem_req_we = 0; // 1: read, 0: write

        mem_req_valid = 0;


        case (state)
            IDLE: begin
                if (start) begin
                    next_state = DUMMY;
                end else begin
                    next_state = state;
                end
            end
            DUMMY: begin
                next_state = INIT;
            end
            INIT: begin
                if (dx_d == 3'd4 && dy_d == 3'd4) begin
                    next_state = CAL_1;
                end else begin
                    next_state = state;
                end
            end
            CAL_1: begin
                if (sort_done) begin
                    next_state = CAL_3;
                end else begin
                    next_state = state;
                end
            end
            // CAL_2: begin
            //     if (sort_done) begin
            //         next_state = CAL_3;
            //     end else begin
            //         next_state = state;
            //     end
            // end
            CAL_3: begin
                next_state = WRITE;
            end
            WRITE: begin
                mem_req_valid = 1;
                mem_req_we = 1;
                if (now_x == 2 && now_y == SIZE - 3) begin
                    done = 1;
                    next_state = IDLE;
                end else begin
                    next_state = READ_DUMMY;
                end

            end
            READ_DUMMY: begin
                
                next_state = READ;
                mem_req_we = 0;
                cnt_rst = 1;
            end
            READ: begin // update local_buf
                mem_req_we = 0;
                cnt_en = 1;
                if (cnt == 3'd4) begin
                    next_state = CAL_1;
                end else begin
                    next_state = state;
                end
            end
            // PADDING_DUMMY: begin
            //     next_state = PADDING;
            // end
            // PADDING0: begin
            //     done = 1;
            //     mem_req_we = (cnt == 3'd3)? 1:0;
            //     if (cnt == 3'd3 && now_x == 1023 && now_y == 1023) begin
            //         done = 1;
            //         next_state = PADDING1;
            //     end
            // end
            // PADDING1: begin
            //     mem_req_we = (cnt == 3'd3)? 1:0;
            //     if (cnt == 3'd3 && now_x == 1023 && now_y == 1021) begin
            //         done = 1;
            //         next_state = IDLE;
            //     end
            // end
            default: begin
                next_state = state;

                // contorl signal
                cnt_en = 0;
                cnt_rst = 0;
                done = 0;
                mem_req_we = 0;
                mem_req_valid = 0;
            end
        endcase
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
            result <= 0;
        end else begin
            if (state == CAL_3) begin
                result <= (hot || cold)? RGB_median : local_buf[2][2];
            end else begin
                result <= result;
            end
        end
    end

    // --------------
    // |    MMU     |
    // --------------
    always @* begin
        case (dx)
            0: begin
                if (now_x < 2) begin
                    addr_x = now_x + 2;
                end else begin
                    addr_x = now_x - 2;
                end
            end
            1: begin
                if (now_x < 1) begin
                    addr_x = now_x + 1;
                end else begin
                    addr_x = now_x - 1;
                end
            end
            2: begin
                addr_x = now_x;
            end
            3: begin
                if (now_x + 1 > 1023) begin
                    addr_x = now_x - 1;
                end else begin
                    addr_x = now_x + 1;
                end
            end
            4: begin
                if (now_x + 2 > 1023) begin
                    addr_x = now_x - 2;
                end else begin
                    addr_x = now_x + 2;
                end
            end
            default: begin
                addr_x = 0;
            end
        endcase
    end

    always @* begin
        case (dy)
            0: begin
                if (now_y < 2) begin
                    addr_y = now_y + 2;
                end else begin
                    addr_y = now_y - 2;
                end
            end
            1: begin
                if (now_y < 1) begin
                    addr_y = now_y + 1;
                end else begin
                    addr_y = now_y - 1;
                end
            end
            2: begin
                addr_y = now_y;
            end
            3: begin
                if (now_y + 1 > 1023) begin
                    addr_y = now_y - 1;
                end else begin
                    addr_y = now_y + 1;
                end
            end
            4: begin
                if (now_y + 2 > 1023) begin
                    addr_y = now_y - 2;
                end else begin
                    addr_y = now_y + 2;
                end
            end
            default: begin
                addr_y = 0;
            end
        endcase
    end

    always @* begin
        if (state == INIT || state == READ || state == DUMMY || state == READ_DUMMY) begin
            mem_req_addr = {4'd3, addr_y, addr_x};
        end else if (state == WRITE) begin
            mem_req_addr = {4'd4, now_y, now_x};
        end else begin
            mem_req_addr = 0;
        end
    end


    // ------------------------------
    // |    counter (for update)    |
    // ------------------------------

    always @(posedge clk) begin
        if (~rst_n) begin
            cnt <= 0;
        end else begin
            if (cnt_rst) begin
                cnt <= 0;
            end else if (cnt_en) begin
                cnt <= cnt + 1;
            end else begin
                cnt <= cnt;
            end
        end
    end



    always @(posedge clk) begin
        if (~rst_n) begin
            now_x <= 2; // 2, 2
            now_y <= 2;
        end else begin
            if (state == IDLE) begin
                now_x <= 2;
                now_y <= 2;
            end else if (state == WRITE) begin
                if (~flag && now_x == SIZE - 3) begin
                    now_x <= now_x;
                    now_y <= now_y + 1;
                end else if (flag && now_x == 2) begin
                    now_x <= now_x;
                    now_y <= now_y + 1;
                end else begin
                    now_y <= now_y;
                    now_x <= (flag)? now_x - 1 : now_x + 1;
                end
            end else begin
                now_x <= now_x;
                now_y <= now_y;
            end
        end
    end

    

    always @(posedge clk) begin
        if (~rst_n) begin
            dx <= 0;
            dy <= 0;
            dx_d <= 0;
            dy_d <= 0;
        end else begin
            dx_d <= dx;
            dy_d <= dy;
            if (state == IDLE) begin
                dx <= 0;
                dy <= 0;
            end else if (state == DUMMY) begin
                dx <= dx + 1;
                dy <= dy; 
            end else if (state == INIT) begin
                dx <= (dx == 3'd4)? 0 : dx + 1;
                dy <= (dx == 3'd4)? ((dy == 4)? 0 : dy+1) : dy;
            end else if (state == WRITE) begin
                // setting begining idx
                if ((now_x == SIZE - 3 && ~flag) || (now_x == 2 && flag)) begin
                    dx <= 3'd0;
                    dy <= 3'd4;
                end else if (~flag) begin
                    dx <= 3'd4;
                    dy <= 3'd0;
                end else begin // for flag == 1
                    dx <= 3'd0;
                    dy <= 3'd0;
                end

            end else if (state == READ || state == READ_DUMMY) begin
                case (buf_opr)
                    1: begin
                        dx <= dx;
                        dy <= dy + 1;
                    end
                    2: begin
                        dx <= dx;
                        dy <= dy + 1;
                    end
                    3: begin
                        dx <= dx + 1;
                        dy <= dy;
                    end
                    default: begin
                        dx <= dx;
                        dy <= dy;
                    end
                endcase
            end else begin
                dx <= dx;
                dy <= dy;
            end
        end
    end

    // ----------------------------
    // |    Sort input and CTL    |
    // ----------------------------
    integer ni;
    always @(posedge clk) begin
        if (~rst_n) begin
            for (ni = 0; ni < 8; ni = ni + 1) begin
                neighbor[ni] <= 0;
                channel[ni] <= 0;
            end
            sort_valid <= 0;
        end else begin
            // late 1 cycle
            if (state == CAL_1 && ~sort_busy && ~sort_done) begin
                sort_valid <= 1;
                channel[0] <= local_buf[0][0];
                channel[1] <= local_buf[0][2];
                channel[2] <= local_buf[0][4];
                channel[3] <= local_buf[2][0];
                channel[4] <= local_buf[2][4];
                channel[5] <= local_buf[4][0];
                channel[6] <= local_buf[4][2];
                channel[7] <= local_buf[4][4];
                neighbor[0] <= local_buf[1][1];
                neighbor[1] <= local_buf[1][2];
                neighbor[2] <= local_buf[1][3];
                neighbor[3] <= local_buf[2][1];
                neighbor[4] <= local_buf[2][3];
                neighbor[5] <= local_buf[3][1];
                neighbor[6] <= local_buf[3][2];
                neighbor[7] <= local_buf[3][3];
            // end else if (state == CAL_2 && ~sort_busy && ~sort_done) begin
            //     sort_valid <= 1;
            //     neighbor[0] <= local_buf[1][1];
            //     neighbor[1] <= local_buf[1][2];
            //     neighbor[2] <= local_buf[1][3];
            //     neighbor[3] <= local_buf[2][1];
            //     neighbor[4] <= local_buf[2][3];
            //     neighbor[5] <= local_buf[3][1];
            //     neighbor[6] <= local_buf[3][2];
            //     neighbor[7] <= local_buf[3][3];
            end else begin
                sort_valid <= 0;
                for (ni = 0; ni < 8; ni = ni + 1) begin
                    neighbor[ni] <= 16'hffff;
                    channel[ni] <= 16'hffff;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (~rst_n) begin
            RGB_median <= 0;
            // neighbor_median <= 0;
            RGB_max <= 0;
            RGB_min <= 0;
            neighbor_max <= 0;
            neighbor_min <= 0;

        end else begin
            if (state == CAL_1) begin
                RGB_median <= (median[0] + median[1]) / 2;
                RGB_max <= rgb_max;
                RGB_min <= rgb_min;
                neighbor_max <= sort_max;
                neighbor_min <= sort_min;
                // neighbor_median <= neighbor_median;
            // end else if (state == CAL_2) begin
            //     neighbor_median <= (median[0] + median[1]) / 2;
            //     RGB_median <= RGB_median;
            //     RGB_max <= RGB_max;
            //     RGB_min <= RGB_min;
            //     neighbor_max <= sort_max;
            //     neighbor_min <= sort_min;
            end else begin
                RGB_median <= RGB_median;
                // neighbor_median <= neighbor_median;
                RGB_max <= RGB_max;
                RGB_min <= RGB_min;
                neighbor_max <= neighbor_max;
                neighbor_min <= neighbor_min;
            end
        end
    end


    // --------------
    // |    data    |
    // --------------
    always @(posedge clk) begin
        if (~rst_n) begin
            // buf_opr <= 0;
            flag <= 0;
        end else begin
            if (state == IDLE) begin
                flag <= 0;
            end else if (state == WRITE) begin
                if (~flag && now_x == SIZE - 3) begin
                    flag <= ~flag;
                end else if (flag && now_x == 2) begin
                    flag <= ~flag;
                end else begin
                    flag <= flag;
                end
            end else begin
                flag <= flag;
            end
        end
    end
    always @(posedge clk) begin
        if (~rst_n) begin
            buf_opr <= 0;
        end else begin
            if (state == WRITE) begin
                if ((now_x == SIZE - 3 && ~flag) || (now_x == 2 && flag)) begin
                    buf_opr <= 2'd3;
                end else begin
                    buf_opr <= (flag)? 2'd2 : 2'd1;
                end
            end else begin
                buf_opr <= buf_opr;
            end
        end
    end

    integer i, j;
    always @(posedge clk) begin
        if (~rst_n) begin
            for (i = 0; i < 5; i = i + 1) begin
                for (j = 0; j < 5; j = j + 1) begin
                    local_buf[i][j] <= 0;
                end
            end
        end else begin
            for (i = 0; i < 5; i = i + 1) begin
                for (j = 0; j < 5; j = j + 1) begin
                    local_buf[i][j] <= local_buf[i][j];
                end
            end
            case (state)
                INIT: begin
                    local_buf[dy_d][dx_d] <= mem_rsp_rdata;
                end
                READ_DUMMY: begin
                    case (buf_opr)
                        1: begin
                            for (i = 0; i < 5; i = i + 1) begin
                                for (j = 0; j < 4; j = j + 1) begin
                                    local_buf[i][j] <= local_buf[i][j+1];
                                end
                            end
                        end 
                        2: begin
                            for (i = 0; i < 5; i = i + 1) begin
                                for (j = 1; j < 5; j = j + 1) begin
                                    local_buf[i][j] <= local_buf[i][j-1];
                                end
                            end
                        end
                        3: begin
                            for (i = 0; i < 4; i = i + 1) begin
                                for (j = 0; j < 5; j = j + 1) begin
                                    local_buf[i][j] <= local_buf[i+1][j];
                                end
                            end
                        end
                        default: begin
                            for (i = 0; i < 5; i = i + 1) begin
                                for (j = 0; j < 5; j = j + 1) begin
                                    local_buf[i][j] <= local_buf[i][j];
                                end
                            end
                        end
                    endcase
                end
                READ: begin
                    local_buf[dy_d][dx_d] <= mem_rsp_rdata;
                end
                default: begin
                    for (i = 0; i < 5; i = i + 1) begin
                        for (j = 0; j < 5; j = j + 1) begin
                            local_buf[i][j] <= local_buf[i][j];
                        end
                    end
                end
            endcase
        end
    end

endmodule