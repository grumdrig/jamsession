"""Find songs in a practice-session recording from track loudness envelopes.

Between songs the band talks and noodles, but the rhythm section (drums and
bass) mostly stops. So a track counts as "active" when its level is within
`active_db` of its own typical playing level, and a song is where at least
`min_active_fraction` of the rhythm tracks are active (smoothed).
"""
from __future__ import annotations

from dataclasses import dataclass, field

import numpy as np


@dataclass
class DetectParams:
    window_s: float = 0.5          # envelope resolution (must match envelope)
    playing_percentile: float = 75 # a track's "typical playing level"
    active_db: float = 12.0        # active if within this many dB of playing level
    smooth_s: float = 4.0          # moving-average length for the activity score
    min_active_fraction: float = 0.5
    merge_gap_s: float = 8.0       # join songs separated by shorter gaps
    min_song_s: float = 45.0       # drop shorter segments
    pad_before_s: float = 2.0
    pad_after_s: float = 3.0
    # Songs often start (or end) without drums. After finding a song from the
    # rhythm tracks, extend it outwards while the overall sound stays dense:
    # at least extend_density of each extend_window_s above (playing level -
    # extend_db). Choppy talking between songs isn't dense enough to count.
    extend_db: float = 14.0
    extend_window_s: float = 4.0
    extend_density: float = 0.8
    extend_max_s: float = 60.0     # 0 turns extension off

    @classmethod
    def from_dict(cls, d: dict | None) -> "DetectParams":
        d = d or {}
        unknown = set(d) - set(cls.__dataclass_fields__)
        if unknown:
            raise ValueError(f"unknown detection parameters: {sorted(unknown)}")
        return cls(**d)


@dataclass
class Song:
    start: float
    end: float
    name: str = ""

    @property
    def length(self) -> float:
        return self.end - self.start


def activity_score(envs: np.ndarray, p: DetectParams) -> np.ndarray:
    """envs: (tracks, windows) dBFS. Returns smoothed fraction of active tracks."""
    playing = np.percentile(envs, p.playing_percentile, axis=1, keepdims=True)
    active = (envs > playing - p.active_db).astype(np.float32)
    score = active.mean(axis=0)
    k = max(1, int(round(p.smooth_s / p.window_s)))
    if k > 1:
        score = np.convolve(score, np.ones(k, dtype=np.float32) / k, mode="same")
    return score


def _runs(mask: np.ndarray) -> list[tuple[int, int]]:
    """[start, stop) index pairs of True runs."""
    d = np.diff(np.concatenate([[0], mask.astype(np.int8), [0]]))
    return list(zip(np.flatnonzero(d == 1), np.flatnonzero(d == -1)))


def dense_sound(all_envs: np.ndarray, p: DetectParams) -> np.ndarray:
    """Per window: is the overall sound continuously loud around here?"""
    loud = all_envs.max(axis=0)
    above = (loud > np.percentile(loud, p.playing_percentile) - p.extend_db).astype(np.float32)
    k = max(1, int(round(p.extend_window_s / p.window_s)))
    return np.convolve(above, np.ones(k, np.float32) / k, mode="same") >= p.extend_density


def find_songs(envs: np.ndarray, p: DetectParams, duration: float | None = None,
               all_envs: np.ndarray | None = None) -> list[Song]:
    """envs: rhythm-track envelopes (define songs); all_envs: every track's
    envelope (used to extend songs to drum-less intros and endings)."""
    score = activity_score(envs, p)
    w = p.window_s
    total = duration if duration is not None else envs.shape[1] * w
    segs = [[a * w, b * w] for a, b in _runs(score >= p.min_active_fraction)]
    merged: list[list[float]] = []
    for s in segs:
        if merged and s[0] - merged[-1][1] < p.merge_gap_s:
            merged[-1][1] = s[1]
        else:
            merged.append(s)
    merged = [m for m in merged if m[1] - m[0] >= p.min_song_s]
    if all_envs is not None and p.extend_max_s > 0:
        dense = dense_sound(all_envs, p)
        limit = int(p.extend_max_s / w)
        for i, m in enumerate(merged):
            a, b = int(m[0] / w), int(m[1] / w)
            lo = int(merged[i - 1][1] / w) if i else 0
            hi = int(merged[i + 1][0] / w) if i + 1 < len(merged) else len(dense)
            start, end = a, b
            while start - 1 > lo and dense[start - 1] and a - start < limit:
                start -= 1
            while end < hi - 1 and dense[end] and end - b < limit:
                end += 1
            m[0], m[1] = start * w, end * w
    songs = [Song(max(0.0, a - p.pad_before_s), min(total, b + p.pad_after_s)) for a, b in merged]
    # Padding must not make neighbours overlap.
    for prev, nxt in zip(songs, songs[1:]):
        if prev.end > nxt.start:
            mid = (prev.end + nxt.start) / 2
            prev.end = nxt.start = mid
    for i, s in enumerate(songs, 1):
        s.name = f"untitled {i}"
    return songs


def fmt_time(t: float) -> str:
    m, s = divmod(t, 60)
    return f"{int(m):3d}:{s:04.1f}"
