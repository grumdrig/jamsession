"""A band's library of song soundprints, used to guess song names on import.

Each known performance is one small .npz file in bands/<band>/songs/ holding
the name it was given, where it came from, and its chroma profile. Names are
normalised when the library is loaded (not when stored), so aliases added
later to band.yaml apply to everything already learned.
"""
from __future__ import annotations

import hashlib
import re
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from . import soundprint
from .tags import escape

AUDIO_EXTS = {".mp3", ".ogg", ".m4a", ".wav", ".flac", ".aif", ".aiff"}

DEFAULT_MATCHING = {
    # A guess is used as-is when it beats the next-best song by this margin
    # and its own cost is low; a weaker but still plausible guess gets "#?".
    "confident_margin": 0.012,
    "confident_max_cost": 0.11,
    "maybe_margin": 0.005,
    "maybe_max_cost": 0.13,
}


# --- names ----------------------------------------------------------------

def song_key(name: str) -> str:
    """Spelling-insensitive identity: 'Summer's Lie' == 'summers lie' == 'SummersLie'."""
    return re.sub(r"[^0-9a-z]", "", name.lower())


def base_name(name: str) -> str:
    """The song a performance is of: drop parenthesised parts such as
    '(take 2)' or '(reprise)'."""
    s = re.sub(r"\([^)]*\)", " ", name)
    return " ".join(s.split())


@dataclass
class NameRules:
    aliases: dict[str, str]      # song_key(variant) -> canonical display name

    @classmethod
    def from_settings(cls, songs_cfg: dict | None) -> "NameRules":
        cfg = songs_cfg or {}
        aliases = {song_key(k): str(v) for k, v in (cfg.get("aliases") or {}).items()}
        return cls(aliases)

    def canonical(self, name: str) -> str | None:
        """Display name of the song, or None if it isn't a song to learn/guess."""
        b = base_name(name)
        if not b or re.fullmatch(r"untitled( \d+)?", b, re.IGNORECASE):
            return None
        return self.aliases.get(song_key(b), b)


# Filenames in old archives carry dates, track numbers, mix/demo/take notes...
_NOISE = re.compile(
    r"\b(\d{4}-\d{2}-\d{2}|\d{2}-\d{2}-\d{2}|\d{6,8}|MIX|DEMO|\d+ ?BPM|SUPERSPEED|"
    r"take ?\d+|remaster(ed)?|remix|no edits|(fast|silent break) edition|downtempo|uptempo|"
    r"w dist|jaxgit|cropped start|fragment|clinic|T\d\b.*)", re.IGNORECASE)


def name_from_filename(path: Path) -> str:
    s = re.sub(r"([A-Za-z])_(t|m|s|d|ll|re|ve)\b", r"\1'\2", path.stem)   # Don_t -> Don't
    s = s.replace("_", " ")
    s = re.sub(r"^\s*\d+[.\s]+", "", s)          # leading track number
    s = re.sub(r"\([^)]*\)", " ", s)              # (take 2 inst), (remix) ...
    s = _NOISE.sub(" ", s)
    s = re.sub(r"\b420\b", " ", s)                 # Jacks and Aces session tag
    s = re.sub(r"^[\s\-_.]+|[\s\-_.]+$", "", " ".join(s.split()))
    return s


# --- library ----------------------------------------------------------------

@dataclass
class Entry:
    id: str          # file stem in the songs folder
    stored: str      # name it was learned under
    song: str        # current name from index.tsv ("-" = excluded)
    source: str
    group: str
    path: Path


@dataclass
class Guess:
    name: str | None
    cost: float
    margin: float
    level: str       # "confident", "maybe" or "none"

    def region_name(self, fallback: str) -> str:
        if self.level == "confident":
            return escape(self.name)
        if self.level == "maybe":
            return f"{escape(self.name)} #?"
        return fallback


INDEX = "index.tsv"
INDEX_HEADER = """\
# Every learned performance of this band's songs. Edit the "song" column to
# rename one, or set it to - to exclude it from guessing (it stays excluded if
# the same file is seeded again). Aliases in band.yaml still apply on top.
# `musicbiz songs review` fills in "check" with performances that look
# mislabelled (they sound more like another song).
"""


