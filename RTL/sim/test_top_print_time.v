`timescale 1ns/100ps

//--------------------------------------------------------------------------------------------------
// Options (can be overridden by +define+NAME=VALUE in sim.sh)
//--------------------------------------------------------------------------------------------------
`ifndef CYCLE
    `define CYCLE 20
`endif

`ifndef MAX_CYCLE
    `define MAX_CYCLE 2000000000        // timeout, counted from the end of reset
`endif

`ifndef IMG_W
    `define IMG_W 1024                  // DPC and WB only support 1024 x 1024
`endif

`ifndef IMG_H
    `define IMG_H 1024
`endif

`ifndef N_CAL
    `define N_CAL 5                     // number of bias / dark / flat frames
`endif

`ifndef N_STACK
    `define N_STACK 8                   // number of light frames (TEST_ALL)
`endif

`ifndef ERR_SHOW
    `define ERR_SHOW 10                 // print at most ERR_SHOW errors per region
`endif

// pattern folders
`ifndef PAT
    `define PAT "./pat"                 // single-stage tests
`endif

`ifndef IO_IN
    `define IO_IN "./in_out_pat/in_out_pat/input"
`endif

`ifndef IO_OUT
    `define IO_OUT "./in_out_pat/in_out_pat/output"
`endif

// CFG values from Python (WB gain, asinh LUT)
// BP_FILE is not written to CFG: only used to check the black point computed inside TONEMAP
`ifndef WB_FILE
    `define WB_FILE "./pat/WB/wb_gain.dat"
`endif

`ifndef BP_FILE
    `define BP_FILE "./pat/output/black_point.dat"
`endif

`ifndef LUT_FILE
    `define LUT_FILE "./pat/output/asinh_lut.dat"
`endif

