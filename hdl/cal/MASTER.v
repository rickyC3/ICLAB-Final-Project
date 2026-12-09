//==================================================================================================
//  Description: MASTER bias dark flat gain
//  Date: 2026/12/08
//
//  input same location
//  flow
//  pass 0 1 2 3 4 (PS_...)
//  PS_BIAS     -> input bias and output median bias
//  PS_DARK     -> input dart and output median dark
//  PS_SUM      -> input flat and median bias and do summation
//  DIVC state  -> each frame RGB inverse
//  PS_MF       -> input flat and median bias, MUL inv, output main flat(already - bias)
//  DIVC state  -> main flat inverse inv2
//  PS_GAIN     -> input main flat and output gain, fhat
//  FIN state   -> DONE state
//
//  out_addr = {region number, pixel index}
//  memory region number: MBIAS 14、MDARK 1、MFLAT_RAW 15、GAIN 2、FHAT 16
//  median：odd number take mid point, even number take (a + b) >> 1
//  in_pix jth frame in [16j+15:16j]
//
//  Disclosure of External Materials and AI Use:
//      - Use AI tool (Claude) to rearrange the coding order (preventing LEC take too long time)
//==================================================================================================

module MASTER #(
    parameter IMG_W = 1024,
    parameter IMG_H = 1024,
    //# of flat bias dark 
    parameter N_CAL = 5,
    //write back to main memory region number
    parameter R_MBIAS = 14,
    parameter R_MDARK = 1,
    parameter R_MF = 15,
    parameter R_GAIN = 2,
    parameter R_FHAT = 16
)(
    input clk,
    input rst_n,

    input start,
    output busy,
    output reg done,
    output reg [2:0] pass, //which round BIAS or DARK or FLAT..

    input in_valid,
    output reg in_ready,
    input [16*N_CAL-1:0] in_pix,
    input [15:0] in_aux,

    output reg out_valid,
    input out_ready,
    output reg [25:0] out_addr,  //{region[25:20], pixel_index[19:0]}
    output reg [15:0] out_data,  
    output reg [25:0] out_fhat_addr,  //main flat (not used just verify)
    output reg [15:0] out_fhat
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

localparam PIX_NUM = IMG_W * IMG_H;  //1024^2
localparam LOG_W = clog2(IMG_W);
//shifting when compute avg.
localparam SH_RB = clog2(PIX_NUM) - 2; //R、B PIX_NUM/4 pixels 2^18
localparam SH_G = clog2(PIX_NUM) - 1;  //G PIX_NUM/2 pixels 2^19
localparam ACC_NUM = 3 * N_CAL;  //# of accumulater 3 color*5 frame
//region number 32b int to 6b
localparam [5:0] RG_MBIAS = R_MBIAS, RG_MDARK = R_MDARK, RG_MF = R_MF, RG_GAIN = R_GAIN, RG_FHAT = R_FHAT;
//median
localparam MED_ODD = N_CAL % 2, MED_H = N_CAL / 2;
//pass (round) 
localparam PS_BIAS = 3'd0, PS_DARK = 3'd1, PS_SUM = 3'd2, PS_MF = 3'd3, PS_GAIN = 3'd4;
//FSM 
localparam IDLE = 4'd0, RUN = 4'd1, MUL = 4'd2, MED = 4'd3, FHAT = 4'd4, DIV_GO = 4'd5,
           DIV_WAIT = 4'd6, OUT = 4'd7, DIVC_GO = 4'd8, DIVC_WAIT = 4'd9, FIN = 4'd10, DONE = 4'd11;

reg [3:0] state, next_state;

reg [19:0] pix_cnt;     //current pixel number
reg [3:0] mul_cnt;      //PS_MF normalize MUL which frame
reg [4:0] div_idx;      //DIV PS_SUM 0~3N-1(mul_cnt×3 + color -> inverse)
reg [1:0] div_c;        //div_idx color 012 RGB

reg [16*N_CAL-1:0] flat_reg;
reg [15:0] mbias_reg, mf_reg, fhat_reg, gain_reg;
reg [15:0] nf_arr [0:N_CAL-1];

//acc: PS_SUM stores sum, then inv, acc2 store mf's sum and inv2
reg [34:0] acc_arr [0:ACC_NUM-1];
reg [34:0] acc2_arr [0:2];

//R=0 G=1 B=2 RGGB
wire row_odd, col_odd;
wire [1:0] color;

//median
reg [16*N_CAL-1:0] med_vec;
reg [15:0] med_v [0:N_CAL-1];
reg [3:0] med_rank [0:N_CAL-1];
reg [15:0] med_lo, med_hi;
wire [16:0] med_sum;
wire [15:0] med;

//computing
reg [15:0] fc_arr [0:N_CAL-1];
wire [15:0] flat_sel;
wire [15:0] fc_mul;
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

wire start_accept = start & (state == IDLE);//one cycle start
wire in_accept = in_valid & in_ready;
wire out_free = ~out_valid | out_ready;     //output reg is free
wire last_pix = (pix_cnt == PIX_NUM - 1);   //last pixel
wire med_pass = (pass == PS_BIAS) || (pass == PS_DARK); //output median in these states
//out -> output reg
wire out_load = ((state == RUN) && in_accept && med_pass) || ((state == OUT) && out_free);
//last div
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
    in_ready = 0;
    done = 0;
    case (state)
        IDLE: begin
            next_state = (start_accept) ? RUN : IDLE;
        end
        RUN: begin  //BIAS, DARK, SUM, MF
            case (pass)
                PS_BIAS, PS_DARK: begin //out is free -> can input
                    in_ready = out_free;
                    next_state = RUN;
                end
                PS_SUM: begin   //get input till last pixel -> compute sum
                    in_ready = 1;
                    next_state = (in_accept && last_pix) ? DIVC_GO : RUN;
                end
                PS_MF: begin    //do MUL
                    in_ready = 1;
                    next_state = (in_accept) ? MUL : RUN;
                end
                default: begin  //PS_GAIN
                    in_ready = 1;
                    next_state = (in_accept) ? FHAT : RUN;
                end
            endcase
        end
        MUL: begin
            next_state = (mul_cnt == N_CAL - 1) ? MED : MUL; //finish N frame
        end
        MED: begin
            next_state = OUT;   //get nf median and out
        end
        FHAT: begin
            next_state = DIV_GO;  //compute fhat
        end
        DIV_GO: begin
            next_state = DIV_WAIT;  //div start compute gain
        end
        DIV_WAIT: begin
            next_state = (div_done) ? OUT : DIV_WAIT;
        end
        OUT: begin //wait output reg free
            if (out_free) begin
                if (!last_pix) begin
                    next_state = RUN;
                end else begin
                    next_state = (pass == PS_MF) ? DIVC_GO : FIN;
                end
            end else begin
                next_state = OUT;
            end
        end
        DIVC_GO: begin  //compute inverse 1/RGB
            next_state = DIVC_WAIT;
        end
        DIVC_WAIT: begin
            if (div_done) begin
                next_state = (divc_end) ? RUN : DIVC_GO;
            end else begin
                next_state = DIVC_WAIT;
            end
        end
        FIN: begin  //wait last output valid
            next_state = (out_valid) ? FIN : DONE;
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
assign div_start = ((state == DIV_GO) || (state == DIVC_GO)) ? 1 : 0;

//pass
always @(posedge clk) begin
    if (!rst_n || start_accept) begin
        pass <= PS_BIAS;
    end else if ((state == RUN) && in_accept && last_pix && med_pass) begin
        pass <= pass + 1;   //BIAS -> DARK -> SUM
    end else if (divc_end) begin
        pass <= pass + 1;   //SUM -> MF -> GAIN
    end else begin
        pass <= pass;
    end
end

//pixel cnt: BIAS, DARK, SUM accept input and +1 / MF, GAIN +1 when ouput 
always @(posedge clk) begin
    if (!rst_n || start_accept) begin
        pix_cnt <= 0;
    end else if (((state == RUN) && in_accept && (med_pass || (pass == PS_SUM))) || ((state == OUT) && out_free)) begin
        pix_cnt <= (last_pix) ? 0 : (pix_cnt + 1);
    end else begin
        pix_cnt <= pix_cnt;
    end
end
//mul cnt
always @(posedge clk) begin
    if (!rst_n || start_accept) begin
        mul_cnt <= 0;
    end else if (state == MUL) begin
        mul_cnt <= (mul_cnt == N_CAL - 1) ? 0 : (mul_cnt + 1);
    end else begin
        mul_cnt <= mul_cnt;
    end
end
//div cnt
always @(posedge clk) begin
    if (!rst_n || start_accept || divc_end) begin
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

//color
assign row_odd = pix_cnt[LOG_W];
assign col_odd = pix_cnt[0];
assign color = (!row_odd && !col_odd) ? 2'd0 : (row_odd && col_odd) ? 2'd2 : 2'd1;

//median: ranking
always @(*) begin
    for (i = 0; i < N_CAL; i = i + 1) begin //choose input
        med_vec[16*i +: 16] = (pass == PS_MF) ? nf_arr[i] : in_pix[16*i +: 16];
    end
    for (i = 0; i < N_CAL; i = i + 1) begin //arr
        med_v[i] = med_vec[16*i +: 16];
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

//flat-bias in PS_SUM use input port fc go summation
//5 frame
always @(*) begin
    for (i = 0; i < N_CAL; i = i + 1) begin
        fc_arr[i] = (in_pix[16*i +: 16] > in_aux) ? (in_pix[16*i +: 16] - in_aux) : 0; // <0 -> 0
    end
end
//PS_MF mul each frame
assign flat_sel = flat_reg[16*mul_cnt +: 16]; //choose frame
assign fc_mul = (flat_sel > mbias_reg) ? (flat_sel - mbias_reg) : 0; //flat - bias 

always @(*) begin
    if (pass == PS_MF) begin        //fc*inv[j][c] normalize
        mul_a = fc_mul;
        mul_b = acc_arr[mul_cnt * 3 + color][30:0];
    end else begin                  //mf*inv2[c] gain
        mul_a = mf_reg;
        mul_b = acc2_arr[color][30:0];
    end
end
assign mul_p = mul_a * mul_b;
assign rnd16 = mul_p + 48'd32768;  //+2^15  quantized
assign rnd14 = mul_p + 48'd8192;   //+2^13
//1 in MSB half is saturation, and then >>
assign nf_q = (|rnd16[47:32]) ? 16'hffff : rnd16[31:16];    //>>16, sat16
assign q14_q = (|rnd14[47:30]) ? 16'hffff : rnd14[29:14];   //>>14, sat16

//accumlator: PS_SUM N frame each cycle
always @(posedge clk) begin
    if (!rst_n || start_accept) begin
        for (i = 0; i < ACC_NUM; i = i + 1) acc_arr[i] <= 0;  //reset
    end else if ((state == RUN) && (pass == PS_SUM) && in_accept) begin
        for (i = 0; i < N_CAL; i = i + 1) acc_arr[i * 3 + color] <= acc_arr[i * 3 + color] + fc_arr[i]; //sum
    end else if ((state == DIVC_WAIT) && div_done && (pass == PS_SUM)) begin
        acc_arr[div_idx] <= {4'd0, div_quotient};   //store 1/R inverse
    end
end
//accumlator: PS_MF add flat median, then store inverse
always @(posedge clk) begin
    if (!rst_n || start_accept) begin
        for (i = 0; i < 3; i = i + 1) acc2_arr[i] <= 0;
    end else if (state == MED) begin
        acc2_arr[color] <= acc2_arr[color] + med;
    end else if ((state == DIVC_WAIT) && div_done && (pass == PS_MF)) begin
        acc2_arr[div_idx] <= {4'd0, div_quotient};
    end
end

//multi-cycle divider
DIV u_div(
    .clk(clk),
    .rst_n(rst_n),
    .start(div_start),
    .done(div_done),
    .dividend(div_dividend),
    .divisor(div_divisor),
    .quotient(div_quotient)
);

//div input
//choose single flat color sum or main flat color sum
assign div_acc = (pass == PS_SUM) ? acc_arr[div_idx] : acc2_arr[div_idx];
assign div_m_tmp = (div_c == 2'd1) ? (div_acc >> SH_G) : (div_acc >> SH_RB);   //avg.
//cannot divid 0
assign div_m = (div_m_tmp == 0) ? 16'd1 : div_m_tmp[15:0];  //max(m, 1)
//keep floating point left-shifting first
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
        div_divisor = fhat_reg;  //fhat = 0 quontient all 1 -> 65535 (/0 = max)
    end
end

//PS_MF store pixel and bias reg
always @(posedge clk) begin
    if (!rst_n) begin
        flat_reg <= 0;
        mbias_reg <= 0;
    end else if ((state == RUN) && (pass == PS_MF) && in_accept) begin
        flat_reg <= in_pix;
        mbias_reg <= in_aux;
    end
end
//MUL state store nf (after norm single flat frame)
always @(posedge clk) begin
    if (!rst_n) begin
        for (i = 0; i < N_CAL; i = i + 1) nf_arr[i] <= 0;
    end else if (state == MUL) begin
        nf_arr[mul_cnt] <= nf_q;
    end
end
//mf: store median result, or main flat (in_aux)
always @(posedge clk) begin
    if (!rst_n) begin
        mf_reg <= 0;
    end else if (state == MED) begin
        mf_reg <= med;
    end else if ((state == RUN) && (pass == PS_GAIN) && in_accept) begin
        mf_reg <= in_aux;
    end
end
//fhat
always @(posedge clk) begin
    if (!rst_n) begin
        fhat_reg <= 0;
    end else if (state == FHAT) begin
        fhat_reg <= q14_q;
    end
end
//gain
always @(posedge clk) begin
    if (!rst_n) begin
        gain_reg <= 0;
    end else if ((state == DIV_WAIT) && div_done) begin
        gain_reg <= (|div_quotient[30:16]) ? 16'hffff : div_quotient[15:0];   //sat16
    end
end

//output reg
always @(posedge clk) begin
    if (!rst_n) begin
        out_valid <= 0;
    end else if (out_load) begin
        out_valid <= 1;
    end else if (out_ready) begin
        out_valid <= 0;
    end
end
always @(posedge clk) begin
    if (!rst_n) begin
        out_addr <= 0;
        out_data <= 0;
        out_fhat_addr <= 0;
        out_fhat <= 0;
    end else if (out_load) begin
        case (pass)
            PS_BIAS: begin
                out_addr <= {RG_MBIAS, pix_cnt};
                out_data <= med;
            end
            PS_DARK: begin
                out_addr <= {RG_MDARK, pix_cnt};
                out_data <= med;
            end
            PS_MF: begin
                out_addr <= {RG_MF, pix_cnt};
                out_data <= mf_reg;
            end
            default: begin
                out_addr <= {RG_GAIN, pix_cnt};
                out_data <= gain_reg;
            end
        endcase
        out_fhat_addr <= {RG_FHAT, pix_cnt};
        out_fhat <= fhat_reg;
    end
end

endmodule
