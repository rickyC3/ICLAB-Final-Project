//==================================================================================================
//  Description: multi-cycle DIV
//  Date: 2026/12/08
//
//  quotient = dividend // divisor，31 bit ÷ 16 bit
//  divisor = 0 quotient all 1
//==================================================================================================

module DIV(
    input clk,
    input rst_n,

    input start,
    output reg done,

    input [30:0] dividend,
    input [15:0] divisor,
    output reg [30:0] quotient,

    input short //low 16b mode
);

reg busy;
reg [4:0] iter_cnt;
reg [30:0] dvd_reg;
reg [15:0] dvs_reg;
reg [15:0] rem;

wire [16:0] rem_sh = {rem, dvd_reg[30]};  //shift left remainder
wire ge = (rem_sh >= {1'b0, dvs_reg});    //can sub or not
wire [16:0] rem_sub = rem_sh - {1'b0, dvs_reg};
wire [15:0] rem_q = (ge) ? rem_sub[15:0] : rem_sh[15:0];

//busy
always @(posedge clk) begin
    if (!rst_n) begin
        busy <= 0;
    end else if (start) begin
        busy <= 1;
    end else if (busy && (iter_cnt == 5'd30)) begin //31st iteration (iter_cnt 0~30), done next cycle
        busy <= 0;
    end else begin
        busy <= busy;
    end
end
//iter cnt
always @(posedge clk) begin
    if (!rst_n) begin
        iter_cnt <= 0;
    end else if (start) begin
        iter_cnt <= (short) ? 5'd15 : 5'd0; //short -> only count low 16b quotient
    end else if (busy) begin
        iter_cnt <= iter_cnt + 1;
    end else begin
        iter_cnt <= iter_cnt;
    end
end
//done
always @(posedge clk) begin
    if (!rst_n) begin
        done <= 0;
    end else begin
        done <= (busy && (iter_cnt == 5'd30)) ? 1 : 0;
    end
end
//datapath
always @(posedge clk) begin
    if (!rst_n) begin
        dvd_reg <= 0;
        dvs_reg <= 0;
        rem <= 0;
        quotient <= 0;
    end else if (start) begin
        dvd_reg <= (short) ? {dividend[15:0], 15'd0} : dividend;
        dvs_reg <= divisor;
        rem <= (short) ? {1'b0, dividend[30:16]} : 16'd0;
        quotient <= 0;
    end else if (busy) begin
        dvd_reg <= {dvd_reg[29:0], 1'b0}; //left shift dividend
        rem <= rem_q;
        quotient <= {quotient[29:0], ge}; //shift this quotient bit into LSB
    end
end

endmodule
