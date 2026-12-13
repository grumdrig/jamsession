# MusicBiz

Turns Zoom R16 multitrack practice recordings into individually mixed and tagged
MP3s, one per song, using REAPER for mixing. See [DESIGN.md](DESIGN.md) for background.

## Setup

Requires REAPER, ffmpeg and Python 3.11+.

    python3 -m venv .venv && .venv/bin/pip install -e '.[dev]'

Then run the tool as `./musicbiz` from the project root.

## Usage

    ./musicbiz import /Volumes/R16/PROJ003 [--name skylark] [--open]

Finds the songs, recognises the band from them (or pass `--band "Jacks and Aces"`), and
creates `sessions/<band>/<YYYY-MM-DD-name>/…RPP` from the band's template, with one
region per song (`--open` opens it in REAPER when it's done). The date is one written in the folder name, else when it was recorded.
The name is `--name`, or the project name set on the R16, or the folder name if you
renamed it (minus `PROJnnn` and the date); with none of those, the session is just the date.

The recording is copied into the session as lossless FLAC (`audio/`, about 40% of the WAV
size; each file is checked sample for sample), with the R16's own project files in `r16/`.
A session recorded in two parts (say the R16 was stopped and a new project started) can
be imported as one: `./musicbiz import PROJ003 PROJ004` lays the second recording's tracks
after the first's, 5 seconds later, on the same tracks. The name and date come from the
first; each part's audio is kept in its own folder (`audio/1/`, `audio/2/`).

Tracks that were compressed after recording (e.g. `MONO-000.m4a`) work too and are kept
as they are (REAPER plays and renders them just like FLAC).
A date in the folder name (`2025-10-06`, `oct 6 2025`, `sept 11, 2025`) is used as the session
date; otherwise it's when the tracks were recorded.
The R16 folder then goes to the Trash; add `--keep-original` to keep it.
Older sessions that still play WAVs from an R16 folder: `./musicbiz archive <session.RPP>`
(quit REAPER first) does the same for them. A folder is only trashed once no session uses it.
Settings and notes for a session go in its `musicbiz.yaml` (see below).

In REAPER: adjust the region edges, name each region after its song (no numbers),
tweak the mix, then save and close. Tags in a region's name change how it's treated:

- `#exclude` or `#x`: don't render it (the other songs keep their numbers).
- `#include` or `#i`: render it (the default).
- `#oneoff` or `#1`: don't add it to the song fingerprint library (e.g. a
  one-time jam or partial song).
- `#oneon`: add it to the song library (the default).
- `#maybe` or `#?`: the name is a guess made by the tool, to be confirmed or corrected
- `#ignore`: not a song (talking, noodling): not rendered, not learned, and `balance`
  leaves it alone.

A `!` after a tag makes it the default from that region on, until another `!`
tag changes it: `Jam #x!` … `Red #i!` leaves out everything in between. A tag
on a single region overrides the default. Tags are left out of the MP3's
title. If the title is meant to contain a `#` character, `##` is interpreted
as a single `#` rather than as a tag indicator. An unknown tag (or a lone
`#`) is an error.

For per-song levels (quit REAPER first):

    ./musicbiz balance <session.RPP> [--dry-run] [--open]

gives each track a **Trim Volume** line with one flat step per song (steps meet halfway
between songs). It's applied after the track's effects, so to change a song's level on a
track, drag that song's segment of the line up or down. (Item volume won't do: it comes
before the effects, and a compressor undoes it.)
The first run also sets the steps to bring each song back to the session's usual mix,
measured on what you hear (REAPER renders every song of every track, about a minute): if
the vocals sit 4 dB lower against the band in one song than they usually do, that song's
vocal step is raised 4 dB. Differences under 1.5 dB are left alone, changes are capped at
±6 dB, tracks with nothing on them or not playing in a song aren't touched, and stereo
pairs move together. Run it again after moving regions: levels already set are kept.
`--redo` measures again (replacing them), `--flat` only adds the steps, `--dry-run` shows
the changes without making them, `--open` opens the project in REAPER afterwards.
`save-template` never keeps per-song levels.

    ./musicbiz render sessions/jacks-and-aces/2026-12-05-practice/2026-12-05-practice.RPP

