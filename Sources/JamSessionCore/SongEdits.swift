import Foundation

/// Editing the session's songs: they stay in time order and never overlap.
extension Session {
    public static let minSongLength = 1.0

    public func songIndex(_ id: String) -> Int? { songs.firstIndex { $0.id == id } }

    /// The song playing at `time`, if any.
    public func songIndex(at time: Double) -> Int? {
        songs.firstIndex { $0.start <= time && time < $0.end }
    }

    /// How far song `i` can extend without overlapping its neighbours.
    public func room(forSong i: Int, duration: Double) -> ClosedRange<Double> {
        let lo = i > 0 ? songs[i - 1].end : 0
        let hi = i + 1 < songs.count ? songs[i + 1].start : duration
        return lo...max(lo, hi)
    }

    /// Moves a song's edges, kept between its neighbours and at least minSongLength long.
    public mutating func setSong(_ id: String, start: Double, end: Double, duration: Double) {
        guard let i = songIndex(id) else { return }
        let room = room(forSong: i, duration: duration)
        var s = max(room.lowerBound, min(start, room.upperBound))
        var e = max(room.lowerBound, min(end, room.upperBound))
        if e - s < Self.minSongLength {   // keep the edge that didn't move
            if s != songs[i].start { s = max(room.lowerBound, e - Self.minSongLength) }
            else { e = min(room.upperBound, s + Self.minSongLength) }
        }
        songs[i].start = s
        songs[i].end = e
    }

    /// A new song covering start…end, trimmed to the gap it starts in. Returns its id.
    @discardableResult
    public mutating func addSong(start: Double, end: Double, duration: Double) -> String? {
        guard let free = freePart(start: start, end: end, duration: duration) else { return nil }
        let a = free.lowerBound, b = free.upperBound
        let song = Session.Song(name: nextUntitledName(), start: a, end: b)
        songs.append(song)
        songs.sort { $0.start < $1.start }
        return song.id
    }

    /// The longest part of start…end that no song covers, if it's long
    /// enough for a song: where a song added there would go.
    public func freePart(start: Double, end: Double, duration: Double) -> Range<Double>? {
        let a = max(0, min(start, end)), b = min(duration, max(start, end))
        guard b > a else { return nil }
        let cuts = songs.map { $0.start..<max($0.start, $0.end) }.sorted { $0.lowerBound < $1.lowerBound }
        let best = subtract(a..<b, cuts).max { $0.upperBound - $0.lowerBound < $1.upperBound - $1.lowerBound }
        guard let best, best.upperBound - best.lowerBound >= Self.minSongLength else { return nil }
        return best
    }

    /// Splits a song in two at `time`; the second part is a new, untitled song
    /// with the same per-track settings. Returns its id.
    @discardableResult
    public mutating func splitSong(_ id: String, at time: Double) -> String? {
        guard let i = songIndex(id) else { return nil }
        let s = songs[i]
        guard time - s.start >= Self.minSongLength, s.end - time >= Self.minSongLength else { return nil }
        var second = Session.Song(name: nextUntitledName(), start: time, end: s.end)
        second.tracks = s.tracks
        second.fingerprint = s.fingerprint
        second.share = s.share
        songs[i].end = time
        songs.insert(second, at: i + 1)
        return second.id
    }

    /// Joins a song with the one after it, keeping the first one's name and id.
    @discardableResult
    public mutating func mergeWithNext(_ id: String) -> Bool {
        guard let i = songIndex(id), i + 1 < songs.count else { return false }
        // Each track goes out where it did in the second song.
        let second = songs[i + 1].tracks
        for id in Set(songs[i].tracks.keys).union(second.keys) {
            var t = songs[i].tracks[id] ?? Session.SongTrack()
            t.end = second[id]?.end
            if t != Session.SongTrack() { songs[i].tracks[id] = t } else { songs[i].tracks[id] = nil }
        }
        songs[i].end = songs[i + 1].end
        songs.remove(at: i + 1)
        return true
    }

    public mutating func deleteSong(_ id: String) {
        songs.removeAll { $0.id == id }
    }

    /// "untitled N", with N one more than any untitled song so far.
    /// Whether a song still has the name it was given when it was found or
    /// added ("untitled 4").
    public static func isUntitled(_ name: String) -> Bool {
        name.hasPrefix("untitled ") && Int(name.dropFirst(9)) != nil
    }

    public func nextUntitledName() -> String {
        let used = songs.compactMap { s -> Int? in
            guard s.name.hasPrefix("untitled ") else { return nil }
            return Int(s.name.dropFirst(9))
        }
        return "untitled \((used.max() ?? 0) + 1)"
    }
}
