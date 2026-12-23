"""
build_dataset.py - Builds the training dataset from public audio files.

You only need this to train the network again: the trained weights already come
in hdl/mem/. The dataset is not in the repository because its sources have their
own licenses.

Sources:
  * ESC-50 (Piczak, 2015)  https://github.com/karolpiczak/ESC-50   (CC BY-NC)
        baby       <- crying_baby
        knock      <- door_wood_knock
        alarm      <- clock_alarm, siren
        background <- 20 kinds of home/room noises
  * Free Spoken Digit Dataset  https://github.com/Jakobovski/free-spoken-digit-dataset
        voice      <- real voices of 6 people
  * eSpeak NG (speech synthesizer): Portuguese calls like "Leticia!", "Vem ca!"
  * Made here with math: doorbells (ding-dong, melodies, buzzers) and
    smoke alarms (about 3 kHz beeps, "temporal-3" pattern)

Every audio clip goes through fpga_emulator.py (the same math as the board),
several times, each time with a different volume, echo, room noise and
microphone noise, so the network learns to handle real rooms.

Usage:
    python build_dataset.py --esc50 PATH/ESC-50 --fsdd PATH/free-spoken-digit-dataset
Output: dataset/public_dataset.csv.gz
Needs:  pip install numpy pandas scipy   (and espeak-ng installed for the synthetic voices)
"""
import argparse
import glob
import os
import subprocess
import tempfile

import numpy as np
import pandas as pd
from scipy.io import wavfile

import fpga_emulator as emu

RATE = emu.SAMPLE_RATE
BACKGROUND_CATEGORIES = [
    "rain", "wind", "pouring_water", "toilet_flush", "clock_tick", "footsteps", "mouse_click",
    "keyboard_typing", "washing_machine", "vacuum_cleaner", "brushing_teeth", "drinking_sipping",
    "door_wood_creaks", "can_opening", "water_drops", "crackling_fire", "chirping_birds",
    "crickets", "engine", "train"]
# loudness range (dB SPL) used for each sound type
LOUDNESS = {"background": (35, 68), "doorbell": (62, 88), "alarm": (70, 95), "baby": (62, 88),
            "knock": (62, 88), "voice": (58, 82)}

rng = np.random.default_rng(42)


def read_wav(path):
    """Reads a WAV file, makes it mono, normalizes it and resamples to 15,625 Hz."""
    rate, audio = wavfile.read(path)
    audio = audio.astype(np.float64)
    if audio.ndim > 1:
        audio = audio.mean(axis=1)
    audio /= (np.abs(audio).max() + 1e-9)
    return emu.resample_to_15625(audio, rate)


