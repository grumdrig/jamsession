# Jam Session

A Mac app for turning multitrack band practice recordings (Zoom R16) into mixed,
published songs, replacing REAPER and the musicbiz command line tool.

- [MANUAL.md](MANUAL.md): how to use it.
- [NOTES.md](NOTES.md): how it's built, what's open, and how to work on it.

Requires macOS 15+, Xcode (Swift 6), XcodeGen (`brew install xcodegen`) and,
for publishing MP3s, ffmpeg (`brew install ffmpeg`).

    ./run [session.jamsession]     # generate the Xcode project, build, and open the app
    swift test                     # the engine's tests

The app is built from `App/` by `JamSession.xcodeproj`, which XcodeGen generates from
`project.yml` (it isn't checked in). The engine is the Swift package `JamSessionCore`
in `Sources/`.

`jamprobe` makes headless measurements, imports and publishes
(`swift run -c release jamprobe` for usage):

    swift run -c release jamprobe import /Volumes/R16/PROJ003 --into ~/Sessions

Band profiles and song libraries are in `~/Music/Jam Session` (or `$JAMSESSION_LIBRARY`):
`bands/<band>/band.yaml`, `bands/<band>/songs/`, `setups/`.

`python/` holds the musicbiz code the app was ported from, kept for reference and for
`jamprobe compare`. Set it up with
`cd python && python3 -m venv .venv && .venv/bin/pip install -e '.[dev]'`;
its tests: `.venv/bin/pytest`.
