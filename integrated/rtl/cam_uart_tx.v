`timescale 1ns / 1ps
// 8N1 UART transmitter for the camera preview (same as uart_tx.v, renamed so it does not clash
// with the uart_tx in the SNN project). 100 MHz / 50 = exactly 2,000,000 baud.
module cam_uart_tx #(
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

    assign busy = busy_r | start;

    always @(posedge clk) begin
        if (rst) begin
            tx     <= 1'b1;
            busy_r <= 1'b0;
            cnt    <= 16'd0;
            bitn   <= 4'd0;
            sh     <= 10'h3FF;
        end else if (!busy_r) begin
            if (start) begin
                sh     <= {1'b1, data, 1'b0};
                tx     <= 1'b0;
                busy_r <= 1'b1;
                cnt    <= 16'd0;
                bitn   <= 4'd0;
            end
        end else if (cnt == CLKS_PER_BIT - 1) begin
            cnt <= 16'd0;
            if (bitn == 4'd9) begin
                busy_r <= 1'b0;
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