//==================================================================================================
//  File        : TONEMAP.v after opt. 12/17
//  Description : asinh 
//                  v = clip(in - BP[c], 0, 16383)
//                  idx = v >> 6, frac = v & 63
//                  out = LUT[idx] + (((LUT[idx+1] - LUT[idx]) * frac) >> 6) 
//  Date        : 2026/12/10
//
//==================================================================================================

module TONEMAP #(
    parameter IMG_W = 1024,
    parameter IMG_H = 1024,
    //param改到這
    parameter R_SRC = 6'd8,    // WB_R, WB_G, WB_B = 8, 9, 10
    parameter R_DST = 6'd11   // OUT_R, OUT_G, OUT_B = 11, 12, 13
)(
    input clk,
    input rst_n,

    input start,
    output done,

    output mem_wen,
    output [25:0] mem_addr,
    output [15:0] mem_wdata,
    input [15:0] mem_rdata,

    input [257*8-1:0] lut
);

localparam IDLE   = 4'd0,
           HIST   = 4'd1,
           HIST_W = 4'd2,
           SCAN   = 4'd3,
           BP     = 4'd4,
           MIN    = 4'd5,
           MIN_W  = 4'd6,
           MAP    = 4'd7,
           DONE   = 4'd8;


localparam LAST_IDX = IMG_W * IMG_H - 1;
localparam [19:0] K1 = IMG_W * IMG_H / 2 - 1;  // rank of a (from 0), b is rank K1 + 1

reg [3:0] state, state_n;
reg [19:0] rd_idx, wr_idx;     // read and write pixel index
reg [1:0] ch;       // 0: R, 1: G, 2: B
reg [2:0] cnt;
//R R R R W W W W 4pixel 4cycle/pixel
//cnt k read pixel k
//cnt k+1 LOAD
//cnt k+2 LUT
//cnt k+3 CAL
//cnt k+4 WRITE

