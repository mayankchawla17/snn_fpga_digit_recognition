"""Find a rule that makes the system say "not a digit" for things that are not digits.
Idea: for a real digit, ONE output neuron should clearly win the spike count. For junk the votes are weak or split.
Rule:  accept the answer only if  (top count >= MIN_TOP)  and  (top - second >= MIN_MARGIN).
This script measures the spike counts of real MNIST digits and of "other things" with the integer golden model,
then searches for the best MIN_TOP / MIN_MARGIN and saves them in reject_rule.json (draw_digit.py reads that file).
Run (same folder as snn_float.pt):   python calibrate_reject.py [max % of real digits you accept losing, default 2]
Needs: torch, torchvision, pillow (already installed)."""
import sys, json
import numpy as np
import torch
from PIL import Image, ImageDraw
from torchvision import datasets
from snn_golden import lfsr_sequence, quantize_snn, snn_int
from draw_digit import to_mnist_28x28          # the SAME preparation the drawing window uses

def counts_for(X, q, T, seq):
    out = []
    for a in range(0, len(X), 1000):
        c, _, _ = snn_int(X[a:a + 1000], q, T, seq)
        out.append(c)
    return np.concatenate(out)

def top_margin(c):
    s = np.sort(c, axis=1)
    return s[:, -1], s[:, -1] - s[:, -2]

# ---------- "other things": drawn on a 280x280 canvas like the window, then prepared like the window ----------
def canvas_images(n, rng, kinds):
    imgs = []
    for k in range(n):
        im = Image.new("L", (280, 280), 0); d = ImageDraw.Draw(im)
        kind = kinds[k % len(kinds)]
        cx, cy = (int(v) for v in rng.integers(110, 170, 2)); r = int(rng.integers(40, 110))
        if kind == "circle":   d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=255, width=24)
        elif kind == "square": d.rectangle([cx - r, cy - r, cx + r, cy + r], outline=255, width=24)
        elif kind == "triangle":
            p = [(cx, cy - r), (cx - r, cy + r), (cx + r, cy + r), (cx, cy - r)]; d.line(p, fill=255, width=24, joint="curve")
        elif kind == "plus":
            d.line([cx - r, cy, cx + r, cy], fill=255, width=24); d.line([cx, cy - r, cx, cy + r], fill=255, width=24)
        elif kind == "scribble":
            pts = [tuple(int(v) for v in rng.integers(20, 260, 2)) for _ in range(int(rng.integers(5, 12)))]
            d.line(pts, fill=255, width=24, joint="curve")
        elif kind == "dots":
            for _ in range(int(rng.integers(3, 15))):
                x, y = (int(v) for v in rng.integers(20, 260, 2)); d.ellipse([x - 12, y - 12, x + 12, y + 12], fill=255)
        img = to_mnist_28x28(np.asarray(im))
        if img is not None: imgs.append(img.reshape(-1))
    return np.array(imgs, dtype=np.uint8)

def main():
    loss = float(sys.argv[1]) if len(sys.argv) > 1 else 2.0
    rng = np.random.default_rng(0)
    ck = torch.load("snn_float.pt", map_location="cpu")
    W1 = ck["state"]["fc1.weight"].numpy().astype(np.float64); W2 = ck["state"]["fc2.weight"].numpy().astype(np.float64)
    T, THR = int(ck["T"]), float(ck["THR"])
    q = quantize_snn(W1, W2, THR); seq = lfsr_sequence(T * 784)

    digits = datasets.MNIST("data", train=False, download=True).data.reshape(-1, 784).numpy().astype(np.uint8)
    others = {
        "circles, squares, triangles, plus": canvas_images(2000, rng, ["circle", "square", "triangle", "plus"]),
        "random scribbles":                 canvas_images(2000, rng, ["scribble"]),
        "random dots":                      canvas_images(1000, rng, ["dots"]),
        "random noise (every pixel)":       rng.integers(0, 256, (1000, 784)).astype(np.uint8),
    }
    try:                                                        # clothes: a good "something else" test (optional, needs a download)
        fm = datasets.FashionMNIST("data", train=False, download=True).data.numpy().astype(np.uint8)[:3000]
        prep = [to_mnist_28x28(x) for x in fm]
        others["clothes (Fashion-MNIST)"] = np.array([p.reshape(-1) for p in prep if p is not None], dtype=np.uint8)
    except Exception as e:
        print("(skipping Fashion-MNIST:", str(e)[:80], ")")

    print("running the integer golden model on every set ...")
    td, md = top_margin(counts_for(digits, q, T, seq))
    st = {name: top_margin(counts_for(X, q, T, seq)) for name, X in others.items()}
    print(f"\nreal digits: typical winning count {np.median(td):.0f} of {T}, typical gap to 2nd place {np.median(md):.0f}")
    for name, (t, m) in st.items():
        print(f"{name:36s} typical winning count {np.median(t):4.0f}, typical gap {np.median(m):4.0f}")

    def search(max_loss):
        best = None
        for A in range(1, T + 1):
            for B in range(0, T + 1):
                keep_d = ((td >= A) & (md >= B)).mean()
                if 1 - keep_d <= max_loss / 100:
                    rej = np.mean([1 - ((t >= A) & (m >= B)).mean() for t, m in st.values()])
                    key = (rej, -(A + B))
                    if best is None or key > best[0]: best = (key, A, B, keep_d)
        return best

    print("\nthe trade-off  (rule = accept only if top >= MIN_TOP and gap >= MIN_MARGIN):")
    print("  real digits lost | MIN_TOP MIN_MARGIN | share of 'other things' that gets rejected")
    for ml in (0.5, 1, 2, 5, 10):
        b = search(ml)
        if b: print(f"  {100 * (1 - b[3]):5.1f}%           |   {b[1]:2d}      {b[2]:2d}        | {100 * b[0][0]:.0f}%")
    b = search(loss)
    if b is None:
        print("no rule found; try a bigger allowed loss"); return
    _, A, B, keep_d = b
    print(f"\nCHOSEN (you allowed losing up to {loss}% of real digits):  MIN_TOP = {A},  MIN_MARGIN = {B}")
    print(f"  real digits still accepted: {100 * keep_d:.1f}%")
    for name, (t, m) in st.items():
        print(f"  {name:36s} rejected: {100 * (1 - ((t >= A) & (m >= B)).mean()):5.1f}%")
    json.dump({"min_top": A, "min_margin": B, "digit_loss_pct": round(100 * (1 - keep_d), 2)}, open("reject_rule.json", "w"))
    print("\nsaved reject_rule.json  (draw_digit.py will use it automatically)")

if __name__ == "__main__":
    main()
