Phase 2 plan
============

Next I'd like to work on an app to replace Reaper, that's focused on the tasks
I use Reaper for now. Let's call the new app Practice Space.

My idea is for it to be a native Mac app, but you (claude) had suggested a web
app earlier. I'd like to hear the pros and cons of that as you see them.

The interface would look much like Reaper or Garage Band but focused on the
workflow I use with music biz currently. I'll go through the steps of
converting raw recordings to published songs as I picture them.

It would start with a Import command and I would locate an R16 folder.
PS (Practice Space) would bring up a dialog wizard where I could see and edit
the date of the recording, optionally assign a name to the session, and
select a band, or no band, or auto-detect. There would be a small music play
control showing the waveform and allowing me to play or pause or jump around
in the timeline so that I can identify the band myself. The program could be
converting the audio to FLACs to a temporary folder in the background while
this is going on.

When this is all determined, PS would create the session and assign track
names and effects and so on from the band template, if any, and slice up the
recording into individual songs with guesses as to their names. I would then
check that nothing was missed or that two songs weren't combined into one.
The controls for this would be streamlined compared to Reaper under the
assumption that I would be mainly working with the starts and stops of
regions, and adding or splitting or removing them.

Next I would pick songs and go into individual editing of each one - primarily
setting levels and adjusting effects on tracks. The start and stop of each
individual track could be adjusted too, so that late noodling by on
instrument could be removed. All effects on the track would have individual
control at the bottom of the screen, in one large area.

Rather than encoding flags in the region names there would be selectors to
enable fingerprinting of the track and sharing of the track, or not.

Then I could tell the app to export everything from the session. Each track
would have an embedded ID save in the session file that is added to the
resulting mp3 so that in the case of reexport, the track would just update
the existing one. Soundmound could use this rather than fingerprinting tracks
itself, in the way it uses the soundmound_id tag now. It should be possible
to change the id in the rare case I'd want to publish different versions of
the same recording.

File format: There'd be plusses and minuses to using Reaper's file format to
store the data for the session. I'd like to consider this.

Where things stand (handoff, 2026-12-16)
========================================

Read this first. The sections after it are the original request, the agreed
plan, and what each phase found.

Done
----

- Phases 0 to 4 (engine, session format, helper, session window, song
  view, export and publish), and most of phase 5 (the import dialog),
  plus a welcome window. Details in the
  "Phase N results" sections at the end.
- Launch: reopens the session that was open when the app quit; otherwise a
  welcome window (Import Recording…, Open Session…, recent sessions).
  Closing the last session or cancelling an import shows it again. The
  standard launch Open panel is turned off (AppDelegate in App/Welcome.swift).
- Import (File > Import Recording…, ⌘I): standard Open dialog for R16
  folder(s), then the import dialog: preview player with waveform and the
  songs found ("Identified N songs"), Session Date, Session Name, Band (no
  default; "Recognizing (x%)…", then "Recognized as X", which gets selected
  unless the user picked one; Import is disabled until a band or "No band"
  is chosen), Save in (with "Will be saved as X.jamsession", or a red
  warning if that name exists), "Move source recordings to trash after
  import" (off by default). FLAC encoding ("Encoding audio as FLAC (n/N)")
  and band recognition run in the background into a hidden
  `.importing-<uuid>` folder in the destination, removed on cancel/quit and
  at the next launch.

Next
----

1. Song view rounds 3 and 4 are done (see the sections at the end); ask
   the user how the song-selection model feels in hand testing.
2. Phase 4 follow-ups: publish for real (to the band's snowmound.com
   folder) once the user is happy with a session; see "Not verified yet".
   Possibly faster renders (one engine per lane for several songs, rather
   than one per song: each new engine re-indexes the FLACs).
3. Phases 5 and 6 are done (the library was copied out of musicbiz on
   2026-12-17).
4. Phase 7 is done: the app no longer runs Python (see "Phase 7 results").
   python/ stays as musicbiz's reference code and tests; jamprobe's
   `compare` still runs it. It could be deleted once nobody needs that.

Not verified yet
----------------

- Publishing to the real snowmound.com folder, and Add to the song
  library from the app: tested only into a scratch copy of the published
  2026-12-12 folder (app and jamprobe) and against a copy of the library
  (jamprobe learn). The first real publish of 2026-12-12 replaces the 13
  MP3s musicbiz published there (9 keep their IDs, so their plays).
- Whether the master limiter (new in phase 4) colours the sound.

- The sessions drive (/Volumes/Showbiz) format: saving relies on hard links
  to avoid copying the audio; exFAT may not support them. Check when it's
  mounted (`diskutil info /Volumes/Showbiz`).
- Whether Apple's effects are good enough: the user said the controls
  "seem to work fine" but it's hard to judge without a friendlier mixer
  (song view's effects panel is that friendlier mixer; ask again).
- The user checked phase 3's first version (song levels switching, trim
  fades, trim handles, double-click, Suggest Levels): all fine. The
  effects' quality hasn't had a real test yet.
- The redesign after that (track headers, per-song effects, one-line song
  list) and the second round of changes have been checked only by
  snapshots and tests: the song list rows (the sidebar doesn't draw in
  snapshots), meters while playing, the instrument menu, double-click
  renaming, dragging tracks to reorder, the level bubble while dragging,
  the title's stop button, mute/level in song view.

The user confirmed (2026-12-16) that closing the last session brings back
the welcome window and that a complete import through the dialog works.

Test sessions
-------------

