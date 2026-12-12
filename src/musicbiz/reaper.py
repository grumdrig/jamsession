"""Building and reading REAPER .RPP projects.

A band's template.RPP carries everything that should persist between
sessions (tracks, FX chains, levels, sends, render settings). A session
project is the template plus media items pointing at the R16 WAVs and one
region per song.
"""
from __future__ import annotations

import copy
import math
import re
import uuid
from dataclasses import dataclass
from pathlib import Path

import rpp
from rpp import Element

from .config import Channel
from .detect import Song

REVERB_BUS = "Reverb"
SESSION_ONLY_TAGS = {"ITEM"}            # stripped from tracks by save-template
SESSION_ONLY_LINES = {"MARKER", "RENDER_FILE"}


def _guid() -> str:
    return "{" + str(uuid.uuid4()).upper() + "}"


def db_to_gain(db: float | None) -> float:
    return 0.0 if db is None or db == -math.inf else 10 ** (db / 20)


def _num(x: float) -> str:
    return f"{x:.10g}"


# --- generic element helpers -------------------------------------------------

def _is_line(child, key: str) -> bool:
    return isinstance(child, list) and child and child[0] == key


def get_line(el: Element, key: str) -> list | None:
    return next((c for c in el.children if _is_line(c, key)), None)


def set_line(el: Element, key: str, *values, before: str | None = None) -> None:
    """Replace the first `key` line, or insert it (before the first <before> element)."""
    line = [key, *map(str, values)]
    for i, c in enumerate(el.children):
        if _is_line(c, key):
            el.children[i] = line
            return
    if before:
        for i, c in enumerate(el.children):
            if isinstance(c, Element) and c.tag == before:
                el.children.insert(i, line)
                return
    el.children.append(line)


def tracks(project: Element) -> list[Element]:
    return [c for c in project.children if isinstance(c, Element) and c.tag == "TRACK"]


def track_name(track: Element) -> str:
    line = get_line(track, "NAME")
    return line[1] if line and len(line) > 1 else ""


def find_track(project: Element, name: str) -> Element | None:
    return next((t for t in tracks(project) if track_name(t) == name), None)


# --- template bootstrap ---------------------------------------------------

def new_track(name: str, volume_db: float = 0.0, pan: float = 0.0) -> Element:
    return Element("TRACK", [_guid()], [
        ["NAME", name],
        ["VOLPAN", _num(db_to_gain(volume_db)), _num(pan), "-1", "-1", "1"],
        ["MUTESOLO", "0", "0", "0"],
        ["NCHAN", "2"],
        ["MAINSEND", "1", "0"],
        ["TRACKID", _guid()],
    ])


def aux_recv(src_index: int, level_db: float) -> list:
    # AUXRECV src mode(0=post-fader) vol pan mute mono phase srcch dstch panlaw midi automode
    return ["AUXRECV", str(src_index), "0", _num(db_to_gain(level_db)), "0", "0", "0", "0",
            "0", "0", "-1:U", "0", "-1", ""]


def bootstrap_template(channels: list[Channel]) -> Element:
    """A plain starting template: named tracks, volume/pan, reverb bus + sends,
    and render settings (each region rendered as its own file named $region)."""
    proj = Element("REAPER_PROJECT", ["0.1", "7.0/musicbiz", "0"], [
        ["SAMPLERATE", "44100", "0", "0"],
        ["TEMPO", "120", "4", "4"],
        ["RENDER_PATTERN", "$region"],
        ["RENDER_FMT", "0", "2", "0"],        # stereo
        ["RENDER_RANGE", "3", "0", "0", "0", "1000"],  # bounds: all project regions, no tail
        ["RENDER_ADDTOPROJ", "0"],
        ["RENDER_STEMS", "0"],
        ["RENDER_DITHER", "0"],
    ])
    for ch in channels:
        proj.children.append(new_track(ch.name, ch.volume_db, ch.pan))
    sends = [(i, ch.reverb_db) for i, ch in enumerate(channels) if ch.reverb_db is not None]
    if sends:
        # Muted until a reverb plugin is added; otherwise the sends would just
        # add a dry copy of each track to the mix.
        bus = new_track(REVERB_BUS)
        set_line(bus, "MUTESOLO", "1", "0", "0")
        bus.children.extend(aux_recv(i, db) for i, db in sends)
        proj.children.append(bus)
    return proj


# --- session generation ---------------------------------------------------

@dataclass
class TrackSource:
    channel: Channel
    file: Path          # path as it should be written into the project
    length: float
    position: float = 0.0   # where on the timeline it starts


# m4a/AAC plays through REAPER's video decoder (that's what REAPER itself writes)
_SOURCE_TYPES = {".flac": "FLAC", ".mp3": "MP3", ".ogg": "VORBIS", ".opus": "OPUS",
                 ".m4a": "VIDEO", ".mp4": "VIDEO", ".aac": "VIDEO", ".caf": "VIDEO"}


def source_type(file) -> str:
    """REAPER's media source type for a file (a WAVE source can't play FLAC)."""
    return _SOURCE_TYPES.get(Path(file).suffix.lower(), "WAVE")


def media_item(src: TrackSource) -> Element:
    return Element("ITEM", [], [
        ["POSITION", _num(src.position)],
        ["LENGTH", _num(src.length)],
        ["LOOP", "0"],
        ["IGUID", _guid()],
        ["NAME", src.file.name],
        ["SOFFS", "0"],
        Element("SOURCE", [source_type(src.file)], [["FILE", str(src.file)]]),
    ])


def region_lines(songs: list[Song]) -> list[list]:
    lines = []
    for i, s in enumerate(songs, 1):
        lines.append(["MARKER", str(i), _num(s.start), s.name, "1"])
        lines.append(["MARKER", str(i), _num(s.end), "", "1"])
    return lines


