"""Draw a digit with the mouse (or load a picture), send it to the Basys 3, show the FPGA's answer.
Usage:  python draw_digit.py COM6              -> opens a drawing window
        python draw_digit.py COM6 digit.png    -> sends a picture of a digit instead
Needs:  pip install pyserial numpy pillow      (tkinter comes with Python)
Use YOUR board's port instead of COM6 (see: python -m serial.tools.list_ports -v)."""
import sys, os, json, time
import numpy as np
import serial
from PIL import Image, ImageDraw

RESAMPLE = getattr(Image, "Resampling", Image).LANCZOS

# ---- "not a digit" rule (made by calibrate_reject.py). Without that file every answer is shown. ----
REJECT_TEXT = "-"           # what the big answer box shows when the input is rejected (use " " to show nothing)
def load_rule():
    p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "reject_rule.json")
    if os.path.exists(p):
        r = json.load(open(p)); return int(r["min_top"]), int(r["min_margin"])
    return 0, 0
MIN_TOP, MIN_MARGIN = load_rule()

def judge(counts):
    """-> (is_digit, top, margin). A real digit needs one clear winner among the 10 output spike counts."""
    s = sorted(counts, reverse=True)
    top, margin = s[0], s[0] - s[1]
    return (top >= MIN_TOP and margin >= MIN_MARGIN), top, margin

def to_mnist_28x28(gray):
    """gray: 2-D array, WHITE digit on BLACK (0..255), any size.
    Returns a 28x28 uint8 image laid out like MNIST: the digit is scaled to fit a 20x20 box
    (keeping its shape) and then placed so its centre of mass is in the middle of the 28x28."""
    g = np.asarray(gray, dtype=np.float64)
    g = g - g.min()
    if g.max() > 0:
        g = g / g.max() * 255.0
    g[g < 60] = 0                                          # remove faint background noise
    ys, xs = np.nonzero(g)
    if len(xs) == 0:
        return None                                        # nothing drawn
    crop = g[ys.min():ys.max() + 1, xs.min():xs.max() + 1]  # tight box around the digit
    h, w = crop.shape
    s = 20.0 / max(h, w)
    nh, nw = max(1, round(h * s)), max(1, round(w * s))
    small = np.asarray(Image.fromarray(crop.astype(np.uint8)).resize((nw, nh), RESAMPLE), dtype=np.float64)
    tot = small.sum()
    cy = (small.sum(axis=1) * np.arange(nh)).sum() / tot    # centre of mass
    cx = (small.sum(axis=0) * np.arange(nw)).sum() / tot
    top, left = int(round(14 - cy)), int(round(14 - cx))
    out = np.zeros((28, 28))
    r0, c0 = max(top, 0), max(left, 0)
    r1, c1 = min(top + nh, 28), min(left + nw, 28)
    out[r0:r1, c0:c1] = small[r0 - top:r1 - top, c0 - left:c1 - left]
    return np.clip(out, 0, 255).astype(np.uint8)

def ask_board(ser, img28):
    """Send 784 pixel bytes, read back 11 bytes: [digit, count0 .. count9]."""
    ser.reset_input_buffer()
    ser.write(img28.astype(np.uint8).tobytes())
    r = ser.read(11)
    if len(r) != 11:
        return None
    return r[0], list(r[1:])

