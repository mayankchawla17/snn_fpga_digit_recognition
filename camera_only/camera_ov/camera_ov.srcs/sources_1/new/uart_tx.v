`timescale 1ns / 1ps
// 8N1 UART transmitter. 100 MHz / 50 = exactly 2,000,000 baud.
module uart_tx #(
    parameter CLKS_PER_BIT = 50
)(
    input  wire       clk,
    input  wire       rst,
    input  wire       start,     // 1-cycle pulse, only when busy = 0
    input  wire [7:0] data,
    output wire       busy,
    output reg        tx
);
    reg        busy_r;
    reg [15:0] cnt;
    reg [3:0]  bitn;
    reg [9:0]  sh;

    assign busy = busy_r | start;   // busy is visible in the same cycle start is seen

    always @(posedge clk) begin
        if (rst) begin
            tx     <= 1'b1;
            busy_r <= 1'b0;
            cnt    <= 16'd0;
            bitn   <= 4'd0;
            sh     <= 10'h3FF;
        end else if (!busy_r) begin
            if (start) begin
                sh     <= {1'b1, data, 1'b0};   // stop, data (LSB first), start
                tx     <= 1'b0;                 // start bit begins now
                busy_r <= 1'b1;
                cnt    <= 16'd0;
                bitn   <= 4'd0;
            end
        end else if (cnt == CLKS_PER_BIT - 1) begin
            cnt <= 16'd0;
            if (bitn == 4'd9) begin
                busy_r <= 1'b0;                 // stop bit has lasted a full bit time
            end else begin
                tx   <= sh[1];
                sh   <= {1'b1, sh[9:1]};
                bitn <= bitn + 4'd1;
            end
        end else begin
            cnt <= cnt + 16'd1;
        end
    end
endmodule