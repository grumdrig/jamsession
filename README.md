# Jam Session

A Mac app for turning multitrack band practice recordings (Zoom R16) into mixed,
published songs, replacing REAPER and the musicbiz command line tool.
See [PLAN.md](PLAN.md).

Requires macOS 15+, Xcode (Swift 6) and XcodeGen (`brew install xcodegen`).

    ./run [session.jamsession]     # generate the Xcode project, build, and open the app
    swift test                     # the engine's tests

The app is built from `App/` by `JamSession.xcodeproj`, which XcodeGen generates from
`project.yml` (it isn't checked in). The engine is the Swift package `JamSessionCore`
in `Sources/`.

In a session window: drag a song's edges in the song lane, drag in empty space to add
a song, click in the tracks to move the playhead. Space plays and pauses, ←/→ select
the previous/next song, Return plays it, Delete deletes it, ⌘T splits the song at the
playhead, ⌘J merges the selected song with the next. Pinch or ⌘=/⌘- to zoom, ⌘0 to fit.
⌘I imports a recording.

`jamprobe` makes headless measurements and imports (`swift run -c release jamprobe` for usage):

    swift run -c release jamprobe import /Volumes/R16/PROJ003 --into ~/Sessions

Band profiles and song libraries are in `~/Music/Jam Session` (or `$JAMSESSION_LIBRARY`):
`bands/<band>/band.yaml`, `bands/<band>/songs/`, `setups/`.

`python/` holds the musicbiz code (detection, song recognition, tagging,
publishing), which is being ported to Swift. The app calls it through
`python -m musicbiz.helper` (JSON in and out). Set it up with
`cd python && python3 -m venv .venv && .venv/bin/pip install -e '.[dev]'`;
its tests: `.venv/bin/pytest`.
