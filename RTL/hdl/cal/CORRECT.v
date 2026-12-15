//==================================================================================================
//  Description: CORRECT light
//  Date: 2026/12/09
//
//  cal = sat16((max(light − mdark, 0) × gain + 2^13) >> 14) gain Q2.14
//
//      read LIGHT, MDARK, GAIN -> compute -> write CAL
//      border: also write DPC
//==================================================================================================

module CORRECT #(
    parameter IMG_W = 1024,
    parameter IMG_H = 1024,
    //read regions
    parameter R_LIGHT = 0,
    parameter R_MDARK = 1,
    parameter R_GAIN = 2,
    //write regions
    parameter R_CAL = 3,
    parameter R_DPC = 4,
    parameter BORDER = 2
)(
    input clk,
    input rst_n,

    input start,
    output busy,       //from the cycle after start to done
    output reg done,

    output reg mem_wen,
    output reg [25:0] mem_addr,  //{region[25:20], pixel index[19:0]}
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
//change 32b int to 6b
localparam [5:0] RG_LIGHT = R_LIGHT, RG_MDARK = R_MDARK, RG_GAIN = R_GAIN, RG_CAL = R_CAL, RG_DPC = R_DPC;
//FSM
localparam IDLE = 3'd0, RD = 3'd1, DRAIN1 = 3'd2, DRAIN2 = 3'd3, CALC = 3'd4, WR = 3'd5, WR2 = 3'd6, DONE = 3'd7;

reg [2:0] state, next_state;

reg [19:0] pix_cnt;     //current pixel number
reg [1:0] item_cnt;     //0 light, 1 mdark, 2 gain

//read pipeline: read at t -> mem_rdata at t+1 -> data_reg, stored at t+2
reg rd_v1;
reg [1:0] rd_item1;
reg proc_en;
reg [1:0] proc_item;
reg [15:0] data_reg;

reg [15:0] light_reg, dark_reg, gain_reg, cal_reg;

wire [19:0] row = pix_cnt >> LOG_W;
wire [19:0] col = pix_cnt & (IMG_W - 1);
wire border = (row < BORDER) || (row >= IMG_H - BORDER) ||
              (col < BORDER) || (col >= IMG_W - BORDER);

wire start_accept = start & (state == IDLE);   //start only accepted in IDLE
wire last_pix = (pix_cnt == PIX_NUM - 1);
wire pix_end = ((state == WR) && !border) || (state == WR2);

wire [15:0] sub = (light_reg > dark_reg) ? (light_reg - dark_reg) : 0;  //<0 -> 0
wire [31:0] prod = sub * gain_reg;           //16b x Q2.14
wire [32:0] prod_round = prod + 33'd8192;    //+2^13 rounding
wire [15:0] cal_q = (|prod_round[32:30]) ? 16'hffff : prod_round[29:14];   //>>14, sat16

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
        RD: begin     //read light, mdark, gain
            case (item_cnt)
                2'd0: mem_addr = {RG_LIGHT, pix_cnt};
                2'd1: mem_addr = {RG_MDARK, pix_cnt};
                default: mem_addr = {RG_GAIN, pix_cnt};
            endcase
            next_state = (item_cnt == 2'd2) ? DRAIN1 : RD;
        end
        DRAIN1: begin   //gain on mem_rdata
            next_state = DRAIN2;
        end
        DRAIN2: begin   //gain stored this cycle
            next_state = CALC;
        end
        CALC: begin     //cal_reg <= cal_q
            next_state = WR;
        end
        WR: begin       //write CAL
            mem_wen = 0;
            mem_addr = {RG_CAL, pix_cnt};
            mem_wdata = cal_reg;
            if (border) begin
                next_state = WR2;
            end else begin
                next_state = (last_pix) ? DONE : RD;
            end
        end
        WR2: begin      //border: write DPC
            mem_wen = 0;
            mem_addr = {RG_DPC, pix_cnt};
            mem_wdata = cal_reg;
            next_state = (last_pix) ? DONE : RD;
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
        item_cnt <= (item_cnt == 2'd2) ? 0 : (item_cnt + 1);
    end else begin
        item_cnt <= item_cnt;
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
//store light, mdark, gain
always @(posedge clk) begin
    if (!rst_n) begin
        light_reg <= 0;
        dark_reg <= 0;
        gain_reg <= 0;
    end else if (proc_en) begin
        case (proc_item)
            2'd0: light_reg <= data_reg;
            2'd1: dark_reg <= data_reg;
            default: gain_reg <= data_reg;
        endcase
    end
end
//cal
always @(posedge clk) begin
    if (!rst_n) begin
        cal_reg <= 0;
    end else if (state == CALC) begin
        cal_reg <= cal_q;
    end
end

endmodule
