`timescale 1ns / 1ps
// Stage-2 test top: stage 1 (config + ID check) plus the capture module, with no VGA/PC needed.
// 7-segment shows a value chosen by sw[1:0]:
//   00: bytes per line   (QVGA YUV422 expected 0280 = 640)
//   01: lines per frame  (expected 00F0 = 240)
//   10: frame counter    (counts up while the camera is streaming)
//   11: Y value of the centre pixel (x=160,y=120): cover the lens -> small, shine light -> large
// sw[2] picks which byte of each pair is Y (try both; the wrong phase sits near 80 whatever the light).
// LEDs: [0] config done, [1] ID==7673, [2] raw VSYNC, [3] raw HREF, [4] frame counter bit 3.
module top_capture_test (
    input  wire        clk,
    input  wire        btnC,
    input  wire [2:0]  sw,

    output wire        cam_xclk,
    output wire        cam_reset_n,
    output wire        cam_pwdn,
    inout  wire        cam_scl,
    inout  wire        cam_sda,
    input  wire        cam_pclk,
    input  wire        cam_vsync,
    input  wire        cam_href,
    input  wire [7:0]  cam_d,

    output reg  [6:0]  seg,
    output wire        dp,
    output reg  [3:0]  an,
    output wire [15:0] led
);
    reg [1:0] rs = 2'b11;
    always @(posedge clk) rs <= {rs[0], btnC};
    wire rst = rs[1];

    clk_gen u_clk (.clk(clk), .xclk(cam_xclk));
    assign cam_pwdn = 1'b0;

    wire scl_low, sda_low;
    assign cam_scl = scl_low ? 1'b0 : 1'bz;
    assign cam_sda = sda_low ? 1'b0 : 1'bz;

    wire        done, ack_err;
    wire [15:0] pid;
    sccb_config u_cfg (
        .clk(clk), .rst(rst), .cam_reset_n(cam_reset_n),
        .scl_low(scl_low), .sda_low(sda_low), .sda_in(cam_sda),
        .done(done), .ack_err(ack_err), .pid(pid)
    );

    // ---------------- capture (PCLK domain) ----------------
    wire        pix_valid, frame_start, frame_end;
    wire [7:0]  pix_y;
    wire [8:0]  px, py;
    wire [11:0] bytes_per_line;
    wire [9:0]  lines_per_frame;

    cam_capture u_cap (
        .pclk(cam_pclk), .vsync(cam_vsync), .href(cam_href), .d(cam_d),
        .y_phase(sw[2]),
        .pix_valid(pix_valid), .pix_y(pix_y), .x(px), .y(py),
        .frame_start(frame_start), .frame_end(frame_end),
        .bytes_per_line(bytes_per_line), .lines_per_frame(lines_per_frame)
    );

    reg [15:0] frame_cnt = 16'd0;
    reg [7:0]  center_y  = 8'd0;
    always @(posedge cam_pclk) begin
        if (frame_start) frame_cnt <= frame_cnt + 16'd1;
        if (pix_valid && px == 9'd160 && py == 9'd120) center_y <= pix_y;
    end

    // ---------------- display value, crossed into clk domain ----------------
    reg [15:0] disp;
    always @* begin
        case (sw[1:0])
            2'd0: disp = {4'd0, bytes_per_line};
            2'd1: disp = {6'd0, lines_per_frame};
            2'd2: disp = frame_cnt;
            default: disp = {8'd0, center_y};
        endcase
    end
    reg [15:0] disp_s1 = 16'd0, disp_s2 = 16'd0;
    always @(posedge clk) begin disp_s1 <= disp; disp_s2 <= disp_s1; end

    wire pid_ok = (pid == 16'h7673);
    assign led = {11'd0, frame_cnt[3], cam_href, cam_vsync, pid_ok, done};
    assign dp  = 1'b1;

    // ---------------- 7-segment multiplexer ----------------
    reg [19:0] mux_cnt = 20'd0;
    always @(posedge clk) mux_cnt <= mux_cnt + 20'd1;
    wire [1:0] sel = mux_cnt[19:18];

    reg [3:0] nib;
    always @* begin
        case (sel)
            2'd0: nib = disp_s2[3:0];
            2'd1: nib = disp_s2[7:4];
            2'd2: nib = disp_s2[11:8];
            default: nib = disp_s2[15:12];
        endcase
        an = ~(4'b0001 << sel);
        case (nib)
            4'h0: seg = 7'b1000000;
            4'h1: seg = 7'b1111001;
            4'h2: seg = 7'b0100100;
            4'h3: seg = 7'b0110000;
            4'h4: seg = 7'b0011001;
            4'h5: seg = 7'b0010010;
            4'h6: seg = 7'b0000010;
            4'h7: seg = 7'b1111000;
            4'h8: seg = 7'b0000000;
            4'h9: seg = 7'b0010000;
            4'hA: seg = 7'b0001000;
            4'hB: seg = 7'b0000011;
            4'hC: seg = 7'b1000110;
            4'hD: seg = 7'b0100001;
            4'hE: seg = 7'b0000110;
            default: seg = 7'b0001110;
        endcase
    end
endmodule