`/tmp/jamprobe/sessions/` holds throwaway test sessions; the user doesn't
need them kept and is importing more to test. `/tmp/jamprobe` also has test
leftovers (FLAC copy, renders, small scripts); fine to delete.

Where things are
----------------

- Repo: `~/src/jamsession`, public at github.com/grumdrig/jamsession
  (remote `origin`; remote `musicbiz` is the local musicbiz clone it came
  from). The musicbiz CLI isn't maintained here any more.
- Library: `~/Music/Jam Session/` (or `$JAMSESSION_LIBRARY`): `bands/`
  (band.yaml, song libraries, template.RPP, mix.json) and `setups/`.
  **Copied** from `~/src/musicbiz/bands` and `setups` on 2026-12-17 (they
  were symlinks before; 4.2 MB, 564 files, checked identical). The user chose
  a copy over a move: the two will drift apart, and musicbiz's copy is left
  as it was (with its own uncommitted changes from Dec 12). Default
  import destination: `~/Music/Jam Session/Sessions` (UserDefaults
  `importDestination`).
- Test recording: `~/src/musicbiz/PROJ000` (R16 folder, 7 tracks, 2 h 14
  min, Jacks and Aces). Only ever read from; don't trash it.
- App: bundle id `com.grumdrig.jamsession`; UserDefaults keys
  `lastSession`, `recentSessions`, `importDestination`.
- Caches: waveform peaks in `~/Library/Caches/JamSession/peaks`.

Code map
--------

- `Sources/JamSessionCore/` (Swift package, tested by `swift test`):
  `Recording` (tracks of clips for the engine), `MixGraph` (per track
  player → EQ (also the level) → AUDynamicsProcessor → fader, feeding the
  main mix plus ambience and reverb send buses; `TrackMix`, `MasterMix`),
  `Player` (realtime), `OfflineRender`, `FLAC` (ExtAudioFile encode,
  sample-exact verify), `Session` + `SessionPackage` (format, JSON),
  `SongEdits` (add/split/merge/delete/move edges, no overlaps), `SongMix`
  (`MixPlan`: song spans, level offsets, trims as silences; editing song
  levels and trims), `Balance` (Suggest Levels; `Loudness` envelopes,
  cached in `~/Library/Caches/JamSession/loudness`), `Peaks`
  (waveforms, cached), `Helper` (runs the Python helper; request/response
  types), `Importer` (describe, analyze, copy, makeSession, finish;
  `RecordingCopy`), `LUFS` (BS.1770 integrated loudness), `BandMix`
  (band default mixes: mix.json, or read from a REAPER template.RPP),
  `Publish`, `Album`, `MP3`.
- `Sources/jamprobe/`: CLI for measurements and headless import
  (`swift run -c release jamprobe` for usage; `levels <session>` prints
  what Suggest Levels would set).
- `App/` (built by the XcodeGen project): `JamSessionApp` (scenes, menus),
  `Welcome` (welcome window, AppState, AppDelegate), `SessionDocument`
  (ReferenceFileDocument; saves only session.json), `SessionController`
  (per window: player, peaks, selection, undoable edits via `modify`,
  `begin/endContinuousEdit`, key handling), `TimelineView` (AppKit
  timeline + floating track labels), `SongList`, `MixerPanel`,
  `DocumentWindow` (layout, transport bar), `TrackHeaders` (instrument,
  name, mute, solo, level, meter per track, left of the timeline),
  `EditingArea` (below the timeline: track, song, session or master settings, by selection),
  `Controls` (sliders, light toggles, instrument icons, meters),
  `ImportView` (dialog + model), `AlbumInfo` (album fields, loudness
  setting, File > Album Info… sheet), `PublishView`.
