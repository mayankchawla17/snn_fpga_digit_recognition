`timescale 1ns / 1ps
// Dual-clock simple dual-port RAM (inferred as block RAM).
// Two banks of 160x120 bytes = 38400 bytes. Written in the camera PCLK domain,
// read in the 100 MHz domain (1-cycle read latency).
module frame_buf #(
    parameter DEPTH = 38400,
    parameter AW    = 16
)(
    input  wire          wclk,
    input  wire          we,
    input  wire [AW-1:0] waddr,
    input  wire [7:0]    wdata,

    input  wire          rclk,
    input  wire [AW-1:0] raddr,
    output reg  [7:0]    rdata
);
    (* ram_style = "block" *) reg [7:0] mem [0:DEPTH-1];

    always @(posedge wclk) begin
        if (we) mem[waddr] <= wdata;
    end

    always @(posedge rclk) begin
        rdata <= mem[raddr];
    end
endmodule