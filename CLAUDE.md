# Jam Session

A native Mac app (Swift 6, SwiftUI + AVAudioEngine) that turns Zoom R16
multitrack band practice recordings into mixed, published songs. It replaces
REAPER and the musicbiz CLI (whose Python code, now fully ported to Swift,
stays in `python/` for reference and for `jamprobe compare`).

**Read PLAN.md first**: its "Where things stand" section has the current state,
what's next, what's unverified, open questions, where everything is, a code map
and working notes.

Key rules (details in PLAN.md):

- Build/run with `./run [session.jamsession]`; test with `swift test` and
  `cd python && .venv/bin/pytest`.
- Commit and push freely; the repo is public (no secrets or private data).
- To check the UI, capture only the app's own window, never the whole screen,
  and don't open or edit a session the user has open in their own copy of the app.
- `~/Music/Jam Session/bands` and `setups` are the live band data (song
  libraries, band mixes); copied from musicbiz, which keeps its own copy.
