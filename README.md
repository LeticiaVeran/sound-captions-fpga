# Sound Captions

**A board that listens to the room and shows on a screen which sound is happening, for deaf people. The AI runs directly inside an FPGA.**

The **Nexys A7** board listens through its own microphone. A small **neural network written in Verilog** decides which sound it is. The answer appears as a caption on a **VGA monitor**, and the screen border and the board LEDs blink when a new sound starts.

Everything runs on the board: **no internet, no cloud, no audio recording and no extra parts**.

<p align="center"><img src="screen_simulated.png" width="480" alt="VGA screen showing BABY CRYING"></p>

| Sound | Caption on screen |
|---|---|
| 🔔 Doorbell | `DOORBELL` (yellow) |
| 🚨 Alarm (smoke alarm, siren, alarm clock) | `ALARM!` (red) |
| 👶 Baby crying | `BABY CRYING` (pink) |
| 🚪 Knocking on the door | `KNOCKING` (cyan) |
| 🗣️ Voice | `SOMEONE TALKING` (orange) |
| — | `ALL QUIET` (green) |

## How it works

```
microphone ──► frequency bands ──► moving average ──► neural network ──► voting ──► screen + LEDs
 (PDM bits)    (16 values every     (gives the        (32 → 64 → 6)      (8 of the
               33 ms, Goertzel)      network memory)                       last 16)
```

1. **Microphone (`microphone.v`)**
   - The microphone sends 2.5 million bits per second.
   - A CIC filter averages them into normal audio, at 15,625 samples per second.
2. **Frequency bands (`frequency_bands.v`)**
   - Every 33 ms it measures how loud the sound is at 16 pitches, from 150 Hz to 6 kHz.
   - It uses the Goertzel algorithm and a log2.
3. **Moving average (`top.v`)**
   - Keeps a smooth average of each band over the last ~0.26 s.
   - This gives the network a short memory of what came before.
4. **Neural network (`neural_network.v`)**
   - 32 inputs → 64 hidden neurons → 6 classes.
   - Uses 8-bit integer weights and only one multiplier, so it is very small.
5. **Voting (`top.v`)**
   - A sound is shown only if it wins 8 of the last 16 windows (about 0.5 s).
   - This avoids false alarms.
6. **Screen (`screen.v`)**
   - Shows the caption, a confidence bar and 16 live frequency bars.
   - A colored border blinks when a new sound starts.

## The AI is already trained

The weights are in `hdl/mem/`, so the network works out of the box.

**How it was trained**
- With public audio datasets: ESC-50 and the Free Spoken Digit Dataset.
- Plus synthetic Portuguese voices and synthetic doorbells and smoke alarms.
- In total, more than 400,000 windows, with different volumes, echoes and background noises.

**Why the weights work on the board**
- Every audio clip went through `python/fpga_emulator.py`, which does the same math as the FPGA.
- The emulator was checked against the Verilog simulation and the results match.
- So the weights learned on the computer behave the same way on the chip.

**Results on sounds the network never saw**

| Sound | Events detected |
|---|---|
| Doorbell | 40 of 60 |
| Alarm | 29 of 38 |
| Baby crying | 2 of 2 |
| Knocking | 6 of 6 |
| Voice | 2 of 3 |

- Mean of the five classes: about 82%. Three classes have very few test clips, so read this number with care.
- About 1.7 false alarms every 10 minutes of background noise.
- These clips were recorded with other microphones, so the numbers can change on the real board.
- Details are in [`python/training_results.txt`](python/training_results.txt).

To adapt it to your room, record sounds through the board and train again (see the [guide](GUIDE.md)).

## Folders

```
hdl/        Verilog code, pin list (.xdc) and the Vivado project script
hdl/mem/    neural network weights and the screen font
python/     FPGA emulator, dataset builder, training, data collection and history monitor
sim/        simulation tests (Icarus Verilog)
```

## Quick start

1. In Vivado, open **Tools → Run Tcl Script** and pick `hdl/create_project.tcl`.
2. Click **Generate Bitstream** and program the board.
3. Connect a VGA monitor.
4. Play a doorbell, alarm, baby or knocking sound near the board.

The full step-by-step guide is in **[GUIDE.md](GUIDE.md)**.

## Status

| Check | How | Status |
|---|---|---|
| Microphone, filters and bands | `sim/tb_tone.v`: pure tones reach the expected band | done, in simulation |
| Neural network | `sim/check_network.py`: Verilog vs Python, same answer for every input | done, in simulation |
| VGA screen | `sim/tb_screen.v`: one full frame saved as an image | done, in simulation |
| Vivado build and timing | | to do |
| Test on the Nexys A7 | | to do |

The instructions to run the tests are in [`sim/README.md`](sim/README.md).

## Dataset

The training data is not in this repository, because it is derived from datasets with their own licenses. `python/build_dataset.py` builds it from:

- [ESC-50](https://github.com/karolpiczak/ESC-50) (K. J. Piczak, 2015), CC BY-NC 3.0, non-commercial use only
- [Free Spoken Digit Dataset](https://github.com/Jakobovski/free-spoken-digit-dataset), CC BY-SA 4.0
- synthetic voices made with eSpeak NG, plus synthetic doorbells and smoke alarms

## Team

Leticia Veran, Gabrieli Jorge Barbosa and Valentina Ragnini. The idea and the project plan come from the final project of the Project Planning and Management course (DEC0008), UFSC Araranguá, 2026.

## License

Code under the MIT license (see [`LICENSE`](LICENSE)).
