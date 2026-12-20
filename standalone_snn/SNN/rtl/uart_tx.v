// 8N1 UART transmitter (CLKS_PER_BIT = 100e6 / 115200 = 868). 'busy' is high while a byte is going out.
module uart_tx #(parameter CLKS_PER_BIT = 868)
(
    input       clk,
    input       start,
    input [7:0] data,
    output reg  tx = 1'b1,
    output      busy
);
    reg [9:0]  sh     = 10'h3FF;
    reg [15:0] cnt    = 0;
    reg [3:0]  nb     = 0;
    reg        active = 0;
    assign busy = active;
    always @(posedge clk) begin
        if (!active) begin
            tx <= 1'b1;
            if (start) begin sh <= {1'b1, data, 1'b0}; active <= 1'b1; cnt <= 0; nb <= 0; end
        end else begin
            tx <= sh[0];
            if (cnt == CLKS_PER_BIT-1) begin
                cnt <= 0; sh <= {1'b1, sh[9:1]};
                if (nb == 9) active <= 1'b0; else nb <= nb + 1;
            end else cnt <= cnt + 1;
        end
    end
endmodule
