"""Settings: global config.yaml, merged with a band profile and CLI overrides."""
from __future__ import annotations

import copy
import re
from dataclasses import dataclass, field
from pathlib import Path

import yaml

import os

HOME = Path(__file__).resolve().parents[2]  # project root (src/musicbiz/config.py)
# Jam Session's library (bands/ and setups/), from $JAMSESSION_LIBRARY; else here.
LIBRARY = Path(os.environ["JAMSESSION_LIBRARY"]).expanduser() if os.environ.get("JAMSESSION_LIBRARY") \
    else HOME
BANDS_DIR = LIBRARY / "bands"
SETUPS_DIR = LIBRARY / "setups"

ROLE_WORDS = {
    "drums": ("drum", "kick", "snare", "overhead", "hat", "tom", "cymbal"),
    "bass": ("bass",),
    "vocals": ("vocal", "vox", "voice", "sing"),
    "guitar": ("guitar", "gtr"),
    "keys": ("key", "piano", "organ", "synth"),
}


@dataclass
class Channel:
    channel: int
    name: str
    roles: list[str] = field(default_factory=list)
    volume_db: float = 0.0
    pan: float = 0.0
    reverb_db: float | None = None


@dataclass
class Settings:
    band: str            # folder name under bands/
    raw: dict
    channels: list[Channel]
    setup: str | None = None   # folder name under setups/, if not the band's usual setup

    @property
    def display_name(self) -> str:
        return str(self.raw.get("name") or self.band)

    @property
    def band_dir(self) -> Path:
        return BANDS_DIR / self.band

    @property
    def profile_dir(self) -> Path:
        """Where the tracks and template come from: the setup's folder, or the band's."""
        return SETUPS_DIR / self.setup if self.setup else self.band_dir

    @property
    def profile_file(self) -> Path:
        return self.profile_dir / ("setup.yaml" if self.setup else "band.yaml")

    @property
    def profile_label(self) -> str:
        return f"setup {self.setup!r}" if self.setup else f"band {self.display_name!r}"

    @property
    def template_path(self) -> Path:
        return self.profile_dir / "template.RPP"

    def path(self, key: str) -> Path:
        p = Path(self.raw[key]).expanduser()
        return p if p.is_absolute() else HOME / p

    @property
    def detection(self) -> dict:
        return dict(self.raw.get("detection") or {})

    def channel(self, idx: int) -> Channel | None:
        return next((c for c in self.channels if c.channel == idx), None)


def slugify(name: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")


def guess_roles(track_name: str) -> list[str]:
    n = track_name.lower()
    return [role for role, words in ROLE_WORDS.items() if any(w in n for w in words)][:1]


def deep_merge(base: dict, over: dict) -> dict:
    out = copy.deepcopy(base)
    for k, v in (over or {}).items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = deep_merge(out[k], v)
        else:
            out[k] = copy.deepcopy(v)
    return out


def _read_yaml(p: Path) -> dict:
    if not p.exists():
        return {}
    data = yaml.safe_load(p.read_text()) or {}
    if not isinstance(data, dict):
        raise ValueError(f"{p}: expected a mapping at top level")
    return data


def list_bands() -> list[str]:
    if not BANDS_DIR.is_dir():
        return []
    return sorted(d.name for d in BANDS_DIR.iterdir() if (d / "band.yaml").exists())


def list_setups() -> list[str]:
    if not SETUPS_DIR.is_dir():
        return []
    return sorted(d.name for d in SETUPS_DIR.iterdir() if (d / "setup.yaml").exists())


def setup_exists(setup: str) -> bool:
    return (SETUPS_DIR / slugify(setup) / "setup.yaml").exists()


def band_exists(band: str) -> bool:
    return (BANDS_DIR / slugify(band) / "band.yaml").exists()


def load_settings(band: str | None = None, channel_overrides: dict[int, str] | None = None,
                  config_path: Path | None = None, setup: str | None = None) -> Settings:
    glob = _read_yaml(config_path or HOME / "config.yaml")
    band = band or glob.get("default_band")
    if not band:
        raise ValueError(f"which band? use --band (known: {', '.join(list_bands()) or 'none'})")
    band = slugify(str(band))
    band_file = BANDS_DIR / band / "band.yaml"
    if not band_file.exists():
        known = ", ".join(list_bands()) or "none"
        raise FileNotFoundError(f"unknown band {band!r} (known: {known}); create it with "
                                f"`musicbiz band add {band}` or `musicbiz save-template "
                                f"<session.RPP> --band \"Band Name\"`")
    raw = deep_merge(glob, _read_yaml(band_file))
    if setup:
        setup = slugify(str(setup))
        setup_file = SETUPS_DIR / setup / "setup.yaml"
        if not setup_file.exists():
            raise FileNotFoundError(f"unknown setup {setup!r} "
                                    f"(known: {', '.join(list_setups()) or 'none'})")
        # The setup replaces the band's channels and adds its own detection
        # overrides; the band still supplies its name.
        over = _read_yaml(setup_file)
        over.pop("name", None)
        raw = deep_merge(raw, over)
    channels = [Channel(**c) for c in raw.get("channels") or []]
    for idx, name in (channel_overrides or {}).items():
        ch = next((c for c in channels if c.channel == idx), None)
        if ch:
            ch.name = name
        else:
            channels.append(Channel(channel=idx, name=name))
    names = [c.name for c in channels]
    dupes = {n for n in names if names.count(n) > 1}
    if dupes:
        raise ValueError(f"duplicate track names in band {band!r}: {sorted(dupes)}")
    return Settings(band=band, raw=raw, channels=sorted(channels, key=lambda c: c.channel),
                    setup=setup or None)


def write_band(display_name: str, channels: dict[int, str], old: Settings | None = None,
               setup: str | None = None) -> Path:
    """Create or update bands/<slug>/band.yaml (or setups/<setup>/setup.yaml)
    with this channel -> track name map.

    Roles are kept for channels whose name didn't change, otherwise guessed
    from the name. Other settings in the file (e.g. detection overrides) are kept.
    """
    if setup:
        display_name = setup
        path = SETUPS_DIR / slugify(setup) / "setup.yaml"
    else:
        path = BANDS_DIR / slugify(display_name) / "band.yaml"
    data = _read_yaml(path)
    data["name"] = data.get("name") or display_name
    prev = {c.channel: c for c in (old.channels if old else [])}
    out = []
    for idx, name in sorted(channels.items()):
        p = prev.get(idx)
        roles = p.roles if p and p.name == name and p.roles else guess_roles(name)
        out.append({"channel": idx, "name": name, "roles": roles})
    data["channels"] = out
    path.parent.mkdir(parents=True, exist_ok=True)
    kind = "Recording setup (use with import --setup)" if setup else "Band profile"
    header = (f"# {kind}. channel = R16 input (MONO-NNN.WAV); roles drive song detection\n"
              "# (see detection.roles in config.yaml). Track names here must match the\n"
              "# track names in template.RPP; `musicbiz save-template` keeps them in sync.\n")
    path.write_text(header + yaml.safe_dump(data, sort_keys=False, allow_unicode=True))
    return path


def parse_map(items: list[str] | None) -> dict[int, str]:
    """Parse CLI --map 003=vox2 entries."""
    out = {}
    for it in items or []:
        k, sep, v = it.partition("=")
        if not sep or not k.strip().isdigit() or not v.strip():
            raise ValueError(f"bad --map {it!r}; expected e.g. 003=vox2")
        out[int(k)] = v.strip()
    return out
