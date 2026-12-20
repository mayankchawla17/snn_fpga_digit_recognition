// One Leaky-Integrate-and-Fire (LIF) neuron update for ONE time step. Pure logic, no clock.
//
//   v_new = v_in - (v_in / 2^K) + current     leak a little charge, then add the incoming current
//   spike = (v_new >= thr)                    fire when the charge reaches the threshold
//   v_out = v_new - thr   if it fired         "reset by subtraction": keep the extra charge
//         = v_new         otherwise
//
// This module only does the arithmetic. The stored charge of every neuron lives in snn_core.v (arrays v1 / v2):
// snn_core hands a neuron's charge in through v_in, and writes v_out back when the update is finished.
module lif_neuron #(
    parameter VW = 24,                 // bits of the charge (signed)
    parameter K  = 3                   // leak = charge / 2^K  (K = 3 -> beta = 1 - 1/8 = 0.875)
)(
    input  signed [VW-1:0] v_in,       // charge before this time step
    input  signed [VW-1:0] current,    // sum of the weights of the inputs that spiked
    input  signed [VW-1:0] thr,        // firing threshold
    output signed [VW-1:0] v_out,      // charge after this time step
    output                 spike       // 1 = the neuron fired
);
    wire signed [VW-1:0] v_new = v_in - (v_in >>> K) + current;   // >>> keeps the sign (divide by 2^K, round down)
    assign spike = (v_new >= thr);
    assign v_out = spike ? (v_new - thr) : v_new;
endmodule