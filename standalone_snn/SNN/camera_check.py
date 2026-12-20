"""How well does the network read your camera pictures?  (Python only: uses the integer golden model = what the chip computes.)
Usage:  python camera_check.py [folder]          default folder: camera_data   (files named <digit>_<n>.png, made by collect_digits.py)
Run it in the SNN folder (needs snn_float.pt, snn_golden.py, draw_digit.py).
Steps for each picture: cut out the centre 112x112 box -> paper colour = typical colour along the box edges ->
ink = how different each pixel is from the paper -> shrink and centre like MNIST (28x28) -> golden model."""
import sys, glob, os
import numpy as np
import torch
from PIL import Image, ImageDraw
from snn_golden import lfsr_sequence, quantize_snn, snn_int
from draw_digit import to_mnist_28x28

BOX, R0, C0 = 112, 4, 24

def prepare(frame):
    box = frame[R0:R0 + BOX, C0:C0 + BOX].astype(np.float64)
    paper = np.median(np.concatenate([box[0], box[-1], box[:, 0], box[:, -1]]))
    return to_mnist_28x28(np.abs(box - paper))

def main():
    folder = sys.argv[1] if len(sys.argv) > 1 else "camera_data"
    files = sorted(f for f in glob.glob(f"{folder}/*.png") if not os.path.basename(f).startswith("preview"))
    if not files: sys.exit(f"no pictures found in {folder}")
    ck = torch.load("snn_float.pt", map_location="cpu")
    W1 = ck["state"]["fc1.weight"].numpy().astype(np.float64); W2 = ck["state"]["fc2.weight"].numpy().astype(np.float64)
    T, THR = int(ck["T"]), float(ck["THR"])
    q = quantize_snn(W1, W2, THR); seq = lfsr_sequence(T * 784)

    names, labels, imgs = [], [], []
    for f in files:
        frame = np.asarray(Image.open(f).convert("L"))
        if frame.shape != (120, 160): print("skipping", f, "(not 160x120)"); continue
        x = prepare(frame)
        if x is None: print("skipping", f, "(no ink found in the box)"); continue
        names.append(os.path.basename(f)); labels.append(int(os.path.basename(f).split("_")[0])); imgs.append(x.reshape(-1))
    counts, pred, _ = snn_int(np.array(imgs, dtype=np.uint8), q, T, seq)

    print(f"{'picture':14s} label  network says   output spike counts")
    for n, l, p, c in zip(names, labels, pred, counts):
        print(f"{n:14s} {l:3d}    {p:3d} {'ok ' if p == l else 'WRONG'}      {c.tolist()}")
    acc = np.mean(np.array(labels) == pred)
    print(f"\ncorrect: {int(round(acc * len(labels)))} of {len(labels)}  ({100 * acc:.0f} %)")

    # picture of what the network was actually given (28x28), with label -> answer underneath
    cell, cols = 28 * 5, 8
    rows = (len(imgs) + cols - 1) // cols
    sheet = Image.new("L", (cols * cell, rows * (cell + 14)), 40); d = ImageDraw.Draw(sheet)
    for i, (x, l, p) in enumerate(zip(imgs, labels, pred)):
        tile = Image.fromarray(x.reshape(28, 28)).resize((cell, cell), Image.NEAREST)
        sheet.paste(tile, ((i % cols) * cell, (i // cols) * (cell + 14)))
        d.text(((i % cols) * cell + 4, (i // cols) * (cell + 14) + cell + 1), f"{l} -> {p}", fill=255)
    sheet.save("camera_check_preview.png"); print("saved camera_check_preview.png  (what the network saw)")

if __name__ == "__main__":
    main()
