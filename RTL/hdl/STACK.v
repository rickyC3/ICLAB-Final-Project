//==================================================================================================
//  Description: star alignment + stacking (before DEMOSAIC) 12/18 pipeline opt.
//  Date: 2026/12/15
//
//  one start = one frame
//      frame 0     : detect stars, copy frame to REF, acc = frame
//      frame 1~N-2 : detect stars, vote shift vs previous frame, acc += aligned frame
//      frame N-1   : write OUT = acc >> log2(N_STACK) (avg.)
//  1. 找背景亮度 SUM
//  2. 找最亮的16顆星 DET
//  3. 兩張配對算位移量,投票直方圖對應位移量+1 VOTE
//  4. 找投票最大值 PEAK
//  5. 相對第0張累計位移 SHIFT
//  6. 依照位移累加 ACC
//==================================================================================================

module STACK #(
    parameter IMG_W = 1024,
    parameter IMG_H = 1024,
    parameter N_STACK = 8,  //stack how many
    parameter N_STAR = 16,  //brightest start
    parameter STAR_TH = 2000,  //threshold
    parameter SR = 8,      //search range (shift range)
    parameter MIN_VOTES = 3,
    //read region
    parameter R_IN = 4,          //DPC
    //work and write regions
    parameter R_REF = 17,   //frame 0 copy (process edge)
    parameter R_ACCL = 18,  //acc[15:0]
    parameter R_ACCH = 19,  //acc[LOG_N+15:16]
    parameter R_OUT = 20    //stacked result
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
localparam LW = IMG_W / 2, LH = IMG_H / 2;  //light plane size 2*2 RGGB -> 1*1 light value
localparam SH_BG = clog2(PIX_NUM) - 2;      //background shift = sum >> log2(LW*LH)
localparam LOG_N = clog2(N_STACK);
localparam HN = 2 * SR + 1;     //vote map 17*17 (histogram)
localparam H_SIZE = HN * HN; //vote map size
localparam [5:0] RG_IN = R_IN, RG_REF = R_REF, RG_ACCL = R_ACCL, RG_ACCH = R_ACCH, RG_OUT = R_OUT;
//FSM
localparam IDLE = 4'd0, SUM = 4'd1, SUM_W = 4'd2, DET_RD = 4'd3, DET_W = 4'd4, DET_CMP = 4'd5,
           VOTE = 4'd6, PEAK = 4'd7, SHIFT = 4'd8, ACC_RD = 4'd9, ACC_W = 4'd10, ACC_WR = 4'd11,
           DONE = 4'd12;

reg [3:0] state, next_state;
reg [4:0] frm_cnt;  //which frame 0 ~ N_STACK-1

//---------------------------------------------------------------- SUM
reg [19:0] pix_cnt;   //SUM and ACC pixel num
reg [39:0] sum_reg;   //sum of all pixels
wire [21:0] bg = sum_reg[SH_BG+21:SH_BG];  //spyglass not shift overflow
wire [22:0] thr = bg + STAR_TH;  //threshold value

//---------------------------------------------------------------- DET
reg [9:0] ly, lx;   //window center on Light plane
reg [1:0] sub_cnt;  //pixel 2x2 {row, col}
reg [1:0] r_cnt;    //window row 0 up / 1 mid / 2 down
reg [1:0] c_cnt;    //row start: window col 0 / 1 / 2
reg [17:0] lacc;    //light sum
reg [17:0] win_l [0:2];     //3x3 light plane[0]up [1]mid [2]down
reg [17:0] win_c [0:2];
reg [17:0] win_r [0:2];

