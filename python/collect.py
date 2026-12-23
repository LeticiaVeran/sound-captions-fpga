"""
collect.py - Records sound examples through the board (COLLECT MODE, SW0 up).

In collect mode the FPGA sends, every ~33 ms, a packet of 18 bytes:
    0xAA 0x55  band0 band1 ... band15
This script reads those packets and saves them in a CSV file with the name of
the sound (the "label"), so you can train the network with real recordings.

Examples:
    python collect.py --port COM5 --label doorbell --seconds 30
    python collect.py --port /dev/ttyUSB1 --label background --seconds 60

Labels: background, doorbell, alarm, baby, knock, voice
Tip: record each sound in different sessions, places and distances.
"""
import argparse
import csv
import os
import sys
import time

import numpy as np
import serial                      # pip install pyserial

import fpga_emulator as emu

LABELS = ["background", "doorbell", "alarm", "baby", "knock", "voice"]

parser = argparse.ArgumentParser()
parser.add_argument("--port", required=True, help="serial port of the board (e.g. COM5 or /dev/ttyUSB1)")
parser.add_argument("--label", required=True, choices=LABELS, help="which sound you are recording")
parser.add_argument("--seconds", type=float, default=30, help="how long to record")
parser.add_argument("--folder", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "recordings"))
args = parser.parse_args()

os.makedirs(args.folder, exist_ok=True)
csv_path = os.path.join(args.folder, f"{args.label}.csv")
is_new_file = not os.path.exists(csv_path)

port = serial.Serial(args.port, 115200, timeout=1)
port.reset_input_buffer()
print(f"Recording '{args.label}' for {args.seconds:.0f} s ... make the sound now!")

windows = []                      # list of 16-value band lists
buffer = bytearray()
start_time = time.time()

while time.time() - start_time < args.seconds:
    buffer += port.read(port.in_waiting or 1)
    # look for complete packets: 0xAA 0x55 + 16 bytes
    while len(buffer) >= 18:
        start = buffer.find(b"\xAA\x55")
        if start < 0:                         # no marker: keep only the last byte
            buffer = buffer[-1:]
            break
        if len(buffer) - start < 18:          # packet not complete yet
            buffer = buffer[start:]
            break
        bands = list(buffer[start + 2:start + 18])
        buffer = buffer[start + 18:]
        windows.append(bands)
        if len(windows) % 15 == 0:            # small live spectrum in the terminal
            bars = "".join(" .:-=+*#%@"[min(9, v // 26)] for v in bands)
            left = args.seconds - (time.time() - start_time)
            sys.stdout.write(f"\r{len(windows):5d} windows  |{bars}|  {left:4.0f} s left")
            sys.stdout.flush()

# add the 16 moving averages, computed exactly like the hardware
session = time.strftime("%Y%m%d-%H%M%S")
with open(csv_path, "a", newline="") as f:
    writer = csv.writer(f)
    if is_new_file:
        writer.writerow([f"f{i}" for i in range(16)] + [f"m{i}" for i in range(16)] + ["label", "session"])
    if windows:
        for row in emu.network_inputs(np.array(windows, dtype=np.int64)).tolist():
            writer.writerow(row + [args.label, session])

print(f"\nDone: {len(windows)} windows saved in {csv_path}")
