"""A published album folder on snowmound.com: its MP3s and album.json.

The site (list.js there) orders an album's songs by the disc-track number at
the start of each filename ("08 Red.mp3", "1-08 Red.mp3"), then by filename,
except for songs album.json places at a track number:
    {"title": "...", "songs": [{"file": "01 Red.mp3", "track": 3}, ...]}
Song titles come from the MP3s' title tags, so filenames only need to be
unique and carry the number.
"""
from __future__ import annotations

import datetime as dt
import json
import posixpath
import re
from pathlib import Path

ALBUM_JSON = "album.json"

_TRACK = re.compile(r"^(?:(\d{1,2})-)?(\d+)\.? (.+)")


def parse_track(filename: str) -> tuple[int | None, int | None]:
    """(disc, track) from a filename, as list.js reads it."""
    m = _TRACK.match(Path(filename).stem)
    if not m:
        return None, None
    return (int(m[1]) if m[1] else None), int(m[2])


def site_order(names: list[str]) -> list[str]:
    """The order list.js puts files in without album.json placements."""
    def key(n):
        disc, track = parse_track(n)
        return (track is None, disc or 1, track or 0, n)
    return sorted(names, key=key)


def wanted_order(files: dict[str, str]) -> list[str]:
    """files: filename -> session. Sessions one after another (by disc, then
    session name, which starts with its date), each in its own track order."""
    def key(n):
        disc, track = parse_track(n)
        return (disc or 1, files[n], track or 0, n)
    return sorted(files, key=key)


_FOLDER_DATE = re.compile(r"^(?:(\d{4})-(\d{2})-(\d{2})|(\d{2})-(\d{2})-(\d{2})|(\d{4}))")


def folder_date(name: str) -> dt.date | None:
    """The date list.js reads from an album folder's name when album.json has
    none: YYYY-MM-DD, YY-MM-DD or YYYY at the start."""
    m = _FOLDER_DATE.match(name.replace("_", " "))
    if not m:
        return None
    try:
        if m[1]:
            return dt.date(int(m[1]), int(m[2]), int(m[3]))
        if m[4]:
            yy = int(m[4])
            return dt.date(yy + (2000 if yy < 50 else 1900), int(m[5]), int(m[6]))
        return dt.date(int(m[7]), 1, 1)
    except ValueError:
        return None


def read_config(folder: Path) -> dict:
    p = folder / ALBUM_JSON
    if not p.exists():
        return {}
    try:
        config = json.loads(p.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        raise ValueError(f"{p}: {e}") from None
    if not isinstance(config, dict):
        raise ValueError(f"{p}: not a JSON object")
    return config


def update_config(config: dict, files: dict[str, str], title: str | None,
                  existing: set[str], date: dt.date | None = None,
                  folder: str = "", notes: str | list[str] | None = None) -> dict:
    """album.json after a publish. files: the folder's MP3s from musicbiz
    (filename -> session); existing: every file in the folder.

    Sets the title and notes if given, and the date to the session's date if
    that's newer than the album's date (album.json's, else the one list.js
    reads from the folder name; one that isn't YYYY-MM-DD is left alone). publish
    owns the placement of its own files: entries for them (or for files no
    longer there) are replaced by explicit track numbers when the filenames
    alone would put the sessions' songs out of order, e.g. two sessions both
    numbered from 01. Other entries and keys are kept."""
    config = dict(config)
    if title:
        config["title"] = title
    if notes:
        config["notes"] = notes
    if date:
        try:
            old = dt.date.fromisoformat(str(config["date"])) if "date" in config \
                else folder_date(folder)
        except ValueError:
            old = date
        if old is None or date > old:
            config["date"] = date.isoformat()

    def ours_or_gone(entry) -> bool:
        f = entry if isinstance(entry, str) else entry.get("file", "") if isinstance(entry, dict) else ""
        f = posixpath.normpath(str(f))
        if "/" in f:                      # another album's song
            return False
        if not posixpath.splitext(f)[1]:
            f += ".mp3"
        return f in files or f not in existing

    songs = [e for e in config.get("songs", []) if not ours_or_gone(e)]
    order = wanted_order(files)
    if order != site_order(list(files)):
        songs += [{"file": n, "track": k} for k, n in enumerate(order, 1)]
    if songs:
        config["songs"] = songs
    else:
        config.pop("songs", None)
    return config


def config_text(folder: Path, config: dict) -> str | None:
    """album.json's new text, or None if it needn't be written (unchanged, or
    empty and there isn't one)."""
    p = folder / ALBUM_JSON
    if p.exists():
        if json.loads(p.read_text(encoding="utf-8")) == config:
            return None
    elif not config:
        return None
    return json.dumps(config, indent="\t", ensure_ascii=False) + "\n"


def write_config(folder: Path, config: dict) -> bool:
    """Write album.json if it changed. True if written."""
    text = config_text(folder, config)
    if text is not None:
        (folder / ALBUM_JSON).write_text(text, encoding="utf-8")
    return text is not None
