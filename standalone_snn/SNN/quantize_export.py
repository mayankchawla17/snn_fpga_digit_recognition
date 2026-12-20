"""Step 2: float SNN -> integer SNN, check accuracy with the integer golden model, export files for Vivado.
Run (same folder as snn_float.pt and snn_golden.py):   python quantize_export.py
"""
import os, math, numpy as np, torch
from torchvision import datasets
from snn_golden import (LEAK_K, SEED, lfsr_sequence, snn_float, quantize_snn, snn_int, dump_mem)

os.makedirs("weights", exist_ok=True); os.makedirs("rtl", exist_ok=True)

# ---- 1. load the trained float weights ----
ck = torch.load("snn_float.pt", map_location="cpu")
W1 = ck["state"]["fc1.weight"].numpy().astype(np.float64)    # (64, 784)  neuron-major already
W2 = ck["state"]["fc2.weight"].numpy().astype(np.float64)    # (10, 64)
T, THR = int(ck["T"]), float(ck["THR"]); beta = 1 - 2.0 ** -int(ck["LEAK_K"])
assert int(ck["LEAK_K"]) == LEAK_K, "leak setting differs between training and golden model"
print(f"loaded: {W1.shape[0]} hidden neurons, T={T}, beta={beta}, threshold={THR}")

# ---- 2. test images ----
te = datasets.MNIST("data", train=False, download=True)
X = te.data.reshape(-1, 784).numpy().astype(np.uint8); y = te.targets.numpy()

# ---- 3. the hardware-style random numbers (LFSR), the same sequence is used for every image ----
seq = lfsr_sequence(T * 784)

# ---- 4. quantize ----
q = quantize_snn(W1, W2, THR)
print(f"layer1: scale {q['scale1']:.5f}  integer threshold THR1 = {q['THR1']}   weights {q['W1q'].min()}..{q['W1q'].max()}")
print(f"layer2: scale {q['scale2']:.5f}  integer threshold THR2 = {q['THR2']}   weights {q['W2q'].min()}..{q['W2q'].max()}")

# ---- 5. accuracy: float model vs integer golden model, SAME LFSR input spikes ----
cf, ci, pred = [], [], []
stats = []
for a in range(0, len(X), 1000):
    xb = X[a:a + 1000]
    cf.append(snn_float(xb, W1, W2, T, beta, THR, seq))
    c, p, st = snn_int(xb, q, T, seq); ci.append(c); pred.append(p); stats.append(st)
cf, ci, pred = np.concatenate(cf), np.concatenate(ci), np.concatenate(pred)
acc_f, acc_i = (cf.argmax(1) == y).mean(), (pred == y).mean()
max_abs = max(s["max_abs"] for s in stats)
print(f"\nfloat model + LFSR input : {acc_f:.4f}")
print(f"integer golden model     : {acc_i:.4f}   <- this is what the FPGA must reproduce")
print(f"tie rate (top-2 equal)   : {np.mean([s['tie_rate'] for s in stats]):.4f}")
print(f"hidden firing rate       : {np.mean([s['hid_rate'] for s in stats]):.3f}")
print(f"largest |value| inside any register: {max_abs}  -> needs {math.ceil(math.log2(max_abs + 1)) + 1} signed bits (we use 24)")
assert max_abs < 2 ** 23, "24-bit registers are too small"

# ---- 6. export for Verilog ----
dump_mem(q["W1q"], "weights/w1.mem", 8)          # 64*784 lines, neuron after neuron
dump_mem(q["W2q"], "weights/w2.mem", 8)          # 10*64 lines
with open("rtl/params.vh", "w") as f:
    f.write(f"localparam integer T_STEPS = {T};\nlocalparam integer LEAK_K  = {LEAK_K};\n"
            f"localparam integer THR1    = {q['THR1']};\nlocalparam integer THR2    = {q['THR2']};\n"
            f"localparam integer VW      = 24;\nlocalparam [7:0]   LFSR_SEED = 8'h{SEED:02X};\n")
N = 10                                            # first 10 test images for the Vivado testbench
dump_mem(X[:N], "weights/test_images.mem", 8)
dump_mem(ci[:N], "weights/test_counts.mem", 8)    # expected spike counts, 10 per image
dump_mem(pred[:N], "weights/test_pred.mem", 8)
np.savez("weights/test_set.npz", X=X[:1000], y=y[:1000], golden_pred=pred[:1000], golden_counts=ci[:1000])
print("\nexported: weights/w1.mem, w2.mem, test_*.mem, test_set.npz  and  rtl/params.vh")