"""Train a hardware-friendly SNN on MNIST:  784 -> 64 -> 10, LIF neurons, rate-coded input.
Run:   python train_snn.py
Needs: pip install torch torchvision numpy
Output: snn_float.pt  (float weights + settings, used by the quantization step next)
"""
import numpy as np, torch, torch.nn as nn, torch.nn.functional as F
from torchvision import datasets

# ------------- settings: the Verilog must use the same values later -------------
HID    = 64                    # hidden neurons
T      = 25                    # time steps per image
LEAK_K = 3                     # hardware leak is  V - (V >> 3)
BETA   = 1.0 - 2.0 ** -LEAK_K  # = 0.875, the same leak written as a multiplication
THR    = 1.0                   # firing threshold (float units; turned into integers later)
SLOPE  = 25.0                  # steepness of the surrogate gradient
EPOCHS, BATCH, LR, SEED = 10, 128, 1e-3, 0

dev = "cuda" if torch.cuda.is_available() else "cpu"
torch.manual_seed(SEED); np.random.seed(SEED)
print("device:", dev)

# ------------- data: pixels scaled to 0..1 (pixel/255), flattened to 784 -------------
tr = datasets.MNIST("data", train=True,  download=True)
te = datasets.MNIST("data", train=False, download=True)
Xtr = tr.data.reshape(-1, 784).float().div(255).to(dev); ytr = tr.targets.to(dev)
Xte = te.data.reshape(-1, 784).float().div(255).to(dev); yte = te.targets.to(dev)

# ------------- spike function with surrogate gradient -------------
class Spike(torch.autograd.Function):
    @staticmethod
    def forward(ctx, x):                       # x = V - threshold
        ctx.save_for_backward(x)
        return (x >= 0).float()                # real hard spike: 1 if V >= threshold
    @staticmethod
    def backward(ctx, grad_out):               # pretend the step was a smooth curve
        (x,) = ctx.saved_tensors
        return grad_out / (SLOPE * x.abs() + 1.0) ** 2

# ------------- the network -------------
class SNN(nn.Module):
    def __init__(self):
        super().__init__()
        self.fc1 = nn.Linear(784, HID, bias=False)   # no bias: simpler hardware
        self.fc2 = nn.Linear(HID, 10, bias=False)
        self.hid_rate = 0.0

    def forward(self, x):                      # x: (batch, 784), values 0..1
        B = x.shape[0]
        v1 = torch.zeros(B, HID, device=x.device)    # membrane potentials start at 0
        v2 = torch.zeros(B, 10,  device=x.device)
        counts = torch.zeros(B, 10, device=x.device) # output spike counters
        hid_spikes = 0.0
        for t in range(T):
            inp = (torch.rand_like(x) < x).float()   # rate coding: bright pixel -> frequent spike
            # hidden layer: leak, integrate, fire, reset by subtraction
            v1 = BETA * v1 + self.fc1(inp)
            s1 = Spike.apply(v1 - THR)
            v1 = v1 - s1.detach() * THR
            # output layer: same thing, fed by the hidden spikes of this same step
            v2 = BETA * v2 + self.fc2(s1)
            s2 = Spike.apply(v2 - THR)
            v2 = v2 - s2.detach() * THR
            counts = counts + s2
            hid_spikes = hid_spikes + s1.detach().sum()
        self.hid_rate = (hid_spikes / (B * T * HID)).item()
        return counts                                # (batch, 10) spike counts

model = SNN().to(dev)
opt = torch.optim.Adam(model.parameters(), lr=LR)

def evaluate(X, y):
    model.eval(); ok = 0
    with torch.no_grad():
        for k in range(0, len(X), 1000):
            ok += (model(X[k:k+1000]).argmax(1) == y[k:k+1000]).sum().item()
    return ok / len(X)

# ------------- training loop -------------
for ep in range(EPOCHS):
    model.train()
    perm = torch.randperm(len(Xtr), device=dev); tot = 0.0
    for n, k in enumerate(range(0, len(Xtr), BATCH)):
        idx = perm[k:k + BATCH]
        counts = model(Xtr[idx])                       # forward over T time steps
        loss = F.cross_entropy(counts, ytr[idx])       # right neuron should spike most
        opt.zero_grad(); loss.backward(); opt.step()   # backprop through time, update weights
        tot += loss.item() * len(idx)
        if n % 100 == 0:
            print(f"  ep {ep+1} batch {n:3d}  loss {loss.item():.3f}  hidden firing rate {model.hid_rate:.3f}")
    acc = evaluate(Xte, yte)
    print(f"epoch {ep+1:2d}/{EPOCHS}  train loss {tot/len(Xtr):.4f}  TEST acc {acc:.4f}  hidden rate {model.hid_rate:.3f}")

torch.save({"state": model.state_dict(), "HID": HID, "T": T, "LEAK_K": LEAK_K, "THR": THR}, "snn_float.pt")
print("saved snn_float.pt")