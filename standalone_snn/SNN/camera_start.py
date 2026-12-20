"""Fresh start for the camera: one simple, guided test that does NOT depend on focus, a target, or a digit.
Idea: the BRIGHTNESS byte changes a lot with the amount of light (finger over the lens = dark, plain bright wall = bright).
The COLOUR byte hardly changes. So we take pictures covered / uncovered with SW15 DOWN and again with SW15 UP, and compare.
Usage:  python camera_start.py            (finds the board's serial port by itself)
        python camera_start.py COM7       (or give the port yourself)
Needs:  pip install pyserial pillow numpy
The board must be programmed with the cam_bringup design (nothing in Vivado changes)."""
import sys, time, json
import numpy as np
import serial
import serial.tools.list_ports
from PIL import Image

W, H = 160, 120
HDR = b"\xAA\x55\xAA\x55"

def find_port():
    cands = []
    for p in serial.tools.list_ports.comports():
        text = f"{p.description} {p.hwid}".lower()
        if "bluetooth" in text or "bthenum" in text: continue
        if "vid:pid=0403" in text or "usb serial" in text: cands.append(p.device)
    if len(cands) == 1: return cands[0]
    if not cands: sys.exit("No USB serial port found. Plug in the board, program it, then run again (or type the port: python camera_start.py COM7).")
    print("Several possible ports:", cands); return input("type the one to use: ").strip()

def grab(ser, wait_s=60):
    ser.reset_input_buffer()
    buf = bytearray(); t0 = time.time()
    while HDR not in buf:
        buf += ser.read(256)
        if len(buf) > 4096: buf = buf[-8:]
        if time.time() - t0 > wait_s: return None
    data = bytes(buf[buf.index(HDR) + 4:]); t0 = time.time()
    while len(data) < W * H:
        data += ser.read(W * H - len(data))
        if time.time() - t0 > 10: return None
    return np.frombuffer(data[:W * H], dtype=np.uint8).reshape(H, W)

STEPS = [("COVER",  "COVER the lens completely (finger or black cloth)."),
         ("BRIGHT", "UNCOVER it and point at a BRIGHT plain surface (white paper or wall, lit). Distance does not matter."),
         ("HAND",   "Keep pointing at the same surface and hold your HAND about 10 cm in front of the lens.")]

def main():
    port = sys.argv[1] if len(sys.argv) > 1 else find_port()
    print("using port", port)
    ser = serial.Serial(port, 115200, timeout=0.2)
    results = {}
    for pos in ("DOWN", "UP"):
        print(f"\n===== SW15 {pos} =====")
        input(f"Put switch SW15 {pos}. Press Enter when done: ")
        results[pos] = {}
        for key, text in STEPS:
            input(f"\n{text}\nPress Enter, WAIT 3 seconds (auto-exposure), then press btnU on the board: ")
            img = grab(ser)
            if img is None: sys.exit("no picture received: is the board programmed? port right?")
            Image.fromarray(img).resize((W * 4, H * 4), Image.NEAREST).save(f"cs_{pos.lower()}_{key.lower()}.png")
            lo, hi = np.percentile(img, [1, 99])
            results[pos][key] = dict(mean=float(img.mean()), std=float(img.std()), lo=float(lo), hi=float(hi))
            print(f"   {key:6s}: average {img.mean():5.1f}, typical range {lo:.0f}..{hi:.0f}, spread {img.std():.1f}")
    print("\n================ RESULT ================")
    print(f"{'SW15':5s} {'covered':>8s} {'bright':>8s} {'change':>8s}   {'hand-in-front change':>20s}")
    best, best_swing = None, 0
    for pos in ("DOWN", "UP"):
        r = results[pos]; swing = r["BRIGHT"]["mean"] - r["COVER"]["mean"]; hand = abs(r["HAND"]["mean"] - r["BRIGHT"]["mean"])
        print(f"{pos:5s} {r['COVER']['mean']:8.1f} {r['BRIGHT']['mean']:8.1f} {swing:8.1f}   {hand:20.1f}")
        if abs(swing) > abs(best_swing): best, best_swing = pos, swing
    if best is not None and abs(best_swing) >= 30:
        other = "UP" if best == "DOWN" else "DOWN"
        print(f"\nSW15 {best} follows the light (average changed by {abs(best_swing):.0f} levels): that is the BRIGHTNESS byte.")
        print(f"SW15 {other} hardly reacts to light: that is the colour byte. Use SW15 {best} from now on.")
    else:
        print("\nNEITHER position follows the light. Possible causes:")
        print("  - the lens was not really covered / the surface was not brighter than the covered picture")
        print("  - the camera has no image data in the format we assumed (a setting problem)")
        print("  - the picture memory is not getting the brightness bytes at all")
        print("Send me this printout and the six cs_*.png pictures.")
    json.dump(results, open("camera_start_results.json", "w"), indent=1)
    print("\nsaved camera_start_results.json and cs_*.png (open them and look).")

if __name__ == "__main__":
    main()
