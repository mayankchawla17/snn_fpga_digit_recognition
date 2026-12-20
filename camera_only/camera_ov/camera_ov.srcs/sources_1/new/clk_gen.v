`timescale 1ns / 1ps
// 100 MHz -> 25 MHz XCLK for the OV7670 (accepts 10-48 MHz). Pure Verilog, no IP.
module clk_gen (
    input  wire clk,     // 100 MHz
    output wire xclk     // 25 MHz
);
    reg [1:0] c = 2'd0;
    always @(posedge clk) c <= c + 2'd1;
    assign xclk = c[1];
endmodule