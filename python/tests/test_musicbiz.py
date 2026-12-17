import json
import shutil
import struct
import subprocess
from pathlib import Path

import numpy as np
import pytest

from musicbiz import reaper
from musicbiz.config import Channel
from musicbiz.detect import DetectParams, Song, find_songs
from musicbiz.envelope import rms_envelope_db
from musicbiz.r16 import load_project, read_wav_info

SR = 8000


def write_wav(path: Path, samples: np.ndarray, sr: int = SR, list_chunk: bool = True) -> None:
    """Mono 16-bit WAV, with a LIST chunk before data like the R16 writes."""
    data = samples.astype("<i2").tobytes()
    extra = b"LIST" + struct.pack("<I", 10) + b"INFOxxxxxx" if list_chunk else b""
    fmt = b"fmt " + struct.pack("<IHHIIHH", 16, 1, 1, sr, sr * 2, 2, 16)
    body = b"WAVE" + fmt + extra + b"data" + struct.pack("<I", len(data)) + data
    path.write_bytes(b"RIFF" + struct.pack("<I", len(body)) + body)


def session_signal(layout, rng, loud=8000, quiet=60):
    """layout: list of (seconds, playing?) -> noise that is loud while playing."""
    parts = [rng.normal(0, loud if on else quiet, int(sec * SR)) for sec, on in layout]
    return np.clip(np.concatenate(parts), -32768, 32767)


LAYOUT = [(30, False), (120, True), (20, False), (5, True), (25, False),  # 5 s blip: not a song
          (90, True), (4, False), (80, True), (40, False)]                # 4 s gap: same song


@pytest.fixture
def r16_dir(tmp_path):
    rng = np.random.default_rng(0)
    root = tmp_path / "PROJ001"
    (root / "AUDIO").mkdir(parents=True)
    for ch in range(3):
        write_wav(root / "AUDIO" / f"MONO-{ch:03d}.WAV", session_signal(LAYOUT, rng))
    return root


def test_wav_reader_skips_list_chunk(r16_dir):
    w = read_wav_info(r16_dir / "AUDIO" / "MONO-000.WAV")
    assert w.sample_rate == SR and w.channels == 1 and w.bits == 16
    assert w.duration == pytest.approx(sum(s for s, _ in LAYOUT))
    assert w.memmap().shape == (w.frames, 1)


def test_detects_songs_merging_short_gaps(r16_dir):
    proj = load_project(r16_dir)
    p = DetectParams()
    envs = np.stack([rms_envelope_db(w, p.window_s) for w in proj.tracks.values()])
    songs = find_songs(envs, p, proj.duration)
    assert [s.name for s in songs] == ["untitled 1", "untitled 2"]
    assert songs[0].start == pytest.approx(30 - p.pad_before_s, abs=2.5)
    assert songs[0].end == pytest.approx(150 + p.pad_after_s, abs=2.5)
    assert songs[1].start == pytest.approx(200 - p.pad_before_s, abs=2.5)
    assert songs[1].end == pytest.approx(374 + p.pad_after_s, abs=2.5)


CHANNELS = [Channel(0, "keys", reverb_db=-12), Channel(1, "d side", pan=-0.5),
            Channel(2, "bass", volume_db=-6)]


def test_session_round_trip(tmp_path):
    template = reaper.bootstrap_template(CHANNELS)
    srcs = [reaper.TrackSource(c, Path(f"/a b/MONO-00{c.channel}.WAV"), 100.0) for c in CHANNELS]
    songs = [Song(1.5, 40.0, "01 Ghost"), Song(50.0, 99.0, 'say "hi"')]
    proj, warnings = reaper.build_session(template, srcs, songs, tmp_path / "render")
    assert warnings == []
    path = tmp_path / "s.RPP"
    reaper.save(proj, path)
    back = reaper.load(path)
    assert [reaper.track_name(t) for t in reaper.tracks(back)] == ["keys", "d side", "bass", "Reverb"]
    assert [(s.start, s.end, s.name) for s in reaper.read_regions(back)] == \
        [(1.5, 40.0, "01 Ghost"), (50.0, 99.0, 'say "hi"')]
    item = next(c for c in reaper.find_track(back, "d side").children
                if isinstance(c, reaper.Element) and c.tag == "ITEM")
    src = next(c for c in item.children if isinstance(c, reaper.Element))
    assert reaper.get_line(src, "FILE")[1] == "/a b/MONO-001.WAV"
    assert reaper.get_line(back, "RENDER_FILE")[1] == str(tmp_path / "render")
    assert float(reaper.get_line(reaper.find_track(back, "bass"), "VOLPAN")[1]) == \
        pytest.approx(10 ** (-6 / 20))


def test_template_keeps_fx_and_drops_session_data(tmp_path):
    template = reaper.bootstrap_template(CHANNELS)
    # Simulate the user adding an amp sim in REAPER.
    reaper.find_track(template, "keys").children.append(
        reaper.Element("FXCHAIN", [], [reaper.Element("AU", ["AU: Amp", "", "0", ""], ["ZGF0YQ=="])]))
    srcs = [reaper.TrackSource(c, Path("x.wav"), 10.0) for c in CHANNELS]
    proj, _ = reaper.build_session(template, srcs, [Song(0, 5, "01 a")], tmp_path)
    # ...and some automation: a volume envelope, an FX parameter envelope,
    # master volume automation, plus the tempo map (which isn't automation).
    keys = reaper.find_track(proj, "keys")
    keys.children.append(reaper.Element("VOLENV2", [], [["PT", "0", "1"], ["PT", "60", "0.5"]]))
    fx = next(c for c in keys.children if isinstance(c, reaper.Element) and c.tag == "FXCHAIN")
    fx.children.append(reaper.Element("PARMENV", ["0", "0", "1"], [["PT", "0", "0.3"]]))
    proj.children.append(reaper.Element("MASTERVOLENV2", [], [["PT", "0", "1"]]))
    proj.children.append(reaper.Element("TEMPOENVEX", [], [["ACT", "0", "-1"]]))
    stripped = reaper.strip_session(proj)
    text = reaper.rpp.dumps(stripped)
    assert "ITEM" not in text and "MARKER" not in text and "RENDER_FILE" not in text
    assert "AU: Amp" in text and "ZGF0YQ==" in text and "AUXRECV" in text
    assert "VOLENV2" not in text and "PARMENV" not in text and "MASTERVOLENV2" not in text
    assert "TEMPOENVEX" in text


def test_unknown_track_added_and_warned(tmp_path):
    template = reaper.bootstrap_template(CHANNELS[:2])
    srcs = [reaper.TrackSource(c, Path("x.wav"), 10.0) for c in CHANNELS]
    proj, warnings = reaper.build_session(template, srcs, [], tmp_path)
    assert any("bass" in w for w in warnings)
    names = [reaper.track_name(t) for t in reaper.tracks(proj)]
    assert names[-1] == "bass"   # appended, so existing send indices stay valid


