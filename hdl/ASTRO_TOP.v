module ASTRO_TOP #(
    parameter IMG_W = 1024,
    parameter IMG_H = 1024,
    parameter N_CAL = 5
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
    input [15:0] mem_rdata,

    output lb_ren,                  // active low
    output [9:0] lb_raddr,
    input [63:0] lb_rdata,
    output lb_wen,                  // active low
    output [9:0] lb_waddr,
    output [63:0] lb_wdata
);

///////////////////////////////////////////////////
// CFG registers
// 0x000       RUN_MASK  bit0 MASTER, bit1 CORRECT, bit2 DPC, bit3 DEMOSAIC, bit4 WB, bit5 TONEMAP
// 0x001       DPC_TH
// 0x002~0x004 WB_R, WB_G, WB_B   (Q2.14)
// 0x005~0x007 BP_R, BP_G, BP_B
// 0x100~0x200 LUT[0] ~ LUT[256]  (8 bit)

reg [5:0] run_mask;
reg [15:0] dpc_th;
reg [15:0] wb_r, wb_g, wb_b;
reg [15:0] bp_r, bp_g, bp_b;
reg [257*8-1:0] lut_flat;           // {LUT[256], ..., LUT[1], LUT[0]}, LUT[k] = lut_flat[8k+7:8k]

wire [9:0] lut_idx = cfg_addr - 10'h100;
wire [12:0] lut_pos = {lut_idx, 3'b000};    // bit position of LUT[lut_idx] = lut_idx * 8

always @(posedge clk) begin
    if (~rst_n) begin
        run_mask <= 0;
        dpc_th <= 0;
        wb_r <= 0;
        wb_g <= 0;
        wb_b <= 0;
        bp_r <= 0;
        bp_g <= 0;
        bp_b <= 0;
        lut_flat <= 0;
    end else if (~cfg_we) begin
        case (cfg_addr)
            10'h000: run_mask <= cfg_wdata[5:0];
            10'h001: dpc_th <= cfg_wdata;
            10'h002: wb_r <= cfg_wdata;
            10'h003: wb_g <= cfg_wdata;
            10'h004: wb_b <= cfg_wdata;
            10'h005: bp_r <= cfg_wdata;
            10'h006: bp_g <= cfg_wdata;
            10'h007: bp_b <= cfg_wdata;
            default: begin
                if ((cfg_addr >= 10'h100) && (cfg_addr <= 10'h200)) begin
                    // clear the old byte, then put the new byte at LUT[lut_idx]
                    lut_flat <= (lut_flat & ~(2056'hff << lut_pos)) | ({2048'd0, cfg_wdata[7:0]} << lut_pos);
                end
            end
        endcase
    end
end
///////////////////////////////////////////////////


///////////////////////////////////////////////////
// Stage sequencing (token chain)
// tok[k] = 1 : it is stage k's turn
// stage k selected     -> start stage k, pass the token on when stage k is done
// stage k not selected -> pass the token on directly (same cycle)

wire done_master, done_correct, done_dpc, done_demo, done_wb, done_tone;
wire [6:0] tok;

assign tok[0] = start;
assign tok[1] = run_mask[0] ? done_master  : tok[0];
assign tok[2] = run_mask[1] ? done_correct : tok[1];
assign tok[3] = run_mask[2] ? done_dpc     : tok[2];
assign tok[4] = run_mask[3] ? done_demo    : tok[3];
assign tok[5] = run_mask[4] ? done_wb      : tok[4];
assign tok[6] = run_mask[5] ? done_tone    : tok[5];

wire start_master  = run_mask[0] & tok[0];
wire start_correct = run_mask[1] & tok[1];
wire start_dpc     = run_mask[2] & tok[2];
wire start_demo    = run_mask[3] & tok[3];
wire start_wb      = run_mask[4] & tok[4];
wire start_tone    = run_mask[5] & tok[5];

reg done_r;
always @(posedge clk) begin
    if (~rst_n) begin
        done_r <= 0;
    end else begin
        done_r <= tok[6];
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
           SEL_DEMO    = 3'd3,
           SEL_WB      = 3'd4,
           SEL_TONE    = 3'd5;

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
    end else if (start_demo) begin
        sel <= SEL_DEMO;
    end else if (start_wb) begin
        sel <= SEL_WB;
    end else if (start_tone) begin
        sel <= SEL_TONE;
    end
end

wire wen_master, wen_correct, wen_dpc, wen_demo, wen_wb, wen_tone;
wire [25:0] addr_master, addr_correct, addr_dpc, addr_demo, addr_wb, addr_tone;
wire [15:0] wdata_master, wdata_correct, wdata_dpc, wdata_demo, wdata_wb, wdata_tone;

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
// Stages

MASTER #(.IMG_W(IMG_W), .IMG_H(IMG_H), .N_CAL(N_CAL)) u_master(
    .clk(clk), .rst_n(rst_n),
    .start(start_master), .done(done_master),
    .mem_wen(wen_master), .mem_addr(addr_master), .mem_wdata(wdata_master), .mem_rdata(mem_rdata)
);

CORRECT #(.IMG_W(IMG_W), .IMG_H(IMG_H)) u_correct(
    .clk(clk), .rst_n(rst_n),
    .start(start_correct), .done(done_correct),
    .mem_wen(wen_correct), .mem_addr(addr_correct), .mem_wdata(wdata_correct), .mem_rdata(mem_rdata)
);

DPC #(.IMG_W(IMG_W), .IMG_H(IMG_H)) u_dpc(
    .clk(clk), .rst_n(rst_n),
    .start(start_dpc), .done(done_dpc),
    .mem_wen(wen_dpc), .mem_addr(addr_dpc), .mem_wdata(wdata_dpc), .mem_rdata(mem_rdata),
    .dpc_th(dpc_th),
    .lb_ren(lb_ren), .lb_raddr(lb_raddr), .lb_rdata(lb_rdata),
    .lb_wen(lb_wen), .lb_waddr(lb_waddr), .lb_wdata(lb_wdata)
);

DEMOSAIC #(.IMG_W(IMG_W), .IMG_H(IMG_H)) u_demosaic(
    .clk(clk), .rst_n(rst_n),
    .start(start_demo), .done(done_demo),
    .mem_wen(wen_demo), .mem_addr(addr_demo), .mem_wdata(wdata_demo), .mem_rdata(mem_rdata)
);

WB #(.IMG_W(IMG_W), .IMG_H(IMG_H)) u_wb(
    .clk(clk), .rst_n(rst_n),
    .start(start_wb), .done(done_wb),
    .mem_wen(wen_wb), .mem_addr(addr_wb), .mem_wdata(wdata_wb), .mem_rdata(mem_rdata),
    .wb_r(wb_r), .wb_g(wb_g), .wb_b(wb_b)
);

TONEMAP #(.IMG_W(IMG_W), .IMG_H(IMG_H)) u_tonemap(
    .clk(clk), .rst_n(rst_n),
    .start(start_tone), .done(done_tone),
    .mem_wen(wen_tone), .mem_addr(addr_tone), .mem_wdata(wdata_tone), .mem_rdata(mem_rdata),
    .bp_r(bp_r), .bp_g(bp_g), .bp_b(bp_b),
    .lut(lut_flat)
);
///////////////////////////////////////////////////

endmodule
