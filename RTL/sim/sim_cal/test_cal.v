//==================================================================================================
//  Description: TestBench of MASTER + CORRECT（Final Project）
//  Date: 2026/12/09
//
//  共同記憶體介面：單一 port 同步 SRAM（每個模組一個 port，接到同一塊 mem）
//    mem_wen = 0 寫：該拍 posedge 寫入
//    mem_wen = 1 讀：該拍 posedge 讀出，mem_rdata 下一拍有效
//    位址 = {區號[25:20], 像素索引[19:0]}
//  區號：0 LIGHT、1 MDARK、2 GAIN、3 CAL、4 DPC、14 MBIAS、15 MFLAT_RAW、16 FHAT、
//        32+j BIAS_j、42+j DARK_j、52+j FLAT_j（j = 0 ~ N_CAL-1）
//
//  1. bias/dark/flat 預載到 32+j、42+j、52+j
//  2. MASTER start → done，比對區 14、1、15、16、2
//  3. CORRECT 每張照片：light_k 載入區 0，start → done，比對區 3、區 4 外圈（內圈不能被寫到）
//  另外檢查：只能寫自己的區、busy = 0 時不能讀寫、讀寫的區要存在、done 後 busy 拉低
//
//  pat/ 由 fixed/gen_cal_pat.py 產生：
//    輸入  bias/dark/flat_0~(N_CAL-1).dat、light_0~(N_LIGHT-1).dat
//    答案  master_bias、master_dark、master_flat_raw、master_flat、gain、light_corr_*.dat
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

`ifndef N_CAL
    `define N_CAL 5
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

module test_cal();

localparam PIX_NUM = `IMG_W * `IMG_H;
localparam N = `N_CAL;
localparam NL = `N_LIGHT;
//區號
localparam LIGHT = 0, MDARK = 1, GAIN = 2, CAL = 3, DPC = 4, MBIAS = 14, MFLAT_RAW = 15, FHAT = 16;
localparam BIAS = 32, DARK = 42, FLAT = 52;
localparam BORDER = 2;
localparam REGION_NUM = 8 + 3 * N;

reg clk;
reg rst_n;

//MASTER
reg m_start;
wire m_busy, m_done;
wire m_wen;
wire [25:0] m_addr;
wire [15:0] m_wdata;
reg [15:0] m_rdata;

//CORRECT
reg c_start;
wire c_busy, c_done;
wire c_wen;
wire [25:0] c_addr;
wire [15:0] c_wdata;
reg [15:0] c_rdata;

//外部記憶體
reg [15:0] mem [0:REGION_NUM*PIX_NUM-1];
reg [15:0] golden [0:PIX_NUM-1];

reg reset_flag;
reg [8*128-1:0] fname;
integer i, n, k;
integer total_err, cycle_cnt, m_cycle, c_cycle;
integer m_rd_cnt, m_wr_cnt, c_rd_cnt, c_wr_cnt;
integer ps_cycle [0:5];
reg [2:0] pass_d;

MASTER #(.IMG_W(`IMG_W), .IMG_H(`IMG_H), .N_CAL(N)) u_MASTER(
    .clk(clk), .rst_n(rst_n),
    .start(m_start), .busy(m_busy), .done(m_done),
    .mem_wen(m_wen), .mem_addr(m_addr), .mem_wdata(m_wdata), .mem_rdata(m_rdata)
);

CORRECT #(.IMG_W(`IMG_W), .IMG_H(`IMG_H)) u_CORRECT(
    .clk(clk), .rst_n(rst_n),
    .start(c_start), .busy(c_busy), .done(c_done),
    .mem_wen(c_wen), .mem_addr(c_addr), .mem_wdata(c_wdata), .mem_rdata(c_rdata)
);

//------------------------------------------------------------------ 位址
//區號轉成 mem 的第幾區，不存在的區回傳 -1
function integer region_map;
    input integer r;
    begin
        if ((r >= 0) && (r <= DPC)) region_map = r;
        else if ((r >= MBIAS) && (r <= FHAT)) region_map = 5 + (r - MBIAS);
        else if ((r >= BIAS) && (r < BIAS + N)) region_map = 8 + (r - BIAS);
        else if ((r >= DARK) && (r < DARK + N)) region_map = 8 + N + (r - DARK);
        else if ((r >= FLAT) && (r < FLAT + N)) region_map = 8 + 2 * N + (r - FLAT);
        else region_map = -1;
    end
endfunction

//{區號, 像素} → mem 索引
function integer idx;
    input integer region;
    input integer pix;
    begin
        idx = region_map(region) * PIX_NUM + pix;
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