def test_render_numbers_songs_in_timeline_order(tmp_path, monkeypatch):
    from musicbiz import cli
    session = tmp_path / "sess"
    render = session / "render"
    render.mkdir(parents=True)
    # Region order in the file differs from timeline order; one name has
    # characters REAPER replaces in filenames.
    songs = [Song(10, 12, "Black Bar"), Song(0, 2, "Ghost"), Song(20, 22, "Wax: Wane #?"),
             Song(30, 32, "Ghost"),   # played twice
             Song(40, 42, "Ages (partial) #ignore")]   # not exported
    proj, _ = reaper.build_session(reaper.bootstrap_template(CHANNELS), [], songs, render)
    reaper.save(proj, session / "x.RPP")
    (session / "musicbiz.yaml").write_text("band: jacks-and-aces\nsession: 2026-12-06\n")
    numbered = reaper.read_regions(reaper.number_regions(proj))
    assert [r.name for r in numbered] == ["001", "002", "003", "004", "005"]
    for stem in ["001", "002", "003", "004", "005"]:
        write_wav(render / f"{stem}.wav", np.zeros(SR, dtype=np.int16), list_chunk=False)
    monkeypatch.setattr(cli, "load_settings", lambda band=None, *a, **k: _settings(tmp_path, band))
    with pytest.raises(SystemExit):     # "Wane #?" is unconfirmed
        cli.main(["render", str(session / "x.RPP"), "--skip-reaper"])
    cli.main(["render", str(session / "x.RPP"), "--skip-reaper", "--force"])
    out = session / "mp3"
    assert sorted(p.name for p in out.iterdir()) == \
        ["01 Ghost (take 1).mp3", "02 Black Bar.mp3", "03 Wax_ Wane.mp3", "04 Ghost (take 2).mp3"]
    assert not list(render.glob("*.wav"))   # intermediates cleaned up
    tags = subprocess.run(["ffprobe", "-v", "error", "-show_entries",
                           "format_tags=title,track,album,artist,musicbiz_session",
                           "-of", "default=nw=1", str(out / "03 Wax_ Wane.mp3")],
                          capture_output=True, text=True).stdout
    assert "title=Wax: Wane" in tags and "track=3/5" in tags
    assert "musicbiz_session=jacks-and-aces/2026-12-06" in tags
    assert "artist=Jacks and Aces" in tags and "album=2026-12-06" in tags
    (session / "musicbiz.yaml").write_text("band: jacks-and-aces\nsession: 2026-12-06\ntitle: Snow Day\n")
    for stem in ["001", "002", "003", "004", "005"]:
        write_wav(render / f"{stem}.wav", np.zeros(SR, dtype=np.int16), list_chunk=False)
    cli.main(["render", str(session / "x.RPP"), "--skip-reaper", "--force"])
    tags = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format_tags=album",
                           "-of", "default=nw=1", str(out / "02 Black Bar.mp3")],
                          capture_output=True, text=True).stdout
    assert "album=Snow Day" in tags
    # A region REAPER didn't render is an error, and old MP3s stay put.
    for stem in ["001", "002", "003"]:
        write_wav(render / f"{stem}.wav", np.zeros(SR, dtype=np.int16), list_chunk=False)
    with pytest.raises(SystemExit):
        cli.main(["render", str(session / "x.RPP"), "--skip-reaper", "--force"])
    assert (out / "04 Ghost (take 2).mp3").exists()
    # --publish moves them on to the band's publish_dir, in a folder named after
    # the session, with the title in album.json.
    site = tmp_path / "site"
    site.mkdir()
    def with_site(band=None, *a, **k):
        st = _settings(tmp_path, band)
        st.raw["publish_dir"] = str(site)
        return st
    monkeypatch.setattr(cli, "load_settings", with_site)
    for stem in ["001", "002", "003", "004", "005"]:
        write_wav(render / f"{stem}.wav", np.zeros(SR, dtype=np.int16), list_chunk=False)
    cli.main(["render", str(session / "x.RPP"), "--skip-reaper", "--force", "--publish"])
    assert sorted(p.name for p in (site / "2026-12-06").iterdir())[:2] == ["01 Ghost (take 1).mp3", "02 Black Bar.mp3"]
    assert json.loads((site / "2026-12-06" / "album.json").read_text()) == \
        {"title": "Snow Day"}               # the site reads the date from the folder
    assert not (session / "mp3").exists()
    # disc: numbers them disc-track, with a disc tag.
    (session / "musicbiz.yaml").write_text("band: jacks-and-aces\nsession: 2026-12-06\ndisc: 2\n")
    for stem in ["001", "002", "003", "004", "005"]:
        write_wav(render / f"{stem}.wav", np.zeros(SR, dtype=np.int16), list_chunk=False)
    cli.main(["render", str(session / "x.RPP"), "--skip-reaper", "--force"])
    assert sorted(p.name for p in out.iterdir())[:2] == ["2-01 Ghost (take 1).mp3", "2-02 Black Bar.mp3"]
    tags = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format_tags=disc,track",
                           "-of", "default=nw=1", str(out / "2-02 Black Bar.mp3")],
                          capture_output=True, text=True).stdout
    assert "disc=2" in tags and "track=2/5" in tags
    (session / "musicbiz.yaml").write_text("band: jacks-and-aces\nsession: 2026-12-06\ndisc: two\n")
    with pytest.raises(SystemExit):
        cli.main(["render", str(session / "x.RPP"), "--skip-reaper", "--force"])


def test_save_template_creates_band_from_session(tmp_path, monkeypatch):
    from musicbiz import cli, config
    monkeypatch.setattr(config, "BANDS_DIR", tmp_path / "bands")
    monkeypatch.setattr(cli, "BANDS_DIR", tmp_path / "bands")
    session = tmp_path / "sess"
    renamed = [Channel(0, "guitar jackie"), Channel(1, "drum kick"), Channel(2, "bass")]
    srcs = [reaper.TrackSource(c, Path(f"/r16/AUDIO/MONO-00{c.channel}.WAV"), 10.0) for c in renamed]
    proj, _ = reaper.build_session(reaper.bootstrap_template(renamed), srcs,
                                   [Song(0, 5, "Ghost")], session / "render")
    reaper.save(proj, session / "s.RPP")
    (session / "musicbiz.yaml").write_text("band: snowmound\nsession: s\n")
    assert reaper.track_channels(proj) == {0: "guitar jackie", 1: "drum kick", 2: "bass"}

    cli.main(["save-template", str(session / "s.RPP"), "--band", "Jacks and Aces"])
    s = config.load_settings("Jacks and Aces")
    assert s.band == "jacks-and-aces" and s.display_name == "Jacks and Aces"
    assert [(c.channel, c.name, c.roles) for c in s.channels] == \
        [(0, "guitar jackie", ["guitar"]), (1, "drum kick", ["drums"]), (2, "bass", ["bass"])]
    text = s.template_path.read_text()
    assert "drum kick" in text and "MARKER" not in text and "ITEM" not in text
    assert "band: jacks-and-aces" in (session / "musicbiz.yaml").read_text()


def _settings(tmp_path, band):
    from musicbiz.config import Settings
    return Settings(band=band or "jacks-and-aces", channels=CHANNELS,
                    raw={"name": "Jacks and Aces",
                         "mp3": {"quality": 4}, "reaper_path": "/nonexistent"})


