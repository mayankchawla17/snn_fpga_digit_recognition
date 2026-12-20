`timescale 1ns / 1ps
// 100 MHz domain. Whenever the writer hands over a new complete frame, send two packets over UART:
//   packet 1: 0xFF, then 160*120 = 19200 preview pixels (row by row, values 1..254)
//   packet 2: 0xFD, then 28*28   = 784   pixels of the picture that goes into the SNN (values 1..253)
// While packet 1 is read from the preview buffer, rd_busy = 1 so the camera side does not
// touch the bank being read.
module frame_streamer (
    input  wire        clk,
    input  wire        rst,

    input  wire        frame_toggle,   // asynchronous, from the PCLK domain
    input  wire        ready_bank,     // asynchronous, stable long before it is used

    output wire [15:0] rd_addr,
    input  wire [7:0]  rd_data,        // 1-cycle latency from rd_addr
    output reg         rd_busy,

    output reg         tx_start,
    output reg  [7:0]  tx_data,
    input  wire        tx_busy,

    output reg  [15:0] frames_sent,

    output wire [9:0]  dbg_addr,       // reads the 28x28 picture that goes to the SNN
    input  wire [7:0]  dbg_data        // 1-cycle latency
);
    localparam [3:0] S_IDLE   = 4'd0,
                     S_WAIT   = 4'd1,
                     S_HDR    = 4'd2,
                     S_FETCH  = 4'd3,
                     S_SEND   = 4'd4,
                     S_DONE   = 4'd5,
                     S_DHDR   = 4'd6,
                     S_DFETCH = 4'd7,
                     S_DSEND  = 4'd8;
    localparam [15:0] NPIX  = 16'd19200;
    localparam [15:0] NDBG  = 16'd784;

    reg [1:0]  tg = 2'b00;       // toggle synchroniser
    reg        tog_prev = 1'b0;
    reg [1:0]  rbs = 2'b00;      // ready_bank synchroniser
    reg [3:0]  state = S_IDLE;
    reg [2:0]  wcnt = 3'd0;
    reg [15:0] base = 16'd0;
    reg [15:0] idx  = 16'd0;

    assign rd_addr  = base + idx;
    assign dbg_addr = idx[9:0];

    // keep the debug bytes away from the 0xFF / 0xFD packet markers
    wire [7:0] dclamp = (dbg_data == 8'd0)   ? 8'd1   :
                        (dbg_data >= 8'd254) ? 8'd253 : dbg_data;

    always @(posedge clk) begin
        tg  <= {tg[0], frame_toggle};
        rbs <= {rbs[0], ready_bank};
    end

    always @(posedge clk) begin
        tx_start <= 1'b0;
        if (rst) begin
            state       <= S_IDLE;
            rd_busy     <= 1'b0;
            tog_prev    <= tg[1];
            base        <= 16'd0;
            idx         <= 16'd0;
            wcnt        <= 3'd0;
            tx_data     <= 8'd0;
            frames_sent <= 16'd0;
        end else begin
            case (state)
                S_IDLE: begin
                    if (tg[1] != tog_prev) begin
                        tog_prev <= tg[1];
                        rd_busy  <= 1'b1;        // claim the bank immediately
                        wcnt     <= 3'd0;
                        state    <= S_WAIT;
                    end
                end
                S_WAIT: begin                    // let ready_bank settle
                    wcnt <= wcnt + 3'd1;
                    if (wcnt == 3'd4) begin
                        base  <= rbs[1] ? 16'd19200 : 16'd0;
                        idx   <= 16'd0;
                        state <= S_HDR;
                    end
                end
                S_HDR: begin
                    if (!tx_busy) begin
                        tx_data  <= 8'hFF;
                        tx_start <= 1'b1;
                        wcnt     <= 3'd0;
                        state    <= S_FETCH;
                    end
                end
                S_FETCH: begin                   // wait for BRAM read latency
                    wcnt <= wcnt + 3'd1;
                    if (wcnt == 3'd2) state <= S_SEND;
                end
                S_SEND: begin
                    if (!tx_busy) begin
                        tx_data  <= rd_data;
                        tx_start <= 1'b1;
                        if (idx == NPIX - 16'd1) begin
                            state <= S_DONE;
                        end else begin
                            idx   <= idx + 16'd1;
                            wcnt  <= 3'd0;
                            state <= S_FETCH;
                        end
                    end
                end
                S_DONE: begin
                    if (!tx_busy) begin
                        rd_busy     <= 1'b0;     // preview bank is free again
                        frames_sent <= frames_sent + 16'd1;
                        idx         <= 16'd0;
                        state       <= S_DHDR;
                    end
                end
                S_DHDR: begin                    // packet 2 header
                    if (!tx_busy) begin
                        tx_data  <= 8'hFD;
                        tx_start <= 1'b1;
                        wcnt     <= 3'd0;
                        state    <= S_DFETCH;
                    end
                end
                S_DFETCH: begin                  // wait for BRAM read latency
                    wcnt <= wcnt + 3'd1;
                    if (wcnt == 3'd2) state <= S_DSEND;
                end
                S_DSEND: begin
                    if (!tx_busy) begin
                        tx_data  <= dclamp;
                        tx_start <= 1'b1;
                        if (idx == NDBG - 16'd1) begin
                            state <= S_IDLE;
                        end else begin
                            idx   <= idx + 16'd1;
                            wcnt  <= 3'd0;
                            state <= S_DFETCH;
                        end
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule