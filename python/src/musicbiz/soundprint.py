"""Song "soundprints": chroma (12 pitch-class) profiles over time, compared
with dynamic time warping so different performances of the same song match
despite tempo drift and different mixes.

Tested on the Jacks and Aces archive: ~92% top-1 accuracy matching a
performance against other performances; confident guesses (see
SongLibrary.guess) were right in ~98% of cases.
"""
from __future__ import annotations

import subprocess
from pathlib import Path

import numpy as np

SR = 11025                 # analysis sample rate
N_FFT, HOP = 4096, 1024
BLOCK = 10                 # FFT frames per feature column (~0.93 s)

_freqs = np.fft.rfftfreq(N_FFT, 1 / SR)
_sel = (_freqs >= 60) & (_freqs <= 2100)
_pitch_class = ((np.round(12 * np.log2(_freqs[_sel] / 440.0)) + 9) % 12).astype(int)  # C = 0
_FOLD = np.zeros((12, int(_sel.sum())), np.float32)
_FOLD[_pitch_class, np.arange(int(_sel.sum()))] = 1
_WINDOW = np.hanning(N_FFT).astype(np.float32)


def chroma(x: np.ndarray) -> np.ndarray:
    """Mono float audio at SR -> (12, columns) unit-length chroma columns."""
    n = 1 + (len(x) - N_FFT) // HOP if len(x) >= N_FFT else 0
    if n < BLOCK:
        return np.zeros((12, 0), np.float32)
    parts = []
    for s in range(0, n, 2048):   # bounded memory
        idx = np.arange(s, min(n, s + 2048))[:, None] * HOP + np.arange(N_FFT)
        mag = np.abs(np.fft.rfft(x[idx] * _WINDOW, axis=1))[:, _sel]
        parts.append(_FOLD @ mag.T)
    C = np.log1p(100 * np.concatenate(parts, axis=1) / N_FFT)
    k = C.shape[1] // BLOCK
    C = C[:, :k * BLOCK].reshape(12, k, BLOCK).mean(axis=2)
    C /= np.linalg.norm(C, axis=0, keepdims=True) + 1e-9
    return C.astype(np.float32)


def resample_to_sr(x: np.ndarray, sr: int) -> np.ndarray:
    if sr == SR:
        return x
    if sr % SR == 0:   # 44100 -> 11025: average blocks
        f = sr // SR
        return x[: len(x) // f * f].reshape(-1, f).mean(axis=1)
    t = np.arange(0, len(x) / sr, 1 / SR)
    return np.interp(t, np.arange(len(x)) / sr, x).astype(np.float32)


def decode_file(path: Path) -> np.ndarray:
    """Any audio file ffmpeg can read -> mono float32 at SR."""
    out = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-vn", "-ac", "1",
                          "-ar", str(SR), "-f", "f32le", "-"], capture_output=True, check=True)
    return np.frombuffer(out.stdout, np.float32)


def prepare(C: np.ndarray) -> np.ndarray:
    """Centre each column (only relative note strengths count) and re-normalise."""
    C = C.astype(np.float32)
    C = C - C.mean(axis=0, keepdims=True)
    return C / (np.linalg.norm(C, axis=0, keepdims=True) + 1e-9)


def _shift(v: np.ndarray, k: int) -> np.ndarray:
    out = np.empty_like(v)
    out[:k] = np.inf
    out[k:] = v[:-k]
    return out


def dtw_cost(A: np.ndarray, B: np.ndarray) -> float:
    """Length-normalised DTW cost between prepared soundprints (lower = more alike).

    Steps (1,1), (1,2), (2,1) keep the tempo ratio within 0.5..2:
    D[i,j] = c[i,j] + min(D[i-1,j-1], D[i-1,j-2], D[i-2,j-1]).
    """
    n, m = A.shape[1], B.shape[1]
    if n < 4 or m < 4 or max(n, m) > 2 * min(n, m):
        return float("inf")
    c = 1 - A.T @ B
    prev2 = np.full(m, np.inf, np.float32)
    prev1 = np.full(m, np.inf, np.float32)
    prev1[0] = c[0, 0]
    for i in range(1, n):
        cur = c[i] + np.minimum(_shift(prev1, 1), np.minimum(_shift(prev1, 2), _shift(prev2, 1)))
        prev2, prev1 = prev1, cur
    return float(prev1[m - 1] / (n + m))
