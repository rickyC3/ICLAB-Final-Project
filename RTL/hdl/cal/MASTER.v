//==================================================================================================
//  Description: MASTER bias dark flat gain
//  Date: 2026/12/09
//
//  common memory interface: single port SRAM, module issues every read / write itself
//      mem_wen = 0 write, 1 read ; mem_rdata valid 1 cycle after read
//      mem_addr = {region[25:20], pixel index[19:0]}
//
//  flow (one pass = scan whole image once), per pixel:
//  PS_BIAS  : read BIAS_0..N-1                 -> median           -> write MBIAS
//  PS_DARK  : read DARK_0..N-1                 -> median           -> write MDARK
//  PS_SUM   : read MBIAS, FLAT_0..N-1          -> fc = max(flat - mbias, 0), N x RGB summation
//  DIVC     : inv[j][c] = 2^30 // max(sum >> sh_c, 1)  (3N divisions)
//  PS_MF    : read MBIAS, FLAT_0..N-1          -> nf = sat16((fc x inv + 2^15) >> 16)
//                                              -> mf = median(nf), RGB summation -> write MFLAT_RAW
//  DIVC     : inv2[c] = 2^28 // max(sum2 >> sh_c, 1)  (3 divisions)
//  PS_GAIN  : read MFLAT_RAW -> fhat = sat16((mf x inv2 + 2^13) >> 14)
//                            -> gain = sat16((2^28 + fhat/2) // fhat)  (fhat = 0 -> 65535)
//                            -> write GAIN, write FHAT
//
//  median: odd number take mid point, even number take (a + b) >> 1
//
//  Disclosure of External Materials and AI Use:
//      - Rearrange the code order by AI tool (avoid LEC takes too long time),
//        reviewed, commented and verified by the author
//==================================================================================================

