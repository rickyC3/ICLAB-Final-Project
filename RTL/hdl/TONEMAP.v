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

    input [15:0] bp_r, bp_g, bp_b,
    input [257*8-1:0] lut
);

//localparam IDLE  = 3'd0,
//           READ  = 3'd1,
//           LOAD  = 3'd2,
//           LUT   = 3'd3,
//           CAL   = 3'd4,
//           WRITE = 3'd5,
//           DONE  = 3'd6;
localparam IDLE = 2'd0,
           BUSY = 2'd1,
           DONE = 2'd2;


localparam LAST_IDX = IMG_W * IMG_H - 1;

reg [1:0] state, state_n;
reg [19:0] rd_idx, wr_idx;     // read and write pixel index
reg [1:0] ch;       // 0: R, 1: G, 2: B
reg [2:0] cnt;
//R R R R W W W W 4pixel 4cycle/pixel
//cnt k read pixel k
//cnt k+1 LOAD
//cnt k+2 LUT
//cnt k+3 CAL
//cnt k+4 WRITE

wire wr_last_pix = (wr_idx == LAST_IDX);
wire write_stage = (state == BUSY) && cnt[2]; //cnt = 4
wire read_stage = ~cnt[2]; //cnt = 0~3 -> read stage
//last idx is 1024^2 - 1 -> read at cnt = 3 -> write at cnt = 7;
wire ch_end = (cnt == 3'd7) && wr_last_pix; //change color
wire all_end = ch_end && (ch == 2'd2);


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
        //IDLE: if (start) state_n = READ;
        //READ: state_n = LOAD;
        //LOAD: state_n = LUT;
        //LUT: state_n = CAL;
        //CAL: state_n = WRITE;
        //WRITE: begin
        //    if (last_pix && (ch == 2)) state_n = DONE;
        //    else state_n = READ;
        //end
        //DONE: state_n = IDLE;
        IDLE: if (start) state_n = BUSY;
        BUSY: if (all_end) state_n = DONE;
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
    end else if (state == BUSY) begin
        cnt <= cnt + 1;
    end else begin
        cnt <= 0;
    end
end

always @(posedge clk) begin
    if (~rst_n) begin
        rd_idx <= 0;
    end else if (state != BUSY) begin
        rd_idx <= 0;
    end else if (read_stage) begin
        rd_idx <= (rd_idx == LAST_IDX) ? 20'd0 : rd_idx + 1;
    end
end

always @(posedge clk) begin
    if (~rst_n) begin
        wr_idx <= 0;
    end else if (state != BUSY) begin
        wr_idx <= 0;
    end else if (write_stage) begin
        wr_idx <= (wr_idx == LAST_IDX) ? 20'd0 : wr_idx + 1;
    end
end

always @(posedge clk) begin
    if (~rst_n) begin
        ch <= 0;
    end else if (state != BUSY) begin
        ch <= 0;
    end else if (ch_end) begin
        ch <= ch + 1;
    end
end

//always @(posedge clk) begin
//    if (~rst_n) begin
//        idx <= 0;
//        ch <= 0;
//    end else if ((state == IDLE) && start) begin
//        idx <= 0;
//        ch <= 0;
//    end else if (state == WRITE) begin
//        if (last_pix) begin
//            idx <= 0;
//            ch <= ch + 1;
//        end else begin
//            idx <= idx + 1;
//        end
//    end
//end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// LOAD : v = clip(in - BP, 0, 16383)

reg [15:0] bp_sel;
always @(*) begin
    bp_sel = bp_r;
    case (ch)
        2'd0: bp_sel = bp_r;
        2'd1: bp_sel = bp_g;
        2'd2: bp_sel = bp_b;
        default: bp_sel = bp_r;
    endcase
end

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
