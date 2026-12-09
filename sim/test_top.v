`timescale 1ns/100ps

//--------------------------------------------------------------------------------------------------
// Options (can be overridden by +define+NAME=VALUE in sim.sh)
//--------------------------------------------------------------------------------------------------
`ifndef CYCLE
    `define CYCLE 20
`endif

`ifndef MAX_CYCLE
    `define MAX_CYCLE 300000000         // timeout, counted from the end of reset
`endif

`ifndef IMG_W
    `define IMG_W 1024
`endif

`ifndef IMG_H
    `define IMG_H 1024
`endif

`ifndef N_CAL
    `define N_CAL 5                     // number of bias / dark / flat frames
`endif

`ifndef DPC_TH
    `define DPC_TH 160
`endif

`ifndef ERR_SHOW
    `define ERR_SHOW 10                 // print at most ERR_SHOW errors per region
`endif

`define PIX_NUM  (`IMG_W*`IMG_H)
`define REG_SIZE 1048576                // 2^20 words per region
`define SLOT_NUM (17+3*`N_CAL)          // regions 0~16, BIAS_j, DARK_j, FLAT_j

module test_top();

//--------------------------------------------------------------------------------------------------
// Region numbers (address = {region[25:20], pixel index[19:0]}, pixel index = y * W + x)
//--------------------------------------------------------------------------------------------------
localparam R_LIGHT     = 0;
localparam R_MDARK     = 1;
localparam R_GAIN      = 2;
localparam R_CAL       = 3;
localparam R_DPC       = 4;
localparam R_DEMO_R    = 5;
localparam R_DEMO_G    = 6;
localparam R_DEMO_B    = 7;
localparam R_WB_R      = 8;
localparam R_WB_G      = 9;
localparam R_WB_B      = 10;
localparam R_OUT_R     = 11;
localparam R_OUT_G     = 12;
localparam R_OUT_B     = 13;
localparam R_MBIAS     = 14;
localparam R_MFLAT_RAW = 15;            // not compared
localparam R_FHAT      = 16;
localparam R_BIAS0     = 32;            // BIAS_j = 32 + j
localparam R_DARK0     = 42;            // DARK_j = 42 + j
localparam R_FLAT0     = 52;            // FLAT_j = 52 + j

// CFG register addresses
localparam CFG_RUN_MASK = 10'h000;
localparam CFG_DPC_TH   = 10'h001;
localparam CFG_WB_R     = 10'h002;      // WB_R, WB_G, WB_B   : 0x002 ~ 0x004
localparam CFG_BP_R     = 10'h005;      // BP_R, BP_G, BP_B   : 0x005 ~ 0x007
localparam CFG_LUT      = 10'h100;      // LUT[0] ~ LUT[256]  : 0x100 ~ 0x200

//--------------------------------------------------------------------------------------------------
// Signals
//--------------------------------------------------------------------------------------------------
reg clk;
reg rst_n;
reg start;
wire done;

reg cfg_we;                             // active low
reg [9:0] cfg_addr;
reg [15:0] cfg_wdata;

wire mem_wen;                           // active low: 0 = write, 1 = read
wire [25:0] mem_addr;
wire [15:0] mem_wdata;
wire [15:0] mem_rdata;

wire lb_ren;                            // active low
wire [9:0] lb_raddr;
wire [63:0] lb_rdata;
wire lb_wen;                            // active low
wire [9:0] lb_waddr;
wire [63:0] lb_wdata;

//--------------------------------------------------------------------------------------------------
// DUT
//--------------------------------------------------------------------------------------------------
ASTRO_TOP #(.IMG_W(`IMG_W), .IMG_H(`IMG_H), .N_CAL(`N_CAL)) u_DUT(
    .clk(clk), .rst_n(rst_n),
    .start(start), .done(done),
    .cfg_we(cfg_we), .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata),
    .mem_wen(mem_wen), .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata),
    .lb_ren(lb_ren), .lb_raddr(lb_raddr), .lb_rdata(lb_rdata),
    .lb_wen(lb_wen), .lb_waddr(lb_waddr), .lb_wdata(lb_wdata)
);

//--------------------------------------------------------------------------------------------------
// External memory model (off-chip DRAM)
//   - Only the regions in use are allocated (slot = compact index of a region)
//   - mem_wen = 0 : write mem_wdata at the rising edge
//   - mem_wen = 1 : read, mem_rdata is valid one cycle later
//--------------------------------------------------------------------------------------------------
reg [15:0] dram [0:`SLOT_NUM*`REG_SIZE-1];
reg [15:0] mem_rdata_r;
integer wr_slot, rd_slot;
integer illegal_cnt;

assign mem_rdata = mem_rdata_r;

