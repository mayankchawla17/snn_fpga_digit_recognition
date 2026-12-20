`timescale 1ns / 1ps
// OV7670 capture, runs entirely in the camera's PCLK domain.
// YUV422 stream: bytes alternate Y,U,Y,V (or U,Y,V,Y). We keep only the Y bytes (grayscale).
//   y_phase = 0 -> Y is the 1st byte of each pair, y_phase = 1 -> Y is the 2nd byte.
// Assumes default sync polarity: VSYNC high between frames (frame starts on its falling edge),
// HREF high while pixel data is valid.
module cam_capture (
    input  wire        pclk,
    input  wire        vsync,
    input  wire        href,
    input  wire [7:0]  d,
    input  wire        y_phase,

    output reg         pix_valid,        // 1 pclk pulse per Y pixel
    output reg  [7:0]  pix_y,
    output reg  [8:0]  x,                // pixel column (0..)
    output reg  [8:0]  y,                // pixel row (0..)
    output reg         frame_start,      // 1 pclk pulse
    output reg         frame_end,        // 1 pclk pulse

    output reg  [11:0] bytes_per_line,   // debug: bytes seen on the last line
    output reg  [9:0]  lines_per_frame   // debug: lines seen in the last frame
);
    reg vs_r = 1'b0, vs_p = 1'b0, hr_r = 1'b0, hr_p = 1'b0;
    reg [7:0] d_r = 8'd0;

    reg [11:0] byte_cnt = 12'd0;
    reg        byte_phase = 1'b0;
    reg [8:0]  xi = 9'd0;

    wire ls = hr_r & ~hr_p;                       // first byte of a line
    wire [11:0] bc = ls ? 12'd0 : byte_cnt;
    wire        ph = ls ? 1'b0  : byte_phase;
    wire [8:0]  xc = ls ? 9'd0  : xi;

    initial begin
        pix_valid = 1'b0; pix_y = 8'd0; x = 9'd0; y = 9'd0;
        frame_start = 1'b0; frame_end = 1'b0;
        bytes_per_line = 12'd0; lines_per_frame = 10'd0;
    end

    always @(posedge pclk) begin
        vs_r <= vsync;  vs_p <= vs_r;
        hr_r <= href;   hr_p <= hr_r;
        d_r  <= d;

        pix_valid   <= 1'b0;
        frame_start <= 1'b0;
        frame_end   <= 1'b0;

        // frame boundaries
        if (vs_p && !vs_r) begin                   // VSYNC falling: new frame
            y           <= 9'd0;
            frame_start <= 1'b1;
        end else if (!vs_p && vs_r) begin          // VSYNC rising: frame over
            frame_end       <= 1'b1;
            lines_per_frame <= y[8:0] + 10'd0;
        end

        // line data
        if (hr_r) begin
            byte_cnt   <= bc + 12'd1;
            byte_phase <= ~ph;
            if (ph == y_phase) begin
                pix_valid <= 1'b1;
                pix_y     <= d_r;
                x         <= xc;
                xi        <= xc + 9'd1;
            end
        end

        // end of line
        if (!hr_r && hr_p) begin
            bytes_per_line <= byte_cnt;
            y              <= y + 9'd1;
        end
    end
endmodule