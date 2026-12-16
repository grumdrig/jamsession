"""Reading Zoom R16 project folders and their WAV files."""
from __future__ import annotations

import atexit
import re
import shutil
import struct
import subprocess
import tempfile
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
    tracks: dict[int, WavInfo]  # channel (R16 track - 1, 0-based) -> wav
    track_files: dict[int, str] = field(default_factory=dict)  # R16 track number (1-16) -> file
    # channel -> the file in the folder (MONO-NNN, where NNN needn't be the channel; differs from
    # tracks[ch].path when it's compressed, e.g. MONO-000.m4a, and tracks[ch] is a temporary decoded WAV)
    files: dict[int, Path] = field(default_factory=dict)
    recorded: float = 0.0       # timestamp of the recording
    # for recordings made of several R16 projects one after another: (start s, project)
    parts: list[tuple[float, "R16Project"]] = field(default_factory=list)

    @property
    def duration(self) -> float:
        return max(w.duration for w in self.tracks.values())


_MONO_RE = re.compile(r"^MONO-(\d{3})\.(\w+)$", re.IGNORECASE)
# Besides the R16's own WAVs, recordings that were later compressed to save space.
COMPRESSED_EXTS = {".m4a", ".mp4", ".aac", ".mp3", ".flac", ".ogg", ".opus", ".aif", ".aiff", ".caf"}


class TimelineAudio:
    """Pieces of audio laid out on a timeline, read as one track (silence between).

    pieces: (position s, length s, offset into the source s, audio with
    sample_rate and segment(a, b))."""

    def __init__(self, pieces: list[tuple[float, float, float, object]]):
        if not pieces:
            raise ValueError("no audio")
        self.sample_rate = pieces[0][3].sample_rate
        if any(p[3].sample_rate != self.sample_rate for p in pieces):
            raise ValueError("recordings with different sample rates can't be combined")
        sr = self.sample_rate
        self.pieces = [(round(pos * sr), round(length * sr), round(offs * sr), a)
                       for pos, length, offs, a in sorted(pieces, key=lambda p: p[0])]
        self.frames = max(p + n for p, n, _, _ in self.pieces)
        self.channels = 1

    @property
    def duration(self) -> float:
        return self.frames / self.sample_rate

    def segment(self, a: int, b: int) -> np.ndarray:
        out = np.zeros(max(b - a, 0), np.int16)
        for pos, n, offs, audio in self.pieces:
            lo, hi = max(a, pos), min(b, pos + n)
            if hi > lo:
                x = audio.segment(lo - pos + offs, hi - pos + offs)
                out[lo - a: lo - a + len(x)] = x[: hi - lo]
        return out


def combine_projects(projects: list[R16Project], gap_s: float = 5.0) -> R16Project:
    """Several R16 projects (a session recorded in parts) as one, laid end to end."""
    if len(projects) == 1:
        return projects[0]
    starts, t = [], 0.0
    for p in projects:
        starts.append(t)
        t += p.duration + gap_s
    tracks = {}
    for ch in sorted({c for p in projects for c in p.tracks}):
        tracks[ch] = TimelineAudio([(s, p.tracks[ch].duration, 0.0, p.tracks[ch])
                                    for s, p in zip(starts, projects) if ch in p.tracks])
    first = projects[0]
    return R16Project(first.root, first.name, tracks, first.track_files, first.files,
                      first.recorded, list(zip(starts, projects)))


def _decode_to_wav(src: Path) -> Path:
    """Decode a compressed track to a temporary 16-bit WAV (deleted at exit)."""
    tmp = Path(tempfile.mkdtemp(prefix="musicbiz-"))
    atexit.register(shutil.rmtree, tmp, ignore_errors=True)
    out = tmp / f"{src.stem}.WAV"
    print(f"decoding {src.name} ...")
    subprocess.run(["ffmpeg", "-v", "error", "-i", str(src), "-map", "0:a:0", "-ac", "1",
                    "-c:a", "pcm_s16le", str(out)], check=True)
    return out


def read_project_file(prj: Path) -> tuple[str, dict[int, str]]:
    """The R16 project's name and its track -> file table (track 1-16 ->
    "MONO-NNN.WAV"; tracks with nothing recorded are absent)."""
    data = Path(prj).read_bytes()
    if not data.startswith(b"ZOOM R-16"):
        raise ValueError(f"{prj}: not a ZOOM R-16 project file")
    name = data[0x34:0x3C].split(b"\0")[0].decode("ascii", "replace").strip()
    # 16 slots of 16 bytes. Files are numbered in the order they were created,
    # so they needn't match the track: with track 4 empty, track 2 can be MONO-006.
    track_files = {}
    for t in range(16):
        slot = data[0x4A8 + 16 * t: 0x4A8 + 16 * (t + 1)].split(b"\0")[0]
        if slot:
            track_files[t + 1] = slot.decode("ascii", "replace")
    return name, track_files


def file_channels(track_files: dict[int, str]) -> dict[str, int]:
    """File stem ("MONO-006", any extension: tracks may have been compressed
    since) -> channel (R16 track - 1), from the project's track table."""
    return {Path(f).stem.upper(): t - 1 for t, f in track_files.items()}


def load_project(root: Path) -> R16Project:
    root = Path(root).expanduser().resolve()
    audio = root / "AUDIO"
    if not audio.is_dir():
        raise FileNotFoundError(f"{root}: no AUDIO folder; is this an R16 project folder?")
    name = root.name
    track_files: dict[int, str] = {}
    prj = root / "PRJDATA.ZDT"
    if prj.exists():
        name, track_files = read_project_file(prj)
        name = name or root.name
    tracks: dict[int, WavInfo] = {}
    files: dict[int, Path] = {}
    table = file_channels(track_files)
    for p in sorted(audio.iterdir()):   # (_MONO_RE skips macOS's "._MONO-000.WAV")
        m = _MONO_RE.match(p.name)
        ext = p.suffix.lower()
        if not m or (ext != ".wav" and ext not in COMPRESSED_EXTS):
            continue
        ch = int(m.group(1))
        if table:   # the R16's own track assignment, e.g. track 2 -> MONO-006
            if p.stem.upper() not in table:
                print(f"note: {p.name} isn't on any track of the R16 project; skipped")
                continue
            ch = table[p.stem.upper()]
        if ch in files:
            raise ValueError(f"{audio}: two files for track {ch}: {files[ch].name}, {p.name}")
        files[ch] = p
        tracks[ch] = read_wav_info(p if ext == ".wav" else _decode_to_wav(p))
    if not tracks:
        raise FileNotFoundError(f"{audio}: no MONO-NNN audio files")
    # The WAVs' dates are when they were recorded. Compressed copies were made
    # later, so use the project folder or the R16's project file, whichever is
    # older (the R16 re-saves the project file when it's reopened).
    if all(p.suffix.lower() == ".wav" for p in files.values()):
        recorded = min(p.stat().st_mtime for p in files.values())
    else:
        recorded = min(p.stat().st_mtime for p in (root, prj) if p.exists())
    return R16Project(root, name, tracks, track_files, files, recorded)
