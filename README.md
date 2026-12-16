# Jam Session

A Mac app for turning multitrack band practice recordings (Zoom R16) into mixed,
published songs, replacing REAPER and the musicbiz command line tool.
See [PLAN.md](PLAN.md).

Requires macOS 15+, Xcode (Swift 6) and ffmpeg.

    swift build
    swift run JamSession [recording folder]     # the Phase 0 prototype
    swift test

`jamprobe` makes headless measurements and imports (`swift run -c release jamprobe` for usage):

    swift run -c release jamprobe import /Volumes/R16/PROJ003 --into ~/Sessions
    swift run JamSession ~/Sessions/2026-12-05.jamsession

Band profiles and song libraries are in `~/Music/Jam Session` (or `$JAMSESSION_LIBRARY`):
`bands/<band>/band.yaml`, `bands/<band>/songs/`, `setups/`.

`python/` holds the musicbiz code (detection, song recognition, tagging,
publishing), which is being ported to Swift. The app calls it through
`python -m musicbiz.helper` (JSON in and out). Set it up with
`cd python && python3 -m venv .venv && .venv/bin/pip install -e '.[dev]'`;
its tests: `.venv/bin/pytest`.