def test_default_session_name(tmp_path):
    import datetime
    import os
    from musicbiz.cli import default_session_name
    cases = [("PROJ007", "PRJ007", "2026-12-05"),
             ("proj002a", "PRJ002", "2026-12-05"),
             ("PROJ000a", "JPSLOWER", "2026-12-05-JPSLOWER"),            # named on the R16
             ("Gig at Joe's", "PRJ003", "2026-12-05-Gig at Joe's"),      # folder renamed
             ("2026-12-05 gig", None, "2026-12-05-gig"),                 # already dated
             ("PROJ004 snowmound oct 6 2025", None, "2025-10-06-snowmound"),  # date in the name wins
             ("PROJ001 snomound Sept 11, 2025", None, "2025-09-11-snomound"),
             ("PROJ000 solo 2020-10-29 i guess", None, "2020-10-29-solo i guess"),
             ("PROJ009 2025-06-24", None, "2025-06-24")]
    for i, (folder, device_name, expected) in enumerate(cases):
        root = tmp_path / str(i) / folder
        (root / "AUDIO").mkdir(parents=True)
        wav = root / "AUDIO" / "MONO-000.WAV"
        write_wav(wav, np.zeros(SR, dtype=np.int16))
        t = datetime.datetime(2026, 12, 5, 12, 14).timestamp()
        os.utime(wav, (t, t))
        if device_name:
            head = b"ZOOM R-16  PROJECT DATA VER0001".ljust(0x34, b" ")
            (root / "PRJDATA.ZDT").write_bytes(head + device_name.encode().ljust(8, b" ") + bytes(64))
        assert default_session_name(load_project(root)) == expected, folder
    plain = load_project(tmp_path / "0" / "PROJ007")
    assert default_session_name(plain, "skylark") == "2026-12-05-skylark"
    assert default_session_name(plain, "2025-01-01 old") == "2025-01-01 old"
    assert default_session_name(load_project(root), "skylark") == "2025-06-24-skylark"


def test_song_titles_number_repeats():
    from musicbiz.cli import song_titles
    assert song_titles(["FAFO", "Red", "fafo ", "FAFO reprise", "FAFO"]) == \
        ["FAFO (take 1)", "Red", "fafo (take 2)", "FAFO reprise", "FAFO (take 3)"]


def test_setup_session_saves_to_setup_not_band(tmp_path, monkeypatch):
    from musicbiz import cli, config
    for mod in (config, cli):
        monkeypatch.setattr(mod, "BANDS_DIR", tmp_path / "bands")
    monkeypatch.setattr(config, "SETUPS_DIR", tmp_path / "setups")
    (tmp_path / "bands" / "jacks-and-aces").mkdir(parents=True)
    band_yaml = tmp_path / "bands" / "jacks-and-aces" / "band.yaml"
    band_yaml.write_text("name: Jacks and Aces\nchannels:\n  - {channel: 0, name: bass, roles: [bass]}\n")
    (tmp_path / "setups" / "stereo-mics").mkdir(parents=True)
    (tmp_path / "setups" / "stereo-mics" / "setup.yaml").write_text(
        "name: stereo-mics\nchannels:\n  - {channel: 0, name: mic L, roles: [room], pan: -1}\n"
        "  - {channel: 1, name: mic R, roles: [room], pan: 1}\ndetection: {active_db: 8}\n")

    s = config.load_settings("Jacks and Aces", setup="stereo-mics")
    assert s.display_name == "Jacks and Aces" and [c.name for c in s.channels] == ["mic L", "mic R"]
    assert s.template_path == tmp_path / "setups" / "stereo-mics" / "template.RPP"
    assert s.detection["active_db"] == 8
    template = reaper.bootstrap_template(s.channels)
    assert [reaper.track_name(t) for t in reaper.tracks(template)] == ["mic L", "mic R"]  # no reverb

    session = tmp_path / "sess"
    srcs = [reaper.TrackSource(c, Path(f"/r16/AUDIO/MONO-00{c.channel}.WAV"), 10.0) for c in s.channels]
    proj, _ = reaper.build_session(template, srcs, [Song(0, 5, "Ghost")], session / "render")
    reaper.save(proj, session / "s.RPP")
    (session / "musicbiz.yaml").write_text("band: jacks-and-aces\nsetup: stereo-mics\nsession: s\n")
    before = band_yaml.read_text()
    cli.main(["save-template", str(session / "s.RPP")])
    assert band_yaml.read_text() == before
    assert not (tmp_path / "bands" / "jacks-and-aces" / "template.RPP").exists()
    assert "mic L" in (tmp_path / "setups" / "stereo-mics" / "template.RPP").read_text()


# --- song library ---------------------------------------------------------------

def _progression(chords, seconds_per_chord, sr=11025, seed=0):
    """Synthesise a chord progression (lists of MIDI notes) with a little noise."""
    rng = np.random.default_rng(seed)
    t = np.arange(int(seconds_per_chord * sr)) / sr
    parts = []
    for notes in chords:
        x = sum(np.sin(2 * np.pi * 440 * 2 ** ((n - 69) / 12) * t) for n in notes)
        parts.append(x + 0.3 * rng.normal(size=len(t)))
    return (np.concatenate(parts) / 4).astype(np.float32)


SONG_A = [[60, 64, 67], [67, 71, 74], [69, 72, 76], [65, 69, 72]] * 12     # C G Am F
SONG_B = [[62, 66, 69], [64, 67, 71], [66, 69, 73], [59, 62, 66]] * 12     # D Em F#m Bm


def test_song_names():
    from musicbiz import songs as sl
    assert sl.base_name("FAFO (reprise)") == "FAFO"
    assert sl.base_name("Wasted (take 2)") == "Wasted"
    rules = sl.NameRules.from_settings({"aliases": {"Ford Tough": "Letter to Gibson"}})
    assert rules.canonical("ford tough (take 1)") == "Letter to Gibson"
    assert rules.canonical("untitled 3") is None
    assert sl.song_key("Summer's Lie") == sl.song_key("summers  lie")
    for fname, expected in [("03 Summer's Lie 420.mp3", "Summer's Lie"),
                            ("Don_t Say 240428.mp3", "Don't Say"),
                            ("Heat_Death_take_2_2025-03-16.mp3", "Heat Death"),
                            ("Black Bar DEMO 138BPM.mp3", "Black Bar"),
                            ("1 chill knife (inst, terrible).mp3", "chill knife"),
                            ("Janine MIX 06012026.mp3", "Janine")]:
        assert sl.name_from_filename(Path(fname)) == expected, fname


def test_library_guesses_other_performance(tmp_path):
    from musicbiz import songs as sl, soundprint as sp
    lib = sl.SongLibrary(tmp_path / "songs", sl.NameRules.from_settings({}))
    assert lib.add("Song A (take 1)", "a1", sp.chroma(_progression(SONG_A, 2.0, seed=1)))
    assert lib.add("Song B", "b1", sp.chroma(_progression(SONG_B, 2.0, seed=2)))
    assert lib.songs() == {"Song A": 1, "Song B": 1}
    # A new, slower performance of A is recognised confidently, with no "?".
    g = lib.guess(sp.chroma(_progression(SONG_A, 2.4, seed=3)))
    assert g.name == "Song A" and g.level == "confident"
    assert g.region_name("untitled 1") == "Song A"
    assert sl.Guess("C# Blues", 0.1, 0.006, "maybe").region_name("x") == "C## Blues #?"
    # Something unlike either song isn't named.
    other = [[61, 65, 68], [63, 66, 70], [68, 72, 75], [58, 61, 65]] * 12
    g = lib.guess(sp.chroma(_progression(other, 2.0, seed=4)))
    assert g.level != "confident"


