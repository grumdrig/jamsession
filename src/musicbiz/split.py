"""Cut each track into one REAPER item per song, so levels can be set per song,
and balance each song's mix towards the session's usual balance."""
from __future__ import annotations

import copy
import math
import re
import subprocess
import warnings
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from . import reaper
from .detect import Song
from .reaper import Element

WINDOW_S = 0.5
ENV_SR = 11025
SILENT_DB = -45.0      # raw playing level below this: nothing on the track (just noise/bleed)
NOT_PLAYING_DB = 15.0  # this far under the track's usual level: not playing in that song
MIN_ADJUST_DB = 1.5    # smaller differences are left alone
MAX_ADJUST_DB = 6.0


@dataclass
class Span:
    start: float   # item start (midway through the gap before the song)
    end: float
    song: Song


def song_spans(regions: list[Song], length: float) -> list[Span]:
    """One span per region, meeting halfway between songs, so nudging a
    region edge later doesn't land on a cut."""
    regions = sorted(regions, key=lambda r: r.start)
    spans = []
    for i, r in enumerate(regions):
        a = 0.0 if i == 0 else (regions[i - 1].end + r.start) / 2
        b = length if i == len(regions) - 1 else (r.end + regions[i + 1].start) / 2
        spans.append(Span(a, max(a, b), r))
    return spans


def envelope_db(path: Path) -> np.ndarray:
    """RMS level per WINDOW_S of any audio file ffmpeg reads (first channel)."""
    out = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0", "-ac", "1",
                          "-ar", str(ENV_SR), "-f", "f32le", "-"], capture_output=True, check=True)
    x = np.frombuffer(out.stdout, np.float32)
    win = int(ENV_SR * WINDOW_S)
    n = len(x) // win
    ms = np.mean(x[: n * win].reshape(n, win).astype(np.float64) ** 2, axis=1)
    return 10 * np.log10(np.maximum(ms, 1e-10))


def playing_level(env: np.ndarray, song: Song) -> float:
    """Level while playing: the loud end of the song's windows (pauses don't count)."""
    a, b = int(song.start / WINDOW_S), int(math.ceil(song.end / WINDOW_S))
    seg = env[a:b]
    return float(np.percentile(seg, 90)) if len(seg) else -100.0


def instrument(name: str) -> str:
    """Tracks of one stereo source share a key: keys1/keys2, mic L/mic R."""
    return re.sub(r"[\s_-]*(\d+|l|r|left|right)$", "", name.strip(), flags=re.I).lower() or name


def balance(levels: dict[str, list[float]], songs: list[Song],
            raw: dict[str, list[float]] | None = None) -> dict[str, list[float]]:
    """dB adjustment per track per song that brings each instrument back to its
    usual level relative to the rest of the band.

    levels: track -> playing level per song (ideally after the track's effects:
    what you hear). raw: the same for the unprocessed recordings, used to tell
    whether an instrument is playing at all (effects can lift noise and bleed
    to playing level); defaults to levels. Tracks of a stereo pair are
    balanced as one instrument. Silent tracks, songs where an instrument isn't
    playing, regions starting with "_" and small differences get 0."""
    raw = raw or levels
    groups: dict[str, list[str]] = {}
    for t in levels:
        groups.setdefault(instrument(t), []).append(t)
    L = {g: np.mean([levels[t] for t in ts], axis=0) for g, ts in groups.items()}
    A = {g: np.max([raw[t] for t in ts], axis=0) for g, ts in groups.items()}
    usable = [not s.name.startswith("_") for s in songs]
    pick = (lambda v: v[usable]) if any(usable) else (lambda v: v)
    L = {g: v for g, v in L.items() if np.median(pick(A[g])) > SILENT_DB}
    adj = {t: [0.0] * len(songs) for t in levels}
    if len(L) < 2:
        return adj           # nothing to balance against
    names = list(L)
    M = np.array([L[g] for g in names])                       # groups x songs
    Araw = np.array([A[g] for g in names])
    typical = np.median(Araw[:, usable] if any(usable) else Araw, axis=1, keepdims=True)
    playing = (Araw > typical - NOT_PLAYING_DB) & (Araw > SILENT_DB) & np.array(usable)[None, :]
    playing[:, playing.sum(axis=0) < 2] = False               # need someone to compare with
    # level = instrument's usual level + song's loudness + deviation; median
    # polish fits the first two without being thrown by a few odd songs.
    R = np.where(playing, M, np.nan)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", RuntimeWarning)       # all-NaN rows/columns
        for _ in range(20):
            R -= np.nan_to_num(np.nanmedian(R, axis=1))[:, None]
            R -= np.nan_to_num(np.nanmedian(R, axis=0))[None, :]
    for gi, g in enumerate(names):
        for s in range(M.shape[1]):
            if np.isnan(R[gi, s]):
                continue
            d = float(np.clip(-R[gi, s], -MAX_ADJUST_DB, MAX_ADJUST_DB))
            if abs(d) >= MIN_ADJUST_DB:
                for t in groups[g]:
                    adj[t][s] = round(d, 1)
    return adj


