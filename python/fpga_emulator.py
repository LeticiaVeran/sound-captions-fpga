"""
fpga_emulator.py - Does on the computer the same math that the FPGA does.

Why do we need this?
    To train the neural network we need many examples of the 32 input values
    the FPGA will see. Instead of recording everything through the board, we
    take normal audio files (WAV) and compute, in Python, exactly what the
    FPGA would compute. This file was checked against the Verilog simulation:
    the results match (average difference below 1 on a 0..255 scale, and the
    moving average matches bit by bit).

What it copies from the hardware:
    1. microphone.v      -> CIC filter response, 16-bit samples at 15,625 Hz
    2. frequency_bands.v -> sample >> 2, windows of 512 samples,
                            energy in 16 bands, log2 as an 8-bit number
    3. top.v             -> moving average of each band (the 16 extra inputs)
"""
import numpy as np
from math import gcd
from scipy.signal import resample_poly

SAMPLE_RATE = 15625        # audio samples per second after the CIC filter
WINDOW_SIZE = 512          # samples per window (~33 ms)
# frequency "bins" of the 16 bands (frequency = bin * 15625 / 512)
BAND_BINS = np.array([5, 6, 8, 10, 13, 17, 21, 27, 35, 45, 57, 74, 94, 120, 154, 197])
FULL_SCALE = 20000.0       # sample value for a full-scale microphone signal (microphone.v)
PDM_RATE = 2.5e6           # microphone bit rate
CIC_DECIMATION = 160       # bits per audio sample


def resample_to_15625(audio, original_rate):
    """Changes the sample rate of an audio signal to 15,625 Hz."""
    g = gcd(int(original_rate), SAMPLE_RATE)
    return resample_poly(audio, SAMPLE_RATE // g, int(original_rate) // g)


def cic_response(freq):
    """How much the CIC filter lets through at each frequency (0..1)."""
    a = np.pi * freq / PDM_RATE
    with np.errstate(divide="ignore", invalid="ignore"):
        h = np.where(freq == 0, 1.0, np.sin(a * CIC_DECIMATION) / (CIC_DECIMATION * np.sin(a)))
    return np.abs(h) ** 4      # 4 stages -> power of 4


def apply_cic(audio):
    """Applies the CIC filter response to an audio signal (using an FFT)."""
    spectrum = np.fft.rfft(audio)
    freqs = np.fft.rfftfreq(len(audio), 1 / SAMPLE_RATE)
    return np.fft.irfft(spectrum * cic_response(freqs), len(audio))


def log2_8bit(energy):
    """Same as log2_8bit() in frequency_bands.v:
    top 6 bits = position of the highest 1 bit, bottom 2 bits = next 2 bits."""
    energy = np.floor(energy)
    result = np.zeros(energy.shape, dtype=np.int32)
    nonzero = energy >= 1
    top_bit = np.floor(np.log2(energy[nonzero])).astype(np.int64)
    fraction = np.floor((energy[nonzero] / np.exp2(top_bit) - 1) * 4).astype(np.int64)
    fraction = np.clip(fraction, 0, 3)
    result[nonzero] = np.clip(top_bit * 4 + fraction, 0, 255)
    return result


def band_values(audio, mic_noise=4.5e-5, rng=None):
    """Turns audio (at 15,625 Hz, 1.0 = microphone full scale) into the 16 band
    values per window, exactly like the FPGA. Returns an array (windows, 16)."""
    rng = rng or np.random.default_rng()
    filtered = apply_cic(audio) + rng.normal(0, mic_noise, len(audio))   # + microphone noise
    samples = np.clip(np.round(filtered * FULL_SCALE), -32768, 32767).astype(np.int64)
    samples = samples >> 2                       # same as "x <= sample >>> 2" in Verilog
    n_windows = len(samples) // WINDOW_SIZE
    if n_windows == 0:
        return np.zeros((0, 16), dtype=np.int32)
    windows = samples[: n_windows * WINDOW_SIZE].reshape(n_windows, WINDOW_SIZE).astype(np.float64)
    # Goertzel energy = |DFT at that bin| squared
    dft = np.fft.rfft(windows, axis=1)[:, BAND_BINS]
    return log2_8bit(np.abs(dft) ** 2)


def moving_average(bands):
    """Moving average per band, same integer math as top.v:
        average_x256 += ((value << 8) - average_x256) >> 3
        output = average_x256 >> 8
    """
    bands = np.asarray(bands, dtype=np.int64)
    out = np.zeros_like(bands)
    if len(bands) == 0:
        return out
    avg = bands[0] << 8
    for t in range(len(bands)):
        avg = avg + (((bands[t] << 8) - avg) >> 3)
        out[t] = avg >> 8
    return out


def network_inputs(bands):
    """The 32 network inputs: 16 current band values + 16 moving averages."""
    return np.hstack([bands, moving_average(bands)])


def loudness_to_level(db_spl):
    """Converts sound loudness (dB SPL) to microphone level.
    The Nexys A7 microphone gives -26 dBFS (rms) at 94 dB SPL."""
    return 10 ** ((db_spl - 94) / 20) * 10 ** (-26 / 20)
