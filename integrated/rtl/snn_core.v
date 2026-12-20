// Spiking neural network 784 -> 64 -> 10 with LIF neurons.
// One shared adder. For every time step:  GEN (make input spikes) -> L1 (hidden layer) -> L2 (output layer).
// The LIF arithmetic is in lif_neuron.v: one copy for the hidden layer (u_lif1) and one for the output layer (u_lif2).
module snn_core (
    input             clk,
    input             rst,
    input             start,        // 1-cycle pulse: the image is in img_ram
    input      [7:0]  img_data,     // pixel from img_ram (1-cycle latency)
    output     [9:0]  img_addr,
    output reg        busy = 1'b0,
    output reg        done = 1'b0,  // 1-cycle pulse, 'pred' and 'counts' are valid
    output reg [3:0]  pred = 4'd0,
    output     [79:0] counts        // 10 x 8-bit output spike counts, digit 0 in bits [7:0]
);
    `include "params.vh"   // T_STEPS, LEAK_K, THR1, THR2, VW, LFSR_SEED (made by quantize_export.py); must be INSIDE the module

    localparam [3:0] S_IDLE = 0,  S_GEN_WAIT = 1, S_GEN_USE = 2,
                     S_L1_INIT = 3, S_L1_WAIT = 4, S_L1_MAC = 5, S_L1_FIN = 6,
                     S_L2_INIT = 7, S_L2_WAIT = 8, S_L2_MAC = 9, S_L2_FIN = 10,
                     S_NEXT_T = 11, S_DONE = 12;

    reg [3:0]  state = S_IDLE;
    reg [4:0]  t   = 0;                 // time step
    reg [9:0]  i   = 0;                 // input index (pixel or hidden neuron)
    reg [5:0]  n   = 0;                 // hidden neuron 0..63
    reg [3:0]  k   = 0;                 // output neuron 0..9
    reg [15:0] wp1 = 0;                 // weight pointers: weights are stored neuron after neuron,
    reg [9:0]  wp2 = 0;                 // so they simply count up
    reg [7:0]  lfsr = LFSR_SEED;
    reg signed [VW-1:0] acc = 0;        // incoming current of the neuron being processed
    reg signed [VW-1:0] v1 [0:63];      // membrane potentials (stored charge), hidden layer
    reg signed [VW-1:0] v2 [0:9];       // membrane potentials, output layer
    reg [63:0] hid_spk = 64'd0;         // hidden spikes of the current time step
    reg [7:0]  cnt [0:9];               // output spike counters
    integer z, m;
    reg [7:0] bc; reg [3:0] bi;

    assign img_addr = i;
    assign counts = {cnt[9], cnt[8], cnt[7], cnt[6], cnt[5], cnt[4], cnt[3], cnt[2], cnt[1], cnt[0]};

    // ---------- memories ----------
    wire signed [7:0] w1_d, w2_d;
    wire spk_d;
    rom_sync #(.W(8), .D(50176), .AW(16), .FILE("w1.mem")) u_w1 (.clk(clk), .addr(wp1), .dout(w1_d));
    rom_sync #(.W(8), .D(640),   .AW(10), .FILE("w2.mem")) u_w2 (.clk(clk), .addr(wp2), .dout(w2_d));

    wire spk_we  = (state == S_GEN_USE);
    wire spk_bit = (lfsr <= img_data);                    // random number <= pixel  ->  spike
    spk_ram u_spk (.clk(clk), .we(spk_we), .waddr(i), .wdata(spk_bit), .raddr(i), .rdata(spk_d));

    // ---------- the two LIF neuron circuits ----------
    localparam signed [VW-1:0] THR1_W = THR1;             // thresholds, sized to match the neuron's ports
    localparam signed [VW-1:0] THR2_W = THR2;

    wire signed [VW-1:0] v1_cur = v1[n];                  // charge of the hidden neuron being processed
    wire signed [VW-1:0] v1_next;                         // its charge after this time step
    wire                 fire1;                           // did it fire?
    lif_neuron #(.VW(VW), .K(LEAK_K)) u_lif1 (.v_in(v1_cur), .current(acc), .thr(THR1_W), .v_out(v1_next), .spike(fire1));

    wire signed [VW-1:0] v2_cur = v2[k];                  // charge of the output neuron being processed
    wire signed [VW-1:0] v2_next;
    wire                 fire2;
    lif_neuron #(.VW(VW), .K(LEAK_K)) u_lif2 (.v_in(v2_cur), .current(acc), .thr(THR2_W), .v_out(v2_next), .spike(fire2));

    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            state <= S_IDLE; busy <= 1'b0;
        end else begin
            case (state)
                S_IDLE: if (start) begin                       // new image: clear all neuron state
                    for (z = 0; z < 64; z = z + 1) v1[z] <= 0;
                    for (z = 0; z < 10; z = z + 1) begin v2[z] <= 0; cnt[z] <= 0; end
                    hid_spk <= 64'd0; lfsr <= LFSR_SEED; t <= 0; i <= 0; busy <= 1'b1;
                    state <= S_GEN_WAIT;
                end

                // ---- GEN: one input spike per pixel (784 per time step) ----
                S_GEN_WAIT: state <= S_GEN_USE;                // lets the img_ram output settle
                S_GEN_USE: begin                               // spk_ram is written this cycle
                    lfsr <= {1'b0, lfsr[7:1]} ^ (lfsr[0] ? 8'hB8 : 8'h00);
                    if (i == 10'd783) begin i <= 0; n <= 0; wp1 <= 0; state <= S_L1_INIT; end
                    else begin i <= i + 1; state <= S_GEN_WAIT; end
                end

                // ---- LAYER 1: hidden neuron n sums the weights of the inputs that spiked ----
                S_L1_INIT: begin acc <= 0; state <= S_L1_WAIT; end
                S_L1_WAIT: state <= S_L1_MAC;                  // BRAM output settles
                S_L1_MAC: begin
                    if (spk_d) acc <= acc + w1_d;              // only an ADD, no multiplier
                    wp1 <= wp1 + 1;
                    if (i == 10'd783) begin i <= 0; state <= S_L1_FIN; end
                    else begin i <= i + 1; state <= S_L1_WAIT; end
                end
                S_L1_FIN: begin                                // u_lif1 has worked out the new charge and the spike
                    v1[n] <= v1_next;
                    hid_spk[n] <= fire1;
                    if (n == 6'd63) begin n <= 0; k <= 0; i <= 0; wp2 <= 0; state <= S_L2_INIT; end
                    else begin n <= n + 1; state <= S_L1_INIT; end
                end

                // ---- LAYER 2: output neuron k sums the weights of the hidden neurons that spiked ----
                S_L2_INIT: begin acc <= 0; state <= S_L2_WAIT; end
                S_L2_WAIT: state <= S_L2_MAC;
                S_L2_MAC: begin
                    if (hid_spk[i[5:0]]) acc <= acc + w2_d;
                    wp2 <= wp2 + 1;
                    if (i == 10'd63) begin i <= 0; state <= S_L2_FIN; end
                    else begin i <= i + 1; state <= S_L2_WAIT; end
                end
                S_L2_FIN: begin                                // u_lif2 has worked out the new charge and the spike
                    v2[k] <= v2_next;
                    if (fire2) cnt[k] <= cnt[k] + 8'd1;        // count the output spike
                    if (k == 4'd9) state <= S_NEXT_T;
                    else begin k <= k + 1; state <= S_L2_INIT; end
                end

                S_NEXT_T: begin
                    t <= t + 1;
                    if (t == T_STEPS - 1) state <= S_DONE;
                    else begin i <= 0; state <= S_GEN_WAIT; end
                end

                S_DONE: begin                                  // argmax: most spikes wins, ties -> lowest digit
                    bc = cnt[0]; bi = 4'd0;
                    for (m = 1; m < 10; m = m + 1)
                        if (cnt[m] > bc) begin bc = cnt[m]; bi = m[3:0]; end
                    pred <= bi; done <= 1'b1; busy <= 1'b0; state <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule