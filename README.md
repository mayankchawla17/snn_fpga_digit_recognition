# Handwritten digit recognition on an FPGA: spiking neural network + live camera

A spiking neural network (SNN) trained on MNIST in Python, implemented in pure Verilog on a **Digilent Basys 3** (Artix-7 `xc7a35t`),
and fed live by an **OV7670 camera** module. Everything in the recognition path is hardware: no soft CPU and no HLS.
The PC is optional and is only used as a live preview viewer.

```
OV7670 --> capture --> 28x28 picture prep --> snn_bridge --> SNN core (784-64-10, LIF) --> 7-segment display
                \--> UART preview (160x120 + the 28x28 the SNN sees) --> viewer.py on the PC
```

## Repository layout

| Folder | What is in it |
|---|---|
| `standalone_snn/SNN/` | The spiking neural network on its own: training (`train_snn.py`), weight export (`quantize_export.py`), the Verilog core (`rtl/`), weights (`weights/`) and UART test scripts |
| `camera_only/` | The OV7670 camera on its own: SCCB setup, capture, live preview over UART (Verilog in `camera_ov/camera_ov.srcs/sources_1/new/`), and the PC viewer `PART2/viewer.py` |
| `integrated/` | Camera + SNN combined. Self-contained: everything needed to build `top_snn_cam` is in `integrated/rtl/` |

## The network

- 784 inputs, 64 hidden LIF neurons, 10 outputs. Weights are 8-bit integers.
- Pixels are turned into spikes by rate coding with an 8-bit LFSR (`lfsr <= pixel` gives a spike).
- 25 time steps per image. One shared adder, with no multipliers.
- Parameters (see `integrated/rtl/params.vh`): `T_STEPS=25, LEAK_K=3, THR1=366, THR2=365, VW=24`.

## Camera to SNN picture

The OV7670 sends YUV422 at QVGA. The camera path runs in hardware:

1. Crop the centre 224x224, then take the darkest pixel of every 8x8 block, giving 28x28.
2. Invert the picture (white page becomes black, dark pen becomes white) and stretch the contrast.
3. Sharpen the edges with a levels curve.
4. Find the box around the digit and scale its longer side to 20 pixels, centred in 28x28 (the way MNIST digits are made).
5. Write the picture to the SNN's image RAM and start the core.
6. The 7-segment display shows the answer after a vote over several frames.

## Build (Vivado 2020.2)

1. Create a project for `xc7a35tcpg236-1`.
2. Add everything in `integrated/rtl/` as design sources, and `integrated/camera.xdc` as the **only** constraints file.
   (Or run `source create_project.tcl` from the `integrated/` folder in the Vivado Tcl console.)
3. Set `top_snn_cam` as the top module. Run synthesis, implementation, and generate the bitstream.
4. Program the board.

## Wiring (OV7670 to the Basys 3 Pmods)

| Pmod | Pin | Camera |
|---|---|---|
| JB1 | A14 | PCLK |
| JB2 | A16 | VSYNC |
| JB3 | B15 | HREF |
| JB4 | B16 | XCLK |
| JB7 | A15 | SCL (SIOC) |
| JB8 | A17 | SDA (SIOD) |
| JB9 | C15 | RESET |
| JB10 | C16 | PWDN |
| JC1..JC4 | K17 M18 N17 P18 | D0..D3 |
| JC7..JC10 | L17 M19 P17 R18 | D4..D7 |

Camera 3V3 goes to pin 6 and GND to pin 5 (or 11) of a Pmod. Use 3.3 V only.

## Using it

- Use dark ink on white paper. Hold the digit about 15 to 25 cm from the lens, with the **whole digit inside the frame** and clear margins.
- Keep all switches down. Hold the digit still for about a second.
- Optional preview on the PC (2 Mbaud): `pip install pyserial numpy opencv-python`, then `python camera_only/PART2/viewer.py COM3`.
  The second window, "What the SNN sees", shows the exact 28x28 picture that goes into the network.
- LEDs: [3:0] digit, [4] camera ID ok, [5] camera configured, [6] raw VSYNC, [7] digit valid, [8] copying a picture, [15] SNN busy.

## Limitations

- The camera picture is only 28x28 after cropping, so live recognition is less accurate than on clean MNIST test images.
  Accuracy depends on lighting, pen thickness and how clean the page is.
- Not simulated with a Verilog simulator in this repository; hardware-tested on a Basys 3.

## Licence

Add the licence of your choice (for example MIT) here.
