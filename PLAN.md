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

- Phases 0, 1 and 2 (engine, session format, helper, session window), and
  most of phase 5 (the import dialog), plus a welcome window. Details in the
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

1. **Phase 3, song view** (not started): pick a song; its mixer, per-track
   level offsets and start/end trims (`Session.SongTrack`, already in the
   format but not used by the engine yet), a large effects panel along the
   bottom for the selected track, "Suggest levels" (musicbiz `balance`).
   The engine applies mixes per track, not per song yet: playback needs to
   switch per-song gains at song boundaries, and trims (mute a track outside
   its trim inside a song).
2. **Phase 4, export and publish** (not started).
3. Rest of **phase 5**: apply the band's template mix to tracks on import
   (phase 6 decides where band mixes live); compute waveform peaks during
   import so the first open is instant.
4. Phase 6 (band templates, move the library) and phase 7 (port Python).

Not verified yet (ask the user, or test)
----------------------------------------

- Closing the last session window brings back the welcome window
  (AppleScript `close every window` hung, so it wasn't tested).
- A complete import through the dialog, start to finish (the steps were
  tested separately, and the dialog up to the Import button).
- The sessions drive (/Volumes/Showbiz) format: saving relies on hard links
  to avoid copying the audio; exFAT may not support them.
- Whether Apple's effects are good enough: the user said the controls
  "seem to work fine" but it's hard to judge without a friendlier mixer.

Open question to the user
-------------------------

- The test session the user has been editing is at
  `/tmp/jamprobe/sessions/2026-12-12.jamsession` (2 GB; macOS may clear
  /tmp). Offered to move it to `~/Music/Jam Session/Sessions/` and delete
  the rest of `/tmp/jamprobe` (FLAC copy, renders, screenshots, scripts);
  no answer yet. Don't do it without a yes.

Where things are
----------------

- Repo: `~/src/jamsession`, public at github.com/grumdrig/jamsession
  (remote `origin`; remote `musicbiz` is the local musicbiz clone it came
  from). The musicbiz CLI isn't maintained here any more.
- Library: `~/Music/Jam Session/` (or `$JAMSESSION_LIBRARY`). Its `bands`
  and `setups` are **symlinks to `~/src/musicbiz/bands` and `setups`**, the
  live band data (song libraries), until phase 6 moves them. Default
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
  `SongEdits` (add/split/merge/delete/move edges, no overlaps), `Peaks`
  (waveforms, cached), `Helper` (runs the Python helper; request/response
  types), `Importer` (describe, analyze, copy, makeSession, finish;
  `RecordingCopy`).
- `Sources/jamprobe/`: CLI for measurements and headless import
  (`swift run -c release jamprobe` for usage).
- `App/` (built by the XcodeGen project): `JamSessionApp` (scenes, menus),
  `Welcome` (welcome window, AppState, AppDelegate), `SessionDocument`
  (ReferenceFileDocument; saves only session.json), `SessionController`
  (per window: player, peaks, selection, undoable edits via `modify`,
  `begin/endContinuousEdit`, key handling), `TimelineView` (AppKit
  timeline + floating track labels), `SongList`, `MixerPanel`,
  `DocumentWindow` (layout, transport bar), `ImportView` (dialog + model).
- `python/`: the musicbiz code; `musicbiz/helper.py` is the JSON interface
  (`bands`, `describe`, `analyze` (prints `progress x` lines on stderr),
  `learn`). Venv in `python/.venv`.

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
  Drag song edges, drag in empty space to add a song, split at the playhead,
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