wire rd_last_pix = (rd_idx == LAST_IDX);
wire wr_last_pix = (wr_idx == LAST_IDX);
wire write_stage = (state == MAP) && cnt[2]; //cnt = 4
wire read_stage = ~cnt[2]; //cnt = 0~3 -> read stage
//last idx is 1024^2 - 1 -> read at cnt = 3 -> write at cnt = 7;
wire ch_end = (state == MAP) && (cnt == 3'd7) && wr_last_pix; //change color
wire all_end = ch_end && (ch == 2'd2);
wire ch_init = (state == IDLE) || ch_end; //clear BP search for the next color

reg [1:0] pass;     //HIST pass 0~3 : bit[15:12], [11:8], [7:4], [3:0]
reg [3:0] scan_idx; //SCAN bin 0~15
wire scan_end = (scan_idx == 4'd15);
reg need_min;       //1 : b != a, run MIN pass


///////////////////////////////////////////////////
// FSM

always @(posedge clk) begin
    if (~rst_n) begin
        state <= IDLE;
    end else begin
        state <= state_n;
    end
end

always @(*) begin
    state_n = state;
    case (state)
        IDLE: if (start) state_n = HIST;
        HIST: if (rd_last_pix) state_n = HIST_W;
        HIST_W: state_n = SCAN;
        SCAN: begin
            if (scan_end) state_n = (pass == 2'd3) ? BP : HIST;
        end
        BP: state_n = (need_min) ? MIN : MAP;
        MIN: if (rd_last_pix) state_n = MIN_W;
        MIN_W: state_n = MAP;
        MAP: begin
            if (all_end) state_n = DONE;
            else if (ch_end) state_n = HIST;
        end
        DONE: state_n = IDLE;
        default: state_n = IDLE;
    endcase
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// counter

always @(posedge clk) begin
    if (~rst_n) begin
        cnt <= 0;
    end else if (state == MAP) begin
        cnt <= cnt + 1;
    end else begin
        cnt <= 0;
    end
end

//HIST, MIN : read 1 pixel/cycle, MAP : read at cnt 0~3
always @(posedge clk) begin
    if (~rst_n) begin
        rd_idx <= 0;
    end else if ((state == HIST) || (state == MIN) || ((state == MAP) && read_stage)) begin
        rd_idx <= (rd_last_pix) ? 20'd0 : rd_idx + 1;
    end else if (state != MAP) begin
        rd_idx <= 0;
    end
end

always @(posedge clk) begin
    if (~rst_n) begin
        wr_idx <= 0;
    end else if (state != MAP) begin
        wr_idx <= 0;
    end else if (write_stage) begin
        wr_idx <= (wr_last_pix) ? 20'd0 : wr_idx + 1;
    end
end

always @(posedge clk) begin
    if (~rst_n) begin
        ch <= 0;
    end else if (state == IDLE) begin
        ch <= 0;
    end else if (ch_end) begin
        ch <= ch + 1;
    end
end

always @(posedge clk) begin
    if (~rst_n) begin
        pass <= 0;
    end else if (ch_init) begin
        pass <= 0;
    end else if ((state == SCAN) && scan_end && (pass != 2'd3)) begin
        pass <= pass + 1;
    end
end

always @(posedge clk) begin
    if (~rst_n) begin
        scan_idx <= 0;
    end else if (state == SCAN) begin
        scan_idx <= scan_idx + 1;
    end else begin
        scan_idx <= 0;
    end
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// HIST : 16-bin histogram of 4 bits, only pixels whose upper bits = prefix
// read data comes 1 cycle later (rd_hist, rd_min)

reg rd_hist, rd_min;
always @(posedge clk) begin
    if (~rst_n) begin
        rd_hist <= 0;
        rd_min <= 0;
    end else begin
        rd_hist <= (state == HIST);
        rd_min <= (state == MIN);
    end
end

reg [15:0] pre;     //bits of a found so far (the others are 0)
wire [3:0] sh = 4'd12 - {pass, 2'b00};  //lowest bit of this pass: 12, 8, 4, 0
wire [3:0] digit = mem_rdata[sh +: 4];

reg match;
always @(*) begin
    match = 1'b1;
    case (pass)
        2'd0: match = 1'b1;
        2'd1: match = (mem_rdata[15:12] == pre[15:12]);
        2'd2: match = (mem_rdata[15:8] == pre[15:8]);
        2'd3: match = (mem_rdata[15:4] == pre[15:4]);
        default: match = 1'b1;
    endcase
end

//bin count up to IMG_W * IMG_H = 2^20 -> 21 bit
//SCAN reads bin scan_idx and clears it for the next pass
reg [20:0] hist [0:15];
integer i;
always @(posedge clk) begin
    if (~rst_n) begin
        for (i = 0; i < 16; i = i + 1) hist[i] <= 0;
    end else begin
        for (i = 0; i < 16; i = i + 1) begin
            if ((state == SCAN) && (scan_idx == i)) begin
                hist[i] <= 0;
            end else if (rd_hist && match && (digit == i)) begin
                hist[i] <= hist[i] + 1;
            end
        end
    end
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// SCAN : cum = number of pixels in bins before scan_idx
// first bin with cum + hist > rank -> 4 bits of a, rank -= cum

wire [20:0] hist_sel = hist[scan_idx];
wire [21:0] cum_nxt;
reg [20:0] cum;
reg [19:0] rank;    //rank of a among the pixels with the prefix
reg [20:0] sel_cnt; //pixels in the found bin (last pass: pixels equal to a)
reg found;

assign cum_nxt = cum + hist_sel;

always @(posedge clk) begin
    if (~rst_n) begin
        cum <= 0;
        found <= 0;
        rank <= 0;
        pre <= 0;
        sel_cnt <= 0;
    end else if (ch_init) begin
        cum <= 0;
        found <= 0;
        rank <= K1;
        pre <= 0;
        sel_cnt <= 0;
    end else if (state == HIST_W) begin
        cum <= 0;
        found <= 0;
    end else if ((state == SCAN) && ~found) begin
        if (cum_nxt > {2'b00, rank}) begin
            found <= 1;
            pre[sh +: 4] <= scan_idx;
            rank <= rank - cum[19:0];
            sel_cnt <= hist_sel;
        end else begin
            cum <= cum_nxt[20:0];
        end
    end
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// BP : a = pre
// rank + 1 < sel_cnt -> rank K1 + 1 is also a (b = a), else MIN pass finds b

always @(*) begin
    need_min = ({1'b0, rank} + 21'd1 >= sel_cnt);
end

reg [15:0] min_r;   //smallest pixel > a
wire min_hit = rd_min && (mem_rdata > pre) && (mem_rdata < min_r);
wire [15:0] min_fin = (min_hit) ? mem_rdata : min_r;   //MIN_W : last pixel included
wire [16:0] ab_sum = {1'b0, pre} + {1'b0, min_fin};

always @(posedge clk) begin
    if (~rst_n) begin
        min_r <= 16'hffff;
    end else if (ch_init) begin
        min_r <= 16'hffff;
    end else if (min_hit) begin
        min_r <= mem_rdata;
    end
end

reg [15:0] bp_sel;
always @(posedge clk) begin
    if (~rst_n) begin
        bp_sel <= 0;
    end else if ((state == BP) && ~need_min) begin
        bp_sel <= pre;                  // b = a
    end else if (state == MIN_W) begin
        bp_sel <= ab_sum[16:1];         // (a + b) >> 1
    end
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// LOAD : v = clip(in - BP, 0, 16383)

wire [16:0] sub = {1'b0, mem_rdata} - {1'b0, bp_sel};   // sub[16] = 1 : negative

reg [13:0] v_cal;
always @(*) begin
    v_cal = sub[13:0];
    if (sub[16]) v_cal = 14'd0;                         // in < BP
    else if (sub[15:14] != 2'b00) v_cal = 14'd16383;    // > 16383
end

reg [13:0] v_r;
always @(posedge clk) begin
    if (~rst_n) begin
        v_r <= 0;
    end else begin  //every cycle update
        v_r <= v_cal;
    end
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// LUT

wire [7:0] lut_idx = v_r[13:6];
wire [7:0] lut0 = lut[lut_idx*8 +: 8];          // LUT[idx]
wire [7:0] lut1 = lut[(lut_idx+1)*8 +: 8];      // LUT[idx+1]

reg [7:0] l0_r;
reg [7:0] diff_r;
reg [5:0] frac_r;
always @(posedge clk) begin
    if (~rst_n) begin
        l0_r <= 0;
        diff_r <= 0;
        frac_r <= 0;
    end else begin //every cycle update
        l0_r <= lut0;
        diff_r <= lut1 - lut0;
        frac_r <= v_r[5:0];
    end
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// CAL : out = LUT[idx] + ((diff * frac) >> 6)

wire [13:0] prod = diff_r * frac_r;

reg [7:0] out_r;
always @(posedge clk) begin
    if (~rst_n) begin
        out_r <= 0;
    end else begin //every cycle update
        out_r <= l0_r + prod[13:6];
    end
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// memory port

wire [5:0] src_region = R_SRC + ch;
wire [5:0] dst_region = R_DST + ch;

assign mem_wen = ~(write_stage);
assign mem_addr = (write_stage) ? {dst_region, wr_idx} : {src_region, rd_idx};
assign mem_wdata = {8'd0, out_r};

assign done = (state == DONE);
///////////////////////////////////////////////////

endmodule