//------------------------------------------------------------------ pattern
initial begin
    for (i = 0; i < REGION_NUM * PIX_NUM; i = i + 1) mem[i] = 16'hxxxx;
    for (n = 0; n < N; n = n + 1) begin
        $sformat(fname, "%0s/bias_%0d.dat", `PAT_DIR, n);
        load_region(fname, BIAS + n);
        $sformat(fname, "%0s/dark_%0d.dat", `PAT_DIR, n);
        load_region(fname, DARK + n);
        $sformat(fname, "%0s/flat_%0d.dat", `PAT_DIR, n);
        load_region(fname, FLAT + n);
    end
    $display("pattern 載入完成：%0d x %0d，校正幀各 %0d 張，%0d 張照片", `IMG_W, `IMG_H, N, NL);
end

//------------------------------------------------------------------ clock、timeout
initial begin
    clk = 0;
    while(1) begin
        #(`CYCLE/2) clk = ~clk;
    end
end

`ifdef FSDB
initial begin
    $fsdbDumpfile("test_cal.fsdb");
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

//各 pass 開始的 cycle（看 MASTER 內部的 pass）
always @(posedge clk) begin
    if (!rst_n) begin
        pass_d <= 0;
    end else begin
        pass_d <= u_MASTER.pass;
        if (m_busy && (u_MASTER.pass != pass_d)) begin
            ps_cycle[u_MASTER.pass] = cycle_cnt;
        end
    end
end

//------------------------------------------------------------------ SRAM 模型
//MASTER port：只能寫 14、1、15、2、16
always @(posedge clk) begin
    if (reset_flag && rst_n) begin
        if (!m_wen) begin
            if (!m_busy) begin
                $display("[ERROR] cycle %0d：MASTER busy = 0 時寫入", cycle_cnt);
                total_err = total_err + 1;
            end
            if (!((m_addr[25:20] == MBIAS) || (m_addr[25:20] == MDARK) || (m_addr[25:20] == MFLAT_RAW) ||
                  (m_addr[25:20] == GAIN) || (m_addr[25:20] == FHAT))) begin
                if (total_err < 10) $display("[ERROR] cycle %0d：MASTER 寫到區 %0d", cycle_cnt, m_addr[25:20]);
                total_err = total_err + 1;
            end else begin
                mem[idx(m_addr[25:20], m_addr[19:0])] <= m_wdata;
            end
            m_wr_cnt = m_wr_cnt + 1;
        end else if (m_busy) begin
            if (region_map(m_addr[25:20]) < 0) begin
                if (total_err < 10) $display("[ERROR] cycle %0d：MASTER 讀不存在的區 %0d", cycle_cnt, m_addr[25:20]);
                total_err = total_err + 1;
                m_rdata <= 16'hxxxx;
            end else begin
                m_rdata <= mem[idx(m_addr[25:20], m_addr[19:0])];
            end
            m_rd_cnt = m_rd_cnt + 1;
        end
    end
end
//CORRECT port：只能寫 3、4
always @(posedge clk) begin
    if (reset_flag && rst_n) begin
        if (!c_wen) begin
            if (!c_busy) begin
                $display("[ERROR] cycle %0d：CORRECT busy = 0 時寫入", cycle_cnt);
                total_err = total_err + 1;
            end
            if (!((c_addr[25:20] == CAL) || (c_addr[25:20] == DPC))) begin
                if (total_err < 10) $display("[ERROR] cycle %0d：CORRECT 寫到區 %0d", cycle_cnt, c_addr[25:20]);
                total_err = total_err + 1;
            end else begin
                mem[idx(c_addr[25:20], c_addr[19:0])] <= c_wdata;
            end
            c_wr_cnt = c_wr_cnt + 1;
        end else if (c_busy) begin
            if (region_map(c_addr[25:20]) < 0) begin
                if (total_err < 10) $display("[ERROR] cycle %0d：CORRECT 讀不存在的區 %0d", cycle_cnt, c_addr[25:20]);
                total_err = total_err + 1;
                c_rdata <= 16'hxxxx;
            end else begin
                c_rdata <= mem[idx(c_addr[25:20], c_addr[19:0])];
            end
            c_rd_cnt = c_rd_cnt + 1;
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

//區 4：外圈要等於答案（CAL 的值），內圈 CORRECT 不能寫（保持 x）
task check_dpc_border;
    input [8*128-1:0] path;
    integer err, base, y, x;
    begin
`ifdef PAT_HEX
        $readmemh(path, golden);
