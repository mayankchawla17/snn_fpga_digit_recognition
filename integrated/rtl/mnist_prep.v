`timescale 1ns / 1ps
// PCLK domain. Builds a 28x28 picture from the live Y stream (QVGA 320x240):
//   crop the centre 224x224 square (x 48..271, y 8..231), 8x8 blocks -> 28x28.
//   Every block produces an average (only used for the contrast check), a minimum and a maximum.
//   Min / max pooling keeps thin pen strokes at full contrast. Plain averaging would dilute a
//   3-pixel-wide stroke inside an 8x8 block to a faint smudge. The reader chooses the plane:
//     sel_max = 0 -> darkest pixel of every block   (dark digit on light paper)
//     sel_max = 1 -> brightest pixel of every block (bright digit on dark background)
// Two banks (ping-pong), so the consumer always reads a complete, stable picture:
//   - when a frame ends and the consumer is not busy, the finished bank is handed over
//     (frame_toggle flips, ready_bank says which bank, vmin/vmax describe that picture's averages)
//   - while rd_busy = 1 the camera keeps writing the other bank and the newest frames are skipped
// Read address = {bank, idx[9:0]}, idx = row*28 + col (0..783), 1 clock of read latency.
module mnist_prep (
    input  wire        pclk,
    input  wire        pix_valid,
    input  wire [7:0]  pix_y,
    input  wire [8:0]  x,
    input  wire [8:0]  y,
    input  wire        frame_start,
    input  wire        frame_end,
    input  wire        rd_busy,          // asynchronous, from the consumer clock domain

    output reg         frame_toggle,     // flips for every picture handed over
    output reg         ready_bank,
    output reg  [7:0]  vmin,
    output reg  [7:0]  vmax,
    output reg  [7:0]  thr,

    input  wire        rclk,
    input  wire        sel_max,          // 0 = minimum plane, 1 = maximum plane (consumer clock domain)
    input  wire [10:0] raddr,            // {bank, idx[9:0]}
    output wire [7:0]  rdata
);
    // ---------------- block geometry ----------------
    wire        in_crop = pix_valid && (x >= 9'd48) && (x < 9'd272)
                                    && (y >= 9'd8)  && (y < 9'd232);
    wire [8:0]  xr = x - 9'd48;
    wire [8:0]  yr = y - 9'd8;
    wire [4:0]  cx = xr[7:3];            // 0..27
    wire [4:0]  cy = yr[7:3];            // 0..27
    wire        first_px = (xr[2:0] == 3'd0) && (yr[2:0] == 3'd0);
    wire        last_px  = (xr[2:0] == 3'd7) && (yr[2:0] == 3'd7);

    reg  [13:0] acc [0:27];              // running sum per block column (64 * 255 fits 14 bits)
    reg  [7:0]  amn [0:27];              // running minimum per block column
    reg  [7:0]  amx [0:27];              // running maximum per block column
    wire [13:0] acc_cur = first_px ? 14'd0 : acc[cx];
    wire [13:0] acc_sum = acc_cur + {6'd0, pix_y};
    wire [7:0]  avg     = acc_sum[13:6]; // sum / 64
    wire [7:0]  mn_cur  = first_px ? 8'hFF : amn[cx];
    wire [7:0]  mx_cur  = first_px ? 8'h00 : amx[cx];
    wire [7:0]  mn_new  = (pix_y < mn_cur) ? pix_y : mn_cur;
    wire [7:0]  mx_new  = (pix_y > mx_cur) ? pix_y : mx_cur;

    wire [9:0]  rowbase = {cy, 5'd0} - {3'd0, cy, 2'd0};   // cy * 28
    wire [9:0]  idx     = rowbase + {5'd0, cx};

    // ---------------- ping-pong control ----------------
    reg         wr_bank  = 1'b0;
    reg         in_frame = 1'b0;
    reg  [7:0]  cmin = 8'hFF, cmax = 8'h00;
    reg         rb1 = 1'b0, rb2 = 1'b0;

    reg         we = 1'b0;
    reg  [10:0] waddr = 11'd0;
    reg  [7:0]  wdata_mn = 8'd0;
    reg  [7:0]  wdata_mx = 8'd0;

    wire [8:0]  mid = {1'b0, cmin} + {1'b0, cmax};

    initial begin
        frame_toggle = 1'b0; ready_bank = 1'b0;
        vmin = 8'd0; vmax = 8'd0; thr = 8'd128;
    end

    always @(posedge pclk) begin
        rb1 <= rd_busy;
        rb2 <= rb1;

        we <= 1'b0;

        if (in_crop) begin
            acc[cx] <= acc_sum;
            amn[cx] <= mn_new;
            amx[cx] <= mx_new;
            if (last_px) begin
                we       <= 1'b1;
                waddr    <= {wr_bank, idx};
                wdata_mn <= mn_new;
                wdata_mx <= mx_new;
                if (avg < cmin) cmin <= avg;
                if (avg > cmax) cmax <= avg;
            end
        end

        if (frame_start) begin
            in_frame <= 1'b1;
            cmin     <= 8'hFF;
            cmax     <= 8'h00;
        end

        if (frame_end) begin
            in_frame <= 1'b0;
            if (in_frame && !rb2) begin
                ready_bank   <= wr_bank;
                wr_bank      <= ~wr_bank;
                frame_toggle <= ~frame_toggle;
                vmin         <= cmin;
                vmax         <= cmax;
                thr          <= mid[8:1];
            end
        end
    end

    // ---------------- two 2 x 1024 byte RAMs (minimum plane and maximum plane) ----------------
    wire [7:0] rd_mn, rd_mx;
    frame_buf #(.DEPTH(2048), .AW(11)) u_ram_mn (
        .wclk(pclk), .we(we), .waddr(waddr), .wdata(wdata_mn),
        .rclk(rclk), .raddr(raddr), .rdata(rd_mn)
    );
    frame_buf #(.DEPTH(2048), .AW(11)) u_ram_mx (
        .wclk(pclk), .we(we), .waddr(waddr), .wdata(wdata_mx),
        .rclk(rclk), .raddr(raddr), .rdata(rd_mx)
    );
    assign rdata = sel_max ? rd_mx : rd_mn;
endmodule