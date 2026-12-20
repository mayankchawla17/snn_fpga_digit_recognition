`timescale 1ns / 1ps
// Stage-3 top: live camera preview over USB-UART (2 Mbaud), no VGA needed.
//   camera -> cam_capture -> frame_writer -> frame_buf (2 banks) -> frame_streamer -> uart_tx -> PC
// 7-segment: number of frames sent so far (hex), it should keep counting.
// LEDs: [0] config done, [1] ID==7673, [2] raw VSYNC, [3] frames-sent bit 0, [4] streaming now.
// sw[2] selects which byte of each YUV pair is Y. If the picture looks flat grey, flip it.
module top_live (
    input  wire        clk,
    input  wire        btnC,
    input  wire [5:0]  sw,        // sw[0] camera colour bars, sw[1] manual exposure, sw[2] Y byte phase,
                                  // sw[3] built-in test picture, sw[5:4] display: 00 frames sent,
                                  // 01 bytes per line, 10 lines per frame
    input  wire [3:0]  sw_exp,    // SW15..SW12: manual exposure (sw_exp[3] = SW15)

    output wire        cam_xclk,
    output wire        cam_reset_n,
    output wire        cam_pwdn,
    inout  wire        cam_scl,
    inout  wire        cam_sda,
    input  wire        cam_pclk,
    input  wire        cam_vsync,
    input  wire        cam_href,
    input  wire [7:0]  cam_d,

    output wire        uart_tx,

    output reg  [6:0]  seg,
    output wire        dp,
    output reg  [3:0]  an,
    output wire [15:0] led
);
    reg [1:0] rs = 2'b11;
    always @(posedge clk) rs <= {rs[0], btnC};
    wire rst = rs[1];

    // ---------------- camera clock + configuration ----------------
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
        .tp_en(sw[0]), .man_en(sw[1]), .exp_val({sw_exp, 4'h8}),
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

    // ---------------- frame buffer ----------------
    wire        we;
    wire [15:0] waddr;
    wire [7:0]  wdata;
    wire        frame_toggle, ready_bank;
    wire        rd_busy;
    frame_writer u_wr (
        .pclk(cam_pclk),
        .pix_valid(pix_valid), .pix_y(pix_y), .x(px), .y(py),
        .frame_start(frame_start), .frame_end(frame_end),
        .rd_busy(rd_busy), .gen_en(sw[3]),
        .we(we), .waddr(waddr), .wdata(wdata),
        .frame_toggle(frame_toggle), .ready_bank(ready_bank)
    );

    wire [15:0] rd_addr;
    wire [7:0]  rd_data;
    frame_buf u_buf (
        .wclk(cam_pclk), .we(we), .waddr(waddr), .wdata(wdata),
        .rclk(clk), .raddr(rd_addr), .rdata(rd_data)
    );

    // ---------------- streaming to the PC ----------------
    wire        tx_start, tx_busy;
    wire [7:0]  tx_data;
    wire [15:0] frames_sent;
    frame_streamer u_str (
        .clk(clk), .rst(rst),
        .frame_toggle(frame_toggle), .ready_bank(ready_bank),
        .rd_addr(rd_addr), .rd_data(rd_data), .rd_busy(rd_busy),
        .tx_start(tx_start), .tx_data(tx_data), .tx_busy(tx_busy),
        .frames_sent(frames_sent)
    );

    uart_tx #(.CLKS_PER_BIT(50)) u_uart (
        .clk(clk), .rst(rst), .start(tx_start), .data(tx_data),
        .busy(tx_busy), .tx(uart_tx)
    );

    // ---------------- status ----------------
    // value shown on the 7-segment display (statistics come from the PCLK domain, so re-register)
    reg [15:0] disp;
    always @* begin
        case (sw[5:4])
            2'd1: disp = {4'd0, bytes_per_line};
            2'd2: disp = {6'd0, lines_per_frame};
            default: disp = frames_sent;
        endcase
    end
    reg [15:0] disp_s1 = 16'd0, disp_s2 = 16'd0;
    always @(posedge clk) begin disp_s1 <= disp; disp_s2 <= disp_s1; end

    wire pid_ok = (pid == 16'h7673);
    assign led = {11'd0, rd_busy, frames_sent[0], cam_vsync, pid_ok, done};
    assign dp  = 1'b1;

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