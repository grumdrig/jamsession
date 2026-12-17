"""JSON interface to the musicbiz code, for the Jam Session app.

    python -m musicbiz.helper <command>   < request.json   > response.json

The request is a JSON object on stdin; the response is a JSON object on stdout,
or {"error": "..."} with exit status 1. Progress messages go to stderr.
The band library is $JAMSESSION_LIBRARY (bands/, setups/).

Commands:
  bands    {} -> {bands: [{id, name, channels: [{channel, name, roles}]}], setups: [id]}
  describe {recordings: [dir]} -> session name and date, tracks (fast: no listening)
  analyze  {recordings: [dir], band: id|"none"|null, setup: id|"none"|null, guess: bool}
           -> the band, setup, session name and date, tracks, and detected songs
              with name guesses. Without a band (null), it's recognised from the
              songs; with "none", or if it isn't recognised, songs are found with
              the default settings and left unnamed.
  learn    {band, setup, group, tracks: [[{path, position, length, offset}]],
            songs: [{name, start, end}]} -> {learned: [name], skipped: [name]}
           Adds the songs to the band's library, replacing the group's earlier ones.
"""
from __future__ import annotations

import contextlib
import datetime as dt
import json
import sys
from pathlib import Path

import numpy as np

from . import cli, songs as songlib
from .audio import open_audio
from .config import HOME, Settings, _read_yaml, list_bands, list_setups, load_settings
from .r16 import TimelineAudio


class HelperError(Exception):
    pass


def cmd_bands(req: dict) -> dict:
    bands = []
    for b in list_bands():
        s = load_settings(b)
        publish = s.raw.get("publish_dir")
        bands.append({"id": b, "name": s.display_name,
                      "publish_dir": str(Path(publish).expanduser()) if publish else None,
                      "channels": [{"channel": c.channel, "name": c.name, "roles": list(c.roles)}
                                   for c in s.channels]})
    return {"bands": bands, "setups": list_setups()}


def _songs_json(songs, guesses) -> list[dict]:
    out = []
    for i, s in enumerate(songs):
        g = guesses[i] if i < len(guesses) else None
        level = g.level if g else "none"
        out.append({"start": round(s.start, 3), "end": round(s.end, 3),
                    "name": g.name if g and level != "none" else f"untitled {i + 1}",
                    "guess": level,
                    "cost": round(g.cost, 4) if g else None,
                    "margin": round(g.margin, 4) if g else None})
    return out


def _no_band_settings() -> Settings:
    """Global settings only: detection uses every track."""
    return Settings(band="", raw=_read_yaml(HOME / "config.yaml"), channels=[])


def _load(req: dict):
    dirs = [Path(d).expanduser() for d in req.get("recordings") or []]
    if not dirs:
        raise HelperError("no recordings given")
    return cli.load_recording(dirs)


def _describe(proj, settings) -> dict:
    channel_names = {c.channel: c.name for c in settings.channels} if settings else {}
    recorded = dt.date.fromtimestamp(proj.recorded) if proj.recorded else None
    name = cli.default_session_name(proj)
    parts = proj.parts or [(0.0, proj)]
    tracks = []
    for start, p in parts:
        for ch in sorted(p.files):
            tracks.append({"channel": ch, "name": channel_names.get(ch), "part_start": start,
                           "file": str(p.files[ch]), "duration": round(p.tracks[ch].duration, 3)})
    return {
        "session_name": name,
        "date": name[:10],
        "recorded": recorded.isoformat() if recorded else None,
        "r16_project": proj.name,
        "duration": round(proj.duration, 3),
        "parts": [{"start": s, "dir": str(p.root)} for s, p in parts],
        "tracks": tracks,
    }


def _progress(fraction: float) -> None:
    print(f"progress {fraction:.3f}", file=sys.stderr, flush=True)


def _guess(proj, settings, songs, progress) -> list:
    """cli.guess_names, reporting progress (0-1) as it goes."""
    lib = cli.song_library(settings)
    if not lib.songs():
        return []
    wavs = [proj.tracks[c.channel] for c in settings.channels if c.channel in proj.tracks]
    guesses = []
    for i, s in enumerate(songs):
        g = lib.guess(songlib.region_chroma(wavs, s.start, s.end))
        s.name = g.region_name(s.name)
        guesses.append(g)
        progress((i + 1) / len(songs))
    return guesses


def cmd_describe(req: dict) -> dict:
    return _describe(_load(req), None)


