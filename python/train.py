"""
train.py - Trains the neural network and writes the weights for the FPGA.

NOTE: the network ALREADY COMES TRAINED (weights in hdl/mem/). Run this only
if you want to improve it with recordings made through your own board
(collect.py -> folder recordings/).

What it does, step by step:
  1. Loads the public dataset (dataset/public_dataset.csv.gz) and, if they
     exist, your own recordings (recordings/*.csv).
  2. Trains a small neural network: 32 inputs -> 64 hidden -> 6 classes.
  3. Converts the weights to small whole numbers (8 bits). This is called
     "quantization": the FPGA only does integer math.
  4. Runs the network with EXACTLY the same integer math as neural_network.v
     and shows the results on sounds the network never saw during training.
  5. Writes hdl/mem/*.mem and hdl/mem/network_params.vh.
     After that, just click "Generate Bitstream" again in Vivado.

Usage:
    python train.py                       (public dataset + your recordings)
    python train.py --no-public-dataset   (only your recordings)
Needs:  pip install numpy pandas scikit-learn
"""
import argparse
import glob
import os

import numpy as np
import pandas as pd
from sklearn.metrics import confusion_matrix
from sklearn.neural_network import MLPClassifier

LABELS = ["background", "doorbell", "alarm", "baby", "knock", "voice"]   # class 0..5
NUM_INPUTS, NUM_HIDDEN, NUM_CLASSES = 32, 64, 6
HERE = os.path.dirname(os.path.abspath(__file__))
MEM_FOLDER = os.path.join(HERE, "..", "hdl", "mem")
COLUMNS = [f"f{i}" for i in range(16)] + [f"m{i}" for i in range(16)]   # 16 bands + 16 averages

parser = argparse.ArgumentParser()
parser.add_argument("--recordings", default=os.path.join(HERE, "recordings"))
parser.add_argument("--dataset", default=os.path.join(HERE, "dataset", "public_dataset.csv.gz"))
parser.add_argument("--no-public-dataset", action="store_true")
parser.add_argument("--max-per-class", type=int, default=20000, help="limit of training windows per class")
parser.add_argument("--seed", type=int, default=1)
parser.add_argument("--caution", type=float, default=2.55,
                    help="pushes the network toward 'all quiet' to avoid false alarms (0 = off)")
args = parser.parse_args()
rng = np.random.default_rng(args.seed)

# =============================================================================
# 1. LOAD THE DATA
# =============================================================================
parts = []
if not args.no_public_dataset and os.path.exists(args.dataset):
    parts.append(pd.read_csv(args.dataset))
    print("Public dataset loaded:", len(parts[-1]), "windows")

own_files = glob.glob(os.path.join(args.recordings, "*.csv"))
if own_files:
    own = pd.concat([pd.read_csv(f) for f in own_files], ignore_index=True)
    # Remove silent windows from event sounds (e.g. the pause between two knocks)
    if (own.label == "background").any():
        bands = [f"f{i}" for i in range(16)]
        quiet_level = own.loc[own.label == "background", bands].values.mean()
        own = own[(own.label == "background") | (own[bands].values.mean(axis=1) > quiet_level + 6)]
    own["group"] = own["session"].astype(str)
    sessions = own["group"].unique()
    own["is_test"] = own["group"].isin(sessions[3::4]).astype(int)   # 1 of every 4 sessions is for testing
    parts.append(own[COLUMNS + ["label", "group", "is_test"]])
    print("Your recordings:", len(own), "windows")

if not parts:
    raise SystemExit("No data found: missing dataset/public_dataset.csv.gz and the recordings/ folder.")

data = pd.concat(parts, ignore_index=True)
X = data[COLUMNS].values.astype(np.int32)
y = data["label"].map({name: i for i, name in enumerate(LABELS)}).values
is_test = data["is_test"].values.astype(bool)     # test = audio/people never used for training
classes_present = sorted(set(y.tolist()))

# Balanced training set: at most N windows per class
chosen = []
for c in classes_present:
    candidates = np.where((y == c) & ~is_test)[0]
    chosen.append(rng.choice(candidates, min(len(candidates), args.max_per_class), replace=False))
