//==================================================================================================
//  Description: TestBench of STACK
//  Date: 2026/12/15
//
//  single port SRAM model (mem_wen = 0 write, 1 read; mem_rdata 1 cycle after read)
//  only regions 4 (IN), 17 (REF), 18 (ACCL), 19 (ACCH), 20 (OUT) exist
//  for k = 0 ~ N_STACK-1: load pat/dpc_k.dat into region 4 -> start -> wait done -> check shift
//  then compare region 20 with pat/stack_out.dat
//  pat/ from code_fixed/gen_stack_pat.py
//==================================================================================================
`timescale 1ns/100ps
`define CYCLE 10

`ifndef IMG_W
    `define IMG_W 128
`endif
`ifndef IMG_H
    `define IMG_H 128
`endif
`ifndef N_STACK
    `define N_STACK 8
`endif
`ifndef STAR_TH
    `define STAR_TH 2000
`endif
`ifndef MAX_CYCLE
    `define MAX_CYCLE 200000000
`endif

module test_stack();

localparam PIX_NUM = `IMG_W * `IMG_H;
localparam N_SLOT = 5;

reg clk;
reg rst_n;
reg start;
wire busy;
wire done;

wire mem_wen;
wire [25:0] mem_addr;
wire [15:0] mem_wdata;
reg [15:0] mem_rdata;

reg [15:0] mem [0:N_SLOT*PIX_NUM-1];
reg [15:0] golden [0:PIX_NUM-1];
reg [15:0] shift_gold [0:`N_STACK-1];

reg [8*64-1:0] fname;
reg reset_flag;
integer i, k, slot;
integer error_cnt, cycle_cnt, frm_cycle;

STACK #(.IMG_W(`IMG_W), .IMG_H(`IMG_H), .N_STACK(`N_STACK), .STAR_TH(`STAR_TH)) u_DUT(
    .clk(clk), .rst_n(rst_n),
    .start(start), .busy(busy), .done(done),
    .mem_wen(mem_wen), .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata)
);

//region -> slot of mem (-1: region not exist)
function integer region_slot;
    input [5:0] rg;
    begin
        case (rg)
            6'd4: region_slot = 0;
            6'd17: region_slot = 1;
            6'd18: region_slot = 2;
            6'd19: region_slot = 3;
            6'd20: region_slot = 4;
            default: region_slot = -1;
        endcase
    end
endfunction

// Clock generation
initial begin
    clk = 0;
    while(1) begin
        #(`CYCLE/2) clk = ~clk;
    end
end

`ifdef FSDB
initial begin
    $fsdbDumpfile("test_stack.fsdb");
    $fsdbDumpvars("+mda");
end
`endif

// Timeout
initial begin
    #(`CYCLE*`MAX_CYCLE);
    $display("[ERROR] Simulation Time is Too Long");
    $finish;
end

//Cycle counter
initial begin
    cycle_cnt = 0;
    wait(reset_flag == 1);
    while(1) begin
        @(posedge clk) cycle_cnt = cycle_cnt + 1;
    end
end

//single port SRAM
always @(posedge clk) begin
    slot = region_slot(mem_addr[25:20]);
    if (reset_flag && (slot < 0) && (busy || !mem_wen)) begin   //idle read of address 0 is harmless
        $display("[ERROR] cycle %0d: region %0d not exist", cycle_cnt, mem_addr[25:20]);
        error_cnt = error_cnt + 1;
    end else if (slot < 0) begin
        mem_rdata <= 16'hxxxx;
    end else if (!mem_wen) begin
        if (!busy) begin
            $display("[ERROR] cycle %0d: write when busy = 0", cycle_cnt);
            error_cnt = error_cnt + 1;
        end
        if (slot == 0) begin
            $display("[ERROR] cycle %0d: write IN region 4", cycle_cnt);
            error_cnt = error_cnt + 1;
        end
        mem[slot*PIX_NUM + mem_addr[19:0]] <= mem_wdata;
    end else begin
        mem_rdata <= mem[slot*PIX_NUM + mem_addr[19:0]];
    end
end

//main
initial begin
    rst_n = 1;
    start = 0;
    reset_flag = 0;
    error_cnt = 0;
    $readmemb("./pat/stack_out.dat", golden);
    $readmemb("./pat/shift.dat", shift_gold);
    for (i = PIX_NUM; i < N_SLOT*PIX_NUM; i = i + 1) mem[i] = 16'hxxxx;

    @(negedge clk) rst_n = 0;
    repeat(3) @(negedge clk);
    rst_n = 1;
    reset_flag = 1;

    for (k = 0; k < `N_STACK; k = k + 1) begin
        $sformat(fname, "./pat/dpc_%0d.dat", k);
        $readmemb(fname, mem, 0, PIX_NUM - 1);
        frm_cycle = cycle_cnt;
        @(negedge clk) start = 1;
        @(negedge clk) start = 0;
        wait(done == 1);
        @(negedge clk);
        if ({u_DUT.sy, u_DUT.sx} !== shift_gold[k]) begin
            $display("[ERROR] frame %0d: shift (%0d, %0d), golden (%0d, %0d)", k,
                     u_DUT.sy, u_DUT.sx, $signed(shift_gold[k][15:8]), $signed(shift_gold[k][7:0]));
            error_cnt = error_cnt + 1;
        end else begin
            $display("frame %0d: shift (%0d, %0d), stars %0d, %0d cycles", k,
                     u_DUT.sy, u_DUT.sx, u_DUT.prv_n, cycle_cnt - frm_cycle);
        end
        @(negedge clk);
        if (busy) begin
            $display("[ERROR] busy not low after done");
            error_cnt = error_cnt + 1;
        end
    end

    for (i = 0; i < PIX_NUM; i = i + 1) begin
        if (mem[4*PIX_NUM + i] !== golden[i]) begin
            if (error_cnt < 10) begin
                $display("[ERROR] OUT (y=%0d, x=%0d) = %0d, golden %0d", i / `IMG_W, i % `IMG_W, mem[4*PIX_NUM + i], golden[i]);
            end
            error_cnt = error_cnt + 1;
        end
    end

    $display("============================================================");
    $display("  %0d x %0d, %0d frames, total %0d cycles", `IMG_W, `IMG_H, `N_STACK, cycle_cnt);
    if (error_cnt == 0) $display("  PASS!!");
    else $display("  FAIL!! %0d errors", error_cnt);
    $display("============================================================");
    $finish;
end

endmodule
