# Simulation tests

You can run these tests on a computer with the free **Icarus Verilog** simulator
(`iverilog`), or with the simulator inside Vivado.

| Test | What it checks |
|---|---|
| `tb_tone.v` | Sends a pure tone into a fake microphone and prints the 16 band values. The band nearest to the tone should be the highest (305 Hz → band 3, 1068 Hz → band 8, 4700 Hz → band 14). |
| `check_network.py` + `tb_network.v` | Sends random inputs to the neural network and compares every answer with the same integer math in Python. |
| `tb_screen.v` | Draws one full VGA frame and saves it as `screen.ppm` (an image file). |

Run them from the `hdl/mem` folder, so the `.mem` files are found:

```
cd hdl/mem
iverilog -g2005 -I. -o tone.vvp ../../sim/tb_tone.v ../*.v
vvp tone.vvp +F=1068

iverilog -g2005 -o screen.vvp ../../sim/tb_screen.v ../screen.v
vvp screen.vvp
```

The tone test simulates 100 ms of audio at 100 MHz, so it takes several minutes per tone.

The network test needs Python with numpy and runs from any folder:

```
python sim/check_network.py --vectors 1000
```
