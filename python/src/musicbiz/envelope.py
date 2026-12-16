"""RMS loudness envelopes of long WAV files, computed in streaming chunks."""
from __future__ import annotations

import numpy as np

from .r16 import TimelineAudio, WavInfo

FLOOR_DB = -100.0


def rms_envelope_db(wav: WavInfo | TimelineAudio, window_s: float = 0.5,
                    chunk_windows: int = 512) -> np.ndarray:
    """Return per-window RMS level in dBFS (mono / first channel)."""
    win = int(round(window_s * wav.sample_rate))
    n = wav.frames // win
    out = np.empty(n, dtype=np.float32)
    for start in range(0, n, chunk_windows):
        stop = min(n, start + chunk_windows)
        block = wav.segment(start * win, stop * win).astype(np.float32) / 32768.0
        ms = np.mean(block.reshape(stop - start, win) ** 2, axis=1)
        out[start:stop] = 10.0 * np.log10(np.maximum(ms, 10 ** (FLOOR_DB / 10)))
    return out