- Ported from musicbiz (phase 7): `BandSettings` (band.yaml/setup.yaml over
  config.yaml's defaults, via Yams), `R16` (project folders, multi-part
  recordings, default names, `TimelineReader`), `Detect` (song detection),
  `Soundprint` (chroma via vDSP, DTW), `NPZ` (numpy .npz read/write),
  `SongLibrary` (index.tsv, learn, rank, guess), `Analyzer` (what the
  helper's commands did: bands, describe, analyze, learn, identify).
- `python/`: the musicbiz code, no longer used by the app;
  `musicbiz/helper.py` is its JSON interface, which `jamprobe compare`
  runs to check the port. Venv in `python/.venv`.

Working notes
-------------

- Build and run: `./run [session]` (regenerates the Xcode project with
  XcodeGen every time, so new files in App/ are picked up; the .xcodeproj
  and App/Info.plist are generated, not checked in). Tests: `swift test`
  and `cd python && .venv/bin/pytest`.
- Commit and push freely (the user said so); the repo is public, so no
  secrets or private data.
- Swift 6 strict concurrency: AppKit callbacks use `MainActor.assumeIsolated`
  returning only Sendable values; don't capture non-Sendable things in
  detached tasks. SourceKit shows spurious "cannot find …" errors; trust
  the compiler.
- Checking the UI while the screen is locked (screencapture fails then):
  launch with `-testSnapshot <file.png>` and the window draws itself into
  the PNG after 4 s (the sidebar comes out blank), writing whether the
  document is edited to `<file.png>.txt`. **The user's own copy (from
  `./run`) is the same Debug build: never `pkill` by name** (that quit the
  user's app once); quit only the pid you launched, and snapshot a fresh
  copy of a session, never one the user has open. Test launches
  (`-testSnapshot`, `-testImport`) don't reopen the last session or touch
  `lastSession`/`recentSessions`; also pass `-ApplePersistenceIgnoreState
  YES` so macOS doesn't restore the user's windows. `-testClose YES` makes
  an edit, tries to close, and writes whether it asked to save. `-testSongView YES`
  opens song view on the `-testSelect` song. Test launches change the
  UserDefaults `lastSession` and `recentSessions`; put them back after.
- Checking the UI: launch a separate copy with `open -n -a
  ".build/xcode/Build/Products/Debug/Jam Session.app" --args …` and capture
  **only its own window** (`screencapture -x -o -l<windowid>`, the window id
  from CGWindowListCopyWindowInfo filtered by the app's pid). Never take a
  full-screen screenshot: it captured the user's email once. First check
  with `pgrep -fl "Jam Session.app"` whether the user has the app running,
  and don't open or edit their session in a second copy. Quit test copies
  by pid. Launch arguments for testing: `-testZoom <pts/s> -testTime <s>
  -testSelect <song number>`, and `-testImport <R16 folder>
  -importDestination <folder>` (use a /tmp destination). AppleScript
  "close every window" hangs; quitting via AppleScript works.
- The FLAC decoder needs a "warm-up" read at the end of each file before
  seeks are fast (MixGraph.warm).
- Never script a running REAPER (from musicbiz days; REAPER is no longer
  part of this project).


Agreed plan: Jam Session
========================

Decisions (2026-12-16)
----------------------

- Native Mac app in Swift (SwiftUI + AVAudioEngine), Mac only for good.
- Called **Jam Session**. A new repo, seeded from musicbiz. It replaces the
  musicbiz CLI completely; the CLI is not maintained alongside it.
- Its own session file format. No importer for existing REAPER sessions.
- Python functions are ported to Swift over time. Until a piece is ported,
  the app calls the Python code bundled in the repo as a helper (JSON in/out).
- Effects: what GarageBand offered, built from Apple's Audio Units, with
  simple controls rather than raw plugin parameters:
  level, pan, EQ (AVAudioUnitEQ), compression (AUDynamicsProcessor), and
  "ambience" (a send to one shared reverb bus, AUReverb2/AVAudioUnitReverb).
- snowmound.com is the main publish target but not the only one, so
  publishing goes through "targets" (snowmound album folder, plain folder, …).

Session format
--------------

A session is a macOS document package (`2026-12-05-practice.jamsession`,
one icon in Finder, opens the app) holding:

- `session.json`: everything below
- `recording/`: the R16 folder as recorded, but lossless: each WAV as a
  verified FLAC (`recording/AUDIO/MONO-000.flac`), and the R16's own files
  (`PRJDATA.ZDT`, `EFXDATA.ZDT`, …) copied as they are. The original folder
  can be rebuilt from it, which is what makes trashing it safe. A session
  recorded in parts has `recording/1/`, `recording/2/`.
- (caches such as waveform peaks live in `~/Library/Caches/JamSession`, not
  in the package, since saving through the document system keeps only what
  it read)

MP3s aren't kept in the package: export writes them straight to their
destination (a publish target), and the session records, per song, where
it was exported, so re-exporting replaces it.

`session.json` holds what musicbiz.yaml and the .RPP hold now:

- date, name, band, setup, title, notes, destination, disc, source(s)
- tracks: name, audio file(s) and offsets, level, pan, mute/solo, EQ,
  compressor, ambience amount
- songs: **id**, name, start, end, `name_guessed` (replaces `#?`),
  `fingerprint` and `share` switches (replace `#1`/`#x`/`#ignore`), and
  per-track overrides: level offset (replaces balance's Trim Volume line)
  and start/end trim (to cut late noodling on one instrument)

Song IDs
--------

- Each song gets an ID when it's created, in the same style snowmound.com
  uses (10 URL-safe base64 chars), and export writes it to the MP3 as
  `TXXX:soundmound_id`.
- snowmound.com already uses that tag, if present, as the song's identity
  (list.js:224, import.py `song_id`), and play counts and votes are keyed by
  it, so re-exports keep their stats with no site change.
- Publishing replaces the published MP3 with the same ID (the replacement
  for the `musicbiz_session` ownership rule).
- "Publish as new version" gives a song a new ID.

Phases
------

0. **Prototype the audio engine** (done). A bare app plays a real session's 8 FLACs
   from disk through EQ → compressor → pan/level, plus an ambience send to a
   shared reverb, with play, pause and scrubbing. Check CPU use, how quickly
   a 2-hour session opens, and whether Apple's effects sound good enough. Also
   check offline (manual rendering) export of one song and FLAC encoding via
   AudioToolbox.
1. **Repo and model** (done). Create the repo, Swift package/app target, the
   `session.json` model with load/save and tests, and the Python helper
   wrapped as a JSON CLI (detect, guess names, guess band, learn songs).
2. **Session view** (done). Timeline with all tracks and waveforms, playback
   controls, and song editing: drag edges, add, split, merge, delete, rename,
   with the fingerprint and share switches.
3. **Song view.** Pick a song: mixer for it, per-track level offsets and
   start/end trims, and a large effects panel along the bottom for the
   selected track. "Suggest levels" (today's `balance`).
4. **Export and publish.** Offline render of each song with the same engine
   as playback → MP3 (ffmpeg at first; Apple can't encode MP3) → tags,
   including the ID. Publish targets: snowmound album folder (album.json:
   title, notes, date, order; as `publish` does now) and plain folder.
   Learning the session's songs into the library after export.
5. **Import wizard** (mostly done, see the handoff above). Choose the R16 folder; edit date and name; choose
   band, none, or auto-detect; mini player with waveform to identify the
   band by ear. FLAC conversion runs in the background meanwhile. Then the
   app creates the session from the band's template, detects songs and
   guesses their names.
6. **Band templates.** Bands (and setups) store their default mix in the new
   format; "Save mix as band default". Band settings and song libraries move
   into Jam Session's library folder.
7. **Port the Python over.** Roughly in order: R16 parsing, detection
   (numpy → Accelerate), waveform peaks, soundprints (chroma + DTW; the
   library's .npz files get converted), band guessing, album.json handling.
   Then drop the Python helper.

Settled questions
-----------------

Decided: the repo is `~/src/jamsession`, cloned from musicbiz to keep its
history. Bands, setups and song libraries move out of the repo to a library
folder (such as `~/Music/Jam Session/`). Sessions are document packages.

No drafts target: listening in the app, then updating the published MP3
with a tweaked version, is enough (snowmound.com is where the songs get
reviewed). Exporting somewhere else is a matter of changing the target.

Phase 0 results (2026-12-16)
----------------------------

Measured on PROJ000 (7 mono tracks, 16-bit 44.1 kHz, 2 h 14 min, 4.7 GB of
WAV) on an M5:

- **FLAC with macOS's own encoder** (AudioToolbox): all 7 tracks converted
  and verified sample for sample in about 16 s in parallel, 30–54% of the
  WAV size. AVAudioFile drops the source bit depth and writes 24-bit
  FLAC, so the encoder is driven through ExtAudioFile with the
  `kAppleLosslessFormatFlag_16BitSourceData` flag. No ffmpeg needed.
- **Opening** a recording: 10 ms, plus about 0.7 s (all files in
  parallel) to index the FLACs. macOS's FLAC decoder ignores seek tables
  and indexes a file on its first seek by reading all of it; until then,
  seeks can take 40–650 ms. After one read near the end of each file,
  every seek is under 0.1 ms. This reads every file in full, so opening a
  session from a slower external drive will take longer (to measure).
- **Mixing cost**: offline render with EQ, compressor, pan and the reverb
  send on all 7 tracks runs at 94x realtime, so live playback uses about
  1% of one core. CPU is not a concern.
- Summed tracks easily go over full scale (peak 1.65 with every track at
  -6 dB), so export needs a master level, probably with a limiter or
  normalisation.
- Still to judge by ear in the prototype app: whether Apple's EQ,
  compressor (AUDynamicsProcessor) and reverb sound good enough, and the
  ranges of the controls.

Phase 1 results (2026-12-16)
----------------------------

- **Session format**: `Session` (Sources/JamSessionCore/Session.swift) in a
  `.jamsession` package as `session.json` (snake_case keys, sorted, readable).
  Missing keys load as defaults, so the format can grow; a file from a
  newer format is refused. Song IDs are 10 URL-safe base64 characters.
  Tracks are clips placed on the timeline (for sessions recorded in parts).
- **Two shared effects**: each track has an ambience send and a reverb
  send, and the master picks the room for each (default: medium room and
  large hall).
- **Python helper** (`python -m musicbiz.helper bands|analyze|learn`, JSON on
  stdin and stdout), called from Swift by `Helper`. The band library is
  `$JAMSESSION_LIBRARY`, default `~/Music/Jam Session`. For now that folder's
  `bands` and `setups` are symlinks to musicbiz's, so there's one copy of the
  song libraries until phase 6 moves them.
- **Headless import** (the back end of phase 5): `jamprobe import <R16 dir>
  --into <folder>` analyzes (band, songs, names), copies the recording into
  `recording/` as verified FLAC, and writes the session. PROJ000 took 43 s
  (about 20 s analyzing, the rest copying), and found 26 songs, 23 named.
- The prototype app opens `.jamsession` packages and saves the mix (⌘S).

Next, phase 2 needs a real app bundle (an Xcode project generated with
XcodeGen) so `.jamsession` is a document type: one icon in Finder,
double-click opens it.

Phase 2 results (2026-12-16)
----------------------------

- **App bundle**: `JamSession.xcodeproj` generated by XcodeGen from
  `project.yml`; `.jamsession` is an exported package document type.
  `./run` builds and opens it.
- **Saving**: a SwiftUI `ReferenceFileDocument`. Reading the package is lazy
  (2 ms, no audio loaded); saving replaces only `session.json`, and the
  unchanged FLACs are hard-linked into the saved package rather than copied
  (4 ms). A drive that can't hard-link (exFAT?) would copy them: check the
  sessions drive's format before relying on it.
- **Session window**: song list (rename, confirm guessed names, share and
  fingerprint switches, numbered as they'll be exported), transport, and a
  timeline (AppKit view) with ruler, song lane and waveforms for each track.
  Drag song edges, add a song at the playhead, split at the playhead,
  merge with the next, delete; every edit is undoable. The mixer from the
  prototype is a panel that can be shown (⌥⌘M).
- **Waveforms**: peak levels per 1/100 s, computed in 5 s for a 2-hour,
  7-track session, then cached in `~/Library/Caches/JamSession/peaks`.
- **Import window** (⌘I): a first version of phase 5's wizard: choose the
  R16 folder(s), where to save, the band (or recognise it), and a name.

Phase 2 follow-ups (2026-12-16)
-------------------------------

- Song list: Share and Fingerprint are labelled checkboxes; a guessed name
  shows in orange with a Confirm button.
- Track names float over the timeline's left edge in their own view (drawing
  them pinned inside the scrolling timeline left copies behind).
- Import is now: File > Import Recording… opens the standard Open dialog; then
  the import dialog plays the recording (waveform, songs found) so you can tell
  the band by ear, and has the date, name, band (recognise / none / a band),
  where to save, and whether to trash the R16 folder. The copy to FLAC and the
  band recognition run in the background meanwhile, into a hidden staging
  folder next to where the session goes (removed if you cancel or quit).
- Helper: `describe` (instant: name, date, tracks) and `analyze` with
  band "none" (or an unrecognised band) finds songs with the default settings.
- For testing, launch arguments: `-testZoom pps -testTime s -testSelect n`
  and `-testImport <R16 folder> -importDestination <folder>`.
- Later the same day: the welcome window and reopening the last session;
  the import dialog's band choice, progress and wording as described in the
  handoff section above.

Phase 3 results (2026-12-16)
----------------------------

- **Song view**: the Session/Song switch in the transport bar, ⌘1/⌘2,
  double-clicking a song in the list, or "Open in Song View". The timeline
  zooms to the song, and the bottom panel shows each track's level in
  this song (an offset on the track's session level), mute, solo (for
  listening; not saved), and where it plays; below, a large effects panel
  for the selected track (level, pan, EQ, compression, ambience, reverb;
  these apply to the whole session). Click a lane or strip to select a
  track. Esc goes back to the session.
- **Trims**: in song view each lane has handles at the selected song's
  edges; drag them in to cut a track's start or end in that song. Trimmed
  parts are washed out on the timeline (in both views), and a track's
  song level shows as "+3.0 dB" in its lane.
- **Engine**: `Session.mixPlan` turns the songs into spans (meeting
  halfway between songs, as balance's steps did) with per-track offsets,
  and trims into silences. Playback skips silences when scheduling, with
  15 ms fades at the cuts, and a timer switches the levels when the
  playhead crosses into another span. The offline renderer renders in
  pieces split at the span boundaries, so export is sample-exact. Merging
  songs now keeps the second song's end trims.
- **Suggest Levels** (Song menu, or the song panel): musicbiz's `balance`,
  ported to Swift and giving the same numbers on the same input. It
  measures the recording itself (RMS per 0.5 s, about 4 s for a 2-hour
  7-track session, then cached), not the rendered tracks as musicbiz did:
  a track's level and EQ shift every song alike, so they don't change the
  result; compression does a little (it would suggest slightly too much
  for heavily compressed tracks). It sets every song's offsets at once
  (one undo step). Songs neither shared nor fingerprinted are left alone.

Phase 3 follow-ups (2026-12-16)
-------------------------------

From the user's review of song view:

- **Song list**: one line per song: number, name (truncated with "…"),
  length, and Share (disc icon) and Fingerprint (Touch ID icon) as toggle
  buttons with a light that's lit when on. A guessed name has a ✓ button.
- **Track headers** to the left of the timeline (they follow vertical
  scrolling, not horizontal): instrument icon (a menu: guitar, bass (𝄢),
  drums (drawn), vocals, keys, other; guessed from the name until set;
  `Track.instrument`), the name (edit in place), M, S, a level slider, and
  a peak meter (taps on each track in the player, `Player.meters`).
  Click a header (or a lane) to select the track.
- **Effects in both views**: the panel along the bottom (⌥⌘M in session
  view, always in song view) shows the selected track's effects. In session
  view they're the session's; in song view, the song's: every setting
  (`SongTrack` pan, EQ, compression, ambience, reverb, mute) follows the
  session until it's changed in the song. A ▲ under each slider marks the
  session's setting, the label turns accent-coloured when the song has its
  own, and ↺ (or double-clicking the value) goes back to the session's.
  The level is the exception: a song's level is an offset on the session
  level (Suggest Levels sets offsets), so turning a track up for the
  session turns it up in every song, keeping each song's balance. Mute
  and the level slider in the headers are the song's in song view.
- **Timeline**: double-click a song's title to go into song view for it,
  and again to come back; a ▶ button after the title plays from the
  song's start.
- The MixerPanel (strips for all tracks) and the song strips are gone:
  the headers and the effects panel replace them.

Second round of follow-ups (2026-12-16)
---------------------------------------

- **Closing an edited session asks** (Save, Don't Save, Cancel), and so
  does quitting: SwiftUI's document class autosaved in place, so closing
  saved silently; `AskBeforeClosing` (SessionDocument.swift) turns that
  off for it (a class-method override on SwiftUI's private
  `FileWrapperPlatformDocument`, installed when the first document window
  updates) and turns off autosaving elsewhere. ⌘S saves. (Reversed
  2026-12-17 at the user's request: sessions autosave in place again,
  without asking; `DocumentSettings` only turns off Versions.)
- Songs are numbered by their place in the session, shared or not.
- A song title's ▶ becomes ■ (stop) while that song plays.
- Names (tracks, songs in the list) are edited by double-clicking; a
  single click on a track header selects the track. Double-clicking in
  the song list no longer opens song view (use the title on the timeline,
  ⌘2, or the context menu).
- The header level slider shows its value ("+2.3 dB") only while
  dragging; orange when the song's level differs from the session's.
- The time ruler is along the bottom, below the tracks; the song lane is
  at the top, beside a **Master** header (select it for the rooms and the
  master level; its meter is the whole mix).
- Tracks reorder by dragging their headers. The player and waveforms
  keep their original order and look tracks up by id.
- A track's instrument is stored when it's imported or renamed, so
  renaming "guitar eric" to "eric" keeps the guitar. The guitar icon is a
  single drawn guitar.

Phase 4 results (2026-12-16)
----------------------------

- **File > Publish… (⇧⌘P)**: a sheet with the destination (the band's
  `publish_dir`/album folder, from band.yaml through the helper's `bands`,
  or any folder), the album folder name, title, disc and notes (session
  settings, undoable), the songs it will write (new / update / replaces /
  "keeps the plays of"), warnings for guessed or untitled names, and
  "Add fingerprinted songs to the band's song library" (the helper's
  `learn`, as musicbiz did after rendering).
- **Files**: "NN Title.mp3" (NN: the song's place in the session; "D-NN"
  with a disc), repeats numbered "(take N)" among the shared songs, LAME
  VBR q2 via ffmpeg (`MP3.ffmpeg` finds Homebrew's). Tags: title, artist
  (the band's name), album (title, else folder), track n/total, disc,
  date, `soundmound_id` (the song's ID) and `jamsession_session`
  ("band/session").
- **Replacing**: this session's MP3s in the folder (tagged with the
  session, with `musicbiz_session` for it, or with one of its songs' IDs)
  go to the Trash and the new ones move in; other sessions' MP3s stay (a
  clashing name gets " (session)"). An album folder with untagged MP3s is
  refused, as musicbiz did. album.json is updated as musicbiz's album.py
  did (ported to Swift as `Album`).
- **Keeping plays**: a song that hasn't been published by Jam Session
  takes over the site ID of the MP3 musicbiz published for it (matched by
  title), so it keeps its plays and votes; the song's ID in the session
  becomes that ID.
- **Master limiter**: an Apple peak limiter after the master bus, in
  playback and export alike, so the mix doesn't clip.
- Speed: 27 songs (2 h) in 50 s, rendering and encoding 6 at a time.
- `Session.Song.published` records where each song went.
- For testing: `-publishRoot <folder>` stands in for the band's folder
  (and then replaced MP3s are deleted, not trashed, and learning is off);
  `-testPublish YES` opens the sheet, `-testPublishGo YES` publishes,
  `-testSnapshotDelay <s>`. `jamprobe publish <session> --into <folder>
  [--go]` and `jamprobe learn <session> --library <copy>`.

Song view, round 3 (2026-12-16)
-------------------------------

- Identify Song (in "This Song", which now comes first in the effects panel
  so it's never scrolled out of view): helper `identify` command (song
  library DTW over the song's span, excluding the session's own learned
  songs, top 5 with costs plus musicbiz's guess/level); a popover lists
  them and clicking one renames the song. `jamprobe identify <s> <n>`;
  `-testIdentify YES` writes `<snapshot>.identify.txt`. On the test
  session: "Red" and "Waste Your Love" confidently right (cost ~0.07 vs
  next ~0.12); an untitled jam got "none" (best 0.17).
- The selected track's waveform is drawn yellow (orange in light mode).
- The playhead runs from below the song titles, with a marker on the ruler.
- Zoom to fit, when already fitted, zooms to ~10 minutes around the playhead.
- Merge is menu-only (⌘J); Split is enabled only with the playhead in a
  song, Add only outside one (refreshed 5×/s in the transport bar).

Round 4: song selection instead of modes (2026-12-17)
-----------------------------------------------------

- **No Session/Song modes.** A selected song *is* song view
  (`SessionController.songSelected` is `selectedSongID != nil`): the track
  headers, trims and effects show and change that song; with nothing
  selected, the whole session. Shown by: a badge in the transport bar
  (the song's name in its colour with ✕, or "Whole session"), everything
  outside the song washed out with its edges drawn strong, other titles
  faded, and the effects panel tinted in its colour with the name in a
  capsule. Deselect: Esc, the badge's ✕, ⌘1, clicking a gap in the song
  lane, or clicking the selected title again (deferred by the double-click
  interval so a double-click doesn't deselect). Selecting doesn't zoom;
  double-clicking a title (or the list, or ⌘2 Zoom to Song) zooms to it,
  and double-clicking again zooms out to a minute either side. Clicks in
  the track lanes move the playhead and pick the track, never the song.
  The effects panel shows whenever Show Effects is on (⌥⌘M), song or not.
- **Sessions save themselves** (user's request): SwiftUI's autosave in
  place is back, so closing/quitting never asks; `DocumentSettings` turns
  off Versions (each version of a package might keep a copy of the audio).
  Checked with `-testClose YES`: closed without asking, the edit on disk.
- **Normalize loudness at publish** (named "match" at first) (`master.normalize_loudness`, default on;
  `master.loudness_lufs`, default −14): each rendered song is measured
  (`LUFS.integrated`, BS.1770-4, matches ffmpeg's ebur128 to 0.05 LU) and
  ffmpeg applies the gain then `alimiter` (−1 dBFS ceiling, latency
  compensated). The real session's 27 songs all came out −14.0 ±0.2 LUFS
  with peaks under full scale, in the same 51 s. `jamprobe lufs <files>`.
- **Album info**: date, title, album folder, disc, notes (all already in
  session.json) plus loudness, editable in File > Album Info… (⌥⌘I), the
  Master panel's new Publishing box (summary, loudness, Album Info…), and
  the Publish dialog (same form).
- Identify Song shows a match percentage, 1 − cost/0.2 (unrelated songs
  mostly cost 0.16–0.2, the same recording 0), with a bar: green for a
  confident best match, yellow for a maybe.
- Test options: `-testTrack <id|master>`, `-testAlbumInfo YES`;
  `-testSongView YES` now means zoom to the `-testSelect`ed song.
- Not verified by hand: deselecting by clicks, the zoom toggle, the
  Identify popover's look, the stepper.

Round 5 and phases 5–6 (2026-12-17)
-----------------------------------

- Keys: Tab / ⇧Tab pick the next / previous song; ← → pan and ↑ ↓ zoom,
  smoothly while held (a 60 Hz timer between keyDown and keyUp: 0.8 view
  widths a second, 2.5× zoom a second). `-testKeys YES` posts the keys and
  writes `<snapshot>.keys.txt`.
- Suggest Levels in the song's box does only that song (the balance is
  still measured over every song); Song > Suggest Levels does every song
  when none is selected.
- "Match loudness" is now "Normalize loudness" (`normalize_loudness`).
- **Band default mixes (phase 6)**: `bands/<band>/mix.json` (else
  `setups/<setup>/mix.json`): each track's channel, name, instrument and
  TrackMix, in order, plus the master. Master panel's Band Default Mix box
  and the File menu: Use Band Default Mix (one undo step; matched by
  channel, then name; reorders tracks; names kept) and Save Mix as Band
  Default… (asks first; writes into the band's folder, i.e. musicbiz's live
  data through the symlink, so nothing has been saved there by testing).
  With no mix.json, "Use REAPER Template Mix" reads template.RPP's VOLPAN,
  mutes and AUXRECV sends into ambiance/reverb; its plugins can't be read,
  so levels are rough (Jacks and Aces' bass comes out at −26 dB because of
  a fuzz plugin's gain). `jamprobe bandmix <band>` shows it.
- **Import applies the band's saved mix.json** (not the REAPER one), and
  **computes waveforms from the source WAVs** while songs are detected,
  caching them under the new package's FLAC paths (the peaks cache is
  keyed by path, size and mtime, which the move keeps): the new session
  opens with waveforms drawn. `-testImportGo YES` (with `-testImport`)
  imports as soon as the band's recognized; PROJ000 took 34 s end to end.

Phase 7 results (2026-12-17)
----------------------------

- Everything the Python helper did is in Swift (`Analyzer`), and the app
  calls it directly: band list, describe, analyze (setup choice, loudness
  envelopes via the cached `Loudness`, detection, band recognition, name
  guesses), learn and identify. Checked against Python on PROJ000 with
  `jamprobe compare` (and PROJ000 twice, as a 2-part recording): identical
  songs, names, guess levels, bands tried and confident counts; identify's
  costs identical to 4 decimals; learning writes the same files (same sha1
  names, same index.tsv) with chroma within one float16 step, and Python
  reads the Swift-written .npz files. Speed: analyze 1.4 s vs 10 s,
  recognising the band 3 s vs 17 s, learn 5.7 s vs 12 s, identify 1.0 s vs 1.1 s.
- Details that mattered: musicbiz worked in float32, where activity scores
  that tie the threshold exactly (12/24) come out a hair over, so ties
  count as active; later parts of a multi-part recording get leading
  silence so their 0.5 s windows sit on the recording's timeline
  (`Loudness.load(url, lead:)`); a FLAC's first seek reads the whole file,
  so tracks are read in parallel.
- JamSessionCore is compiled with -O even in Debug (Package.swift): the
  number crunching was ~50× slower unoptimised (band recognition took
  160 s in the Debug app). A full test import of PROJ000 now takes ~31 s
  (recognised as Jacks and Aces after 4.8 s).
- New dependency: Yams (YAML), resolved by SwiftPM.
- Unit tests for NPZ, names, detection, chroma/DTW, the library, R16
  project files and names, and settings merging (AnalysisTests.swift).


Round 6: the editing area (2026-12-17)
--------------------------------------

- The panel below the timeline is the **editing area** (`EditingArea.swift`,
  was MixPanel; always shown). It shows:
  - a track and a song: that track's settings in the song (overrides, ▲
    the session's value, ↺);
  - a track only: its settings for the whole session;
  - a song only: the song: its number, name (editable; Confirm for a
    guess) with the Identify button beside it, length, fades, Share and
    Fingerprint switches, Suggest Levels, and where/when it was published;
  - neither: the session: the album form (date, title, folder, disc,
    notes), loudness, a summary (band, songs, tracks, length) and the band
    default mix.
- Tracks start unselected, and clicking a selected track's header
  deselects it (`toggleTrack`). A selected header has a
  stronger accent wash and an accent bar at its leading edge.
- **Master moved to the bottom row**, below the track headers, the full
  height of the editing area, which is to its right (160 pt tall with the
  editing area hidden). It isn't selectable (clicking it deselects the
  track): its meter, level, and ambience and reverb rooms always show
  there. The corner beside the song lane says "Songs", or
  the selected song's name; clicking it deselects the song.
- The track headers had drifted out of line with the lanes whenever the
  tracks were taller than the view (the column overflowed and was
  centred); `.frame(minHeight: 0, …)` keeps it top-aligned.
- With a song and a track selected, only the part of the track's waveform
  inside the song is bright.
- **Dragging the song lane scrolls the view** (titles too); clicks act on
  mouse up only if the mouse didn't move: select a song, deselect on a gap,
  and the deferred deselect on the selected title. Dragging no longer adds
  songs (the Add button and Song > Add do).
- Double-clicking the selected song's name renames it only when the title
  has 40 pt to spare beyond its name and play button; otherwise it zooms.
- Checked by snapshots of all five states. Not verified by hand: the lane
  drag, click-vs-drag on titles, the rename-width rule.
- The editing area is always shown (the toggle and ⌥⌘M are gone). The
  song-and-track trim box is gone (trims show in the lanes).
- Meters have a peak-hold tick (held 1 s, then falling 20 dB/s;
  `PeakHold`). Not seen yet: snapshots aren't taken while playing.
- The song list starts hidden (the sidebar button in the title bar, or
  View > Show Sidebar ⌃⌘S, from `SidebarCommands`).
- **Noise gate** (`gate`, 0…1, in TrackMix and as a song override): the
  track's AUDynamicsProcessor's downward expander, threshold −60 → −30 dB
  and ratio 1 → 20 as it goes up. Tested offline: a −46 dBFS tone drops
  over 10× with the gate full, a −14 dBFS one passes. Untried on real
  tracks.
- Only a track's header selects it: clicks in the lanes just move the
  playhead (or trim), and the header's mute, solo, level and instrument
  controls don't change the selection (plain `onTapGesture`, which yields
  to them, instead of a simultaneous gesture).
- **Stops at the selected song's end**: `Player.focus` (the selected
  song) sets a stop point when playing starts before its end; the player's
  20 ms timer stops there and calls `onStop`. `-testStopAtEnd YES` plays
  the last 1.5 s and writes `<snapshot>.stop.txt` (stopped at 585.50 of
  585.50).
- Keys: ↑ ↓ no longer zoom; = or + zooms in and - zooms out (with or
  without ⌘; the keypad's too). `-testKeys` now presses = instead of ↑.
- **Song fades** (`fade_in`, `fade_out` seconds per song, default 1; old
  sessions get 1): steppers in the song's box (0–30 s by 0.5). Publishing
  renders them exactly (linear in level, `SongFade`, applied in
  `OfflineRenderer` before measuring loudness). Playing a selected song
  plays its fades too (the master bus's volume, stepped every 20 ms);
  starting before the song, it plays at full level until the song's
  start, where the fade in begins from silence. Not drawn on the timeline.
- **Timeline selection** (`timeSelection`): dragging in the lanes selects
  a span (shown tinted, with a bar along the bottom of the lanes); a click
  moves the playhead and clears it, as does Esc (then Esc deselects the
  song). Playing from stopped starts at the selection's start; playing
  stops at the selection's end, or else the selected song's. Add (and
  Song > Add Song from Selection, ⇧⌘A) makes a song of the selection and
  is enabled only with one. `Player.region` (where to stop or loop) is
  separate from `Player.fades` (the selected song's fades).
- **Loop** toggle beside play (Transport > Loop On/Off, ⌘L): at the end
  of the selection (or song) playing goes back to its start.
  `-testSelection YES` checks the fade test, the stop and the loop
  (writes `<snapshot>.sel.txt`: stopped at 585.50 of 585.50; looping,
  still playing inside the 5 s after 7 s).
- Identify Song is a button beside the name (and Song > Identify Song);
  any match can be picked, including the current name (which confirms
  it), and the name field now shows the picked name even while focused.
  Reset Song is Song > Reset All Track Edits. Deselect Song has no ⌘1
  (Esc, listed in its title). The play buttons on song titles are gone.
  The editing area's explanatory captions are gone.
- **Add uses the free part of the selection**: `Session.freePart` (the
  longest part not in a song, at least `minSongLength`); Add is disabled
  when there's none (a selection inside a song). `-testAdd YES` checks
  it (`<snapshot>.add.txt`): inside refused; 585.5–615.5 added from a
  selection over the song's end.
- **Messages pop up and go**: `status` shows as a capsule over the top of
  the timeline (`StatusToast`) and clears itself after ~3 s (longer for
  long messages); progress messages (ending in "…") stay until replaced.
- **Fewer copies of the song's name**: the transport bar's selection badge,
  the editing area's song heading, and the name in the corner beside the
  song lane (it just says "Songs") are gone. A selected song's name shows
  on its title bar and in the editing area's name field (and the list,
  when shown); with a track selected too, the editing area's heading says
  "track in song". Deselect: Esc, clicking the title or the "Songs" corner.
- Clicking a song's title selects it and moves the playhead to its start
  (it no longer deselects); a click in the lanes outside the selected song
  deselects it (as does a click in a gap of the song lane, or Esc).
- Song titles are all dimmed (alpha 0.62) except the selected one.
- **Song editing area header**: "Song 13 [name in its colour] 🔍 (3:42)";
  double-click the name, or Song > Rename Song (⌘R, which works now: it
  edits the header's name; the list's own Rename is `listRenamingID`).
  The name field, number and length rows are gone; the box below is
  "Publishing": fades, "Include in album export", "Fingerprint for future
  song identification".
- The song header's length is plain ("2:38"); the song name in the
  song-and-track header is editable too (double-click). Clicking anywhere
  that isn't a text field ends editing in one (a local mouse-down monitor
  makes the window's first responder nil), so names are saved on a click
  away.
- Fade sliders are labelled "Fade In" and "Fade Out". EQ runs High, Mid,
  Low. Pan and EQ use `CenteredSlider` (the colour runs from the middle to
  the value).
- Waveforms are grey where the track is muted (by song, or the session's
  mute) or silenced by another track's solo. `-testSolo <track id>`.
