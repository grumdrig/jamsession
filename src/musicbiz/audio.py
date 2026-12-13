"""Session audio: lossless FLAC copies of an R16 recording, kept in the session
folder, and reading them back."""
from __future__ import annotations

import filecmp
import shutil
import subprocess
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from . import reaper
from .r16 import COMPRESSED_EXTS, WavInfo, read_wav_info

AUDIO_DIR = "audio"   # <session>/audio/MONO-000.flac ...
DEVICE_DIR = "r16"    # <session>/r16/PRJDATA.ZDT ... (the recorder's own small files)


@dataclass
class EncodedAudio:
    """A compressed audio file (FLAC, m4a ...), read through ffmpeg."""
    path: Path
    sample_rate: int
    channels: int
    frames: int

    @property
    def duration(self) -> float:
        return self.frames / self.sample_rate

    def segment(self, a: int, b: int) -> np.ndarray:
        """Frames a..b of the first channel, int16."""
        out = subprocess.run(
            ["ffmpeg", "-v", "error", "-ss", f"{a / self.sample_rate:.6f}", "-i", str(self.path),
             "-t", f"{(b - a) / self.sample_rate:.6f}", "-map", "0:a:0", "-ac", "1",
             "-f", "s16le", "-"], capture_output=True, check=True)
        return np.frombuffer(out.stdout, "<i2")[: max(b - a, 0)]


def open_audio(path: Path) -> WavInfo | EncodedAudio:
    path = Path(path)
    if path.suffix.lower() == ".wav":
        return read_wav_info(path)
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries",
                          "stream=sample_rate,channels,duration_ts,duration", "-of", "default=nw=1",
                          str(path)], capture_output=True, text=True, check=True).stdout
    info = dict(line.split("=", 1) for line in out.split())
    sr = int(info["sample_rate"])
    frames = int(info["duration_ts"]) if path.suffix.lower() == ".flac" \
        else round(float(info["duration"]) * sr)
    return EncodedAudio(path, sr, int(info["channels"]), frames)


def _pcm_md5(path: Path) -> str:
    """Checksum of the decoded samples (32-bit, so 16- and 24-bit both compare exactly)."""
    return subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0",
                           "-c:a", "pcm_s32le", "-f", "md5", "-"],
                          capture_output=True, text=True, check=True).stdout.strip()


def _to_flac(wav: Path, dest: Path) -> bool:
    """Encode wav -> dest and check the samples match. False if dest was already good."""
    want = _pcm_md5(wav)
    if dest.exists() and _pcm_md5(dest) == want:
        return False
    part = dest.with_name(dest.name + ".part")
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(wav), "-map", "0:a:0",
                    "-c:a", "flac", "-compression_level", "8", "-f", "flac", str(part)], check=True)
    if _pcm_md5(part) != want:
        part.unlink()
        raise RuntimeError(f"{dest.name}: FLAC doesn't match {wav} sample for sample")
    part.replace(dest)
    return True


def convert_recording(r16_root: Path, session_dir: Path, log=print,
                      subdir: str | None = None) -> dict[Path, Path]:
    """Copy a whole R16 project folder into the session: every WAV as a verified
    FLAC in audio/, tracks that were compressed later (m4a ...) as they are
    (re-encoding would only make them bigger), everything else byte-for-byte in
    r16/. Returns {original track file (resolved): its copy, relative to the
    session folder}."""
    r16_root = Path(r16_root).resolve()
    rel = Path(AUDIO_DIR) / subdir if subdir else Path(AUDIO_DIR)   # audio/2/ for a 2nd part
    out = session_dir / rel
    out.mkdir(parents=True, exist_ok=True)
    device = session_dir / DEVICE_DIR / (subdir or "")
    wavs, others = [], []
    for p in sorted(r16_root.rglob("*")):
        if p.is_file() and p.suffix.lower() != ".reapeaks" and not hidden(p, r16_root):
            in_audio = p.parent == r16_root / "AUDIO"
            if in_audio and (p.suffix.lower() == ".wav" or p.suffix.lower() in COMPRESSED_EXTS):
                wavs.append(p)
            else:
                others.append(p)
    if not wavs:
        raise FileNotFoundError(f"{r16_root}/AUDIO: no audio files")

    log(f"copying {len(wavs)} tracks to {out} ...")

    def one(w: Path) -> tuple[Path, Path]:
        if w.suffix.lower() == ".wav":
            dest = out / f"{w.stem}.flac"
            made = _to_flac(w, dest)
        else:
            dest = out / w.name
            made = not (dest.exists() and filecmp.cmp(w, dest, shallow=False))
            if made:
                shutil.copy2(w, dest)
                if not filecmp.cmp(w, dest, shallow=False):
                    raise RuntimeError(f"copy of {w} doesn't match")
        log(f"  {dest.name}  {w.stat().st_size >> 20} MB -> {dest.stat().st_size >> 20} MB"
            + ("" if made else "  (already there)"))
        return w, dest

    with ThreadPoolExecutor(4) as ex:
        done = list(ex.map(one, wavs))
    _copy_others(others, r16_root, device)
    return {w: rel / dest.name for w, dest in done}


