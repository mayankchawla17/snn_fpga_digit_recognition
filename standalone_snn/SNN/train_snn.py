"""Live viewer for the Basys 3 + OV7670 preview. Display only: all the logic is in the FPGA.

Install once:   pip install pyserial numpy opencv-python
Run:            python viewer.py COM3          (Windows; look up the port in Device Manager)
                python viewer.py /dev/ttyUSB1  (Linux)
Press Esc in the video window to quit.

Stream format from the FPGA: byte 0xFF, then 160*120 grayscale bytes (values 1..254), row by row.
"""
import sys
import time
import numpy as np
import serial
import cv2

PORT = sys.argv[1] if len(sys.argv) > 1 else "COM3"
BAUD = 2_000_000
W, H = 160, 120
SCALE = 4

ser = serial.Serial(PORT, BAUD, timeout=1)
ser.reset_input_buffer()

frames = 0
stretch = False                       # press 'a' in the window to toggle contrast stretch
t0 = time.time()
while True:
    b = ser.read(1)
    if not b:
        continue
    if b[0] == 0xFD:                  # packet 2: the 28x28 picture the SNN sees
        d = ser.read(28 * 28)
        if len(d) == 28 * 28:
            snn = np.frombuffer(d, dtype=np.uint8).reshape(28, 28)
            cv2.imshow("What the SNN sees (28x28)",
                       cv2.resize(snn, (280, 280), interpolation=cv2.INTER_NEAREST))
        continue
    if b[0] != 0xFF:
        continue                      # wait for the frame-start marker
    data = ser.read(W * H)
    if len(data) != W * H:
        continue                      # incomplete frame, resync on the next marker
    img = np.frombuffer(data, dtype=np.uint8).reshape(H, W)
    show = img
    if stretch:
        lo, hi = int(img.min()), int(img.max())
        if hi > lo:
            show = ((img.astype(np.float32) - lo) * (255.0 / (hi - lo))).astype(np.uint8)
    cv2.imshow("Basys 3 + OV7670 live", cv2.resize(show, (W * SCALE, H * SCALE),
                                                   interpolation=cv2.INTER_NEAREST))
    frames += 1
    if frames % 30 == 0:
        print(f"{frames / (time.time() - t0):.1f} fps | min {img.min()} max {img.max()} "
              f"mean {img.mean():.1f}")
    key = cv2.waitKey(1)
    if key == 27:
        break
    if key == ord('a'):
        stretch = not stretch

ser.close()
cv2.destroyAllWindows()