function integer slot_of;
    input [5:0] region;
    begin
        if (region <= 6'd16)
            slot_of = region;
        else if ((region >= R_BIAS0) && (region < R_BIAS0 + `N_CAL))
            slot_of = 17 + (region - R_BIAS0);
        else if ((region >= R_DARK0) && (region < R_DARK0 + `N_CAL))
            slot_of = 17 + `N_CAL + (region - R_DARK0);
        else if ((region >= R_FLAT0) && (region < R_FLAT0 + `N_CAL))
            slot_of = 17 + 2*`N_CAL + (region - R_FLAT0);
        else
            slot_of = -1;
    end
endfunction

initial begin
    illegal_cnt = 0;
    mem_rdata_r = 16'hx;
end

always @(posedge clk) begin
    if (mem_wen === 1'b0) begin
        wr_slot = slot_of(mem_addr[25:20]);
        if ((wr_slot < 0) || (mem_addr[19:0] >= `PIX_NUM)) begin
            illegal_cnt = illegal_cnt + 1;
            if (illegal_cnt <= `ERR_SHOW)
                $display("X  Illegal write: addr = %h (region %0d, index %0d)", mem_addr, mem_addr[25:20], mem_addr[19:0]);
        end else begin
            dram[wr_slot*`REG_SIZE + mem_addr[19:0]] <= mem_wdata;
        end
    end else if (mem_wen === 1'b1) begin
        rd_slot = slot_of(mem_addr[25:20]);
        if (rd_slot < 0)
            mem_rdata_r <= 16'hx;
        else
            mem_rdata_r <= dram[rd_slot*`REG_SIZE + mem_addr[19:0]];
    end
end

//--------------------------------------------------------------------------------------------------
// SRAM_A model (on-chip line buffer of DPC), 1024 x 64 bit, fixed 1-cycle read latency
//   - lb_ren = 0 : read, lb_rdata is valid one cycle later; otherwise lb_rdata holds
//   - lb_wen = 0 : write
//--------------------------------------------------------------------------------------------------
reg [63:0] sram_a [0:1023];
reg [63:0] lb_rdata_r;

assign lb_rdata = lb_rdata_r;

always @(posedge clk) begin
    if (lb_wen === 1'b0) sram_a[lb_waddr] <= lb_wdata;
    if (lb_ren === 1'b0) lb_rdata_r <= sram_a[lb_raddr];
end

//--------------------------------------------------------------------------------------------------
// Clock generation
//--------------------------------------------------------------------------------------------------
initial begin
    clk = 0;
    while(1) begin
        #(`CYCLE/2) clk = ~clk;
    end
end

//--------------------------------------------------------------------------------------------------
// Waveform generation (only with +define+DUMP; the memory models are not dumped)
//--------------------------------------------------------------------------------------------------
`ifdef DUMP
initial begin
    $fsdbDumpfile("test_top.fsdb");
    $fsdbDumpvars(1, test_top);
    $fsdbDumpvars(0, u_DUT, "+mda");
end
`endif

//--------------------------------------------------------------------------------------------------
// Timeout
//--------------------------------------------------------------------------------------------------
reg reset_flag;

initial begin
    wait(reset_flag == 1'b1);
    repeat(`MAX_CYCLE) @(posedge clk);
    $display("XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX");
    $display("X                                               X");
    $display("X   Error!!! Your Simulation Time is Too Long   X");
    $display("X                                               X");
    $display("XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX");
    $finish;
end

//--------------------------------------------------------------------------------------------------
// Cycle counter
//--------------------------------------------------------------------------------------------------
integer cycle_cnt;

initial begin
    cycle_cnt = 0;
    wait(reset_flag == 1'b1);
    while(1) begin
        @(posedge clk) cycle_cnt = cycle_cnt + 1;
    end
end

//--------------------------------------------------------------------------------------------------
// Tasks: load a region / compare a region / write CFG
//--------------------------------------------------------------------------------------------------
reg [15:0] gold_buf [0:`REG_SIZE-1];
reg [8*80-1:0] fname;
integer error_cnt;

task load_region;
    input integer region;
    input [8*80-1:0] file;
    integer base;
    begin
        base = slot_of(region) * `REG_SIZE;
        $readmemb(file, dram, base, base + `PIX_NUM - 1);
    end
endtask

task load_cal_frames;
    integer j;
    begin
        for (j = 0; j < `N_CAL; j = j + 1) begin
            $sformat(fname, "./pat/M31_bin/bias_%0d.dat", j);
            load_region(R_BIAS0 + j, fname);
            $sformat(fname, "./pat/M31_bin/dark_%0d.dat", j);
            load_region(R_DARK0 + j, fname);
            $sformat(fname, "./pat/M31_bin/flat_%0d.dat", j);
            load_region(R_FLAT0 + j, fname);
        end
    end
endtask

task compare_region;
    input integer region;
    input [8*80-1:0] file;
    input [8*12-1:0] name;
    integer k, base, region_err;
    begin
        for (k = 0; k < `REG_SIZE; k = k + 1) gold_buf[k] = 16'hx;
        $readmemb(file, gold_buf, 0, `PIX_NUM - 1);

        base = slot_of(region) * `REG_SIZE;
        region_err = 0;
        for (k = 0; k < `PIX_NUM; k = k + 1) begin
            if (dram[base + k] !== gold_buf[k]) begin
                region_err = region_err + 1;
                if (region_err <= `ERR_SHOW)
                    $display("X  [%0s] row %4d, col %4d : DUT = %h, expected = %h",
                             name, k / `IMG_W, k % `IMG_W, dram[base + k], gold_buf[k]);
            end
        end
        error_cnt = error_cnt + region_err;
        $display("| Region %2d %0s : %0d error(s)", region, name, region_err);
    end
endtask

task cfg_write;
    input [9:0] addr;
    input [15:0] data;
    begin
        @(negedge clk);
        cfg_we = 1'b0;
        cfg_addr = addr;
        cfg_wdata = data;
    end
endtask

//--------------------------------------------------------------------------------------------------
// CFG values from Python
//--------------------------------------------------------------------------------------------------
reg [15:0] wb_list [0:2];
reg [15:0] bp_list [0:2];
reg [7:0] lut_list [0:256];

initial begin
    $readmemb("./pat/WB/wb_gain.dat", wb_list);
    $readmemb("./pat/output/black_point.dat", bp_list);
    $readmemb("./pat/output/asinh_lut.dat", lut_list);
end

//--------------------------------------------------------------------------------------------------
// Per-stage preload and compare
//--------------------------------------------------------------------------------------------------
task compare_master;
    begin
        compare_region(R_MBIAS, "./pat/calibrate/master_bias.dat", "MBIAS");
        compare_region(R_MDARK, "./pat/calibrate/master_dark.dat", "MDARK");
        compare_region(R_GAIN,  "./pat/calibrate/gain.dat",        "GAIN");
        `ifdef CHECK_FHAT
        compare_region(R_FHAT,  "./pat/calibrate/master_flat.dat", "FHAT");
        `endif
    end
endtask

task compare_correct;
    begin
        compare_region(R_CAL, "./pat/light_correct/light_corr_0.dat", "CAL");
    end
endtask

task compare_dpc;
    begin
        compare_region(R_DPC, "./pat/DPC_fix/light_0.dat", "DPC");
    end
endtask

task compare_demo;
    begin
        compare_region(R_DEMO_R, "./pat/Demosaic/light_0_R.dat", "DEMO_R");
        compare_region(R_DEMO_G, "./pat/Demosaic/light_0_G.dat", "DEMO_G");
        compare_region(R_DEMO_B, "./pat/Demosaic/light_0_B.dat", "DEMO_B");
    end
endtask

task compare_wb;
    begin
        compare_region(R_WB_R, "./pat/WB/light_0_R.dat", "WB_R");
        compare_region(R_WB_G, "./pat/WB/light_0_G.dat", "WB_G");
        compare_region(R_WB_B, "./pat/WB/light_0_B.dat", "WB_B");
    end
endtask

task compare_tone;
    begin
        compare_region(R_OUT_R, "./pat/output/light_0_R.dat", "OUT_R");
        compare_region(R_OUT_G, "./pat/output/light_0_G.dat", "OUT_G");
        compare_region(R_OUT_B, "./pat/output/light_0_B.dat", "OUT_B");
    end
endtask

//--------------------------------------------------------------------------------------------------
// Main flow: preload -> reset -> CFG -> start -> wait done -> compare
//--------------------------------------------------------------------------------------------------
reg [5:0] run_mask;
reg [8*12-1:0] test_name;
integer i;
integer start_cycle, run_cycle;

initial begin
    rst_n = 1'b1;
    start = 1'b0;
    cfg_we = 1'b1;
    cfg_addr = 10'h0;
    cfg_wdata = 16'h0;
    reset_flag = 1'b0;
    error_cnt = 0;

    // 1. Preload
    `ifdef TEST_MASTER
        test_name = "MASTER";
        run_mask = 6'b000001;
        load_cal_frames;
    `elsif TEST_CORRECT
        test_name = "CORRECT";
        run_mask = 6'b000010;
        load_region(R_LIGHT, "./pat/M31_bin/light_0.dat");
        load_region(R_MDARK, "./pat/calibrate/master_dark.dat");
        load_region(R_GAIN,  "./pat/calibrate/gain.dat");
    `elsif TEST_DPC
        test_name = "DPC";
        run_mask = 6'b000100;
        load_region(R_CAL, "./pat/light_correct/light_corr_0.dat");
    `elsif TEST_DEMO
        test_name = "DEMOSAIC";
        run_mask = 6'b001000;
        load_region(R_DPC, "./pat/DPC_fix/light_0.dat");
    `elsif TEST_WB
        test_name = "WB";
        run_mask = 6'b010000;
        load_region(R_DEMO_R, "./pat/Demosaic/light_0_R.dat");
        load_region(R_DEMO_G, "./pat/Demosaic/light_0_G.dat");
        load_region(R_DEMO_B, "./pat/Demosaic/light_0_B.dat");
    `elsif TEST_TONE
        test_name = "TONEMAP";
        run_mask = 6'b100000;
        load_region(R_WB_R, "./pat/WB/light_0_R.dat");
        load_region(R_WB_G, "./pat/WB/light_0_G.dat");
        load_region(R_WB_B, "./pat/WB/light_0_B.dat");
    `elsif TEST_ALL
        test_name = "ALL";
        run_mask = 6'b111111;
        load_region(R_LIGHT, "./pat/M31_bin/light_0.dat");
        load_cal_frames;
    `else
        $display("XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX");
        $display("X                                                                    X");
        $display("X   Error!!! Please define one TEST_xxx in sim.sh                    X");
        $display("X   TEST_MASTER / TEST_CORRECT / TEST_DPC / TEST_DEMO / TEST_WB /    X");
        $display("X   TEST_TONE / TEST_ALL                                             X");
        $display("X                                                                    X");
        $display("XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX");
        $finish;
    `endif

    // 2. Reset
    @(negedge clk); rst_n = 1'b0;
    #(`CYCLE*2)
    @(negedge clk); rst_n = 1'b1;
    reset_flag = 1'b1;
    repeat(3) @(negedge clk);

    // 3. CFG (written before start)
    cfg_write(CFG_RUN_MASK, {10'b0, run_mask});
    cfg_write(CFG_DPC_TH, `DPC_TH);
    for (i = 0; i < 3; i = i + 1) cfg_write(CFG_WB_R + i, wb_list[i]);
    for (i = 0; i < 3; i = i + 1) cfg_write(CFG_BP_R + i, bp_list[i]);
    for (i = 0; i < 257; i = i + 1) cfg_write(CFG_LUT + i, {8'b0, lut_list[i]});
    @(negedge clk);
    cfg_we = 1'b1;
    cfg_addr = 10'hx;
    cfg_wdata = 16'hx;

    // 4. Start (1-cycle pulse)
    @(negedge clk);
    start = 1'b1;
    start_cycle = cycle_cnt;
    @(negedge clk);
    start = 1'b0;

    // 5. Wait for done (1-cycle pulse)
    while (done !== 1'b1) @(negedge clk);
    run_cycle = cycle_cnt - start_cycle;

    // 6. Compare whole regions
    $display("====================== Simulation Summary =======================");
    $display("| Test: %0s", test_name);
    `ifdef TEST_MASTER
        compare_master;
    `elsif TEST_CORRECT
        compare_correct;
    `elsif TEST_DPC
        compare_dpc;
    `elsif TEST_DEMO
        compare_demo;
    `elsif TEST_WB
        compare_wb;
    `elsif TEST_TONE
        compare_tone;
    `elsif TEST_ALL
        compare_master;
        compare_correct;
        compare_dpc;
        compare_demo;
        compare_wb;
        compare_tone;
    `endif

    if (illegal_cnt != 0)
        $display("| Illegal write: %0d", illegal_cnt);
    error_cnt = error_cnt + illegal_cnt;

    $display("| Total %0d Error", error_cnt);
    $display("| Total Cycle: %0d (start -> done)", run_cycle);

    if (error_cnt != 0) begin
        $display("XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX");
        $display("X                                                 X");
        $display("X   Error!!! %0d pixels are failed... (T ~ T)", error_cnt);
        $display("X                                                 X");
        $display("XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX");
    end else begin
        $display("| Congradulation ~~ ");
        display_image();
    end

    display_setting();
    $finish;
end

task display_setting;
begin
    $display("---------------------------- Setting -----------------------------");
    $display("| Image size : %0d x %0d", `IMG_W, `IMG_H);
    $display("| N_CAL      : %0d", `N_CAL);
    $display("| DPC_TH     : %0d", `DPC_TH);
    `ifdef CHECK_FHAT
    $display("| CHECK_FHAT : on");
    `else
    $display("| CHECK_FHAT : off");
    `endif
    $display("------------------------------------------------------------------");
end
endtask

task display_image;
begin
$display("        .-''''''-.        ");
$display("      .'          '.      ");
$display("     /   O      O   \\     ");
$display("    |                |    ");
$display("    |      \\__/      |    ");
$display("     \\              /     ");
$display("      '.          .'      ");
$display("        '-......-'        ");
end
endtask

endmodule
