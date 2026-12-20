// 784 x 8 image buffer: written by UART, read by the NN core
module img_ram (
    input            clk,
    input            we,
    input      [9:0] waddr,
    input      [7:0] wdata,
    input      [9:0] raddr,
    output reg [7:0] rdata
);
    (* ram_style = "block" *) reg [7:0] mem [0:783];
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];                      // 1-cycle read latency
    end
endmodule
