//==================================================================================================
//  Description: DEMOSAIC bilinear
//  Date: 2026/12/09
//
//  same as fixed/Demosaic.py (right shift = floor, border = reflect)
//      center    R               G                 B
//      R         self            (U+D+L+R) >> 2    (4 diag) >> 2
//      B         (4 diag) >> 2   (U+D+L+R) >> 2    self
//      Gr        (L+R) >> 1      self              (U+D) >> 1
//      Gb        (U+D) >> 1      self              (L+R) >> 1
//  reflect: row -1 -> 1, row H -> H-2 (column same)

//  one frame, per pixel:
//      read neighbors from DPC region (R/B center: 9 reads, G center: 5 reads)
//      -> write R, G, B to DEMO_R / DEMO_G / DEMO_B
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
//neighbor order center up down left right up-left up-right down-left down-right
localparam NB_C = 4'd0, NB_U = 4'd1, NB_D = 4'd2, NB_L = 4'd3, NB_R = 4'd4,
           NB_UL = 4'd5, NB_UR = 4'd6, NB_DL = 4'd7, NB_DR = 4'd8;
//FSM
localparam IDLE = 3'd0, RD = 3'd1, DRAIN1 = 3'd2, DRAIN2 = 3'd3, CALC = 3'd4, WR = 3'd5, DONE = 3'd6;

reg [2:0] state, next_state;

reg [19:0] pix_cnt;     //current pixel number
reg [3:0] item_cnt;     //which neighbor is being read
reg [1:0] wr_cnt;       //012 RGB

//read pipeline: read at t -> mem_rdata at t+1 -> data_reg, accumulated at t+2
reg rd_v1;
reg [3:0] rd_item1;
reg proc_en;
reg [3:0] proc_item;
reg [15:0] data_reg;

//neighbor sums
reg [15:0] center_reg;
reg [16:0] sum_v;   //U + D
reg [16:0] sum_h;   //L + R
reg [17:0] sum_d;   //4 diag UL UR DL DR
reg [15:0] r_reg, g_reg, b_reg;

//position
wire [19:0] row = pix_cnt >> LOG_W; //IMG_W is 2^n
wire [19:0] col = pix_cnt & (IMG_W - 1);
wire row_odd = row[0];
wire col_odd = col[0];
wire is_rb = (row_odd == col_odd);  //R (0,0) or B (1,1); else Gr / Gb
//reflect border
wire [19:0] row_m = (row == 0) ? 20'd1 : (row - 1);
wire [19:0] row_p = (row == IMG_H - 1) ? (IMG_H - 2) : (row + 1);
wire [19:0] col_m = (col == 0) ? 20'd1 : (col - 1);
wire [19:0] col_p = (col == IMG_W - 1) ? (IMG_W - 2) : (col + 1);

reg [19:0] nb_row, nb_col;
wire [19:0] nb_idx = (nb_row << LOG_W) | nb_col;
wire [3:0] last_item = (is_rb) ? NB_DR : NB_R;   //R/B: 9 reads, G: 5 reads

wire [17:0] sum_cross = sum_v + sum_h;
wire [15:0] cross = sum_cross[17:2];    //>> 2
wire [15:0] diag = sum_d[17:2];         //>> 2
wire [15:0] horz = sum_h[16:1];         //>> 1
wire [15:0] vert = sum_v[16:1];         //>> 1

