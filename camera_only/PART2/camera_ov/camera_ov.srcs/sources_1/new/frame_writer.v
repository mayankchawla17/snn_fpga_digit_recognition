`timescale 1ns / 1ps
// PCLK domain. Takes the Y pixel stream from cam_capture (QVGA 320x240), keeps every 2nd
// pixel of every 2nd line -> 160x120, and writes it into one bank of frame_buf.
// Ping-pong banks: the camera always writes the bank that is NOT being read, so the
// picture never tears. When a frame finishes and the reader is idle, the finished bank is
// handed over (frame_toggle flips, ready_bank says which one). If the reader is still busy,
// that frame is simply overwritten (the preview just skips a frame).
// Pixel values are clamped to 1..254 so 0xFF can be used as the UART frame-start marker.
module frame_writer (
    input  wire        pclk,
    input  wire        pix_valid,
    input  wire [7:0]  pix_y,
    input  wire [8:0]  x,
    input  wire [8:0]  y,
    input  wire        frame_start,
    input  wire        frame_end,
    input  wire        rd_busy,        // from the clk domain (asynchronous)
    input  wire        gen_en,         // 1 = write a built-in test picture instead of camera data

    output reg         we,
    output reg  [15:0] waddr,
    output reg  [7:0]  wdata,
    output reg         frame_toggle,   // flips for every frame handed to the reader
    output reg         ready_bank      // bank holding the newest complete frame
);
    reg wr_bank  = 1'b0;
    reg in_frame = 1'b0;
    reg rb1 = 1'b0, rb2 = 1'b0;

    initial begin
        we = 1'b0; waddr = 16'd0; wdata = 8'd0;
        frame_toggle = 1'b0; ready_bank = 1'b0;
    end

    always @(posedge pclk) begin
        rb1 <= rd_busy;
        rb2 <= rb1;
    end

    wire in_range = (x < 9'd320) && (y < 9'd240);
    wire keep     = pix_valid && !x[0] && !y[0] && in_range;
    wire [7:0]  yh  = y[8:1];
    wire [7:0]  xh  = x[8:1];
    // test picture: horizontal ramp, bright border and a bright diagonal.
    // It uses only the x/y counters, so it checks geometry, buffer and UART without camera data.
    wire [7:0]  pat = (xh == 8'd0 || xh == 8'd159 || yh == 8'd0 || yh == 8'd119 || xh == yh)
                      ? 8'd254 : (xh + 8'd20);
    wire [14:0] row = {yh, 7'd0} + {2'd0, yh, 5'd0};          // yh * 160

    always @(posedge pclk) begin
        we    <= keep;
        wdata <= gen_en ? pat :
                 (pix_y == 8'h00) ? 8'h01 :
                 (pix_y == 8'hFF) ? 8'hFE : pix_y;
        waddr <= (wr_bank ? 16'd19200 : 16'd0) + {1'b0, row} + {8'd0, xh};

        if (frame_start) in_frame <= 1'b1;

        if (frame_end) begin
            in_frame <= 1'b0;
            if (in_frame && !rb2) begin
                ready_bank   <= wr_bank;
                wr_bank      <= ~wr_bank;
                frame_toggle <= ~frame_toggle;
            end
        end
    end
endmodule