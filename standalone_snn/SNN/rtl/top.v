// Basys 3 top level.
// PC --UART--> 784 pixel bytes --> img_ram --> snn_core --> UART --> PC gets 11 bytes: [digit, count0..count9]
module top (
    input         clk,          // 100 MHz board clock
    input         btnC,         // reset button
    input         RsRx,         // UART from PC
    output        RsTx,         // UART to PC
    output [15:0] led,
    output reg [6:0] seg,
    output [3:0]  an,
    output        dp
);
    // ---- 50 MHz clock for the whole design (the circuit is too slow for 100 MHz: its longest path is ~16 ns) ----
    reg clk_div = 1'b0;
    always @(posedge clk) clk_div <= ~clk_div;          // 100 MHz / 2
    wire clk50;
    BUFG u_clk50 (.I(clk_div), .O(clk50));              // puts the divided clock on the chip's clock network

    // ---- reset button, synchronised to the clock ----
    reg [1:0] rs = 2'b00;
    always @(posedge clk50) rs <= {rs[0], btnC};
    wire rst = rs[1];

    // ---- receive 784 bytes into the image memory ----
    wire [7:0] rx_data; wire rx_valid;
    uart_rx #(.CLKS_PER_BIT(434)) u_rx (.clk(clk50), .rx(RsRx), .data(rx_data), .valid(rx_valid));

    wire nn_busy, nn_done; wire [3:0] nn_pred; wire [79:0] nn_counts;
    wire [9:0] img_addr; wire [7:0] img_data;
    reg  [9:0] wr_addr = 0;
    reg        start   = 0;
    wire       we      = rx_valid && !nn_busy;

    img_ram u_img (.clk(clk50), .we(we), .waddr(wr_addr), .wdata(rx_data),
                   .raddr(img_addr), .rdata(img_data));

    always @(posedge clk50) begin
        start <= 1'b0;
        if (rst) wr_addr <= 0;
        else if (we) begin
            if (wr_addr == 10'd783) begin wr_addr <= 0; start <= 1'b1; end   // image complete
            else wr_addr <= wr_addr + 1;
        end
    end

    // ---- the spiking network ----
    snn_core u_nn (.clk(clk50), .rst(rst), .start(start), .img_data(img_data), .img_addr(img_addr),
                   .busy(nn_busy), .done(nn_done), .pred(nn_pred), .counts(nn_counts));

    // ---- send 11 bytes back: the digit, then the 10 output spike counts ----
    reg        sending = 0, tx_start = 0;
    reg [3:0]  tx_i = 0;
    reg [7:0]  tx_data = 0;
    reg [79:0] cnt_sh = 0;
    wire       tx_busy;
    uart_tx #(.CLKS_PER_BIT(434)) u_tx (.clk(clk50), .start(tx_start), .data(tx_data), .tx(RsTx), .busy(tx_busy));

    always @(posedge clk50) begin
        tx_start <= 1'b0;
        if (rst) sending <= 1'b0;
        else if (nn_done) begin sending <= 1'b1; tx_i <= 4'd0; cnt_sh <= nn_counts; end
        else if (sending && !tx_busy && !tx_start) begin
            tx_start <= 1'b1;
            if (tx_i == 4'd0) tx_data <= {4'd0, nn_pred};
            else begin tx_data <= cnt_sh[7:0]; cnt_sh <= {8'd0, cnt_sh[79:8]}; end
            if (tx_i == 4'd10) sending <= 1'b0; else tx_i <= tx_i + 4'd1;
        end
    end

    // ---- show the digit on the LEDs and on the right-most 7-segment digit ----
    reg [3:0] digit = 0;
    always @(posedge clk50) if (nn_done) digit <= nn_pred;
    assign led = {nn_busy, 11'd0, digit};
    assign an  = 4'b1110;
    assign dp  = 1'b1;
    always @(*) case (digit)               // {g,f,e,d,c,b,a}, active low
        4'd0: seg = 7'b1000000;  4'd1: seg = 7'b1111001;
        4'd2: seg = 7'b0100100;  4'd3: seg = 7'b0110000;
        4'd4: seg = 7'b0011001;  4'd5: seg = 7'b0010010;
        4'd6: seg = 7'b0000010;  4'd7: seg = 7'b1111000;
        4'd8: seg = 7'b0000000;  4'd9: seg = 7'b0010000;
        default: seg = 7'b1111111;
    endcase
endmodule