reg rd_v1;
reg [1:0] rd_sub1, rd_r1, rd_c1, rd_item1;
//light plane 0~511 scan 1 to 510 (512 - 2)
wire row_start = (lx == 10'd1);
wire row_end = (lx == LW - 2);
wire det_end = row_end && (ly == LH - 2);  //last data
//read row ly-1, ly, or ly+1 
wire [9:0] l_row = ly - 10'd1 + r_cnt;
//read col if row start read 3 col, else read one new col (right side) 
wire [9:0] l_col = (row_start) ? (lx - 10'd1 + c_cnt) : (lx + 10'd1);
//sub_cnt = 00 01 10 11 -> change light to original bayer addr.
wire [19:0] b_row = {l_row, sub_cnt[1]};    //Bayer row = 2 * l_row + sub[1]
wire [19:0] b_col = {l_col, sub_cnt[0]};
//memory idx = row * width + col
wire [19:0] det_idx = (b_row << LOG_W) | b_col;
//last pixel
wire det_last = (sub_cnt == 2'd3) && (r_cnt == 2'd2) && (!row_start || (c_cnt == 2'd2));

//candidate: center > thr FIND star center
//(w_cen > 左上 上 右上 左) && (w_cen >= 右 右下 下 左下)
wire [17:0] w_cen = win_c[1];
wire cand = ({5'd0, w_cen} > thr) &&
            (w_cen > win_l[0]) && (w_cen > win_c[0]) && (w_cen > win_r[0]) && (w_cen > win_l[1]) &&
            (w_cen >= win_r[1]) && (w_cen >= win_l[2]) && (w_cen >= win_c[2]) && (w_cen >= win_r[2]);

//star tables: cur and previous frame
//current
reg [9:0] cur_y [0:N_STAR-1]; //light plane x y peak num
reg [9:0] cur_x [0:N_STAR-1];
reg [17:0] cur_p [0:N_STAR-1];
reg [4:0] cur_n;
//previous
reg [9:0] prv_y [0:N_STAR-1];
reg [9:0] prv_x [0:N_STAR-1];
reg [4:0] prv_n;
//最不亮的
reg [4:0] min_idx;
reg [17:0] min_p;

//---------------------------------------------------------------- VOTE/PEAK
//reg [8:0] hist [0:H_SIZE-1];//直方圖
//12/18: max is 16 vote
reg [4:0] hist [0:H_SIZE-1];   //[8:0]->[4:0] 12/18
reg [4:0] best;                //[8:0]->[4:0] 12/18
reg [4:0] vi, vj;   //prev star i, cur star j
reg [8:0] h_idx;    //PEAK scan index
reg [4:0] hy, hx;   //PEAK position
//reg [8:0] best;     //highest vote
reg [4:0] best_hy, best_hx;
reg signed [7:0] sy, sx;    //shift vs frame 0 (light plane)
//shift dy dx
wire signed [10:0] vdy = $signed({1'b0, cur_y[vj]}) - $signed({1'b0, prv_y[vi]});
wire signed [10:0] vdx = $signed({1'b0, cur_x[vj]}) - $signed({1'b0, prv_x[vi]});
//can vote ? in SR range and i,j is in effective range
wire v_ok = (vi < prv_n) && (vj < cur_n) &&
            (vdy >= -SR) && (vdy <= SR) && (vdx >= -SR) && (vdx <= SR);
//直方圖內的idx
wire [8:0] v_idx = (vdy + SR) * HN + (vdx + SR);
wire vote_end = (vi == N_STAR - 1) && (vj == N_STAR - 1); //end is 15th star
wire peak_end = (h_idx == H_SIZE - 1); //last peak is 17*17 - 1

//---------------------------------------------------------------- ACC
reg [1:0] item_cnt;  //0 src, 1 ACClow 16b, 2 ACChigh
reg [1:0] wr_cnt;    //write time (REF ACCL ACCH) or (ACCL ACCH) or OUT
reg [15:0] val_reg, accl_reg, acch_reg;

//--------------------12/18: read write pipeline------------------------//
reg [19:0] rd_pix;  //pix_cnt = wr_idx
reg rd_done;
reg rd_acc1;    //last read -> reg
reg acc_l1, acc_l2;  //last read 2 cycle
reg [15:0] wr_reg;
reg [LOG_N+15:0] wr_acc;
//--------------------12/18: read write pipeline------------------------//

//first and last frame
wire first_frm = (frm_cnt == 0);
wire last_frm = (frm_cnt == N_STACK - 1);
//wire [19:0] row = pix_cnt >> LOG_W;
//wire [19:0] col = pix_cnt & (IMG_W - 1);
wire [19:0] row = rd_pix >> LOG_W;
wire [19:0] col = rd_pix & (IMG_W - 1);
//算出平移後要讀取的位置 = (y + 2sy, x + 2sx)
wire signed [12:0] src_y = $signed({1'b0, row[11:0]}) + (sy <<< 1);
wire signed [12:0] src_x = $signed({1'b0, col[11:0]}) + (sx <<< 1);
//in range ?
wire src_ok = (src_y >= 0) && (src_y < IMG_H) && (src_x >= 0) && (src_x < IMG_W);
wire [19:0] src_idx = (src_y[11:0] << LOG_W) | src_x[11:0]; //2d to 1d


wire last_pix = (pix_cnt == PIX_NUM - 1);
//--------------------12/18: read write pipeline------------------------//
wire need_acch = (frm_cnt >= 2);  //need to read ACCH
wire [1:0] acc_last_item = (first_frm) ? 2'd0 : (need_acch) ? 2'd2 : 2'd1;  //acch read 1 more cycle
wire [1:0] acc_last_wr = (last_frm) ? 2'd0 : 2'd1;  //last frame write 1 region else write 2 region
//last frame write OUT
//else write {REF, ACCL, 0} or {ACCL ACCH} 
wire [LOG_N+15:0] acc_old = (first_frm) ? 0 : 
                            {((need_acch) ? acch_reg[LOG_N-1:0] : {LOG_N{1'b0}}), accl_reg};
wire rd_last = (rd_pix == PIX_NUM - 1);
wire [3:0] acc_after_wr_state = (last_pix) ? DONE : (rd_done) ? ACC_W : ACC_RD;
//last pix go DONE, rd_done go WRITE or READ

//wire [1:0] acc_last_item = (first_frm) ? 2'd0 : 2'd2;   //frame 0: no acc to read
//frame 0 write 3 region
//frame N-1 write OUT
//else write ACCL ACCH
//wire [1:0] acc_last_wr = (first_frm) ? 2'd2 : (last_frm) ? 2'd0 : 2'd1;
//wire [LOG_N+15:0] acc_old = (first_frm) ? 0 : {acch_reg[LOG_N-1:0], accl_reg};

wire start_accept = start & (state == IDLE);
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
            next_state = (start_accept) ? SUM : IDLE;
        end
        SUM: begin      //read every pixel
            //compute background light bg
            mem_addr = {RG_IN, pix_cnt};
            next_state = (last_pix) ? SUM_W : SUM;
        end
        SUM_W: begin    //last pixel
            next_state = DET_RD;
        end
        DET_RD: begin   //read 2x2 of new window col
            //2x2 bayer -> 1x1 light value in reg
            mem_addr = {RG_IN, det_idx};
            next_state = (det_last) ? DET_W : DET_RD;
        end
        DET_W: begin    //last light -> reg
            next_state = DET_CMP;
        end
        DET_CMP: begin 
            //candidate check and star table update
            if (!det_end) begin
                next_state = DET_RD;
            end else begin
                next_state = (first_frm) ? SHIFT : VOTE;
            end
        end
        VOTE: begin     
            //vi,vj pair per cycle
            next_state = (vote_end) ? PEAK : VOTE;
        end
        PEAK: begin
            //1格直方圖 per cycle
            next_state = (peak_end) ? SHIFT : PEAK;
        end
        SHIFT: begin
            next_state = ACC_RD;
        end
        ACC_RD: begin
            //read src and ACCL, ACCH
            case (item_cnt)  //change to rd_pix
                2'd0: mem_addr = (src_ok) ? {RG_IN, src_idx} : {RG_REF, rd_pix};
                2'd1: mem_addr = {RG_ACCL, rd_pix};
                default: mem_addr = {RG_ACCH, rd_pix};
            endcase
            //next_state = (item_cnt == acc_last_item) ? ACC_W : ACC_RD;
            if (item_cnt != acc_last_item) begin
                next_state = ACC_RD;
            end else begin
                next_state = (rd_pix == 0) ? ACC_W : ACC_WR;
                //first pixel go to wait
                //else go to WRITE (write previous pixel and wait current pixel)
            end
        end
        ACC_W: begin    //last read data
            //next_state = ACC_WR;
            next_state = (rd_done) ? ACC_WR : ACC_RD; //not read done back to RD
        end
        ACC_WR: begin //write
            mem_wen = 0;
            if (first_frm) begin  //REF, ACCL, ACCH
                case (wr_cnt)
                    2'd0: begin
                        mem_addr = {RG_REF, pix_cnt};
                        //mem_wdata = val_reg;
                        mem_wdata = wr_reg;
                    end
                    2'd1: begin
                        mem_addr = {RG_ACCL, pix_cnt};
                        //mem_wdata = acc_new[15:0];
                        mem_wdata = wr_acc[15:0];
                    end
                    default: begin
                        mem_addr = {RG_ACCH, pix_cnt};
                        //mem_wdata = acc_new >> 16;
                        mem_wdata = {{(16-LOG_N){1'b0}}, wr_acc[LOG_N+15:16]}; //spyglass not warning
                    end
                endcase
            end else if (last_frm) begin  //OUT
                mem_addr = {RG_OUT, pix_cnt};
                mem_wdata = wr_acc[LOG_N+15:LOG_N]; //spyglass not warning
            end else begin //ACCL, ACCH
                mem_addr = (wr_cnt == 0) ? {RG_ACCL, pix_cnt} : {RG_ACCH, pix_cnt};
                mem_wdata = (wr_cnt == 0) ? wr_acc[15:0] : {{(16-LOG_N){1'b0}}, wr_acc[LOG_N+15:16]}; //spyglass not warning
            end
            //if (wr_cnt != acc_last_wr) begin
            //    next_state = ACC_WR;
            //end else begin
            //    next_state = (last_pix) ? DONE : ACC_RD;
            //end
            next_state = (wr_cnt != acc_last_wr) ? ACC_WR : acc_after_wr_state;
            //wire [3:0] acc_after_wr_state = (last_pix) ? DONE : (rd_done) ? ACC_W : ACC_RD;
            //last pix go DONE, rd_done go WRITE or READ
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

//frame cnt: 0 ~ N_STACK-1
always @(posedge clk) begin
    if (!rst_n) begin
        frm_cnt <= 0;
    end else if (state == DONE) begin
        frm_cnt <= (last_frm) ? 0 : (frm_cnt + 1);
    end else begin
        frm_cnt <= frm_cnt;
    end
end

//pixel cnt SUM and ACC state
always @(posedge clk) begin
    if (!rst_n) begin
        pix_cnt <= 0;
    end else if (start_accept) begin
        pix_cnt <= 0;
    end else if ((state == SUM) || ((state == ACC_WR) && (wr_cnt == acc_last_wr))) begin
        pix_cnt <= (last_pix) ? 0 : (pix_cnt + 1);
    end else begin
        pix_cnt <= pix_cnt;
    end
end

//read pipeline
always @(posedge clk) begin
    if (!rst_n) begin
        rd_v1 <= 0;
        rd_sub1 <= 0;
        rd_r1 <= 0;
        rd_c1 <= 0;
        rd_item1 <= 0;
        rd_acc1 <= 0;
    end else begin
        rd_v1 <= ((state == SUM) || (state == DET_RD) || (state == ACC_RD)) ? 1 : 0;
        rd_sub1 <= sub_cnt;
        rd_r1 <= r_cnt;
        rd_c1 <= c_cnt;
        rd_item1 <= item_cnt;
        rd_acc1 <= (state == ACC_RD) ? 1 : 0;  //12/18 last read -> reg cycle
    end
end

//sum
always @(posedge clk) begin
    if (!rst_n) begin
        sum_reg <= 0;
    end else if (start_accept) begin
        sum_reg <= 0;
    end else if (rd_v1 && ((state == SUM) || (state == SUM_W))) begin
        sum_reg <= sum_reg + mem_rdata;
    end
end

//window position
always @(posedge clk) begin
    if (!rst_n) begin
        ly <= 1;
        lx <= 1;
    end else if (start_accept) begin
        ly <= 1;
        lx <= 1;
    end else if (state == DET_CMP) begin
        if (row_end) begin
            ly <= ly + 1;
            lx <= 1;
        end else begin
            lx <= lx + 1;
        end
    end
end
//2x2/row/col cnt: sub 0~3 -> row 0~2 -> col 0~2
always @(posedge clk) begin
    if (!rst_n) begin
        sub_cnt <= 0;
        r_cnt <= 0;
        c_cnt <= 0;
    end else if (start_accept) begin
        sub_cnt <= 0;
        r_cnt <= 0;
        c_cnt <= 0;
    end else if (state == DET_RD) begin
        sub_cnt <= sub_cnt + 1;
        if (sub_cnt == 2'd3) begin //update row
            r_cnt <= (r_cnt == 2'd2) ? 0 : (r_cnt + 1);
            if (r_cnt == 2'd2) begin //update col
                c_cnt <= (c_cnt == 2'd2 || !row_start) ? 0 : (c_cnt + 1);
            end
        end
    end
end
//light accumulate 2x2 pix -> 1x1 light
always @(posedge clk) begin
    if (!rst_n) begin
        lacc <= 0;
    end else if (rd_v1 && ((state == DET_RD) || (state == DET_W))) begin
        lacc <= (rd_sub1 == 0) ? mem_rdata : (lacc + mem_rdata); //rd_sub1 0~3
    end
end
//window reg change: 2x2的第二個像素,算完light, 存進window
//DET_CMP finish -> shift window
always @(posedge clk) begin
    if (!rst_n) begin
        for (i = 0; i < 3; i = i + 1) begin
            win_l[i] <= 0;
            win_c[i] <= 0;
            win_r[i] <= 0;
        end
    end else if ((state == DET_CMP) && !row_end) begin
        for (i = 0; i < 3; i = i + 1) begin
            win_l[i] <= win_c[i];
            win_c[i] <= win_r[i];
        end
    end else if (rd_v1 && ((state == DET_RD) || (state == DET_W)) && (rd_sub1 == 2'd3)) begin
        if (row_start && (rd_c1 == 2'd0)) begin
            win_l[rd_r1] <= lacc + mem_rdata;
        end else if (row_start && (rd_c1 == 2'd1)) begin
            win_c[rd_r1] <= lacc + mem_rdata;
        end else begin
            win_r[rd_r1] <= lacc + mem_rdata;
        end
    end
end

//最暗的star 16 stage mux
//always @(*) begin
//    min_idx = 0;
//    min_p = cur_p[0];
//    for (i = 1; i < N_STAR; i = i + 1) begin
//        if (cur_p[i] < min_p) begin
//            min_idx = i;
//            min_p = cur_p[i];
//        end
//    end
//end

//---------------12/18: change to compare tree 16/8/4/2/1---------------//
//4 stage mux
//cur_p = {5,3,3,8}
//tree          [0] p=3 i=1
//      [1]             [2]
//    p=3 i=1         p=3 i=2
//  [3]     [4]     [5]     [6]
//p=5 i=0 p=3 i=1 p=3 i=2 p=8 i=3

localparam T_SIZE = 2 * N_STAR - 1;
reg [17:0] t_p [0:T_SIZE-1];    //dimmest value
reg [4:0] t_i [0:T_SIZE-1];     //index
integer k;
always @(*) begin
    for (k = 0; k < N_STAR; k = k + 1) begin  //iter 16
        t_p[N_STAR - 1 + k] = cur_p[k]; //record value
        t_i[N_STAR - 1 + k] = k;    //record index
    end
    for (k = 0; k < N_STAR - 1; k = k + 1) begin //15 compare
        if (t_p[2*(N_STAR-2-k)+2] < t_p[2*(N_STAR-2-k)+1]) begin
            t_p[N_STAR-2-k] = t_p[2*(N_STAR-2-k)+2];
            t_i[N_STAR-2-k] = t_i[2*(N_STAR-2-k)+2];
        end else begin
            t_p[N_STAR-2-k] = t_p[2*(N_STAR-2-k)+1];
            t_i[N_STAR-2-k] = t_i[2*(N_STAR-2-k)+1];
        end
    end
    min_p = t_p[0];
    min_idx = t_i[0];
end
//---------------12/18: change to compare tree 16/8/4/2/1---------------//

//star table
always @(posedge clk) begin
    if (!rst_n) begin
        for (i = 0; i < N_STAR; i = i + 1) begin
            cur_y[i] <= 0;
            cur_x[i] <= 0;
            cur_p[i] <= 0;
        end
        cur_n <= 0;
    end else if (start_accept) begin
        for (i = 0; i < N_STAR; i = i + 1) begin
            cur_y[i] <= 0;
            cur_x[i] <= 0;
            cur_p[i] <= 0;
        end
        cur_n <= 0;
    end else if ((state == DET_CMP) && cand) begin
        if (cur_n < N_STAR) begin   //not full: append table
            cur_y[cur_n] <= ly;
            cur_x[cur_n] <= lx;
            cur_p[cur_n] <= w_cen;
            cur_n <= cur_n + 1;
        end else if (w_cen > min_p) begin   //full: 覆蓋最暗的
            cur_y[min_idx] <= ly;
            cur_x[min_idx] <= lx;
            cur_p[min_idx] <= w_cen;
        end
    end
end
//previous table
always @(posedge clk) begin
    if (!rst_n) begin
        for (i = 0; i < N_STAR; i = i + 1) begin
            prv_y[i] <= 0;
            prv_x[i] <= 0;
        end
        prv_n <= 0;
    end else if (state == SHIFT) begin
        for (i = 0; i < N_STAR; i = i + 1) begin
            prv_y[i] <= cur_y[i];
            prv_x[i] <= cur_x[i];
        end
        prv_n <= cur_n;
    end
end

//vote cnt: j inner, i outer
//=for loop i -> {j}
always @(posedge clk) begin
    if (!rst_n) begin
        vi <= 0;
        vj <= 0;
    end else if (start_accept) begin
        vi <= 0;
        vj <= 0;
    end else if (state == VOTE) begin
        vj <= (vj == N_STAR - 1) ? 0 : (vj + 1);
        vi <= (vj == N_STAR - 1) ? (vi + 1) : vi;
    end
end
//直方圖: +1 at vote, clear after SHIFT
always @(posedge clk) begin
    if (!rst_n) begin
        for (i = 0; i < H_SIZE; i = i + 1) hist[i] <= 0;
    end else if (state == SHIFT) begin
        for (i = 0; i < H_SIZE; i = i + 1) hist[i] <= 0;
    end else if ((state == VOTE) && v_ok) begin
        hist[v_idx] <= hist[v_idx] + 1;
    end
end
//peak scan: h_idx and (hy, hx)
always @(posedge clk) begin
    if (!rst_n) begin
        h_idx <= 0;
        hy <= 0;
        hx <= 0;
    end else if (start_accept) begin
        h_idx <= 0;
        hy <= 0;
        hx <= 0;
    end else if (state == PEAK) begin
        h_idx <= h_idx + 1;
        hx <= (hx == HN - 1) ? 0 : (hx + 1);
        hy <= (hx == HN - 1) ? (hy + 1) : hy;
    end
end
//peak: first max
always @(posedge clk) begin
    if (!rst_n) begin
        best <= 0;
        best_hy <= 0;
        best_hx <= 0;
    end else if (start_accept) begin
        best <= 0;
        best_hy <= 0;
        best_hx <= 0;
    end else if ((state == PEAK) && (hist[h_idx] > best)) begin
        best <= hist[h_idx];
        best_hy <= hy;
        best_hx <= hx;
    end
end
//shift vs frame 0
always @(posedge clk) begin
    if (!rst_n) begin
        sy <= 0;
        sx <= 0;
    end else if ((state == SHIFT) && first_frm) begin
        sy <= 0;
        sx <= 0;
    end else if ((state == SHIFT) && (best >= MIN_VOTES)) begin
        //最高票夠多才能確認位移量
        sy <= sy + $signed({3'd0, best_hy}) - SR;
        sx <= sx + $signed({3'd0, best_hx}) - SR;
    end
end

//acc item/write cnt
always @(posedge clk) begin
    if (!rst_n) begin
        item_cnt <= 0;
    end else if (start_accept) begin
        item_cnt <= 0;
    end else if (state == ACC_RD) begin
        item_cnt <= (item_cnt == acc_last_item) ? 0 : (item_cnt + 1);
    end
end
always @(posedge clk) begin
    if (!rst_n) begin
        wr_cnt <= 0;
    end else if (start_accept) begin
        wr_cnt <= 0;
    end else if (state == ACC_WR) begin
        wr_cnt <= (wr_cnt == acc_last_wr) ? 0 : (wr_cnt + 1);
    end
end
//acc read data
always @(posedge clk) begin
    if (!rst_n) begin
        val_reg <= 0;
        accl_reg <= 0;
        acch_reg <= 0;
    end else if (rd_v1 && rd_acc1) begin  //rd_acc1 read -> reg
        case (rd_item1)
            2'd0: val_reg <= mem_rdata;
            2'd1: accl_reg <= mem_rdata;
            default: acch_reg <= mem_rdata;
        endcase
    end
end

wire [LOG_N+15:0] acc_new = acc_old + val_reg;
//---------------12/18 pipeline mode--------------------//
//last item read at t -> data in regs at t+2 -> copy to write buffer
always @(posedge clk) begin
    if (!rst_n) begin
        acc_l1 <= 0;
        acc_l2 <= 0;
    end else begin
        acc_l1 <= ((state == ACC_RD) && (item_cnt == acc_last_item)) ? 1 : 0;
        acc_l2 <= acc_l1;
    end
end
always @(posedge clk) begin
    if (!rst_n) begin
        wr_reg <= 0;
        wr_acc <= 0;
    end else if (acc_l2) begin //acc_l1 read -> reg / acc_l2 compute done and store into write buf
        wr_reg <= val_reg;
        wr_acc <= acc_new;
    end
end

always @(posedge clk) begin
    if (!rst_n) begin
        rd_pix <= 0;
        rd_done <= 0;
    end else if (start_accept) begin
        rd_pix <= 0;
        rd_done <= 0;
    end else if ((state == ACC_RD) && (item_cnt == acc_last_item)) begin
        rd_pix <= rd_last ? rd_pix : (rd_pix + 1);
        rd_done <= rd_last;
    end
end

endmodule
