# Developer notes

How the app is put together, what's still open, and how to work on it.
[MANUAL.md](MANUAL.md) describes what it does. The original plan (PLAN.md,
with each phase's results) was carried out in full and removed on
2026-12-17; it's in git history (`git show 322390b:PLAN.md`).

## State (2026-12-17)

Everything planned is done: audio engine, session format, session window,
per-song mixing, export and publish, import, band default mixes, and the
musicbiz Python ported to Swift (the app no longer runs Python). Since then
the work has been the user's hand-testing feedback, round by round.

### Not verified yet

- **Publishing for real** to the band's snowmound.com folder, and adding
  to the real song library from the app: tested only into scratch copies.
  The first real publish of 2026-12-12 replaces the 13 MP3s musicbiz
  published there (9 keep their site IDs, so their plays).
- **Effects quality** (Apple's EQ, dynamics processor, reverbs, the
  noise gate on real tracks, the master limiter's colour): the controls
  work; nobody has judged the sound in earnest.
- Only checked by snapshots and test hooks, not by hand: dragging out a
  timeline selection, the song-lane drag, title clicks, the rename-width
  rule, click-away ending a name edit, the centred sliders, ⌘R.

### Ideas not done

- Faster publish: one engine per lane for several songs (each new engine
  re-indexes the FLACs).
- Drawing song fades on the timeline.
- Dragging an 8-band EQ band's width on the graph (it's a knob below).
- `python/` could go once `jamprobe compare` (Swift vs Python) isn't needed.

## Where things are

- Repo `~/src/jamsession`, public at github.com/grumdrig/jamsession. The
  `musicbiz` remote is the local clone it came from.
- Library `~/Music/Jam Session/` (or `$JAMSESSION_LIBRARY`): `bands/`
  (band.yaml, `songs/` libraries, template.RPP, mix.json) and `setups/`,
  over `config.yaml`'s defaults. **Live data**, copied from
  `~/src/musicbiz/bands` and `setups` on 2026-12-17; musicbiz keeps its
  own copy, and the two drift apart.
- Sessions: the import Save panel starts in `~/Music/Jam Session/Sessions`,
  then wherever the last import was saved (`importDestination`).
- Test recording `~/src/musicbiz/PROJ000` (R16, 7 tracks, 2 h 14 min,
  Jacks and Aces): read only, never trash it.
- `/tmp/jamprobe`: throwaway test sessions and scripts (`bin/snap.sh`
  snapshots a copy of `songview.jamsession`; `bin/imp.sh` imports PROJ000).
- App: bundle id `com.grumdrig.jamsession`; UserDefaults `lastSession`,
  `recentSessions`, `importDestination`. Caches in
  `~/Library/Caches/JamSession` (peaks, loudness).

## Saving

Saving in place writes only `session.json` into the existing package
(atomically), from a hook in NSDocument's `writeSafely` on SwiftUI's
document class (`DocumentSettings` in SessionDocument.swift; Versions are
off there too). Before, the document system wrote a whole new package and
swapped it in, which on the exFAT sessions drive (/Volumes/Showbiz, no hard
links) copied the recording on every autosave. Save As, Duplicate, or a
package without `recording/` go the usual way. Checked on the internal disk
and on Showbiz (2026-12-17): the package and FLACs stay the same files, the
edit is saved, nothing asks. `NSDocumentSuppressTempVersionStoreWarning`
stops macOS warning, when a session on exFAT closes, that old versions
can't be kept. Test hooks: `-testSaveLog <file>` (logs each save),
`-testNoQuickSave YES` (the old way), `-testSaveTwice YES`.

## Format

A session is a document package: `session.json` (date, name, band, setup,
album title (also the folder's name: `Publisher.folderName`)/notes/disc,
`destination` (the folder it was last published to, moved out of when the
title changes; old sessions without a title take it as their title), tracks with clips and `TrackMix`, master,
songs) and `recording/` (each R16 WAV as a verified FLAC plus the R16's own
files; `recording/1/`, `2/`… for a recording in parts). Missing keys decode
to defaults, so old sessions load.

Songs have an ID in snowmound.com's style (10 URL-safe base64 chars),
written to the MP3 as `TXXX:soundmound_id`; the site keys plays and votes
by it, so republishing keeps them. A song's per-track `SongTrack`: a level
offset on the session level, optional replacements for the other settings,
a mute, and start/end trims. A track's `link` is its stereo partner's ID
(on both; `Session.partner`, `pairs`; the lower half sits just below the
upper). Format 2: a pair's level and balance are its upper track's
`gain_db` and `pan` (in songs too; the lower's aren't used, `linkedSetting`);
`MixPlan.resolved` makes them each half's level, panned hard left/right
(`balanceDB`: the far side fades to silent). `link`/`unlink`/`pairUp` convert
between that and each half's level (session and songs), keeping the sound;
format-1 files (and format-1 band mixes, on `apply`) are converted with
`pairUp`. `pairUp` makes a song's two level offsets one (their mean) with no song
balance, so the session's balance holds in every song (a song balance
override there silently beat the session's knob). Band mixes keep the link as an index. Suggest Levels gives a pair
the mean of its halves' offsets.
`eq_bands`, the track's eight EQ bands (written only once used; nil: flat);
the EQ knobs (`lowDB`, `midDB`, `highDB`) are computed: the gains of bands
2, 4, 6 (`TrackMix.eqKnobs`; in a song, a knob sets the song's `eq_bands`).
Older files had `low_db`/`mid_db`/`high_db` (a separate 120 Hz/1 kHz/6 kHz
EQ) and `advanced_eq`: `LegacyEQ` converts them on decoding (the session's
in `TrackMix`, the songs' in `Session.convertLegacyEQ`, which needs the
session's), so they sound the same.
`show_song_list`: whether the window shows the song list (UI state, saved
without an undo step via `updateChangeCount`). Song `fade_in`/`fade_out` (seconds, default 1).

## Code map

`Sources/JamSessionCore` (Swift package, `swift test`; built with `-O` even
in Debug, since the number crunching is ~50× slower without):

- Audio: `Recording` (tracks of clips), `MixGraph` (per track player → EQ
  (eight bands; carries the level) → AUDynamicsProcessor (compression; its expander is
  the noise gate; `DynamicsSettings` maps the knobs and the track's make-up,
  ratio, attack and release settings onto it: it has no ratio, so
  `headRoomFit`, measured from the unit, picks a head room averaging the ratio) → fader, into the master bus and ambience/reverb send
  buses; master bus → peak limiter → main mixer; `TrackMix`, `MasterMix`),
  `Player` (realtime; song levels and fades follow the playhead on a 20 ms
  timer; `region` and `loop` stop or loop playback; `fades` are the selected
  song's), `OfflineRender` (same graph, exact level changes; song fades;
  `SongFade`).
- `EQ`: `EQBand`, `ParametricEQ` (the bands on Apple's EQ unit; `response`,
  the drawn curve, checked against the unit in EQTests), `Spectrum` (FFT taps
  before and after a track's EQ; the controller counts its users).
- Model: `Session` + `SessionPackage`, `SongEdits` (add/split/merge/delete/
  edges, no overlaps; `freePart`), `SongMix` (`MixPlan`: song spans,
  offsets, trims as silences).
- Analysis: `Balance` (Suggest Levels; `Loudness` envelopes, cached),
  `Peaks` (waveforms, cached), `LUFS` (BS.1770), `Detect` (song detection),
  `Soundprint` (chroma via vDSP, DTW), `SongLibrary` (index.tsv, learn,
  rank, guess), `NPZ` (numpy .npz), `Analyzer` (bands, describe, analyze,
  learn, identify: what the Python helper did).
- Import and bands: `R16` (project files, parts, `TimelineReader`),
  `Importer`, `FLAC`, `BandSettings` (YAML via Yams), `BandMix` (mix.json,
  or read from a REAPER template).
- Publishing: `Publish`, `Album` (album.json), `MP3` (ffmpeg; loudness gain
  and limiter).
- `Helper`: runs the Python helper; only `jamprobe` uses it now.

`Sources/jamprobe`: CLI for measurements, headless import/publish/learn,
and Swift-vs-Python comparisons (`swift run -c release jamprobe`).
`jamprobe analyze <R16 folder> [--band b]` shows what import finds (band,
songs, guessed names) without making a session.

`App/` (XcodeGen project, generated by `./run`; the .xcodeproj and
Info.plist aren't checked in):

- `JamSessionApp` (scenes, menus), `Welcome` (welcome window, AppDelegate,
  installs `DocumentSettings`), `SessionDocument` (ReferenceFileDocument,
  autosaves in place, Versions off), `SessionController` (per window:
  player, peaks, the active song (the one the playhead's in; `overrideSongs`
  makes it the one being edited, `editingSongIndex`), the selected track and
  timeline selection, undoable
  edits via `modify` and `begin/endContinuousEdit`, keys, click-away, test
  hooks), `TimelineView` (AppKit: song lane, lanes, ruler, mouse),
  `DocumentWindow` (layout, transport bar with the master level and
  Session Settings…, `StatusToast`), `TrackHeaders`
  (headers, `SliderTick`, `EditableName`), `TrackEditor` (the selected
  track's settings, overlaid below it; the timeline leaves
  `editorHeight` for it), `DynamicsDetails` (the compression details pop-up, and
  `PersistentPopover`, an NSPopover that stays open while the window's
  used), `SongInfo` (the song's ⓘ pop-up and Identify's
  matches, shown as NSPopovers from the song's title), `Controls`
  (`Knob`, `LabeledKnob`, meters with `PeakHold`, `KnobLive` (a knob's attenuation arc / gate flash), light
  toggles and switches, instrument icons), `SongList`, `SessionSettings`,
  `ImportView`, `PublishView`, `EQView` (the EQ details' graph of the eight bands).

`Tools/make-icon.swift` draws the app icon (a jam jar with a gingham lid and
music notes on its label) into `App/AppIcon.icns` (not an asset catalog:
this Xcode's actool kept only two of its sizes):
`swift Tools/make-icon.swift`, then rebuild.

`python/`: musicbiz's code, kept as the reference for the port
(`cd python && .venv/bin/pytest`).

## Working notes

- Build and run `./run [session]`; tests `swift test` and
  `cd python && .venv/bin/pytest`. Commit and push freely (public repo: no
  secrets or private data).
- The user's copy of the app is the same Debug build. Kill it by pid when
  starting work (`pgrep -f "Debug/Jam Session.app/Contents/MacOS"`; quitting
  through AppleScript leaves a sheet), relaunch it when done, and stop test
  copies only by their own pid; never `pkill` by name.
- Checking the UI: launch a separate copy on a **copy** of a session (never
  one the user has open) with `-testSnapshot <file.png>`; the window draws
  itself (and any pop-ups showing, as `<file>.popup<n>.png`, with `.popup<n>.txt` giving where each is in the window) into the PNG after `-testSnapshotDelay` seconds (default 4; the
  sidebar comes out blank). Also pass `-ApplePersistenceIgnoreState YES`.
  Never take a full-screen screenshot.
- Test options: `-testSelect <song number>` (playhead to its start, making it
  active), `-testOverride YES` (Song override on), `-testSongView YES` (zoom to
  it), `-testZoom <pts/s>`, `-testTime <s>`, `-testTrack <track id>`,
  `-testSolo <track id>`, `-testEQDetails YES` (opens the selected track's EQ details), `-testBalance YES` (with `-testTrack` a stereo pair's half: plays, turns its balance left/centre/right, writes each half's meter level to `.balance.txt`), `-testEQBand <n>` (selects a band in them), `-testSessionSettings YES`,
  `-testDynamicsDetails YES` (with `-testTrack`: opens it, turns compression
  to 60% with the knob, then the Threshold slider to −32 dB (make-up should
  stay), writes `.dynamics.txt`; `-testPlay YES` plays too), `-testPublish YES`,
  `-testPublishGo YES` with `-publishRoot <folder>`, `-testIdentify YES`,
  `-testKeys YES` (arrows and Tab; writes `.keys.txt`), `-testStopAtEnd YES`, `-testSelection YES`,
  `-testImportCancel <s>` (cancels an import that long after it starts; with
  `-testImport`, logs to stderr), `-testAdd YES`, `-testIdentifyAll YES`, `-testClose YES`, `-testImport <R16> -importDestination
  <dir> [-testImportGo YES]` (Go skips the Save panel: `<dir>/<band>-<date>`). Most write `<snapshot>.<name>.txt`.
- Swift 6 strict concurrency: AppKit callbacks use `MainActor.assumeIsolated`;
  SourceKit shows spurious errors, trust the compiler.
- Importing from a card (`Importer.isOnExternalDrive`): `ImportModel`
  first copies the folders next to the destination (`.importing-…`, with
  `Importer.copyFolders`, one file at a time in 8 MB reads), then describes,
  previews, recognises and encodes from that copy; `session.sources` stays the
  card's folders (for Move to Trash). Measured on a 4 GB SD card practice
  (FAT32 over USB, 30–50 MB/s): 7 min reading the card for everything at
  once, 2½ min this way (2 of them the copy). The import window can't be
  captured with `screencapture -l` (nor clicked by CGEvents), hence
  `-testImportCancel`.
- macOS's FLAC decoder indexes a file on its first seek (reading it all):
  `MixGraph.warm` reads each file's end up front, and `TimelineReader`
  reads tracks in parallel.
- Porting musicbiz: it worked in float32, where detection scores that tie
  the threshold come out a hair over, so ties count as active.
