// 8N1 UART receiver. CLKS_PER_BIT = 100e6 / 115200 = 868
module uart_rx #(parameter CLKS_PER_BIT = 868)
(
    input            clk,
    input            rx,
    output reg [7:0] data  = 0,
    output reg       valid = 0
);
    localparam IDLE = 2'd0, START = 2'd1, DATA = 2'd2, STOP = 2'd3;
    reg [1:0]  state = IDLE;
    reg [15:0] cnt   = 0;
    reg [2:0]  bi    = 0;
    reg s1 = 1, s2 = 1;                                  // synchroniser
    always @(posedge clk) begin s1 <= rx; s2 <= s1; end

    always @(posedge clk) begin
        valid <= 1'b0;
        case (state)
            IDLE:  begin cnt <= 0; bi <= 0; if (!s2) state <= START; end
            START: if (cnt == (CLKS_PER_BIT-1)/2) begin           // middle of start bit
                       cnt <= 0; state <= s2 ? IDLE : DATA;
                   end else cnt <= cnt + 1;
            DATA:  if (cnt == CLKS_PER_BIT-1) begin
                       cnt <= 0; data[bi] <= s2;
                       if (bi == 7) begin bi <= 0; state <= STOP; end else bi <= bi + 1;
                   end else cnt <= cnt + 1;
            STOP:  if (cnt == CLKS_PER_BIT-1) begin valid <= 1'b1; cnt <= 0; state <= IDLE; end
                   else cnt <= cnt + 1;
        endcase
    end
endmodule
