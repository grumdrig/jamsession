MusicBiz
========

This project is comprised of tools to turn raw multirack recordings of many
songs into well-mixed individual mp3s.

Multitrack files take the form of the example found in the R16 folder. They
are produced by a Zoom R-16 multitrack recorder. They record a practice
session during which many songs are performed.

These are the steps involved in a human processing them to produce individual
song MP3's. The goal of this project is to automate as much of this as
possible.

A new Garage Band project is started, with a Drummer track in it. The Drummer
track is not used for drums but to mark the position of each song in the
recording as will be explained later. We can call this the layout track.

It could be that an Arrangement track would serve the same purpose better.

Then the up-to 8 tracks found in the R16 file are inserted into the Garage
Band project, creating 8 parallel tracks in the GB file. The tracks are named
per their content (guitar, vocals, drums, etc). 

Certain configurations are made for each track, such as adjusting levels,
adjusting reverb, or balance, before even listening to them, once they are
identified.

By listening to different parts of the recording, the songs are identified,
and their start and stop points. For each, a drummer section with all drums
removed is placed, spanning from the start to the end of the song. It is
labelled with the name of the song.

An example of a GB project which had been so processed is in the "GB" folder.

For each song, listening to the song, final adjustments are made to make the
song sound as good as possible. Then the layout track drum part for that song
is selected. The the "Export marked song GB" Keyboard Maestro macro is
executed, which selects the part of the recording spanned by the layout item,
takes the name from that layout section, and exports that song to an mp3.

Automated workflow (REAPER)
---------------------------

GarageBand's project format is closed, so the project now targets REAPER,
whose .RPP project files are plain text. More than one band is recorded this
way, so channel names and mix settings live in a per-band profile under
`bands/<band>/` (`band.yaml` plus `template.RPP`).

1. `musicbiz import <R16 project dir> [--band <band>] [--name NAME] [--setlist FILE]`
   detects the songs (drums and bass go quiet between songs) and writes
   `sessions/<band>/<name>/<name>.RPP`. The name is the
   recording date followed by the project name set on the R16 (if it isn't
   the default `PRJnnn`), or the folder name (if it isn't the default
   `PROJnnn`), or nothing (just the date). It is also the album name in the MP3s. It uses the band's template, adds one
   track per R16 input pointing at a lossless FLAC copy in the session's `audio/`
   folder (the R16 folder is then moved to the Trash), and adds one region per
   song.
2. In REAPER, check and adjust the region boundaries, rename the regions to
   the song titles (no track numbers needed), and tweak the mix. Save.
3. `musicbiz render <project.RPP>` renders each region and converts it to a
   tagged MP3 named `NN Title.mp3` in the session's `mp3/` folder (the band's
   `publish_dir` is where they go when published; render prints the `mv`),
   where NN is the song's position in the timeline. A song played twice can
   use the same region name both times.
4. `musicbiz save-template <project.RPP> [--band "Band Name"]` makes this
   session's tracks, FX, levels and sends the band's default for future
   sessions (dropping audio, regions and automation envelopes, which are
   timed to one session), and records the track names in the band's `band.yaml`. Giving a
   band that doesn't exist yet creates it.

Recordings made a different way than the band's usual setup (e.g. only the
R16's built-in stereo mics) use a setup. It's picked automatically from its
`use_when` rule (e.g. `track_count: 2`), or set with `import --setup <name>`. A setup lives in
`setups/<name>/` (`setup.yaml` + `template.RPP`) and supplies the tracks, mix
and detection settings, while the band supplies the name used for export and
tags. `save-template` on such a session updates the setup, not the band.

Song names are guessed on import from a per-band library of "soundprints":
chroma (12 pitch-class) profiles over time, compared between performances
with dynamic time warping so tempo drift and different mixes don't matter.
A guess is used as is when it clearly beats the next-best song, gets a "?"
when it's only plausible, and is otherwise left as "untitled N". Rendering
a session teaches the library its named songs, and older recordings can be
added with `songs seed`. In tests on the Jacks and Aces archive, the closest
match was the right song 92% of the time, and confident guesses were right
about 98% of the time.

Songs are found from the rhythm tracks (drums and bass, which stop between
songs). Each song is then extended outwards to cover intros and endings
without drums, for as long as the overall sound stays continuously loud.
Talking between songs is too choppy to count.

What the R16's PRJDATA.ZDT provides: the project name (offset 0x34) and a
table of which WAV is on which of the 16 tracks (offset 0x4A8), plus fader
and pan values. It does not record which inputs or mics were used, so
recordings made with the built-in mics are recognised by having 2 tracks.

Without --band, import works out the band by running song detection and
name guessing with each band's library. It picks the band with at least 2
confidently recognised songs and at least twice as many as any other band;
otherwise it asks for --band.

Each band's song library has an editable list, `songs/index.tsv`. Renaming a
recording or excluding it (`-`) there takes effect immediately, and
`songs review` flags recordings that sound more like another song.

Other commands: `musicbiz detect <dir>` (only print the detected songs),
`musicbiz band add <name> --from <band>`, `musicbiz band list`,
`musicbiz init-template --band <band> --force`.
