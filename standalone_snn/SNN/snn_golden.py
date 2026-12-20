"""Numpy-only SNN helpers: LFSR, float reference, quantization, and the bit-exact INTEGER golden model.
The integer model is written to do exactly what the Verilog will do."""
import numpy as np

LEAK_K = 3          # leak: V = V - (V >>> 3)
SEED   = 0xA5       # LFSR start value (any non-zero 8-bit number)

def lfsr_sequence(n, seed=SEED):
    """8-bit Galois LFSR (polynomial x^8+x^6+x^5+x^4+1, mask 0xB8). Values 1..255, period 255.
    r[0] = seed, then each next value = (s >> 1) XOR (0xB8 if the lowest bit was 1)."""
    s, out = seed, np.empty(n, dtype=np.int64)
    for i in range(n):
        out[i] = s
        s = (s >> 1) ^ (0xB8 if (s & 1) else 0)
    return out

def input_spikes(X, seq, t):
    """X: (N,784) uint8 pixels. Step t uses the LFSR numbers seq[t*784 : (t+1)*784], one per pixel.
    spike = 1 when random <= pixel  -> probability = pixel/255."""
    r = seq[t * 784:(t + 1) * 784]
    return (r[None, :] <= X.astype(np.int64)).astype(np.int64)

def snn_float(X, W1, W2, T, beta, thr, seq):
    """Float reference using the SAME LFSR spikes (so it isolates the effect of quantization)."""
    N = X.shape[0]
    v1 = np.zeros((N, W1.shape[0])); v2 = np.zeros((N, W2.shape[0])); cnt = np.zeros((N, W2.shape[0]), dtype=np.int64)
    for t in range(T):
        s0 = input_spikes(X, seq, t).astype(np.float64)
        v1 = beta * v1 + s0 @ W1.T
        s1 = (v1 >= thr).astype(np.float64); v1 = v1 - s1 * thr
        v2 = beta * v2 + s1 @ W2.T
        s2 = (v2 >= thr); v2 = v2 - s2 * thr
        cnt += s2
    return cnt

def quantize_snn(W1, W2, thr):
    """int8 weights per layer; threshold converted into the same integer units as the weights."""
    out = {}
    for name, W in (("1", W1), ("2", W2)):
        scale = np.abs(W).max() / 127.0
        out["W" + name + "q"] = np.clip(np.round(W / scale), -127, 127).astype(np.int64)
        out["THR" + name] = int(round(thr / scale))
        out["scale" + name] = float(scale)
    return out

def mm(spikes, Wq):
    """spikes (N,in) of 0/1  x  Wq (out,in) int weights -> (N,out) integers.
    float32 matrix multiply is EXACT here (all sums are integers below 2^24) and much faster than int64."""
    return np.rint(spikes.astype(np.float32) @ Wq.T.astype(np.float32)).astype(np.int64)

def snn_int(X, q, T, seq, k=LEAK_K):
    """Integer golden model. Returns (spike counts (N,10), predictions, stats)."""
    N = X.shape[0]; H = q["W1q"].shape[0]; O = q["W2q"].shape[0]
    v1 = np.zeros((N, H), dtype=np.int64); v2 = np.zeros((N, O), dtype=np.int64)
    cnt = np.zeros((N, O), dtype=np.int64); hid_spk = 0
    maxabs = 0
    for t in range(T):
        s0 = input_spikes(X, seq, t)
        I1 = mm(s0, q["W1q"])                     # hardware: add the weight only where spike == 1
        v1 = v1 - (v1 >> k) + I1                   # leak (arithmetic shift = floor) then integrate
        s1 = (v1 >= q["THR1"]).astype(np.int64)    # fire
        v1 = v1 - s1 * q["THR1"]                   # reset by subtraction
        I2 = mm(s1, q["W2q"])
        v2 = v2 - (v2 >> k) + I2
        s2 = (v2 >= q["THR2"]).astype(np.int64)
        v2 = v2 - s2 * q["THR2"]
        cnt += s2; hid_spk += s1.sum()
        maxabs = max(maxabs, np.abs(v1).max(), np.abs(v2).max(), np.abs(I1).max(), np.abs(I2).max())
    pred = cnt.argmax(axis=1)                      # ties -> lowest index (same rule as hardware)
    srt = np.sort(cnt, axis=1)
    stats = dict(max_abs=int(maxabs), tie_rate=float((srt[:, -1] == srt[:, -2]).mean()),
                 hid_rate=float(hid_spk / (N * T * H)), mean_out_spikes=float(cnt.sum(1).mean()))
    return cnt, pred, stats

def dump_mem(arr, fname, bits):
    mask, digits = (1 << bits) - 1, bits // 4
    with open(fname, "w") as f:
        for v in np.asarray(arr).flatten():
            f.write(format(int(v) & mask, f"0{digits}x") + "\n")