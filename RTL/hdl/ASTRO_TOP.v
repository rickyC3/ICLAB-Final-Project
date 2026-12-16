module ASTRO_TOP #(
    parameter IMG_W = 1024,             // DPC and WB only support 1024 x 1024
    parameter IMG_H = 1024,
    parameter N_CAL = 5,
    parameter N_STACK = 8,              // power of 2, R_LIGHT0 + N_STACK - 1 must be < 32
    parameter DPC_TH = 160              // bad pixel threshold (DPC uses a parameter)
)(
    input clk,
    input rst_n,

    input start,
    output done,

    input cfg_we,                   // active low
    input [9:0] cfg_addr,
    input [15:0] cfg_wdata,

    output reg mem_wen,             // active low: 0 = write, 1 = read
    output reg [25:0] mem_addr,
    output reg [15:0] mem_wdata,
    input [15:0] mem_rdata
);

localparam [5:0] R_LIGHT  = 6'd0,   // CORRECT reads LIGHT from region 0, remapped to R_LIGHT0 + k
                 R_DPC    = 6'd4,
                 R_STK    = 6'd20,  // STACK OUT
                 R_LIGHT0 = 6'd21;

///////////////////////////////////////////////////
// CFG registers
// 0x000       RUN_MASK  bit0 MASTER, bit1 CORRECT, bit2 DPC, bit3 DEMOSAIC, bit4 WB, bit5 TONEMAP,
//                       bit6 STACK
// 0x001       (reserved, DPC threshold is the parameter DPC_TH)
// 0x002~0x004 WB_R, WB_G, WB_B   (Q2.14)
// 0x005~0x007 BP_R, BP_G, BP_B
// 0x100~0x200 LUT[0] ~ LUT[256]  (8 bit)

reg [6:0] run_mask;
reg [15:0] wb_r, wb_g, wb_b;
reg [15:0] bp_r, bp_g, bp_b;
reg [257*8-1:0] lut_flat;           // {LUT[256], ..., LUT[1], LUT[0]}, LUT[k] = lut_flat[8k+7:8k]

wire [9:0] lut_idx = cfg_addr - 10'h100;

always @(posedge clk) begin
    if (~rst_n) begin
        run_mask <= 0;
        wb_r <= 0;
        wb_g <= 0;
        wb_b <= 0;
        bp_r <= 0;
        bp_g <= 0;
        bp_b <= 0;
        lut_flat <= 0;
    end else if (~cfg_we) begin
        case (cfg_addr)
            10'h000: run_mask <= cfg_wdata[6:0];
            10'h002: wb_r <= cfg_wdata;
            10'h003: wb_g <= cfg_wdata;
            10'h004: wb_b <= cfg_wdata;
            10'h005: bp_r <= cfg_wdata;
            10'h006: bp_g <= cfg_wdata;
            10'h007: bp_b <= cfg_wdata;
            default: begin
                if ((cfg_addr >= 10'h100) && (cfg_addr <= 10'h200)) begin
                    lut_flat[lut_idx*8 +: 8] <= cfg_wdata[7:0];
                end
            end
        endcase
    end
end

wire en_master  = run_mask[0];
wire en_correct = run_mask[1];
wire en_dpc     = run_mask[2];
wire en_demo    = run_mask[3];
wire en_wb      = run_mask[4];
wire en_tone    = run_mask[5];
wire en_stack   = run_mask[6];
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// Stage sequencing (token chain)
// tok_x = 1 : the stage before x is finished (or skipped), it is x's turn
// stage selected     -> start it, pass the token on when it is done
// stage not selected -> pass the token on directly (same cycle)

wire done_master, done_correct, done_dpc, done_stack, done_demo, done_wb, done_tone;

reg [4:0] frm_k;                    // frame number of the CORRECT -> DPC -> STACK loop
reg next_frm;                       // 1 cycle after STACK done (not the last frame): next frame
wire last_frm = (frm_k == N_STACK - 1);

wire tok_master  = start;
wire tok_frame   = (en_master ? done_master : tok_master) | next_frm;   // a frame begins
wire tok_dpc     = en_correct ? done_correct : tok_frame;
wire tok_stack   = en_dpc     ? done_dpc     : tok_dpc;
wire frm_end     = en_stack   ? done_stack   : tok_stack;               // a frame ends
wire tok_demo    = frm_end & (~en_stack | last_frm);
wire tok_wb      = en_demo    ? done_demo    : tok_demo;
wire tok_tone    = en_wb      ? done_wb      : tok_wb;
wire tok_done    = en_tone    ? done_tone    : tok_tone;

