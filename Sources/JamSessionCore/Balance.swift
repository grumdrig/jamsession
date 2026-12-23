import Accelerate
import AVFoundation

/// "Suggest levels" (musicbiz's `balance`): a level offset per track per song
/// that brings each instrument back to its usual level relative to the rest
/// of the band, e.g. turning the singer up in a song where they were off the
/// mic, or the guitar down where it was turned up.
public enum Balance {
    public static let windowSeconds = 0.5
    static let silentDB = -45.0       // playing level below this: nothing on the track (noise, bleed)
    static let notPlayingDB = 15.0    // this far under the track's usual level: not playing in that song
    static let minAdjustDB = 1.5      // smaller differences are left alone
    static let maxAdjustDB = 6.0

    /// Tracks of one stereo source share a key: keys1/keys2, mic L/mic R.
    public static func instrument(_ name: String) -> String {
        let key = name.trimmingCharacters(in: .whitespaces)
            .replacing(/(?i)[\s_-]*(\d+|l|r|left|right)$/, with: "").lowercased()
        return key.isEmpty ? name : key
    }

    /// dB adjustment per track per song.
    ///
    /// levels[track][song]: the track's playing level in each song, measured
    /// on the recording (before effects; the track's own level and EQ shift
    /// every song alike, so they don't change the result). usable[song]:
    /// whether to balance that song at all. Tracks of a stereo pair are
    /// balanced as one instrument. Silent tracks, songs where an instrument
    /// isn't playing, unusable songs and small differences get 0.
    public static func balance(levels: [[Double]], names: [String], usable: [Bool]) -> [[Float]] {
        let songs = usable.count
        var adj = Array(repeating: Array(repeating: Float(0), count: songs), count: levels.count)
        var groups: [String: [Int]] = [:]
        var order: [String] = []
        for (t, n) in names.enumerated() {
            let g = instrument(n)
            if groups[g] == nil { order.append(g) }
            groups[g, default: []].append(t)
        }
        let anyUsable = usable.contains(true)
        let pick = { (v: [Double]) in anyUsable ? zip(v, usable).filter(\.1).map(\.0) : v }
        var names: [String] = [], M: [[Double]] = [], A: [[Double]] = []
        for g in order {
            let ts = groups[g]!
            let mean = (0..<songs).map { s in ts.map { levels[$0][s] }.reduce(0, +) / Double(ts.count) }
            let loud = (0..<songs).map { s in ts.map { levels[$0][s] }.max()! }
            guard median(pick(loud)) > silentDB else { continue }
            names.append(g); M.append(mean); A.append(loud)
        }
        guard names.count >= 2 else { return adj }   // nothing to balance against

        let typical = A.map { median(pick($0)) }
        var playing = A.indices.map { g in
            (0..<songs).map { s in A[g][s] > typical[g] - notPlayingDB && A[g][s] > silentDB && usable[s] }
        }
        for s in 0..<songs where playing.map({ $0[s] }).filter({ $0 }).count < 2 {
            for g in playing.indices { playing[g][s] = false }   // need someone to compare with
        }
        // level = instrument's usual level + song's loudness + deviation; median
        // polish fits the first two without being thrown by a few odd songs.
        var R = M.indices.map { g in (0..<songs).map { s in playing[g][s] ? M[g][s] : .nan } }
        for _ in 0..<20 {
            for g in R.indices {
                let m = nanMedian(R[g])
                for s in 0..<songs { R[g][s] -= m }
            }
            for s in 0..<songs {
                let m = nanMedian(R.map { $0[s] })
                for g in R.indices { R[g][s] -= m }
            }
        }
        for (gi, g) in names.enumerated() {
            for s in 0..<songs where !R[gi][s].isNaN {
                let d = max(-maxAdjustDB, min(maxAdjustDB, -R[gi][s]))
                if abs(d) >= minAdjustDB {
                    for t in groups[g]! { adj[t][s] = Float((d * 10).rounded() / 10) }
                }
            }
        }
        return adj
    }

    /// The level while playing: the loud end of the windows (pauses don't count).
    public static func playingLevel(_ windows: [Double]) -> Double {
        windows.isEmpty ? -100 : percentile(windows, 90)
    }

    static func median(_ v: [Double]) -> Double { percentile(v, 50) }

    /// Like numpy's nanmedian, but 0 where there's nothing (as nan_to_num would make it).
    static func nanMedian(_ v: [Double]) -> Double {
        let x = v.filter { !$0.isNaN }
        return x.isEmpty ? 0 : median(x)
    }

