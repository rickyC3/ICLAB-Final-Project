//==================================================================================================
//  Description: DEMOSAIC bilinear (RGGB), 3x3 sliding window
//  Date: 2026/12/09
//
//  same as fixed/Demosaic.py (right shift = floor, border = reflect)
//      center    R               G                 B
//      R         self            (U+D+L+R) >> 2    (4 diag) >> 2
//      B         (4 diag) >> 2   (U+D+L+R) >> 2    self
//      Gr        (L+R) >> 1      self              (U+D) >> 1
//      Gb        (U+D) >> 1      self              (L+R) >> 1
//  reflect: row -1 -> 1, row H -> H-2 (column same)
//
//  3x3 window win[row][col] in registers, move right 1 pixel each time:
//       left col <- center col, center col <- right col, read only the new right col (3 reads)
//==================================================================================================

module DEMOSAIC #(
    parameter IMG_W = 1024,
    parameter IMG_H = 1024,
    //read region
    parameter R_IN = 4, //DPC
    //write regions
    parameter R_R = 5,  //DEMO_R
    parameter R_G = 6,  //DEMO_G
    parameter R_B = 7   //DEMO_B
)(
    input clk,
    input rst_n,

    input start,               
    output busy,
    output reg done,           

    output reg mem_wen,
    output reg [25:0] mem_addr,
    output reg [15:0] mem_wdata,
    input [15:0] mem_rdata
);
//ceiling log2(v) compute localparam
function integer clog2;
    input integer v;
    integer t;
    begin
        t = v - 1;
        for (clog2 = 0; t > 0; clog2 = clog2 + 1) t = t >> 1;
    end
endfunction

localparam PIX_NUM = IMG_W * IMG_H;
localparam LOG_W = clog2(IMG_W);
localparam [5:0] RG_IN = R_IN, RG_R = R_R, RG_G = R_G, RG_B = R_B;
//FSM
localparam IDLE = 3'd0, RD = 3'd1, WAIT = 3'd2, WR = 3'd3, DONE = 3'd4;

reg [2:0] state, next_state;

reg [19:0] pix_cnt;     //current pixel number
reg [2:0] item_cnt;
reg [1:0] wr_cnt;       //0 R, 1 G, 2 B

//read pipeline: read at t -> mem_rdata at t+1 -> stored into window
reg rd_v1;
reg [2:0] rd_item1;

//3x3 window: left center right
reg [15:0] win_l [0:2];
reg [15:0] win_c [0:2];
reg [15:0] win_r [0:2];

//position
wire [19:0] row = pix_cnt >> LOG_W;
wire [19:0] col = pix_cnt & (IMG_W - 1);
wire row_odd = row[0];
wire col_odd = col[0];
wire row_start = (col == 0);        //reload window, 6 reads
wire row_end = (col == IMG_W - 1);
//reflect border
wire [19:0] row_m = (row == 0) ? 20'd1 : (row - 1);
wire [19:0] row_p = (row == IMG_H - 1) ? (IMG_H - 2) : (row + 1);
wire [19:0] col_p = col + 1;   //right shift, read new col

