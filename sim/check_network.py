"""
Compares neural_network.v with the same integer math in Python.

Needs numpy and Icarus Verilog (iverilog). Run from any folder:
    python sim/check_network.py --vectors 1000
"""
import argparse
import os
import re
import shutil
import subprocess
import tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
HDL = os.path.join(HERE, "..", "hdl")
MEM = os.path.join(HDL, "mem")
INPUTS, HIDDEN, CLASSES = 32, 64, 6

parser = argparse.ArgumentParser()
parser.add_argument("--vectors", type=int, default=1000, help="random input vectors (up to 4096)")
parser.add_argument("--seed", type=int, default=1)
args = parser.parse_args()


def read_mem(name, bits):
    """Two's complement hex file -> integers."""
    values = np.array([int(line, 16) for line in open(os.path.join(MEM, name)).read().split()], dtype=np.int64)
    return np.where(values >= 2 ** (bits - 1), values - 2 ** bits, values)


w1 = read_mem("layer1_weights.mem", 8).reshape(HIDDEN, INPUTS)
b1 = read_mem("layer1_biases.mem", 32)
w2 = read_mem("layer2_weights.mem", 8).reshape(CLASSES, HIDDEN)
b2 = read_mem("layer2_biases.mem", 32)
shift = int(re.search(r"HIDDEN_SHIFT = (\d+)", open(os.path.join(MEM, "network_params.vh")).read()).group(1))

# Smooth random spectra: closer to real band energies than independent noise
rng = np.random.default_rng(args.seed)
steps = rng.normal(0, 40, (args.vectors, INPUTS)).cumsum(axis=1) + rng.integers(0, 256, (args.vectors, 1))
x = np.clip(steps, 0, 255).astype(np.int64)

sums = (x - 128) @ w1.T + b1
hidden = np.where(sums < 0, 0, np.minimum(sums >> shift, 127))
expected = np.argmax(hidden @ w2.T + b2, axis=1)

with tempfile.TemporaryDirectory() as work:
    for name in os.listdir(MEM):
        shutil.copy(os.path.join(MEM, name), work)
    with open(os.path.join(work, "network_inputs.hex"), "w") as f:
        for row in x:
            f.write("".join(f"{v:02x}" for v in row[::-1]) + "\n")      # input 0 = lowest byte
    subprocess.run(["iverilog", "-g2005", "-I.", "-o", "network.vvp",
                    os.path.join(HERE, "tb_network.v"), os.path.join(HDL, "neural_network.v")], cwd=work, check=True)
    subprocess.run(["vvp", "network.vvp", f"+N={args.vectors}"], cwd=work, check=True, stdout=subprocess.DEVNULL)
    got = np.loadtxt(os.path.join(work, "network_answers.txt"), dtype=int)

wrong = int((got != expected).sum())
print("answers per class:", np.bincount(expected, minlength=CLASSES).tolist())
print(f"{args.vectors - wrong} of {args.vectors} answers match")
raise SystemExit(1 if wrong else 0)
