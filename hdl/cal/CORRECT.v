//==================================================================================================
//  Description: CORRECT light
//  Date: 2026/12/09
//
//  cal = sat16((max(light − mdark, 0) × gain + 2^13) >> 14) gain Q2.14
//  1pixel(light, mdark, gain) per cycle
//  out_ready = 0 pipeline stall (in_ready->0)
//  out_addr = {R_CAL, pixel index}
//
//  two stage pipeline: in -> sub darks -> reg -> times gains -> reg -> out
//==================================================================================================

module CORRECT #(
    parameter IMG_W = 1024,
    parameter IMG_H = 1024,
    parameter R_CAL = 3
)(
    input clk,
    input rst_n,

    input in_valid,
    output in_ready,
    input [15:0] in_light, in_dark, in_gain,

    output reg out_valid,
    input out_ready,
    output [25:0] out_addr,
    output reg [15:0] out_data
);

localparam PIX_NUM = IMG_W * IMG_H;
localparam [5:0] RG_CAL = R_CAL;

//stage 1
reg s1_valid;
reg [15:0] sub_reg, gain_reg;
reg [19:0] out_cnt; //output pixel cnt

wire stall = out_valid & ~out_ready;  //output not handshake wait
wire out_accept = out_valid & out_ready;
wire [15:0] sub_q = (in_light > in_dark) ? (in_light - in_dark) : 0;  //<0 -> 0
wire [31:0] prod = sub_reg * gain_reg;       //16b x Q2.14
wire [32:0] prod_round = prod + 33'd8192;    //+2^13 quantize
wire [15:0] cal_q = (|prod_round[32:30]) ? 16'hffff : prod_round[29:14];   //>>14, sat16

assign in_ready = ~stall;
assign out_addr = {RG_CAL, out_cnt};

//stage 1 -dark
always @(posedge clk) begin
    if (!rst_n) begin
        s1_valid <= 0;
        sub_reg <= 0;
        gain_reg <= 0;
    end else if (!stall) begin
        s1_valid <= in_valid;
        sub_reg <= sub_q;
        gain_reg <= in_gain;
    end
end
//stage 2 *gain
always @(posedge clk) begin
    if (!rst_n) begin
        out_valid <= 0;
        out_data <= 0;
    end else if (!stall) begin
        out_valid <= s1_valid;
        out_data <= cal_q;
    end
end
//out cnt
always @(posedge clk) begin
    if (!rst_n) begin
        out_cnt <= 0;
    end else if (out_accept) begin
        out_cnt <= (out_cnt == PIX_NUM - 1) ? 0 : (out_cnt + 1);
    end else begin
        out_cnt <= out_cnt;
    end
end

endmodule