class SongLibrary:
    def __init__(self, directory: Path, rules: NameRules, matching: dict | None = None):
        self.dir = directory
        self.rules = rules
        self.matching = {**DEFAULT_MATCHING, **(matching or {})}
        self._loaded: list[tuple[str, np.ndarray]] | None = None

    # index.tsv: id -> {song, source, check}
    @property
    def index_path(self) -> Path:
        return self.dir / INDEX

    def _read_index(self) -> dict[str, dict]:
        rows = {}
        if self.index_path.exists():
            for line in self.index_path.read_text(encoding="utf-8").splitlines():
                if not line.strip() or line.startswith("#") or line.startswith("id\t"):
                    continue
                parts = line.split("\t") + ["", "", ""]
                rows[parts[0].strip()] = {"song": parts[1].strip(), "source": parts[2].strip(),
                                          "check": parts[3].strip()}
        return rows

    def _write_index(self, rows: dict[str, dict]) -> None:
        self.dir.mkdir(parents=True, exist_ok=True)
        order = sorted(rows.items(), key=lambda kv: (kv[1]["song"] == "-", kv[1]["song"].lower(),
                                                     kv[1]["source"]))
        lines = [INDEX_HEADER + "id\tsong\tsource\tcheck"]
        lines += [f"{k}\t{r['song']}\t{r['source']}\t{r.get('check', '')}".rstrip("\t")
                  for k, r in order]
        tmp = self.index_path.with_suffix(".tmp")
        tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
        tmp.replace(self.index_path)

    # storage
    def _path_for(self, source_id: str) -> Path:
        return self.dir / (hashlib.sha1(source_id.encode()).hexdigest()[:16] + ".npz")

    def add(self, name: str, source_id: str, C: np.ndarray, group: str = "") -> bool:
        """Store a performance. Returns False if it isn't a song or is too short."""
        if self.rules.canonical(name) is None or C.shape[1] < 20:
            return False
        path = self._path_for(source_id)
        self.dir.mkdir(parents=True, exist_ok=True)
        np.savez_compressed(path, name=name, source=source_id, group=group,
                            chroma=C.astype(np.float16))
        rows = self._read_index()
        excluded = rows.get(path.stem, {}).get("song") == "-"
        rows[path.stem] = {"song": "-" if excluded else name, "source": source_id, "check": ""}
        self._write_index(rows)
        self._loaded = None
        return True

    def remove_group(self, group: str) -> int:
        """Forget the soundprints learned from one session (before re-learning it).
        Its index.tsv rows stay, so an exclusion (-) survives re-learning; call
        prune_index() afterwards to drop rows that weren't re-learned."""
        gone = [e for e in self.entries() if e.group == group]
        for e in gone:
            e.path.unlink()
        self._loaded = None
        return len(gone)

    def prune_index(self) -> None:
        """Drop index.tsv rows whose soundprint no longer exists."""
        rows = self._read_index()
        keep = {k: r for k, r in rows.items() if (self.dir / f"{k}.npz").exists()}
        if len(keep) != len(rows):
            self._write_index(keep)

    def entries(self) -> list[Entry]:
        rows = self._read_index()
        out = []
        for p in sorted(self.dir.glob("[!.]*.npz")) if self.dir.is_dir() else []:
            with np.load(p) as z:
                stored = str(z["name"])
                song = rows.get(p.stem, {}).get("song") or stored
                out.append(Entry(p.stem, stored, song, str(z["source"]), str(z["group"]), p))
        return out

    def ensure_index(self) -> None:
        """Make sure every stored performance has a row (e.g. after upgrading)."""
        rows = self._read_index()
        missing = {e.id: {"song": e.stored, "source": e.source, "check": ""}
                   for e in self.entries() if e.id not in rows}
        if missing:
            rows.update(missing)
            self._write_index(rows)

    def has_source(self, source_id: str) -> bool:
        return self._path_for(source_id).exists()

    def _song_of(self, e: Entry) -> str | None:
        return None if e.song.strip() == "-" else self.rules.canonical(e.song)

    def _load(self) -> list[tuple[str, np.ndarray, str]]:
        """(song, prepared soundprint, group) for every usable performance."""
        if self._loaded is None:
            self._loaded = []
            for e in self.entries():
                song = self._song_of(e)
                if song:
                    with np.load(e.path) as z:
                        self._loaded.append((song, soundprint.prepare(z["chroma"]), e.group))
        return self._loaded

    def songs(self) -> Counter:
        return Counter(name for name, _, _ in self._load())

    def review(self, dup_cost: float = 0.02, min_gap: float = 0.012,
               close: float = 0.07) -> list[tuple[Entry, str, str]]:
        """Compare every performance with every other one and flag likely
        mislabels in index.tsv's check column. Copies/remixes of the same
        recording (cost < dup_cost) don't count as other performances."""
        entries = [e for e in self.entries() if self._song_of(e)]
        feats = []
        for e in entries:
            with np.load(e.path) as z:
                feats.append(soundprint.prepare(z["chroma"]))
        n = len(entries)
        M = np.full((n, n), np.inf)
        for i in range(n):
            for j in range(i + 1, n):
                M[i, j] = M[j, i] = soundprint.dtw_cost(feats[i], feats[j])
        songs_of = [self._song_of(e) for e in entries]
        rows = self._read_index()
        for r in rows.values():
            r["check"] = ""
        flagged = []
        for i, e in enumerate(entries):
            same, other = float("inf"), (float("inf"), None)
            for j in range(n):
                if j == i or M[i, j] < dup_cost:
                    continue
                if songs_of[j] == songs_of[i]:
                    same = min(same, M[i, j])
                elif M[i, j] < other[0]:
                    other = (M[i, j], songs_of[j])
            if np.isfinite(same) and other[1] and other[0] < same - min_gap:
                note = f"sounds more like {other[1]} ({other[0]:.3f} vs {same:.3f} for {songs_of[i]})"
            elif not np.isfinite(same) and other[1] and other[0] < close:
                note = f"sounds like {other[1]} ({other[0]:.3f}); no comparable take of {songs_of[i]}"
            elif not np.isfinite(same):
                note = "only performance"
            else:
                continue
            rows.setdefault(e.id, {"song": e.song, "source": e.source})["check"] = note
            if not note.startswith("only"):
                flagged.append((e, songs_of[i], note))
        self._write_index(rows)
        return flagged

    # matching
    def ranked(self, C: np.ndarray, exclude_group: str = "") -> list[tuple[str, float]]:
        """Every known song with its closest performance's cost, best first.
        exclude_group: leave out performances learned from it (e.g. the
        session the song is from, which would match itself)."""
        lib = self._load()
        if not lib or C.shape[1] < 20:
            return []
        Q = soundprint.prepare(C)
        best: dict[str, float] = {}
        for song, L, group in lib:
            if exclude_group and group == exclude_group:
                continue
            cost = soundprint.dtw_cost(Q, L)
            if cost < best.get(song, float("inf")):
                best[song] = cost
        return sorted(best.items(), key=lambda kv: kv[1])

    def guess(self, C: np.ndarray, exclude_group: str = "") -> Guess:
        ranked = self.ranked(C, exclude_group)
        if not ranked or not np.isfinite(ranked[0][1]):
            return Guess(None, float("inf"), 0.0, "none")
        name, cost = ranked[0]
        margin = (ranked[1][1] - cost) if len(ranked) > 1 else float("inf")
        m = self.matching
        if margin >= m["confident_margin"] and cost <= m["confident_max_cost"]:
            level = "confident"
        elif margin >= m["maybe_margin"] and cost <= m["maybe_max_cost"]:
            level = "maybe"
        else:
            level = "none"
        return Guess(name, cost, margin, level)