def test_setup_chosen_from_track_count(tmp_path, monkeypatch):
    from types import SimpleNamespace
    from musicbiz import cli
    monkeypatch.setattr(cli, "SETUPS_DIR", tmp_path)
    monkeypatch.setattr(cli, "list_setups", lambda: ["stereo-mics"])
    (tmp_path / "stereo-mics").mkdir()
    (tmp_path / "stereo-mics" / "setup.yaml").write_text("use_when: {track_count: 2}\n")
    two = SimpleNamespace(track_files={7: "MONO-000.WAV", 8: "MONO-001.WAV"}, tracks={0: 0, 1: 1})
    eight = SimpleNamespace(track_files={i: "x" for i in range(1, 9)}, tracks={})
    assert cli.choose_setup(two, None) == "stereo-mics"
    assert cli.choose_setup(eight, None) is None
    assert cli.choose_setup(two, "none") is None
    assert cli.choose_setup(eight, "stereo-mics") == "stereo-mics"


def test_index_rename_and_exclude(tmp_path):
    from musicbiz import songs as sl, soundprint as sp
    lib = sl.SongLibrary(tmp_path / "songs", sl.NameRules.from_settings({}))
    lib.add("Song A", "a1", sp.chroma(_progression(SONG_A, 2.0, seed=1)))
    lib.add("Song A", "a2", sp.chroma(_progression(SONG_A, 2.3, seed=5)))
    lib.add("Song A", "b-mislabelled", sp.chroma(_progression(SONG_B, 2.0, seed=2)))
    lib.add("Song B", "b1", sp.chroma(_progression(SONG_B, 2.2, seed=6)))
    flagged = dict((e.source, note) for e, _, note in lib.review(dup_cost=0.001))  # clean synthetic takes
    assert "sounds more like Song B" in flagged["b-mislabelled"]
    assert "a1" not in flagged and "a2" not in flagged
    # The user edits index.tsv: rename one, exclude another.
    text = lib.index_path.read_text()
    text = text.replace("Song A\tb-mislabelled", "Song B\tb-mislabelled")
    text = text.replace("Song A\ta2", "-\ta2")
    lib.index_path.write_text(text)
    lib2 = sl.SongLibrary(tmp_path / "songs", sl.NameRules.from_settings({}))
    assert lib2.songs() == {"Song A": 1, "Song B": 2}


def test_exclusion_survives_relearning(tmp_path):
    from musicbiz import songs as sl, soundprint as sp
    lib = sl.SongLibrary(tmp_path / "songs", sl.NameRules.from_settings({}))
    C = sp.chroma(_progression(SONG_A, 2.0, seed=1))
    lib.add("freds noodling", "session:x@1", C, group="session:x")
    lib.add("Song A", "session:x@2", C, group="session:x")
    lib.index_path.write_text(lib.index_path.read_text().replace("freds noodling", "-"))
    # render re-learns the session: forget it, add it again, prune
    lib.remove_group("session:x")
    lib.add("freds noodling", "session:x@1", C, group="session:x")
    lib.add("Song A", "session:x@2", C, group="session:x")
    lib.prune_index()
    assert lib.songs() == {"Song A": 1}
    assert "\t-\tsession:x@1" in lib.index_path.read_text()


def test_archive_converts_to_flac_and_trashes_r16(r16_dir, tmp_path, monkeypatch):
    from musicbiz import audio, cli, songs as songlib
    (r16_dir / "PRJDATA.ZDT").write_bytes(b"ZOOM R-16 PROJECT DATA")
    sessions = tmp_path / "sessions"
    session = sessions / "jacks-and-aces" / "s"
    session.mkdir(parents=True)
    wavs = [read_wav_info(r16_dir / "AUDIO" / f"MONO-{c:03d}.WAV") for c in range(3)]
    srcs = [reaper.TrackSource(ch, w.path, w.duration) for ch, w in zip(CHANNELS, wavs)]
    proj, _ = reaper.build_session(reaper.bootstrap_template(CHANNELS), srcs,
                                   [Song(30, 150, "Ghost")], session / "render")
    rpp = session / "s.RPP"
    reaper.save(proj, rpp)
    (session / "musicbiz.yaml").write_text(f"band: jacks-and-aces\nsession: s\nsource: {r16_dir}\n")
    trashed = []
    monkeypatch.setattr(audio, "move_to_trash", trashed.append)
    monkeypatch.setattr(cli, "reaper_running", lambda: False)
    settings = _settings(tmp_path, None)
    settings.raw["sessions_dir"] = str(sessions)
    monkeypatch.setattr(cli, "load_settings", lambda band=None, *a, **k: settings)

    # Another session still playing the R16 files keeps them out of the Trash.
    other = sessions / "jacks-and-aces" / "t"
    other.mkdir()
    reaper.save(proj, other / "t.RPP")
    cli.main(["archive", str(rpp)])
    assert trashed == []
    back = reaper.load(rpp)
    assert reaper.track_files(back) == [f"audio/MONO-{c:03d}.flac" for c in range(3)]
    assert "<SOURCE FLAC" in rpp.read_text() and str(r16_dir) not in rpp.read_text()
    assert reaper.track_channels(back) == {0: "keys", 1: "d side", 2: "bass"}
    assert (session / "r16" / "PRJDATA.ZDT").read_bytes() == b"ZOOM R-16 PROJECT DATA"
    assert (session / "Backups" / "s-before-archive.rpp-bak").exists()

    # Lossless: same samples, same soundprint.
    flacs = [audio.open_audio(session / f) for f in reaper.track_files(back)]
    assert flacs[0].sample_rate == SR and flacs[0].frames == wavs[0].frames
    assert np.array_equal(flacs[1].segment(SR * 40, SR * 41), wavs[1].segment(SR * 40, SR * 41))
    assert np.allclose(songlib.region_chroma(flacs, 30, 60), songlib.region_chroma(wavs, 30, 60))

    # Once nothing else uses them, a second run trashes the R16 folder.
    (other / "t.RPP").unlink()
    cli.main(["archive", str(rpp)])
    assert trashed == [r16_dir]


def test_flac_tracks_get_a_flac_source(tmp_path):
    srcs = [reaper.TrackSource(CHANNELS[0], Path("audio/MONO-000.flac"), 10),
            reaper.TrackSource(CHANNELS[1], Path("/r16/AUDIO/MONO-001.WAV"), 10)]
    proj, _ = reaper.build_session(reaper.bootstrap_template(CHANNELS), srcs, [], tmp_path / "render")
    text = reaper.rpp.dumps(proj)
    assert "<SOURCE FLAC\n" in text.replace("\r", "") and "<SOURCE WAVE\n" in text.replace("\r", "")