chosen = np.concatenate(chosen)
X_train, y_train = X[chosen], y[chosen]
X_test, y_test = X[is_test], y[is_test]
print("Training windows per class:", {LABELS[c]: int((y_train == c).sum()) for c in classes_present})

# "Data augmentation": make copies a bit louder and a bit quieter.
# Because the values are logarithms, louder = just add a constant.
copies = [np.clip(X_train + shift, 0, 255) for shift in (-6, 0, 6)]
X_train_aug = np.vstack(copies)
y_train_aug = np.tile(y_train, len(copies))

# =============================================================================
# 2. TRAIN (normal decimal math, on the computer)
# =============================================================================
def to_network_scale(values):
    """0..255 -> about -1..+1 (same centering as the FPGA: value - 128)."""
    return (values.astype(np.float64) - 128.0) / 128.0

model = MLPClassifier(hidden_layer_sizes=(NUM_HIDDEN,), activation="relu", alpha=1e-4,
                      max_iter=200, early_stopping=True, n_iter_no_change=8, random_state=args.seed)
model.fit(to_network_scale(X_train_aug), y_train_aug)

def accuracy_per_class(predicted):
    result = {LABELS[c]: (predicted[y_test == c] == c).mean() * 100
              for c in classes_present if (y_test == c).any()}
    return np.mean(list(result.values())), result

print(f"Average accuracy per class (decimal model): {accuracy_per_class(model.predict(to_network_scale(X_test)))[0]:.1f}%")

# =============================================================================
# 3. QUANTIZATION: turn the decimal weights into 8-bit whole numbers
# =============================================================================
w1_float, w2_float = model.coefs_          # shapes: (32, 64) and (64, classes present)
b1_float, b2_float = model.intercepts_

# Rebuild the output layer with all 6 classes (a class with no data never wins)
w2_full = np.zeros((NUM_HIDDEN, NUM_CLASSES))
b2_full = np.full(NUM_CLASSES, -1e3)
if w2_float.shape[1] == 1:
    raise SystemExit("Please record at least 3 different sounds.")
for column, c in enumerate(model.classes_):
    w2_full[:, c] = w2_float[:, column]
    b2_full[c] = b2_float[column]

# Layer 1: scale so the biggest weight becomes 127
scale1 = 127.0 / np.abs(w1_float).max()
w1_int = np.round(w1_float * scale1).astype(np.int64)
b1_int = np.round(b1_float * scale1 * 128).astype(np.int64)

def hidden_sums(X_int):
    """Hidden layer sums, exactly like neural_network.v (before ReLU and shift)."""
    centered = X_int.astype(np.int64) - 128
    return centered @ w1_int + b1_int

# Choose HIDDEN_SHIFT so the hidden values fit in 0..127
sums = hidden_sums(X_train)
biggest = max(1.0, np.percentile(sums[sums > 0], 99.9) if (sums > 0).any() else 1.0)
HIDDEN_SHIFT = int(max(0, np.ceil(np.log2(biggest / 127.0))))
hidden_scale = scale1 * 128 / (2 ** HIDDEN_SHIFT)

# Layer 2
scale2 = 127.0 / np.abs(w2_full).max()
w2_int = np.round(w2_full * scale2).astype(np.int64)
b2_int = np.clip(np.round(b2_full * scale2 * hidden_scale).astype(np.int64), -(2**30), 2**30)

def hidden_values(X_int):
    s = hidden_sums(X_int)
    return np.where(s < 0, 0, np.minimum(s >> HIDDEN_SHIFT, 127))   # ReLU + shift + limit

# "Caution": add a bonus to the score of class 0 (all quiet).
# The network then only announces a sound when it is clearly sure.
# The default value was tuned for about 2 false alarms every 10 minutes.
sample_scores = hidden_values(X_train[:20000]) @ w2_int + b2_int
b2_int[0] += int(args.caution * np.abs(sample_scores).mean())

def fpga_predict(X_int):
    """Same integer math as neural_network.v, bit by bit."""
    scores = hidden_values(X_int) @ w2_int + b2_int
    return np.argmax(scores, axis=1)

