`timescale 1ns / 1ps
// Stage-1 test top: generate XCLK, configure the OV7670 over SCCB, read the product ID
// and show it on the 7-segment display. Expected display: 7673.
// LEDs: [0] config done, [1] ack error seen, [2] ID == 7673, [3] camera reset released.
module top_camera_test (
    input  wire        clk,        // 100 MHz
    input  wire        btnC,       // reset (active high)

    // camera
    output wire        cam_xclk,
    output wire        cam_reset_n,
    output wire        cam_pwdn,
    inout  wire        cam_scl,
    inout  wire        cam_sda,
    input  wire        cam_pclk,   // unused in stage 1
    input  wire        cam_vsync,  // unused in stage 1
    input  wire        cam_href,   // unused in stage 1
    input  wire [7:0]  cam_d,      // unused in stage 1

    // board
    output reg  [6:0]  seg,
    output wire        dp,
    output reg  [3:0]  an,
    output wire [15:0] led
);
    // reset sync
    reg [1:0] rs = 2'b11;
    always @(posedge clk) rs <= {rs[0], btnC};
    wire rst = rs[1];

    clk_gen u_clk (.clk(clk), .xclk(cam_xclk));
    assign cam_pwdn = 1'b0;                       // camera powered up

    wire scl_low, sda_low;
    assign cam_scl = scl_low ? 1'b0 : 1'bz;       // open-drain
    assign cam_sda = sda_low ? 1'b0 : 1'bz;

    wire        done, ack_err;
    wire [15:0] pid;

    sccb_config u_cfg (
        .clk(clk), .rst(rst),
        .cam_reset_n(cam_reset_n),
        .scl_low(scl_low), .sda_low(sda_low), .sda_in(cam_sda),
        .done(done), .ack_err(ack_err), .pid(pid)
    );

    wire pid_ok = (pid == 16'h7673);
    assign led = {12'd0, cam_reset_n, pid_ok, ack_err, done};
    assign dp  = 1'b1;

    // 7-segment multiplexer (active low)
    reg [19:0] mux_cnt = 20'd0;
    always @(posedge clk) mux_cnt <= mux_cnt + 20'd1;
    wire [1:0] sel = mux_cnt[19:18];

    reg [3:0] nib;
    always @* begin
        case (sel)
            2'd0: nib = pid[3:0];
            2'd1: nib = pid[7:4];
            2'd2: nib = pid[11:8];
            default: nib = pid[15:12];
        endcase
        an = ~(4'b0001 << sel);
        case (nib)                       // {g,f,e,d,c,b,a}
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