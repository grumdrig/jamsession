"""Reading Zoom R16 project folders and their WAV files."""
from __future__ import annotations

import re
import struct
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np


@dataclass
class WavInfo:
    path: Path
    sample_rate: int
    channels: int
    bits: int
    data_offset: int
    data_bytes: int

    @property
    def frames(self) -> int:
        return self.data_bytes // (self.channels * self.bits // 8)

    @property
    def duration(self) -> float:
        return self.frames / self.sample_rate

    def memmap(self) -> np.ndarray:
        """Return samples as a (frames, channels) int16 memmap."""
        if self.bits != 16:
            raise ValueError(f"{self.path}: only 16-bit PCM supported, got {self.bits}-bit")
        mm = np.memmap(self.path, dtype="<i2", mode="r", offset=self.data_offset,
                       shape=(self.frames * self.channels,))
        return mm.reshape(self.frames, self.channels)

    def segment(self, a: int, b: int) -> np.ndarray:
        """Frames a..b of the first channel, int16."""
        return np.asarray(self.memmap()[a:b, 0])


def read_wav_info(path: Path) -> WavInfo:
    """Walk RIFF chunks to find fmt and data (R16 files put a LIST chunk before data)."""
    path = Path(path)
    size = path.stat().st_size
    with open(path, "rb") as f:
        riff, _, wave = struct.unpack("<4sI4s", f.read(12))
        if riff != b"RIFF" or wave != b"WAVE":
            raise ValueError(f"{path}: not a RIFF/WAVE file")
        fmt = None
        pos = 12
        while pos + 8 <= size:
            f.seek(pos)
            cid, clen = struct.unpack("<4sI", f.read(8))
            if cid == b"fmt ":
                audio_fmt, channels, rate, _, _, bits = struct.unpack("<HHIIHH", f.read(16))
                if audio_fmt not in (1, 0xFFFE):
                    raise ValueError(f"{path}: unsupported WAV format {audio_fmt}")
                fmt = (rate, channels, bits)
            elif cid == b"data":
                if fmt is None:
                    raise ValueError(f"{path}: data chunk before fmt chunk")
                # Clamp in case the recorder wrote a bogus length.
                data_bytes = min(clen, size - pos - 8)
                return WavInfo(path, fmt[0], fmt[1], fmt[2], pos + 8, data_bytes)
            pos += 8 + clen + (clen & 1)
    raise ValueError(f"{path}: no data chunk")


@dataclass
class R16Project:
    root: Path
    name: str
    tracks: dict[int, WavInfo]  # channel index (0-based, from MONO-NNN) -> wav
    track_files: dict[int, str] = field(default_factory=dict)  # R16 track number (1-16) -> file

    @property
    def duration(self) -> float:
        return max(w.duration for w in self.tracks.values())


_MONO_RE = re.compile(r"^MONO-(\d{3})\.WAV$", re.IGNORECASE)


def load_project(root: Path) -> R16Project:
    root = Path(root).expanduser().resolve()
    audio = root / "AUDIO"
    if not audio.is_dir():
        raise FileNotFoundError(f"{root}: no AUDIO folder; is this an R16 project folder?")
    name = root.name
    track_files: dict[int, str] = {}
    prj = root / "PRJDATA.ZDT"
    if prj.exists():
        data = prj.read_bytes()
        if not data.startswith(b"ZOOM R-16"):
            raise ValueError(f"{prj}: not a ZOOM R-16 project file")
        name = data[0x34:0x3C].split(b"\0")[0].decode("ascii", "replace").strip() or name
        # Track -> file table: 16 slots of 16 bytes (e.g. "MONO-000.WAV").
        for t in range(16):
            slot = data[0x4A8 + 16 * t: 0x4A8 + 16 * (t + 1)].split(b"\0")[0]
            if slot:
                track_files[t + 1] = slot.decode("ascii", "replace")
    tracks: dict[int, WavInfo] = {}
    for p in sorted(audio.iterdir()):
        m = _MONO_RE.match(p.name)
        if m:
            tracks[int(m.group(1))] = read_wav_info(p)
    if not tracks:
        raise FileNotFoundError(f"{audio}: no MONO-NNN.WAV files")
    return R16Project(root, name, tracks, track_files)
