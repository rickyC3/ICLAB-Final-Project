//==================================================================================================
//  File        : TONEMAP.v
//  Description : asinh 
//                  v = clip(in - BP[c], 0, 16383)
//                  idx = v >> 6, frac = v & 63
//                  out = LUT[idx] + (((LUT[idx+1] - LUT[idx]) * frac) >> 6) 
//  Date        : 2026/12/10
//
//==================================================================================================

module TONEMAP #(
    parameter IMG_W = 1024,
    parameter IMG_H = 1024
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

localparam IDLE  = 3'd0,
           READ  = 3'd1,
           LOAD  = 3'd2,
           LUT   = 3'd3,
           CAL   = 3'd4,
           WRITE = 3'd5,
           DONE  = 3'd6;

localparam R_SRC = 6'd8;    // WB_R, WB_G, WB_B = 8, 9, 10
localparam R_DST = 6'd11;   // OUT_R, OUT_G, OUT_B = 11, 12, 13
localparam LAST_IDX = IMG_W * IMG_H - 1;

reg [2:0] state, state_n;
reg [19:0] idx;     // pixel index
reg [1:0] ch;       // 0: R, 1: G, 2: B

wire last_pix = (idx == LAST_IDX);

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
        IDLE: if (start) state_n = READ;
        READ: state_n = LOAD;
        LOAD: state_n = LUT;
        LUT: state_n = CAL;
        CAL: state_n = WRITE;
        WRITE: begin
            if (last_pix && (ch == 2)) state_n = DONE;
            else state_n = READ;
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
        idx <= 0;
        ch <= 0;
    end else if ((state == IDLE) && start) begin
        idx <= 0;
        ch <= 0;
    end else if (state == WRITE) begin
        if (last_pix) begin
            idx <= 0;
            ch <= ch + 1;
        end else begin
            idx <= idx + 1;
        end
    end
end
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
    end else if (state == LOAD) begin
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
    end else if (state == LUT) begin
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
    end else if (state == CAL) begin
        out_r <= l0_r + prod[13:6];
    end
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// memory port

wire [5:0] src_region = R_SRC + ch;
wire [5:0] dst_region = R_DST + ch;

assign mem_wen = ~(state == WRITE);
assign mem_addr = (state == WRITE) ? {dst_region, idx} : {src_region, idx};
assign mem_wdata = {8'd0, out_r};

assign done = (state == DONE);
///////////////////////////////////////////////////

endmodule