def ascii_art(img28):
    return "\n".join("".join(" .:*#"[min(4, int(v) * 5 // 256)] for v in row) for row in img28)

def load_picture(path):
    """Works for ANY background / ink colours (yellow, blue, paper, screenshots ...).
    The background colour is the typical colour along the picture's edges; every pixel is then
    rated by how different it is from that colour -> big value = ink. Result is already 'white digit on black'."""
    rgb = np.asarray(Image.open(path).convert("RGB"), dtype=np.float64)
    border = np.concatenate([rgb[0], rgb[-1], rgb[:, 0], rgb[:, -1]])
    bg = np.median(border, axis=0)
    return np.sqrt(((rgb - bg) ** 2).sum(axis=2))

def run_gui(ser):
    import random
    import tkinter as tk
    from tkinter import colorchooser
    from PIL import ImageTk
    root = tk.Tk(); root.title("Draw a digit - spiking network running on the Basys 3")
    S, PEN = 280, 24
    col = {"bg": "white", "ink": "black"}      # colours you SEE only; the data sent to the chip is always white-on-black
    pil = Image.new("L", (S, S), 0); pd = ImageDraw.Draw(pil)       # hidden copy of the drawing: white digit on black
    cv = tk.Canvas(root, width=S, height=S, bg=col["bg"], cursor="cross", highlightthickness=0)
    cv.grid(row=0, column=0, rowspan=4, padx=8, pady=8)
    last = [None]

    def dot(x, y):
        r = PEN // 2
        cv.create_oval(x - r, y - r, x + r, y + r, fill=col["ink"], outline=col["ink"], tags="ink")
        pd.ellipse([x - r, y - r, x + r, y + r], fill=255)
    def down(e): last[0] = (e.x, e.y); dot(e.x, e.y)
    def move(e):
        if last[0]:
            x0, y0 = last[0]
            cv.create_line(x0, y0, e.x, e.y, width=PEN, fill=col["ink"], capstyle=tk.ROUND, tags="ink")
            pd.line([x0, y0, e.x, e.y], fill=255, width=PEN)
        dot(e.x, e.y); last[0] = (e.x, e.y)
    def up(e): last[0] = None
    cv.bind("<Button-1>", down); cv.bind("<B1-Motion>", move); cv.bind("<ButtonRelease-1>", up)

    def set_bg(c):
        col["bg"] = c; cv.config(bg=c)
    def set_ink(c):
        col["ink"] = c
        for i in cv.find_withtag("ink"):                   # recolour what is already drawn
            if cv.type(i) == "line": cv.itemconfig(i, fill=c)
            else: cv.itemconfig(i, fill=c, outline=c)
    def pick_bg():
        c = colorchooser.askcolor(color=col["bg"], title="Background colour")[1]
        if c: set_bg(c)
    def pick_ink():
        c = colorchooser.askcolor(color=col["ink"], title="Pen colour")[1]
        if c: set_ink(c)
    def randomize():
        rnd = lambda: "#%02x%02x%02x" % (random.randrange(256), random.randrange(256), random.randrange(256))
        set_bg(rnd()); set_ink(rnd())

    result = tk.Label(root, text="?", font=("Arial", 72, "bold"), width=3)
    result.grid(row=0, column=1, padx=8)
    preview = tk.Label(root, text="(28x28 sent to the chip)", font=("Arial", 8))
    preview.grid(row=1, column=1)
    info = tk.Label(root, text="", font=("Consolas", 9), justify="left", anchor="nw", width=34, height=14)
    info.grid(row=2, column=1, padx=8)

    def clear(_=None):
        cv.delete("ink"); pd.rectangle([0, 0, S, S], fill=0)
        result.config(text="?"); info.config(text=""); preview.config(image="", text="(28x28 sent to the chip)")
        preview.image = None
    def send(_=None):
        img = to_mnist_28x28(np.asarray(pil))              # always built from the hidden white-on-black copy
        if img is None:
            info.config(text="draw a digit first"); return
        ph = ImageTk.PhotoImage(Image.fromarray(img).resize((112, 112), Image.NEAREST))
        preview.config(image=ph, text=""); preview.image = ph
        info.config(text="waiting for the board..."); root.update_idletasks()
        t0 = time.time(); ans = ask_board(ser, img); dt = time.time() - t0
        if ans is None:
            info.config(text="no reply from the board.\nIs it programmed? Right COM port?"); return
        digit, counts = ans
        ok, top, margin = judge(counts)
        result.config(text=str(digit) if ok else REJECT_TEXT)
        lines = [f" {d}: {'#' * c:<25} {c:2d}" for d, c in enumerate(counts)]
        verdict = "" if ok else f"NOT A DIGIT (best {top}, gap {margin};\nneeds >= {MIN_TOP} and >= {MIN_MARGIN})\n"
        info.config(text=verdict + "output spikes (max 25):\n" + "\n".join(lines) + f"\n\nreply in {dt * 1000:.0f} ms")

    bar = tk.Frame(root); bar.grid(row=3, column=1, pady=6)
    tk.Button(bar, text="Send to FPGA (Enter)", command=send, font=("Arial", 10), bg="#cde8cd").grid(row=0, column=0, columnspan=2, pady=2, sticky="ew")
    tk.Button(bar, text="Clear (C)", command=clear, font=("Arial", 10)).grid(row=1, column=0, columnspan=2, pady=2, sticky="ew")
    tk.Button(bar, text="Background...", command=pick_bg, font=("Arial", 9)).grid(row=2, column=0, padx=2, pady=2)
    tk.Button(bar, text="Pen...", command=pick_ink, font=("Arial", 9)).grid(row=2, column=1, padx=2, pady=2)
    tk.Button(bar, text="Random colours", command=randomize, font=("Arial", 9)).grid(row=3, column=0, columnspan=2, pady=2, sticky="ew")
    root.bind("<Return>", send); root.bind("c", clear)
    root.mainloop()

def main():
    if len(sys.argv) < 2:
        print(__doc__); return
    try:
        ser = serial.Serial(sys.argv[1], 115200, timeout=3)
    except serial.SerialException as e:
        print(f"Could not open {sys.argv[1]}: {e}\nCheck the port with:  python -m serial.tools.list_ports -v"); return
    if len(sys.argv) > 2:                                   # picture mode
        img = to_mnist_28x28(load_picture(sys.argv[2]))
        if img is None:
            print("No digit found in the picture."); return
        print("What the chip receives (28x28):\n" + ascii_art(img))
        ans = ask_board(ser, img)
        if ans is None:
            print("no reply from the board")
        else:
            ok, top, margin = judge(ans[1])
            print(f"\nFPGA says: {ans[0] if ok else 'not a digit'}   (best count {top}, gap {margin})\noutput spike counts: {ans[1]}")
    else:
        run_gui(ser)

if __name__ == "__main__":
    main()