# --- audio sources --------------------------------------------------------

def region_chroma(wavs, start: float, end: float) -> np.ndarray:
    """Soundprint of a time range, mixing the given tracks (WavInfo/FlacInfo list)."""
    sr = wavs[0].sample_rate
    a, b = int(start * sr), int(end * sr)
    mix = None
    for w in wavs:
        x = w.segment(a, b).astype(np.float32)
        mix = x if mix is None else mix[: len(x)] + x[: len(mix)]
    if mix is None or len(mix) == 0:
        return np.zeros((12, 0), np.float32)
    mix /= 32768.0 * len(wavs)
    return soundprint.chroma(soundprint.resample_to_sr(mix, sr))


def archive_files(root: Path, exclude_dirs: tuple[str, ...] = ("trash",)) -> list[Path]:
    return sorted(p for p in root.rglob("*")
                  if p.suffix.lower() in AUDIO_EXTS and p.is_file()
                  and not any(part.startswith(".") for part in p.relative_to(root).parts)
                  and not any(x in part.lower() for part in p.relative_to(root).parts[:-1]
                              for x in exclude_dirs))


def plan_seed(root: Path, rules: NameRules, known_names: list[str]) -> list[tuple[Path, str | None]]:
    """(file, song name or None to skip) for every audio file under root.

    Spelling variants of the same song (by song_key) are shown under the name
    the band already uses, otherwise their most common spelling.
    """
    files = archive_files(root)
    raw = {p: name_from_filename(p) for p in files}
    preferred = {song_key(n): n for n in known_names}
    spellings: dict[str, Counter] = {}
    for n in raw.values():
        spellings.setdefault(song_key(n), Counter())[n] += 1
    plan = []
    for p in files:
        n = raw[p]
        if not n or "+" in n:          # empty, or a medley like "Janine + Ghost"
            plan.append((p, None))
            continue
        k = song_key(n)
        display = preferred.get(k) or spellings[k].most_common(1)[0][0]
        plan.append((p, rules.canonical(display)))
    return plan
