import AVFoundation

/// How the songs change the mix over the timeline: each song's level offsets
/// per track, and the parts of a song a track is trimmed out of.
///
/// A song's levels apply over its span, which reaches halfway to the songs on
/// either side (and to the ends of the recording), so the level changes in
/// the gap between songs, and moving a song's edge doesn't move the change.
public struct MixPlan: Sendable, Equatable {
    public struct Span: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var gains: [Float]           // dB added to each track's level
    }

    public var spans: [Span] = []
    /// Per track: times (seconds) when it's trimmed out of a song.
    public var silences: [[Range<Double>]] = []

    public init(spans: [Span] = [], silences: [[Range<Double>]] = []) {
        self.spans = spans; self.silences = silences
    }

    /// The span playing at time t.
    public func spanIndex(at t: Double) -> Int? {
        guard !spans.isEmpty else { return nil }
        // Spans are in order and cover the timeline.
        var lo = 0, hi = spans.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if spans[mid].start <= t { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// The track mixes to use at time t: each track's level plus the song's offset.
    public func mixes(_ base: [TrackMix], at t: Double) -> [TrackMix] {
        guard let i = spanIndex(at: t) else { return base }
        return mixes(base, span: i)
    }

    public func mixes(_ base: [TrackMix], span i: Int) -> [TrackMix] {
        var out = base
        let g = spans[i].gains
        for k in out.indices where k < g.count { out[k].gainDB += g[k] }
        return out
    }

    /// Times between start and end where the level changes.
    public func changes(from start: Double, to end: Double) -> [Double] {
        spans.dropFirst().map(\.start).filter { $0 > start && $0 < end }
    }

    func silenceFrames(_ rate: Double) -> [[Range<AVAudioFramePosition>]] {
        silences.map { $0.map {
            AVAudioFramePosition(($0.lowerBound * rate).rounded())..<AVAudioFramePosition(($0.upperBound * rate).rounded())
        }.filter { !$0.isEmpty } }
    }
}

extension Session {
    /// For each song, the part of the timeline its levels apply to: from
    /// halfway after the previous song to halfway before the next.
    public func songSpans(duration: Double) -> [Range<Double>] {
        songs.indices.map { i in
            let a = i == 0 ? 0 : (songs[i - 1].end + songs[i].start) / 2
            let b = i == songs.count - 1 ? max(duration, songs[i].end) : (songs[i].end + songs[i + 1].start) / 2
            return a..<max(a, b)
        }
    }

    /// Where a track comes in and goes out in song i (the song's edges unless trimmed).
    public func trim(song i: Int, track id: String) -> ClosedRange<Double> {
        let s = songs[i], t = s.tracks[id]
        let a = max(s.start, min(s.end, t?.start ?? s.start))
        let b = max(a, min(s.end, t?.end ?? s.end))
        return a...b
    }

    public func mixPlan(duration: Double) -> MixPlan {
        var plan = MixPlan()
        let spans = songSpans(duration: duration)
        plan.spans = zip(songs, spans).map { song, span in
            MixPlan.Span(start: span.lowerBound, end: span.upperBound,
                         gains: tracks.map { song.tracks[$0.id]?.gainDB ?? 0 })
        }
        plan.silences = tracks.map { track in
            var out: [Range<Double>] = []
            for (i, s) in songs.enumerated() {
                let r = trim(song: i, track: track.id)
                if r.lowerBound > s.start { out.append(s.start..<r.lowerBound) }
                if r.upperBound < s.end { out.append(r.upperBound..<s.end) }
            }
            return out
        }
        return plan
    }
}

/// The parts of r not covered by the cuts (which are sorted and don't overlap).
func subtract<T: Comparable>(_ r: Range<T>, _ cuts: [Range<T>]) -> [Range<T>] {
    var out: [Range<T>] = []
    var lo = r.lowerBound
    for c in cuts where c.upperBound > lo && c.lowerBound < r.upperBound {
        if c.lowerBound > lo { out.append(lo..<c.lowerBound) }
        lo = max(lo, c.upperBound)
    }
    if lo < r.upperBound { out.append(lo..<r.upperBound) }
    return out
}

/// Editing a song's per-track settings.
extension Session {
    /// Sets a track's level offset in a song.
    public mutating func setSongGain(song id: String, track: String, _ db: Float) {
        guard let i = songIndex(id) else { return }
        var t = songs[i].tracks[track] ?? SongTrack()
        t.gainDB = max(-24, min(24, db))
        songs[i].setTrack(track, t)
    }

    /// Moves where a track comes in (isStart) or goes out of a song, keeping at
    /// least minSongLength of it. At the song's edge, the trim goes away.
    public mutating func setTrim(song id: String, track: String, isStart: Bool, to time: Double) {
        guard let i = songIndex(id) else { return }
        let s = songs[i], r = trim(song: i, track: track)
        var t = s.tracks[track] ?? SongTrack()
        if isStart {
            let v = max(s.start, min(time, r.upperBound - Self.minSongLength))
            t.start = v <= s.start ? nil : v
        } else {
            let v = min(s.end, max(time, r.lowerBound + Self.minSongLength))
            t.end = v >= s.end ? nil : v
        }
        songs[i].setTrack(track, t)
    }

    public mutating func resetTrims(song id: String, track: String) {
        guard let i = songIndex(id), var t = songs[i].tracks[track] else { return }
        t.start = nil; t.end = nil
        songs[i].setTrack(track, t)
    }
}

extension Session.Song {
    /// Stores a track's settings, dropping them when they're all defaults.
    mutating func setTrack(_ id: String, _ t: Session.SongTrack) {
        tracks[id] = t == Session.SongTrack() ? nil : t
    }
}
