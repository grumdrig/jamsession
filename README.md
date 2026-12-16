# Jam Session

A Mac app for turning multitrack band practice recordings (Zoom R16) into mixed,
published songs, replacing REAPER and the musicbiz command line tool.
See [PLAN.md](PLAN.md).

Requires macOS 15+, Xcode (Swift 6) and ffmpeg.

    swift build
    swift run JamSession [recording folder]     # the Phase 0 prototype
    swift test

`jamprobe` makes headless measurements (`swift run -c release jamprobe` for usage).

`python/` holds the musicbiz code (detection, song recognition, tagging,
publishing), which is being ported to Swift. Its tests: `cd python && .venv/bin/pytest`.