def cmd_analyze(req: dict) -> dict:
    proj = _load(req)
    setup = cli.choose_setup(proj, req.get("setup"))
    guess = req.get("guess", True)
    band = req.get("band")
    tried = []
    if band == "none":
        settings, band = _no_band_settings(), None
        songs, guesses = cli.detect_songs(proj, settings), []
    elif band:
        settings = load_settings(band, setup=setup)
        songs = cli.detect_songs(proj, settings)
        guesses = cli.guess_names(proj, settings, songs, quiet=True) if guess else []
    else:
        candidates = [s for s in (load_settings(b, setup=setup) for b in list_bands())
                      if cli.song_library(s).songs()]
        for k, s in enumerate(candidates):
            b = s.band
            print(f"listening for {s.display_name} songs ...", file=sys.stderr)
            # Progress lines ("progress 0.42") let the app show how far along it is:
            # finding the songs is about a third of each band's share, naming them the rest.
            share = 1 / len(candidates)
            sg = cli.detect_songs(proj, s)
            _progress((k + 0.3) * share)
            gs = _guess(proj, s, sg, lambda f, k=k: _progress((k + 0.3 + 0.7 * f) * share))
            tried.append({"band": b, "name": s.display_name,
                          "confident": sum(g.level == "confident" for g in gs),
                          "_": (s, sg, gs)})
        tried.sort(key=lambda t: -t["confident"])
        best = tried[0]["confident"] if tried else 0
        runner_up = tried[1]["confident"] if len(tried) > 1 else 0
        if tried and best >= 2 and best >= 2 * runner_up:
            settings, songs, guesses = tried[0]["_"]
            band = settings.band
        else:   # not recognised: find the songs with the default settings, no names
            settings, band = _no_band_settings(), None
            songs, guesses = cli.detect_songs(proj, settings), []
    for t in tried:
        t.pop("_")

    known = settings if band else None
    return {
        "band": band,
        "band_name": known.display_name if known else None,
        "setup": setup,
        "bands_tried": tried,
        **_describe(proj, known),
        "songs": _songs_json(songs, guesses),
    }


def cmd_learn(req: dict) -> dict:
    settings = load_settings(req["band"], setup=req.get("setup"))
    files = []
    for pieces in req.get("tracks") or []:
        ps = [(p["position"], p["length"], p.get("offset", 0.0), open_audio(Path(p["path"])))
              for p in pieces]
        if ps:
            files.append(TimelineAudio(ps))
    if not files:
        raise HelperError("no audio")
    lib = cli.song_library(settings)
    group = req["group"]
    lib.remove_group(group)
    learned, skipped = [], []
    for s in req.get("songs") or []:
        C = songlib.region_chroma(files, s["start"], s["end"])
        ok = lib.add(s["name"], f"{group}@{s['start']:.2f}", C, group=group)
        (learned if ok else skipped).append(s["name"])
    lib.prune_index()
    return {"learned": learned, "skipped": skipped}


def cmd_identify(req: dict) -> dict:
    """Which known songs a stretch of a session sounds like: the band's
    library's best matches (leaving out what was learned from this session,
    `exclude_group`), with the guess musicbiz would make."""
    settings = load_settings(req["band"], setup=req.get("setup"))
    files = []
    for pieces in req.get("tracks") or []:
        ps = [(p["position"], p["length"], p.get("offset", 0.0), open_audio(Path(p["path"])))
              for p in pieces]
        if ps:
            files.append(TimelineAudio(ps))
    if not files:
        raise HelperError("no audio")
    lib = cli.song_library(settings)
    exclude = req.get("exclude_group", "")
    C = songlib.region_chroma(files, req["start"], req["end"])
    ranked = lib.ranked(C, exclude)
    g = lib.guess(C, exclude)
    return {"matches": [{"name": n, "cost": round(c, 4)} for n, c in ranked[:int(req.get("count", 5))]],
            "guess": g.name if g.level != "none" else None, "level": g.level,
            "margin": round(g.margin, 4) if np.isfinite(g.margin) else None}


COMMANDS = {"bands": cmd_bands, "describe": cmd_describe, "analyze": cmd_analyze, "learn": cmd_learn,
            "identify": cmd_identify}


def main(argv: list[str] | None = None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 1 or argv[0] not in COMMANDS:
        print(json.dumps({"error": f"usage: helper {{{'|'.join(COMMANDS)}}} < request.json"}))
        return 2
    try:
        text = sys.stdin.read()
        req = json.loads(text) if text.strip() else {}
        with contextlib.redirect_stdout(sys.stderr):   # the CLI code prints progress
            result = COMMANDS[argv[0]](req)
        print(json.dumps(result))
        return 0
    except (HelperError, OSError, ValueError, KeyError) as e:
        print(json.dumps({"error": str(e) if not isinstance(e, KeyError) else f"missing {e}"}))
        return 1


if __name__ == "__main__":
    sys.exit(main())