wire start_master  = en_master  & tok_master;
wire start_correct = en_correct & tok_frame;
wire start_dpc     = en_dpc     & tok_dpc;
wire start_stack   = en_stack   & tok_stack;
wire start_demo    = en_demo    & tok_demo;
wire start_wb      = en_wb      & tok_wb;
wire start_tone    = en_tone    & tok_tone;

// frame loop
always @(posedge clk) begin
    if (~rst_n) begin
        frm_k <= 0;
        next_frm <= 0;
    end else if (start) begin
        frm_k <= 0;
        next_frm <= 0;
    end else if (frm_end & en_stack & ~last_frm) begin
        frm_k <= frm_k + 1;
        next_frm <= 1;
    end else begin
        frm_k <= frm_k;
        next_frm <= 0;
    end
end

reg done_r;
always @(posedge clk) begin
    if (~rst_n) begin
        done_r <= 0;
    end else begin
        done_r <= tok_done;
    end
end
assign done = done_r;
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// External memory port switch
// sel = the stage that is running

localparam SEL_MASTER  = 3'd0,
           SEL_CORRECT = 3'd1,
           SEL_DPC     = 3'd2,
           SEL_STACK   = 3'd3,
           SEL_DEMO    = 3'd4,
           SEL_WB      = 3'd5,
           SEL_TONE    = 3'd6;

reg [2:0] sel;

always @(posedge clk) begin
    if (~rst_n) begin
        sel <= SEL_MASTER;
    end else if (start_master) begin
        sel <= SEL_MASTER;
    end else if (start_correct) begin
        sel <= SEL_CORRECT;
    end else if (start_dpc) begin
        sel <= SEL_DPC;
    end else if (start_stack) begin
        sel <= SEL_STACK;
    end else if (start_demo) begin
        sel <= SEL_DEMO;
    end else if (start_wb) begin
        sel <= SEL_WB;
    end else if (start_tone) begin
        sel <= SEL_TONE;
    end
end

wire wen_master, wen_correct, wen_dpc, wen_stack, wen_demo, wen_wb, wen_tone;
wire [25:0] addr_master, addr_correct, addr_dpc, addr_stack, addr_demo, addr_wb, addr_tone;
wire [15:0] wdata_master, wdata_correct, wdata_dpc, wdata_stack, wdata_demo, wdata_wb, wdata_tone;

always @(*) begin
    mem_wen = 1'b1;
    mem_addr = 26'd0;
    mem_wdata = 16'd0;
    case (sel)
        SEL_MASTER: begin
            mem_wen = wen_master;
            mem_addr = addr_master;
            mem_wdata = wdata_master;
        end
        SEL_CORRECT: begin
            mem_wen = wen_correct;
            mem_addr = addr_correct;
            mem_wdata = wdata_correct;
        end
        SEL_DPC: begin
            mem_wen = wen_dpc;
            mem_addr = addr_dpc;
            mem_wdata = wdata_dpc;
        end
        SEL_STACK: begin
            mem_wen = wen_stack;
            mem_addr = addr_stack;
            mem_wdata = wdata_stack;
        end
        SEL_DEMO: begin
            mem_wen = wen_demo;
            mem_addr = addr_demo;
            mem_wdata = wdata_demo;
        end
        SEL_WB: begin
            mem_wen = wen_wb;
            mem_addr = addr_wb;
            mem_wdata = wdata_wb;
        end
        SEL_TONE: begin
            mem_wen = wen_tone;
            mem_addr = addr_tone;
            mem_wdata = wdata_tone;
        end
        default: ;
    endcase
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// MASTER

MASTER #(.IMG_W(IMG_W), .IMG_H(IMG_H), .N_CAL(N_CAL)) u_master(
    .clk(clk), .rst_n(rst_n),
    .start(start_master), .busy(), .done(done_master),
    .mem_wen(wen_master), .mem_addr(addr_master), .mem_wdata(wdata_master), .mem_rdata(mem_rdata)
);
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// CORRECT : LIGHT region 0 -> R_LIGHT0 + k

wire [25:0] addr_correct_raw;