`define PIX_NUM  (`IMG_W*`IMG_H)
`define REG_SIZE 1048576                // 2^20 words per region
`define LIN_END  (21+`N_STACK)          // regions 0 ~ LIN_END-1 : 0~20 + LIGHT_k
`define SLOT_NUM (`LIN_END+3*`N_CAL)    // + BIAS_j, DARK_j, FLAT_j

module test_top();

//--------------------------------------------------------------------------------------------------
// Region numbers (address = {region[25:20], pixel index[19:0]}, pixel index = y * W + x)
//--------------------------------------------------------------------------------------------------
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
localparam R_REF       = 17;            // STACK work regions
localparam R_ACCL      = 18;
localparam R_ACCH      = 19;
localparam R_STK       = 20;            // STACK OUT
localparam R_LIGHT0    = 21;            // LIGHT_k = 21 + k
localparam R_BIAS0     = 32;            // BIAS_j = 32 + j
localparam R_DARK0     = 42;            // DARK_j = 42 + j
localparam R_FLAT0     = 52;            // FLAT_j = 52 + j

// CFG register addresses
localparam CFG_RUN_MASK = 10'h000;
localparam CFG_WB_R     = 10'h002;      // WB_R, WB_G, WB_B   : 0x002 ~ 0x004
                                        // 0x005 ~ 0x007 reserved (black point inside TONEMAP)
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

//--------------------------------------------------------------------------------------------------
// DUT
//--------------------------------------------------------------------------------------------------
ASTRO_TOP #(.IMG_W(`IMG_W), .IMG_H(`IMG_H), .N_CAL(`N_CAL), .N_STACK(`N_STACK)) u_DUT(
    .clk(clk), .rst_n(rst_n),
    .start(start), .done(done),
    .cfg_we(cfg_we), .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata),
    .mem_wen(mem_wen), .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata)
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
        if (region < `LIN_END)
            slot_of = region;
        else if ((region >= R_BIAS0) && (region < R_BIAS0 + `N_CAL))
            slot_of = `LIN_END + (region - R_BIAS0);
        else if ((region >= R_DARK0) && (region < R_DARK0 + `N_CAL))
            slot_of = `LIN_END + `N_CAL + (region - R_DARK0);
        else if ((region >= R_FLAT0) && (region < R_FLAT0 + `N_CAL))
            slot_of = `LIN_END + 2*`N_CAL + (region - R_FLAT0);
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
// Clock generation
//--------------------------------------------------------------------------------------------------
initial begin
    clk = 0;
    while(1) begin
        #(`CYCLE/2) clk = ~clk;
    end
end

//--------------------------------------------------------------------------------------------------
// Waveform generation (only with +define+DUMP; the memory model is not dumped)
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
// Progress: print when each stage of the DUT finishes (simulation only, reads DUT internal signals)
//--------------------------------------------------------------------------------------------------
always @(negedge clk) begin
    if (reset_flag) begin
        if (u_DUT.done_master  === 1'b1) $display("[cycle %0d] MASTER   done", cycle_cnt);
        if (u_DUT.done_correct === 1'b1) $display("[cycle %0d] CORRECT  done (frame %0d)", cycle_cnt, u_DUT.frm_k);
        if (u_DUT.done_dpc     === 1'b1) $display("[cycle %0d] DPC      done (frame %0d)", cycle_cnt, u_DUT.frm_k);
        if (u_DUT.done_stack   === 1'b1) $display("[cycle %0d] STACK    done (frame %0d)", cycle_cnt, u_DUT.frm_k);
        if (u_DUT.done_demo    === 1'b1) $display("[cycle %0d] DEMOSAIC done", cycle_cnt);
        if (u_DUT.wb_one_done  === 1'b1) $display("[cycle %0d] WB       done (ch %0d)", cycle_cnt, u_DUT.wb_ch);
        if (u_DUT.done_tone    === 1'b1) $display("[cycle %0d] TONEMAP  done", cycle_cnt);
    end
end

//--------------------------------------------------------------------------------------------------
// Tasks: load a region / compare a region / write CFG
//--------------------------------------------------------------------------------------------------
reg [15:0] gold_buf [0:`REG_SIZE-1];
reg [8*100-1:0] fname;
integer error_cnt;

task load_region;
    input integer region;
    input [8*100-1:0] file;
    integer base;
    begin
        base = slot_of(region) * `REG_SIZE;
        $readmemb(file, dram, base, base + `PIX_NUM - 1);
    end
endtask

// bias / dark / flat j = 0 ~ N_CAL-1
//   use_io = 0 : ./pat/M31_bin (single-stage test), 1 : in_out_pat input (TEST_ALL)
task load_cal_frames;
    input use_io;
    integer j;
    begin
        for (j = 0; j < `N_CAL; j = j + 1) begin
            if (use_io) $sformat(fname, {`IO_IN, "/bias_%0d.dat"}, j);
            else        $sformat(fname, {`PAT, "/M31_bin/bias_%0d.dat"}, j);
            load_region(R_BIAS0 + j, fname);
            if (use_io) $sformat(fname, {`IO_IN, "/dark_%0d.dat"}, j);
            else        $sformat(fname, {`PAT, "/M31_bin/dark_%0d.dat"}, j);
            load_region(R_DARK0 + j, fname);
            if (use_io) $sformat(fname, {`IO_IN, "/flat_%0d.dat"}, j);
            else        $sformat(fname, {`PAT, "/M31_bin/flat_%0d.dat"}, j);
            load_region(R_FLAT0 + j, fname);
        end
    end
endtask

// light k = 0 ~ N_STACK-1 (in_out_pat input)
task load_light_frames;
    integer k;
    begin
        for (k = 0; k < `N_STACK; k = k + 1) begin
            $sformat(fname, {`IO_IN, "/light_%0d.dat"}, k);
            load_region(R_LIGHT0 + k, fname);
        end
    end
endtask

task compare_region;
    input integer region;
    input [8*100-1:0] file;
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
    $readmemb(`WB_FILE, wb_list);
    $readmemb(`BP_FILE, bp_list);
    $readmemb(`LUT_FILE, lut_list);
end

//--------------------------------------------------------------------------------------------------
// Black point check: when TONEMAP starts mapping a color, compare its BP with BP_FILE
// (simulation only, reads TONEMAP internal signals; state 7 = MAP)
//--------------------------------------------------------------------------------------------------
reg tone_map_d;

initial tone_map_d = 1'b0;

always @(negedge clk) begin
    if (reset_flag) begin
        if ((u_DUT.u_tonemap.state == 4'd7) && ~tone_map_d) begin
            if (u_DUT.u_tonemap.bp_sel === bp_list[u_DUT.u_tonemap.ch]) begin
                $display("[cycle %0d] TONEMAP  BP ch %0d = %0d (match)", cycle_cnt,
                         u_DUT.u_tonemap.ch, u_DUT.u_tonemap.bp_sel);
            end else begin
                $display("X  [cycle %0d] TONEMAP  BP ch %0d = %0d, golden = %0d", cycle_cnt,
                         u_DUT.u_tonemap.ch, u_DUT.u_tonemap.bp_sel, bp_list[u_DUT.u_tonemap.ch]);
                error_cnt = error_cnt + 1;
            end
        end
        tone_map_d = (u_DUT.u_tonemap.state == 4'd7);
    end
end

//--------------------------------------------------------------------------------------------------
// Per-stage compare (single-stage tests, ./pat)
//--------------------------------------------------------------------------------------------------
task compare_master;
    begin
        compare_region(R_MBIAS, {`PAT, "/calibrate/master_bias.dat"}, "MBIAS");
        compare_region(R_MDARK, {`PAT, "/calibrate/master_dark.dat"}, "MDARK");
        compare_region(R_GAIN,  {`PAT, "/calibrate/gain.dat"},        "GAIN");
        `ifdef CHECK_FHAT
        compare_region(R_FHAT,  {`PAT, "/calibrate/master_flat.dat"}, "FHAT");
        `endif
    end
endtask

task compare_correct;
    begin
        compare_region(R_CAL, {`PAT, "/light_correct/light_corr_0.dat"}, "CAL");
    end
endtask

task compare_dpc;
    begin
        compare_region(R_DPC, {`PAT, "/DPC_fix/light_0.dat"}, "DPC");
    end
endtask

task compare_demo;
    begin
        compare_region(R_DEMO_R, {`PAT, "/Demosaic/light_0_R.dat"}, "DEMO_R");
        compare_region(R_DEMO_G, {`PAT, "/Demosaic/light_0_G.dat"}, "DEMO_G");
        compare_region(R_DEMO_B, {`PAT, "/Demosaic/light_0_B.dat"}, "DEMO_B");
    end
endtask

task compare_wb;
    begin
        compare_region(R_WB_R, {`PAT, "/WB/light_0_R.dat"}, "WB_R");
        compare_region(R_WB_G, {`PAT, "/WB/light_0_G.dat"}, "WB_G");
        compare_region(R_WB_B, {`PAT, "/WB/light_0_B.dat"}, "WB_B");
    end
endtask

task compare_tone;
    begin
        compare_region(R_OUT_R, {`PAT, "/output/light_0_R.dat"}, "OUT_R");
        compare_region(R_OUT_G, {`PAT, "/output/light_0_G.dat"}, "OUT_G");
        compare_region(R_OUT_B, {`PAT, "/output/light_0_B.dat"}, "OUT_B");
    end
endtask

// whole pipeline: only the final output has a golden
task compare_all;
    begin
        compare_region(R_OUT_R, {`IO_OUT, "/light_0_R.dat"}, "OUT_R");
        compare_region(R_OUT_G, {`IO_OUT, "/light_0_G.dat"}, "OUT_G");
        compare_region(R_OUT_B, {`IO_OUT, "/light_0_B.dat"}, "OUT_B");
    end
endtask

//--------------------------------------------------------------------------------------------------
// Main flow: preload -> reset -> CFG -> start -> wait done -> compare
// RUN_MASK: bit0 MASTER, bit1 CORRECT, bit2 DPC, bit3 DEMOSAIC, bit4 WB, bit5 TONEMAP, bit6 STACK
//--------------------------------------------------------------------------------------------------
reg [6:0] run_mask;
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
        run_mask = 7'b0000001;
        load_cal_frames(1'b0);
    `elsif TEST_CORRECT
        test_name = "CORRECT";
        run_mask = 7'b0000010;
        load_region(R_LIGHT0, {`PAT, "/M31_bin/light_0.dat"});     // k = 0
        load_region(R_MDARK,  {`PAT, "/calibrate/master_dark.dat"});
        load_region(R_GAIN,   {`PAT, "/calibrate/gain.dat"});
    `elsif TEST_DPC
        test_name = "DPC";
        run_mask = 7'b0000100;
        load_region(R_CAL, {`PAT, "/light_correct/light_corr_0.dat"});
        load_region(R_DPC, {`PAT, "/light_correct/light_corr_0.dat"}); // border: CORRECT writes CAL
    `elsif TEST_DEMO
        test_name = "DEMOSAIC";
        run_mask = 7'b0001000;                                      // STACK off: reads region 4
        load_region(R_DPC, {`PAT, "/DPC_fix/light_0.dat"});
    `elsif TEST_WB
        test_name = "WB";
        run_mask = 7'b0010000;
        load_region(R_DEMO_R, {`PAT, "/Demosaic/light_0_R.dat"});
        load_region(R_DEMO_G, {`PAT, "/Demosaic/light_0_G.dat"});
        load_region(R_DEMO_B, {`PAT, "/Demosaic/light_0_B.dat"});
    `elsif TEST_TONE
        test_name = "TONEMAP";
        run_mask = 7'b0100000;
        load_region(R_WB_R, {`PAT, "/WB/light_0_R.dat"});
        load_region(R_WB_G, {`PAT, "/WB/light_0_G.dat"});
        load_region(R_WB_B, {`PAT, "/WB/light_0_B.dat"});
    `elsif TEST_ALL
        test_name = "ALL";
        run_mask = 7'b1111111;
        load_cal_frames(1'b1);
        load_light_frames;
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

    $display("[preload] %0s patterns loaded, start simulation", test_name);

    // 2. Reset
    @(negedge clk); rst_n = 1'b0;
    #(`CYCLE*2)
    @(negedge clk); rst_n = 1'b1;
    reset_flag = 1'b1;
    repeat(3) @(negedge clk);

    // 3. CFG (written before start)
    cfg_write(CFG_RUN_MASK, {9'b0, run_mask});
    for (i = 0; i < 3; i = i + 1) cfg_write(CFG_WB_R + i, wb_list[i]);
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
        compare_all;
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
        $display("| Congratulation ~~ ");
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
    $display("| N_STACK    : %0d", `N_STACK);
    $display("| CFG files  : %0s, %0s", `WB_FILE, `LUT_FILE);
    $display("| BP check   : %0s", `BP_FILE);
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
$display("        .-''''''''-.        ");
$display("      .'  ^      ^  '.      ");
$display("     /   (o)    (o)   \\     ");
$display("    |        __        |    ");
$display("    |   \\__________/   |    ");
$display("     \\   \\  \\__/  /   /     ");
$display("      '. '--------' .'      ");
$display("        '-........-'        ");
end
endtask

endmodule
