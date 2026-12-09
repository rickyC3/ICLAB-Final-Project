//==================================================================================================
//  Description: TestBench of DEMOSAIC（Final Project）
//  Date: 2026/12/09
//
//  共同記憶體介面：單一 port 同步 SRAM
//    mem_wen = 0 寫：該拍 posedge 寫入
//    mem_wen = 1 讀：該拍 posedge 讀出，mem_rdata 下一拍有效
//    位址 = {區號[25:20], 像素索引[19:0]}
//  區號：4 DPC（輸入）、5 DEMO_R、6 DEMO_G、7 DEMO_B
//
//  每張照片：dpc_k.dat 載入區 4 → start → done → 比對區 5、6、7
//  另外檢查：只能寫 5、6、7，只能讀 4，busy = 0 時不能寫，done 後 busy 拉低
//
//  pat/（gen_demo_pat.py 或 copy_demo_pat.bat 產生）：
//    輸入  dpc_0~(N_LIGHT-1).dat                 （data/DPC_fix/light_k.dat）
//    答案  demo_k_R.dat、demo_k_G.dat、demo_k_B.dat （data/Demosaic/light_k_{R,G,B}.dat）
//  加 +define+PAT_HEX 改用 $readmemh
//==================================================================================================
`timescale 1ns/100ps
`define CYCLE 10

`ifndef IMG_W
    `define IMG_W 1024
`endif

`ifndef IMG_H
    `define IMG_H 1024
`endif

`ifndef N_LIGHT
    `define N_LIGHT 1
`endif

`ifndef MAX_CYCLE
    `define MAX_CYCLE 200000000
`endif

`ifndef PAT_DIR
    `define PAT_DIR "./pat"
`endif

module test_demosaic();

localparam PIX_NUM = `IMG_W * `IMG_H;
localparam NL = `N_LIGHT;
//區號
localparam DPC = 4, DEMO_R = 5, DEMO_G = 6, DEMO_B = 7;

reg clk;
reg rst_n;

reg start;
wire busy, done;
wire mem_wen;
wire [25:0] mem_addr;
wire [15:0] mem_wdata;
reg [15:0] mem_rdata;

//外部記憶體：區 4~7
reg [15:0] mem [0:4*PIX_NUM-1];
reg [15:0] golden [0:PIX_NUM-1];

reg reset_flag;
reg [8*128-1:0] fname;
integer i, k, t0;
integer total_err, cycle_cnt, d_cycle, wr_cnt;

DEMOSAIC #(.IMG_W(`IMG_W), .IMG_H(`IMG_H)) u_DUT(
    .clk(clk), .rst_n(rst_n),
    .start(start), .busy(busy), .done(done),
    .mem_wen(mem_wen), .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata)
);

//{區號, 像素} → mem 索引（區 4~7）
function integer idx;
    input integer region;
    input integer pix;
    begin
        idx = (region - DPC) * PIX_NUM + pix;
    end
endfunction

task load_region;
    input [8*128-1:0] path;
    input integer region;
    integer base;
    begin
        base = idx(region, 0);
`ifdef PAT_HEX
        $readmemh(path, mem, base, base + PIX_NUM - 1);
`else
        $readmemb(path, mem, base, base + PIX_NUM - 1);
`endif
    end
endtask

//------------------------------------------------------------------ clock、timeout
initial begin
    clk = 0;
    while(1) begin
        #(`CYCLE/2) clk = ~clk;
    end
end

`ifdef FSDB
initial begin
    $fsdbDumpfile("test_demosaic.fsdb");
    $fsdbDumpvars("+mda");
end
`endif