def _copy_others(others: list[Path], r16_root: Path, device: Path) -> None:
    for p in others:
        dest = device / p.relative_to(r16_root)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(p, dest)
        if not filecmp.cmp(p, dest, shallow=False):
            raise RuntimeError(f"copy of {p} doesn't match")


def _sources(el: reaper.Element):
    for c in el.children:
        if isinstance(c, reaper.Element):
            if c.tag == "SOURCE":
                yield c
            yield from _sources(c)


def repoint(project: reaper.Element, mapping: dict[Path, Path], base: Path) -> int:
    """Point media at the FLAC copies (relative paths). Returns how many sources changed."""
    n = 0
    for src in _sources(project):
        line = reaper.get_line(src, "FILE")
        if not line or len(line) < 2:
            continue
        p = Path(line[1])
        p = (p if p.is_absolute() else base / p).resolve()
        if p in mapping:
            src.attrib = [reaper.source_type(mapping[p])]
            reaper.set_line(src, "FILE", str(mapping[p]))
            n += 1
    return n


def track_audio(track: reaper.Element, base: Path):
    """A track's items read as one timeline (silence where there's no item), or
    None if it has none."""
    from .r16 import TimelineAudio
    pieces = []
    for it in (c for c in track.children if isinstance(c, reaper.Element) and c.tag == "ITEM"):
        src = next((c for c in _sources(it) if reaper.get_line(c, "FILE")), None)
        if src is None:
            continue
        f = Path(reaper.get_line(src, "FILE")[1])
        num = lambda k, d=0.0: float((reaper.get_line(it, k) or [k, d])[1])
        pieces.append((num("POSITION"), num("LENGTH"), num("SOFFS"),
                       open_audio(f if f.is_absolute() else base / f)))
    return TimelineAudio(pieces) if pieces else None


def media_paths(rpp_path: Path) -> list[Path]:
    project = reaper.load(rpp_path)
    return [(Path(f) if Path(f).is_absolute() else rpp_path.parent / f).resolve()
            for f in reaper.track_files(project)]


def users_of(r16_root: Path, sessions_dir: Path) -> list[Path]:
    """Session projects that still play files from this R16 folder."""
    r16_root = Path(r16_root).resolve()
    return [rpp for rpp in sorted(Path(sessions_dir).rglob("*.RPP"))
            if not hidden(rpp)
            and any(p.is_relative_to(r16_root) for p in media_paths(rpp))]


def hidden(p: Path, root: Path | None = None) -> bool:
    """A dot file, or in a dot folder under root: e.g. the "._name" files macOS
    writes beside every file on an exFAT drive (they're not audio)."""
    parts = p.relative_to(root).parts if root else (p.name,)
    return any(part.startswith(".") for part in parts)


def listdir(d: Path, pattern: str = "*") -> list[Path]:
    """The folder's files matching pattern, sorted, without hidden ones."""
    return sorted(p for p in d.glob(pattern) if not hidden(p)) if d.is_dir() else []


SESSION_TAG = "musicbiz_session"   # ID3 TXXX frame naming the session an MP3 came from


def mp3_session(path: Path) -> str | None:
    """The session an MP3 was rendered from (its SESSION_TAG), or None."""
    r = subprocess.run(["ffprobe", "-v", "error", "-show_entries", f"format_tags={SESSION_TAG}",
                        "-of", "default=nw=1:nk=1", str(path)], capture_output=True, text=True)
    if r.returncode != 0:
        return None
    return r.stdout.strip() or None


def move_to_trash(path: Path) -> None:
    trash = Path("/usr/bin/trash")
    if trash.exists():
        subprocess.run([str(trash), str(path)], check=True)
    else:   # older macOS: plain move (no "Put Back")
        dest = Path.home() / ".Trash" / path.name
        i = 1
        while dest.exists():
            dest, i = Path.home() / ".Trash" / f"{path.name} {i}", i + 1
        shutil.move(str(path), dest)


def trash_recording(r16_root: Path, sessions_dir: Path, log=print) -> bool:
    """Move the R16 folder to the Trash, unless some session still uses it."""
    users = users_of(r16_root, sessions_dir)
    if users:
        log(f"kept {r16_root}: still used by " + ", ".join(u.name for u in users))
        return False
    move_to_trash(Path(r16_root))
    log(f"moved {r16_root} to the Trash")
    return True
