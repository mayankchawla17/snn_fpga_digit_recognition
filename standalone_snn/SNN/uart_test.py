"""Send MNIST test images to the board and compare the 11 returned bytes with the golden model.
Usage:  python python/uart_test.py COM5 [num_images]        (find the port in Windows Device Manager)
Needs:  pip install pyserial numpy"""
import sys, numpy as np, serial

port = sys.argv[1]; n = int(sys.argv[2]) if len(sys.argv) > 2 else 50
d = np.load("weights/test_set.npz")
X, y, gp, gc = d["X"], d["y"], d["golden_pred"], d["golden_counts"]
ser = serial.Serial(port, 115200, timeout=3)
ok_label = ok_pred = ok_counts = got = 0
for k in range(n):
    ser.reset_input_buffer()
    ser.write(X[k].astype(np.uint8).tobytes())          # 784 raw pixel bytes
    r = ser.read(11)                                     # [digit, count0 .. count9]
    if len(r) != 11: print(f"img {k}: timeout ({len(r)} bytes)"); continue
    got += 1; pred, counts = r[0], list(r[1:])
    ok_label += (pred == y[k]); ok_pred += (pred == gp[k]); ok_counts += (counts == gc[k].tolist())
    print(f"img {k:4d} label {y[k]}  FPGA {pred}  golden {gp[k]}  counts {'same' if counts == gc[k].tolist() else 'DIFFERENT'}")
print(f"\nreplies received         : {got}/{n}")
print(f"FPGA vs true label       : {ok_label}/{got}")
print(f"FPGA vs golden digit     : {ok_pred}/{got}")
print(f"FPGA vs golden 10 counts : {ok_counts}/{got}   (must equal {got}/{got})")