def _items(track: Element) -> list[Element]:
    return [c for c in track.children if isinstance(c, Element) and c.tag == "ITEM"]


def _num(el: Element, key: str, i: int = 1, default: float = 0.0) -> float:
    line = reaper.get_line(el, key)
    return float(line[i]) if line and len(line) > i else default


def _source_file(item: Element) -> str | None:
    for c in item.children:
        if isinstance(c, Element) and c.tag == "SOURCE":
            line = reaper.get_line(c, "FILE")
            return line[1] if line else None
    return None


def item_volume_db(item: Element) -> float:
    v = _num(item, "VOLPAN", 1, 1.0)
    return 20 * math.log10(v) if v > 0 else -150.0


def current_volumes(track: Element, spans: list[Span]) -> list[float]:
    """Item volume (dB) now playing in the middle of each span's song."""
    items = _items(track)
    out = []
    for sp in spans:
        mid = (sp.song.start + sp.song.end) / 2
        out.append(next((item_volume_db(i) for i in items
                         if _num(i, "POSITION") <= mid < _num(i, "POSITION") + _num(i, "LENGTH")), 0.0))
    return out


def is_split(track: Element) -> bool:
    return len(_items(track)) > 1


def split_track(track: Element, spans: list[Span], volumes_db: list[float]) -> None:
    """Replace the track's items with one per span, at the given volumes.

    The items must all play one source file in its original alignment (as
    import made them, or as an earlier split left them)."""
    items = _items(track)
    if not items:
        return
    files = {_source_file(i) for i in items}
    origin = {round(_num(i, "POSITION") - _num(i, "SOFFS"), 3) for i in items}
    if len(files) != 1 or len(origin) != 1:
        raise ValueError(f"track {reaper.track_name(track)!r}: its items have been moved or "
                         "edited, so it can't be split automatically")
    zero = origin.pop()
    end = max(_num(i, "POSITION") + _num(i, "LENGTH") for i in items)
    proto = items[0]
    new_items = []
    for sp, vol in zip(spans, volumes_db):
        a, b = max(sp.start, zero), min(sp.end, end)
        if b <= a:
            continue
        it = copy.deepcopy(proto)
        reaper.set_line(it, "POSITION", reaper._num(a))
        reaper.set_line(it, "LENGTH", reaper._num(b - a))
        reaper.set_line(it, "SOFFS", reaper._num(a - zero))
        reaper.set_line(it, "IGUID", reaper._guid())
        if reaper.get_line(it, "GUID"):
            reaper.set_line(it, "GUID", reaper._guid())
        reaper.set_line(it, "NAME", sp.song.name or "untitled")
        vp = reaper.get_line(it, "VOLPAN") or ["VOLPAN", "1", "0", "1", "-1"]
        vp = list(vp)
        vp[1] = reaper._num(10 ** (vol / 20))
        reaper.set_line(it, "VOLPAN", *vp[1:])
        for fade in ("FADEIN", "FADEOUT"):           # no fades at the cuts
            f = reaper.get_line(it, fade)
            if f and len(f) > 2:
                f[2] = "0"
        new_items.append(it)
    first = next(k for k, c in enumerate(track.children) if c is items[0])
    track.children = [c for c in track.children if not any(c is i for i in items)]
    track.children[first:first] = new_items


# --- measuring what you hear: REAPER renders each track's processed output ---

STEM_SETTINGS = "19"           # stems of selected tracks (3), mono files for mono tracks (16)
STEM_CFG = "ZXZhdxAAAQ=="      # RENDER_CFG for 16-bit WAV
STEM_RATE = "11025"            # plenty for measuring loudness, 1/4 the temporary disk


