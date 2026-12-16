"""Tags in REAPER region names: "Red #x", "Jam #oneoff", "Wasted #?".

    #exclude #x    don't render          #include #i   render (the default)
    #oneoff  #1    don't fingerprint     #oneon        fingerprint (the default)
    #maybe   #?    the name is a guess: render refuses until it's confirmed
    #ignore        not a song: like #x #1, and balance leaves it alone too

A "!" after a tag (not #maybe) makes it the default from that region on, until
another default changes it: "Jam #x!" ... "Red #i!". A tag on a single region
beats the default. "##" is a "#" in the song's name. Unknown tags are errors.
"""
from __future__ import annotations

import re
from dataclasses import dataclass

# tag -> ((setting, value), ...); "maybe" can't be a default
TAGS = {
    "exclude": (("render", False),), "x": (("render", False),),
    "include": (("render", True),), "i": (("render", True),),
    "oneoff": (("learn", False),), "1": (("learn", False),),
    "oneon": (("learn", True),),
    "ignore": (("render", False), ("learn", False)),
    "maybe": (("maybe", True),), "?": (("maybe", True),),
}

_TOKEN = re.compile(r"##|#([^\s#]*)")


class TagError(ValueError):
    pass


@dataclass
class RegionTags:
    title: str       # the name without tags ("##" -> "#")
    render: bool
    learn: bool      # add to the band's song library (fingerprint)
    maybe: bool      # unconfirmed name

    @property
    def ignored(self) -> bool:
        """Not a song at all (#ignore, or #x #1)."""
        return not self.render and not self.learn


def _parse(name: str) -> tuple[str, dict[str, bool], dict[str, bool], bool]:
    """(title, settings for this region, new defaults, maybe)."""
    own: dict[str, bool] = {}
    defaults: dict[str, bool] = {}
    maybe = False
    problems = []

    def token(m: re.Match) -> str:
        nonlocal maybe
        if m.group(0) == "##":
            return "#"
        word = m.group(1)
        sticky = word.endswith("!") and len(word) > 1
        tag = (word[:-1] if sticky else word).lower()
        if tag not in TAGS:
            problems.append(f"unknown tag #{word}" if word else
                            'a lone "#" (write ## for a # in the name)')
            return " "
        for setting, value in TAGS[tag]:
            if setting == "maybe":
                if sticky:
                    problems.append(f"#{word}: #maybe can't be a default")
                maybe = True
                continue
            for d in (own, defaults) if sticky else (own,):
                if d.get(setting, value) != value:
                    problems.append(f"#{word} contradicts another tag")
                d[setting] = value
        return " "

    title = " ".join(_TOKEN.sub(token, name).split())
    if problems:
        raise TagError("; ".join(problems))
    return title, own, defaults, maybe


def parse_regions(names: list[str]) -> list[RegionTags]:
    """Tags of each region, given their names in timeline order (defaults carry
    forward). Raises TagError naming every region with a problem."""
    out, errors = [], []
    default = {"render": True, "learn": True}
    for name in names:
        try:
            title, own, new_defaults, maybe = _parse(name)
        except TagError as e:
            errors.append(f"{name!r}: {e}")
            continue
        default.update(new_defaults)
        s = {**default, **own}
        out.append(RegionTags(title, s["render"], s["learn"], maybe))
    if errors:
        raise TagError("bad region names:\n  " + "\n  ".join(errors))
    return out


def escape(name: str) -> str:
    """A song name as it goes in a region name."""
    return name.replace("#", "##")