# =============================================================================
# 4. RESULTS on sounds the network never saw
# =============================================================================
predicted = fpga_predict(X_test)
average, per_class = accuracy_per_class(predicted)
print(f"Average accuracy per class (FPGA integer math): {average:.1f}%  (HIDDEN_SHIFT = {HIDDEN_SHIFT})")
print("Accuracy per class (per 33 ms window):", {k: f"{v:.0f}%" for k, v in per_class.items()})

def voting(predictions, votes_needed=8, window=16):
    """Same voting as top.v: returns the list of sounds that would be announced."""
    last, events = [], []
    for p in predictions:
        last = (last + [p])[-window:]
        if p != 0 and last.count(p) >= votes_needed and (not events or events[-1] != p):
            events.append(p)
    return events

groups = data["group"].values[is_test]
hits, totals, false_alarms, minutes = {}, {}, 0, 0.0
for g in np.unique(groups):
    mask = groups == g
    true_class = int(np.bincount(y_test[mask]).argmax())
    events = voting(predicted[mask].tolist())
    if true_class == 0:
        false_alarms += len(events)
        minutes += mask.sum() * 512 / 15625 / 60
    else:
        totals[true_class] = totals.get(true_class, 0) + 1
        hits[true_class] = hits.get(true_class, 0) + int(len(events) > 0 and max(set(events), key=events.count) == true_class)

print("\nDetection per EVENT (whole audio clip, with the 8-of-16 voting):")
for c in sorted(totals):
    print(f"  {LABELS[c]:10s} {hits[c]}/{totals[c]} = {hits[c] / totals[c] * 100:.0f}%")
print(f"  false alarms in background noise: {false_alarms} in {minutes:.1f} min "
      f"= {false_alarms / max(minutes, 1e-9) * 10:.1f} every 10 minutes")

assert np.abs(hidden_sums(X)).max() < 2**31, "the 32-bit sum in the FPGA would overflow"

matrix = confusion_matrix(y_test, predicted, labels=classes_present)
print("\nConfusion matrix (rows = real sound, columns = predicted):")
print("            " + " ".join(f"{LABELS[c][:9]:>10}" for c in classes_present))
for row, c in enumerate(classes_present):
    print(f"{LABELS[c][:10]:>10}  " + " ".join(f"{v:10d}" for v in matrix[row]))

# =============================================================================
# 5. WRITE THE FILES FOR THE FPGA
# =============================================================================
def to_hex(value, bits):
    """Writes a (possibly negative) number as hex, two's complement."""
    return f"{int(value) & ((1 << bits) - 1):0{bits // 4}X}"

os.makedirs(MEM_FOLDER, exist_ok=True)
with open(os.path.join(MEM_FOLDER, "layer1_weights.mem"), "w") as f:   # order: neuron j, input i
    f.write("\n".join(to_hex(w1_int[i, j], 8) for j in range(NUM_HIDDEN) for i in range(NUM_INPUTS)) + "\n")
with open(os.path.join(MEM_FOLDER, "layer1_biases.mem"), "w") as f:
    f.write("\n".join(to_hex(v, 32) for v in b1_int) + "\n")
with open(os.path.join(MEM_FOLDER, "layer2_weights.mem"), "w") as f:   # order: class k, neuron j
    f.write("\n".join(to_hex(w2_int[j, k], 8) for k in range(NUM_CLASSES) for j in range(NUM_HIDDEN)) + "\n")
with open(os.path.join(MEM_FOLDER, "layer2_biases.mem"), "w") as f:
    f.write("\n".join(to_hex(v, 32) for v in b2_int) + "\n")
with open(os.path.join(MEM_FOLDER, "network_params.vh"), "w") as f:
    f.write("// Written by python/train.py together with the weights.\n"
            "// HIDDEN_SHIFT: how many bits the hidden-layer sums are shifted right.\n"
            f"localparam integer HIDDEN_SHIFT = {HIDDEN_SHIFT};\n")
print("\nWeights saved in", os.path.normpath(MEM_FOLDER), "- now generate the bitstream again in Vivado.")