//row select (0 up, 1 middle, 2 down), column (0: col, 1: col+1)
wire [1:0] rd_rsel = (item_cnt >= 3'd3) ? (item_cnt - 3'd3) : item_cnt[1:0];
wire rd_csel = (row_start && (item_cnt < 3'd3)) ? 1'b0 : 1'b1;   //row start: item 0~2 col 0, 3~5 col 1
reg [19:0] nb_row;
wire [19:0] nb_col = (rd_csel) ? col_p : col;
wire [19:0] nb_idx = (nb_row << LOG_W) | nb_col;
wire [2:0] last_item = (row_start) ? 3'd5 : 3'd2; //line start read 6 item, mid read 3 item

//window reflect
//row start -> left = right (col -1 = col 1), row end -> right = left (col W = col W-2)
wire [15:0] w_ul = (row_start) ? win_r[0] : win_l[0];
wire [15:0] w_l = (row_start) ? win_r[1] : win_l[1];
wire [15:0] w_dl = (row_start) ? win_r[2] : win_l[2];
wire [15:0] w_ur = (row_end) ? win_l[0] : win_r[0];
wire [15:0] w_r = (row_end) ? win_l[1] : win_r[1];
wire [15:0] w_dr = (row_end) ? win_l[2] : win_r[2];
wire [15:0] w_u = win_c[0];
wire [15:0] w_c = win_c[1];
wire [15:0] w_d = win_c[2];

//summation
wire [16:0] sum_v = w_u + w_d;                  //U + D
wire [16:0] sum_h = w_l + w_r;                  //L + R
wire [17:0] sum_d = w_ul + w_ur + w_dl + w_dr;  //4 diag
wire [17:0] sum_cross = sum_v + sum_h;
//avg.
wire [15:0] cross = sum_cross[17:2]; //>> 2
wire [15:0] diag = sum_d[17:2];      //>> 2
wire [15:0] horz = sum_h[16:1];      //>> 1
wire [15:0] vert = sum_v[16:1];      //>> 1

reg [15:0] r_q, g_q, b_q;

wire start_accept = start & (state == IDLE);
wire last_pix = (pix_cnt == PIX_NUM - 1);
wire pix_end = (state == WR) && (wr_cnt == 2'd2);
wire next_row_end = (col == IMG_W - 2); //next pixel is row end -> skip READ
integer i;

assign busy = (state != IDLE) ? 1 : 0;

//fsm
always @(posedge clk) begin
    if (!rst_n) begin
        state <= IDLE;
    end else begin
        state <= next_state;
    end
end
//fsm
always @(*) begin
    mem_wen = 1;
    mem_addr = 0;
    mem_wdata = 0;
    done = 0;
    case (state)
        IDLE: begin
            next_state = (start_accept) ? RD : IDLE;   //pixel 0 is row start
        end
        RD: begin       //read new right column
            mem_addr = {RG_IN, nb_idx};
            next_state = (item_cnt == last_item) ? WAIT : RD;
        end
        WAIT: begin     //last data goes into window
            next_state = WR;
        end
        WR: begin       //write R, G, B
            mem_wen = 0;
            case (wr_cnt)
                2'd0: begin
                    mem_addr = {RG_R, pix_cnt};
                    mem_wdata = r_q;
                end
                2'd1: begin
                    mem_addr = {RG_G, pix_cnt};
                    mem_wdata = g_q;
                end
                default: begin
                    mem_addr = {RG_B, pix_cnt};
                    mem_wdata = b_q;
                end
            endcase
            if (wr_cnt != 2'd2) begin
                next_state = WR;
            end else if (last_pix) begin
                next_state = DONE;
            end else begin
                next_state = (next_row_end) ? WR : RD;   //row end pixel: nothing to read
            end
        end
        DONE: begin
            done = 1;
            next_state = IDLE;
        end
        default: begin
            next_state = IDLE;
        end
    endcase
end

//neighbor row
//reflect at border
always @(*) begin
    case (rd_rsel)
        2'd0: nb_row = row_m;
        2'd1: nb_row = row;
        default: nb_row = row_p;
    endcase
end

//pixel cnt
always @(posedge clk) begin
    if (!rst_n) begin
        pix_cnt <= 0;
    end else if (start_accept) begin
        pix_cnt <= 0;
    end else if (pix_end) begin
        pix_cnt <= (last_pix) ? 0 : (pix_cnt + 1);
    end else begin
        pix_cnt <= pix_cnt;
    end
end
//item cnt
always @(posedge clk) begin
    if (!rst_n) begin
        item_cnt <= 0;
    end else if (start_accept) begin
        item_cnt <= 0;
    end else if (state == RD) begin
        item_cnt <= (item_cnt == last_item) ? 0 : (item_cnt + 1);
    end else begin
        item_cnt <= item_cnt;
    end
end
//write cnt
always @(posedge clk) begin
    if (!rst_n) begin
        wr_cnt <= 0;
    end else if (start_accept) begin
        wr_cnt <= 0;
    end else if (state == WR) begin
        wr_cnt <= (wr_cnt == 2'd2) ? 0 : (wr_cnt + 1);
    end else begin
        wr_cnt <= wr_cnt;
    end
end

//read pipeline
always @(posedge clk) begin
    if (!rst_n) begin
        rd_v1 <= 0;
        rd_item1 <= 0;
    end else begin
        rd_v1 <= (state == RD) ? 1 : 0;
        rd_item1 <= item_cnt;
    end
end

//window
//move right: at the end of this pixel, if not row end
//new data: row start item 0~2 -> center col, item 3~5 -> right col
always @(posedge clk) begin
    if (!rst_n) begin
        for (i = 0; i < 3; i = i + 1) begin
            win_l[i] <= 0;
            win_c[i] <= 0;
            win_r[i] <= 0;
        end
    end else if (pix_end && !row_end) begin
        for (i = 0; i < 3; i = i + 1) begin
            win_l[i] <= win_c[i];
            win_c[i] <= win_r[i];
        end
    end else if (rd_v1) begin
        if (row_start && (rd_item1 < 3'd3)) begin
            win_c[rd_item1[1:0]] <= mem_rdata;
        end else if (row_start) begin
            win_r[rd_item1 - 3'd3] <= mem_rdata;
        end else begin
            win_r[rd_item1[1:0]] <= mem_rdata;
        end
    end
end

//RGB from window
always @(*) begin
    case ({row_odd, col_odd})
        2'b00: begin    //R
            r_q = w_c;
            g_q = cross;
            b_q = diag;
        end
        2'b11: begin    //B
            r_q = diag;
            g_q = cross;
            b_q = w_c;
        end
        2'b01: begin    //Gr
            r_q = horz;
            g_q = w_c;
            b_q = vert;
        end
        default: begin  //Gb
            r_q = vert;
            g_q = w_c;
            b_q = horz;
        end
    endcase
end

endmodule
