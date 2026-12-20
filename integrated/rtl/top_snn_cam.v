`timescale 1ns / 1ps
// Camera + spiking neural network, all in hardware.
//
//   OV7670 -> cam_capture -> +-> frame_writer -> frame_buf -> frame_streamer -> cam_uart_tx -> PC preview
//                            |
//                            +-> mnist_prep (28x28) -> snn_bridge -> img_ram -> snn_core -> digit
//
// The SNN part (img_ram, snn_core) is unchanged and runs on a 50 MHz clock (clk50), as in the SNN project.
// The camera and the preview run on the 100 MHz clock and the camera's PCLK.
//
// Switches:  sw[0] camera colour bars   sw[1] manual exposure   sw[2] Y byte phase
//            sw[3] built-in test picture in the preview
//            Recognition is fixed to: dark digit on light paper. No switch is needed. Keep ALL switches DOWN.
//            sw_exp = SW15..SW12 manual exposure value
// 7-segment (right-most digit): predicted digit, or "-" while no digit is in view.
// LEDs: [3:0] digit, [4] camera ID ok, [5] camera configured, [6] raw VSYNC, [7] digit valid,
//       [8] copying a picture into the SNN, [15] SNN busy.
module top_snn_cam (
    input  wire        clk,          // 100 MHz
    input  wire        btnC,         // reset
    input  wire [7:0]  sw,
    input  wire [3:0]  sw_exp,

    output wire        cam_xclk,
    output wire        cam_reset_n,
    output wire        cam_pwdn,
    inout  wire        cam_scl,
    inout  wire        cam_sda,
    input  wire        cam_pclk,
    input  wire        cam_vsync,
    input  wire        cam_href,
    input  wire [7:0]  cam_d,

    output wire        uart_tx,      // camera preview to the PC (USB-UART)

    output reg  [6:0]  seg,
    output wire        dp,
    output wire [3:0]  an,
    output wire [15:0] led
);
    // ---------------- clocks and resets ----------------
    reg clk_div = 1'b0;
    always @(posedge clk) clk_div <= ~clk_div;           // 100 MHz / 2
    wire clk50;
    BUFG u_clk50 (.I(clk_div), .O(clk50));

    reg [1:0] rs100 = 2'b11;
    always @(posedge clk) rs100 <= {rs100[0], btnC};
    wire rst = rs100[1];

    reg [1:0] rs50 = 2'b11;
    always @(posedge clk50) rs50 <= {rs50[0], btnC};
    wire rst50 = rs50[1];

    // ---------------- camera clock + configuration (100 MHz) ----------------
    clk_gen u_clk (.clk(clk), .xclk(cam_xclk));
    assign cam_pwdn = 1'b0;

    wire scl_low, sda_low;
    assign cam_scl = scl_low ? 1'b0 : 1'bz;
    assign cam_sda = sda_low ? 1'b0 : 1'bz;

    wire        cfg_done, ack_err;
    wire [15:0] pid;
    sccb_config u_cfg (
        .clk(clk), .rst(rst),
        .tp_en(sw[0]), .man_en(sw[1]), .exp_val({sw_exp, 4'h8}),
        .cam_reset_n(cam_reset_n),
        .scl_low(scl_low), .sda_low(sda_low), .sda_in(cam_sda),
        .done(cfg_done), .ack_err(ack_err), .pid(pid)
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

    // ---------------- live preview path (to the PC) ----------------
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

    wire        tx_start, tx_busy;
    wire [7:0]  tx_data;
    wire [15:0] frames_sent;
    wire [9:0]  dbg_addr;
    wire [7:0]  dbg_data;
    frame_streamer u_str (
        .clk(clk), .rst(rst),
        .frame_toggle(frame_toggle), .ready_bank(ready_bank),
        .rd_addr(rd_addr), .rd_data(rd_data), .rd_busy(rd_busy),
        .tx_start(tx_start), .tx_data(tx_data), .tx_busy(tx_busy),
        .frames_sent(frames_sent),
        .dbg_addr(dbg_addr), .dbg_data(dbg_data)
    );

    cam_uart_tx #(.CLKS_PER_BIT(50)) u_uart (
        .clk(clk), .rst(rst), .start(tx_start), .data(tx_data),
        .busy(tx_busy), .tx(uart_tx)
    );

    // ---------------- 28x28 picture for the SNN ----------------
    wire        p_toggle, p_bank;
    wire [7:0]  p_vmin, p_vmax, p_thr;
    wire        p_busy;
    wire [10:0] m_raddr;
    wire [7:0]  m_rdata;
    mnist_prep u_prep (
        .pclk(cam_pclk),
        .pix_valid(pix_valid), .pix_y(pix_y), .x(px), .y(py),
        .frame_start(frame_start), .frame_end(frame_end),
        .rd_busy(p_busy),
        .frame_toggle(p_toggle), .ready_bank(p_bank),
        .vmin(p_vmin), .vmax(p_vmax), .thr(p_thr),
        .rclk(clk50), .sel_max(1'b0), .raddr(m_raddr), .rdata(m_rdata)
    );

    // ---------------- bridge + the existing SNN (clk50) ----------------
    wire        w_we;
    wire [9:0]  w_addr;
    wire [7:0]  w_data;
    wire        nn_start, nn_busy, nn_done;
    wire [3:0]  nn_pred;
    wire [79:0] nn_counts;
    wire [9:0]  img_addr;
    wire [7:0]  img_data;
    wire [3:0]  digit;
    wire        digit_valid, copying;
    wire        dbg_c, dbg_lo, dbg_hi;

    snn_bridge u_bridge (
        .clk(clk50), .rst(rst50),
        .frame_toggle(p_toggle), .ready_bank(p_bank),
        .vmin(p_vmin), .vmax(p_vmax), .thr(p_thr),
        .inv(1'b1), .bin_mode(1'b0), .norm_en(1'b1),
        .rd_busy(p_busy), .m_raddr(m_raddr), .m_rdata(m_rdata),
        .w_we(w_we), .w_addr(w_addr), .w_data(w_data),
        .nn_start(nn_start), .nn_busy(nn_busy), .nn_done(nn_done), .nn_pred(nn_pred),
        .digit(digit), .digit_valid(digit_valid), .copying(copying),
        .dbg_c(dbg_c), .dbg_lo(dbg_lo), .dbg_hi(dbg_hi)
    );

    img_ram u_img (.clk(clk50), .we(w_we), .waddr(w_addr), .wdata(w_data),
                   .raddr(img_addr), .rdata(img_data));

    // copy of the picture sent to the SNN, read by the preview streamer (second window in viewer.py)
    frame_buf #(.DEPTH(1024), .AW(10)) u_dbg (
        .wclk(clk50), .we(w_we), .waddr(w_addr), .wdata(w_data),
        .rclk(clk), .raddr(dbg_addr), .rdata(dbg_data)
    );

    snn_core u_nn (.clk(clk50), .rst(rst50), .start(nn_start), .img_data(img_data), .img_addr(img_addr),
                   .busy(nn_busy), .done(nn_done), .pred(nn_pred), .counts(nn_counts));

    // ---------------- display ----------------
    wire pid_ok = (pid == 16'h7673);
    assign led = {nn_busy, 3'd0, dbg_hi, dbg_lo, dbg_c, copying, digit_valid, cam_vsync, cfg_done, pid_ok, digit};
    assign an  = 4'b1110;
    assign dp  = 1'b1;
    always @(*) begin
        if (!digit_valid) seg = 7'b0111111;              // "-" : no digit in view
        else case (digit)                                // {g,f,e,d,c,b,a}, active low
            4'd0: seg = 7'b1000000;  4'd1: seg = 7'b1111001;
            4'd2: seg = 7'b0100100;  4'd3: seg = 7'b0110000;
            4'd4: seg = 7'b0011001;  4'd5: seg = 7'b0010010;
            4'd6: seg = 7'b0000010;  4'd7: seg = 7'b1111000;
            4'd8: seg = 7'b0000000;  4'd9: seg = 7'b0010000;
            default: seg = 7'b1111111;
        endcase
    end
endmodule