# Automation envelopes: VOLENV2, PANENV2, AUXVOLENV, PARMENV (FX parameters),
# MASTERVOLENV2, POOLEDENV (automation items) ... but not TEMPOENVEX (tempo map).
_AUTOMATION = re.compile(r"ENV\d*$")


def _strip_automation(el: Element) -> None:
    el.children = [c for c in el.children
                   if not (isinstance(c, Element) and _AUTOMATION.search(c.tag))]
    for c in el.children:
        if isinstance(c, Element):
            _strip_automation(c)


def strip_session(project: Element) -> Element:
    """Remove media items, regions/markers, the render path and all automation
    (it's timed to one session's songs); keep everything else."""
    proj = copy.deepcopy(project)
    proj.children = [c for c in proj.children
                     if not (isinstance(c, list) and c and c[0] in SESSION_ONLY_LINES)]
    for t in tracks(proj):
        t.children = [c for c in t.children
                      if not (isinstance(c, Element) and c.tag in SESSION_ONLY_TAGS)]
    _strip_automation(proj)
    return proj


def build_session(template: Element, sources: list[TrackSource], songs: list[Song],
                  render_dir: Path) -> tuple[Element, list[str]]:
    """Return (project, warnings)."""
    proj = strip_session(template)
    warnings = []
    for src in sources:
        tr = find_track(proj, src.channel.name)
        if tr is None:
            warnings.append(f"template has no track {src.channel.name!r}; added a plain one")
            tr = new_track(src.channel.name, src.channel.volume_db, src.channel.pan)
            proj.children.append(tr)  # append keeps existing AUXRECV indices valid
        tr.children.append(media_item(src))
    used = {s.channel.name for s in sources}
    for t in tracks(proj):
        name = track_name(t)
        if name not in used and not _is_bus(t):
            warnings.append(f"template track {name!r} has no recording in this session")
    set_line(proj, "RENDER_FILE", str(render_dir), before="TRACK")
    set_line(proj, "RENDER_PATTERN", "$region", before="TRACK")
    rl = region_lines(songs)
    first_track = next((i for i, c in enumerate(proj.children)
                        if isinstance(c, Element) and c.tag == "TRACK"), len(proj.children))
    proj.children[first_track:first_track] = rl
    return proj, warnings


def _is_bus(track: Element) -> bool:
    """A track that receives sends (a bus) is not expected to have a recording."""
    return get_line(track, "AUXRECV") is not None


# --- reading back ---------------------------------------------------------

def read_regions(project: Element) -> list[Song]:
    """Regions from MARKER lines (pairs sharing an index with the region flag set)."""
    starts: dict[str, Song] = {}
    out = []
    for c in project.children:
        if not _is_line(c, "MARKER") or len(c) < 5:
            continue
        try:
            flags = int(c[4])
        except ValueError:
            continue
        if not flags & 1:
            continue
        idx, pos, name = c[1], float(c[2]), c[3]
        if idx in starts:
            s = starts.pop(idx)
            s.end = pos
            out.append(s)
        else:
            starts[idx] = Song(pos, pos, name)
    return sorted(out, key=lambda s: s.start)


def number_regions(project: Element) -> Element:
    """Copy of the project with each region renamed to its timeline position
    ("001", "002", ...), so rendered $region filenames map back unambiguously."""
    proj = copy.deepcopy(project)
    starts: dict[str, list] = {}
    for c in proj.children:
        if _is_line(c, "MARKER") and len(c) >= 5 and c[4].isdigit() and int(c[4]) & 1:
            starts.setdefault(c[1], c)   # first line of a region pair is its start
    for n, line in enumerate(sorted(starts.values(), key=lambda l: float(l[2])), 1):
        line[3] = f"{n:03d}"
    return proj


def track_files(project: Element) -> list[str]:
    """Media file paths of every item in the project, in track order, de-duplicated."""
    out = []
    for t in tracks(project):
        for item in (c for c in t.children if isinstance(c, Element) and c.tag == "ITEM"):
            for src in (c for c in item.children if isinstance(c, Element) and c.tag == "SOURCE"):
                line = get_line(src, "FILE")
                if line and len(line) > 1 and line[1] not in out:
                    out.append(line[1])
    return out


_MONO_RE = re.compile(r"MONO-(\d{3})\.\w+$", re.IGNORECASE)


def track_channels(project: Element, channel_of=None) -> dict[int, str]:
    """R16 channel -> track name, from which MONO-NNN file (WAV or FLAC) each track's items play.
    channel_of(file path) gives a file's channel (from the R16's track table)
    when it knows it; otherwise MONO-NNN is channel NNN."""
    out: dict[int, str] = {}
    for t in tracks(project):
        for item in (c for c in t.children if isinstance(c, Element) and c.tag == "ITEM"):
            for src in (c for c in item.children if isinstance(c, Element) and c.tag == "SOURCE"):
                line = get_line(src, "FILE")
                m = _MONO_RE.search(line[1]) if line and len(line) > 1 else None
                if m:
                    ch = channel_of(line[1]) if channel_of else None
                    ch = int(m.group(1)) if ch is None else ch
                    if ch in out and out[ch] != track_name(t):
                        raise ValueError(f"R16 channel {ch} is used on two tracks: "
                                         f"{out[ch]!r} and {track_name(t)!r}")
                    out[ch] = track_name(t)
    return out


def load(path: Path) -> Element:
    with open(path, encoding="utf-8", errors="surrogateescape") as f:
        return rpp.load(f)


def save(project: Element, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(rpp.dumps(project), encoding="utf-8", errors="surrogateescape")
    tmp.replace(path)