initial begin
    wait(reset_flag == 1);
    repeat(`MAX_CYCLE) @(posedge clk);
    $display("XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX");
    $display("X                                               X");
    $display("X   Error!!! Your Simulation Time is Too Long   X");
    $display("X                                               X");
    $display("XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX");
    $finish;
end

initial begin
    cycle_cnt = 0;
    wait(reset_flag == 1);
    while(1) begin
        @(posedge clk) cycle_cnt = cycle_cnt + 1;
    end
end

//------------------------------------------------------------------ SRAM 模型
always @(posedge clk) begin
    if (reset_flag && rst_n) begin
        if (!mem_wen) begin
            if (!busy) begin
                $display("[ERROR] cycle %0d：busy = 0 時寫入", cycle_cnt);
                total_err = total_err + 1;
            end
            if ((mem_addr[25:20] < DEMO_R) || (mem_addr[25:20] > DEMO_B)) begin
                if (total_err < 10) $display("[ERROR] cycle %0d：寫到區 %0d", cycle_cnt, mem_addr[25:20]);
                total_err = total_err + 1;
            end else begin
                mem[idx(mem_addr[25:20], mem_addr[19:0])] <= mem_wdata;
            end
            wr_cnt = wr_cnt + 1;
        end else if (busy) begin
            if ((mem_addr[25:20] != DPC) && (mem_addr != 26'd0)) begin   //閒置時讀位址 0 不算
                if (total_err < 10) $display("[ERROR] cycle %0d：讀區 %0d", cycle_cnt, mem_addr[25:20]);
                total_err = total_err + 1;
                mem_rdata <= 16'hxxxx;
            end else if (mem_addr[25:20] == DPC) begin
                mem_rdata <= mem[idx(DPC, mem_addr[19:0])];
            end else begin
                mem_rdata <= 16'hxxxx;
            end
        end
    end
end

//------------------------------------------------------------------ 比對
task check_region;
    input [8*128-1:0] path;
    input integer region;
    input [8*16-1:0] name;
    integer err, base;
    begin
`ifdef PAT_HEX
        $readmemh(path, golden);
`else
        $readmemb(path, golden);
`endif
        base = idx(region, 0);
        err = 0;
        for (i = 0; i < PIX_NUM; i = i + 1) begin
            if (mem[base + i] !== golden[i]) begin
                if (err < 5) begin
                    $display("[ERROR] %0s (y=%0d, x=%0d) 輸出 %0d，答案 %0d", name, i / `IMG_W, i % `IMG_W, mem[base + i], golden[i]);
                end
                err = err + 1;
            end
        end
        if (err == 0) $display("  區 %0d %0s：全部正確", region, name);
        else $display("  區 %0d %0s：錯誤 %0d 個", region, name, err);
        total_err = total_err + err;
    end
endtask

//------------------------------------------------------------------ main
initial begin
    rst_n = 1;
    start = 0;
    reset_flag = 0;
    total_err = 0;
    wr_cnt = 0;
    mem_rdata = 0;
    d_cycle = 0;
    for (i = 0; i < 4 * PIX_NUM; i = i + 1) mem[i] = 16'hxxxx;

    @(negedge clk) rst_n = 0;
    repeat(3) @(negedge clk);
    rst_n = 1;
    reset_flag = 1;

    for (k = 0; k < NL; k = k + 1) begin
        //輸出區先清成 x，確認每個像素都有寫到
        for (i = PIX_NUM; i < 4 * PIX_NUM; i = i + 1) mem[i] = 16'hxxxx;
        $sformat(fname, "%0s/dpc_%0d.dat", `PAT_DIR, k);
        load_region(fname, DPC);

        @(negedge clk) start = 1;
        t0 = cycle_cnt;
        @(negedge clk) start = 0;
        if (!busy) begin
            $display("[ERROR] start 之後 busy 沒有拉高");
            total_err = total_err + 1;
        end
        wait(done == 1);
        d_cycle = d_cycle + (cycle_cnt - t0);
        @(negedge clk);   //此時還在 DONE
        @(negedge clk);   //回到 IDLE，busy 應為 0
        if (busy) begin
            $display("[ERROR] done 之後 busy 沒有拉低");
            total_err = total_err + 1;
        end

        $display("============================================================");
        $display("  照片 %0d", k);
        $sformat(fname, "%0s/demo_%0d_R.dat", `PAT_DIR, k);
        check_region(fname, DEMO_R, "R");
        $sformat(fname, "%0s/demo_%0d_G.dat", `PAT_DIR, k);
        check_region(fname, DEMO_G, "G");
        $sformat(fname, "%0s/demo_%0d_B.dat", `PAT_DIR, k);
        check_region(fname, DEMO_B, "B");
    end

    $display("============================================================");
    $display("  影像 %0d x %0d，%0d 張照片，共 %0d cycles（寫 %0d 次）", `IMG_W, `IMG_H, NL, d_cycle, wr_cnt);
    if (total_err == 0) begin
        $display("  PASS!! 全部正確");
    end else begin
        $display("  FAIL!! 錯誤 %0d 個", total_err);
    end
    $display("============================================================");
    $finish;
end

endmodule