    /// Linear interpolation between the closest ranks, like numpy's default.
    static func percentile(_ v: [Double], _ p: Double) -> Double {
        guard !v.isEmpty else { return .nan }
        let s = v.sorted()
        let x = p / 100 * Double(s.count - 1)
        let i = Int(x), f = x - Double(i)
        return i + 1 < s.count ? s[i] + f * (s[i + 1] - s[i]) : s[i]
    }
}

extension Session {
    /// Suggested level offsets per song (by song id), per track (by track id),
    /// from loudness envelopes of each track's clips. Songs neither shared nor
    /// fingerprinted (not really songs) are left alone.
    public func suggestedLevels(envelopes: [[Loudness]]) -> [String: [String: Float]] {
        let levels = tracks.indices.map { ti in
            songs.map { song in
                var w: [Double] = []
                for (k, clip) in tracks[ti].clips.enumerated() where k < envelopes[ti].count {
                    w += envelopes[ti][k].windows(from: song.start - clip.position + clip.offset,
                                                 to: min(song.end, clip.position + (clip.length ?? .infinity))
                                                     - clip.position + clip.offset)
                }
                return Balance.playingLevel(w)
            }
        }
        let adj = Balance.balance(levels: levels, names: tracks.map(\.name),
                                  usable: songs.map { $0.share || $0.fingerprint })
        var adj2 = adj
        for p in pairs {   // a stereo pair has one level (on its upper half): between its halves'
            for s in songs.indices {
                adj2[p.upper][s] = (adj[p.upper][s] + adj[p.lower][s]) / 2
                adj2[p.lower][s] = 0
            }
        }
        var out: [String: [String: Float]] = [:]
        for (s, song) in songs.enumerated() {
            out[song.id] = Dictionary(uniqueKeysWithValues: tracks.indices.map { (tracks[$0].id, adj2[$0][s]) })
        }
        return out
    }
}

/// An audio file's loudness: RMS level (dBFS, first channel) per half second.
/// Cached in ~/Library/Caches/JamSession/loudness.
public struct Loudness: Sendable {
    public let db: [Float]
    public init(db: [Float]) { self.db = db }

    /// The windows between two times in the file.
    public func windows(from t0: Double, to t1: Double) -> [Double] {
        let a = max(0, Int(t0 / Balance.windowSeconds)), b = min(db.count, Int((t1 / Balance.windowSeconds).rounded(.up)))
        return a < b ? db[a..<b].map(Double.init) : []
    }

    /// `lead`: frames of silence before the file, to line its windows up with
    /// a timeline it starts part way into a window on (a recording's later parts).
    public static func load(_ url: URL, lead: Int = 0) throws -> Loudness {
        let cache = try Peaks.cacheURL(for: url, kind: lead == 0 ? "loudness" : "loudness+\(lead)")
        if let d = try? Data(contentsOf: cache), d.count % 4 == 0 {
            return Loudness(db: d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
        }
        let l = try compute(url, lead: lead)
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? l.db.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: cache, options: .atomic)
        return l
    }

    public static func compute(_ url: URL, lead: Int = 0) throws -> Loudness {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let win = Int((Balance.windowSeconds * file.fileFormat.sampleRate).rounded())
        if lead % win != 0 { return try computeShifted(file, win: win, lead: lead % win) }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(win * 256))!
        var out: [Float] = []
        while file.framePosition < file.length {
            try file.read(into: buffer)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            var i = 0
            while i + win <= n {   // the last partial window is dropped, as musicbiz did
                var ms: Float = 0
                vDSP_measqv(buffer.floatChannelData![0] + i, 1, &ms, vDSP_Length(win))
                out.append(10 * log10f(max(ms, 1e-10)))
                i += win
            }
        }
        return Loudness(db: out)
    }

    /// The same, with `lead` frames of silence first (sample by sample: rare).
    static func computeShifted(_ file: AVAudioFile, win: Int, lead: Int) throws -> Loudness {
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(win * 256))!
        var out: [Float] = []
        var acc: Float = 0, filled = lead
        while file.framePosition < file.length {
            try file.read(into: buffer)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            let x = buffer.floatChannelData![0]
            for i in 0..<n {
                acc += x[i] * x[i]
                filled += 1
                if filled == win {
                    out.append(10 * log10f(max(acc / Float(win), 1e-10)))
                    acc = 0
                    filled = 0
                }
            }
        }
        return Loudness(db: out)
    }
}
