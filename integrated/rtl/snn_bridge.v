`timescale 1ns / 1ps
// SIMPLE version. Runs on the SNN clock (clk50). Connects the camera's 28x28 picture (mnist_prep) to the SNN.
//
// For every new picture:
//   1. COPY     the 28x28 values; with inv = 1 (dark digit on light paper) they are inverted, so the digit is bright.
//               The darkest and brightest value of the picture are remembered.
//   2. STRETCH  every pixel: (value - darkest) * gain, so the page becomes black (0) and the digit white (up to 255).
//               The outer 2 pixels are set to 0 (MNIST has a blank margin).
//   3. CHECK    count the white pixels (MIN_INK..MAX_INK), otherwise nothing is in view and the picture is rejected.
//   4. CENTRE   (norm_en = 1) find the box around the white pixels, scale its longer side to 20 pixels and put it in the
//               middle of the 28x28 picture, like MNIST digits are made.
//   5. SEND     the 28x28 picture to img_ram, start the SNN, wait for done.
//
// The answer is shown by a vote over several pictures:
//   every SNN answer adds SCORE_UP to that digit's score (max 15) and takes 1 from every other digit.
//   A rejected picture takes SCORE_REJ from every digit.
//   The digit with the highest score is shown once its score reaches SHOW_SCORE, otherwise "no digit".
//
// Debug LEDs (last picture checked): dbg_c = enough contrast, dbg_lo = enough white pixels, dbg_hi = not too many.
module snn_bridge #(
    parameter [3:0]  SHOW_SCORE   = 4'd5,
    parameter [3:0]  SCORE_UP     = 4'd3,
    parameter [3:0]  SCORE_REJ    = 4'd3,
    parameter [7:0]  MIN_CONTRAST = 8'd12,       // max-min of the picture, rejects completely flat pictures
    parameter [7:0]  INK_LEVEL    = 8'd110,      // sharpened value above which a pixel counts as digit (for the count)
    parameter [7:0]  BB_LEVEL     = 8'd40,       // sharpened value above which a pixel is inside the digit's box
    parameter [9:0]  MIN_INK      = 10'd20,
    parameter [9:0]  MAX_INK      = 10'd340,
    parameter [23:0] RUN_TIMEOUT  = 24'hFFFFFF   // give up waiting for done after ~0.33 s
)(
    input  wire        clk,                      // clk50
    input  wire        rst,

    // from mnist_prep (PCLK domain, asynchronous)
    input  wire        frame_toggle,
    input  wire        ready_bank,
    input  wire [7:0]  vmin,
    input  wire [7:0]  vmax,
    input  wire [7:0]  thr,                      // not used (kept so the top level does not change)

    input  wire        inv,                      // 1 = dark digit on light paper
    input  wire        bin_mode,                 // not used (kept so the top level does not change)
    input  wire        norm_en,                  // 1 = scale the digit to 20x20 and centre it

    // to mnist_prep
    output reg         rd_busy,
    output wire [10:0] m_raddr,
    input  wire [7:0]  m_rdata,                  // 1 clock of latency

    // to the SNN's img_ram write port
    output reg         w_we,
    output reg  [9:0]  w_addr,
    output reg  [7:0]  w_data,

    // to / from snn_core
    output reg         nn_start,
    input  wire        nn_busy,
    input  wire        nn_done,
    input  wire [3:0]  nn_pred,

    output wire [3:0]  digit,
    output wire        digit_valid,
    output wire        copying,

    output reg         dbg_c,
    output reg         dbg_lo,
    output reg         dbg_hi
);
    // ---------------- synchronise the hand-over signals ----------------
    reg [1:0] tg  = 2'b00;
    reg       tg_d = 1'b0;
    reg [1:0] rbs = 2'b00;
    always @(posedge clk) begin
        tg   <= {tg[0], frame_toggle};
        tg_d <= tg[1];
        rbs  <= {rbs[0], ready_bank};
    end
    wire tg_edge = tg[1] ^ tg_d;

    wire [7:0] g           = inv ? (8'd255 - m_rdata) : m_rdata;   // "digit is bright"
    wire [7:0] contrast    = vmax - vmin;
    wire       contrast_ok = (vmax > vmin) && (contrast >= MIN_CONTRAST);

    // ---------------- vote ----------------
    reg [3:0] score [0:9];
    reg [3:0] best;
    reg [3:0] bestv;
    integer   k;
    always @* begin
        best  = 4'd0;
        bestv = score[0];
        for (k = 1; k < 10; k = k + 1) begin
            if (score[k] > bestv) begin
                bestv = score[k];
                best  = k;
            end
        end
    end
    assign digit       = best;
    assign digit_valid = (bestv >= SHOW_SCORE);

    // ---------------- local RAMs ----------------
    // raw RAM: the copied picture, then the stretched picture
    reg        raw_we = 1'b0;
    reg  [9:0] raw_wa = 10'd0;
    reg  [7:0] raw_wd = 8'd0;
    reg  [9:0] raw_ra = 10'd0;
    wire [7:0] raw_rd;
    frame_buf #(.DEPTH(1024), .AW(10)) u_raw (
        .wclk(clk), .we(raw_we), .waddr(raw_wa), .wdata(raw_wd),
        .rclk(clk), .raddr(raw_ra), .rdata(raw_rd)
    );

    // out RAM: the centred / resized picture
    reg        out_we = 1'b0;
    reg  [9:0] out_wa = 10'd0;
    reg  [7:0] out_wd = 8'd0;
    reg  [9:0] out_ra = 10'd0;
    wire [7:0] out_rd;
    frame_buf #(.DEPTH(1024), .AW(10)) u_out (
        .wclk(clk), .we(out_we), .waddr(out_wa), .wdata(out_wd),
        .rclk(clk), .raddr(out_ra), .rdata(out_rd)
    );

    // ---------------- sequencer ----------------
    localparam [3:0] S_IDLE  = 4'd0,  S_SETTLE = 4'd1,  S_COPY = 4'd2,  S_STR   = 4'd3,
                     S_GATE  = 4'd4,  S_BB     = 4'd5,  S_RS   = 4'd6,  S_SEND  = 4'd7,
                     S_FIN   = 4'd8,  S_START  = 4'd9,  S_RUN  = 4'd10;

    reg [3:0]  state = S_IDLE;
    reg [2:0]  wcnt  = 3'd0;
    reg        bank  = 1'b0;
    reg [10:0] a     = 11'd0;
    reg        v1    = 1'b0;
    reg [9:0]  idx_d = 10'd0;
    reg        pending = 1'b0;
    reg [23:0] tmo   = 24'd0;
    reg [9:0]  ink   = 10'd0;             // number of white pixels in this picture
    reg [7:0]  gmx   = 8'd0;              // brightest value of the (inverted) picture
    reg [7:0]  gmn   = 8'd255;            // darkest value = the page
    reg [4:0]  pr = 5'd0, pc = 5'd0;      // pixel being processed
    reg [1:0]  ph = 2'd0;                 // 0 issue read, 1 wait, 2 use data
    integer    i;

    // bounding box of the white pixels and the resize pass
    reg [4:0]  rmin = 5'd31, rmax = 5'd0, cmin = 5'd31, cmax = 5'd0;
    reg [2:0]  rph  = 3'd0;               // 0..4 phases of the resize pass
    reg [11:0] nrq  = 12'd0, ncq = 12'd0;
    reg [5:0]  srq  = 6'd0,  scq = 6'd0;
    reg        vq   = 1'b0;

    assign m_raddr = {bank, a[9:0]};
    assign copying = (state == S_COPY);

    // pixel address of the pixel being processed (row * 28 + column)
    wire [9:0] cur_addr = {pr, 5'd0} - {3'd0, pr, 2'd0} + {5'd0, pc};
    wire       allowed  = (pr >= 5'd2) && (pr <= 5'd25) && (pc >= 5'd2) && (pc <= 5'd25);

    // ---- stretch: gain is a shift, chosen so that the biggest difference ends up between 128 and 255
    wire [7:0]  rng   = gmx - gmn;
    wire [2:0]  sh    = (rng >= 8'd128) ? 3'd0 : (rng >= 8'd64) ? 3'd1 : (rng >= 8'd32) ? 3'd2 :
                        (rng >= 8'd16)  ? 3'd3 : 3'd4;
    wire [7:0]  dsub  = (raw_rd >= gmn) ? (raw_rd - gmn) : 8'd0;   // gmn is the smallest value of the picture
    wire [11:0] dsh   = {4'd0, dsub} << sh;
    wire [7:0]  stre  = (dsh > 12'd255) ? 8'd255 : dsh[7:0];
    wire [7:0]  stre_m = allowed ? stre : 8'd0;

    // ---- sharpen the edges: values up to 60 become black, values from 180 up become white, linear in between
    wire [7:0]  sd    = stre_m - 8'd60;                // only used when stre_m > 60
    wire [9:0]  s2x   = {1'b0, sd, 1'b0} + {5'd0, sd[7:3]};   // 2.125 * sd
    wire [7:0]  shrp  = (stre_m <= 8'd60) ? 8'd0 : (s2x > 10'd255) ? 8'd255 : s2x[7:0];

    // ---- resize: destination pixel (pr, pc) takes the source pixel (floor(N/40) - 16) with
    //      N = 20*(min+max+1) + 640 + (2*dest - 27)*L, where L = longer side of the box (so L maps to 20 pixels)
    wire [5:0]  hh1  = {1'b0, rmax} - {1'b0, rmin} + 6'd1;
    wire [5:0]  ww1  = {1'b0, cmax} - {1'b0, cmin} + 6'd1;
    wire [5:0]  ll   = (hh1 > ww1) ? hh1 : ww1;
    wire [5:0]  rsum = {1'b0, rmin} + {1'b0, rmax} + 6'd1;
    wire [5:0]  csum = {1'b0, cmin} + {1'b0, cmax} + 6'd1;
    wire [11:0] br   = rsum * 12'd20 + 12'd640 - ll * 12'd27;
    wire [11:0] bc   = csum * 12'd20 + 12'd640 - ll * 12'd27;
    wire [9:0]  prl  = pr * ll;
    wire [9:0]  pcl  = pc * ll;
    wire [27:0] srp  = nrq * 16'd1639;                 // x / 40 = (x * 1639) >> 16 for x up to 2400
    wire [27:0] scp  = ncq * 16'd1639;
    wire [5:0]  srd  = srq - 6'd16;
    wire [5:0]  scd  = scq - 6'd16;
    wire [4:0]  sr5  = srd[4:0];
    wire [4:0]  sc5  = scd[4:0];

    always @(posedge clk) begin
        nn_start <= 1'b0;
        w_we     <= 1'b0;
        out_we   <= 1'b0;

        if (rst) begin
            state   <= S_IDLE;
            wcnt    <= 3'd0;
            bank    <= 1'b0;
            a       <= 11'd0;
            v1      <= 1'b0;
            idx_d   <= 10'd0;
            pending <= 1'b0;
            tmo     <= 24'd0;
            ink     <= 10'd0;
            rd_busy <= 1'b0;
            w_addr  <= 10'd0;
            w_data  <= 8'd0;
            raw_we  <= 1'b0;
            dbg_c   <= 1'b0;
            dbg_lo  <= 1'b0;
            dbg_hi  <= 1'b0;
            ph      <= 2'd0;
            rph     <= 3'd0;
            for (i = 0; i < 10; i = i + 1) score[i] <= 4'd0;
        end else begin
            // copy pipeline into the local RAM (aligned with the 1-clock read latency of mnist_prep)
            raw_we <= v1;
            raw_wa <= idx_d;
            raw_wd <= g;
            if (v1) begin                                  // remember the darkest / brightest value
                if (g > gmx) gmx <= g;
                if (g < gmn) gmn <= g;
            end

            if (tg_edge) pending <= 1'b1;

            case (state)
                S_IDLE: begin
                    if (pending && !nn_busy) begin
                        pending <= 1'b0;
                        rd_busy <= 1'b1;                   // claim the newest bank straight away
                        wcnt    <= 3'd0;
                        state   <= S_SETTLE;
                    end
                end
                S_SETTLE: begin                            // let ready_bank / vmin / vmax settle
                    wcnt <= wcnt + 3'd1;
                    if (wcnt == 3'd4) begin
                        bank   <= rbs[1];
                        dbg_c  <= contrast_ok;
                        dbg_lo <= 1'b0;
                        dbg_hi <= 1'b0;
                        if (contrast_ok) begin
                            a     <= 11'd0;
                            ink   <= 10'd0;
                            gmx   <= 8'd0;
                            gmn   <= 8'd255;
                            state <= S_COPY;
                        end else begin                     // flat picture: fade the vote out
                            for (i = 0; i < 10; i = i + 1)
                                score[i] <= (score[i] > SCORE_REJ) ? (score[i] - SCORE_REJ) : 4'd0;
                            rd_busy <= 1'b0;
                            state   <= S_IDLE;
                        end
                    end
                end
                S_COPY: begin
                    v1    <= (a < 11'd784);
                    idx_d <= a[9:0];
                    a     <= a + 11'd1;
                    if (a == 11'd787) begin                // last value has reached the local RAM
                        rd_busy <= 1'b0;                   // camera side is free again
                        pr      <= 5'd0;
                        pc      <= 5'd0;
                        ph      <= 2'd0;
                        ink     <= 10'd0;
                        state   <= S_STR;
                    end
                end
                S_STR: begin                               // stretch every pixel, 3 clocks per pixel
                    case (ph)
                        2'd0: begin
                            raw_ra <= cur_addr;
                            ph     <= 2'd1;
                        end
                        2'd1: ph <= 2'd2;
                        default: begin
                            raw_we <= 1'b1;                // write the stretched value back
                            raw_wa <= cur_addr;
                            raw_wd <= shrp;
                            if (shrp > INK_LEVEL) ink <= ink + 10'd1;
                            ph <= 2'd0;
                            if (pc == 5'd27) begin
                                pc <= 5'd0;
                                if (pr == 5'd27) begin
                                    pr    <= 5'd0;
                                    state <= S_GATE;
                                end else begin
                                    pr <= pr + 5'd1;
                                end
                            end else begin
                                pc <= pc + 5'd1;
                            end
                        end
                    endcase
                end
                S_GATE: begin
                    dbg_lo <= (ink >= MIN_INK);
                    dbg_hi <= (ink <= MAX_INK);
                    if (ink >= MIN_INK && ink <= MAX_INK) begin
                        pr    <= 5'd0;
                        pc    <= 5'd0;
                        ph    <= 2'd0;
                        rmin  <= 5'd31;
                        rmax  <= 5'd0;
                        cmin  <= 5'd31;
                        cmax  <= 5'd0;
                        state <= norm_en ? S_BB : S_SEND;
                    end else begin                         // not a digit (empty scene, shadow, wrong polarity)
                        for (i = 0; i < 10; i = i + 1)
                            score[i] <= (score[i] > SCORE_REJ) ? (score[i] - SCORE_REJ) : 4'd0;
                        state <= S_IDLE;
                    end
                end
                S_BB: begin                                // box around the white pixels, 3 clocks per read
                    case (ph)
                        2'd0: begin
                            raw_ra <= cur_addr;
                            ph     <= 2'd1;
                        end
                        2'd1: ph <= 2'd2;
                        default: begin
                            if (raw_rd > BB_LEVEL) begin
                                if (pr < rmin) rmin <= pr;
                                if (pr > rmax) rmax <= pr;
                                if (pc < cmin) cmin <= pc;
                                if (pc > cmax) cmax <= pc;
                            end
                            ph <= 2'd0;
                            if (pc == 5'd27) begin
                                pc <= 5'd0;
                                if (pr == 5'd27) begin
                                    pr    <= 5'd0;
                                    rph   <= 3'd0;
                                    state <= S_RS;
                                end else begin
                                    pr <= pr + 5'd1;
                                end
                            end else begin
                                pc <= pc + 5'd1;
                            end
                        end
                    endcase
                end
                S_RS: begin                                // resize + centre into the out RAM, 5 clocks per pixel
                    case (rph)
                        3'd0: begin
                            nrq <= br + {1'b0, prl, 1'b0};
                            ncq <= bc + {1'b0, pcl, 1'b0};
                            rph <= 3'd1;
                        end
                        3'd1: begin
                            srq <= srp[21:16];
                            scq <= scp[21:16];
                            rph <= 3'd2;
                        end
                        3'd2: begin
                            vq <= (srq >= ({1'b0, rmin} + 6'd16)) && (srq <= ({1'b0, rmax} + 6'd16)) &&
                                  (scq >= ({1'b0, cmin} + 6'd16)) && (scq <= ({1'b0, cmax} + 6'd16));
                            raw_ra <= {sr5, 5'd0} - {3'd0, sr5, 2'd0} + {5'd0, sc5};
                            rph <= 3'd3;
                        end
                        3'd3: rph <= 3'd4;
                        default: begin
                            out_we <= 1'b1;
                            out_wa <= cur_addr;
                            out_wd <= vq ? raw_rd : 8'd0;
                            rph    <= 3'd0;
                            if (pc == 5'd27) begin
                                pc <= 5'd0;
                                if (pr == 5'd27) begin
                                    pr    <= 5'd0;
                                    ph    <= 2'd0;
                                    state <= S_SEND;
                                end else begin
                                    pr <= pr + 5'd1;
                                end
                            end else begin
                                pc <= pc + 5'd1;
                            end
                        end
                    endcase
                end
                S_SEND: begin                              // write the finished picture into img_ram, 3 clocks per pixel
                    case (ph)
                        2'd0: begin
                            out_ra <= cur_addr;
                            raw_ra <= cur_addr;
                            ph     <= 2'd1;
                        end
                        2'd1: ph <= 2'd2;
                        default: begin
                            w_we   <= 1'b1;
                            w_addr <= cur_addr;
                            w_data <= norm_en ? out_rd : raw_rd;
                            ph     <= 2'd0;
                            if (pc == 5'd27) begin
                                pc <= 5'd0;
                                if (pr == 5'd27) begin
                                    state <= S_FIN;
                                end else begin
                                    pr <= pr + 5'd1;
                                end
                            end else begin
                                pc <= pc + 5'd1;
                            end
                        end
                    endcase
                end
                S_FIN: state <= S_START;                   // let the last pixel reach img_ram
                S_START: begin
                    nn_start <= 1'b1;
                    tmo      <= 24'd0;
                    state    <= S_RUN;
                end
                S_RUN: begin
                    tmo <= tmo + 24'd1;
                    if (nn_done) begin
                        for (i = 0; i < 10; i = i + 1) begin
                            if (i == nn_pred)
                                score[i] <= (score[i] >= (4'd15 - SCORE_UP)) ? 4'd15 : (score[i] + SCORE_UP);
                            else
                                score[i] <= (score[i] > 4'd1) ? (score[i] - 4'd1) : 4'd0;
                        end
                        state <= S_IDLE;
                    end else if (tmo == RUN_TIMEOUT) begin
                        state <= S_IDLE;
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule