"""musicbiz command line."""
from __future__ import annotations

import argparse
import csv
import datetime as dt
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
import yaml

from . import album as albumlib, audio, balance, r16, reaper, songs as songlib, tags as tagslib
from .config import (BANDS_DIR, SETUPS_DIR, Settings, band_exists, list_bands, list_setups, load_settings,
                     parse_map, setup_exists, slugify, write_band)
from .detect import DetectParams, Song, find_songs, fmt_time
from .envelope import rms_envelope_db
from .r16 import R16Project, combine_projects, load_project

SESSION_META = "musicbiz.yaml"
AUDIO_EXTS = {".wav", ".mp3", ".flac", ".aif", ".aiff", ".m4a"}


def die(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


# --- detection ------------------------------------------------------------

def detect_songs(proj: R16Project, settings: Settings) -> list[Song]:
    det = settings.detection
    roles = set(det.pop("roles", None) or [])
    params = DetectParams.from_dict(det)
    chans = [c.channel for c in settings.channels
             if set(c.roles) & roles and c.channel in proj.tracks]
    if not chans:
        print(f"warning: no tracks with roles {sorted(roles)}; using all tracks", file=sys.stderr)
        chans = sorted(proj.tracks)
    all_envs = {c: rms_envelope_db(w, params.window_s) for c, w in proj.tracks.items()}
    envs = np.stack([all_envs[c] for c in chans])
    return find_songs(envs, params, proj.duration, np.stack(list(all_envs.values())))


def apply_setlist(songs: list[Song], setlist: Path) -> None:
    names = [l.strip() for l in setlist.read_text().splitlines()
             if l.strip() and not l.lstrip().startswith("#")]
    if len(names) != len(songs):
        print(f"warning: setlist has {len(names)} names but {len(songs)} songs were "
              "detected; names are assigned in order, check them in REAPER", file=sys.stderr)
    for i, (s, n) in enumerate(zip(songs, names), 1):
        s.name = n


def print_songs(songs: list[Song]) -> None:
    print(f"{len(songs)} songs:")
    for s in songs:
        print(f"  {s.name:24s} {fmt_time(s.start)} - {fmt_time(s.end)}  ({fmt_time(s.length).strip()})")


def song_library(settings: Settings) -> songlib.SongLibrary:
    cfg = settings.raw.get("songs") or {}
    return songlib.SongLibrary(settings.band_dir / "songs", songlib.NameRules.from_settings(cfg),
                               cfg.get("matching"))


def guess_names(proj: R16Project, settings: Settings, songs: list[Song],
                quiet: bool = False) -> list[songlib.Guess]:
    """Name detected songs from the band's song library, where it's sure enough."""
    lib = song_library(settings)
    if not lib.songs():
        return []
    wavs = [proj.tracks[c.channel] for c in settings.channels if c.channel in proj.tracks]
    if not quiet:
        print(f"matching against {sum(lib.songs().values())} known performances of "
              f"{len(lib.songs())} songs ...")
    guesses = []
    for s in songs:
        g = lib.guess(songlib.region_chroma(wavs, s.start, s.end))
        s.name = g.region_name(s.name)
        guesses.append(g)
    return guesses


def band_and_songs(a, proj: R16Project) -> tuple[Settings, list[Song]]:
    """Settings and detected (and named) songs. Without --band, try every band
    that has a song library and pick the one whose songs are recognised."""
    setup, overrides = choose_setup(proj, a.setup), parse_map(a.map)
    guess = not a.no_guess
    if a.band:
        settings = load_settings(a.band, overrides, setup=setup)
        songs = detect_songs(proj, settings)
        if guess and not a.setlist:
            guess_names(proj, settings, songs)
    else:
        if not guess:
            die("--no-guess needs --band (the band is recognised from its songs)")
        tried = []
        for band in list_bands():
            settings = load_settings(band, overrides, setup=setup)
            if not song_library(settings).songs():
                continue
            print(f"listening for {settings.display_name} songs ...")
            songs = detect_songs(proj, settings)
            guesses = guess_names(proj, settings, songs, quiet=True)
            confident = sum(g.level == "confident" for g in guesses)
            tried.append((confident, settings, songs))
        if not tried:
            die(f"no band has a song library yet; use --band ({', '.join(list_bands())})")
        tried.sort(key=lambda t: -t[0])
        best, runner_up = tried[0][0], (tried[1][0] if len(tried) > 1 else 0)
        summary = ", ".join(f"{s.display_name}: {n}" for n, s, _ in tried)
        if best < 2 or best < 2 * runner_up:
            die(f"can't tell which band this is (songs recognised: {summary}); use --band")
        _, settings, songs = tried[0]
        print(f"band: {settings.display_name} (songs recognised: {summary})")
    if a.setlist:
        apply_setlist(songs, a.setlist)
    return settings, songs


def write_songs_csv(songs: list[Song], path: Path) -> None:
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["name", "start_s", "end_s"])
        for s in songs:
            w.writerow([s.name, f"{s.start:.2f}", f"{s.end:.2f}"])


# --- commands ---------------------------------------------------------------

def load_recording(dirs: list[Path]) -> R16Project:
    """One R16 project folder, or several recorded one after another (a session
    that was interrupted), laid end to end."""
    projects = [load_project(d) for d in dirs]
    proj = combine_projects(projects)
    if proj.parts:
        print(f"combining {len(proj.parts)} recordings, one after another:")
        for start, p in proj.parts:
            print(f"  {fmt_time(start)}  {p.root.name} ({fmt_time(p.duration).strip()})")
    return proj


def cmd_detect(a) -> None:
    proj = load_recording(a.r16_dir)
    print(f"{proj.root} ({proj.name}): {len(proj.tracks)} tracks, {fmt_time(proj.duration).strip()}")
    settings, songs = band_and_songs(a, proj)
    print_songs(songs)


def _ensure_template(settings: Settings) -> reaper.Element:
    if not settings.template_path.exists():
        print(f"no template for {settings.profile_label} yet; creating {settings.template_path}")
        reaper.save(reaper.bootstrap_template(settings.channels), settings.template_path)
    return reaper.load(settings.template_path)


_MONTHS = {m: i for i, m in enumerate(
    ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"], 1)}
_MONTH = r"(jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\.?"
_DATE_PATTERNS = [  # (regex, (year, month, day) group numbers)
    (re.compile(r"(?<!\d)(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)"), (1, 2, 3)),                   # 2025-10-06
    (re.compile(rf"\b{_MONTH}\s+(\d{{1,2}})(?:st|nd|rd|th)?,?\s+(\d{{4}})\b", re.I), (3, 1, 2)),  # oct 6 2025
    (re.compile(rf"\b(\d{{1,2}})\s+{_MONTH}\s+(\d{{4}})\b", re.I), (3, 2, 1)),                   # 6 oct 2025
]


def date_in_name(text: str) -> tuple[dt.date, str] | None:
    """A date written in a folder name ("2025-10-06", "oct 6 2025", "sept 11, 2025"),
    and the text that matched."""
    for rx, (y, m, d) in _DATE_PATTERNS:
        for found in rx.finditer(text):
            month = found.group(m)
            month = int(month) if month.isdigit() else _MONTHS[month.lower()[:3]]
            try:
                return dt.date(int(found.group(y)), month, int(found.group(d))), found.group(0)
            except ValueError:
                continue
    return None


def default_session_name(proj: R16Project, label: str | None = None) -> str:
    """YYYY-MM-DD-<name>. The date is one written in the folder name, else when
    it was recorded. The name is --name, else a name set on the R16 itself
    (anything but its default PRJnnn), else a folder name you've given it (minus
    PROJnnn and the date); with none of those it's just the date. A --name that
    already starts with a date is used as is."""
    if label and re.match(r"\d{4}-\d{2}-\d{2}", label):
        return label
    in_name = date_in_name(proj.root.name)
    date = (in_name[0] if in_name else dt.date.fromtimestamp(proj.recorded)).isoformat()
    folder = proj.root.name.replace(in_name[1], " ") if in_name else proj.root.name
    folder = re.sub(r"^\s*PROJ\d+[a-z]?\b", "", folder, flags=re.I)
    folder = re.sub(r"\s+", " ", folder).strip(" -_,")
    if label:
        pass
    elif proj.name and not re.fullmatch(r"PRJ\d+", proj.name, re.IGNORECASE) \
            and proj.name != proj.root.name:
        label = proj.name
    elif folder:
        label = folder
    else:
        return date
    return label if label.startswith(date) else f"{date}-{label}"


def choose_setup(proj: R16Project, requested: str | None) -> str | None:
    """--setup wins ("none" = the band's usual setup); otherwise the first
    setup whose use_when matches this recording (e.g. track_count: 2)."""
    if requested:
        return None if requested.lower() == "none" else requested
    n = len(proj.track_files) or len(proj.tracks)
    for name in list_setups():
        rule = (yaml.safe_load((SETUPS_DIR / name / "setup.yaml").read_text()) or {}).get("use_when")
        if not rule:
            continue
        if "track_count" in rule and rule["track_count"] != n:
            continue
        if "tracks" in rule and sorted(rule["tracks"]) != sorted(proj.track_files):
            continue
        print(f"using setup {name!r} ({n} tracks recorded: "
              f"{', '.join(map(str, sorted(proj.track_files))) or '?'})")
        return name
    return None


def cmd_import(a) -> None:
    proj = load_recording(a.r16_dir)
    print(f"detecting songs in {proj.root} ...")
    settings, songs = band_and_songs(a, proj)
    name = default_session_name(proj, a.name)
    session_dir = settings.path("sessions_dir") / settings.band / name
    rpp_path = session_dir / f"{name}.RPP"
    if rpp_path.exists() and not a.force:
        die(f"{rpp_path} already exists (use --force to overwrite it and lose edits made in REAPER)")

    unmapped = sorted(set(proj.tracks) - {c.channel for c in settings.channels})
    if unmapped:
        print(f"warning: R16 tracks {unmapped} are not in the channel map of "
              f"{settings.profile_label}; skipped (add them to {settings.profile_file.name} "
              "or use --map NNN=name)", file=sys.stderr)

    print_songs(songs)

    session_dir.mkdir(parents=True, exist_ok=True)
    parts = proj.parts or [(0.0, proj)]
    sources = []
    for k, (start, part) in enumerate(parts, 1):
        # each part's tracks in their own folder (audio/1/, audio/2/): both have a MONO-000
        copies = audio.convert_recording(part.root, session_dir,
                                         subdir=str(k) if len(parts) > 1 else None)
        for ch in settings.channels:
            if ch.channel in part.tracks:
                sources.append(reaper.TrackSource(ch, copies[part.files[ch.channel].resolve()],
                                                  part.tracks[ch.channel].duration, start))

    template = _ensure_template(settings)
    project, warnings = reaper.build_session(template, sources, songs, session_dir / "render")
    for w in warnings:
        print(f"warning: {w}", file=sys.stderr)
    reaper.save(project, rpp_path)
    write_songs_csv(songs, session_dir / "songs.csv")
    update_session_meta(session_dir, {
        "band": settings.band, **({"setup": settings.setup} if settings.setup else {}),
        "session": name, "source": str(proj.root),
        **({"sources": [str(p.root) for _, p in parts]} if len(parts) > 1 else {}),
        "r16_project": proj.name,
        "audio": audio.AUDIO_DIR, "created": dt.datetime.now().isoformat(timespec="seconds")},
        remove=("copied_audio", "archived") + (() if settings.setup else ("setup",))
        + (() if len(parts) > 1 else ("sources",)))
    print(f"\nwrote {rpp_path}")
    bus = reaper.find_track(project, reaper.REVERB_BUS)
    mute = reaper.get_line(bus, "MUTESOLO") if bus is not None else None
    if mute and mute[1:2] == ["1"] \
            and not any(isinstance(c, reaper.Element) and c.tag == "FXCHAIN" for c in bus.children):
        print("note: the Reverb bus is muted and has no plugin. In REAPER, add a reverb "
              "(e.g. ReaVerbate) to it, unmute it, then run `musicbiz save-template` "
              "so future sessions get it.")
    if not a.keep_original:
        for _, part in parts:
            audio.trash_recording(part.root, settings.path("sessions_dir"))
    if a.open:
        subprocess.run(["open", str(rpp_path)], check=False)
    else:
        print(f'open it with:  open "{rpp_path}"')


def cmd_balance(a) -> None:
    """A per-song step on each track's Trim Volume (after the effects), set to
    bring each song back to the session's usual balance."""
    rpp_path = a.project.expanduser().resolve()
    if reaper_running():
        die("quit REAPER first (balance renders with it, and saving the project there "
            "afterwards would undo the change)")
    meta = _session_meta(rpp_path)
    settings = load_settings(a.band or meta.get("band"), setup=meta.get("setup"))
    project = reaper.load(rpp_path)
    regions = reaper.read_regions(project)
    if not regions:
        die(f"{rpp_path} has no regions")
    region_tags(regions)          # stop on bad tags before the slow part
    tracks = [t for t in reaper.tracks(project) if balance._items(t)]
    length = max(balance._num(i, "POSITION") + balance._num(i, "LENGTH")
                 for t in tracks for i in balance._items(t))
    spans = balance.song_spans(regions, length)
    first = not any(balance.has_trim(t) for t in tracks)
    names = [reaper.track_name(t) for t in tracks]
    adjust = {n: [0.0] * len(regions) for n in names}
    measured = not a.flat and (first or a.redo)
    if measured:
        print(f"measuring {len(tracks)} tracks after their effects "
              "(REAPER renders every song; about a minute) ...")
        exe = Path(settings.raw["reaper_path"]).expanduser()
        try:
            levels = balance.measure_levels(rpp_path, project, regions, tracks, exe,
                                            Path(tempfile.gettempdir()))
        except RuntimeError as e:
            die(str(e))
        adjust = balance.balance(levels, regions, balance.source_levels(rpp_path, regions, tracks))

    def report():
        for k, r in enumerate(regions):
            changes = [f"{n} {adjust[n][k]:+.1f}" for n in names if adjust[n][k]]
            if changes:
                print(f"  {r.name}: {', '.join(changes)} dB")
        if measured and not any(any(v) for v in adjust.values()):
            print("  every song is already close to the session's balance")

    if a.dry_run:
        report()
        print("(dry run: nothing changed)")
        return
    for n, t in zip(names, tracks):
        now = balance.trim_db(t, spans)
        if a.redo:
            trims = adjust[n]
        elif first:
            trims = [c + d for c, d in zip(now, adjust[n])]
        else:
            trims = now          # keep the levels already set; songs may have moved
        balance.set_trim(t, spans, trims)
    backup = rpp_path.parent / "Backups" / f"{rpp_path.stem}-before-balance-" \
        f"{dt.datetime.now():%Y%m%d-%H%M%S}.rpp-bak"
    backup.parent.mkdir(exist_ok=True)
    shutil.copy2(rpp_path, backup)
    reaper.save(project, rpp_path)
    if measured:
        print(f"balanced {len(tracks)} tracks over {len(spans)} songs")
    else:
        print(f"set per-song steps on {len(tracks)} tracks for {len(spans)} songs"
              + ("" if first or a.flat else " (kept the levels already set)"))
    report()
    print("each track's Trim Volume line has a step per song: drag a song's segment up or down")
    if a.open:
        subprocess.run(["open", str(rpp_path)], check=False)


def reaper_running() -> bool:
    return subprocess.run(["pgrep", "-x", "REAPER"], capture_output=True).returncode == 0


def cmd_archive(a) -> None:
    """Move an older session's audio into its folder as FLAC, then trash the R16 folder."""
    rpp_path = a.project.expanduser().resolve()
    session_dir = rpp_path.parent
    meta = _session_meta(rpp_path)
    settings = load_settings(a.band or meta.get("band"), setup=meta.get("setup"))
    if reaper_running():
        die("quit REAPER first (saving this project there afterwards would undo the change)")
    project = reaper.load(rpp_path)
    wavs = [p for p in audio.media_paths(rpp_path) if p.suffix.lower() == ".wav"]
    roots = {p.parent.parent for p in wavs if p.parent.name.upper() == "AUDIO"}
    if wavs and (len(roots) != 1 or not all(p.is_relative_to(next(iter(roots))) for p in wavs)):
        die("expected the project's WAVs to all come from one R16 folder (<folder>/AUDIO/...)")
    if wavs:
        root = roots.pop()
        if not root.is_dir():
            die(f"{root} is missing")
        flacs = audio.convert_recording(root, session_dir)
        missing = [p for p in wavs if p not in flacs]
        if missing:
            die(f"not converted: {', '.join(map(str, missing))}")
        backup = session_dir / "Backups" / f"{rpp_path.stem}-before-archive.rpp-bak"
        backup.parent.mkdir(exist_ok=True)
        shutil.copy2(rpp_path, backup)
        n = audio.repoint(project, flacs, session_dir)
        reaper.save(project, rpp_path)
        update_session_meta(session_dir, {"audio": audio.AUDIO_DIR,
                                          "archived": dt.datetime.now().isoformat(timespec="seconds")},
                            remove=("copied_audio",))
        print(f"{rpp_path.name} now plays {n} FLAC files from {session_dir / audio.AUDIO_DIR}")
    else:
        root = Path(meta["source"]) if meta.get("source") else None
        print("this session already plays its own FLAC files")
    if root and root.is_dir() and not a.keep_original:
        audio.trash_recording(root, settings.path("sessions_dir"))


def update_session_meta(session_dir: Path, changes: dict, remove: tuple[str, ...] = ()) -> None:
    """Set/remove the tool's own top-level keys in musicbiz.yaml, editing just
    those lines so everything else (notes, comments, formatting) is kept."""
    path = session_dir / SESSION_META
    lines = path.read_text().splitlines() if path.exists() else []
    key_at = lambda k: next((i for i, l in enumerate(lines) if re.match(rf"{re.escape(k)}:(\s|$)", l)), None)
    for k in remove:
        i = key_at(k)
        if i is not None:
            del lines[i]
    last = -1
    for k, v in changes.items():
        line = yaml.safe_dump({k: v}, sort_keys=False, width=float("inf"),
                              default_flow_style=isinstance(v, list)).rstrip("\n")
        if isinstance(v, list):                       # {k: [a, b]} -> k: [a, b]
            line = line[1:-1]
        assert "\n" not in line, line
        i = key_at(k)
        if i is None:
            # new keys go after the tool's other keys, before the user's notes
            i = last + 1 if last >= 0 else len(lines)
            lines.insert(i, line)
        else:
            lines[i] = line
        last = max(last, i)
    path.write_text("\n".join(lines) + "\n")


def session_title(meta: dict, session_dir: Path) -> str:
    """The session's album name, for the MP3s' album tag: `title` in
    musicbiz.yaml if you've set one, else its publish folder's name."""
    return str(meta.get("title") or publish_folder(meta, session_dir)).strip()


def publish_folder(meta: dict, session_dir: Path) -> str:
    """The folder `publish` puts the MP3s in: `destination` in musicbiz.yaml
    (several sessions can share one), else the session name."""
    return str(meta.get("destination") or meta.get("session") or session_dir.name).strip()


def session_disc(meta: dict, session_dir: Path) -> int | None:
    """`disc` in musicbiz.yaml: MP3s are numbered disc-track, e.g. "2-08"."""
    disc = meta.get("disc")
    if disc is None:
        return None
    if isinstance(disc, bool) or not isinstance(disc, int) or not 1 <= disc <= 99:
        die(f"{session_dir / SESSION_META}: disc should be a number from 1 to 99, not {disc!r}")
    return disc


def session_id(band: str, meta: dict, session_dir: Path) -> str:
    """What MP3s are tagged with to say which session they're from: band/session."""
    return f"{band}/{meta.get('session') or session_dir.name}"


def _session_meta(rpp_path: Path) -> dict:
    p = rpp_path.parent / SESSION_META
    return yaml.safe_load(p.read_text()) if p.exists() else {}


def cmd_render(a) -> None:
    rpp_path = a.project.expanduser().resolve()
    meta = _session_meta(rpp_path)
    settings = load_settings(a.band or meta.get("band"), setup=meta.get("setup"))
    session = str(meta.get("session") or rpp_path.stem)
    album = session_title(meta, rpp_path.parent)
    sid = session_id(settings.band, meta, rpp_path.parent)
    disc = session_disc(meta, rpp_path.parent)
    project = reaper.load(rpp_path)
    regions = reaper.read_regions(project)
    if not regions:
        die(f"{rpp_path} has no regions")
    tags = region_tags(regions)
    untitled = [t.title for t in tags if t.render and (not t.title or t.title.startswith("untitled"))]
    if untitled:
        print(f"warning: {len(untitled)} regions still unnamed", file=sys.stderr)
    unsure = [r.name for r, t in zip(regions, tags) if t.maybe and t.render]
    if unsure and not a.force:
        die(f"unconfirmed names: {', '.join(unsure)}\n"
            "fix them in REAPER (and save), or render anyway with --force")
    render_dir = rpp_path.parent / "render"

    if not a.skip_reaper:
        exe = Path(settings.raw["reaper_path"]).expanduser()
        if not exe.exists():
            die(f"REAPER not found at {exe} (set reaper_path in config.yaml)")
        render_dir.mkdir(exist_ok=True)
        for f in render_dir.iterdir():
            if f.suffix.lower() in AUDIO_EXTS:   # hidden ones too: macOS's "._001.wav"
                f.unlink()
        # Render a copy whose regions are named by position, so songs played
        # twice (same name) and REAPER's filename sanitising can't confuse us.
        tmp = rpp_path.with_name(f".{rpp_path.stem}.render.RPP")
        numbered = reaper.number_regions(project)
        reaper.set_line(numbered, "RENDER_FILE", str(render_dir), before="TRACK")
        reaper.set_line(numbered, "RENDER_PATTERN", "$region", before="TRACK")
        # Always every region, from the master mix, whatever the project's
        # render dialog was last set to (e.g. "selected regions").
        rng = reaper.get_line(numbered, "RENDER_RANGE") or ["RENDER_RANGE", "3", "0", "0", "0", "1000"]
        reaper.set_line(numbered, "RENDER_RANGE", "3", *rng[2:], before="TRACK")
        reaper.set_line(numbered, "RENDER_STEMS", "0", before="TRACK")
        reaper.save(numbered, tmp)
        print(f"rendering {len(regions)} regions with REAPER ...")
        try:
            try:
                r = subprocess.run([str(exe), "-nosplash", "-renderproject", str(tmp)],
                                   capture_output=True, text=True, errors="replace", timeout=1800)
            except subprocess.TimeoutExpired:
                die("REAPER didn't finish rendering within 30 minutes (is it showing a dialog?)")
            if r.returncode != 0:
                print(r.stdout[-4000:] + r.stderr[-4000:], file=sys.stderr)
                die(f"REAPER exited with code {r.returncode}")
        finally:
            tmp.unlink(missing_ok=True)

    rendered = {f.stem: f for f in audio.listdir(render_dir)
                if f.suffix.lower() in AUDIO_EXTS}
    if not rendered:
        die(f"no rendered files in {render_dir}")

    out_dir = rpp_path.parent / "mp3"
    out_dir.mkdir(parents=True, exist_ok=True)
    quality = str((settings.raw.get("mp3") or {}).get("quality", 2))
    artist = settings.display_name
    titles = song_titles([t.title for t in tags])
    done, written = [], set()
    skipped, missing = [], []
    for n, (region, title, t) in enumerate(zip(regions, titles, tags), 1):
        f = rendered.pop(f"{n:03d}", None)
        if not t.render:
            # "#x": not exported (but still counts for numbering)
            skipped.append(region.name)
            if f is not None:
                done.append(f)
            continue
        if f is None:
            missing.append(f"{n:02d} {region.name}")
            continue
        number = f"{disc}-{n:02d}" if disc else f"{n:02d}"
        dest = out_dir / f"{number} {_safe_filename(title)}.mp3"
        codec = ["-c:a", "copy"] if f.suffix.lower() == ".mp3" else \
            ["-c:a", "libmp3lame", "-q:a", quality]
        tags = ["-metadata", f"title={title}", "-metadata", f"artist={artist}",
                "-metadata", f"album={album}", "-metadata", f"track={n}/{len(regions)}",
                "-metadata", f"{audio.SESSION_TAG}={sid}",
                *(["-metadata", f"disc={disc}"] if disc else [])]
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", str(f),
                        "-map_metadata", "-1", *codec, *tags, "-id3v2_version", "3", str(dest)],
                       check=True)
        done.append(f)
        written.add(dest.name)
        print(f"  {dest.name}")
    for f in rendered.values():
        print(f"warning: rendered file {f.name} doesn't match any region; ignored", file=sys.stderr)
    if not a.keep_render:
        for f in done:
            f.unlink()
    # Remove MP3s left over from an earlier render of this session (e.g. a
    # region was renamed), so the folder matches the project.
    if skipped:
        print(f"  not exported: {', '.join(skipped)}")
    if len(done) == len(regions):
        for old in audio.listdir(out_dir, "*.mp3"):
            if old.name not in written:
                old.unlink()
                print(f"  removed old {old.name}")
    if missing:
        die(f"REAPER didn't render: {', '.join(missing)}\n"
            "old MP3s were left in place and nothing was learned")
    print(f"done: {len(written)} songs in {out_dir}")
    learn_session(rpp_path, settings, session, project)
    if a.publish:
        publish_session(rpp_path.parent, a.band)
    elif settings.raw.get("publish_dir"):
        print(f"to publish them:  ./musicbiz publish {shlex.quote(_rel(rpp_path.parent))}")


def _rel(p: Path) -> str:
    try:
        return str(p.relative_to(Path.cwd()))
    except ValueError:
        return str(p)


def cmd_publish(a) -> None:
    target = a.session.expanduser().resolve()
    publish_session(target.parent if target.suffix.lower() == ".rpp" else target, a.band,
                    dry_run=a.dry_run, metadata_only=a.metadata_only)


def publish_session(session_dir: Path, band: str | None = None, dry_run: bool = False,
                    metadata_only: bool = False) -> None:
    """Move a session's MP3s to the band's publish_dir/<destination>,
    replacing the ones it published there before (only MP3s tagged with this
    session are ever trashed), and keep the folder's album.json up to date.
    Several sessions can share a folder; any MP3 there without a session tag
    stops the publish. Published MP3s are never changed (the site hashes
    them), though another session's publish may move them in album.json.
    dry_run: check everything and say what would happen, changing nothing.
    metadata_only: just bring album.json up to date with the session's settings,
    leaving the MP3s (published and not) where they are."""
    if not (session_dir / SESSION_META).exists():
        die(f"{session_dir} isn't a session folder (no {SESSION_META})")
    meta = yaml.safe_load((session_dir / SESSION_META).read_text()) or {}
    settings = load_settings(band or meta.get("band"), setup=meta.get("setup"))
    if not settings.raw.get("publish_dir"):
        die(f"no publish_dir for {settings.display_name!r}: add one to {settings.profile_file}")
    root = Path(settings.raw["publish_dir"]).expanduser()
    if not root.is_dir():
        die(f"{root} doesn't exist (is the drive connected? or fix publish_dir in "
            f"{settings.profile_file})")
    src = session_dir / "mp3"
    mp3s = [] if metadata_only else audio.listdir(src, "*.mp3")
    if not mp3s and not metadata_only:
        die(f"no MP3s in {src}: render the session first")
    dest = root / _safe_filename(publish_folder(meta, session_dir))
    mine = session_id(settings.band, meta, session_dir)
    old, others, untagged = [], {}, []
    for f in audio.listdir(dest, "*.mp3"):
        sid = audio.mp3_session(f)
        if sid == mine:
            old.append(f)
        elif sid:
            others[f.name] = sid
        else:
            untagged.append(f)
    if untagged:
        die(f"{dest} has MP3s without a {audio.SESSION_TAG} tag, so it can't tell whose they "
            f"are: {', '.join(f.name for f in untagged)}\nmove them away first; nothing was published")
    if metadata_only and not old:
        die(f"this session has nothing published in {dest}, so it has no album.json to update")
    # Same name as another session's MP3: add this session's name (the site
    # takes titles from the tags, so only the number at the start matters).
    session = str(meta.get("session") or session_dir.name)
    names = {}
    for f in mp3s:
        name = f.name if f.name not in others else \
            f"{f.stem} ({_safe_filename(session)}){f.suffix}"
        if name in others or name in names.values():
            die(f"{dest} already has {name} from {others.get(name, 'this session')}; "
                "nothing was published")
        names[f] = name
    try:
        config = albumlib.read_config(dest)
    except ValueError as e:
        die(f"{e}\nfix it first; nothing was published")
    title = str(meta["title"]).strip() if meta.get("title") else None
    notes = meta.get("notes")       # a string, or a list of paragraphs (as album.json takes)
    notes = [str(n).strip() for n in notes] if isinstance(notes, list) else \
        str(notes).strip() if notes else None
    if metadata_only:               # this session's published MP3s stay
        files = {**others, **{f.name: mine for f in old}}
        after = {p.name for p in dest.iterdir()}
    else:
        files = {**others, **{n: mine for n in names.values()}}
        after = ({p.name for p in dest.iterdir()} if dest.is_dir() else set()) \
            - {f.name for f in old} | set(names.values())
    found = date_in_name(session)
    new = albumlib.update_config(config, files, title, after,
                                 found[0] if found else None, dest.name, notes)
    album_text = albumlib.config_text(dest, new)

    remarks = []
    renamed = [(f.name, n) for f, n in names.items() if n != f.name]
    if title and config.get("title") not in (None, title):
        remarks.append(f"album title was {config['title']!r}, now {title!r}")
    if notes and config.get("notes") not in (None, notes):
        remarks.append(f"album notes replaced (they were: {config['notes']!r})")
    if not found:
        remarks.append(f"no date in the session name {session!r}, so the album date isn't updated")
    placed = sum(1 for e in new.get("songs", []) if isinstance(e, dict) and e.get("file") in files)
    album_note = f"{albumlib.ALBUM_JSON}" + (
        f" (sets the order of {placed} songs from {len(set(files.values()))} sessions)" if placed else "")

    if metadata_only:
        for n in remarks:
            print(f"note: {n}", file=sys.stderr)
        if album_text is None:
            print(f"{dest / albumlib.ALBUM_JSON}: no change")
        elif dry_run:
            print(f"dry run: would write {dest / album_note}:")
            print("    " + album_text.rstrip("\n").replace("\n", "\n    "))
            print("nothing was changed")
        else:
            albumlib.write_config(dest, new)
            print(f"updated {dest / album_note} (no MP3s moved)")
        return

    if dry_run:
        print(f"dry run: would publish {len(mp3s)} songs to {dest}"
              + ("" if dest.is_dir() else " (a new folder)"))
        if old:
            print(f"  to the Trash (published there before by this session): "
                  f"{', '.join(f.name for f in old)}")
        print(f"  move in: {', '.join(names.values())}")
        for a, b in renamed:
            print(f"  {a} would be named {b}: another session has a {a}")
        if others:
            print(f"  left alone: {len(others)} MP3s from {', '.join(sorted(set(others.values())))}")
        for n in remarks:
            print(f"  note: {n}")
        if album_text is None:
            print(f"  {albumlib.ALBUM_JSON}: no change")
        else:
            print(f"  would write {album_note}:")
            print("    " + album_text.rstrip("\n").replace("\n", "\n    "))
        print("nothing was changed")
        return

    for f in old:                  # an earlier publish of this session
        audio.move_to_trash(f)
    dest.mkdir(exist_ok=True)
    for f, name in names.items():
        shutil.move(str(f), dest / name)
        # readable by the web server: the exFAT sessions drive makes every
        # file rwx------, and a move carries that along (contents unchanged)
        (dest / name).chmod(0o644)
    if not any(src.iterdir()):
        src.rmdir()
    print(f"published {len(mp3s)} songs to {dest}"
          + (f" (the {len(old)} MP3s published there before are in the Trash)" if old else ""))
    if renamed:
        print(f"  renamed to not clash with another session's: {', '.join(b for _, b in renamed)}")
    for n in remarks:
        print(f"note: {n}", file=sys.stderr)
    if albumlib.write_config(dest, new):
        print(f"  updated {album_note}")


def learn_session(rpp_path: Path, settings: Settings, session: str,
                  project: reaper.Element | None = None) -> None:
    """Add this session's named songs to the band's library (replacing any
    earlier copy of this session). Unconfirmed names ('Red?', 'untitled 3')
    and non-songs are skipped."""
    project = project or reaper.load(rpp_path)
    files = []
    for t in reaper.tracks(project):       # each track read through its items' positions
        try:
            tl = audio.track_audio(t, rpp_path.parent)
        except (OSError, ValueError, subprocess.CalledProcessError):
            continue                        # audio missing
        if tl is not None:
            files.append(tl)
    if not files:
        print("warning: can't find the session's audio; songs not learned", file=sys.stderr)
        return
    lib = song_library(settings)
    group = f"session:{settings.band}/{session}"
    lib.remove_group(group)
    learned, unsure, oneoff = [], [], []
    regions = reaper.read_regions(project)
    for r, t in zip(regions, region_tags(regions)):
        if t.maybe:
            unsure.append(t.title)
            continue
        if not t.learn:
            if not t.ignored:
                oneoff.append(t.title)
            continue
        C = songlib.region_chroma(files, r.start, r.end)
        if lib.add(t.title, f"{group}@{r.start:.2f}", C, group=group):
            learned.append(t.title)
    lib.prune_index()
    print(f"learned {len(learned)} songs for {settings.display_name!r}"
          + (f"; skipped unconfirmed {', '.join(unsure)}" if unsure else "")
          + (f"; skipped one-offs {', '.join(oneoff)}" if oneoff else ""))


def cmd_songs_learn(a) -> None:
    rpp_path = a.project.expanduser().resolve()
    meta = _session_meta(rpp_path)
    settings = load_settings(a.band or meta.get("band"), setup=meta.get("setup"))
    learn_session(rpp_path, settings, str(meta.get("session") or rpp_path.stem))


def _known_names(settings: Settings) -> list[str]:
    """Song names already used in this band's sessions (preferred spellings)."""
    names = []
    for rpp in audio.listdir(settings.path("sessions_dir") / settings.band, "*/*.RPP"):
        try:
            tags = tagslib.parse_regions([r.name for r in reaper.read_regions(reaper.load(rpp))])
        except tagslib.TagError as e:
            print(f"warning: {rpp.name}: {e}", file=sys.stderr)
            continue
        names += [songlib.base_name(t.title) for t in tags if not t.maybe and not t.ignored]
    return names


def cmd_songs_seed(a) -> None:
    settings = load_settings(a.band)
    lib = song_library(settings)
    root = a.folder.expanduser().resolve()
    plan = songlib.plan_seed(root, lib.rules, _known_names(settings))
    by_song: dict[str, list[Path]] = {}
    skipped = []
    for p, name in plan:
        (by_song.setdefault(name, []) if name else skipped).append(p)
    for name in sorted(by_song, key=str.lower):
        variants = sorted({songlib.name_from_filename(p) for p in by_song[name]} - {name})
        extra = f"   (from: {', '.join(variants)})" if variants else ""
        print(f"  {len(by_song[name]):3d}  {name}{extra}")
    print(f"\n{len(by_song)} songs from {len(plan) - len(skipped)} files; "
          f"skipping {len(skipped)}: " + ", ".join(p.name for p in skipped))
    if not a.apply:
        print("\nnothing stored (dry run). Add aliases under songs: in "
              f"{settings.profile_file} to fix names, then re-run with --apply. "
              "Afterwards, exclude non-songs by setting their name to - in "
              "songs/index.tsv.")
        return
    added = 0
    for i, (p, name) in enumerate(plan, 1):
        if not name:
            continue
        source = f"file:{p.relative_to(root)}@{root.name}"
        if lib.has_source(source):
            continue
        try:
            C = songlib.soundprint.chroma(songlib.soundprint.decode_file(p))
        except subprocess.CalledProcessError:
            print(f"warning: can't decode {p}", file=sys.stderr)
            continue
        added += lib.add(name, source, C, group=f"seed:{root}")
        if i % 25 == 0:
            print(f"  {i}/{len(plan)} ...", flush=True)
    print(f"added {added} performances; library now has {len(lib.songs())} songs")


def cmd_songs_review(a) -> None:
    settings = load_settings(a.band)
    lib = song_library(settings)
    lib.ensure_index()
    print(f"comparing {sum(lib.songs().values())} performances with each other ...")
    flagged = lib.review()
    for e, song, note in sorted(flagged, key=lambda f: f[1].lower()):
        print(f"  {song:24s} {note}\n      {e.source}")
    print(f"\n{len(flagged)} performances look mislabelled. Edit {lib.index_path}:\n"
          "change the song column to rename, or set it to - to exclude.")


def cmd_songs_list(a) -> None:
    settings = load_settings(a.band)
    counts = song_library(settings).songs()
    for name, n in sorted(counts.items(), key=lambda kv: kv[0].lower()):
        print(f"  {n:3d}  {name}")
    print(f"{len(counts)} songs, {sum(counts.values())} performances")


def region_tags(regions) -> list[tagslib.RegionTags]:
    """Tags of each region (see tags.py), or stop with the names that are wrong."""
    try:
        return tagslib.parse_regions([r.name for r in regions])
    except tagslib.TagError as e:
        die(f"{e}\nfix them in REAPER (and save)")


def song_titles(names: list[str]) -> list[str]:
    """Number repeated songs: ["FAFO", "Red", "fafo"] -> ["FAFO (take 1)", "Red", "fafo (take 2)"]."""
    key = lambda n: " ".join(n.lower().split())
    counts: dict[str, int] = {}
    for n in names:
        counts[key(n)] = counts.get(key(n), 0) + 1
    seen: dict[str, int] = {}
    out = []
    for n in names:
        k = key(n)
        if counts[k] > 1:
            seen[k] = seen.get(k, 0) + 1
            out.append(f"{n.strip()} (take {seen[k]})")
        else:
            out.append(n)
    return out


def _safe_filename(name: str) -> str:
    return re.sub(r'[/\\:*?"<>|]+', "_", name).strip() or "untitled"


def _session_channel_of(session_dir: Path):
    """file path in a session -> its R16 channel, from the R16 project file
    copied into r16/ (r16/2/ for audio/2/...), or None if unknown."""
    tables: dict[str, dict[str, int]] = {}

    def channel_of(file: str) -> int | None:
        path = Path(file)
        sub = path.parent.name if path.parent.name.isdigit() else ""
        if sub not in tables:
            prj = session_dir / audio.DEVICE_DIR / sub / "PRJDATA.ZDT"
            try:
                tables[sub] = r16.file_channels(r16.read_project_file(prj)[1])
            except (OSError, ValueError):
                tables[sub] = {}
        return tables[sub].get(path.stem.upper())
    return channel_of


def cmd_save_template(a) -> None:
    rpp_path = a.project.expanduser().resolve()
    meta = _session_meta(rpp_path)
    band = a.band or meta.get("band")
    setup = a.setup or meta.get("setup")
    if not band:
        die("which band? use --band")
    project = reaper.load(rpp_path)
    channels = reaper.track_channels(project, _session_channel_of(rpp_path.parent))
    if not channels:
        die(f"no track in {rpp_path} plays an R16 MONO-NNN.WAV file")
    if setup:
        # A session recorded with a special setup updates that setup, never the band.
        if not band_exists(band):
            die(f"unknown band {band!r}")
        old = load_settings(band, setup=setup) if setup_exists(setup) else None
        if old is None:
            print(f"creating new recording setup {slugify(setup)!r}")
    else:
        old = load_settings(band) if band_exists(band) else None
        if old is None:
            print(f"creating new band profile {band!r} in {BANDS_DIR / slugify(band)}")
    profile_yaml = write_band(str(band), channels, old, setup=setup)
    settings = load_settings(band, setup=setup)
    for c in settings.channels:
        print(f"  {c.channel:03d} -> {c.name}  (roles: {', '.join(c.roles) or 'none'})")
    print(f"updated {profile_yaml}")

    dest = settings.template_path
    if dest.exists():
        stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
        backup = dest.with_name(f"template.{stamp}.RPP.bak")
        shutil.copy2(dest, backup)
        print(f"previous template backed up to {backup.name}")
    template = reaper.strip_session(project)
    reaper.save(template, dest)
    print(f"saved {settings.profile_label} template: "
          f"{', '.join(reaper.track_name(t) for t in reaper.tracks(template))}")

    if meta and (meta.get("band") != settings.band or meta.get("setup") != settings.setup):
        update_session_meta(rpp_path.parent, {"band": settings.band,
                                              **({"setup": settings.setup} if settings.setup else {})})
        print(f"this session now belongs to band {settings.band!r}"
              + (f", setup {settings.setup!r}" if settings.setup else ""))


def cmd_init_template(a) -> None:
    settings = load_settings(a.band)
    if settings.template_path.exists() and not a.force:
        die(f"{settings.template_path} exists; use --force to replace it with a plain template")
    reaper.save(reaper.bootstrap_template(settings.channels), settings.template_path)
    print(f"wrote {settings.template_path}")


def cmd_band_add(a) -> None:
    if band_exists(a.name):
        die(f"band {a.name!r} already exists")
    src = load_settings(a.copy_from)
    channels = {c.channel: c.name for c in src.channels}
    band_yaml = write_band(a.name, channels, src)
    settings = load_settings(a.name)
    reaper.save(reaper.bootstrap_template(src.channels), settings.template_path)
    print(f"created {band_yaml.parent} with {src.display_name!r}'s channel names; edit "
          f"{band_yaml}, or set up a session in REAPER and run `musicbiz save-template`")


def cmd_bands(a) -> None:
    for b in list_bands():
        has = "template" if (BANDS_DIR / b / "template.RPP").exists() else "no template yet"
        print(f"{b}  ({has})")
    setups = list_setups()
    if setups:
        print("\nrecording setups (import --setup):")
        for su in setups:
            print(f"  {su}")


# --- argument parsing -------------------------------------------------------

def main(argv: list[str] | None = None) -> None:
    ap = argparse.ArgumentParser(prog="musicbiz", description=__doc__)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def band_arg(p):
        p.add_argument("--band", "-b", help='band, e.g. "Jacks and Aces" or jacks-and-aces (import/detect: '
                       'default is to recognise it from its songs)')

    def setup_arg(p):
        p.add_argument("--setup", "-s", help="recording setup from setups/ (e.g. stereo-mics), "
                       "or 'none' for the band's usual tracks (default: chosen from the "
                       "recording, see use_when in setup.yaml)")

    def map_arg(p):
        p.add_argument("--map", action="append", metavar="NNN=name",
                       help="override a channel's track name for this session (repeatable)")

    p = sub.add_parser("detect", help="print the songs detected in an R16 project folder")
    p.add_argument("r16_dir", type=Path, nargs="+",
                   help="R16 project folder; give several for a session recorded in parts "
                   "(they're laid out one after another)")
    band_arg(p); setup_arg(p); map_arg(p)
    p.add_argument("--setlist", type=Path, help="text file of song names, one per line, in order")
    p.add_argument("--no-guess", action="store_true",
                   help="don't guess song names from the band's song library")
    p.set_defaults(func=cmd_detect)

    p = sub.add_parser("import", help="create a REAPER session from an R16 project folder "
                       "(or several, one after another)")
    p.add_argument("r16_dir", type=Path, nargs="+",
                   help="R16 project folder; give several for a session recorded in parts "
                   "(they're laid out one after another)")
    band_arg(p); setup_arg(p); map_arg(p)
    p.add_argument("--name", help="session name, after the recording date: --name skylark gives "
                   "YYYY-MM-DD-skylark (default: the name set on the R16, else the folder "
                   "name, else just the date). Also the MP3 album name.")
    p.add_argument("--setlist", type=Path, help="text file of song names, one per line, in order")
    p.add_argument("--no-guess", action="store_true",
                   help="don't guess song names from the band's song library")
    p.add_argument("--keep-original", action="store_true",
                   help="don't move the R16 folder to the Trash after converting it")
    p.add_argument("--force", action="store_true", help="overwrite an existing session project")
    p.add_argument("--open", action="store_true", help="open the project in REAPER afterwards")
    p.set_defaults(func=cmd_import)

    p = sub.add_parser("archive", help="copy a session's audio into its folder as FLAC "
                       "and move the R16 folder to the Trash")
    p.add_argument("project", type=Path)
    band_arg(p)
    p.add_argument("--keep-original", action="store_true",
                   help="convert, but don't move the R16 folder to the Trash")
    p.set_defaults(func=cmd_archive)

    p = sub.add_parser("balance", help="per-song track levels: a step per song on each "
                       "track's Trim Volume, set to the session's usual mix")
    p.add_argument("project", type=Path)
    band_arg(p)
    g = p.add_mutually_exclusive_group()
    g.add_argument("--flat", action="store_true",
                   help="just add the per-song steps (at 0 dB, or as already set); don't measure")
    g.add_argument("--redo", action="store_true",
                   help="measure again, replacing levels set earlier (including by hand)")
    p.add_argument("--dry-run", action="store_true",
                   help="show the level changes it would make, without changing anything")
    p.add_argument("--open", action="store_true", help="open the project in REAPER afterwards")
    p.set_defaults(func=cmd_balance)

    p = sub.add_parser("publish", help="move a session's MP3s to the band's publish_dir, "
                       "in a folder named after the session")
    p.add_argument("session", type=Path, help="session folder (or its .RPP)")
    band_arg(p)
    p.add_argument("--dry-run", action="store_true",
                   help="show what would be moved, trashed and written, changing nothing")
    p.add_argument("--metadata-only", action="store_true",
                   help="only update album.json (title, notes, date, order) from the session; "
                        "no MP3s are moved")
    p.set_defaults(func=cmd_publish)

    p = sub.add_parser("render", help="render every region to a tagged MP3")
    p.add_argument("project", type=Path)
    band_arg(p)
    p.add_argument("--skip-reaper", action="store_true",
                   help="don't run REAPER; just convert files already in the render folder")
    p.add_argument("--keep-render", action="store_true",
                   help="keep REAPER's intermediate files in the render folder")
    p.add_argument("--publish", action="store_true",
                   help="then move the MP3s to the band's publish_dir (like `musicbiz publish`)")
    p.add_argument("--force", action="store_true",
                   help="render even if some region names are still marked #maybe (#?)")
    p.set_defaults(func=cmd_render)

    p = sub.add_parser("save-template", help="make this session's tracks and mix the default "
                       "for its band, or its setup if it has one (creates either if needed)")
    p.add_argument("project", type=Path)
    band_arg(p); setup_arg(p)
    p.set_defaults(func=cmd_save_template)

    p = sub.add_parser("init-template", help="write a plain starting template for a band")
    band_arg(p)
    p.add_argument("--force", action="store_true")
    p.set_defaults(func=cmd_init_template)

    p = sub.add_parser("songs", help="the band's song library, used to guess song names")
    ssub = p.add_subparsers(dest="songs_cmd", required=True)
    q = ssub.add_parser("list", help="list known songs")
    band_arg(q)
    q.set_defaults(func=cmd_songs_list)
    q = ssub.add_parser("review", help="flag performances that look mislabelled, in the "
                        "editable list bands/<band>/songs/index.tsv")
    band_arg(q)
    q.set_defaults(func=cmd_songs_review)
    q = ssub.add_parser("learn", help="learn the named songs in a session "
                        "(render does this automatically)")
    q.add_argument("project", type=Path)
    band_arg(q)
    q.set_defaults(func=cmd_songs_learn)
    q = ssub.add_parser("seed", help="learn songs from a folder of older recordings "
                        "(song names come from filenames)")
    q.add_argument("folder", type=Path)
    band_arg(q)
    q.add_argument("--apply", action="store_true",
                   help="actually store them (default: just show the names it would use)")
    q.set_defaults(func=cmd_songs_seed)

    p = sub.add_parser("band", help="manage band profiles")
    bsub = p.add_subparsers(dest="band_cmd", required=True)
    q = bsub.add_parser("add", help="create a new band profile")
    q.add_argument("name")
    q.add_argument("--from", dest="copy_from", required=True, help="band to copy channel names from")
    q.set_defaults(func=cmd_band_add)
    q = bsub.add_parser("list", help="list band profiles")
    q.set_defaults(func=cmd_bands)

    a = ap.parse_args(argv)
    try:
        a.func(a)
    except (FileNotFoundError, ValueError) as e:
        die(str(e))
    except subprocess.CalledProcessError as e:
        die(f"{e.cmd[0]} failed with exit code {e.returncode}")


if __name__ == "__main__":
    main()
