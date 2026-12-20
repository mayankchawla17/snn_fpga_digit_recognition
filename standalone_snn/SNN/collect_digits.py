"""Collect labelled camera pictures of digits from the Basys 3 (for checking, and later for retraining).
Usage:  python collect_digits.py COM6        (use YOUR board's port, not the Bluetooth ones)
For every picture: type the digit you are showing to the camera (0-9) and press Enter, then press btnU on the board.
Type q to stop.  Saves, in the folder camera_data:
    <digit>_<n>.png          the exact 160x120 grey picture (this is the one used for checking)
    preview_<digit>_<n>.png  the same picture 4x bigger with the 112x112 "digit box" drawn in red
Needs: pip install pyserial pillow numpy"""
import os, sys, time
import numpy as np
import serial
from PIL import Image, ImageDraw

W, H = 160, 120
BOX, R0, C0 = 112, 4, 24                  # the centre square that will be cut out later: rows 4..115, columns 24..135
HDR = b"\xAA\x55\xAA\x55"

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

def save(img, label, folder="camera_data"):
    os.makedirs(folder, exist_ok=True)
    n = 1
    while os.path.exists(f"{folder}/{label}_{n}.png"): n += 1
    Image.fromarray(img).save(f"{folder}/{label}_{n}.png")
    big = Image.fromarray(img).resize((W * 4, H * 4), Image.NEAREST).convert("RGB")
    ImageDraw.Draw(big).rectangle([C0 * 4, R0 * 4, (C0 + BOX) * 4 - 1, (R0 + BOX) * 4 - 1], outline=(255, 0, 0), width=2)
    big.save(f"{folder}/preview_{label}_{n}.png")
    return f"{folder}/{label}_{n}.png", big

def main():
    ser = serial.Serial(sys.argv[1], 115200, timeout=0.2)
    print("Put the digit inside the red box of the previews. Type the digit (0-9) + Enter, or q to quit.")
    while True:
        label = input("digit shown to the camera: ").strip()
        if label.lower() == "q": break
        if label not in list("0123456789"): print("type a single digit 0-9, or q"); continue
        print("  press btnU on the board ...")
        img = grab(ser)
        if img is None: print("  no picture received (is the board programmed? SW=100 should show 000F)"); continue
        path, big = save(img, label)
        print(f"  saved {path}   typical range {np.percentile(img, 1):.0f} to {np.percentile(img, 99):.0f}, spread (std) {img.std():.1f}")
        try: big.show()
        except Exception: pass

if __name__ == "__main__":
    main()