def measure_levels(rpp_path: Path, project: Element, regions: list[Song],
                   tracks: list[Element], reaper_exe: Path, tmp: Path) -> dict[str, list[float]]:
    """Playing level per track per song, after the track's effects and fader.

    Renders every song of every track (mono, 11 kHz) from a copy of the project
    without per-song trim, measures them, and deletes the files."""
    import shutil
    import tempfile
    proj = reaper.number_regions(project)
    wanted = {id(t) for t in tracks}
    names = {}
    for k, (t, orig) in enumerate(zip(reaper.tracks(proj), reaper.tracks(project))):
        sel = id(orig) in wanted
        reaper.set_line(t, "SEL", "1" if sel else "0")
        if sel:
            names[f"t{k:02d}"] = reaper.track_name(orig)
            reaper.set_line(t, "NAME", f"t{k:02d}")     # simple, unique file names
        t.children = [c for c in t.children if not (isinstance(c, Element) and c.tag == TRIM_ENV)]
    out = Path(tempfile.mkdtemp(prefix="musicbiz-stems-", dir=tmp))
    reaper.set_line(proj, "RENDER_FILE", str(out), before="TRACK")
    reaper.set_line(proj, "RENDER_PATTERN", "$region-$track", before="TRACK")
    reaper.set_line(proj, "RENDER_RANGE", "3", "0", "0", "0", "1000", before="TRACK")
    reaper.set_line(proj, "RENDER_STEMS", STEM_SETTINGS, before="TRACK")
    reaper.set_line(proj, "RENDER_FMT", "0", "1", STEM_RATE, before="TRACK")
    cfg = next((c for c in proj.children if isinstance(c, Element) and c.tag == "RENDER_CFG"), None)
    if cfg is None:
        cfg = Element("RENDER_CFG", [], [])
        proj.children.insert(0, cfg)
    cfg.children = [[STEM_CFG]]
    tmp_rpp = rpp_path.with_name(f".{rpp_path.stem}.stems.RPP")   # beside it: relative media paths
    reaper.save(proj, tmp_rpp)
    try:
        try:
            r = subprocess.run([str(reaper_exe), "-nosplash", "-renderproject", str(tmp_rpp)],
                               capture_output=True, text=True, errors="replace", timeout=900)
        except subprocess.TimeoutExpired:
            raise RuntimeError("REAPER didn't finish rendering within 15 minutes "
                               "(is it showing a dialog?); stopped it") from None
        levels = {n: [] for n in names.values()}
        for k in range(1, len(regions) + 1):
            for short, name in names.items():
                f = out / f"{k:03d}-{short}.wav"
                if not f.exists():
                    raise RuntimeError(f"REAPER didn't render {f.name} (exit {r.returncode})\n"
                                       + r.stdout[-2000:] + r.stderr[-2000:])
                env = envelope_db(f)
                levels[name].append(float(np.percentile(env, 90)) if len(env) else -100.0)
        return levels
    finally:
        tmp_rpp.unlink(missing_ok=True)
        shutil.rmtree(out, ignore_errors=True)


def source_levels(rpp_path: Path, regions: list[Song], tracks: list[Element]) -> dict[str, list[float]]:
    """Playing level per track per song of the raw recordings (before effects)."""
    out = {}
    for t in tracks:
        f = Path(_source_file(_items(t)[0]))
        env = envelope_db(f if f.is_absolute() else rpp_path.parent / f)
        out[reaper.track_name(t)] = [playing_level(env, r) for r in regions]
    return out


# --- per-song levels: a "Trim Volume" envelope, applied after the effects ---

TRIM_ENV = "VOLENV3"


def trim_points(track: Element) -> list[tuple[float, float]]:
    env = next((c for c in track.children if isinstance(c, Element) and c.tag == TRIM_ENV), None)
    if env is None:
        return []
    return sorted((float(c[1]), float(c[2])) for c in env.children
                  if isinstance(c, list) and c and c[0] == "PT" and len(c) > 2)


def has_trim(track: Element) -> bool:
    return bool(trim_points(track))


def trim_db(track: Element, spans: list[Span]) -> list[float]:
    """Trim level (dB) at the middle of each span's song (0 where there's none)."""
    pts = trim_points(track)
    out = []
    for sp in spans:
        mid = (sp.song.start + sp.song.end) / 2
        v = next((v for t, v in reversed(pts) if t <= mid), pts[0][1] if pts else 1.0)
        out.append(round(20 * math.log10(v), 2) if v > 0 else -150.0)
    return out


def set_trim(track: Element, spans: list[Span], levels_db: list[float]) -> None:
    """One flat step per song: drag a song's segment of the line to change it."""
    old = next((c for c in track.children if isinstance(c, Element) and c.tag == TRIM_ENV), None)
    pts = [["PT", reaper._num(sp.start), reaper._num(round(10 ** (db / 20), 6)), "1"]
           for sp, db in zip(spans, levels_db)]
    env = Element(TRIM_ENV, [], [
        ["EGUID", reaper.get_line(old, "EGUID")[1] if old is not None and reaper.get_line(old, "EGUID")
         else reaper._guid()],
        ["ACT", "1", "-1"], ["VIS", "1", "1", "1"], ["LANEHEIGHT", "0", "0"], ["ARM", "0"],
        ["DEFSHAPE", "1", "-1", "-1"], *pts])
    if old is not None:
        track.children[next(k for k, c in enumerate(track.children) if c is old)] = env
    else:
        k = next((k for k, c in enumerate(track.children)
                  if isinstance(c, Element) and c.tag == "ITEM"), len(track.children))
        track.children.insert(k, env)