`else
        $readmemb(path, golden);
`endif
        base = idx(DPC, 0);
        err = 0;
        for (i = 0; i < PIX_NUM; i = i + 1) begin
            y = i / `IMG_W;
            x = i % `IMG_W;
            if ((y < BORDER) || (y >= `IMG_H - BORDER) || (x < BORDER) || (x >= `IMG_W - BORDER)) begin
                if (mem[base + i] !== golden[i]) begin
                    if (err < 5) $display("[ERROR] 區 4 外圈 (y=%0d, x=%0d) 輸出 %0d，答案 %0d", y, x, mem[base + i], golden[i]);
                    err = err + 1;
                end
            end else if (mem[base + i] !== 16'hxxxx) begin
                if (err < 5) $display("[ERROR] 區 4 內圈 (y=%0d, x=%0d) 被 CORRECT 寫到了", y, x);
                err = err + 1;
            end
        end
        if (err == 0) $display("  區 4 外圈 %0d 圈：全部正確（內圈未被寫到）", BORDER);
        else $display("  區 4 外圈：錯誤 %0d 個", err);
        total_err = total_err + err;
    end
endtask

//------------------------------------------------------------------ main
initial begin
    rst_n = 1;
    m_start = 0;
    c_start = 0;
    reset_flag = 0;
    total_err = 0;
    m_rd_cnt = 0;
    m_wr_cnt = 0;
    c_rd_cnt = 0;
    c_wr_cnt = 0;
    m_rdata = 0;
    c_rdata = 0;

    @(negedge clk) rst_n = 0;
    repeat(3) @(negedge clk);
    rst_n = 1;
    reset_flag = 1;

    //MASTER
    @(negedge clk) m_start = 1;
    ps_cycle[0] = cycle_cnt;
    @(negedge clk) m_start = 0;
    if (!m_busy) begin
        $display("[ERROR] MASTER start 之後 busy 沒有拉高");
        total_err = total_err + 1;
    end
    wait(m_done == 1);
    m_cycle = cycle_cnt - ps_cycle[0];
    @(negedge clk);   //此時還在 DONE（busy 仍為 1）
    @(negedge clk);   //回到 IDLE，busy 應為 0
    if (m_busy) begin
        $display("[ERROR] MASTER done 之後 busy 沒有拉低");
        total_err = total_err + 1;
    end

    $display("============================================================");
    $sformat(fname, "%0s/master_bias.dat", `PAT_DIR);
    check_region(fname, MBIAS, "master_bias");
    $sformat(fname, "%0s/master_dark.dat", `PAT_DIR);
    check_region(fname, MDARK, "master_dark");
    $sformat(fname, "%0s/master_flat_raw.dat", `PAT_DIR);
    check_region(fname, MFLAT_RAW, "master_flat_raw");
    $sformat(fname, "%0s/master_flat.dat", `PAT_DIR);
    check_region(fname, FHAT, "master_flat");
    $sformat(fname, "%0s/gain.dat", `PAT_DIR);
    check_region(fname, GAIN, "gain");

    //CORRECT：一張照片一個 start
    c_cycle = 0;
    for (k = 0; k < NL; k = k + 1) begin
        $sformat(fname, "%0s/light_%0d.dat", `PAT_DIR, k);
        load_region(fname, LIGHT);
        @(negedge clk) c_start = 1;
        n = cycle_cnt;
        @(negedge clk) c_start = 0;
        wait(c_done == 1);
        c_cycle = c_cycle + (cycle_cnt - n);
        @(negedge clk);   //此時還在 DONE
        @(negedge clk);   //回到 IDLE，busy 應為 0
        if (c_busy) begin
            $display("[ERROR] CORRECT done 之後 busy 沒有拉低");
            total_err = total_err + 1;
        end
        $sformat(fname, "%0s/light_corr_%0d.dat", `PAT_DIR, k);
        check_region(fname, CAL, "light_corr");
        check_dpc_border(fname);
    end

    $display("============================================================");
    $display("  影像 %0d x %0d，校正幀各 %0d 張，%0d 張照片", `IMG_W, `IMG_H, N, NL);
    $display("  MASTER  共 %0d cycles（寫 %0d 次）：BIAS %0d、DARK %0d、SUM %0d、MF %0d、GAIN %0d",
             m_cycle, m_wr_cnt,
             ps_cycle[1] - ps_cycle[0], ps_cycle[2] - ps_cycle[1], ps_cycle[3] - ps_cycle[2],
             ps_cycle[4] - ps_cycle[3], m_cycle + ps_cycle[0] - ps_cycle[4]);
    $display("  CORRECT 共 %0d cycles（%0d 張，寫 %0d 次）", c_cycle, NL, c_wr_cnt);
    if (total_err == 0) begin
        $display("  PASS!! 全部正確");
    end else begin
        $display("  FAIL!! 錯誤 %0d 個", total_err);
    end
    $display("============================================================");
    $finish;
end

endmodule
