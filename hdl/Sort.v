
module sorter_8x16 (
    input wire clk,
    input wire rst_n,

    input wire valid,
    output reg busy,

    input wire [15:0] din0,
    input wire [15:0] din1,
    input wire [15:0] din2,
    input wire [15:0] din3,
    input wire [15:0] din4,
    input wire [15:0] din5,
    input wire [15:0] din6,
    input wire [15:0] din7,

    output reg done,

    output reg [15:0] dout0,

    output reg [15:0] dout3,
    output reg [15:0] dout4,
    output reg [15:0] dout7
);
    reg [15:0] dout1;
    reg [15:0] dout2;
    reg [15:0] dout5;
    reg [15:0] dout6;
    reg [15:0] data [0:7];

    reg [3:0] i;
    reg [3:0] j;

    reg finish_pending;

    integer k;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy <= 1'b0;
            done <= 1'b0;

            i <= 0;
            j <= 0;
            finish_pending <= 1'b0;

            dout0 <= 0;
            dout1 <= 0;
            dout2 <= 0;
            dout3 <= 0;
            dout4 <= 0;
            dout5 <= 0;
            dout6 <= 0;
            dout7 <= 0;

            for (k = 0; k < 8; k = k + 1)
                data[k] <= 0;
        end
        else begin
            done <= 1'b0;

            // Step 1: Copy sorted data to outputs
            if (finish_pending) begin
                dout0 <= data[0];
                dout1 <= data[1];
                dout2 <= data[2];
                dout3 <= data[3];
                dout4 <= data[4];
                dout5 <= data[5];
                dout6 <= data[6];
                dout7 <= data[7];

                busy <= 1'b0;
                done <= 1'b1;
                finish_pending <= 1'b0;
            end

            // Step 2: Accept input data
            else if (valid && !busy) begin
                data[0] <= din0;
                data[1] <= din1;
                data[2] <= din2;
                data[3] <= din3;
                data[4] <= din4;
                data[5] <= din5;
                data[6] <= din6;
                data[7] <= din7;

                i <= 0;
                j <= 0;

                busy <= 1'b1;
            end

            // Step 3: Bubble Sort
            else if (busy) begin

                if (data[j] > data[j+1]) begin
                    data[j]   <= data[j+1];
                    data[j+1] <= data[j];
                end

                if (j == 6 - i) begin
                    j <= 0;

                    if (i == 6) begin
                        finish_pending <= 1'b1;
                    end
                    else begin
                        i <= i + 1'b1;
                    end
                end
                else begin
                    j <= j + 1'b1;
                end
            end
        end
    end

endmodule
