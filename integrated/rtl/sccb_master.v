`timescale 1ns / 1ps
// Byte-level SCCB (I2C-like) master. Open-drain: the top drives the pin low
// when *_low = 1 and releases it (high-Z) when *_low = 0.
// Commands: START, STOP, WRITE byte (9th bit = ack sampled), READ byte (master NACKs).
// TICK_DIV = clk cycles per quarter SCL period. 250 -> 100 kHz SCL at 100 MHz.
module sccb_master #(
    parameter TICK_DIV = 250
)(
    input  wire       clk,
    input  wire       rst,
    input  wire       go,        // 1-cycle pulse, only when busy = 0
    input  wire [1:0] cmd,       // 0 START, 1 STOP, 2 WRITE, 3 READ
    input  wire [7:0] wdata,
    output wire       busy,
    output reg  [7:0] rdata,
    output reg        nack,      // 9th bit of last WRITE (0 = slave acked)
    output reg        scl_low,
    output reg        sda_low,
    input  wire       sda_in
);
    localparam C_START = 2'd0, C_STOP = 2'd1, C_WR = 2'd2, C_RD = 2'd3;

    reg busy_r;
    assign busy = busy_r | go;   // busy is visible the same cycle go is seen

    // synchronise SDA input
    reg sda_s1, sda_s2;
    always @(posedge clk) begin
        sda_s1 <= sda_in;
        sda_s2 <= sda_s1;
    end

    // quarter-bit tick
    reg [8:0] div;
    wire tick = (div == TICK_DIV - 1);
    always @(posedge clk) begin
        if (rst || tick) div <= 9'd0;
        else             div <= div + 9'd1;
    end

    reg [1:0] cmd_r;
    reg [1:0] phase;
    reg [3:0] bitc;
    reg [7:0] sh;

    always @(posedge clk) begin
        if (rst) begin
            busy_r  <= 1'b0;
            scl_low <= 1'b0;
            sda_low <= 1'b0;
            phase   <= 2'd0;
            bitc    <= 4'd0;
            rdata   <= 8'd0;
            nack    <= 1'b0;
            cmd_r   <= 2'd0;
            sh      <= 8'd0;
        end else if (!busy_r) begin
            if (go) begin
                busy_r <= 1'b1;
                cmd_r  <= cmd;
                sh     <= wdata;
                phase  <= 2'd0;
                bitc   <= 4'd0;
            end
        end else if (tick) begin
            phase <= phase + 2'd1;
            case (cmd_r)
                C_START: case (phase)
                    2'd0: begin sda_low <= 1'b0; scl_low <= 1'b0; end // both released (high)
                    2'd1: sda_low <= 1'b1;                            // SDA falls, SCL high = START
                    2'd2: scl_low <= 1'b1;                            // SCL low
                    2'd3: busy_r  <= 1'b0;
                endcase
                C_STOP: case (phase)
                    2'd0: begin sda_low <= 1'b1; scl_low <= 1'b1; end // both low
                    2'd1: scl_low <= 1'b0;                            // SCL high
                    2'd2: sda_low <= 1'b0;                            // SDA rises, SCL high = STOP
                    2'd3: busy_r  <= 1'b0;
                endcase
                default: case (phase)   // WRITE or READ, 9 bit slots
                    2'd0: begin
                        scl_low <= 1'b1;
                        sda_low <= (cmd_r == C_WR && bitc < 4'd8) ? ~sh[7] : 1'b0;
                    end
                    2'd1: scl_low <= 1'b0;
                    2'd2: begin
                        if (cmd_r == C_RD && bitc < 4'd8)  rdata <= {rdata[6:0], sda_s2};
                        if (cmd_r == C_WR && bitc == 4'd8) nack  <= sda_s2;
                    end
                    2'd3: begin
                        scl_low <= 1'b1;
                        if (cmd_r == C_WR && bitc < 4'd8) sh <= {sh[6:0], 1'b0};
                        bitc <= bitc + 4'd1;
                        if (bitc == 4'd8) busy_r <= 1'b0;
                    end
                endcase
            endcase
        end
    end
endmodule