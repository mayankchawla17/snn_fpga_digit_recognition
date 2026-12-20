"""Grab one camera picture from the Basys 3 and show it.
Usage:  python grab_frame.py COM6 [output.png]       (use YOUR board's port: python -m serial.tools.list_ports -v)
Point the camera at something, run this, then press btnU (the UP button) on the board.
Needs:  pip install pyserial pillow numpy"""
import sys, time
import numpy as np
import serial
from PIL import Image

W, H = 160, 120
port = sys.argv[1]
out = sys.argv[2] if len(sys.argv) > 2 else time.strftime("frame_%Y%m%d_%H%M%S.png")
ser = serial.Serial(port, 115200, timeout=0.2)
ser.reset_input_buffer()
print("Press btnU on the board now (waiting up to 60 s) ...")

HDR = b"\xAA\x55\xAA\x55"
buf = bytearray(); t0 = time.time()
while HDR not in buf:
    buf += ser.read(256)
    if len(buf) > 4096: buf = buf[-8:]                       # drop old junk, keep the tail
    if time.time() - t0 > 60:
        sys.exit("No picture header received. Is the board programmed? Does SW=100 show 000F (camera signals seen)?")
data = bytes(buf[buf.index(HDR) + 4:])
t0 = time.time()
while len(data) < W * H:
    data += ser.read(W * H - len(data))
    if time.time() - t0 > 10: sys.exit(f"Picture incomplete: {len(data)} of {W * H} bytes")
img = np.frombuffer(data[:W * H], dtype=np.uint8).reshape(H, W)
lo, hi = np.percentile(img, [1, 99])
print(f"got {W}x{H}: darkest {img.min()}, brightest {img.max()}, average {img.mean():.1f}")
print(f"   typical range (1% to 99% of pixels): {lo:.0f} to {hi:.0f}, spread (std) {img.std():.1f}   <- more reliable than darkest/brightest")
im = Image.fromarray(img).resize((W * 4, H * 4), Image.NEAREST)
im.save(out); print("saved", out)
try: im.show()
except Exception: pass
