`timescale 1ns / 1ps
// OV7670 power-up sequencer:
//   1 ms reset low -> 10 ms wait -> write register table -> read product ID (0x0A, 0x0B).
// Expected pid = 16'h7673.
module sccb_config (
    input  wire        clk,        // 100 MHz
    input  wire        rst,        // active high
    input  wire        tp_en,      // 1 = colour-bar test pattern (checks the data path)
    input  wire        man_en,     // 1 = manual exposure, minimum gain (AEC/AGC off)
    input  wire [7:0]  exp_val,    // manual exposure value (used when man_en = 1)
    output reg         cam_reset_n,
    output wire        scl_low,
    output wire        sda_low,
    input  wire        sda_in,
    output reg         done,
    output reg         ack_err,    // sticky: a write was not acked (informational)
    output reg  [15:0] pid
);
    localparam C_START = 2'd0, C_STOP = 2'd1, C_WR = 2'd2, C_RD = 2'd3;
    localparam NUM = 22;

    // ---------------- register table {addr, value}; addr FF = ~10 ms delay ----------------
    // Starting point: QVGA (320x240), YUV422, slow PCLK. Refined/verified in the capture stage.
    reg [15:0] rom_q;
    reg [4:0]  idx;
    always @* begin
        case (idx)
            5'd0 : rom_q = 16'h1280; // COM7: software reset
            5'd1 : rom_q = 16'hFF00; // delay
            5'd2 : rom_q = 16'h1210; // COM7: QVGA, YUV
            5'd3 : rom_q = 16'h1101; // CLKRC: PCLK = XCLK/2
            5'd4 : rom_q = 16'h3A04; // TSLB
            5'd5 : rom_q = 16'h40C0; // COM15: full range 00-FF
            5'd6 : rom_q = 16'h0C04; // COM3: DCW enable
            5'd7 : rom_q = 16'h3E19; // COM14: manual scaling, PCLK divide
            5'd8 : rom_q = 16'h703A; // SCALING_XSC
            5'd9 : rom_q = {8'h71, tp_en ? 8'hB5 : 8'h35}; // SCALING_YSC (bit7 = colour-bar test pattern)
            5'd10: rom_q = 16'h7211; // SCALING_DCWCTR
            5'd11: rom_q = 16'h73F1; // SCALING_PCLK_DIV
            5'd12: rom_q = 16'hA202; // SCALING_PCLK_DELAY
            5'd13: rom_q = 16'h1716; // HSTART
            5'd14: rom_q = 16'h1804; // HSTOP
            5'd15: rom_q = 16'h3224; // HREF
            5'd16: rom_q = 16'h1902; // VSTART
            5'd17: rom_q = 16'h1A7A; // VSTOP
            5'd18: rom_q = 16'h030A; // VREF
            5'd19: rom_q = {8'h13, man_en ? 8'h8A : 8'h8F}; // COM8: manual = AEC off, AGC off
            5'd20: rom_q = 16'h0000;                        // GAIN = minimum (ignored in auto mode)
            5'd21: rom_q = {8'h10, exp_val};                // AECH exposure (ignored in auto mode)
            default: rom_q = 16'hFF00;
        endcase
    end

    // ---------------- SCCB master ----------------
    reg        m_go;
    reg  [1:0] m_cmd;
    reg  [7:0] m_wd;
    wire       m_busy;
    wire [7:0] m_rdata;
    wire       m_nack;

    sccb_master #(.TICK_DIV(250)) u_m (
        .clk(clk), .rst(rst), .go(m_go), .cmd(m_cmd), .wdata(m_wd),
        .busy(m_busy), .rdata(m_rdata), .nack(m_nack),
        .scl_low(scl_low), .sda_low(sda_low), .sda_in(sda_in)
    );

    // ---------------- sequencer ----------------
    localparam S_RST_LOW = 3'd0, S_RST_HI = 3'd1, S_FETCH = 3'd2,
               S_DELAY   = 3'd3, S_XFER   = 3'd4, S_DONE  = 3'd5;

    reg [2:0]  state;
    reg [20:0] cnt;
    reg [3:0]  step;
    reg        issued;
    reg        is_read;
    reg [7:0]  reg_addr, reg_val;

    // command for current step
    reg [1:0] cmd_c;
    reg [7:0] wd_c;
    wire [3:0] last_step = is_read ? 4'd7 : 4'd4;

    always @* begin
        cmd_c = C_START;
        wd_c  = 8'h00;
        if (!is_read) begin
            case (step)
                4'd0: cmd_c = C_START;
                4'd1: begin cmd_c = C_WR; wd_c = 8'h42;     end // slave write ID
                4'd2: begin cmd_c = C_WR; wd_c = reg_addr;  end
                4'd3: begin cmd_c = C_WR; wd_c = reg_val;   end
                default: cmd_c = C_STOP;
            endcase
        end else begin
            case (step)
                4'd0: cmd_c = C_START;
                4'd1: begin cmd_c = C_WR; wd_c = 8'h42;     end
                4'd2: begin cmd_c = C_WR; wd_c = reg_addr;  end
                4'd3: cmd_c = C_STOP;
                4'd4: cmd_c = C_START;
                4'd5: begin cmd_c = C_WR; wd_c = 8'h43;     end // slave read ID
                4'd6: cmd_c = C_RD;
                default: cmd_c = C_STOP;
            endcase
        end
    end

    always @(posedge clk) begin
        m_go <= 1'b0;
        if (rst) begin
            state       <= S_RST_LOW;
            cnt         <= 21'd0;
            idx         <= 5'd0;
            step        <= 4'd0;
            issued      <= 1'b0;
            is_read     <= 1'b0;
            cam_reset_n <= 1'b0;
            done        <= 1'b0;
            ack_err     <= 1'b0;
            pid         <= 16'd0;
            reg_addr    <= 8'd0;
            reg_val     <= 8'd0;
            m_cmd       <= 2'd0;
            m_wd        <= 8'd0;
        end else begin
            case (state)
                S_RST_LOW: begin
                    cam_reset_n <= 1'b0;
                    if (cnt == 21'd100_000) begin cnt <= 21'd0; state <= S_RST_HI; end
                    else cnt <= cnt + 21'd1;
                end
                S_RST_HI: begin
                    cam_reset_n <= 1'b1;
                    if (cnt == 21'd1_000_000) begin cnt <= 21'd0; state <= S_FETCH; end
                    else cnt <= cnt + 21'd1;
                end
                S_FETCH: begin
                    step   <= 4'd0;
                    issued <= 1'b0;
                    cnt    <= 21'd0;
                    if (idx == NUM) begin
                        is_read  <= 1'b1;
                        reg_addr <= 8'h0A;
                        state    <= S_XFER;
                    end else begin
                        reg_addr <= rom_q[15:8];
                        reg_val  <= rom_q[7:0];
                        state    <= (rom_q[15:8] == 8'hFF) ? S_DELAY : S_XFER;
                    end
                end
                S_DELAY: begin
                    if (cnt == 21'd1_000_000) begin idx <= idx + 5'd1; state <= S_FETCH; end
                    else cnt <= cnt + 21'd1;
                end
                S_XFER: begin
                    if (!issued) begin
                        if (!m_busy) begin
                            m_go   <= 1'b1;
                            m_cmd  <= cmd_c;
                            m_wd   <= wd_c;
                            issued <= 1'b1;
                        end
                    end else if (!m_busy) begin
                        issued <= 1'b0;
                        if (cmd_c == C_WR && m_nack) ack_err <= 1'b1;
                        if (is_read && step == 4'd6) begin
                            if (reg_addr == 8'h0A) pid[15:8] <= m_rdata;
                            else                   pid[7:0]  <= m_rdata;
                        end
                        if (step == last_step) begin
                            step <= 4'd0;
                            if (is_read) begin
                                if (reg_addr == 8'h0A) reg_addr <= 8'h0B;
                                else                   state    <= S_DONE;
                            end else begin
                                idx   <= idx + 5'd1;
                                state <= S_FETCH;
                            end
                        end else begin
                            step <= step + 4'd1;
                        end
                    end
                end
                S_DONE: done <= 1'b1;
                default: state <= S_RST_LOW;
            endcase
        end
    end
endmodule