def test_session_meta_keeps_notes(tmp_path):
    from musicbiz.cli import update_session_meta
    import yaml
    (tmp_path / "musicbiz.yaml").write_text(
        "band: snowmound\nsetup: stereo-mics\nsession: s\ncopied_audio: false\n"
        "# my comment\nnotes: |\n  Drums too loud.\n  setup: not a key\n")
    update_session_meta(tmp_path, {"band": "jacks-and-aces", "session": "s",
                                   "audio": "audio", "created": "2026-12-09T22:20:01"},
                        remove=("copied_audio", "setup"))
    text = (tmp_path / "musicbiz.yaml").read_text()
    assert text == ("band: jacks-and-aces\nsession: s\naudio: audio\ncreated: '2026-12-09T22:20:01'\n"
                    "# my comment\nnotes: |\n  Drums too loud.\n  setup: not a key\n")
    assert yaml.safe_load(text)["notes"] == "Drums too loud.\nsetup: not a key\n"


def test_import_of_compressed_tracks(r16_dir, tmp_path):
    """Recordings later squeezed to m4a: decoded for detection, kept as they are."""
    import os
    from musicbiz import audio
    for wav in sorted((r16_dir / "AUDIO").glob("*.WAV")):
        subprocess.run(["ffmpeg", "-v", "error", "-i", str(wav), "-c:a", "aac", "-b:a", "64k",
                        str(wav.with_suffix(".m4a"))], check=True)
        wav.unlink()
    prj = r16_dir / "PRJDATA.ZDT"
    prj.write_bytes(b"ZOOM R-16 PROJECT DATA".ljust(0x600, b"\0"))
    os.utime(prj, (1_700_000_000, 1_700_000_000))
    os.utime(r16_dir, (1_800_000_000, 1_800_000_000))
    proj = load_project(r16_dir)
    assert sorted(proj.files) == [0, 1, 2] and proj.files[0].name == "MONO-000.m4a"
    assert proj.recorded == 1_700_000_000           # the R16's date, not the m4a's
    assert abs(proj.tracks[0].duration - sum(s for s, _ in LAYOUT)) < 0.2
    p = DetectParams()
    envs = np.stack([rms_envelope_db(w, p.window_s) for w in proj.tracks.values()])
    songs = find_songs(envs, p, proj.duration)
    assert songs[0].start == pytest.approx(30 - p.pad_before_s, abs=2.5) and len(songs) == 2

    session = tmp_path / "s"
    copies = audio.convert_recording(r16_dir, session)
    assert copies[proj.files[1].resolve()] == Path("audio/MONO-001.m4a")
    assert (session / "audio" / "MONO-001.m4a").read_bytes() == proj.files[1].read_bytes()
    srcs = [reaper.TrackSource(ch, copies[proj.files[ch.channel].resolve()], 10) for ch in CHANNELS]
    proj_rpp, _ = reaper.build_session(reaper.bootstrap_template(CHANNELS), srcs, [], session / "render")
    assert "<SOURCE VIDEO\n" in reaper.rpp.dumps(proj_rpp).replace("\r", "")
    assert reaper.track_channels(proj_rpp) == {0: "keys", 1: "d side", 2: "bass"}
    m4a = audio.open_audio(session / "audio" / "MONO-000.m4a")
    assert m4a.sample_rate == SR and abs(m4a.duration - proj.tracks[0].duration) < 0.1
    assert len(m4a.segment(SR * 40, SR * 41)) == SR


def test_song_spans_meet_halfway():
    from musicbiz.balance import song_spans
    spans = song_spans([Song(50, 80, "b"), Song(10, 40, "a"), Song(90, 120, "c")], 130)
    assert [(s.start, s.end, s.song.name) for s in spans] == \
        [(0, 45, "a"), (45, 85, "b"), (85, 130, "c")]


def test_balance_rules():
    from musicbiz.balance import balance
    rng = np.random.default_rng(3)
    names = ["vocals", "guitar", "keys1", "keys2", "drums overhead", "drum kick", "bass"]
    usual = {"vocals": -20, "guitar": -18, "keys1": -22, "keys2": -23, "drums overhead": -15,
             "drum kick": -12, "bass": -80}                  # bass: silent track
    songs = [Song(0, 1, f"s{i}") for i in range(12)] + [Song(0, 1, "jam #ignore")]
    loud = rng.normal(0, 3, len(songs))                       # some songs louder overall
    lv = {n: [usual[n] + loud[s] + rng.normal(0, 0.3) for s in range(len(songs))] for n in names}
    lv["vocals"][1] -= 6          # singer off the mic
    lv["vocals"][3] -= 30         # instrumental: not singing
    lv["guitar"][2] += 4          # guitar turned up
    lv["keys1"][4] += 5; lv["keys2"][4] += 5                  # stereo pair moves together
    lv["vocals"][5] -= 1          # under 1.5 dB: left alone
    lv["guitar"][12] += 6         # #ignore regions aren't balanced
    adj = balance(lv, songs)
    assert adj["vocals"][1] == pytest.approx(6, abs=1)
    assert adj["vocals"][3] == 0                       # don't boost the bleed
    assert adj["guitar"][2] == pytest.approx(-4, abs=1)
    assert adj["keys1"][4] == adj["keys2"][4] == pytest.approx(-5, abs=1)
    assert adj["vocals"][5] == 0
    assert all(adj[t][12] == 0 for t in adj) and all(v == 0 for v in adj["bass"])
    changed = sum(1 for t in adj for v in adj[t] if v)
    assert changed == 4                                # nothing else touched


