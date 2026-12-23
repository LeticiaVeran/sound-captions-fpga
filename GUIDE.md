# Sound Captions – step-by-step guide

The system recognizes sounds in the room with a neural network that runs **inside the FPGA** and shows the result as a caption on a VGA monitor. It uses **only the Nexys A7 board and a monitor**.

```
board microphone ─► CIC filter ─► 16 bands ─► moving average ─► neural network ─► voting ─► VGA + LEDs
  (PDM 2.5 MHz)      (15.6 kHz)   (Goertzel)     (memory)          (32→64→6)      (8 of 16)  └► USB ─► PC (optional)
```

It recognizes 6 situations:
- all quiet
- doorbell
- alarm
- baby crying
- knocking
- voice (someone talking)

> **The AI is already trained.** The weights are in `hdl/mem/`. Just build the bitstream and use it. Recording sounds and training again (steps 3 and 4) is **optional**. It only helps to make the system better in your own room.

---

## 1. What you need

| Item | Note |
|---|---|
| Digilent **Nexys A7** board (50T or 100T) + micro-USB cable | the cable comes with the board |
| Monitor with VGA input + VGA cable | or an **active** VGA→HDMI adapter (one with a chip inside) |
| Computer with **Vivado ML Standard** (free) | to build the bitstream |
| (optional) Python 3 | only to train again or save a history: `pip install pyserial numpy pandas scikit-learn scipy pillow` |

## 2. Build the bitstream and try it

1. Open Vivado → **Tools → Run Tcl Script…** → choose `hdl/create_project.tcl`.
   - If your board is the **50T**, first change the part inside that file to `xc7a50ticsg324-1L`.
2. Click **Generate Bitstream**, then **Open Hardware Manager → Program Device**.
3. With switch **SW0 down**, connect the monitor. You should see:
   - **"SOUND CAPTIONS"** at the top;
   - **"ALL QUIET"** in the middle;
   - the frequency bars moving when you talk.

   Wait about 2 seconds after power-on. The system "warms up" the moving averages before it starts announcing sounds.
4. Near the board (about 1 m away), play on your phone a video such as "baby crying sound", "smoke alarm sound", "doorbell sound" or "knocking on door". When the sound is recognized:
   - the caption changes;
   - the **screen border blinks** in the sound's color;
   - **LEDs 6 to 13 blink**.

**What the board LEDs mean**
- LED0–LED5: the sound being shown (one LED per sound).
- LED6–LED13: blink during an alert.
- LED14: blinks every window (shows the system is running).
- LED15: on in collect mode.

## 3. (Optional) Record sounds in your room

1. Turn switch **SW0 up**. The title changes to **DATA COLLECTION MODE**.
2. Find the board's serial port:
   - Windows: open *Device Manager* and use the COM port with the higher number;
   - Linux: usually `/dev/ttyUSB1`.
3. Record each sound for about 1–2 minutes. Change the distance and the volume while you record:

```
python python/collect.py --port COM5 --label background --seconds 60
python python/collect.py --port COM5 --label doorbell   --seconds 30
python python/collect.py --port COM5 --label alarm      --seconds 30
python python/collect.py --port COM5 --label baby       --seconds 30
python python/collect.py --port COM5 --label knock      --seconds 30
python python/collect.py --port COM5 --label voice      --seconds 30
```

## 4. (Optional) Train the AI again

```
python python/train.py
```

The script mixes two sources of data:
- the public dataset (`python/dataset/`, created by `python/build_dataset.py`);
- your recordings (`python/recordings/`).

Then it shows four results:
- the accuracy per window;
- the confusion matrix (which sounds get mixed up);
- the **detection per event**, using the same voting as the hardware;
- the **false alarms every 10 minutes**.

Finally it saves the new weights in `hdl/mem/`. After that, click **Generate Bitstream** again.

If the result is not good, change the caution setting:
- Too many false alarms? Use more caution: `--caution 3`.
- Missing real sounds? Use less caution: `--caution 2`.

## 5. (Optional) Save a history on the computer

With SW0 down, run:

```
python python/monitor.py --port COM5
```

Each new sound appears with date and time and is added to `history.csv`.

## 6. How to measure results for the report

**Accuracy**
- Play each sound 20 times, at different distances.
- Count how many times it was right.
- Goal: at least 80%.

**Response time**
- Film the screen and the sound source together in slow motion.
- Goal: less than 0.5 s.
- In theory it needs 8 votes of 33 ms each, so at least about 0.26 s.

**False alarms**
- Leave it running for 10 minutes in a normal room.
- Count the wrong detections.
- Goal: 2 or less.

## 7. Common problems

| Problem | What to do |
|---|---|
| Black screen | Check the VGA cable. VGA→HDMI adapters must be the active kind. |
| Bars do not move | Check the microphone pins in the `.xdc` file (J5, H5, F5) against Digilent's master file. |
| `collect.py` receives nothing | Try the other COM port of the board, and check that SW0 is up. |
| Vivado reports a timing problem | Try the implementation strategy *Performance_Explore*. If it still fails, add one more register stage after the multipliers in `frequency_bands.v`. |
| Too many false alarms, or misses real sounds, in your room | Record real sounds through the board (step 3) and train again (step 4). |

## 8. What has already been checked

**Microphone + filter + bands (Verilog simulation)**
- Tones of 305, 1068 and 4700 Hz give the highest value exactly in bands 3, 8 and 14.

**Python emulator vs Verilog**
- A real baby-cry recording was turned into PDM bits and run through the simulated circuit.
- The band values were the same as the emulator's (average difference 0.2 on a 0–255 scale).
- The moving average matches **bit by bit**.

**Neural network, Verilog vs Python**
- Same answer for all the test inputs. Run `python sim/check_network.py` to repeat the check.

**Serial output**
- In collect mode the board sends the correct 18-byte packets (0xAA 0x55 + 16 bands).

**Pre-trained AI**
- Trained with more than 400,000 windows.
- Tested on clips and people it never saw.
- Numbers in `python/training_results.txt`.

**VGA screen**
- One full frame was drawn in simulation (`screen_simulated.png`).

> **Still to do:** building in Vivado and testing on the real board. The accuracy numbers come from audio recorded with other microphones, so on the real board they may change. Step 3 exists to fix that.