assign addr_correct = (addr_correct_raw[25:20] == R_LIGHT) ? {R_LIGHT0 + {1'b0, frm_k}, addr_correct_raw[19:0]}
                                                           : addr_correct_raw;

CORRECT #(.IMG_W(IMG_W), .IMG_H(IMG_H), .R_LIGHT(R_LIGHT)) u_correct(
    .clk(clk), .rst_n(rst_n),
    .start(start_correct), .busy(), .done(done_correct),
    .mem_wen(wen_correct), .mem_addr(addr_correct_raw), .mem_wdata(wdata_correct), .mem_rdata(mem_rdata)
);
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// DPC : mem_req_we = 1 write, address {region[3:0], y, x}, read data 1 cycle later
//       (mem_req_ready / mem_rsp_valid are not used inside DPC)

wire dpc_req_we;
wire [23:0] dpc_req_addr;

assign wen_dpc = ~dpc_req_we;
assign addr_dpc = {2'b00, dpc_req_addr};

DPC #(.THRESHOLD(DPC_TH), .SIZE(IMG_W)) u_dpc(
    .clk(clk), .rst_n(rst_n),
    .start(start_dpc), .done(done_dpc),
    .mem_req_we(dpc_req_we), .mem_req_addr(dpc_req_addr),
    .mem_rsp_valid(1'b1), .mem_rsp_rdata(mem_rdata),
    .mem_req_valid(), .mem_req_ready(1'b1), .mem_req_wdata(wdata_dpc)
);
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// STACK : one start = one frame, frame count inside

STACK #(.IMG_W(IMG_W), .IMG_H(IMG_H), .N_STACK(N_STACK), .R_IN(R_DPC), .R_OUT(R_STK)) u_stack(
    .clk(clk), .rst_n(rst_n),
    .start(start_stack), .busy(), .done(done_stack),
    .mem_wen(wen_stack), .mem_addr(addr_stack), .mem_wdata(wdata_stack), .mem_rdata(mem_rdata)
);
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// DEMOSAIC : reads STACK OUT, or the DPC region when STACK is not selected

wire [25:0] addr_demo_raw;

assign addr_demo = (~en_stack && (addr_demo_raw[25:20] == R_STK)) ? {R_DPC, addr_demo_raw[19:0]}
                                                                  : addr_demo_raw;

DEMOSAIC #(.IMG_W(IMG_W), .IMG_H(IMG_H), .R_IN(R_STK)) u_demosaic(
    .clk(clk), .rst_n(rst_n),
    .start(start_demo), .busy(), .done(done_demo),
    .mem_wen(wen_demo), .mem_addr(addr_demo_raw), .mem_wdata(wdata_demo), .mem_rdata(mem_rdata)
);
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// WB : one plane per start, run 3 times
//      ch = 0 / 1 / 2 : region 5 -> 8 / 6 -> 9 / 7 -> 10, gain WB_R / WB_G / WB_B

reg [1:0] wb_ch;
reg wb_again;                       // start the next plane (1 cycle after done, WB back in IDLE)
reg [15:0] wb_gain;
wire wb_one_done;
wire wb_req_we;
wire [23:0] wb_req_addr;

always @(posedge clk) begin
    if (~rst_n) begin
        wb_ch <= 0;
        wb_again <= 0;
    end else if (start_wb) begin
        wb_ch <= 0;
        wb_again <= 0;
    end else if (wb_one_done) begin
        wb_ch <= (wb_ch == 2'd2) ? 2'd0 : (wb_ch + 1);
        wb_again <= (wb_ch != 2'd2);
    end else begin
        wb_ch <= wb_ch;
        wb_again <= 0;
    end
end

always @(*) begin
    wb_gain = wb_r;
    case (wb_ch)
        2'd0: wb_gain = wb_r;
        2'd1: wb_gain = wb_g;
        2'd2: wb_gain = wb_b;
        default: wb_gain = wb_r;
    endcase
end

assign done_wb = wb_one_done & (wb_ch == 2'd2);
assign wen_wb = ~wb_req_we;
assign addr_wb = {2'b00, wb_req_addr[23:20] + {2'b00, wb_ch}, wb_req_addr[19:0]};

WB #(.MEM_BLOCK_IN(5), .MEM_BLOCK_OUT(8), .SIZE(IMG_W)) u_wb(
    .clk(clk), .rst_n(rst_n),
    .start(start_wb | wb_again), .done(wb_one_done),
    .gain_in(wb_gain),
    .mem_req_we(wb_req_we), .mem_req_addr(wb_req_addr),
    .mem_rsp_rdata(mem_rdata), .mem_req_wdata(wdata_wb)
);
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// TONEMAP

TONEMAP #(.IMG_W(IMG_W), .IMG_H(IMG_H)) u_tonemap(
    .clk(clk), .rst_n(rst_n),
    .start(start_tone), .done(done_tone),
    .mem_wen(wen_tone), .mem_addr(addr_tone), .mem_wdata(wdata_tone), .mem_rdata(mem_rdata),
    .bp_r(bp_r), .bp_g(bp_g), .bp_b(bp_b),
    .lut(lut_flat)
);
///////////////////////////////////////////////////

endmodule
