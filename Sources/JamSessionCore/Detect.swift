import Foundation

/// Detection settings (musicbiz's DetectParams; band.yaml's `detection:`).
public struct DetectParams: Sendable, Equatable {
    public var windowS = 0.5           // envelope resolution (must match the envelopes)
    public var playingPercentile = 75.0  // a track's "typical playing level"
    public var activeDB = 12.0         // active if within this many dB of the playing level
    public var smoothS = 4.0           // moving-average length for the activity score
    public var minActiveFraction = 0.5
    public var mergeGapS = 8.0         // join songs separated by shorter gaps
    public var minSongS = 45.0         // drop shorter segments
    public var padBeforeS = 2.0
    public var padAfterS = 3.0
    // Songs often start (or end) without drums: after finding a song from the
    // rhythm tracks, extend it while the overall sound stays dense.
    public var extendDB = 14.0
    public var extendWindowS = 4.0
    public var extendDensity = 0.8
    public var extendMaxS = 60.0       // 0 turns extension off

    public init() {}

    /// From band.yaml's keys (window_s, active_db, …); unknown keys are an error.
    public init(_ d: [String: Any]) throws {
        let keys: [String: WritableKeyPath<DetectParams, Double>] = [
            "window_s": \.windowS, "playing_percentile": \.playingPercentile, "active_db": \.activeDB,
            "smooth_s": \.smoothS, "min_active_fraction": \.minActiveFraction, "merge_gap_s": \.mergeGapS,
            "min_song_s": \.minSongS, "pad_before_s": \.padBeforeS, "pad_after_s": \.padAfterS,
            "extend_db": \.extendDB, "extend_window_s": \.extendWindowS, "extend_density": \.extendDensity,
            "extend_max_s": \.extendMaxS,
        ]
        let unknown = Set(d.keys).subtracting(keys.keys)
        if !unknown.isEmpty { throw JamError("unknown detection parameters: \(unknown.sorted().joined(separator: ", "))") }
        for (k, v) in d {
            guard let x = BandSettings.double(v) else { throw JamError("detection.\(k) should be a number") }
            self[keyPath: keys[k]!] = x
        }
    }
}

/// Finding songs in a practice recording from its tracks' loudness envelopes
/// (ported from musicbiz's detect.py).
///
/// Between songs the band talks and noodles, but the rhythm section (drums
/// and bass) mostly stops. A track counts as active when its level is
/// within `activeDB` of its own typical playing level, and a song is where at
/// least `minActiveFraction` of the rhythm tracks are active (smoothed).
public enum Detect {
    public struct Song: Sendable, Equatable {
        public var start: Double
        public var end: Double
    }

    /// numpy's percentile (linear interpolation).
    static func percentile(_ xs: [Float], _ p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let r = p / 100 * Double(s.count - 1)
        let lo = Int(r.rounded(.down)), hi = min(lo + 1, s.count - 1)
        return Double(s[lo]) + (Double(s[hi]) - Double(s[lo])) * (r - Double(lo))
    }

    /// numpy's convolve(x, ones(k)/k, mode="same").
    static func movingAverage(_ x: [Double], _ k: Int) -> [Double] {
        guard k > 1, !x.isEmpty else { return x }
        var prefix = [0.0]
        prefix.reserveCapacity(x.count + 1)
        for v in x { prefix.append(prefix.last! + v) }
        let shift = (k - 1) / 2
        return (0..<x.count).map { t in
            let hi = min(x.count - 1, t + shift), lo = max(0, t + shift - k + 1)
            return hi < lo ? 0 : (prefix[hi + 1] - prefix[lo]) / Double(k)
        }
    }

    /// The smoothed fraction of the tracks that are active, per window.
    static func activityScore(_ envs: [[Float]], _ p: DetectParams) -> [Double] {
        let n = envs.first?.count ?? 0
        var score = [Double](repeating: 0, count: n)
        for e in envs {
            let threshold = percentile(e, p.playingPercentile) - p.activeDB
            for i in 0..<n where Double(e[i]) > threshold { score[i] += 1 }
        }
        let tracks = Double(max(1, envs.count))
        return movingAverage(score.map { $0 / tracks }, max(1, Int((p.smoothS / p.windowS).rounded())))
    }

    /// [start, stop) index pairs of the true runs.
    static func runs(_ mask: [Bool]) -> [(Int, Int)] {
        var out: [(Int, Int)] = [], start: Int?
        for (i, m) in mask.enumerated() {
            if m, start == nil { start = i }
            if !m, let s = start { out.append((s, i)); start = nil }
        }
        if let s = start { out.append((s, mask.count)) }
        return out
    }

    /// Per window: is the overall sound continuously loud around here?
    static func denseSound(_ all: [[Float]], _ p: DetectParams) -> [Bool] {
        let n = all.first?.count ?? 0
        let loud = (0..<n).map { i in all.map { $0[i] }.max() ?? -100 }
        let threshold = percentile(loud, p.playingPercentile) - p.extendDB
        let above = loud.map { Double($0) > threshold ? 1.0 : 0 }
        return movingAverage(above, max(1, Int((p.extendWindowS / p.windowS).rounded()))).map { $0 >= p.extendDensity }
    }

    /// The songs: `envs` are the rhythm tracks' envelopes (dBFS per window),
    /// which define the songs; `all` every track's, used to extend songs to
    /// drum-less intros and endings. All the same length.
    public static func findSongs(_ envs: [[Float]], _ p: DetectParams, duration: Double? = nil,
                                 all: [[Float]]? = nil) -> [Song] {
        let score = activityScore(envs, p)
        let w = p.windowS
        let total = duration ?? Double(score.count) * w
        var merged: [[Double]] = []
        // Exact ties count as active: musicbiz worked in float32, where scores
        // like 12/24 come out a hair over (1/3 rounds up), and it's tuned on that.
        for (a, b) in runs(score.map { $0 >= p.minActiveFraction - 1e-6 }) {
            let s = [Double(a) * w, Double(b) * w]
            if let last = merged.last, s[0] - last[1] < p.mergeGapS { merged[merged.count - 1][1] = s[1] } else { merged.append(s) }
        }
        merged = merged.filter { $0[1] - $0[0] >= p.minSongS }
        if let all, p.extendMaxS > 0 {
            let dense = denseSound(all, p)
            let limit = Int(p.extendMaxS / w)
            for i in merged.indices {
                let a = Int(merged[i][0] / w), b = Int(merged[i][1] / w)
                let lo = i > 0 ? Int(merged[i - 1][1] / w) : 0
                let hi = i + 1 < merged.count ? Int(merged[i + 1][0] / w) : dense.count
                var start = a, end = b
                while start - 1 > lo && dense[start - 1] && a - start < limit { start -= 1 }
                while end < hi - 1 && dense[end] && end - b < limit { end += 1 }
                merged[i] = [Double(start) * w, Double(end) * w]
            }
        }
        var songs = merged.map { Song(start: max(0, $0[0] - p.padBeforeS), end: min(total, $0[1] + p.padAfterS)) }
        // Padding mustn't make neighbours overlap.
        for i in songs.indices.dropLast() where songs[i].end > songs[i + 1].start {
            let mid = (songs[i].end + songs[i + 1].start) / 2
            songs[i].end = mid
            songs[i + 1].start = mid
        }
        return songs
    }
}