def add_echo(audio):
    """Simulates a room echo (reverb) with random size."""
    reverb_time = rng.uniform(0.05, 0.5)
    n = int(reverb_time * RATE)
    impulse = rng.normal(0, 1, n) * np.exp(-6.9 * np.arange(n) / n)
    impulse[0] = 1 / rng.uniform(0.15, 0.6)
    out = np.convolve(audio, impulse)[: len(audio) + n // 2]
    return out / (np.abs(out).max() + 1e-9)


# ----------------------------------------------------------------- synthetic sounds
def envelope(n, attack=0.005, decay=0.4):
    """A quick rise then a slow fade, like a bell."""
    t = np.arange(n) / RATE
    return np.minimum(1, t / attack) * np.exp(-t / decay)


def make_doorbell():
    kind = rng.integers(0, 3)
    parts = []
    if kind == 0:                                      # "ding-dong"
        f1 = rng.uniform(500, 1100)
        f2 = f1 * rng.choice([0.8, 0.75, 0.84, 0.67])
        for f in (f1, f2) * rng.integers(1, 3):
            n = int(rng.uniform(0.5, 1.2) * RATE)
            t = np.arange(n) / RATE
            tone = sum(a * np.sin(2 * np.pi * f * m * t) for m, a in ((1, 1), (2.76, .4), (5.4, .2), (2, .25)))
            parts.append(tone * envelope(n, decay=rng.uniform(0.3, 0.9)))
    elif kind == 1:                                    # electronic melody
        for f in rng.uniform(500, 2000, rng.integers(3, 9)):
            n = int(rng.uniform(0.12, 0.3) * RATE)
            t = np.arange(n) / RATE
            tone = np.sin(2 * np.pi * f * t) + 0.3 * np.sign(np.sin(2 * np.pi * f * t))
            parts.append(tone * envelope(n, decay=0.2))
    else:                                              # buzzer
        f = rng.uniform(100, 400)
        n = int(rng.uniform(0.6, 1.6) * RATE)
        t = np.arange(n) / RATE
        parts.append(np.sign(np.sin(2 * np.pi * f * t)) * 0.7 + 0.3 * np.sin(2 * np.pi * 2 * f * t))
    audio = np.concatenate(parts + [np.zeros(int(0.3 * RATE))])
    return audio / np.abs(audio).max()


def make_smoke_alarm():
    f = rng.uniform(2800, 3600)
    beep_length = rng.choice([0.5, 0.1, 0.25])
    parts = []
    for _ in range(rng.integers(2, 5)):
        for _ in range(3):                             # 3 beeps
            n = int(beep_length * RATE)
            t = np.arange(n) / RATE
            parts += [np.sign(np.sin(2 * np.pi * f * t)) * 0.6 + 0.4 * np.sin(2 * np.pi * f * t),
                      np.zeros(int(rng.uniform(0.1, 0.5) * RATE))]
        parts.append(np.zeros(int(rng.uniform(0.3, 1.5) * RATE)))
    audio = np.concatenate(parts)
    return audio / np.abs(audio).max()


PHRASES = ["Letícia!", "Ei!", "Ô, Letícia!", "Mãe!", "Pai!", "Vem cá!", "Alguém em casa?", "Oi, tudo bem?",
           "Licença!", "Abre a porta!", "Ei, você!", "Professora!", "Pode me ajudar?", "Olha aqui!",
           "Bom dia!", "Cadê você?", "Joana!", "Pedro!", "Atenção, por favor!", "Chegou encomenda!"]


def make_synthetic_voice(i):
    voice = ["m1", "m2", "m3", "m4", "m5", "m6", "m7", "f1", "f2", "f3", "f4", "f5"][i % 12]
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
        path = tmp.name
    subprocess.run(["espeak-ng", "-v", f"pt-br+{voice}", "-p", str(rng.integers(25, 85)),
                    "-s", str(rng.integers(120, 200)), "-a", "150", "-w", path, PHRASES[i % len(PHRASES)]],
                   check=True)
    audio = read_wav(path)
    os.remove(path)
    return audio, voice


# ----------------------------------------------------------------- audio -> network inputs
def to_windows(audio, label, noises, copies):
    """Makes 'copies' versions of the clip (volume, echo, noise) and returns
    the 32 network inputs of each useful window."""
    results = []
    for _ in range(copies):
        clip = add_echo(audio) if rng.random() < 0.6 else audio.copy()
        loud_part = clip[np.abs(clip) > 0.05 * np.abs(clip).max()]
        rms = np.sqrt(np.mean(loud_part ** 2)) + 1e-9
        clip = clip / rms * emu.loudness_to_level(rng.uniform(*LOUDNESS[label]))
        if label != "background" and noises and rng.random() < 0.7:   # mix in room noise
            noise = np.resize(noises[rng.integers(len(noises))], len(clip))
            noise = noise / (np.sqrt(np.mean(noise ** 2)) + 1e-9) * emu.loudness_to_level(rng.uniform(30, 58))
            clip = clip + noise
        # 1 s of quiet room first, so the moving average starts "from silence" like in real life
        quiet = rng.normal(0, 1, RATE) * emu.loudness_to_level(rng.uniform(30, 50))
        clip = np.concatenate([quiet, clip])
        bands = emu.band_values(clip, mic_noise=4.5e-5 * rng.uniform(1, 20), rng=rng)
        inputs = emu.network_inputs(bands)[RATE // emu.WINDOW_SIZE:]   # drop the quiet part
        if label != "background" and len(inputs):
            # keep only windows where the sound is really happening (near its loudest point)
            energy = inputs[:, :16].astype(float).mean(axis=1)
            inputs = inputs[energy >= energy.max() - 10]
        results.append(inputs)
    return np.vstack(results) if results else np.zeros((0, 32))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--esc50", required=True, help="folder of the ESC-50 dataset")
    parser.add_argument("--fsdd", required=True, help="folder of the Free Spoken Digit Dataset")
    parser.add_argument("--output", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "dataset"))
    args = parser.parse_args()

    meta = pd.read_csv(os.path.join(args.esc50, "meta", "esc50.csv"))
    load = lambda name: read_wav(os.path.join(args.esc50, "audio", name))
    rows = []

    def add(inputs, label, group, is_test):
        for values in inputs:
            rows.append(list(map(int, values)) + [label, group, int(is_test)])

    noises = [load(r.filename) for r in meta[meta.category.isin(BACKGROUND_CATEGORIES)].itertuples()]

    print("ESC-50 ...")
    mapping = {"crying_baby": "baby", "door_wood_knock": "knock", "clock_alarm": "alarm", "siren": "alarm"}
    for r in meta.itertuples():
        label = mapping.get(r.category, "background" if r.category in BACKGROUND_CATEGORIES else None)
        if label is None:
            continue
        # fold 5 of ESC-50 is kept apart for testing
        add(to_windows(load(r.filename), label, noises, 2 if label == "background" else 6),
            label, f"esc{r.src_file}", r.fold == 5)

    print("silence / noise ...")
    for i in range(150):
        audio = rng.normal(0, 1, 5 * RATE) * np.linspace(1, rng.uniform(0.5, 2), 5 * RATE)
        add(to_windows(audio, "background", None, 1), "background", f"noise{i}", i % 5 == 4)

    print("synthetic doorbells and alarms ...")
    for i in range(300):
        add(to_windows(make_doorbell(), "doorbell", noises, 3), "doorbell", f"bell{i}", i % 5 == 4)
    for i in range(120):
        add(to_windows(make_smoke_alarm(), "alarm", noises, 3), "alarm", f"smoke{i}", i % 5 == 4)

    print("voices ...")
    for path in sorted(glob.glob(os.path.join(args.fsdd, "recordings", "*.wav")))[::2]:
        speaker = os.path.basename(path).split("_")[1]
        add(to_windows(read_wav(path), "voice", noises, 1), "voice", f"fsdd_{speaker}", speaker == "theo")
    for i in range(480):
        audio, voice = make_synthetic_voice(i)
        add(to_windows(audio, "voice", noises, 2), "voice", f"espeak_{voice}", voice in ("m3", "f2"))

    columns = [f"f{i}" for i in range(16)] + [f"m{i}" for i in range(16)] + ["label", "group", "is_test"]
    table = pd.DataFrame(rows, columns=columns)
    os.makedirs(args.output, exist_ok=True)
    table.to_csv(os.path.join(args.output, "public_dataset.csv.gz"), index=False)
    print(table.groupby(["label", "is_test"]).size())


if __name__ == "__main__":
    main()
