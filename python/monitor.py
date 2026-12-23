"""
monitor.py - Shows and saves the sounds the board detects (NORMAL MODE, SW0 down).

Each time the board detects a new sound, it sends one character over USB:
'0'..'5' (the class number). This script prints it with the date and time
and adds a line to history.csv.

Usage:  python monitor.py --port COM5
"""
import argparse
import csv
import os
import time

import serial                      # pip install pyserial

NAMES = ["All quiet", "Doorbell", "ALARM", "Baby crying", "Knocking", "Someone talking"]

parser = argparse.ArgumentParser()
parser.add_argument("--port", required=True, help="serial port of the board (e.g. COM5)")
parser.add_argument("--file", default="history.csv", help="where to save the history")
args = parser.parse_args()

port = serial.Serial(args.port, 115200, timeout=1)
is_new_file = not os.path.exists(args.file)
print("Listening... (press Ctrl+C to stop)")

with open(args.file, "a", newline="") as f:
    writer = csv.writer(f)
    if is_new_file:
        writer.writerow(["date_time", "class", "sound"])
    while True:
        received = port.read(1)
        if received and b"0" <= received <= b"5":
            class_number = received[0] - ord("0")
            now = time.strftime("%Y-%m-%d %H:%M:%S")
            print(f"{now}  ->  {NAMES[class_number]}")
            writer.writerow([now, class_number, NAMES[class_number]])
            f.flush()
