// 1024 x 1-bit memory that holds the 784 input spikes of the current time step
module spk_ram (
    input       clk,
    input       we,
    input [9:0] waddr,
    input       wdata,
    input [9:0] raddr,
    output reg  rdata
);
    (* ram_style = "block" *) reg mem [0:1023];
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];            // 1-cycle read latency, like the weight ROMs
    end
endmodule