module MASTER #(
    parameter IMG_W = 1024,
    parameter IMG_H = 1024,
    parameter N_CAL = 5,
    //read regions
    parameter R_BIAS0 = 32, //BIAS_j = R_BIAS0 + j
    parameter R_DARK0 = 42, //DARK_j = R_DARK0 + j
    parameter R_FLAT0 = 52, //FLAT_j = R_FLAT0 + j
    //write regions
    parameter R_MBIAS = 14,
    parameter R_MDARK = 1,
    parameter R_MF = 15,    //MFLAT_RAW
    parameter R_GAIN = 2,
    parameter R_FHAT = 16
)(
    input clk,
    input rst_n,

    input start,               
    output busy,               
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
//shifting when compute avg.
localparam SH_RB = clog2(PIX_NUM) - 2;   //R、B PIX_NUM/4 pixels
localparam SH_G = clog2(PIX_NUM) - 1;    //G PIX_NUM/2 pixels
localparam ACC_NUM = 3 * N_CAL;          //# of accumulators: 3 colors * N_CAL frames
//region number 32b int to 6b
localparam [5:0] RG_BIAS0 = R_BIAS0, RG_DARK0 = R_DARK0, RG_FLAT0 = R_FLAT0;
localparam [5:0] RG_MBIAS = R_MBIAS, RG_MDARK = R_MDARK, RG_MF = R_MF, RG_GAIN = R_GAIN, RG_FHAT = R_FHAT;
//median
localparam MED_ODD = N_CAL % 2, MED_H = N_CAL / 2;
//pass
localparam PS_BIAS = 3'd0, PS_DARK = 3'd1, PS_SUM = 3'd2, PS_MF = 3'd3, PS_GAIN = 3'd4;
//FSM
localparam IDLE = 4'd0, RD = 4'd1, DRAIN1 = 4'd2, DRAIN2 = 4'd3, CALC = 4'd4, DIV_GO = 4'd5,
           DIV_WAIT = 4'd6, WR = 4'd7, DIVC_GO = 4'd8, DIVC_WAIT = 4'd9, DONE = 4'd10;

reg [3:0] state, next_state;
reg [2:0] pass;

reg [19:0] pix_cnt;     //current pixel number
reg [3:0] item_cnt;     //which read of this pixel
reg wr_cnt;             //which write of this pixel
reg [4:0] div_idx;      //DIVC index: PS_SUM 0~3N-1 (frame*3 + color), PS_MF 0~2 (color)
reg [1:0] div_c;        //div_idx color 012 RGB

//read pipeline: read at t -> mem_rdata at t+1 -> data_reg, processed at t+2
reg rd_v1;              //mem_rdata valid this cycle
reg [3:0] rd_item1;
reg proc_en;            //data_reg valid this cycle
reg [3:0] proc_item;
reg [15:0] data_reg;

reg [15:0] mbias_reg, mf_reg, fhat_reg, gain_reg;
reg [15:0] val_arr [0:N_CAL-1];   //median input: raw bias/dark, or nf in PS_MF

//acc: PS_SUM stores sum, then inv, acc2 store mf's sum and inv2
reg [34:0] acc_arr [0:ACC_NUM-1];
reg [34:0] acc2_arr [0:2];

//R=0 G=1 B=2 RGGB
wire row_odd, col_odd;
wire [1:0] color;
wire [3:0] flat_idx;

//read / write
reg [3:0] last_item;
reg last_wr;
reg [25:0] rd_addr, wr_addr;
reg [15:0] wr_data;

//median
reg [15:0] med_v [0:N_CAL-1];
reg [3:0] med_rank [0:N_CAL-1];
reg [15:0] med_lo, med_hi;
wire [16:0] med_sum;
wire [15:0] med;

//computing
wire [15:0] fc;
reg [15:0] mul_a;
reg [30:0] mul_b;
wire [46:0] mul_p;
wire [47:0] rnd16, rnd14;
wire [15:0] nf_q, q14_q;

//divider
wire div_start;
wire div_done;
reg [30:0] div_dividend;
reg [15:0] div_divisor;
wire [30:0] div_quotient;
wire [34:0] div_acc;
wire [34:0] div_m_tmp;
wire [15:0] div_m;
//low 16b short mode;
wire div_short;
wire gain_sat;

wire start_accept = start & (state == IDLE);   //only accepted in IDLE
wire last_pix = (pix_cnt == PIX_NUM - 1);
//pixel finished: PS_SUM after last data processed, others after last write
wire pix_end = ((state == DRAIN2) && (pass == PS_SUM)) || ((state == WR) && (wr_cnt == last_wr));
wire pass_end = pix_end & last_pix;
wire divc_end = (state == DIVC_WAIT) && div_done &&
                (((pass == PS_SUM) && (div_idx == ACC_NUM - 1)) || ((pass == PS_MF) && (div_idx == 5'd2)));
integer i, j;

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
        RD: begin       //one read per cycle
            mem_addr = rd_addr;
            next_state = (item_cnt == last_item) ? DRAIN1 : RD;
        end
        DRAIN1: begin   //wait last read data
            next_state = DRAIN2;
        end
        DRAIN2: begin   //wait last read data processed
            if (pass == PS_SUM) begin
                next_state = (!last_pix) ? RD : DIVC_GO;
            end else begin
                next_state = (pass == PS_GAIN) ? CALC : WR;
            end
        end
        CALC: begin     //PS_GAIN: fhat
            next_state = DIV_GO;
        end
        DIV_GO: begin   //div start compute gain
            //GAIN saturation = (fhat <= 1096) -> quotient > 16b -> 65535
            next_state = (gain_sat) ? WR : DIV_WAIT;
        end
        DIV_WAIT: begin
            next_state = (div_done) ? WR : DIV_WAIT;
        end
        WR: begin       //one write per cycle
            mem_wen = 0;
            mem_addr = wr_addr;
            mem_wdata = wr_data;
            if (wr_cnt != last_wr) begin
                next_state = WR;
            end else if (!last_pix) begin
                next_state = RD;
            end else begin
                case (pass)
                    PS_MF: next_state = DIVC_GO;
                    PS_GAIN: next_state = DONE;
                    default: next_state = RD;      //BIAS -> DARK -> SUM
                endcase
            end
        end
        DIVC_GO: begin  //compute inverse
            next_state = DIVC_WAIT;
        end
        DIVC_WAIT: begin
            if (div_done) begin
                next_state = (divc_end) ? RD : DIVC_GO;
            end else begin
                next_state = DIVC_WAIT;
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

assign busy = (state != IDLE) ? 1 : 0;

//pass
always @(posedge clk) begin
    if (!rst_n) begin
        pass <= PS_BIAS;
    end else if (start_accept) begin
        pass <= PS_BIAS;
    end else if (pass_end && ((pass == PS_BIAS) || (pass == PS_DARK))) begin
        pass <= pass + 1;   //BIAS -> DARK -> SUM
    end else if (divc_end) begin
        pass <= pass + 1;   //SUM -> MF -> GAIN
    end else begin
        pass <= pass;
    end
end

//each pass: what to read / write
always @(*) begin
    rd_addr = 0;
    last_item = 0;
    wr_addr = 0;
    wr_data = 0;
    last_wr = 0;
    case (pass)
        PS_BIAS: begin
            rd_addr = {RG_BIAS0 + item_cnt, pix_cnt};
            last_item = N_CAL - 1;
            wr_addr = {RG_MBIAS, pix_cnt};
            wr_data = med;
        end
        PS_DARK: begin
            rd_addr = {RG_DARK0 + item_cnt, pix_cnt};
            last_item = N_CAL - 1;
            wr_addr = {RG_MDARK, pix_cnt};
            wr_data = med;
        end
        PS_SUM, PS_MF: begin  //item 0: mbias, item 1~N: flat 0~N-1
            rd_addr = (item_cnt == 0) ? {RG_MBIAS, pix_cnt} : {RG_FLAT0 + item_cnt - 4'd1, pix_cnt};
            last_item = N_CAL;
            wr_addr = {RG_MF, pix_cnt};
            wr_data = med;
        end
        default: begin        //PS_GAIN: write gain then fhat
            rd_addr = {RG_MF, pix_cnt};
            last_item = 0;
            wr_addr = (wr_cnt) ? {RG_FHAT, pix_cnt} : {RG_GAIN, pix_cnt};
            wr_data = (wr_cnt) ? fhat_reg : gain_reg;
            last_wr = 1;
        end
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
        wr_cnt <= (wr_cnt == last_wr) ? 0 : (wr_cnt + 1);
    end else begin
        wr_cnt <= wr_cnt;
    end
end
//div cnt
always @(posedge clk) begin
    if (!rst_n) begin
        div_idx <= 0;
        div_c <= 0;
    end else if (start_accept) begin
        div_idx <= 0;
        div_c <= 0;
    end else if (divc_end) begin
        div_idx <= 0;
        div_c <= 0;
    end else if ((state == DIVC_WAIT) && div_done) begin
        div_idx <= div_idx + 1;
        div_c <= (div_c == 2'd2) ? 0 : (div_c + 1);   //count 012 RGB
    end else begin
        div_idx <= div_idx;
        div_c <= div_c;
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

//color
assign row_odd = pix_cnt[LOG_W];
assign col_odd = pix_cnt[0];
assign color = (!row_odd && !col_odd) ? 2'd0 : (row_odd && col_odd) ? 2'd2 : 2'd1;
assign flat_idx = proc_item - 4'd1;   //PS_SUM, PS_MF: item 1~N -> flat 0~N-1

//median: ranking
always @(*) begin
    for (i = 0; i < N_CAL; i = i + 1) begin
        med_v[i] = val_arr[i];
    end
    for (i = 0; i < N_CAL; i = i + 1) begin //compute ranking
        med_rank[i] = 0;
        for (j = 0; j < N_CAL; j = j + 1) begin
            if ((med_v[j] < med_v[i]) || ((med_v[j] == med_v[i]) && (j < i))) begin
                med_rank[i] = med_rank[i] + 1;
            end
        end
    end
    med_lo = 0;
    med_hi = 0;
    for (i = 0; i < N_CAL; i = i + 1) begin
        if (med_rank[i] == MED_H - 1 + MED_ODD) med_lo = med_v[i];
        if (med_rank[i] == MED_H) med_hi = med_v[i];
    end
end
assign med_sum = med_lo + med_hi;
assign med = (MED_ODD) ? med_hi : med_sum[16:1];   //odd hi=lo / even take lo+hi/2

//flat - bias
assign fc = (data_reg > mbias_reg) ? (data_reg - mbias_reg) : 0; // <0 -> 0

always @(*) begin
    if (pass == PS_MF) begin        //fc*inv[j][c] normalize
        mul_a = fc;
        mul_b = acc_arr[flat_idx * 3 + color][30:0];
    end else begin                  //mf*inv2[c] -> fhat
        mul_a = mf_reg;
        mul_b = acc2_arr[color][30:0];
    end
end
assign mul_p = mul_a * mul_b;
assign rnd16 = mul_p + 48'd32768;  //+2^15 for rounding
assign rnd14 = mul_p + 48'd8192;   //+2^13 for rounding
//any 1 above the 16 result bits -> saturate to 65535, else take >> result
assign nf_q = (|rnd16[47:32]) ? 16'hffff : rnd16[31:16];    //>>16, sat16
assign q14_q = (|rnd14[47:30]) ? 16'hffff : rnd14[29:14];   //>>14, sat16

//median input: raw bias/dark, or nf
always @(posedge clk) begin
    if (!rst_n) begin
        for (i = 0; i < N_CAL; i = i + 1) val_arr[i] <= 0;
    end else if (proc_en && ((pass == PS_BIAS) || (pass == PS_DARK))) begin
        val_arr[proc_item] <= data_reg;
    end else if (proc_en && (pass == PS_MF) && (proc_item != 0)) begin
        val_arr[flat_idx] <= nf_q;
    end
end
//mbias: item 0 of PS_SUM, PS_MF
always @(posedge clk) begin
    if (!rst_n) begin
        mbias_reg <= 0;
    end else if (proc_en && ((pass == PS_SUM) || (pass == PS_MF)) && (proc_item == 0)) begin
        mbias_reg <= data_reg;
    end
end
//mf: PS_GAIN read
always @(posedge clk) begin
    if (!rst_n) begin
        mf_reg <= 0;
    end else if (proc_en && (pass == PS_GAIN)) begin
        mf_reg <= data_reg;
    end
end

//accumulator: PS_SUM add fc, then replace sum with 2^30/avg
always @(posedge clk) begin
    if (!rst_n) begin
        for (i = 0; i < ACC_NUM; i = i + 1) acc_arr[i] <= 0;
    end else if (start_accept) begin
        for (i = 0; i < ACC_NUM; i = i + 1) acc_arr[i] <= 0;
    end else if (proc_en && (pass == PS_SUM) && (proc_item != 0)) begin
        acc_arr[flat_idx * 3 + color] <= acc_arr[flat_idx * 3 + color] + fc;
    end else if ((state == DIVC_WAIT) && div_done && (pass == PS_SUM)) begin
        acc_arr[div_idx] <= {4'd0, div_quotient};
    end
end
//accumulator: PS_MF add mf per color, then store inv2
always @(posedge clk) begin
    if (!rst_n) begin
        for (i = 0; i < 3; i = i + 1) acc2_arr[i] <= 0;
    end else if (start_accept) begin
        for (i = 0; i < 3; i = i + 1) acc2_arr[i] <= 0;
    end else if ((state == WR) && (pass == PS_MF)) begin
        acc2_arr[color] <= acc2_arr[color] + med;
    end else if ((state == DIVC_WAIT) && div_done && (pass == PS_MF)) begin
        acc2_arr[div_idx] <= {4'd0, div_quotient};
    end
end

//multi-cycle divider
//GAIN saturation = (fhat <= 1096) -> quotient > 16b -> 65535
assign gain_sat = (fhat_reg <= 16'd4096);
assign div_start = (((state == DIV_GO) && !gain_sat) || (state == DIVC_GO)) ? 1 : 0;
assign div_short = (state == DIV_GO);

DIV u_div(
    .clk(clk),
    .rst_n(rst_n),
    .start(div_start),
    .done(div_done),
    .dividend(div_dividend),
    .divisor(div_divisor),
    .quotient(div_quotient),
    .short(div_short)
);

//div input
//choose single flat color sum or main flat color sum
assign div_acc = (pass == PS_SUM) ? acc_arr[div_idx] : acc2_arr[div_idx];
assign div_m_tmp = (div_c == 2'd1) ? (div_acc >> SH_G) : (div_acc >> SH_RB);   //avg.
//cannot divide by 0
assign div_m = (div_m_tmp == 0) ? 16'd1 : div_m_tmp[15:0];  //max(m, 1)
//keep fraction bits
always @(*) begin
    if ((state == DIVC_GO) && (pass == PS_SUM)) begin
        div_dividend = 31'h4000_0000;   //2^30 inv = (1 << 30) single frame flat
        div_divisor = div_m;
    end else if (state == DIVC_GO) begin
        div_dividend = 31'h1000_0000;   //2^28 inv2 = (1 << 28) main flat
        div_divisor = div_m;
    end else begin
        //gain = (1 / (fhat / 2^14)) × 2^14 = 2^28 / fhat
        div_dividend = 31'h1000_0000 + fhat_reg[15:1];  //2^28 + fhat/2
        div_divisor = fhat_reg;  //fhat = 0 quotient all 1 -> 65535 (/0 = max)
    end
end

//fhat

always @(posedge clk) begin
    if (!rst_n) begin
        fhat_reg <= 0;
    end else if (state == CALC) begin
        fhat_reg <= q14_q;
    end
end
//gain
always @(posedge clk) begin
    if (!rst_n) begin
        gain_reg <= 0;
    end else if ((state == DIV_GO) && gain_sat) begin
        gain_reg <= 16'd65535;
    end else if ((state == DIV_WAIT) && div_done) begin
        //gain_reg <= (|div_quotient[30:16]) ? 16'hffff : div_quotient[15:0];   //sat16
        gain_reg <= div_quotient[15:0];
    end
end

endmodule
