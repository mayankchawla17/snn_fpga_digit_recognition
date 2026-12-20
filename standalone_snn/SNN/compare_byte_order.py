"""Decide which position of SW15 gives the BRIGHTNESS byte (and which gives the colour byte).
Usage:  python compare_byte_order.py COM6
Use a STILL, HIGH-CONTRAST target the camera can see clearly: e.g. a sheet of paper with a big thick black shape (or a digit) on it,
held steady, or a phone/monitor showing a big white shape on black.  Do NOT move it between the two pictures.
  1. Put SW15 DOWN, press btnU.      2. Put SW15 UP, press btnU.
The picture with the brightness byte shows the target clearly (large spread, strong edges); the colour byte looks nearly flat."""
import sys
import numpy as np
import serial
from PIL import Image
from collect_digits import grab, W, H

def metrics(img):
    f = img.astype(np.float64)
    lo, hi = np.percentile(f, [1, 99])
    edges = float(np.abs(np.diff(f, axis=1)).mean() + np.abs(np.diff(f, axis=0)).mean())
    return dict(std=float(f.std()), span=float(hi - lo), lo=float(lo), hi=float(hi), mean=float(f.mean()), edges=edges)

def verdict(m_down, m_up):
    score_down = m_down["std"] + m_down["span"] / 4 + 4 * m_down["edges"]
    score_up   = m_up["std"]   + m_up["span"] / 4   + 4 * m_up["edges"]
    ratio = max(score_down, score_up) / max(1e-9, min(score_down, score_up))
    if ratio < 1.5:
        return None, ratio
    return ("down" if score_down > score_up else "up"), ratio

def main():
    ser = serial.Serial(sys.argv[1], 115200, timeout=0.2)
    res = {}
    for name in ("DOWN", "UP"):
        input(f"Put SW15 {name}. Keep the target still. Press Enter here, then press btnU on the board: ")
        img = grab(ser)
        if img is None: sys.exit("no picture received")
        Image.fromarray(img).resize((W * 4, H * 4), Image.NEAREST).save(f"byteorder_sw15_{name.lower()}.png")
        res[name.lower()] = metrics(img)
        m = res[name.lower()]
        print(f"  SW15 {name}: typical range {m['lo']:.0f} to {m['hi']:.0f}, spread {m['std']:.1f}, average {m['mean']:.0f}, edge strength {m['edges']:.1f}")
    best, ratio = verdict(res["down"], res["up"])
    if best is None:
        print(f"\nInconclusive (the two pictures look similar, ratio {ratio:.1f}). Use a target with stronger contrast and try again.")
    else:
        print(f"\nSW15 {best.upper()} shows much more structure (ratio {ratio:.1f}): that position gives the BRIGHTNESS byte. Keep SW15 {best.upper()} from now on.")
    print("Look at byteorder_sw15_down.png and byteorder_sw15_up.png to confirm with your eyes.")

if __name__ == "__main__":
    main()
