// Synchronous ROM/RAM-style memory, initialised from a .mem (hex) file -> infers Block RAM
module rom_sync #(parameter W = 8, D = 16, AW = 4, parameter FILE = "x.mem")
(
    input              clk,
    input  [AW-1:0]    addr,
    output reg signed [W-1:0] dout
);
    (* rom_style = "block" *) reg signed [W-1:0] mem [0:D-1];   // force Block RAM (never build it from LUTs)
    initial $readmemh(FILE, mem);
    always @(posedge clk) dout <= mem[addr];     // 1-cycle read latency
endmodule