Writes `NN Song.mp3` files to the session's `mp3/` folder. Songs played more than once
get "(take N)". It always renders every region, whatever REAPER's Render dialog is set to,
and refuses while any name is still marked `#?` (fix it and save first, or add `--force`).

    ./musicbiz publish sessions/snowmound/2026-12-10-miniconcert

Moves the session's MP3s to the band's `publish_dir` (in its `band.yaml`), in a folder named
after the session (or its `destination`), e.g. `~/Music/snowmound.com/jaxprax/2026-12-10-miniconcert`,
and updates that folder's `album.json`: the album's `title` and `notes` if the session has
them (replacing what's there), and its
`date`, to the session's date (from its name) if that's newer than the album's date: the one
in `album.json`, or else the one snowmound.com reads from the folder name. (So a folder named
after its only session needs no date in `album.json`.)
Publishing again after a re-render moves the MP3s that session published there before to the
Trash. Published MP3s are never changed (snowmound.com identifies songs by a hash of the file).

Sessions with the same `destination` share its folder. Each MP3 carries a tag naming its session
(`musicbiz_session`, e.g. `snowmound/2026-12-10-miniconcert`), so a session only ever replaces
its own files; an MP3 in the folder without that tag (e.g. not from musicbiz) stops the
publish: move it away first. An MP3 with the same name as another session's gets the session's
name added (`02 Red (2026-12-08).mp3`; the site takes titles from the tags). The site orders
songs by the number at the start of their names, so give each session a `disc`, or `publish`
sets the order in `album.json`: sessions one after another, by date. It manages only its own
songs' entries there; anything else in `album.json` is kept.
`publish --dry-run` shows what it would move, trash and write, without changing anything.
`publish --metadata-only` just updates `album.json` (title, notes, date, order) after you've
changed the session's `musicbiz.yaml`, without publishing its MP3s again.
`render --publish` renders and publishes in one go.


    ./musicbiz save-template <session.RPP>

Makes this session's tracks and mix the band's default (without its audio, regions or
automation). Add `--band "New Band"` to
create a new band from the session.

### The session's `musicbiz.yaml`

Each session folder has a `musicbiz.yaml`. `import` writes the first part; the settings
below it are yours to add. The tools only ever change their own lines, so your settings,
notes and `#` comments are kept, even through a re-import with `--force`.

```yaml
title: Live at the Miniconcert
notes: |
  Room mics too close to the drums. Good take of Heat Death.
# not published: redo the vocals on Ages
destination: 2026-12 Winter
disc: 2
```

Settings you can add:

- `title`: the album's name. `render` uses it for the MP3s' album tag (from the next
  render), and `publish` puts it in the album's `album.json` as its title on snowmound.com.
  Without one, the album tag is the `destination` (or the session name), and the site
  makes a title from the folder name.
- `notes`: notes about the recording. `publish` puts them in `album.json` as the album's
  notes, replacing any there, so they're public; keep private remarks in `#` comments.
  Text, or a list of paragraphs.
- `destination`: the folder in the band's `publish_dir` that `publish` puts the MP3s in;
  without one, it's the session name. Sessions with the same `destination` make one album.
- `disc`: a number from 1 to 99, for albums made of several sessions. `render` numbers the
  MP3s disc-track (`2-01`, `2-02`, …) and gives them a disc tag, and `publish` puts the
  sessions in disc order.

Written by the tools (only change them if the description says so):

- `band`: the session's band, from `import --band` (or the band whose songs it recognised).
  Every later command (`render`, `balance`, `publish`, `archive`, `songs learn`,
  `save-template`) uses that band's settings, template, song library and `publish_dir`;
  their `--band` overrides it. `save-template --band` changes it.
- `setup`: the recording setup (`setups/<setup>/`) it was imported with, from
  `import --setup` or chosen by the recording's tracks; absent for the band's usual setup.
  The same commands then use the setup's tracks and template, and `save-template` updates
  the setup rather than the band. `save-template --setup` changes it.
- `session`: the session's name, from `import` (the date, plus `--name` or a name from the
  R16 folder). Don't edit it: `render` tags the MP3s with it (`musicbiz_session`) and the
  song library files the session's songs under it, so that rendering and publishing again
  replace the session's own earlier ones; `publish` also takes the album's date from it.