def test_balance_command(tmp_path, monkeypatch):
    from musicbiz import balance, cli
    rng = np.random.default_rng(1)
    layout = [(10, False), (30, True), (10, False), (30, True), (10, False), (30, True), (10, False)]
    root = tmp_path / "rec" / "AUDIO"
    root.mkdir(parents=True)
    srcs = []
    for ch in CHANNELS:
        x = session_signal(layout, rng, loud=3000)
        if ch.name == "bass":
            x[50 * SR: 80 * SR] /= 2                     # 6 dB quieter in the 2nd song
        write_wav(root / f"MONO-{ch.channel:03d}.WAV", x)
        srcs.append(reaper.TrackSource(ch, root / f"MONO-{ch.channel:03d}.WAV", 130))
    songs = [Song(10, 40, "One"), Song(50, 80, "Two"), Song(90, 120, "Three")]
    proj, _ = reaper.build_session(reaper.bootstrap_template(CHANNELS), srcs, songs, tmp_path / "r")
    rpp = tmp_path / "s" / "s.RPP"
    reaper.save(proj, rpp)
    monkeypatch.setattr(cli, "reaper_running", lambda: False)
    monkeypatch.setattr(cli, "load_settings", lambda band=None, *a, **k: _settings(tmp_path, band))
    # REAPER isn't available in tests: measure the recordings themselves instead.
    monkeypatch.setattr(balance, "measure_levels",
                        lambda rpp_path, project, regions, tracks, *a: balance.source_levels(rpp_path, regions, tracks))

    def trim(name):
        p = reaper.load(rpp)
        spans = balance.song_spans(reaper.read_regions(p), 130)
        return balance.trim_db(reaper.find_track(p, name), spans)

    cli.main(["balance", str(rpp), "--dry-run"])
    assert "VOLENV3" not in rpp.read_text()
    cli.main(["balance", str(rpp)])
    assert trim("keys") == [0, 0, 0]
    bass = trim("bass")
    assert bass[0] == bass[2] == 0 and bass[1] == pytest.approx(6, abs=0.6)
    pts = balance.trim_points(reaper.find_track(reaper.load(rpp), "bass"))
    assert [t for t, _ in pts] == [0, 45, 85]           # steps meet halfway between songs
    assert all(len(balance._items(t)) == 1 for t in reaper.tracks(reaper.load(rpp))
               if balance._items(t))                       # items aren't touched
    assert list((tmp_path / "s" / "Backups").glob("s-before-balance-*.rpp-bak"))

    # Hand-set a song's level, move a region: running it again keeps the levels already set.
    p = reaper.load(rpp)
    env = next(c for c in reaper.find_track(p, "keys").children
               if isinstance(c, reaper.Element) and c.tag == "VOLENV3")
    [c for c in env.children if isinstance(c, list) and c[0] == "PT"][2][2] = "0.5"
    for c in p.children:
        if isinstance(c, list) and c[:2] == ["MARKER", "3"] and c[3] == "Three":
            c[2] = "95"
    reaper.save(p, rpp)
    cli.main(["balance", str(rpp)])
    assert trim("keys")[2] == pytest.approx(-6, abs=0.1)
    assert [t for t, _ in balance.trim_points(reaper.find_track(reaper.load(rpp), "keys"))][2] == 87.5
    assert trim("bass")[1] == pytest.approx(bass[1], abs=0.01)
    cli.main(["balance", str(rpp), "--redo"])           # back to the measured balance
    assert trim("keys")[2] == 0
    assert "VOLENV3" not in reaper.rpp.dumps(reaper.strip_session(reaper.load(rpp)))


def test_balance_ignores_noise_lifted_by_effects():
    from musicbiz.balance import balance
    songs = [Song(0, 1, f"s{i}") for i in range(6)]
    heard = {"vocals": [-20, -20, -26, -20, -20, -20], "guitar": [-18] * 6, "keys": [-22] * 6,
             "bass": [-30, -24, -36, -30, -25, -31]}        # amp sim + compressor on hiss
    raw = {"vocals": [-20] * 6, "guitar": [-18] * 6, "keys": [-22] * 6,
           "bass": [-60, -52, -70, -58, -49, -71]}          # nothing played
    adj = balance(heard, songs, raw)
    assert all(v == 0 for v in adj["bass"])
    assert adj["vocals"][2] == pytest.approx(6, abs=0.5)


def _tagged_mp3(path: Path, session: str) -> None:
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "anullsrc=r=8000:cl=mono",
                    "-t", "0.2", "-c:a", "libmp3lame", "-metadata", f"musicbiz_session={session}",
                    str(path)], check=True)


def test_publish_moves_mp3s_to_the_bands_folder(tmp_path, monkeypatch):
    from musicbiz import audio, cli
    site = tmp_path / "site"
    site.mkdir()
    settings = _settings(tmp_path, None)
    settings.raw["publish_dir"] = str(site)
    monkeypatch.setattr(cli, "load_settings", lambda band=None, *a, **k: settings)
    trashed = []
    monkeypatch.setattr(audio, "move_to_trash", lambda p: (trashed.append(p.name), p.unlink()))
    session = tmp_path / "sessions" / "snowmound" / "2026-12-10-miniconcert"
    (session / "mp3").mkdir(parents=True)
    (session / "musicbiz.yaml").write_text("band: snowmound\nsession: 2026-12-10-miniconcert\n")
    sid = f"{settings.band}/2026-12-10-miniconcert"
    for n in ["01 Ghost.mp3", "02 Red.mp3"]:
        _tagged_mp3(session / "mp3" / n, sid)
        (session / "mp3" / n).chmod(0o700)        # as on the exFAT sessions drive
    cli.main(["publish", str(session)])
    dest = site / "2026-12-10-miniconcert"
    assert sorted(p.name for p in dest.iterdir()) == ["01 Ghost.mp3", "02 Red.mp3"]  # no album.json needed
    assert all(p.stat().st_mode & 0o777 == 0o644 for p in dest.iterdir())
    assert not (session / "mp3").exists()
    # Re-rendered and published again: the old MP3s go to the Trash, other files stay.
    (dest / "cover.jpg").write_bytes(b"j")
    (session / "mp3").mkdir()
    _tagged_mp3(session / "mp3" / "01 Ghost (take 1).mp3", sid)
    cli.main(["publish", str(session / "2026-12-10-miniconcert.RPP")])
    assert sorted(p.name for p in dest.iterdir()) == ["01 Ghost (take 1).mp3", "cover.jpg"]
    assert sorted(trashed) == ["01 Ghost.mp3", "02 Red.mp3"]
    # An MP3 there without a session tag stops it, and nothing is trashed or moved.
    (dest / "old.mp3").write_bytes(b"x")
    (session / "mp3").mkdir()
    _tagged_mp3(session / "mp3" / "01 Ghost.mp3", sid)
    with pytest.raises(SystemExit):
        cli.main(["publish", str(session)])
    assert (dest / "01 Ghost (take 1).mp3").exists() and (session / "mp3" / "01 Ghost.mp3").exists()
    assert len(trashed) == 2
    # A hand-set title goes in album.json, keeping what else is there.
    (dest / "old.mp3").unlink()
    (dest / "album.json").write_text('{"notes": "Snowy."}')
    (session / "musicbiz.yaml").write_text("band: snowmound\nsession: 2026-12-10-miniconcert\n"
                                           "title: Live at the Miniconcert\n")
    cli.main(["publish", str(session)])
    assert (dest / "01 Ghost.mp3").exists()
    assert json.loads((dest / "album.json").read_text()) == \
        {"notes": "Snowy.", "title": "Live at the Miniconcert"}
    # So do the session's notes.
    (session / "musicbiz.yaml").write_text("band: snowmound\nsession: 2026-12-10-miniconcert\n"
                                           "notes: >\n  No bass,\n  sadly.\n")
    (session / "mp3").mkdir()
    _tagged_mp3(session / "mp3" / "01 Ghost.mp3", sid)
    cli.main(["publish", str(session)])
    assert json.loads((dest / "album.json").read_text()) == \
        {"notes": "No bass, sadly.", "title": "Live at the Miniconcert"}
    # --metadata-only: album.json catches up with the session, no MP3s move.
    (session / "musicbiz.yaml").write_text("band: snowmound\nsession: 2026-12-10-miniconcert\n"
                                           "title: Miniconcert\n")
    (session / "mp3").mkdir()
    _tagged_mp3(session / "mp3" / "01 Ghost.mp3", sid)     # rendered again, not to publish yet
    published, n_trashed = (dest / "01 Ghost.mp3").stat().st_mtime_ns, len(trashed)
    cli.main(["publish", str(session), "--metadata-only", "--dry-run"])
    assert json.loads((dest / "album.json").read_text())["title"] == "Live at the Miniconcert"
    cli.main(["publish", str(session), "--metadata-only"])
    assert json.loads((dest / "album.json").read_text())["title"] == "Miniconcert"
    assert (dest / "01 Ghost.mp3").stat().st_mtime_ns == published
    assert (session / "mp3" / "01 Ghost.mp3").exists() and len(trashed) == n_trashed
    shutil.rmtree(session / "mp3")
    with pytest.raises(SystemExit):                     # nothing left to publish
        cli.main(["publish", str(session)])