wire start_accept = start & (state == IDLE);
wire last_pix = (pix_cnt == PIX_NUM - 1);
wire pix_end = (state == WR) && (wr_cnt == 2'd2);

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
            next_state = (start_accept) ? RD : IDLE;
        end
        RD: begin       //one neighbor per cycle
            mem_addr = {RG_IN, nb_idx};
            next_state = (item_cnt == last_item) ? DRAIN1 : RD;
        end
        DRAIN1: begin   //last neighbor in
            next_state = DRAIN2;
        end
        DRAIN2: begin   //last neighbor accumulated
            next_state = CALC;
        end
        CALC: begin     //r_reg, g_reg, b_reg
            next_state = WR;
        end
        WR: begin       //write R, G, B
            mem_wen = 0;
            case (wr_cnt)
                2'd0: begin
                    mem_addr = {RG_R, pix_cnt};
                    mem_wdata = r_reg;
                end
                2'd1: begin
                    mem_addr = {RG_G, pix_cnt};
                    mem_wdata = g_reg;
                end
                default: begin
                    mem_addr = {RG_B, pix_cnt};
                    mem_wdata = b_reg;
                end
            endcase
            if (wr_cnt != 2'd2) begin
                next_state = WR;
            end else begin
                next_state = (last_pix) ? DONE : RD;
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

//neighbor position (reflect at border)
always @(*) begin
    case (item_cnt)
        NB_U: begin nb_row = row_m; nb_col = col; end
        NB_D: begin nb_row = row_p; nb_col = col; end
        NB_L: begin nb_row = row; nb_col = col_m; end
        NB_R: begin nb_row = row; nb_col = col_p; end
        NB_UL: begin nb_row = row_m; nb_col = col_m; end
        NB_UR: begin nb_row = row_m; nb_col = col_p; end
        NB_DL: begin nb_row = row_p; nb_col = col_m; end
        NB_DR: begin nb_row = row_p; nb_col = col_p; end
        default: begin nb_row = row; nb_col = col; end   //NB_C
    endcase
end

//pixel cnt
always @(posedge clk) begin
    if (!rst_n || start_accept) begin
        pix_cnt <= 0;
    end else if (pix_end) begin
        pix_cnt <= (last_pix) ? 0 : (pix_cnt + 1);
    end else begin
        pix_cnt <= pix_cnt;
    end
end
//item cnt
always @(posedge clk) begin
    if (!rst_n || start_accept) begin
        item_cnt <= 0;
    end else if (state == RD) begin
        item_cnt <= (item_cnt == last_item) ? 0 : (item_cnt + 1);
    end else begin
        item_cnt <= item_cnt;
    end
end
//write cnt
always @(posedge clk) begin
    if (!rst_n || start_accept) begin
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
        proc_en <= 0;
        proc_item <= 0;
        data_reg <= 0;
    end else begin
        rd_v1 <= (state == RD) ? 1 : 0;
        rd_item1 <= item_cnt;
        proc_en <= rd_v1;
        proc_item <= rd_item1;
        data_reg <= (rd_v1) ? mem_rdata : data_reg;
    end
end
//accumulate neighbors, clear when this pixel is written
always @(posedge clk) begin
    if (!rst_n || start_accept || pix_end) begin
        center_reg <= 0;
        sum_v <= 0;
        sum_h <= 0;
        sum_d <= 0;
    end else if (proc_en) begin
        case (proc_item)
            NB_C: center_reg <= data_reg;
            NB_U, NB_D: sum_v <= sum_v + data_reg;
            NB_L, NB_R: sum_h <= sum_h + data_reg;
            default: sum_d <= sum_d + data_reg;   //4 diag
        endcase
    end
end
//R, G, B of this pixel
always @(posedge clk) begin
    if (!rst_n) begin
        r_reg <= 0;
        g_reg <= 0;
        b_reg <= 0;
    end else if (state == CALC) begin
        case ({row_odd, col_odd})
            2'b00: begin    //R
                r_reg <= center_reg;
                g_reg <= cross;
                b_reg <= diag;
            end
            2'b11: begin    //B
                r_reg <= diag;
                g_reg <= cross;
                b_reg <= center_reg;
            end
            2'b01: begin    //Gr
                r_reg <= horz;
                g_reg <= center_reg;
                b_reg <= vert;
            end
            default: begin  //Gb
                r_reg <= vert;
                g_reg <= center_reg;
                b_reg <= horz;
            end
        endcase
    end
end

endmodule
