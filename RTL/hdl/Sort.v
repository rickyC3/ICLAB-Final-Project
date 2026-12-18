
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

    input wire [15:0] ch0,
    input wire [15:0] ch1,
    input wire [15:0] ch2,
    input wire [15:0] ch3,
    input wire [15:0] ch4,
    input wire [15:0] ch5,
    input wire [15:0] ch6,
    input wire [15:0] ch7,

    output reg done,

    output reg [15:0] dout0,
    output reg [15:0] dout7,

    output reg [15:0] chout0,
    output reg [15:0] chout3,
    output reg [15:0] chout4,
    output reg [15:0] chout7
);

    reg [15:0] data [0:7];
    reg [15:0] channel [0:7];

    reg [15:0] min_reg;
    reg [15:0] max_reg;

    reg [2:0] phase;

    integer k;

    always @(posedge clk) begin
        if (!rst_n) begin
            busy <= 1'b0;
            done <= 1'b0;

            phase <= 0;

            min_reg <= 0;
            max_reg <= 0;

            dout0 <= 0;
            dout7 <= 0;

            chout0 <= 0;
            chout3 <= 0;
            chout4 <= 0;
            chout7 <= 0;

            for (k = 0; k < 8; k = k + 1) begin
                data[k] <= 0;
                channel[k] <= 0;
            end
        end
        else begin
            done <= 1'b0;

            // --------------------------------
            // Step 1: Load input data
            // --------------------------------
            if (valid && !busy) begin

                data[0] <= din0;
                data[1] <= din1;
                data[2] <= din2;
                data[3] <= din3;
                data[4] <= din4;
                data[5] <= din5;
                data[6] <= din6;
                data[7] <= din7;

                channel[0] <= ch0;
                channel[1] <= ch1;
                channel[2] <= ch2;
                channel[3] <= ch3;
                channel[4] <= ch4;
                channel[5] <= ch5;
                channel[6] <= ch6;
                channel[7] <= ch7;

                min_reg <= din0;
                max_reg <= din0;

                phase <= 0;
                busy <= 1'b1;
            end

            // --------------------------------
            // Step 2: Processing
            // --------------------------------
            else if (busy) begin

                // ================================
                // A. DIN Min / Max Search
                // ================================
                if (phase < 7) begin

                    if (data[phase + 1] < min_reg)
                        min_reg <= data[phase + 1];

                    if (data[phase + 1] > max_reg)
                        max_reg <= data[phase + 1];

                end

                // ================================
                // B. Channel Even-Odd Sort
                // ================================

                if (phase[0] == 1'b0) begin

                    // Even phase:
                    // (0,1), (2,3), (4,5), (6,7)

                    if (channel[0] > channel[1]) begin
                        channel[0] <= channel[1];
                        channel[1] <= channel[0];
                    end

                    if (channel[2] > channel[3]) begin
                        channel[2] <= channel[3];
                        channel[3] <= channel[2];
                    end

                    if (channel[4] > channel[5]) begin
                        channel[4] <= channel[5];
                        channel[5] <= channel[4];
                    end

                    if (channel[6] > channel[7]) begin
                        channel[6] <= channel[7];
                        channel[7] <= channel[6];
                    end

                end
                else begin

                    // Odd phase:
                    // (1,2), (3,4), (5,6)

                    if (channel[1] > channel[2]) begin
                        channel[1] <= channel[2];
                        channel[2] <= channel[1];
                    end

                    if (channel[3] > channel[4]) begin
                        channel[3] <= channel[4];
                        channel[4] <= channel[3];
                    end

                    if (channel[5] > channel[6]) begin
                        channel[5] <= channel[6];
                        channel[6] <= channel[5];
                    end

                end

                // ================================
                // C. Finish after 8 cycles
                // ================================

                if (phase == 7) begin

                    // DIN Min / Max
                    dout0 <= min_reg;
                    dout7 <= max_reg;

                    // Channel minimum / maximum
                    chout0 <= channel[0];
                    chout7 <= channel[7];

                    // Median outputs
                    // Account for the final (3,4) swap
                    if (channel[3] > channel[4]) begin
                        chout3 <= channel[4];
                        chout4 <= channel[3];
                    end
                    else begin
                        chout3 <= channel[3];
                        chout4 <= channel[4];
                    end

                    busy <= 1'b0;
                    done <= 1'b1;

                    phase <= 0;

                end
                else begin
                    phase <= phase + 1'b1;
                end

            end
        end
    end

endmodule