def test_import_two_recordings_one_after_another(r16_dir, tmp_path, monkeypatch):
    import yaml
    from musicbiz import audio, cli
    rng = np.random.default_rng(7)
    second = tmp_path / "PROJ002"
    (second / "AUDIO").mkdir(parents=True)
    for ch in range(3):
        write_wav(second / "AUDIO" / f"MONO-{ch:03d}.WAV",
                  session_signal([(20, False), (100, True), (30, False)], rng))
    settings = _settings(tmp_path, None)
    settings.raw["sessions_dir"] = str(tmp_path / "sessions")
    monkeypatch.setattr(cli, "load_settings", lambda band=None, *a, **k: settings)
    monkeypatch.setattr(cli, "_ensure_template", lambda s: reaper.bootstrap_template(CHANNELS))
    trashed = []
    monkeypatch.setattr(audio, "move_to_trash", trashed.append)

    cli.main(["import", str(r16_dir), str(second), "--band", "jacks-and-aces", "--no-guess",
              "--name", "2026-12-10-two"])
    session = tmp_path / "sessions" / "jacks-and-aces" / "2026-12-10-two"
    proj = reaper.load(session / "2026-12-10-two.RPP")
    first_len = sum(s for s, _ in LAYOUT)
    keys = reaper.find_track(proj, "keys")
    items = [(float(reaper.get_line(i, "POSITION")[1]), next(
        reaper.get_line(c, "FILE")[1] for c in i.children if isinstance(c, reaper.Element)))
        for i in keys.children if isinstance(i, reaper.Element) and i.tag == "ITEM"]
    assert items == [(0, "audio/1/MONO-000.flac"), (pytest.approx(first_len + 5), "audio/2/MONO-000.flac")]
    regions = reaper.read_regions(proj)
    assert len(regions) == 3 and regions[2].start == pytest.approx(first_len + 5 + 20, abs=3)
    meta = yaml.safe_load((session / "musicbiz.yaml").read_text())
    assert meta["sources"] == [str(r16_dir), str(second)]
    assert sorted(trashed) == sorted([r16_dir, second])

    # The track reads back as one timeline: part 2's audio where its item sits.
    tl = audio.track_audio(keys, session)
    start = round((first_len + 5 + 30) * SR)
    assert np.array_equal(tl.segment(start, start + SR),
                          read_wav_info(second / "AUDIO" / "MONO-000.WAV").segment(30 * SR, 31 * SR))
    assert not tl.segment(round((first_len + 1) * SR), round((first_len + 4) * SR)).any()  # the gap


def _prjdata(track_files: dict[int, str]) -> bytes:
    data = bytearray(b"ZOOM R-16 PROJECT DATA".ljust(0x600, b"\0"))
    for t, f in track_files.items():
        data[0x4A8 + 16 * (t - 1): 0x4A8 + 16 * (t - 1) + len(f)] = f.encode()
    return bytes(data)


def test_channels_follow_r16_track_table(r16_dir, tmp_path):
    """Track 2 empty, recorded later: the R16 numbers files in the order made,
    so track 3 is MONO-001 and track 2 is MONO-002."""
    from musicbiz import cli
    table = {1: "MONO-000.WAV", 2: "MONO-002.WAV", 3: "MONO-001.WAV"}
    (r16_dir / "PRJDATA.ZDT").write_bytes(_prjdata(table))
    write_wav(r16_dir / "AUDIO" / "MONO-007.WAV", np.zeros(SR))   # on no track
    proj = load_project(r16_dir)
    assert proj.track_files == table
    assert {ch: f.name for ch, f in proj.files.items()} == \
        {0: "MONO-000.WAV", 1: "MONO-002.WAV", 2: "MONO-001.WAV"}
    assert proj.tracks[1].path.name == "MONO-002.WAV"

    # save-template reads the same table from the session's copy of the project file
    session = tmp_path / "session"
    (session / "r16").mkdir(parents=True)
    (session / "r16" / "PRJDATA.ZDT").write_bytes(_prjdata(table))
    channel_of = cli._session_channel_of(session)
    assert channel_of("audio/MONO-002.flac") == 1 and channel_of("audio/MONO-001.flac") == 2
    assert channel_of("audio/2/MONO-001.flac") is None     # no r16/2/ here


def test_region_name_tags():
    from musicbiz.tags import TagError, escape, parse_regions
    names = ["Red", "Jam #x! #1", "Wasted #i", "Ages", "Free #INCLUDE! #maybe",
             "C## Blues #oneon", "Olida #ignore", "Gone #?", "Hum #x #1"]
    got = [(t.title, t.render, t.learn, t.maybe) for t in parse_regions(names)]
    assert got == [("Red", True, True, False),
                   ("Jam", False, False, False),      # #x! from here on; #1 just this one
                   ("Wasted", True, True, False),     # a region's own tag beats the default
                   ("Ages", False, True, False),
                   ("Free", True, True, True),
                   ("C# Blues", True, True, False),
                   ("Olida", False, False, False),
                   ("Gone", True, True, True),
                   ("Hum", False, False, False)]
    assert [t.ignored for t in parse_regions(["Olida #ignore", "Hum #x", "Hum #x #1"])] == \
        [True, False, True]
    assert escape("C# Blues") == "C## Blues"
    for bad in ["Red #xx", "Red #", "Red #x #i", "Red #ignore #oneon", "Red #ig", "Red #?!", "Red #maybe!", "Red #x,"]:
        with pytest.raises(TagError):
            parse_regions(["Fine", bad])
    with pytest.raises(TagError) as e:
        parse_regions(["A #nope", "B", "C #z"])
    assert "'A #nope'" in str(e.value) and "'C #z'" in str(e.value)


