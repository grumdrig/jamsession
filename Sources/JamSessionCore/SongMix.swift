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
        public var tracks: [Session.SongTrack]   // each track's settings in the song
    }

    public var spans: [Span] = []
    /// Per track: times (seconds) when it's trimmed out of a song.
    public var silences: [[Range<Double>]] = []
    /// Stereo pairs (track indexes): the upper's level and pan are the
    /// pair's level and balance (`resolved` makes them each half's).
    public var pairs: [Session.Pair] = []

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
        guard let i = spanIndex(at: t) else { return resolved(base) }
        return mixes(base, span: i)
    }

    public func mixes(_ base: [TrackMix], span i: Int) -> [TrackMix] {
        let t = spans[i].tracks
        return resolved(base.indices.map { k in k < t.count ? t[k].mix(over: base[k]) : base[k] })
    }

    /// The mixes as played: each stereo pair's level and balance (on its
    /// upper track) made into its halves' levels, panned hard left and right.
    public func resolved(_ mixes: [TrackMix]) -> [TrackMix] {
        var m = mixes
        for p in pairs where p.upper < m.count && p.lower < m.count {
            let level = m[p.upper].gainDB, b = m[p.upper].pan
            m[p.upper].gainDB = level + Session.balanceDB(b, right: false); m[p.upper].pan = -1
            m[p.lower].gainDB = level + Session.balanceDB(b, right: true); m[p.lower].pan = 1
        }
        return m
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
                         tracks: tracks.map { song.tracks[$0.id] ?? SongTrack() })
        }
        plan.pairs = pairs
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

    /// A track's mix in song i.
    public func mix(song i: Int, track ti: Int) -> TrackMix {
        (songs[i].tracks[tracks[ti].id] ?? SongTrack()).mix(over: tracks[ti].mix)
    }

    /// Sets one of a track's settings in a song: the level as an offset from
    /// the session level, the others replacing the session's.
    public mutating func setSongValue(song id: String, track ti: Int, _ key: WritableKeyPath<TrackMix, Float>,
                                      _ value: Float) {
        guard let i = songIndex(id) else { return }
        let tid = tracks[ti].id
        var t = songs[i].tracks[tid] ?? SongTrack()
        if TrackMix.eqKnobBand(key) != nil {   // an EQ knob: its band's gain, in the song's EQ
            var m = mix(song: i, track: ti)
            m[keyPath: key] = value
            t.eqBands = m.bands == tracks[ti].mix.bands ? nil : m.bands
        }
        else if key == \TrackMix.gainDB { t.gainDB = value - tracks[ti].mix.gainDB }
        else if let o = SongTrack.override(for: key) { t[keyPath: o] = value }
        songs[i].setTrack(tid, t)
    }

    /// Whether a song has its own value for a track setting (the level: an offset).
    public func songOverrides(song i: Int, track ti: Int, _ key: WritableKeyPath<TrackMix, Float>) -> Bool {
        guard let t = songs[i].tracks[tracks[ti].id] else { return false }
        if let k = TrackMix.eqKnobBand(key) {
            guard let b = t.eqBands, b.indices.contains(k) else { return false }
            return b[k] != tracks[ti].mix.bands[k]
        }
        if key == \TrackMix.gainDB { return t.gainDB != 0 }
        return SongTrack.override(for: key).map { t[keyPath: $0] != nil } ?? false
    }

    /// Puts a track setting in a song back to following the session.
    public mutating func resetSongValue(song id: String, track ti: Int, _ key: WritableKeyPath<TrackMix, Float>) {
        guard let i = songIndex(id) else { return }
        let tid = tracks[ti].id
        guard var t = songs[i].tracks[tid] else { return }
        if let k = TrackMix.eqKnobBand(key) {   // the band back to the session's
            guard var b = t.eqBands, b.indices.contains(k) else { return }
            b[k] = tracks[ti].mix.bands[k]
            t.eqBands = b == tracks[ti].mix.bands ? nil : b
        }
        else if key == \TrackMix.gainDB { t.gainDB = 0 }
        else if let o = SongTrack.override(for: key) { t[keyPath: o] = nil }
        songs[i].setTrack(tid, t)
    }

    /// Mutes or unmutes a track in a song (following the session when they agree).
    public mutating func setSongMute(song id: String, track ti: Int, _ on: Bool) {
        guard let i = songIndex(id) else { return }
        let tid = tracks[ti].id
        var t = songs[i].tracks[tid] ?? SongTrack()
        t.mute = on == tracks[ti].mix.mute ? nil : on
        songs[i].setTrack(tid, t)
    }

    /// Sets the EQ's bands in a song (following the session when they agree).
    public mutating func setSongEQBands(song id: String, track ti: Int, _ bands: [EQBand]) {
        guard let i = songIndex(id) else { return }
        let tid = tracks[ti].id
        var t = songs[i].tracks[tid] ?? SongTrack()
        t.eqBands = bands == tracks[ti].mix.bands ? nil : bands
        songs[i].setTrack(tid, t)
    }

    /// Back to the session's EQ in a song.
    public mutating func resetSongEQ(song id: String, track ti: Int) {
        guard let i = songIndex(id), var t = songs[i].tracks[tracks[ti].id] else { return }
        t.eqBands = nil
        songs[i].setTrack(tracks[ti].id, t)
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

extension Session {
    /// A track's highest level (0…1) in song i, from its clips' waveforms.
    public func peakLevel(song i: Int, track ti: Int, peaks: [Peaks?]) -> Float {
        let s = songs[i]
        var m: Float = 0
        for (k, clip) in tracks[ti].clips.enumerated() where k < peaks.count {
            guard let p = peaks[k] else { continue }
            let lo = max(s.start, clip.position), hi = min(s.end, clip.position + (clip.length ?? p.duration - clip.offset))
            if hi > lo { m = max(m, p.maxAmplitude(from: lo - clip.position + clip.offset, to: hi - clip.position + clip.offset)) }
        }
        return m
    }
}