- `source`: the R16 folder it was imported from. `archive` uses it to move that folder to
  the Trash once no session needs it.
- `sources`: every R16 folder, for a session imported from several (`import A B`).
  Just a record.
- `r16_project`: the project name stored on the R16. Just a record.
- `audio`: the folder in the session holding its own copy of the recording (always
  `audio`), written by `import` and `archive`. Just a record.
- `created`: when `import` made the session. Just a record.
- `archived`: when `archive` switched an older session from the R16's WAVs to its own
  FLACs (removed by a re-import). Just a record.

Older sessions may also have `copied_audio`, which `import --force` and `archive` remove.

### Song names

`import` guesses each song's name from the band's song library. A confident guess is
used as is; a weaker one gets tagged with `#?` (e.g. `Red #?`), and anything else stays `untitled N`.

After rendering, `render` adds the session's named songs to the library, except regions
tagged `#?` (the name may be wrong), `#1` or `#ignore`; `(take N)` / `(reprise)` count as the
same song. (A `#?` region is still rendered, with `--force`: `render` otherwise refuses
while any are left.)

The identity of a song is determined using the
file **`bands/<band>/songs/index.tsv`**, which maps an audio fingerprint to
the song name for every recording in the library, and also where it came
from. Edit erroneous entries to correctly map fingerprints to their correct
song name, if the name gotten from the source file is in error.

If the fingerprint should not be used for detection (e.g. a broken or half
song, or a one-off jam), set the name to `-`. It will stay excluded thus even
if the session is rendered again or the folder is seeded again.

Changes apply the next time the library is used. Other names for a whole song
(`Ford Tough: Letter to Gibson`) go under `songs: aliases:` in the band's `band.yaml`.

The `song` command deals with the fingerprint database:

    ./musicbiz songs list --band "Jacks and Aces"

lists songs and how many fingerprints there are of each.

    ./musicbiz songs review --band "Jacks and Aces"

compares every recording in the library with every other, and flags ones that sound more
like another song than like the other recordings filed under their own name. It only fills
in index.tsv's `check` column: listen, then fix the name there, set it to `-`, or leave it.

    ./musicbiz songs seed <folder> --band X

adds old recordings to the fingerprint db, with song titles gleaned from their
filenames. (By default this command does a dry run; use `--apply` to actually
store the records.)

A recording made a different way than the band's usual setup gets a matching setup from
`setups/`. `stereo-mics` (the R16's built-in mics: two tracks panned hard left and right,
no reverb) is picked automatically when only 2 tracks were recorded. Override with
`--setup <name>`, or `--setup none`. That session's `save-template` updates the setup,
not the band.

Other commands: `./musicbiz detect <R16 dir> --band X` (print the songs only),
`./musicbiz band list`, `./musicbiz band add <name> --from <band>`.
`./musicbiz <command> -h` shows the options.

## Configuration

- `config.yaml`: export folder, REAPER path, MP3 quality, song-detection settings.
- `bands/<band>/band.yaml`: the band's display name and which R16 input is which track.
- `bands/<band>/template.RPP`: the band's REAPER mix, kept up to date by `save-template`.
- `bands/<band>/songs/`: the band's song library (one small file per known performance).
- `setups/<setup>/`: alternative recording setups any band can use (`setup.yaml` + `template.RPP`).

Tests: `.venv/bin/pytest`
