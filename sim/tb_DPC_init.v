`timescale 1ps/1ps

// INIT read-path testbench for DPC.
// Run from the project root so the two data paths below resolve.
module tb_DPC_init;
    localparam integer W = 1024;
    localparam integer H = 1024;
    localparam integer PIXELS = W * H;
    localparam [2:0] INIT_STATE = 3'd1;
    localparam [3:0] CAL_REGION = 4'd3;
    localparam integer STOP_CYCLE = 100000000;


    reg clk = 1'b0;
    reg rst_n = 1'b0;
    reg start = 1'b0;

    wire done;
    wire mem_req_we;
    wire [23:0] mem_req_addr;
    reg mem_rsp_valid = 1'b0;
    reg [15:0] mem_rsp_rdata = 16'd0;
    wire mem_req_valid;
    reg mem_req_ready = 1'b1;
    wire [15:0] mem_req_wdata;

    reg [15:0] cal_mem [0:PIXELS-1];
    reg [15:0] dpc_expected [0:PIXELS-1];
    reg [15:0] dpc_actual [0:PIXELS-1];

    integer cycle_cnt = 0;
    integer error_cnt = 0;
    
    integer i, j, k;

    DPC dut (
        .clk(clk),
        .rst_n(rst_n),
        .start(start),
        .done(done),
        .mem_req_we(mem_req_we),
        .mem_req_addr(mem_req_addr),
        .mem_rsp_valid(mem_rsp_valid),
        .mem_rsp_rdata(mem_rsp_rdata),
        .mem_req_valid(mem_req_valid),
        .mem_req_ready(mem_req_ready),
        .mem_req_wdata(mem_req_wdata)
    );

    always #2 clk = ~clk;
    always @(posedge clk) begin
        if (!rst_n)
            cycle_cnt <= 0;
        else
            cycle_cnt <= cycle_cnt + 1;
    end
    initial begin
        $fsdbDumpfile("tb_DPC_init.fsdb");
        $fsdbDumpvars(0, tb_DPC_init.dut);
        $fsdbDumpvars("+mda");
    end

    initial begin
        $readmemb("../data/light_correct/light_corr_0.dat", cal_mem);
        $readmemb("../data/DPC_fix/light_0.dat", dpc_expected);

        // The two files should describe the same 1024x1024 raster layout.
        for (i = 0; i < PIXELS; i = i + 1) begin
            if ((^cal_mem[i] === 1'bx) || (^dpc_expected[i] === 1'bx)) begin
                $display("ERROR: input data file was not loaded at pixel %0d", i);
                $fatal(1);
            end
        end

        repeat (4) @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;

        while (done !== 1'b1 && cycle_cnt < STOP_CYCLE) begin
            @(negedge clk);
        end
        repeat(2)
            @(negedge clk);

        for (i = 2; i < 1022; i = i + 1) begin
            for (j = 2; j < 1022; j = j + 1) begin
                if (dpc_actual[i*1024 + j] != dpc_expected[i*1024 + j]) begin
                    error_cnt = error_cnt + 1;
                    $display("error! error at (y, x): (%d, %d), expected=%d, actual=$d",
                        i, j, dpc_expected[i*1024 + j], dpc_actual[i*1024 + j]);
                end
            end
        end
        $display("error count: %d", error_cnt);
        if (done === 1'b1) begin
            $display("DPC completed at cycle %0d.", cycle_cnt);
        end
        else begin
            $display("ERROR: DPC timeout at cycle %0d.", cycle_cnt);
        end
        $finish;
    end

    always @(posedge clk) begin
        if (dut.now_y % 512 == 0 && dut.state == 4'd5 && dut.now_x == 1021) begin
            $display("now process index: (y, x) = (%d, %d), at cycle count: %d", 
                dut.now_y, dut.now_x, cycle_cnt);
        end
    end

    always @(posedge clk) begin
        if (~rst_n) begin
            mem_rsp_rdata <= 0;
            mem_rsp_valid <= 0;
        end else begin
            if (mem_req_we == 0) begin
                mem_rsp_valid <= 1;
                mem_rsp_rdata <= cal_mem[mem_req_addr[19:0]];
            end else begin
                mem_rsp_valid <= 0;
                mem_rsp_rdata <= 0;
            end
        end
    end
    
    always @(posedge clk) begin
        if (~rst_n) begin
            for (k = 0; k < PIXELS; k = k + 1) begin
                dpc_actual[k] <= 0;
            end
        end else if (rst_n && mem_req_we == 1'b1) begin
            dpc_actual[mem_req_addr[19:0]] <= mem_req_wdata;
            if (mem_req_wdata != dpc_expected[mem_req_addr[19:0]]) begin
                $display("ERROR: diff between golden output, expected:%d, actual:%d at (y=%d, x=%d)",
                    dpc_expected[mem_req_addr[19:0]], mem_req_wdata, mem_req_addr[19:10], mem_req_addr[9:0]);
                $finish;
            end else begin
                // $display("CORRECT: right output, expected:%d, actual:%d at (y=%d, x=%d)",
                //     dpc_expected[mem_req_addr[19:0]], mem_req_wdata, mem_req_addr[19:10], mem_req_addr[9:0]);
            end
        end        
    end


endmodule