def test_sessions_sharing_a_publish_folder(tmp_path, monkeypatch, capsys):
    """destination: puts several sessions in one folder. Each replaces only its own
    MP3s (known by their session tag); a clashing name gets the session's name
    added, and album.json fixes the order when the numbers alone don't."""
    from musicbiz import audio, cli
    site = tmp_path / "site"
    site.mkdir()
    settings = _settings(tmp_path, None)
    settings.raw["publish_dir"] = str(site)
    monkeypatch.setattr(cli, "load_settings", lambda band=None, *a, **k: settings)
    trashed = []
    monkeypatch.setattr(audio, "move_to_trash", lambda p: (trashed.append(p.name), p.unlink()))

    def rendered(session, names, extra=""):
        d = tmp_path / "sessions" / session
        (d / "mp3").mkdir(parents=True, exist_ok=True)
        (d / "musicbiz.yaml").write_text(f"band: x\nsession: {session}\ndestination: Winter\n{extra}")
        for n in names:
            _tagged_mp3(d / "mp3" / n, f"{settings.band}/{session}")
        return d

    dest = site / "Winter"
    order = lambda: json.loads((dest / "album.json").read_text())["songs"]
    a = rendered("2026-12-01", ["01 Ghost.mp3", "02 Red.mp3"])
    cli.main(["publish", str(a)])
    assert json.loads((dest / "album.json").read_text()) == {"date": "2026-12-01"}  # "Winter": no date
    b = rendered("2026-12-08", ["01 Wax.mp3", "02 Red.mp3"], "title: Winter Songs\n")
    before = {p.name: p.stat().st_mtime_ns for p in dest.iterdir()}
    capsys.readouterr()
    cli.main(["publish", str(b), "--dry-run"])             # says what it would do, does nothing
    out = capsys.readouterr().out
    assert {p.name: p.stat().st_mtime_ns for p in dest.iterdir()} == before
    assert sorted(p.name for p in (b / "mp3").iterdir()) == ["01 Wax.mp3", "02 Red.mp3"]
    assert "02 Red.mp3 would be named 02 Red (2026-12-08).mp3" in out
    assert '"title": "Winter Songs"' in out and "sets the order of 4 songs" in out
    assert "nothing was changed" in out
    cli.main(["publish", str(b)])
    assert sorted(p.name for p in dest.glob("*.mp3")) == \
        ["01 Ghost.mp3", "01 Wax.mp3", "02 Red (2026-12-08).mp3", "02 Red.mp3"]
    assert audio.mp3_session(dest / "02 Red (2026-12-08).mp3") == f"{settings.band}/2026-12-08"
    assert order() == [{"file": "01 Ghost.mp3", "track": 1}, {"file": "02 Red.mp3", "track": 2},
                       {"file": "01 Wax.mp3", "track": 3}, {"file": "02 Red (2026-12-08).mp3", "track": 4}]
    assert json.loads((dest / "album.json").read_text())["title"] == "Winter Songs"
    assert json.loads((dest / "album.json").read_text())["date"] == "2026-12-08"   # the newer
    rendered("2026-12-01", ["01 Ghost.mp3"])           # re-rendered without Red
    cli.main(["publish", str(a)])
    assert trashed == ["01 Ghost.mp3", "02 Red.mp3"]
    assert json.loads((dest / "album.json").read_text())["date"] == "2026-12-08"   # kept
    # 01 Ghost, 01 Wax, 02 Red (2026-12-08): the numbers alone get it right now
    assert "songs" not in json.loads((dest / "album.json").read_text())
    # As discs, the numbers say it all: album.json loses its song order.
    rendered("2026-12-01", ["1-01 Ghost.mp3"], "disc: 1\n")
    cli.main(["publish", str(a)])
    rendered("2026-12-08", ["2-01 Wax.mp3", "2-02 Red.mp3"], "disc: 2\n")
    cli.main(["publish", str(b)])
    assert sorted(p.name for p in dest.glob("*.mp3")) == ["1-01 Ghost.mp3", "2-01 Wax.mp3", "2-02 Red.mp3"]
    assert "songs" not in json.loads((dest / "album.json").read_text())


def test_album_json_keeps_other_entries():
    from musicbiz import album
    config = {"notes": "n", "songs": [{"file": "../Other/Song.mp3", "track": 8},
                                      {"file": "gone", "track": 2}, "kept.mp3",
                                      {"file": "01 Red", "track": 5}]}
    files = {"01 Red.mp3": "a/2", "01 Wax.mp3": "a/1"}     # by name, Red would come first
    new = album.update_config(config, files, None, {"01 Red.mp3", "01 Wax.mp3", "kept.mp3"})
    assert new["songs"] == [{"file": "../Other/Song.mp3", "track": 8}, "kept.mp3",
                            {"file": "01 Wax.mp3", "track": 1}, {"file": "01 Red.mp3", "track": 2}]
    import datetime as dt
    d = dt.date(2026, 12, 8)
    assert album.update_config({}, {}, None, set(), d) == {"date": "2026-12-08"}
    assert album.update_config({"date": "2027-01-01"}, {}, None, set(), d) == {"date": "2027-01-01"}
    assert album.update_config({"date": "2026-01-01"}, {}, None, set(), d) == {"date": "2026-12-08"}
    assert album.update_config({"date": "spring"}, {}, None, set(), d) == {"date": "spring"}
    assert album.update_config({}, {}, None, set(), d, "2026-12-08 practice") == {}
    assert album.update_config({}, {}, None, set(), d, "26-12-01") == {"date": "2026-12-08"}
    assert album.update_config({}, {}, None, set(), d, "2027") == {}
    assert album.folder_date("2025_05_16 x") == dt.date(2025, 1, 1) and album.folder_date("99-01-02") == dt.date(1999, 1, 2)
    assert album.site_order(["10 B.mp3", "x.mp3", "2-01 C.mp3", "02 A.mp3"]) == \
        ["02 A.mp3", "10 B.mp3", "2-01 C.mp3", "x.mp3"]


def test_macos_dot_underscore_files_are_skipped(tmp_path):
    """On an exFAT drive macOS writes "._name" beside files; they're not audio."""
    from musicbiz import audio
    (tmp_path / "01 Red.mp3").write_bytes(b"x")
    (tmp_path / "._01 Red.mp3").write_bytes(b"x")
    assert [p.name for p in audio.listdir(tmp_path, "*.mp3")] == ["01 Red.mp3"]
    assert audio.hidden(tmp_path / ".x" / "a.wav", tmp_path) and not audio.hidden(tmp_path / "a.wav")


# --- helper (JSON interface for the Jam Session app) ---------------------------

def test_helper_usage_and_bands(tmp_path, monkeypatch, capsys):
    import io
    import json
    from musicbiz import config, helper
    assert helper.main(["nope"]) == 2
    assert "usage" in json.loads(capsys.readouterr().out)["error"]
    band = tmp_path / "bands" / "test-band"
    band.mkdir(parents=True)
    (band / "band.yaml").write_text("name: Test Band\nchannels:\n- {channel: 0, name: bass, roles: [bass]}\n")
    monkeypatch.setattr(config, "BANDS_DIR", tmp_path / "bands")
    monkeypatch.setattr(config, "SETUPS_DIR", tmp_path / "setups")
    monkeypatch.setattr("sys.stdin", io.StringIO("{}"))
    assert helper.main(["bands"]) == 0
    out = json.loads(capsys.readouterr().out)
    assert out == {"bands": [{"id": "test-band", "name": "Test Band", "publish_dir": None,
                              "channels": [{"channel": 0, "name": "bass", "roles": ["bass"]}]}],
                   "setups": []}


def test_helper_reports_errors_as_json(capsys, monkeypatch):
    import io
    import json
    from musicbiz import helper
    monkeypatch.setattr("sys.stdin", io.StringIO('{"recordings": ["/nonexistent"]}'))
    assert helper.main(["analyze"]) == 1
    assert "nonexistent" in json.loads(capsys.readouterr().out)["error"]
